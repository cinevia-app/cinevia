import Foundation
import Testing
@testable import FilmhortKern

/// MP4-Kopf gegen ffprobe. Die MP4s entstehen im Test mit ffmpeg aus den Matroska-Testdaten der App
/// (Remux ohne Neukodieren, also gleiche Spuren, Bildrate und Farbe), dazu Faelle mit Fragmenten,
/// moov am Ende und MOV.
@Suite("MP4-Kopf")
struct MP4Tests {
    static let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    static let quellen = ["h264_aac.mkv", "hevc10_hdr10_ac3_aac_eac3.mkv", "hevc10_hdr10_2160p_ac3.mkv", "mpeg2_ac3.mkv"]
        .map { MatroskaTests.appDaten + "/" + $0 }.filter { FileManager.default.fileExists(atPath: $0) }

    static func ffmpeg(_ argumente: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-y"] + argumente
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0, "ffmpeg \(argumente.joined(separator: " "))")
    }

    static func mitTemp<T>(_ arbeit: (String) async throws -> T) async throws -> T {
        let v = FileManager.default.temporaryDirectory.appendingPathComponent("mp4-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        return try await arbeit(v)
    }

    static func zahl(_ s: String?) -> Double? {
        guard let s else { return nil }
        let t = s.split(separator: "/")
        if t.count == 2, let a = Double(t[0]), let b = Double(t[1]), b > 0 { return a / b }
        return Double(s)
    }

    static let formate: [String: Set<String>] = [
        "h264": ["avc1", "avc3"], "hevc": ["hvc1", "hev1", "dvh1", "dvhe"], "mpeg2video": ["mp4v", "xd5b", "mx5p", "hdv6", "m2v1", "xdvc"],
        "aac": ["mp4a"], "ac3": ["ac-3"], "eac3": ["ec-3"], "mov_text": ["tx3g"],
    ]

    @Test(.enabled(if: ffmpeg != nil && MatroskaTests.ffprobe != nil && !quellen.isEmpty), arguments: quellen)
    func gegenFFprobe(quelle: String) async throws {
        try await Self.mitTemp { v in
            for (endung, extra) in [("mp4", ["-movflags", "+faststart"]), ("mov", []), ("frag.mp4", ["-movflags", "frag_keyframe+empty_moov+delay_moov"])] {
                let ziel = v + "/t.\(endung)"
                // Untertitel als mov_text (Text) oder weglassen (PGS geht nicht in MP4)
                let tag = quelle.contains("hevc") && endung != "mov" ? ["-tag:v:0", "hvc1"] : []
                try Self.ffmpeg(["-i", quelle, "-map", "0:v", "-map", "0:a", "-c", "copy"] + tag + extra + [ziel])
                let k = try await MP4.kopf(try LokaleDatei(pfad: ziel))
                let soll = try MatroskaTests.probe(ziel)
                // ffmpeg legt eine Kapitelspur an (bin_data); die zaehlt der Leser als Kapitel.
                let streams = (soll["streams"] as? [[String: Any]] ?? []).filter { ($0["codec_type"] as? String) != "data" }
                let wo = "\((quelle as NSString).lastPathComponent) als \(endung)"
                let echte = k.spuren.filter { if case .sonstige = $0.art { return false } else { return true } }
                #expect(echte.count == streams.count, "\(wo): \(echte.count) Spuren, ffprobe \(streams.count)")
                for (s, f) in zip(echte, streams) {
                    let codec = f["codec_name"] as? String ?? "?"
                    if let erlaubt = Self.formate[codec] { #expect(erlaubt.contains(s.format), "\(wo): \(s.format) gegen \(codec)") }
                    let sprache = (f["tags"] as? [String: Any])?["language"] as? String ?? "und"
                    #expect(s.sprache == sprache, "\(wo) Spur \(s.nummer): Sprache \(s.sprache) gegen \(sprache)")
                    switch f["codec_type"] as? String {
                    case "video":
                        #expect(s.art == .video)
                        #expect(s.video?.breite == f["width"] as? Int && s.video?.hoehe == f["height"] as? Int, "\(wo): Aufloesung")
                        if let r = Self.zahl(f["avg_frame_rate"] as? String), let ist = s.bildrate, endung != "frag.mp4" {
                            #expect(abs(ist - r) < 0.01, "\(wo): Bildrate \(ist) gegen \(r)")
                        }
                        if let t = f["color_transfer"] as? String {
                            #expect((t == "smpte2084") == (s.video?.transfer == 16), "\(wo): Transfer \(t) gegen \(s.video?.transfer ?? -1)")
                        }
                    case "audio":
                        #expect(s.art == .audio)
                        #expect(s.audio?.kanaele == f["channels"] as? Int || s.format == "ec-3" || s.format == "ac-3",
                                "\(wo): Kanaele \(s.audio?.kanaele ?? -1) gegen \(f["channels"] ?? "?")")
                        if s.format == "mp4a" { #expect(s.audio?.objektTyp == 0x40, "\(wo): AAC objectType") }
                    default: break
                    }
                }
                if endung != "frag.mp4", let d = Self.zahl((soll["format"] as? [String: Any])?["duration"] as? String), let ist = k.dauer {
                    #expect(abs(ist - d) < 0.1, "\(wo): Dauer \(ist) gegen \(d)")
                }
            }
        }
    }

    @Test func keinMP4UndAbgeschnitten() async throws {
        await #expect(throws: MP4Fehler.keinMP4) { try await MP4.kopf(Speicherleser(Array("Hallo Welt, kein MP4".utf8))) }
        // ftyp, dann nichts: kein moov
        let ftyp: [UInt8] = [0, 0, 0, 16] + Array("ftypisom".utf8) + [0, 0, 2, 0]
        await #expect(throws: MP4Fehler.ohneMoov) { try await MP4.kopf(Speicherleser(ftyp)) }
        // moov mit kaputtem Kind: Fehler, kein Absturz
        let moov: [UInt8] = [0, 0, 0, 16] + Array("moov".utf8) + [0, 0, 0, 99] + Array("trak".utf8)
        await #expect(throws: MP4Fehler.self) { try await MP4.kopf(Speicherleser(ftyp + moov)) }
        #expect(MP4.sprache(0x15C7) == "eng" && MP4.sprache(0x10B5) == "deu" && MP4.sprache(0x7FFF) == "und")
        #expect(MP4.sprache(0) == "eng" && MP4.sprache(1) == "fra" && MP4.sprache(999) == "und")   // Mac-Codes (MOV)
    }

    /// Kapitel mit Zeiten und Namen: ffmpeg schreibt in MP4 und MOV eine Kapitelspur (`chap`), in MP4
    /// dazu Nero `chpl`; Sollwerte aus ffprobe. Ohne Kapitelspur (hier entfernt) bleibt `chpl`.
    @Test(.enabled(if: ffmpeg != nil)) func kapitelMitZeiten() async throws {
        try await Self.mitTemp { v in
            try ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=2500\ntitle=Anfang\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=2500\nEND=6000\ntitle=Mitte \u{e4}\u{f6}\u{fc}\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=6000\nEND=8000\ntitle=Ende\n"
                .write(toFile: v + "/k.txt", atomically: true, encoding: .utf8)
            for endung in ["mp4", "mov"] {
                let ziel = v + "/k.\(endung)"
                try Self.ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=160x90:rate=25", "-i", v + "/k.txt", "-map_metadata", "1", "-t", "8",
                                 "-c:v", "libx264", "-pix_fmt", "yuv420p", ziel])
                let k = try await MP4.kapitel(try LokaleDatei(pfad: ziel))
                #expect(k.map(\.title) == ["Anfang", "Mitte \u{e4}\u{f6}\u{fc}", "Ende"], "\(endung)")
                #expect(k.map { ($0.start.seconds * 1000).rounded() } == [0, 2500, 6000], "\(endung)")
                #expect(try await MP4.kopf(try LokaleDatei(pfad: ziel)).kapitel == 3)
            }
            // Nur chpl: Nero-Kasten von Hand
            let titel = Array("Eins".utf8), titel2 = Array("Zwei".utf8)
            var chpl: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0, 2]
            chpl += [0, 0, 0, 0, 0, 0, 0, 0, UInt8(titel.count)] + titel
            chpl += [0, 0, 0, 0, 0x01, 0x31, 0x2D, 0x00, UInt8(titel2.count)] + titel2   // 20 000 000 x 100 ns = 2 s
            let k = MP4.chpl(chpl[...])
            #expect(k.map(\.title) == ["Eins", "Zwei"] && k.map(\.start) == [0, 2_000_000_000])
        }
    }
}
