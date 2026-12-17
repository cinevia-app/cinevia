@testable import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")

/// `/dateien/{id}/untertitel/{spur}` (R3): eine mit ffmpeg gebaute MKV mit SRT, ASS, PGS und VobSub.
/// PGS und VobSub entstehen mit den eigenen Schreibern (`.sup`, `.idx`/`.sub`), ffmpeg muxt sie in die
/// MKV, der Server liest sie zurueck: so prueft der Test beide Richtungen gegen einen fremden Leser.
@Suite("Untertitel", .timeLimit(.minutes(3)))
struct UntertitelTests {
    typealias H = HTTPTests

    @Test func textNachWebVTT() {
        #expect(Untertitel.zeit(3_723_004_000_000) == "01:02:03.004")
        #expect(Untertitel.srtText("<font color=\"red\">rot</font>\r\nzwei") == "rot\nzwei")
        #expect(Untertitel.assText("3,0,Default,,0,0,0,,{\\an8}Oben\\NUnten, mit Komma") == "Oben\nUnten, mit Komma")
        #expect(Untertitel.vttText("<i>a</i> & <b>b</b> <x>") == "<i>a</i> &amp; <b>b</b> &lt;x&gt;")
        let s = Untertitel.Spur(codecID: "S_TEXT/UTF8", codecPrivate: nil, sprache: "ger", eintraege: [
            .init(start: 1_000_000_000, ende: 2_500_000_000, daten: Array("Hallo\n\nWelt --> da".utf8)),
            .init(start: 3_000_000_000, ende: 3_000_000_000, daten: Array("leer".utf8)),
        ])
        #expect(Untertitel.webvtt(s) == "WEBVTT\n\n00:00:01.000 --> 00:00:02.500\nHallo\nWelt --&gt; da\n\n")
    }

