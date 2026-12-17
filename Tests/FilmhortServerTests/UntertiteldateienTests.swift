import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")

/// Untertitel als Datei neben dem Film im HLS (Server-Sitzung 39, Auftrag 33 Punkt 3).
@Suite("Untertiteldateien", .timeLimit(.minutes(3)))
struct UntertiteldateienTests {
    typealias H = HTTPTests

    @Test func zuordnenNachNamen() {
        let b = "Film (2024)"
        #expect(Untertiteldateien.zuordnen("Film (2024).srt", basis: b)! == (.srt, nil, false, false))
        #expect(Untertiteldateien.zuordnen("Film (2024).de.srt", basis: b)! == (.srt, "ger", false, false))
        #expect(Untertiteldateien.zuordnen("Film (2024).deu.forced.srt", basis: b)! == (.srt, "ger", true, false))
        #expect(Untertiteldateien.zuordnen("Film (2024).English.SDH.vtt", basis: b)! == (.webvtt, "eng", false, true))
        #expect(Untertiteldateien.zuordnen("Film (2024).pt-BR.ssa", basis: b)! == (.ass, "por", false, false))
        #expect(Untertiteldateien.zuordnen("Film (2024).Kommentar.srt", basis: b)! == (.srt, nil, false, false))
        // anderer Film, Bilduntertitel, kein Untertitel
        #expect(Untertiteldateien.zuordnen("Film (2024) 2.srt", basis: b) == nil)
        #expect(Untertiteldateien.zuordnen("Film (2025).srt", basis: b) == nil)
        #expect(Untertiteldateien.zuordnen("Film (2024).de.sup", basis: b) == nil)
        #expect(Untertiteldateien.zuordnen("Film (2024).nfo", basis: b) == nil)
        // drei Buchstaben, die keine Sprache sind
        #expect(Untertiteldateien.sprachcode("the") == nil)
        #expect(Untertiteldateien.sprachcode("hi") != nil)   // Hindi; als Merkmal gewinnt in zuordnen "hi" = SDH
        #expect(Untertiteldateien.zuordnen("Film (2024).en.hi.srt", basis: b)! == (.srt, "eng", false, true))
    }

    @Test func kodierungen() {
        #expect(Untertiteldateien.text([0xEF, 0xBB, 0xBF] + Array("Grüße".utf8)) == "Grüße")
        #expect(Untertiteldateien.text(Array("Grüße".utf8)) == "Grüße")
        // Windows-1252: ü = FC, € = 80, „ = 84
        #expect(Untertiteldateien.text([0x47, 0x72, 0xFC, 0xDF, 0x65, 0x20, 0x80, 0x20, 0x84]) == "Grüße € „")
        // UTF-16 mit BOM, beide Byte-Reihenfolgen
        let le: [UInt8] = [0xFF, 0xFE] + "Ä!".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        let be: [UInt8] = [0xFE, 0xFF] + "Ä!".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        #expect(Untertiteldateien.text(le) == "Ä!" && Untertiteldateien.text(be) == "Ä!")
    }

    @Test func zeitenUndSRT() {
        #expect(Untertiteldateien.zeit("00:01:02,345") == 62_345_000_000)
        #expect(Untertiteldateien.zeit("1:00:00.5") == 3_600_500_000_000)
        #expect(Untertiteldateien.zeit("01:02.003") == 62_003_000_000)
        #expect(Untertiteldateien.zeit("0:00:01.25") == 1_250_000_000)   // ASS: Hundertstel
        #expect(Untertiteldateien.zeit("00:61:00,000") == nil && Untertiteldateien.zeit("x") == nil)
        let srt = "1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>Erste</i>\r\nZeile\r\n\r\n2\r\n00:00:03,000 --> 00:00:02,000\r\nfalsch herum\r\n\r\n"
            + "3\n00:00:04,000 --> 00:00:05,000 X1:10\nDritte\n4\n00:00:06,000 --> 00:00:07,000\nVierte ohne Leerzeile davor\n"
        let e = Untertiteldateien.cues(srt)
        #expect(e.map(\.start) == [1_000_000_000, 4_000_000_000, 6_000_000_000])
        #expect(e.map { String(decoding: $0.daten, as: UTF8.self) } == ["<i>Erste</i>\nZeile", "Dritte\n4", "Vierte ohne Leerzeile davor"])
        let vtt = "WEBVTT\n\nNOTE ein Hinweis\n\nSTYLE\n::cue { color: red }\n\nkennung\n00:01.000 --> 00:02.000 line:0\nHallo\n"
        #expect(Untertiteldateien.cues(vtt).map { String(decoding: $0.daten, as: UTF8.self) } == ["Hallo"])
    }

