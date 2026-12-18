import Foundation
import Testing
@testable import CineviaCore

/// Matroska header against ffprobe (independent reader) for every MKV in the app's test data and in
/// ~/Testdaten/movies. Movies only once kopie.log reports them as done.
@Suite("Matroska header")
struct MatroskaTests {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let appData = home + "/Projekte/filmhort-app/Testdaten" // language-check: german-data
    static let movies = home + "/Testdaten/movies" // language-check: german-data
    static let ffprobe = ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    static let files: [String] = {
        let fm = FileManager.default
        var r = ((try? fm.contentsOfDirectory(atPath: appData)) ?? []).filter { $0.hasSuffix(".mkv") }.map { appData + "/" + $0 }
        let log = (try? String(contentsOfFile: movies + "/kopie.log", encoding: .utf8)) ?? "" // language-check: german-data
        r += ((try? fm.contentsOfDirectory(atPath: movies)) ?? []).filter { $0.hasSuffix(".mkv") && log.contains("fertig: \($0)") } // language-check: german-data
            .map { movies + "/" + $0 }
        return r.sorted()
    }()

    static func probe(_ path: String) throws -> [String: Any] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffprobe!)
        p.arguments = ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", path]
        let pipeEnd = Pipe()
        p.standardOutput = pipeEnd
        try p.run()
        let d = pipeEnd.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
    }

    static let codecs: [String: @Sendable (String) -> Bool] = [
        "h264": { $0 == "V_MPEG4/ISO/AVC" }, "hevc": { $0 == "V_MPEGH/ISO/HEVC" }, "mpeg2video": { $0 == "V_MPEG2" },
        "av1": { $0 == "V_AV1" }, "vc1": { $0.hasPrefix("V_MS/VFW") || $0 == "V_VC1" },
        "ac3": { $0 == "A_AC3" }, "eac3": { $0 == "A_EAC3" }, "aac": { $0.hasPrefix("A_AAC") }, "dts": { $0.hasPrefix("A_DTS") },
        "truehd": { $0 == "A_TRUEHD" }, "flac": { $0 == "A_FLAC" }, "opus": { $0 == "A_OPUS" },
        "subrip": { $0 == "S_TEXT/UTF8" }, "hdmv_pgs_subtitle": { $0 == "S_HDMV/PGS" }, "ass": { $0 == "S_TEXT/ASS" || $0 == "S_TEXT/SSA" },
        "dvd_subtitle": { $0 == "S_VOBSUB" }, "webvtt": { $0.hasPrefix("S_TEXT/WEBVTT") },
    ]

    @Test(.enabled(if: ffprobe != nil && !files.isEmpty), arguments: files)
    func againstFFprobe(path: String) async throws {
        let start = Date()
        let k = try await Matroska.header(try LocalFile(path: path))
        let ms = Date().timeIntervalSince(start) * 1000
        let expected = try Self.probe(path)
        let name = (path as NSString).lastPathComponent
        let streams = expected["streams"] as? [[String: Any]] ?? []
        // ffprobe also counts attachments (fonts) as streams; they are not in Tracks.
        let trackStreams = streams.filter { ($0["codec_type"] as? String) != "attachment" }
        #expect(k.tracks.count == trackStreams.count, "\(name): \(k.tracks.count) tracks, ffprobe \(trackStreams.count)")

        for (s, f) in zip(k.tracks, trackStreams) {
            let location = "\(name) track \(s.number)"
            let codec = f["codec_name"] as? String ?? "?"
            if let matches = Self.codecs[codec] { #expect(matches(s.codecID), "\(location): \(s.codecID) vs. \(codec)") }
            if let tags = f["tags"] as? [String: Any], let l = tags["language"] as? String {
                #expect(s.language == l || s.languageBCP47 == l, "\(location): language \(s.language) vs. \(l)")
            }
            switch f["codec_type"] as? String {
            case "video":
                #expect(s.kind == .video, "\(location)")
                #expect(s.video?.width == f["width"] as? Int && s.video?.height == f["height"] as? Int, "\(location): resolution")
                if let r = f["r_frame_rate"] as? String, let image = s.frameRate {
                    let t = r.split(separator: "/").compactMap { Double($0) }
                    if t.count == 2, t[1] > 0 { #expect(abs(image - t[0] / t[1]) < 0.01, "\(location): frame rate \(image) vs. \(r)") }
                }
                let transfer = f["color_transfer"] as? String
                if transfer == "smpte2084" { #expect(s.video?.color?.transfer == 16, "\(location): PQ missing") }
                if transfer == "arib-std-b67" { #expect(s.video?.color?.transfer == 18, "\(location): HLG missing") }
                if transfer == "bt709" { #expect(s.video?.color?.transfer == 1 || s.video?.color?.transfer == nil, "\(location)") }
                let dovi = (f["side_data_list"] as? [[String: Any]] ?? []).first { ($0["side_data_type"] as? String)?.contains("DOVI") == true }
                #expect(s.doviProfile == dovi?["dv_profile"] as? Int, "\(location): Dolby Vision \(String(describing: s.doviProfile))")
                if let p = f["profiles"] as? String, p == "Main 10" { #expect(s.profileNumber == 2, "\(location)") }
            case "audio":
                #expect(s.kind == .audio, "\(location)")
                #expect(s.audio?.channels == f["channels"] as? Int, "\(location): channels \(s.audio?.channels ?? -1) vs. \(f["channels"] ?? "?")")
            case "subtitle":
                #expect(s.kind == .subtitles, "\(location)")
            default: break
            }
        }

        if let d = (expected["format"] as? [String: Any])?["duration"] as? String, let sec = Double(d) {
            #expect(abs((k.duration ?? 0).seconds - sec) < 0.05, "\(name): duration \((k.duration ?? 0).seconds) vs. \(sec)")
        }
        let chap = (expected["chapters"] as? [[String: Any]] ?? []).compactMap { ($0["start_time"] as? String).flatMap(Double.init) }
        #expect(k.chapters.count == chap.count, "\(name): \(k.chapters.count) chapters, ffprobe \(chap.count)")
        for (c, s) in zip(k.chapters, chap) { #expect(abs(c.start.seconds - s) < 0.002, "\(name): chapter \(c.start.seconds) vs. \(s)") }
        print("\(name): \(k.tracks.count) tracks, \(k.chapters.count) chapters, header in \(Int(ms)) ms")
    }

    /// Color information from the VUI of the HEVC SPS (path for files without `Colour`) against `Colour` in the container.
    /// The test file "nur_bitstrom" ("bitstream only") has `Colour` despite its name: when copying, ffmpeg writes the // language-check: german-data
    /// VUI information back into the container. That is why the SPS parsing is applied here directly to
    /// every HEVC track, including the real movies.
    @Test(.enabled(if: !files.isEmpty), arguments: files)
    func vuiEqualColour(path: String) async throws {
        let k = try await Matroska.header(try LocalFile(path: path))
        for s in k.tracks where s.codecID == "V_MPEGH/ISO/HEVC" {
            let colour = try #require(s.video?.color, "\(path): no Colour")
            let vui = try #require(HEVC.color(hvcC: s.codecPrivate ?? []), "\(path): SPS without color description")
            #expect(vui.fromBitstream && vui.transfer == colour.transfer && vui.primaryColors == colour.primaryColors
                    && vui.matrix == colour.matrix, "\(path): VUI \(vui) vs. Colour \(colour)")
            #expect(vui.bitsPerChannel == 10 || vui.bitsPerChannel == 8)
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: appData + "/hevc10_hdr10_ac3_aac_eac3.mkv")))
    func testFileWithEverything() async throws {
        let k = try await Matroska.header(try LocalFile(path: Self.appData + "/hevc10_hdr10_ac3_aac_eac3.mkv"))
        let v = try #require(k.tracks.first { $0.kind == .video })
        #expect(v.profileNumber == 2 && v.frameRate == 23.976 && v.video?.color?.transfer == 16)
        #expect(k.tracks.filter { $0.kind == .audio }.map(\.codecID) == ["A_AC3", "A_AAC", "A_EAC3"])
        #expect(k.tracks.filter { $0.kind == .audio }.map(\.language) == ["deu", "eng", "fra"])
        #expect(k.tracks.filter { $0.kind == .subtitles }.map(\.codecID) == ["S_TEXT/UTF8"])
        #expect(k.chapters.map(\.title) == ["Anfang", "Mitte", "Ende"]) // language-check: german-data
        #expect(k.chapters.map { $0.start.seconds } == [0, 10, 20])
    }

    @Test func noMatroska() async {
        await #expect(throws: MatroskaError.noEBML) { try await Matroska.header(MemoryReader(Array("RIFF....AVI ".utf8))) }
        await #expect(throws: MatroskaError.noEBML) { try await Matroska.header(MemoryReader([])) }
    }

    /// Header with Tracks after the first cluster (reachable only via the SeekHead) and a truncated end.
    @Test func seekHeadAndTruncated() async throws {
        func el(_ id: [UInt8], _ content: [UInt8]) -> [UInt8] {
            precondition(content.count < 0x3FFF)
            return id + [0x40 | UInt8(content.count >> 8), UInt8(content.count & 0xFF)] + content
        }
        func u(_ id: [UInt8], _ v: UInt64) -> [UInt8] { el(id, (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xFF) }) }
        let ebml = el([0x1A, 0x45, 0xDF, 0xA3], el([0x42, 0x82], Array("matroska".utf8)))
        let info = el([0x15, 0x49, 0xA9, 0x66], u([0x2A, 0xD7, 0xB1], 1_000_000) + el([0x44, 0x89], [0x40, 0xC3, 0x88, 0, 0, 0, 0, 0]))  // 10000.0 ms
        let tracks = el([0x16, 0x54, 0xAE, 0x6B], el([0xAE], u([0xD7], 1) + u([0x83], 2) + el([0x86], Array("A_AC3".utf8))
            + el([0xE1], u([0x9F], 6))))
        let cluster = el([0x1F, 0x43, 0xB6, 0x75], [UInt8](repeating: 0xEE, count: 100))
        // SeekHead with fixed length, positions relative to the segment content
        func seek(_ id: [UInt8], _ pos: UInt64) -> [UInt8] { el([0x4D, 0xBB], el([0x53, 0xAB], id) + u([0x53, 0xAC], pos)) }
        let probe = el([0x11, 0x4D, 0x9B, 0x74], seek([0x15, 0x49, 0xA9, 0x66], 0) + seek([0x16, 0x54, 0xAE, 0x6B], 0))
        let tracksPos = UInt64(probe.count + info.count + cluster.count)
        let seekHead = el([0x11, 0x4D, 0x9B, 0x74], seek([0x15, 0x49, 0xA9, 0x66], UInt64(probe.count))
            + seek([0x16, 0x54, 0xAE, 0x6B], tracksPos))
        let content = seekHead + info + cluster + tracks
        let segment = [0x18, 0x53, 0x80, 0x67, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + content   // size unknown
        let k = try await Matroska.header(MemoryReader(ebml + segment))
        #expect(k.duration == 10_000_000_000)
        #expect(k.tracks.count == 1 && k.tracks[0].codecID == "A_AC3" && k.tracks[0].audio?.channels == 6)

        // Copy breaks off before the Tracks: error instead of crash
        await #expect(throws: MatroskaError.missing("Tracks")) {
            try await Matroska.header(MemoryReader(ebml + segment.dropLast(tracks.count)))
        }
    }
}

/// Limits of the subtitle readers in the core (server session 28, security review).
@Suite("Matroska limits")
struct MatroskaLimitsTests {
    @Test func trackSumLimited() throws {
        var s = Matroska.Sum()
        let small = MatroskaBlock(track: 3, time: 0, key: true, images: [[1]], duration: nil, position: 0)
        for _ in 0..<Matroska.atMostBlocks { try s.count(small) }
        #expect(throws: MatroskaError.self) { try s.count(small) }
        var b = Matroska.Sum()
        b.bytes = Matroska.atMostTrack
        #expect(throws: MatroskaError.tooLarge("track", Matroska.atMostTrack + 1)) { try b.count(small) }
    }
}
