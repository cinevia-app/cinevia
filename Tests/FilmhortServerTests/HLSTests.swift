@testable import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")

/// HLS-Remux gegen eine mit ffmpeg erzeugte MKV (H.264 mit B-Bildern, AC-3, E-AC-3 5.1, AAC, 20 s).
@Suite("HLS-Remux", .enabled(if: ffmpeg != nil), .timeLimit(.minutes(3)))
struct HLSTests {
    /// Hauptversion von ffmpeg ("ffmpeg version 6.1.1-3ubuntu5 ..." -> 6); unbekannt: 99.
    static func ffmpegHaupt() async throws -> Int {
        let p = Process(), aus = Pipe()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-version"]
        p.standardOutput = aus
        try p.run()
        await p.beendet()
        let text = String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let m = text.firstMatch(of: /ffmpeg version n?(\d+)\./) else { return 99 }
        return Int(m.1) ?? 99
    }

    static func ff(_ args: [String]) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-y"] + args
        try p.run()
        await p.beendet()
        #expect(p.terminationStatus == 0)
    }

    /// Ton 256 Abtastwerte kuerzer als 20 s (`atrim`): ffmpeg 9.1 fuellt nach dem Vorlauf des AC-3-Encoders einen Rahmen
    /// mehr auf (626 statt 625); so sind es in jeder Fassung 625 (AC-3/E-AC-3) und 939 (AAC).
    static func testfilm(_ ordner: String) async throws -> String {
        let pfad = ordner + "/Testfilm (2024).mkv"
        try await ff(["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24000/1001", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                "-t", "20", "-map", "0", "-map", "1", "-map", "1", "-map", "1", "-c:v", "libx264", "-g", "48", "-bf", "3", "-pix_fmt", "yuv420p",
                "-c:a:0", "ac3", "-c:a:1", "eac3", "-ac:a:1", "6", "-c:a:2", "aac", "-af", "atrim=end_sample=959744",
                "-metadata:s:a:0", "language=ger", "-metadata:s:a:1", "language=eng", "-metadata:s:a:2", "language=fra", pfad])
        return pfad
    }

    static func ordner() throws -> String {
        let o = NSTemporaryDirectory() + "hls-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: o, withIntermediateDirectories: true)
        return o
    }

    /// Box-Inhalt `typ` (erste Fundstelle) in MP4-Bytes.
    static func box(_ typ: String, in b: [UInt8]) -> [UInt8]? {
        let t = Array(typ.utf8)
        guard b.count > 8 else { return nil }
        for i in 4..<(b.count - 4) where Array(b[i..<(i + 4)]) == t {
            let g = Int(b[i - 4]) << 24 | Int(b[i - 3]) << 16 | Int(b[i - 2]) << 8 | Int(b[i - 1])
            guard g >= 8, i - 4 + g <= b.count else { continue }
            return Array(b[(i + 4)..<(i - 4 + g)])
        }
        return nil
    }

    /// Server-Sitzung 45 (Auftrag 39 Punkt 3): der Index bleibt ueber den Leerlauf, der naechste Start baut ihn nicht neu.
    @Test func indexBleibtUeberDenLeerlauf() async throws {
        let o = try Self.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let pfad = try await Self.testfilm(o)
        let g = try #require(Posix.info(pfad))
        let a = HLS.Ablage()
        let erst = try await a.index(pfad, groesse: g.groesse, geaendert: 1)
        let jetzt = Anfragegrenze.uhr()
        #expect(await a.leeren(nachLeerlauf: 300, jetzt: jetzt + 3600) == 0)
        let s = try #require(await a.speicherstaende(jetzt: jetzt + 3600).first)
        #expect(s.eintraege == 1 && (s.bytes ?? 0) > 0 && (s.bytes ?? 0) < 64 << 10)
        // aus der Ablage: auch nach dem Loeschen der Datei derselbe Index (kein neues Lesen)
        try FileManager.default.removeItem(atPath: pfad)
        let wieder = try await a.index(pfad, groesse: g.groesse, geaendert: 1)
        #expect(wieder.abschnitte == erst.abschnitte)
    }

    @Test func indexSegmenteUndRahmen() async throws {
        let o = try Self.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let pfad = try await Self.testfilm(o)
        let l = try LokaleDatei(pfad: pfad)
        let i = try await HLS.index(l)
        #expect(i.ton.map(\.codecs) == ["ac-3", "ec-3", "mp4a.40.2"] && i.ton.map(\.spur.nummer) == [2, 3, 4])
        #expect(i.videoCodecs.hasPrefix("avc1.64"))
        // Schluesselbild alle 48 Bilder (2,002 s): Abschnitte ab 0, 6,006, 12,012, 18,018 s
        #expect(i.abschnitte.map { i.ns($0.start) / 1_000_000 } == [0, 6006, 12012, 18018])
        #expect((20000...20030).contains(i.abschnitte.last.map { i.ns($0.ende) / 1_000_000 } ?? 0))

        // Alle Bilder und Rahmen genau einmal: Segmente aneinandergehaengt mit ffprobe zaehlen
        func zaehle(_ praefix: String) async throws -> Int {
            var b = try HLS.initSegment(i, praefix)
            for n in i.abschnitte.indices { b += try await HLS.segment(i, praefix, n, l) }
            let p = o + "/\(praefix).mp4"
            try Data(b).write(to: URL(fileURLWithPath: p))
            let pr = Process(), aus = Pipe()
            pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
            pr.arguments = ["-v", "error", "-count_frames", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", p]
            pr.standardOutput = aus
            try pr.run()
            await pr.beendet()
            // AC-3 haengt ein leeres Feld an ("625,")
            let text = String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return Int(text.split(whereSeparator: { $0 == "," || $0.isNewline }).first ?? "") ?? -1
        }
        #expect(try await zaehle("v") == 480)       // 20 s * 23,976
        #expect(try await zaehle("a2") == 625)      // AC-3, 1536 Proben
        #expect(try await zaehle("a3") == 625)      // E-AC-3
        #expect(try await zaehle("a4") == 939)      // AAC, 1024 Proben

        // dac3 und dec3 wie ffmpeg sie in MP4 schreibt
        try await Self.ff(["-i", pfad, "-map", "0:1", "-c", "copy", o + "/ac3.mp4"])
        try await Self.ff(["-i", pfad, "-map", "0:2", "-c", "copy", o + "/eac3.mp4"])
        let ac3 = Array(try Data(contentsOf: URL(fileURLWithPath: o + "/ac3.mp4")))
        let eac3 = Array(try Data(contentsOf: URL(fileURLWithPath: o + "/eac3.mp4")))
        #expect(Self.box("dac3", in: try HLS.initSegment(i, "a2")) == Self.box("dac3", in: ac3))
        let unser = try #require(Self.box("dec3", in: try HLS.initSegment(i, "a3"))), ihr = try #require(Self.box("dec3", in: eac3))
        // data_rate (13 Bit) und die Angaben zum Teilstrom; bsmod liest ffmpeg tiefer aus dem Rahmen. ffmpeg 6.1.1
        // (Ubuntu 24.04) schrieb dec3 anders (mit 6.1.7 nicht nachzustellen): dort nur fscod, bsid, acmod und lfeon.
        if try await Self.ffmpegHaupt() >= 7 {
            #expect(unser.count == ihr.count && unser[0] == ihr[0] && unser[1] & 0xF8 == ihr[1] & 0xF8 && unser[2] == ihr[2] && unser[3] & 0x1F == ihr[3] & 0x1F)
        } else {
            #expect(unser.count >= 5 && ihr.count >= 5 && unser[2] & 0xFE == ihr[2] & 0xFE && unser[3] & 0x0F == ihr[3] & 0x0F, "\(unser) \(ihr)")
        }

        // Playlists
        let m = HLS.master(i, Datei(id: "dat-1", titelId: "tit-1", art: .mkv, rolle: .original, speicherorte: [],
                                    technik: Technik(dauer: 20, bitrate: 1_000_000, container: .mkv,
                                                     video: .init(codec: .h264, breite: 640, hoehe: 360, bildrate: 23.976, hdr: []))),
                           zugang: "z1_x")
        #expect(m.contains(#"LANGUAGE="de""#) && m.contains(#"URI="a2.m3u8?zugang=z1_x""#) && m.contains(#"CODECS="\#(i.videoCodecs),ec-3",AUDIO="ton-ec-3""#))
        #expect(m.contains("VIDEO-RANGE=SDR") && m.contains("FRAME-RATE=23.976"))
        let v = HLS.playlist(i, praefix: "v", zugang: nil)
        #expect(v.contains("#EXT-X-MAP:URI=\"v-init.mp4\"") && v.contains("#EXTINF:6.006,\nv-0.m4s\n") && v.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    @Test func standardTonNachSprache() {
        func ton(_ sprache: String, standard: Bool = false) -> HLS.Tonspur {
            var m = MatroskaSpur()
            m.sprache = sprache
            m.standard = standard
            return HLS.Tonspur(spur: m, codec: .ac3, probenJeRahmen: 1536, eintrag: [], codecs: "ac-3")
        }
        let l = [ton("eng", standard: true), ton("ger"), ton("fre")]
        #expect(HLS.standardTon(l, sprachen: ["de"]) == 1)
        #expect(HLS.standardTon(l, sprachen: ["it", "fr-CA"]) == 2)
        #expect(HLS.standardTon(l, sprachen: []) == 0)
        #expect(HLS.standardTon([ton("ger"), ton("eng", standard: true)], sprachen: ["ja"]) == 1)
    }

    @Test func namenUndCodecs() {
        #expect(HLS.teil("master.m3u8") == .master && HLS.teil("a3.m3u8") == .playlist("a3"))
        #expect(HLS.teil("v-init.mp4") == .initSegment("v") && HLS.teil("a12-140.m4s") == .segment("a12", 140))
        #expect(HLS.teil("v-x.m4s") == nil && HLS.teil("x.ts") == nil)
        // hvcC Main 10, Level 5.1, High Tier aus: Profil 2, Kompatibilitaet 0x20000000, Constraint 0xB0
        var hvcc = [UInt8](repeating: 0, count: 23)
        hvcc[1] = 0x22; hvcc[2] = 0x20; hvcc[6] = 0xB0; hvcc[12] = 153
        #expect(HLS.hevcCodecs(hvcc) == "hvc1.2.4.H153.B0")
        #expect(String(format3: 6.006) == "6.006" && String(format3: 6) == "6" && String(format3: 23.976) == "23.976" && String(format3: 0.5) == "0.5")
        #expect(Sprachcode.normalisiere("deu") == "ger" && Sprachcode.normalisiere("en-US") == "eng" && Sprachcode.gleich("fre", "fr"))
        #expect(Sprachcode.zweiBuchstaben("ger") == "de" && Sprachcode.zweiBuchstaben("wel") == "cy")
        #expect(AC3.asc(abtastrate: 48000, kanaele: 2) == [0x11, 0x90])
    }
}
