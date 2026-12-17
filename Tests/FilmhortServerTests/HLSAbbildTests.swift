import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")
private let testmedien = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pruefen/testmedien").standardized.path
private let lovedOnes = FileManager.default.homeDirectoryForCurrentUser.path + "/Testdaten/the-loved-ones.img"

/// HLS-Remux aus Blu-ray-Abbildern ueber die EP-Map (HLS+Abbild.swift, offen.md 47).
@Suite("HLS-Remux aus Abbildern", .enabled(if: ffmpeg != nil && FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")),
       .timeLimit(.minutes(3)))
struct HLSAbbildTests {
    /// Ordner als UDF-Abbild (hdiutil makehybrid).
    static func abbild(_ ordner: String, _ ziel: String) async throws -> String {
        let pfad = ziel + "/disc.iso"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-o", pfad, "-default-volume-name", "TEST", ordner]
        try p.run()
        await p.beendet()
        #expect(p.terminationStatus == 0)
        return pfad
    }

    /// Anzeige der Blu-ray (Server-Sitzung 17): 1920x1080 aus dem Strom des ersten Clips, die CLPI nennt
    /// 16:9 (aspect_ratio 3) fuer den Rueckfall.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: testmedien + "/bdmv-zwei-clips")))
    func anzeigeDerBluray() async throws {
        let o = try HLSTests.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let pfad = try await Self.abbild(testmedien + "/bdmv-zwei-clips", o)
        let groesse = try FileManager.default.attributesOfItem(atPath: pfad)[.size] as! UInt64
        let v = try await Technikleser.lies(pfad: pfad, groesse: groesse).technik.video
        #expect(v?.anzeigeBreite == 1920 && v?.anzeigeHoehe == 1080 && v?.seitenverhaeltnis == "16:9", "\(String(describing: v))")
        let clpi = try Data(contentsOf: URL(fileURLWithPath: testmedien + "/bdmv-zwei-clips/BDMV/CLIPINF/00000.clpi"))
        let ci = try BlurayClipInfo.parse([UInt8](clpi))
        #expect(ci.streams.first { $0.kind == .video }?.aspectRatio == 3)
    }

    /// Zwei Clips in einer Playlist (144 und 96 Bilder, je zwei AC-3-Spuren mit 188 und 126 Rahmen):
    /// alle Bilder und Rahmen, Zeiten ohne Luecke ueber die Clipgrenze.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: testmedien + "/bdmv-zwei-clips")))
    func zweiClips() async throws {
        let o = try HLSTests.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let l = try LokaleDatei(pfad: try await Self.abbild(testmedien + "/bdmv-zwei-clips", o))
        let i = try await HLS.abbildIndex(l, playlist: 0)
        #expect(i.teile?.count == 2 && i.ts == nil)
        #expect(i.ton.map(\.spur.nummer) == [0x1100, 0x1101] && i.ton.allSatisfy { $0.codecs == "ac-3" })
        #expect(i.ton.map(\.spur.sprache) == ["ger", "eng"] || i.ton.map(\.spur.sprache) == ["deu", "eng"], "\(i.ton.map(\.spur.sprache))")
        #expect(Set(i.abschnitte.map(\.teil)) == [0, 1])
        // Grenzen auf Einstiegen; das zweite PlayItem beginnt bei 6,006 s (144 Bilder)
        let zweites = try #require(i.abschnitte.first { $0.teil == 1 })
        #expect(abs(Double(zweites.start) / 1e9 - 6.006) < 0.001)
        let summe = i.abschnitte.map { Double($0.ende - $0.start) / 1e9 }.reduce(0, +)
        #expect(abs(summe - 10.01) < 0.01, "\(summe)")
        #expect(try await HLSStromTests.zaehle(i, "v", l, o) == 240)
        for t in i.ton {
            let n = try await HLSStromTests.zaehle(i, "a\(t.spur.nummer)", l, o)
            // je Clip beginnt der Ton 480 Takte vor IN; der erste Rahmen faellt weg (Ton gilt von IN bis OUT)
            #expect(n == 314 - 2, "Spur \(t.spur.nummer): \(n) Rahmen")
        }
        // Video ohne Sprung: Dauer der zusammengesetzten Spur = 240 Bilder
        let dauer = try await Self.dauer(o + "/v.mp4")
        #expect(abs(dauer - 10.01) < 0.05, "\(dauer)")
    }

    static func dauer(_ pfad: String) async throws -> Double {
        let pr = Process(), aus = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", pfad]
        pr.standardOutput = aus
        try pr.run()
        await pr.beendet()
        return Double(String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    /// Echte Blu-ray (The Loved Ones, 00002.mpls, ein Clip mit 20 GB): Index aus der EP-Map, die
    /// ersten Segmente vollstaendig.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: lovedOnes)))
    func echteBluray() async throws {
        let o = try HLSTests.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let l = try LokaleDatei(pfad: lovedOnes)
        let i = try await HLS.abbildIndex(l, playlist: 2)
        let summe = i.abschnitte.map { Double($0.ende - $0.start) / 1e9 }.reduce(0, +)
        #expect(abs(summe - 5045.874) < 0.01, "\(summe)")
        // Sprache aus der STN-Tabelle der Playlist, nicht "und" aus der PMT
        #expect(!i.ton.isEmpty && i.ton.allSatisfy { $0.spur.sprache.count == 3 && $0.spur.sprache != "und" }, "\(i.ton.map(\.spur.sprache))")
        #expect(i.abschnitte.allSatisfy { Double($0.ende - $0.start) / 1e9 >= 5.9 || $0 == i.abschnitte.last })
        // Drei Segmente Video: Bilder wie EXTINF * Bildrate (24000/1001)
        var b = try HLS.initSegment(i, "v")
        for n in 0..<3 { b += try await HLS.segment(i, "v", n, l) }
        try Data(b).write(to: URL(fileURLWithPath: o + "/v3.mp4"))
        let soll = i.abschnitte.prefix(3).map { Double($0.ende - $0.start) / 1e9 }.reduce(0, +) * 24000 / 1001
        let pr = Process(), aus = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-count_frames", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", o + "/v3.mp4"]
        pr.standardOutput = aus
        try pr.run()
        await pr.beendet()
        let n = Int(String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        #expect(abs(Double(n) - soll) <= 2, "\(n) Bilder, EXTINF ergibt \(soll)")
        for t in i.ton {
            let a = try await HLS.segment(i, "a\(t.spur.nummer)", 1, l)
            #expect(a.count > 10_000, "Spur \(t.spur.nummer)")
        }
    }

    @Test func moeglichFuerBluray() {
        var t = Technik(container: .img, video: .init(codec: .h264, breite: 1920, hoehe: 1080), audio: [AudioSpur(spur: 4352, codec: .ac3)])
        t.playlist = Technik.Playlist(nummer: 800, name: "00800.mpls")
        let d = Datei(id: "dat-1", titelId: "tit-1", art: .img, rolle: .original, speicherorte: [], technik: t)
        #expect(HLS.moeglich(d) && HLS.abbild(d) == 800)
        var dvd = d
        dvd.technik.playlist = Technik.Playlist(nummer: 1, name: "titel-1")
        #expect(HLS.abbild(dvd) == nil && !HLS.moeglich(dvd))
    }
}

/// `/dateien/{id}/titelstrom` und `/hls/` an Abbildern ueber den laufenden Server.
@Suite("Titelstrom ueber HTTP", .enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")
                                          && FileManager.default.fileExists(atPath: testmedien + "/bdmv-zwei-clips")),
       .timeLimit(.minutes(3)))
struct TitelstromHTTPTests {
    typealias H = HTTPTests

    @Test func bluraySowieDVD() async throws {
        try await H.mitServer(quelle: { q in
            for (ordner, name) in [("bdmv-zwei-clips", "zwei.iso"), ("dvd-pal-zwei-kapitel", "dvd.iso")] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                p.arguments = ["makehybrid", "-quiet", "-udf", "-o", q + "/" + name, "-default-volume-name", "T", testmedien + "/" + ordner]
                try await p.laufenLassen()
                #expect(p.terminationStatus == 0)
            }
        }) { u in
            let bd = try #require(u.ids["zwei.iso"]), dvd = try #require(u.ids["dvd.iso"])
            let clips = try ["00000", "00001"].map { Array(try Data(contentsOf: URL(fileURLWithPath: testmedien + "/bdmv-zwei-clips/BDMV/STREAM/\($0).m2ts"))) }
            let ganz = try await H.curl(u, "/api/v1/dateien/\(bd)/titelstrom")
            #expect(ganz.status == 200 && ganz.koerper == clips[0] + clips[1])
            #expect(ganz.kopf["content-type"] == "video/mp2t")
            let n = clips[0].count
            let teil = try await H.curl(u, "/api/v1/dateien/\(bd)/titelstrom", ["-H", "Range: bytes=\(n - 100)-\(n + 99)"])
            #expect(teil.status == 206 && teil.koerper == Array(clips[0].suffix(100) + clips[1].prefix(100)))
            #expect(try await H.curl(u, "/api/v1/dateien/\(bd)/titelstrom", anmelden: false).status == 401)
            // HLS aus dem Abbild
            let master = try await H.curl(u, "/api/v1/dateien/\(bd)/hls/master.m3u8")
            let text = String(decoding: master.koerper, as: UTF8.self)
            #expect(master.status == 200 && text.contains("a4352.m3u8") && text.contains("a4353.m3u8"), "\(text)")
            #expect(try await H.curl(u, "/api/v1/dateien/\(bd)/hls/v-1.m4s").status == 200)
            // ?playlist=: gewaehlte Playlist, in allen URIs weitergereicht; unbekannt 404, keine Zahl 400
            let mitWahl = try await H.curl(u, "/api/v1/dateien/\(bd)/hls/master.m3u8?playlist=0")
            let wahlText = String(decoding: mitWahl.koerper, as: UTF8.self)
            #expect(mitWahl.status == 200 && wahlText.contains("v.m3u8?playlist=0") && wahlText.contains("a4352.m3u8?playlist=0"), "\(wahlText)")
            let vWahl = String(decoding: try await H.curl(u, "/api/v1/dateien/\(bd)/hls/v.m3u8?playlist=0").koerper, as: UTF8.self)
            #expect(vWahl.contains("v-init.mp4?playlist=0") && vWahl.contains("v-0.m4s?playlist=0"))
            #expect(try await H.curl(u, "/api/v1/dateien/\(bd)/hls/v-1.m4s?playlist=0").status == 200)
            #expect(try await H.curl(u, "/api/v1/dateien/\(bd)/hls/master.m3u8?playlist=7").status == 404)
            #expect(try await H.curl(u, "/api/v1/dateien/\(bd)/hls/master.m3u8?playlist=x").status == 400)
            // DVD: die Zellen des Titels aus VTS_01_1.VOB
            let vob = try Data(contentsOf: URL(fileURLWithPath: testmedien + "/dvd-pal-zwei-kapitel/VIDEO_TS/VTS_01_1.VOB"))
            let d = try await H.curl(u, "/api/v1/dateien/\(dvd)/titelstrom")
            #expect(d.status == 200 && d.kopf["content-type"] == "video/mpeg" && d.koerper.count > 0)
            #expect(Data(d.koerper) == vob.prefix(d.koerper.count))
            #expect(try await H.curl(u, "/api/v1/dateien/\(dvd)/hls/master.m3u8").status == 501)
            #expect(try await H.curl(u, "/api/v1/dateien/dat-999/titelstrom").status == 404)
        }
    }
}

/// UHD-Abbild (Auftrag Server 69, Weg 2): das UHD-Testmedium als M2TS in einer Blu-ray-Struktur wie auf der UHD-BD
/// (`pruefen/werkzeuge/bdmv_uhd.py`): HEVC Main10 mit HDR10 unveraendert im fMP4, `VIDEO-RANGE=PQ`, E-AC-3 als `ec-3`,
/// LPCM fehlt und wird im Aushandeln genannt; Titelstrom und Remux stehen beide im Angebot.
@Suite("HLS aus einem UHD-Abbild", .enabled(if: ffmpeg != nil && FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")
                                             && FileManager.default.fileExists(atPath: testmedien + "/hevc10-2160p23976-hdr10.mkv")),
       .timeLimit(.minutes(3)))
struct HLSUHDAbbildTests {
    static func uhdAbbild(_ o: String) async throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", testmedien + "/../werkzeuge/bdmv_uhd.py", o]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        await p.beendet()
        #expect(p.terminationStatus == 0)
        return try await HLSAbbildTests.abbild(o + "/bdmv-uhd", o)
    }

    static func probe(_ pfad: String, _ felder: String) async throws -> String {
        let pr = Process(), aus = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=" + felder, "-of", "csv=p=0", pfad]
        pr.standardOutput = aus
        try pr.run()
        await pr.beendet()
        return String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func uhdAlsHLS() async throws {
        let o = try HLSTests.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let pfad = try await Self.uhdAbbild(o)
        let groesse = try FileManager.default.attributesOfItem(atPath: pfad)[.size] as! UInt64
        let t = try await Technikleser.lies(pfad: pfad, groesse: groesse).technik
        #expect(t.container == .iso && t.playlist?.nummer == 800)
        #expect(t.video?.codec == .hevc && t.video?.breite == 3840 && t.video?.hoehe == 2160 && t.video?.hdr == [.hdr10])
        #expect(t.audio.map(\.codec) == [.eac3, .pcm] && t.audio.map(\.sprache) == ["ger", "eng"], "\(t.audio)")
        let d = Datei(id: "dat-1", titelId: "tit-1", art: .iso, rolle: .original,
                      speicherorte: [Speicherort(id: "ort-1", quelleId: "qu-1", pfad: "disc.iso", erreichbar: true)], technik: t)
        #expect(HLS.moeglich(d) && HLS.abbild(d) == 800)

        let l = try LokaleDatei(pfad: pfad)
        let i = try await HLS.abbildIndex(l, playlist: 800)
        #expect(i.videoCodecs.hasPrefix("hvc1.2.4.L"), "\(i.videoCodecs)")      // Main 10
        #expect(i.ton.map(\.spur.nummer) == [0x1100] && i.ton.first?.codecs == "ec-3" && ["ger", "deu"].contains(i.ton.first?.spur.sprache ?? ""))
        #expect(i.abschnitte.count == 2)
        let master = HLS.master(i, d, zugang: nil, sprachen: ["de"])
        for teil in ["RESOLUTION=3840x2160", "FRAME-RATE=23.976", "VIDEO-RANGE=PQ", "CODECS=\"\(i.videoCodecs),ec-3\"",
                     "LANGUAGE=\"de\"", "DEFAULT=YES", "AVERAGE-BANDWIDTH="] {
            #expect(master.contains(teil), "\(teil) fehlt in\n\(master)")
        }
        // Spitze ueber dem Mittel und nicht unter der Bitrate der Technik (die Bytes des Clips zaehlen ganz)
        let b = try #require(HLS.bandbreite(i))
        #expect(b.spitze >= b.mittel && Double(b.mittel) > Double(t.bitrate ?? 0) * 0.8, "\(b) gegen \(String(describing: t.bitrate))")

        // Video unveraendert: alle 240 Bilder, HEVC Main 10, PQ und BT.2020 aus dem SPS
        #expect(try await HLSStromTests.zaehle(i, "v", l, o) == 240)
        let v = try await Self.probe(o + "/v.mp4", "codec_name,profile,pix_fmt,color_transfer,color_primaries,codec_tag_string")
        #expect(v == "hevc,Main 10,hvc1,yuv420p10le,smpte2084,bt2020", "\(v)")
        let n = try await HLSStromTests.zaehle(i, "a4352", l, o)
        #expect((311...314).contains(n), "\(n) E-AC-3-Rahmen")

        // Aushandeln: Titelstrom zuerst, Remux daneben; LPCM (eng) fehlt im HLS
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], HLSAbbildAngebotTests.app, sprachen: ["de"], hls: HLS.moeglich,
                                   hlsOhneTon: HLS.moeglichOhneTon, innen: { _ in .init(pfad: "titelstrom", container: .m2ts) })
        #expect(a.angebote.map(\.art) == [.abbildInhalt, .remux])
        let r = try #require(a.angebote.last)
        #expect(r.hdrEffektiv == .hdr10 && r.audio?.map(\.spur) == [4352] && r.playlist == 800)
        #expect(r.einschraenkungen?.contains { $0.textCode == "ton_fehlt_hls" && $0.textWerte?["sprache"] == .text("eng") } == true)
    }
}
