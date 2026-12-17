import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")

/// HLS-Remux aus TS und M2TS (offen.md 43): derselbe Testfilm wie in `HLSTests`, als Transportstrom.
/// Ganz gelesen (genaue Grenzen) und mit der Schaetzung nach Bytes (Schluesselbild beim Abruf).
@Suite("HLS-Remux aus TS und M2TS", .enabled(if: ffmpeg != nil), .timeLimit(.minutes(3)))
struct HLSStromTests {
    static func strom(_ ordner: String, m2ts: Bool) async throws -> String {
        let pfad = ordner + (m2ts ? "/Testfilm (2024).m2ts" : "/Testfilm (2024).ts")
        try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24000/1001", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                         "-t", "20", "-map", "0", "-map", "1", "-map", "1", "-map", "1", "-c:v", "libx264", "-g", "48", "-bf", "3", "-pix_fmt", "yuv420p",
                         "-c:a:0", "ac3", "-c:a:1", "eac3", "-ac:a:1", "6", "-c:a:2", "aac", "-af", "atrim=end_sample=959744",
                         "-metadata:s:a:0", "language=ger", "-metadata:s:a:1", "language=eng", "-metadata:s:a:2", "language=fra",
                         "-f", "mpegts"] + (m2ts ? ["-mpegts_m2ts_mode", "1"] : []) + [pfad])
        return pfad
    }

    static func zaehle(_ i: HLS.Index, _ praefix: String, _ l: any Bereichsleser, _ o: String) async throws -> Int {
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
        let text = String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Int(text.split(whereSeparator: { $0 == "," || $0.isNewline }).first ?? "") ?? -1
    }

    @Test(arguments: [(false, false), (true, false), (true, true)])
    func alleBilderUndRahmen(_ m2ts: Bool, _ geschaetzt: Bool) async throws {
        let o = try HLSTests.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let l = try LokaleDatei(pfad: try await Self.strom(o, m2ts: m2ts))
        let i = try await HLS.tsIndex(l, ganzBis: geschaetzt ? 0 : HLS.ganzBis)
        #expect(i.ts != nil && i.videoCodecs.hasPrefix("avc1.64"))
        // AAC schreibt ffmpeg im M2TS-Modus als stream_type 0x06 ohne Deskriptor; das erkennt der Leser nicht
        #expect(i.ton.map(\.codecs) == (m2ts ? ["ac-3", "ec-3"] : ["ac-3", "ec-3", "mp4a.40.2"]))
        let pids = i.ton.map(\.spur.nummer)
        if geschaetzt {
            #expect(i.abschnitte.count == 3)
        } else {
            // Schluesselbild alle 48 Bilder: Grenzen bei 0, 6,006, 12,012, 18,018 s
            #expect(i.abschnitte.map { i.ns($0.start) / 1_000_000 } == [0, 6006, 12012, 18018])
        }
        #expect(try await Self.zaehle(i, "v", l, o) == 480)
        #expect(try await Self.zaehle(i, "a\(pids[0])", l, o) == 625)
        #expect(try await Self.zaehle(i, "a\(pids[1])", l, o) == 625)
        if !m2ts { #expect((938...940).contains(try await Self.zaehle(i, "a\(pids[2])", l, o))) }
        let master = HLS.master(i, Datei(id: "dat-1", titelId: "tit-1", art: .m2ts, rolle: .original, speicherorte: [],
                                         technik: Technik(container: .m2ts)), zugang: nil)
        #expect(master.contains("a\(pids[0]).m3u8") && master.contains("CODECS=\"avc1.64"))
    }

    @Test func moeglichFuerM2TS() {
        let d = Datei(id: "dat-1", titelId: "tit-1", art: .m2ts, rolle: .original, speicherorte: [],
                      technik: Technik(container: .m2ts, video: .init(codec: .h264, breite: 1920, hoehe: 1080),
                                       audio: [AudioSpur(spur: 4352, codec: .ac3)]))
        #expect(HLS.moeglich(d))
    }

    /// Echte Stroeme: App-Testdaten, Testmedien und was `HLS_STROEME` nennt (durch `:` getrennt, etwa
    /// ein Blu-ray-Clip vom Pi ueber `/inhalt`, auch abgeschnitten).
    static let echte: [String] = {
        let app = FileManager.default.homeDirectoryForCurrentUser.path + "/Projekte/filmhort-app/Testdaten"
        let medien = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pruefen/testmedien").standardized.path
        var r = ["h264_ac3.m2ts", "h264_ac3_dvb.ts", "hevc10_hdr10_ac3_eac3.m2ts"].map { app + "/" + $0 }
            + ["h264-1080p23976-sdr-m2ts.m2ts", "h264-1080i2997-pulldown-m2ts.m2ts"].map { medien + "/" + $0 }
        r += (ProcessInfo.processInfo.environment["HLS_STROEME"] ?? "").split(separator: ":").map(String.init)
        return r.filter { FileManager.default.fileExists(atPath: $0) }
    }()

    /// Pakete je PID laut ffprobe (ohne Dekodieren).
    static func pakete(_ pfad: String) async throws -> [Int: Int] {
        let pr = Process(), aus = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-count_packets", "-show_entries", "stream=id,nb_read_packets", "-of", "csv=p=0", pfad]
        pr.standardOutput = aus
        try pr.run()
        await pr.beendet()
        var r: [Int: Int] = [:]
        for z in String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n") {
            let t = z.split(separator: ",")
            if t.count >= 2, let id = Int(t[0].dropFirst(2), radix: 16), let n = Int(t[1]) { r[id] = n }
        }
        return r
    }

    @Test(.enabled(if: !echte.isEmpty), arguments: echte)
    func echterStrom(_ pfad: String) async throws {
        let o = try HLSTests.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let l = try LokaleDatei(pfad: pfad)
        let soll = try await Self.pakete(pfad)
        for geschaetzt in [false, true] where !geschaetzt || l.groesse > 20 << 20 || pfad.contains("testmedien") {
            let i = try await HLS.tsIndex(l, ganzBis: geschaetzt ? 0 : HLS.ganzBis)
            let name = (pfad as NSString).lastPathComponent + (geschaetzt ? " (geschaetzt)" : "")
            let v = try await Self.zaehle(i, "v", l, o)
            let vs = soll[Int(i.video.nummer)] ?? -1
            #expect(abs(v - vs) <= 2, "\(name): \(v) Bilder, Quelle \(vs)")
            for t in i.ton {
                let n = try await Self.zaehle(i, "a\(t.spur.nummer)", l, o)
                let s = soll[Int(t.spur.nummer)] ?? -1
                // vor dem ersten Schluesselbild faellt Ton weg (hoechstens eine halbe Sekunde)
                #expect(n <= s + 2 && n >= s - 20, "\(name) Spur \(t.spur.nummer) \(t.codecs): \(n) Rahmen, Quelle \(s)")
            }
        }
    }
}
