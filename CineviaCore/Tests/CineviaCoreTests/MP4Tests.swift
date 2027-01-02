import Foundation
import Testing
@testable import CineviaCore

/// MP4 header against ffprobe. The MP4s are created in the test with ffmpeg from the Matroska test media
/// (remux without re-encoding, so same tracks, frame rate and color), plus cases with fragments,
/// moov at the end, and MOV.
@Suite("MP4 header")
struct MP4Tests {
    static let ffmpeg = TestMedia.tool("ffmpeg")
    static let sources = (["h264_aac.mkv", "hevc10_hdr10_ac3_aac_eac3.mkv", "mpeg2_ac3.mkv"].map { TestMedia.loose + "/" + $0 }
                          + [TestMedia.folder + "/hevc10-2160p23976-hdr10.mkv"]).filter { FileManager.default.fileExists(atPath: $0) }

    static func ffmpeg(_ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-y"] + arguments
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0, "ffmpeg \(arguments.joined(separator: " "))")
    }

    static func withTemp<T>(_ work: (String) async throws -> T) async throws -> T {
        let v = FileManager.default.temporaryDirectory.appendingPathComponent("mp4-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        return try await work(v)
    }

    static func number(_ s: String?) -> Double? {
        guard let s else { return nil }
        let t = s.split(separator: "/")
        if t.count == 2, let a = Double(t[0]), let b = Double(t[1]), b > 0 { return a / b }
        return Double(s)
    }

    static let formats: [String: Set<String>] = [
        "h264": ["avc1", "avc3"], "hevc": ["hvc1", "hev1", "dvh1", "dvhe"], "mpeg2video": ["mp4v", "xd5b", "mx5p", "hdv6", "m2v1", "xdvc"],
        "aac": ["mp4a"], "ac3": ["ac-3"], "eac3": ["ec-3"], "mov_text": ["tx3g"],
    ]

    @Test(.enabled(if: ffmpeg != nil && MatroskaTests.ffprobe != nil && !sources.isEmpty), arguments: sources)
    func againstFFprobe(source: String) async throws {
        try await Self.withTemp { v in
            for (suffix, extra) in [("mp4", ["-movflags", "+faststart"]), ("mov", []), ("frag.mp4", ["-movflags", "frag_keyframe+empty_moov+delay_moov"])] {
                let target = v + "/t.\(suffix)"
                // subtitles as mov_text (text) or left out (PGS does not fit in MP4)
                let day = source.contains("hevc") && suffix != "mov" ? ["-tag:v:0", "hvc1"] : []
                try Self.ffmpeg(["-i", source, "-map", "0:v", "-map", "0:a", "-c", "copy"] + day + extra + [target])
                let k = try await MP4.header(try LocalFile(path: target))
                let expected = try MatroskaTests.probe(target)
                // ffmpeg creates a chapter track (bin_data); the reader counts it as chapters.
                let streams = (expected["streams"] as? [[String: Any]] ?? []).filter { ($0["codec_type"] as? String) != "data" }
                let location = "\((source as NSString).lastPathComponent) as \(suffix)"
                let real = k.tracks.filter { if case .other = $0.kind { return false } else { return true } }
                #expect(real.count == streams.count, "\(location): \(real.count) tracks, ffprobe \(streams.count)")
                for (s, f) in zip(real, streams) {
                    let codec = f["codec_name"] as? String ?? "?"
                    if let allowed = Self.formats[codec] { #expect(allowed.contains(s.format), "\(location): \(s.format) vs. \(codec)") }
                    let language = (f["tags"] as? [String: Any])?["language"] as? String ?? "und" // language-check: german-data
                    // MOV stores a Mac language number for `ger` and `fre`: the reader gives ISO 639-2/T, ffprobe 639-2/B
                    let same = suffix == "mov" ? ["ger": "deu", "fre": "fra"][language] ?? language : language
                    #expect(s.language == same, "\(location) track \(s.number): language \(s.language) vs. \(language)")
                    switch f["codec_type"] as? String {
                    case "video":
                        #expect(s.kind == .video)
                        #expect(s.video?.width == f["width"] as? Int && s.video?.height == f["height"] as? Int, "\(location): resolution")
                        if let r = Self.number(f["avg_frame_rate"] as? String), let actual = s.frameRate, suffix != "frag.mp4" {
                            #expect(abs(actual - r) < 0.01, "\(location): frame rate \(actual) vs. \(r)")
                        }
                        if let t = f["color_transfer"] as? String {
                            #expect((t == "smpte2084") == (s.video?.transfer == 16), "\(location): transfer \(t) vs. \(s.video?.transfer ?? -1)")
                        }
                    case "audio":
                        #expect(s.kind == .audio)
                        #expect(s.audio?.channels == f["channels"] as? Int || s.format == "ec-3" || s.format == "ac-3",
                                "\(location): channels \(s.audio?.channels ?? -1) vs. \(f["channels"] ?? "?")")
                        if s.format == "mp4a" { #expect(s.audio?.objectType == 0x40, "\(location): AAC objectType") }
                    default: break
                    }
                }
                if suffix != "frag.mp4", let d = Self.number((expected["format"] as? [String: Any])?["duration"] as? String), let actual = k.duration {
                    #expect(abs(actual - d) < 0.1, "\(location): duration \(actual) vs. \(d)")
                }
            }
        }
    }

    @Test func noMP4AndTruncated() async throws {
        await #expect(throws: MP4Error.noMP4) { try await MP4.header(MemoryReader(Array("Hello world, not an MP4".utf8))) }
        // ftyp, then nothing: no moov
        let ftyp: [UInt8] = [0, 0, 0, 16] + Array("ftypisom".utf8) + [0, 0, 2, 0]
        await #expect(throws: MP4Error.withoutMoov) { try await MP4.header(MemoryReader(ftyp)) }
        // moov with a broken child: error, no crash
        let moov: [UInt8] = [0, 0, 0, 16] + Array("moov".utf8) + [0, 0, 0, 99] + Array("trak".utf8)
        await #expect(throws: MP4Error.self) { try await MP4.header(MemoryReader(ftyp + moov)) }
        #expect(MP4.language(0x15C7) == "eng" && MP4.language(0x10B5) == "deu" && MP4.language(0x7FFF) == "und") // language-check: german-data
        #expect(MP4.language(0) == "eng" && MP4.language(1) == "fra" && MP4.language(999) == "und")   // Mac codes (MOV) // language-check: german-data
    }

    /// Chapters with times and names: ffmpeg writes a chapter track (`chap`) into MP4 and MOV, and into MP4
    /// additionally Nero `chpl`; expected values from ffprobe. Without a chapter track (removed here), `chpl` remains.
    @Test(.enabled(if: ffmpeg != nil)) func chapterWithTimes() async throws {
        try await Self.withTemp { v in
            try ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=2500\ntitle=Start\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=2500\nEND=6000\ntitle=Middle \u{e4}\u{f6}\u{fc}\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=6000\nEND=8000\ntitle=End\n"
                .write(toFile: v + "/k.txt", atomically: true, encoding: .utf8)
            for suffix in ["mp4", "mov"] {
                let target = v + "/k.\(suffix)"
                try Self.ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=160x90:rate=25", "-i", v + "/k.txt", "-map_metadata", "1", "-t", "8",
                                 "-c:v", "libx264", "-pix_fmt", "yuv420p", target])
                let k = try await MP4.chapters(try LocalFile(path: target))
                #expect(k.map(\.title) == ["Start", "Middle \u{e4}\u{f6}\u{fc}", "End"], "\(suffix)")
                #expect(k.map { ($0.start.seconds * 1000).rounded() } == [0, 2500, 6000], "\(suffix)")
                #expect(try await MP4.header(try LocalFile(path: target)).chapters == 3)
            }
            // chpl only: Nero box built by hand
            let title = Array("One".utf8), title2 = Array("Two".utf8)
            var chpl: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0, 2]
            chpl += [0, 0, 0, 0, 0, 0, 0, 0, UInt8(title.count)] + title
            chpl += [0, 0, 0, 0, 0x01, 0x31, 0x2D, 0x00, UInt8(title2.count)] + title2   // 20 000 000 x 100 ns = 2 s
            let k = MP4.chpl(chpl[...])
            #expect(k.map(\.title) == ["One", "Two"] && k.map(\.start) == [0, 2_000_000_000])
        }
    }
}