    /// Gleichzeitige Fragen nach derselben Spur lesen die Datei nur einmal (vierundzwanzigster Lauf:
    /// Zeitplan und Wiederholung lasen dieselbe 3-GB-Datei zweimal nebeneinander).
    @Test func ablageLiestEinmal() async throws {
        final class Zaehler: @unchecked Sendable { let l = NSLock(); var n = 0; func mehr() { l.lock(); n += 1; l.unlock() } }
        let z = Zaehler()
        let ablage = Untertitel.Ablage { _, nummer, _ in
            z.mehr()
            try await Task.sleep(for: .milliseconds(200))
            return Untertitel.Spur(codecID: "S_VOBSUB", codecPrivate: nil, sprache: nil, eintraege: [.init(start: Int64(nummer), ende: 1, daten: [])])
        }
        try await withThrowingTaskGroup(of: Untertitel.Spur.self) { g in
            for _ in 0..<5 { g.addTask { try await ablage.spur("/a.mkv", groesse: 1, geaendert: 2, nummer: 3) } }
            for try await s in g { #expect(s.eintraege.first?.start == 3) }
        }
        #expect(z.n == 1)
        _ = try await ablage.spur("/a.mkv", groesse: 1, geaendert: 2, nummer: 3)
        #expect(z.n == 1)
        _ = try await ablage.spur("/a.mkv", groesse: 1, geaendert: 2, nummer: 4)
        #expect(z.n == 2)
    }

    @Test func packsFuerVobSub() throws {
        let spu = (0..<5000).map { UInt8(truncatingIfNeeded: $0) }
        let s = Untertitel.Spur(codecID: "S_VOBSUB", codecPrivate: Array("size: 720x576\n".utf8), sprache: "ger",
                                eintraege: [.init(start: 1_000_000_000, ende: 2_000_000_000, daten: spu)])
        let (sub, idx) = try Untertitel.vobsub(s)
        #expect(sub.count == 3 * 2048)
        #expect(idx == "size: 720x576\n\nid: de, index: 0\ntimestamp: 00:00:01:000, filepos: 000000000\n")
        // PTS 90000 im ersten Pack, Unterstrom 0x20
        #expect(Array(sub[14..<18]) == [0, 0, 1, 0xBD] && sub[22] == 5 && Array(sub[23..<28]) == Untertitel.ptsFeld(90_000) && sub[28] == 0x20)
    }

    static func pgsSatz(_ k: Int) -> [UInt8] {
        // PCS ohne Objekte (Bild leeren) und END
        let pcs: [UInt8] = [0x07, 0x80, 0x04, 0x38, 0x10, 0x00, UInt8(k), 0x80, 0x00, 0x00, 0x00]
        return [0x16, 0, UInt8(pcs.count)] + pcs + [0x80, 0, 0]
    }

    static func spu(_ k: Int) -> [UInt8] {
        // 2x2 Pixel, Anzeige an, nach 1 s aus
        let pixel: [UInt8] = [0x44, 0x40, 0x44, 0x40]
        let dcsq1Start = 4 + pixel.count
        let dcsq1: [UInt8] = [0, 0, 0, 0, 0x03, 0x01, 0x23, 0x04, 0xFF, 0xF0, 0x05, 0, 0, 1, 0, 0, 1, 0x06, 0, 4, 0, 6, 0x01, 0xFF]
        let dcsq2Start = dcsq1Start + dcsq1.count
        let dcsq2: [UInt8] = [0, 88, UInt8(dcsq2Start >> 8), UInt8(dcsq2Start & 0xFF), 0x02, 0xFF]
        var d1 = dcsq1
        d1[2] = UInt8(dcsq2Start >> 8); d1[3] = UInt8(dcsq2Start & 0xFF)
        let gesamt = dcsq2Start + dcsq2.count
        return [UInt8(gesamt >> 8), UInt8(gesamt & 0xFF), UInt8(dcsq1Start >> 8), UInt8(dcsq1Start & 0xFF)] + pixel + d1 + dcsq2 + [UInt8(k)]
    }

    @Test(.enabled(if: ffmpeg != nil))
    func ausMatroska() async throws {
        let pgs = Untertitel.Spur(codecID: "S_HDMV/PGS", codecPrivate: nil, sprache: nil,
                                  eintraege: (0..<3).map { .init(start: Int64(1 + 2 * $0) * 1_000_000_000, ende: 0, daten: Self.pgsSatz($0)) })
        let palette = (0..<16).map { _ in "000000" }.joined(separator: ", ")
        let vob = Untertitel.Spur(codecID: "S_VOBSUB", codecPrivate: Array("size: 720x576\npalette: \(palette)\n".utf8), sprache: "ger",
                                  eintraege: (0..<3).map { .init(start: Int64(2 + 2 * $0) * 1_000_000_000, ende: 0, daten: Self.spu($0)) })
        try await H.mitServer(quelle: { q in
            let a = q + "/../roh"
            try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
            try "1\n00:00:01,000 --> 00:00:02,500\n<i>Hallo</i> & <font color=\"red\">Welt</font>\n\n2\n00:00:03,000 --> 00:00:04,000\nZweite\nZeile\n"
                .write(toFile: a + "/t.srt", atomically: true, encoding: .utf8)
            try """
                [Script Info]
                ScriptType: v4.00+

                [V4+ Styles]
                Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
                Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1

                [Events]
                Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
                Dialogue: 0,0:00:05.00,0:00:06.00,Default,,0,0,0,,{\\an8}Oben\\NUnten

                """.write(toFile: a + "/t.ass", atomically: true, encoding: .utf8)
            try Data(try Untertitel.sup(pgs)).write(to: URL(fileURLWithPath: a + "/t.sup"))
            let v = try Untertitel.vobsub(vob)
            try Data(v.sub).write(to: URL(fileURLWithPath: a + "/v.sub"))
            try v.idx.write(toFile: a + "/v.idx", atomically: true, encoding: .utf8)
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25", "-i", a + "/t.srt", "-i", a + "/t.ass", "-i", a + "/t.sup",
                             "-i", a + "/v.idx", "-t", "8", "-map", "0", "-map", "1", "-map", "2", "-map", "3", "-map", "4",
                             "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:s", "copy", "-copyts",
                             "-metadata:s:s:0", "language=ger", "-metadata:s:s:3", "language=ger", q + "/Untertitel (2024).mkv"])
        }) { u in
            let id = try #require(u.ids["Untertitel (2024).mkv"])
            let liste = try await H.curl(u, "/api/v1/dateien/\(id)/untertitel")
            #expect(liste.status == 200)
            let spuren = try Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: Data(liste.koerper)).eintraege
            #expect(spuren.map(\.format) == [.srt, .ass, .pgs, .vobsub])
            #expect(spuren.map(\.angeboten) == [[.webvtt], [.webvtt], [.bilder, .roh], [.bilder, .roh]])
            let basis = "/api/v1/dateien/\(id)/untertitel/"

            let srt = try await H.curl(u, basis + "\(spuren[0].spur)")
            #expect(srt.status == 200 && srt.kopf["content-type"] == "text/vtt; charset=utf-8")
            #expect(String(decoding: srt.koerper, as: UTF8.self) == """
                WEBVTT

                00:00:01.000 --> 00:00:02.500
                <i>Hallo</i> &amp; Welt

                00:00:03.000 --> 00:00:04.000
                Zweite
                Zeile