    @Test func assEreignisse() {
        let ass = """
        [Script Info]
        Title: Probe

        [V4+ Styles]
        Format: Name, Fontname
        Style: Default,Arial

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Comment: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,nicht
        Dialogue: 0,0:00:01.50,0:00:03.00,Default,,0,0,0,,{\\i1}Hallo{\\i0}, Welt\\NZweite
        Dialogue: 0,0:00:04.00,0:00:05.00,Default,,0,0,0,,Komma, mehr, Kommas
        """
        let e = Untertiteldateien.ass(ass)
        #expect(e.map(\.start) == [1_500_000_000, 4_000_000_000])
        let s = Untertitel.Spur(codecID: "S_TEXT/ASS", codecPrivate: nil, sprache: nil, eintraege: e)
        let w = Untertitel.webvtt(s)
        #expect(w.contains("00:00:01.500 --> 00:00:03.000\nHallo, Welt\nZweite\n"), "\(w)")
        #expect(w.contains("00:00:04.000 --> 00:00:05.000\nKomma, mehr, Kommas\n"))
    }

    /// Ende zu Ende: MKV ohne Untertitel, daneben SRT (UTF-8 mit BOM), ASS (erzwungen), WebVTT (SDH) und SRT in
    /// Windows-1252; ein Link und ein fremder Film bleiben draussen.
    @Test(.enabled(if: ffmpeg != nil))
    func imHLSAlsDatei() async throws {
        try await H.mitServer(quelle: { q in
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                                   "-t", "20", "-c:v", "libx264", "-g", "50", "-pix_fmt", "yuv420p", "-c:a", "aac", q + "/Film (2024).mkv"])
            let f = q + "/Film (2024)"
            try Data([0xEF, 0xBB, 0xBF] + Array("1\n00:00:00,500 --> 00:00:02,000\nHallo\n\n2\n00:00:07,000 --> 00:00:13,000\nÜber die Grenze\n".utf8))
                .write(to: URL(fileURLWithPath: f + ".de.srt"))
            try "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\an8}Schild\n"
                .write(toFile: f + ".en.forced.ass", atomically: true, encoding: .utf8)
            try "WEBVTT\n\n00:03.000 --> 00:04.000\n[Musik]\n".write(toFile: f + ".Deutsch.sdh.vtt", atomically: true, encoding: .utf8)
            try Data(Array("1\n00:00:01,000 --> 00:00:02,000\nCaf".utf8) + [0xE9] + Array("\n".utf8)).write(to: URL(fileURLWithPath: f + ".fr.srt"))
            try "1\n00:00:01,000 --> 00:00:02,000\nAndere\n".write(toFile: q + "/../aussen.srt", atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(atPath: f + ".it.srt", withDestinationPath: q + "/../aussen.srt")
            try "1\n00:00:01,000 --> 00:00:02,000\nFremd\n".write(toFile: q + "/Film (2024) 2.srt", atomically: true, encoding: .utf8)
        }) { u in
            let id = try #require(u.ids["Film (2024).mkv"])
            let basis = "/api/v1/dateien/\(id)/hls/"
            let master = String(decoding: try await H.curl(u, basis + "master.m3u8").koerper, as: UTF8.self)
            let ut = master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") }
            // nach Namen: Deutsch.sdh.vtt, de.srt, en.forced.ass, fr.srt; der Link (it) und "Film (2024) 2" fehlen
            #expect(ut == [
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"de SDH (Datei)\",LANGUAGE=\"de\",DEFAULT=NO,AUTOSELECT=YES,CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound\",URI=\"s1.m3u8\"",
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"de (Datei)\",LANGUAGE=\"de\",DEFAULT=NO,AUTOSELECT=YES,URI=\"s2.m3u8\"",
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"en erzwungen (Datei)\",LANGUAGE=\"en\",DEFAULT=NO,AUTOSELECT=YES,FORCED=YES,URI=\"s3.m3u8\"",
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"fr (Datei)\",LANGUAGE=\"fr\",DEFAULT=NO,AUTOSELECT=YES,URI=\"s4.m3u8\"",
            ], "\(master)")
            #expect(master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF") }.allSatisfy { $0.contains(",SUBTITLES=\"ut\"") })
            let liste = String(decoding: try await H.curl(u, basis + "s2.m3u8").koerper, as: UTF8.self)
            let video = String(decoding: try await H.curl(u, basis + "v.m3u8").koerper, as: UTF8.self)
            #expect(!liste.contains("EXT-X-MAP"))
            #expect(liste.split(separator: "\n").filter { $0.hasPrefix("#EXTINF") } == video.split(separator: "\n").filter { $0.hasPrefix("#EXTINF") })
            #expect(liste.contains("s2-0.vtt") && !liste.contains(".m4s"))
            let erstes = try await H.curl(u, basis + "s2-0.vtt")
            #expect(erstes.status == 200 && erstes.kopf["content-type"] == "text/vtt; charset=utf-8")
            #expect(String(decoding: erstes.koerper, as: UTF8.self).hasPrefix("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n00:00:00.500 --> 00:00:02.000\nHallo\n"))
            // Segmente bei 0, 6, 12, 18 s: der Text von 7 bis 13 s in 1 und 2
            var s: [String] = []
            for i in 0..<3 { s.append(String(decoding: try await H.curl(u, basis + "s2-\(i).vtt").koerper, as: UTF8.self)) }
            #expect(s.map { $0.contains("00:00:07.000 --> 00:00:13.000\nÜber die Grenze") } == [false, true, true])
            #expect(String(decoding: try await H.curl(u, basis + "s3-0.vtt").koerper, as: UTF8.self).contains("00:00:01.000 --> 00:00:02.000\nSchild\n"))
            #expect(String(decoding: try await H.curl(u, basis + "s1-0.vtt").koerper, as: UTF8.self).contains("00:00:03.000 --> 00:00:04.000\n[Musik]\n"))
            #expect(String(decoding: try await H.curl(u, basis + "s4-0.vtt").koerper, as: UTF8.self).contains("\nCafé\n"))
            #expect(try await H.curl(u, basis + "s5.m3u8").status == 404)
            #expect(try await H.curl(u, basis + "s0.m3u8").status == 404)
            #expect(try await H.curl(u, basis + "s2-99.vtt").status == 404)
            #expect(try await H.curl(u, basis + "s2-0.m4s").status == 404)
        }
    }

    /// Server-Sitzung 40 (Auftrag 34 Punkt 2): dieselben Dateien als Spuren ab 10001 fuer Clients ohne HLS. Die MKV
    /// hat selbst eine Textspur (Nummer der Technik), die Dateien folgen in der Reihenfolge von s<n>.
    @Test(.enabled(if: ffmpeg != nil))
    func alsSpurenOhneHLS() async throws {
        try await H.mitServer(quelle: { q in
            let f = q + "/Film (2024)"
            try "1\n00:00:01,000 --> 00:00:03,000\nEingebettet\n".write(toFile: q + "/innen.srt", atomically: true, encoding: .utf8)
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                                   "-i", q + "/innen.srt", "-map", "0", "-map", "1", "-map", "2",
                                   "-t", "8", "-c:v", "libx264", "-g", "50", "-pix_fmt", "yuv420p", "-c:a", "aac", "-c:s", "srt", f + ".mkv"])
            try FileManager.default.removeItem(atPath: q + "/innen.srt")
            try Data([0xEF, 0xBB, 0xBF] + Array("1\n00:00:00,500 --> 00:00:02,000\nHallo\n".utf8)).write(to: URL(fileURLWithPath: f + ".de.srt"))
            try "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Schild\n"
                .write(toFile: f + ".en.forced.ass", atomically: true, encoding: .utf8)
            try "WEBVTT\n\n00:03.000 --> 00:04.000\n[Musik]\n".write(toFile: f + ".Deutsch.sdh.vtt", atomically: true, encoding: .utf8)
            try Data(Array("1\n00:00:01,000 --> 00:00:02,000\nCaf".utf8) + [0xE9] + Array("\n".utf8)).write(to: URL(fileURLWithPath: f + ".fr.srt"))
        }) { u in
            let id = try #require(u.ids["Film (2024).mkv"])
            let pfad = "/api/v1/dateien/\(id)/untertitel"
            let liste = try Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: Data(try await H.curl(u, pfad).koerper)).eintraege
            let innen = try #require(liste.first)
            #expect(innen.spur < UntertitelSpur.ersteDateiSpur && innen.datei == nil && innen.angeboten == [.webvtt])
            #expect(liste.dropFirst().map(\.spur) == [10001, 10002, 10003, 10004])
            #expect(liste.dropFirst().map { $0.datei ?? "" } == ["Film (2024).Deutsch.sdh.vtt", "Film (2024).de.srt", "Film (2024).en.forced.ass", "Film (2024).fr.srt"])
            #expect(liste.dropFirst().map { $0.sprache ?? "" } == ["ger", "ger", "eng", "fre"])
            #expect(liste.dropFirst().map(\.format) == [.webvtt, .srt, .ass, .srt])
            #expect(liste.dropFirst().map { $0.erzwungen == true } == [false, false, true, false])
            #expect(liste.dropFirst().map { $0.sdh == true } == [true, false, false, false])
            #expect(liste.dropFirst().allSatisfy { $0.angeboten == [.webvtt, .roh] && $0.standard == false })

            // WebVTT (Vorgabe) und Original nach UTF-8
            let vtt = try await H.curl(u, pfad + "/10002")
            #expect(vtt.status == 200 && vtt.kopf["content-type"] == "text/vtt; charset=utf-8")
            #expect(String(decoding: vtt.koerper, as: UTF8.self) == "WEBVTT\n\n00:00:00.500 --> 00:00:02.000\nHallo\n\n")
            let roh = try await H.curl(u, pfad + "/10002?format=roh")
            #expect(roh.status == 200 && roh.kopf["content-type"] == "application/x-subrip; charset=utf-8")
            #expect(String(decoding: roh.koerper, as: UTF8.self) == "1\n00:00:00,500 --> 00:00:02,000\nHallo\n")
            #expect(roh.kopf["content-disposition"]?.contains("\(id)-spur10002.srt") == true)
            #expect(String(decoding: try await H.curl(u, pfad + "/10004?format=roh").koerper, as: UTF8.self).hasSuffix("\nCafé\n"))
            #expect(try await H.curl(u, pfad + "/10003?format=roh").kopf["content-type"] == "text/x-ssa; charset=utf-8")
            #expect(String(decoding: try await H.curl(u, pfad + "/10003").koerper, as: UTF8.self).contains("00:00:01.000 --> 00:00:02.000\nSchild\n"))
            #expect(String(decoding: try await H.curl(u, pfad + "/10001", ["-H", "Accept: text/vtt"]).koerper, as: UTF8.self).contains("[Musik]"))
            // die eingebettete Spur wie bisher
            #expect(String(decoding: try await H.curl(u, pfad + "/\(innen.spur)").koerper, as: UTF8.self).contains("Eingebettet"))
            #expect(try await H.curl(u, pfad + "/10002?format=bilder").status == 406)
            #expect(try await H.curl(u, pfad + "/10002/bilder/0").status == 406)
            #expect(try await H.curl(u, pfad + "/10005").status == 404)
            #expect(try await H.curl(u, pfad + "/10000").status == 404)

            // Aushandeln: Direktwiedergabe der MKV mit WebVTT, nur SRT, und HLS
            let titel = try Protokoll.decoder.decode(Datei.self, from: Data(try await H.curl(u, "/api/v1/dateien/\(id)").koerper)).titelId
            func aushandeln(_ fk: String) async throws -> Angebot? {
                let a = try await H.curl(u, "/api/v1/wiedergabe/aushandeln", ["-X", "POST", "-H", "content-type: application/json", "--data-binary",
                                                                            #"{"titel_id": "\#(titel)", "faehigkeiten": \#(fk)}"#])
                return try Protokoll.decoder.decode(AushandelnAntwort.self, from: Data(a.koerper)).angebote.first
            }
            let direkt = try #require(try await aushandeln(#"{"container": ["mkv"], "video": ["h264"], "audio": ["aac"], "untertitel": ["webvtt"]}"#))
            #expect(direkt.art == .original && direkt.eignung == .voll)
            #expect(direkt.untertitel?.map(\.spur) == [innen.spur, 10001, 10002, 10003, 10004])
            #expect(direkt.untertitel?.allSatisfy { $0.weg == .webvtt } == true)
            #expect(direkt.untertitel?.dropFirst().map { $0.datei != nil } == [true, true, true, true] && direkt.untertitel?.first?.datei == nil)
            #expect(direkt.untertitel?.first { $0.spur == 10003 }?.erzwungen == true && direkt.untertitel?.first { $0.spur == 10001 }?.sdh == true)
            let srt = try #require(try await aushandeln(#"{"container": ["mkv"], "video": ["h264"], "audio": ["aac"], "untertitel": ["srt"]}"#))
            // nur SRT: die eingebettete Spur eingebettet, die SRT-Dateien im Original; VTT und ASS fehlen ohne Einschraenkung
            #expect(srt.untertitel?.map(\.spur) == [innen.spur, 10002, 10004] && srt.eignung == .voll)
            #expect(srt.untertitel?.map(\.weg) == [.eingebettet, .datei, .datei])
            let hls = try #require(try await aushandeln(#"{"container": ["hls"], "video": ["h264"], "audio": ["aac"]}"#))
            #expect(hls.art == .remux && hls.untertitel?.map(\.spur) == [innen.spur, 10001, 10002, 10003, 10004])

            // MCP wie REST: titel_pruefen nennt die Dateien in der Technik der Fassung
            let p = MCPTests.struktur(try await MCPTests.rufe(u, "titel_pruefen", ["titel_id": titel]))
            let fassung = try #require(((p["titel"] as? [String: Any])?["fassungen"] as? [[String: Any]])?.first)
            let ut = try #require((fassung["technik"] as? [String: Any])?["untertitel"] as? [[String: Any]])
            #expect(ut.compactMap { $0["spur"] as? Int } == liste.map(\.spur))
            #expect(ut.compactMap { $0["datei"] as? String } == liste.compactMap(\.datei))
        }
    }
}
