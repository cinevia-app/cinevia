import Foundation
import Testing
@testable import FilmhortKern

/// Lose Stroeme (M2TS, TS, VOB) gegen ffprobe fuer die Testdaten der App, dazu die Sollwerte der
/// synthetischen Testmedien (pruefen/testmedien.sh erzeugt sie; ohne die Dateien entfallen die Faelle).
@Suite("Lose Stroeme")
struct StromTests {
    static let testmedien = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../pruefen/testmedien").standardized.path
    static let endungen = ["m2ts", "mts", "ts", "vob", "mpg"]

    static let dateien: [String] = {
        let fm = FileManager.default
        let app = MatroskaTests.appDaten
        let extra = (ProcessInfo.processInfo.environment["STROM_DATEIEN"] ?? "").split(separator: ":").map(String.init)
        return ((try? fm.contentsOfDirectory(atPath: app)) ?? [])
            .filter { endungen.contains(($0 as NSString).pathExtension.lowercased()) }.map { app + "/" + $0 }.sorted()
            + extra.filter { fm.fileExists(atPath: $0) }
    }()

    static let sollwerte: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: testmedien)) ?? [])
        .filter { $0.hasSuffix("-m2ts.soll.json") }.map { testmedien + "/" + $0 }
        .filter { FileManager.default.fileExists(atPath: $0.replacingOccurrences(of: ".soll.json", with: ".m2ts")) }.sorted()

    static let formate: [String: String] = [
        "h264": "h264", "hevc": "hevc", "mpeg2video": "mpeg2", "mpeg1video": "mpeg1", "vc1": "vc1",
        "ac3": "ac3", "eac3": "eac3", "dts": "dts", "truehd": "truehd", "pcm_bluray": "pcm", "pcm_dvd": "pcm",
        "mp2": "mp2", "aac": "aac", "hdmv_pgs_subtitle": "pgs", "dvd_subtitle": "vobsub", "dvb_subtitle": "dvbsub",
    ]

    static func rate(_ s: String?) -> Double? {
        guard let s, let i = s.firstIndex(of: "/"), let z = Double(s[..<i]), let n = Double(s[s.index(after: i)...]), n > 0 else { return nil }
        return z / n
    }

    @Test(.enabled(if: MatroskaTests.ffprobe != nil && !dateien.isEmpty), arguments: dateien)
    func gegenFfprobe(_ pfad: String) async throws {
        let name = (pfad as NSString).lastPathComponent
        let k = try #require(try await Strom.kopf(try LokaleDatei(pfad: pfad)), "\(name): kein Strom erkannt")
        let p = try MatroskaTests.probe(pfad)
        let streams = (p["streams"] as? [[String: Any]] ?? []).filter { Self.formate[$0["codec_name"] as? String ?? ""] != nil }
        #expect(k.spuren.count == streams.count, "\(name): \(k.spuren.map(\.format)) gegen \(streams.map { $0["codec_name"]! })")
        for (s, f) in zip(k.spuren, streams) {
            let hd = (f["profile"] as? String ?? "").contains("HD")
            #expect(s.format == (hd && f["codec_name"] as? String == "dts" ? "dtshd" : Self.formate[f["codec_name"] as! String]),
                    "\(name) \(s.kennung): \(s.format)")
            let id = Int((f["id"] as? String ?? "").dropFirst(2), radix: 16)
            // ffprobe nennt im Programmstrom 0x1E0 fuer Video, 0x80 fuer private_stream_1
            #expect(s.kennung == id || s.kennung | 0x100 == id, "\(name): Kennung \(s.kennung) gegen \(id ?? -1)")
            if let w = f["width"] as? Int {
                #expect(s.video?.breite == w && s.video?.hoehe == f["height"] as? Int, "\(name): \(String(describing: s.video))")
                if let r = Self.rate(f["avg_frame_rate"] as? String), let b = s.video?.bildrate {
                    #expect(abs(b - r) / r < 0.002, "\(name): Bildrate \(b) gegen \(r)")
                } else { Issue.record("\(name): keine Bildrate") }
                if f["color_transfer"] as? String == "smpte2084" { #expect(s.video?.transfer == 16) }
            }
            if let c = f["channels"] as? Int { #expect(s.kanaele == c, "\(name) \(s.kennung): \(s.kanaele ?? -1) Kanaele, ffprobe \(c)") }
            let sprache = (f["tags"] as? [String: String])?["language"]
            #expect(s.sprache == sprache, "\(name) \(s.kennung): Sprache")
        }
        let dauer = Double((p["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
        #expect(abs((k.dauer ?? 0) - dauer) < 0.1, "\(name): Dauer \(k.dauer ?? -1) gegen \(dauer)")
    }

    @Test(.enabled(if: !sollwerte.isEmpty), arguments: sollwerte)
    func gegenSollwerte(_ soll: String) async throws {
        let s = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: soll))) as! [String: Any]
        let k = try #require(try await Strom.kopf(try LokaleDatei(pfad: soll.replacingOccurrences(of: ".soll.json", with: ".m2ts"))))
        #expect(k.format == .transportstrom(paket: 192))
        #expect(abs((k.dauer ?? 0) - (s["dauer"] as! Double)) < 0.05, "Dauer \(k.dauer ?? -1)")
        let v = s["video"] as! [String: Any]
        let kv = try #require(k.spuren.first { $0.art == .video })
        #expect(kv.format == v["codec"] as? String)
        #expect(kv.video?.breite == v["breite"] as? Int && kv.video?.hoehe == v["hoehe"] as? Int)
        #expect(kv.video?.bildrate == v["bildrate_wert"] as? Double)
        #expect(kv.video?.zeilensprung == (v["abtastung"] as? String == "zeilensprung"))
        #expect(kv.video?.bittiefe == v["bittiefe"] as? Int)
        let ton = k.spuren.filter { $0.art == .audio }
        let sollTon = s["audio"] as! [[String: Any]]
        #expect(ton.map(\.format) == sollTon.map { $0["codec"] as! String })
        #expect(ton.map(\.kanaele) == sollTon.map { $0["kanaele"] as? Int })
        #expect(ton.map(\.sprache) == sollTon.map { $0["sprache_datei"] as? String })
    }

    @Test func keinStrom() async throws {
        #expect(try await Strom.kopf(Speicherleser([UInt8](repeating: 0x47, count: 100))) == nil)
        #expect(try await Strom.kopf(Speicherleser(Array("kein Strom, nur Text".utf8) + [UInt8](repeating: 0, count: 500))) == nil)
    }

    static func hex(_ s: String) -> [UInt8] {
        stride(from: 0, to: s.count, by: 2).map { i in UInt8(s.dropFirst(i).prefix(2), radix: 16)! }
    }

    /// Koepfe aus echten Blu-ray-Clips (am Pi ueber `/inhalt` geholt): Blade Runner Final Cut
    /// (TrueHD 5.1), Alien: Covenant (DTS-HD MA 7.1 mit 5.1-Kern, DTS 5.1).
    @Test func dtsUndTrueHD() {
        #expect(Strom.truehdKanaele(Self.hex("f8726fba0057a00f")) == 6)
        #expect(Strom.truehdKanaele(Self.hex("f8726fba0007804f")) == 8)      // 7.1, gebaut
        let exss = Self.hex("645820250003e00e7800808014c1c05f01ed4f0040200a78000000002000454c41a2954700c35311")
        #expect(Strom.exssKanaele(exss) == 8)
        #expect(Strom.dtsKernKanaele(Self.hex("7ffe8001fc3c3ff275e0053b80098c63")) == 6)
        #expect(Strom.dtsKanaele(Self.hex("7ffe8001fc3c3ff275e0053b80098c63") + [0, 0] + exss) == 8)
    }

    /// Nur die Kanalzahl je PID gegen ffprobe (erster Eintrag je PID: bei TrueHD nennt ffprobe den
    /// AC-3-Kern als zweiten Strom derselben PID). Fuer Clips mit VC-1 oder vielen Spuren aus `KANAL_DATEIEN`.
    @Test(.enabled(if: MatroskaTests.ffprobe != nil), arguments: (ProcessInfo.processInfo.environment["KANAL_DATEIEN"] ?? "")
        .split(separator: ":").map(String.init).filter { FileManager.default.fileExists(atPath: $0) })
    func kanaeleWieFfprobe(_ pfad: String) async throws {
        let k = try #require(try await Strom.kopf(try LokaleDatei(pfad: pfad)))
        var soll: [Int: Int] = [:]
        for f in (try MatroskaTests.probe(pfad)["streams"] as? [[String: Any]] ?? []) {
            if let id = Int((f["id"] as? String ?? "").dropFirst(2), radix: 16), let c = f["channels"] as? Int, soll[id] == nil { soll[id] = c }
        }
        for s in k.spuren where s.art == .audio { #expect(s.kanaele == soll[s.kennung], "\(s.kennung) \(s.format): \(s.kanaele ?? -1) statt \(soll[s.kennung] ?? -1)") }
    }

    /// Weicher Pulldown in den VOBs der App-Testdaten; harter und echte Halbbilder sind keiner.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: MatroskaTests.appDaten + "/ntsc_pulldown.vob")))
    func pulldownInVOB() async throws {
        func p(_ n: String) async throws -> Bool? {
            try await Strom.kopf(try LokaleDatei(pfad: MatroskaTests.appDaten + "/" + n))?.spuren.first?.video?.pulldown
        }
        #expect(try await p("ntsc_pulldown.vob") == true)
        #expect(try await p("ntsc_hardtelecine.vob") == false)
        #expect(try await p("ntsc_halbbilder.vob") == false)
        #expect(try await p("ntsc_2997.vob") == false)
    }

    @Test func picStructAusSEI() {
        // SEI pic_timing ohne HRD: Nutzlast 1 Byte, pic_struct 5 (oben, unten, oben) in den oberen 4 Bit
        let sei: [UInt8] = [0, 0, 1, 0x06, 0x01, 0x01, 0x50, 0x80]
        #expect(Strom.picStruct(sei, Strom.H264Zeit(picStruct: true)) == 5)
        #expect(Strom.picStruct(sei, Strom.H264Zeit(picStruct: false)) == nil)
        #expect(Strom.pulldown(drei: 12, alle: 24) == true && Strom.pulldown(drei: 0, alle: 24) == false && Strom.pulldown(drei: 3, alle: 6) == nil)
    }

    @Test func ac3Kanaele() {
        // A/52-Kopf: 5.1 (acmod 7, lfeon) und Stereo (acmod 2 mit dsurmod)
        #expect(Strom.ac3Kanaele([0x0B, 0x77, 0, 0, 0x1C, 0x40, 0xE1, 0x00, 0, 0]) == 6)
        #expect(Strom.ac3Kanaele([0x0B, 0x77, 0, 0, 0x1C, 0x40, 0x43, 0x00, 0, 0]) == 2)
    }
}