                """)
            let ass = try await H.curl(u, basis + "\(spuren[1].spur)?format=webvtt")
            #expect(String(decoding: ass.koerper, as: UTF8.self) == "WEBVTT\n\n00:00:05.000 --> 00:00:06.000\nOben\nUnten\n\n")

            let sup = try await H.curl(u, basis + "\(spuren[2].spur)?format=roh")
            #expect(sup.status == 200 && sup.kopf["content-type"] == "application/x-pgs")
            let supSoll = try Untertitel.sup(pgs)
            #expect(sup.koerper == supSoll, "\(sup.koerper.prefix(60)) statt \(supSoll.prefix(60)), \(sup.koerper.count) statt \(supSoll.count)")
            #expect(try await H.curl(u, basis + "\(spuren[2].spur)?format=webvtt").status == 406)
            #expect(try await H.curl(u, basis + "\(spuren[2].spur)", ["-H", "Accept: text/vtt"]).status == 406)

            let sub = try await H.curl(u, basis + "\(spuren[3].spur)?format=roh")
            #expect(sub.status == 200 && sub.kopf["content-type"] == "application/x-vobsub")
            let idx = try await H.curl(u, basis + "\(spuren[3].spur)?format=roh&teil=idx")
            let idxText = String(decoding: idx.koerper, as: UTF8.self)
            #expect(idxText.contains("size: 720x576") && idxText.contains("id: de, index: 0"))
            #expect(idxText.contains("timestamp: 00:00:02:000, filepos: 000000000") && idxText.contains("timestamp: 00:00:06:000, filepos: 000001000"))
            // Die SPU-Pakete kommen unveraendert durch ffmpeg und den Server
            let mkv = try await Untertitel.lies(try LokaleDatei(pfad: u.dienste.katalog.quellen[0].pfad + "/Untertitel (2024).mkv"), spur: spuren[3].spur)
            #expect(mkv.eintraege.map(\.daten) == vob.eintraege.map(\.daten))
            let subSoll = try Untertitel.vobsub(mkv).sub
            #expect(sub.koerper == subSoll)
            // format=bilder (Standard bei VobSub): Zeitplan in Sekunden, PNG je Paket, ohne Anfragegrenze
            let plan = try await H.curl(u, basis + "\(spuren[3].spur)")
            #expect(plan.status == 200 && plan.kopf["content-type"] == "application/json")
            let bilder = try Protokoll.decoder.decode(UntertitelBilder.self, from: Data(plan.koerper))
            #expect(bilder.spur == spuren[3].spur && bilder.aufloesung == Aufloesung(breite: 720, hoehe: 576))
            #expect(bilder.eintraege.map(\.start) == [2, 4, 6] && bilder.eintraege.map(\.ende) == [3.001, 5.001, 7.001])
            #expect(bilder.eintraege.allSatisfy { $0.breite == 2 && $0.hoehe == 2 && $0.x == 0 && $0.erzwungen == nil })
            #expect(try await H.curl(u, basis + "\(spuren[3].spur)", ["-H", "Accept: application/json"]).kopf["content-type"] == "application/json")
            let erstes = try #require(bilder.eintraege.first)
            #expect(erstes.bild == basis + "\(spuren[3].spur)/bilder/\(erstes.nummer)")
            let png = try await H.curl(u, erstes.bild)
            #expect(png.status == 200 && png.kopf["content-type"] == "image/png" && png.koerper.prefix(4) == [0x89, 0x50, 0x4E, 0x47])
            #expect(try await H.curl(u, erstes.bild).koerper == png.koerper)
            #expect(try await H.curl(u, basis + "\(spuren[3].spur)/bilder/99").status == 404)
            #expect(try await H.curl(u, basis + "\(spuren[3].spur)/bilder/x").status == 404)
            // PGS: die Saetze leeren nur, also ein leerer Zeitplan
            let pgsPlan = try await H.curl(u, basis + "\(spuren[2].spur)")
            #expect(try Protokoll.decoder.decode(UntertitelBilder.self, from: Data(pgsPlan.koerper)).eintraege.isEmpty)
            #expect(try await H.curl(u, basis + "\(spuren[2].spur)/bilder/0").status == 404)
            #expect(try await H.curl(u, basis + "\(spuren[0].spur)/bilder/0").status == 406)
            #expect(try await H.curl(u, erstes.bild, anmelden: false).status == 401)
            // Ohne Cues (Lauf ueber alle Cluster) dieselben Bloecke wie ueber CueRelativePosition
            let datei = try LokaleDatei(pfad: u.dienste.katalog.quellen[0].pfad + "/Untertitel (2024).mkv")
            for sp in spuren {
                let orte = try await Matroska.cueOrte(datei, spur: UInt64(sp.spur))
                #expect(!orte.isEmpty && orte.allSatisfy { $0.relativ != nil })
                // Der Weg ueber die Cues muss tragen (ffmpeg schreibt vor den Timestamp ein CRC-32,
                // vierundzwanzigster Lauf: ohne das las der Server die ganze Datei)
                #expect(try await Matroska.ueberCues(datei, orte, spur: UInt64(sp.spur)) != nil)
                let ueberCues = try await Matroska.spurBloecke(datei, spur: UInt64(sp.spur))
                #expect(try await Matroska.lauf(datei, spur: UInt64(sp.spur)) == ueberCues)
                #expect(ueberCues.count >= 1)
            }

            #expect(try await H.curl(u, basis + "99").status == 404)
            #expect(try await H.curl(u, basis + "\(spuren[0].spur)?format=gif").status == 400)
            #expect(try await H.curl(u, basis + "\(spuren[0].spur)", anmelden: false).status == 401)
        }
    }

    /// R4: Textuntertitel im HLS-Remux als `TYPE=SUBTITLES` mit WebVTT-Segmenten an den Videogrenzen.
    @Test(.enabled(if: ffmpeg != nil))
    func imHLS() async throws {
        try await H.mitServer(quelle: { q in
            let a = q + "/../roh"
            try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
            var srt = ""
            for k in 0..<10 { srt += "\(k + 1)\n00:00:\(k < 5 ? "0" : "")\(2 * k),500 --> 00:00:\(k < 4 ? "0" : "")\(2 * k + 2),000\nText \(k)\n\n" }
            try srt.write(toFile: a + "/t.srt", atomically: true, encoding: .utf8)
            try "1\n00:00:07,000 --> 00:00:13,000\nUeber die Grenze\n".write(toFile: a + "/f.srt", atomically: true, encoding: .utf8)
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                             "-i", a + "/t.srt", "-i", a + "/f.srt", "-t", "20", "-map", "0", "-map", "1", "-map", "2", "-map", "3",
                             "-c:v", "libx264", "-g", "50", "-pix_fmt", "yuv420p", "-c:a", "aac", "-c:s", "copy",
                             "-metadata:s:s:0", "language=ger", "-metadata:s:s:1", "language=eng", "-disposition:s:1", "forced",
                             q + "/Mit Untertiteln (2024).mkv"])
        }) { u in
            let id = try #require(u.ids["Mit Untertiteln (2024).mkv"])
            let basis = "/api/v1/dateien/\(id)/hls/"
            let master = String(decoding: try await H.curl(u, basis + "master.m3u8").koerper, as: UTF8.self)
            #expect(master.contains("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"de\",LANGUAGE=\"de\",DEFAULT=NO,AUTOSELECT=YES,URI=\"u3.m3u8\""))
            #expect(master.contains("LANGUAGE=\"en\",DEFAULT=NO,AUTOSELECT=YES,FORCED=YES,URI=\"u4.m3u8\""))
            #expect(master.contains(",SUBTITLES=\"ut\""))
            let liste = String(decoding: try await H.curl(u, basis + "u3.m3u8").koerper, as: UTF8.self)
            let video = String(decoding: try await H.curl(u, basis + "v.m3u8").koerper, as: UTF8.self)
            let segmente = liste.split(separator: "\n").filter { $0.hasSuffix(".vtt") }
            #expect(segmente.count == video.split(separator: "\n").filter { $0.hasSuffix(".m4s") }.count && segmente.count >= 2)
            #expect(!liste.contains("EXT-X-MAP"))
            #expect(liste.split(separator: "\n").filter { $0.hasPrefix("#EXTINF") } == video.split(separator: "\n").filter { $0.hasPrefix("#EXTINF") })
            let erstes = try await H.curl(u, basis + "u3-0.vtt")
            #expect(erstes.status == 200 && erstes.kopf["content-type"] == "text/vtt; charset=utf-8")
            let text = String(decoding: erstes.koerper, as: UTF8.self)
            #expect(text.hasPrefix("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n00:00:00.500 --> 00:00:02.000\nText 0\n"))
            #expect(!text.contains("Text 9"))
            // Segmente bei 0, 6, 12, 18 s (Schluesselbild alle 2 s, mindestens 6 s): der Text von 7 bis 13 s
            // steht in Segment 1 und 2, nicht in 0
            var f: [String] = []
            for i in 0..<3 { f.append(String(decoding: try await H.curl(u, basis + "u4-\(i).vtt").koerper, as: UTF8.self)) }
            #expect(f.map { $0.contains("00:00:07.000 --> 00:00:13.000") } == [false, true, true])
            #expect(try await H.curl(u, basis + "u9.m3u8").status == 404)
            #expect(try await H.curl(u, basis + "u3-99.vtt").status == 404)
            #expect(try await H.curl(u, basis + "v-0.vtt").status == 404)
        }
    }
}
