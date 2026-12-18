import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")
private let testMedia = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../check/test-media").standardized.path
private let lovedOnes = FileManager.default.homeDirectoryForCurrentUser.path + "/Testdaten/the-loved-ones.img"

/// HLS remux from Blu-ray disc images via the EP map (HLS+DiscImage.swift, offen.md 47).
@Suite("HLS remux from disc images", .enabled(if: ffmpeg != nil && FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")),
       .timeLimit(.minutes(3)))
struct HLSDiscImageTests {
    /// Folder as a UDF disc image (hdiutil makehybrid).
    static func discImage(_ folder: String, _ target: String) async throws -> String {
        let path = target + "/disc.iso"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-o", path, "-default-volume-name", "TEST", folder]
        try p.run()
        await p.finished()
        #expect(p.terminationStatus == 0)
        return path
    }

    /// Display of the Blu-ray (server session 17): 1920x1080 from the stream of the first clip, the CLPI states
    /// 16:9 (aspect_ratio 3) for the fallback.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: testMedia + "/bdmv-two-clips")))
    func displayTheBluray() async throws {
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let path = try await Self.discImage(testMedia + "/bdmv-two-clips", o)
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as! UInt64
        let v = try await TechnicalReader.readInto(path: path, size: size).tech.video
        #expect(v?.displayWidth == 1920 && v?.displayHeight == 1080 && v?.aspectRatio == "16:9", "\(String(describing: v))")
        let clpi = try Data(contentsOf: URL(fileURLWithPath: testMedia + "/bdmv-two-clips/BDMV/CLIPINF/00000.clpi"))
        let ci = try BlurayClipInfo.parse([UInt8](clpi))
        #expect(ci.streams.first { $0.kind == .video }?.aspectRatio == 3)
    }

    /// Two clips in one playlist (144 and 96 frames, two AC-3 tracks each with 188 and 126 audio frames):
    /// all frames and audio frames, times without a gap across the clip boundary.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: testMedia + "/bdmv-two-clips")))
    func twoClips() async throws {
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let l = try LocalFile(path: try await Self.discImage(testMedia + "/bdmv-two-clips", o))
        let i = try await HLS.discImageIndex(l, playlist: 0)
        #expect(i.parts?.count == 2 && i.ts == nil)
        #expect(i.audio.map(\.track.number) == [0x1100, 0x1101] && i.audio.allSatisfy { $0.codecs == "ac-3" })
        #expect(i.audio.map(\.track.language) == ["ger", "eng"] || i.audio.map(\.track.language) == ["deu", "eng"], "\(i.audio.map(\.track.language))")
        #expect(Set(i.sections.map(\.part)) == [0, 1])
        // Boundaries on entry points; the second PlayItem starts at 6.006 s (144 frames)
        let second = try #require(i.sections.first { $0.part == 1 })
        #expect(abs(Double(second.start) / 1e9 - 6.006) < 0.001)
        let sum = i.sections.map { Double($0.end - $0.start) / 1e9 }.reduce(0, +)
        #expect(abs(sum - 10.01) < 0.01, "\(sum)")
        #expect(try await HLSStreamTests.count(i, "v", l, o) == 240)
        for t in i.audio {
            let n = try await HLSStreamTests.count(i, "a\(t.track.number)", l, o)
            // per clip the audio starts 480 ticks before IN; the first frame is dropped (audio is valid from IN to OUT)
            #expect(n == 314 - 2, "track \(t.track.number): \(n) frames")
        }
        // Video without a jump: duration of the joined track = 240 frames
        let duration = try await Self.duration(o + "/v.mp4")
        #expect(abs(duration - 10.01) < 0.05, "\(duration)")
    }

    static func duration(_ path: String) async throws -> Double {
        let pr = Process(), off = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path]
        pr.standardOutput = off
        try pr.run()
        await pr.finished()
        return Double(String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    /// Real Blu-ray (The Loved Ones, 00002.mpls, one clip with 20 GB): index from the EP map, the
    /// first segments complete.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: lovedOnes)))
    func realBluray() async throws {
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let l = try LocalFile(path: lovedOnes)
        let i = try await HLS.discImageIndex(l, playlist: 2)
        let sum = i.sections.map { Double($0.end - $0.start) / 1e9 }.reduce(0, +)
        #expect(abs(sum - 5045.874) < 0.01, "\(sum)")
        // Language from the STN table of the playlist, not the undetermined code from the PMT
        #expect(!i.audio.isEmpty && i.audio.allSatisfy { $0.track.language.count == 3 && $0.track.language != "und" }, "\(i.audio.map(\.track.language))")  // language-check: german-data (ISO 639 code "undetermined")
        #expect(i.sections.allSatisfy { Double($0.end - $0.start) / 1e9 >= 5.9 || $0 == i.sections.last })
        // Three video segments: frames as EXTINF * frame rate (24000/1001)
        var b = try HLS.initSegment(i, "v")
        for n in 0..<3 { b += try await HLS.segment(i, "v", n, l) }
        try Data(b).write(to: URL(fileURLWithPath: o + "/v3.mp4"))
        let expected = i.sections.prefix(3).map { Double($0.end - $0.start) / 1e9 }.reduce(0, +) * 24000 / 1001
        let pr = Process(), off = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-count_frames", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", o + "/v3.mp4"]
        pr.standardOutput = off
        try pr.run()
        await pr.finished()
        let n = Int(String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        #expect(abs(Double(n) - expected) <= 2, "\(n) frames, EXTINF gives \(expected)")
        for t in i.audio {
            let a = try await HLS.segment(i, "a\(t.track.number)", 1, l)
            #expect(a.count > 10_000, "track \(t.track.number)")
        }
    }

    @Test func possibleForBluray() {
        var t = Tech(container: .img, video: .init(codec: .h264, width: 1920, height: 1080), audio: [AudioTrack(track: 4352, codec: .ac3)])
        t.playlist = Tech.Playlist(number: 800, name: "00800.mpls")
        let d = File(id: "dat-1", titleId: "tit-1", kind: .img, role: .original, locations: [], tech: t)
        #expect(HLS.possible(d) && HLS.discImage(d) == 800)
        var dvd = d
        dvd.tech.playlist = Tech.Playlist(number: 1, name: "title-1")
        #expect(HLS.discImage(dvd) == nil && !HLS.possible(dvd))
    }
}

/// `/files/{id}/title-stream` and `/hls/` on disc images through the running server.
@Suite("Title stream over HTTP", .enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")
                                          && FileManager.default.fileExists(atPath: testMedia + "/bdmv-two-clips")),
       .timeLimit(.minutes(3)))
struct TitleStreamHTTPTests {
    typealias H = HTTPTests

    @Test func blurayAndDVD() async throws {
        try await H.withServer(source: { q in
            for (folder, name) in [("bdmv-two-clips", "two.iso"), ("dvd-pal-two-chapters", "dvd.iso")] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                p.arguments = ["makehybrid", "-quiet", "-udf", "-o", q + "/" + name, "-default-volume-name", "T", testMedia + "/" + folder]
                try await p.runLet()
                #expect(p.terminationStatus == 0)
            }
        }) { u in
            let bd = try #require(u.ids["two.iso"]), dvd = try #require(u.ids["dvd.iso"])
            let clips = try ["00000", "00001"].map { Array(try Data(contentsOf: URL(fileURLWithPath: testMedia + "/bdmv-two-clips/BDMV/STREAM/\($0).m2ts"))) }
            let whole = try await H.curl(u, "/api/v2/files/\(bd)/title-stream")
            #expect(whole.status == 200 && whole.body == clips[0] + clips[1])
            #expect(whole.header["content-type"] == "video/mp2t")
            let n = clips[0].count
            let part = try await H.curl(u, "/api/v2/files/\(bd)/title-stream", ["-H", "Range: bytes=\(n - 100)-\(n + 99)"])
            #expect(part.status == 206 && part.body == Array(clips[0].suffix(100) + clips[1].prefix(100)))
            #expect(try await H.curl(u, "/api/v2/files/\(bd)/title-stream", register: false).status == 401)
            // HLS from the disc image
            let master = try await H.curl(u, "/api/v2/files/\(bd)/hls/master.m3u8")
            let text = String(decoding: master.body, as: UTF8.self)
            #expect(master.status == 200 && text.contains("a4352.m3u8") && text.contains("a4353.m3u8"), "\(text)")
            #expect(try await H.curl(u, "/api/v2/files/\(bd)/hls/v-1.m4s").status == 200)
            // ?playlist=: chosen playlist, passed on in all URIs; unknown 404, not a number 400
            let withChoice = try await H.curl(u, "/api/v2/files/\(bd)/hls/master.m3u8?playlist=0")
            let choiceText = String(decoding: withChoice.body, as: UTF8.self)
            #expect(withChoice.status == 200 && choiceText.contains("v.m3u8?playlist=0") && choiceText.contains("a4352.m3u8?playlist=0"), "\(choiceText)")
            let vChoice = String(decoding: try await H.curl(u, "/api/v2/files/\(bd)/hls/v.m3u8?playlist=0").body, as: UTF8.self)
            #expect(vChoice.contains("v-init.mp4?playlist=0") && vChoice.contains("v-0.m4s?playlist=0"))
            #expect(try await H.curl(u, "/api/v2/files/\(bd)/hls/v-1.m4s?playlist=0").status == 200)
            #expect(try await H.curl(u, "/api/v2/files/\(bd)/hls/master.m3u8?playlist=7").status == 404)
            #expect(try await H.curl(u, "/api/v2/files/\(bd)/hls/master.m3u8?playlist=x").status == 400)
            // DVD: the cells of the title from VTS_01_1.VOB
            let vob = try Data(contentsOf: URL(fileURLWithPath: testMedia + "/dvd-pal-two-chapters/VIDEO_TS/VTS_01_1.VOB"))
            let d = try await H.curl(u, "/api/v2/files/\(dvd)/title-stream")
            #expect(d.status == 200 && d.header["content-type"] == "video/mpeg" && d.body.count > 0)
            #expect(Data(d.body) == vob.prefix(d.body.count))
            #expect(try await H.curl(u, "/api/v2/files/\(dvd)/hls/master.m3u8").status == 501)
            #expect(try await H.curl(u, "/api/v2/files/dat-999/title-stream").status == 404)
        }
    }
}

/// UHD disc image (server brief 69, path 2): the UHD test medium as M2TS in a Blu-ray structure as on the UHD BD
/// (`check/tools/bdmv_uhd.py`): HEVC Main10 with HDR10 unchanged in fMP4, `VIDEO-RANGE=PQ`, E-AC-3 as `ec-3`,
/// LPCM is missing and is named in the negotiation; title stream and remux are both offered.
@Suite("HLS from a UHD disc image", .enabled(if: ffmpeg != nil && FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")
                                             && FileManager.default.fileExists(atPath: testMedia + "/hevc10-2160p23976-hdr10.mkv")),
       .timeLimit(.minutes(3)))
struct HLSUHDDiscImageTests {
    static func uhdDiscImage(_ o: String) async throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", testMedia + "/../tools/bdmv_uhd.py", o]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        await p.finished()
        #expect(p.terminationStatus == 0)
        return try await HLSDiscImageTests.discImage(o + "/bdmv-uhd", o)
    }

    static func probe(_ path: String, _ fields: String) async throws -> String {
        let pr = Process(), off = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=" + fields, "-of", "csv=p=0", path]
        pr.standardOutput = off
        try pr.run()
        await pr.finished()
        return String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func uhdAsHLS() async throws {
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let path = try await Self.uhdDiscImage(o)
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as! UInt64
        let t = try await TechnicalReader.readInto(path: path, size: size).tech
        #expect(t.container == .iso && t.playlist?.number == 800)
        #expect(t.video?.codec == .hevc && t.video?.width == 3840 && t.video?.height == 2160 && t.video?.hdr == [.hdr10])
        #expect(t.audio.map(\.codec) == [.eac3, .pcm] && t.audio.map(\.language) == ["ger", "eng"], "\(t.audio)")
        let d = File(id: "dat-1", titleId: "tit-1", kind: .iso, role: .original,
                      locations: [Location(id: "ort-1", sourceId: "qu-1", path: "disc.iso", reachable: true)], tech: t)
        #expect(HLS.possible(d) && HLS.discImage(d) == 800)

        let l = try LocalFile(path: path)
        let i = try await HLS.discImageIndex(l, playlist: 800)
        #expect(i.videoCodecs.hasPrefix("hvc1.2.4.L"), "\(i.videoCodecs)")      // Main 10
        #expect(i.audio.map(\.track.number) == [0x1100] && i.audio.first?.codecs == "ec-3" && ["ger", "deu"].contains(i.audio.first?.track.language ?? ""))
        #expect(i.sections.count == 2)
        let master = HLS.master(i, d, access: nil, languages: ["de"])
        for part in ["RESOLUTION=3840x2160", "FRAME-RATE=23.976", "VIDEO-RANGE=PQ", "CODECS=\"\(i.videoCodecs),ec-3\"",
                     "LANGUAGE=\"de\"", "DEFAULT=YES", "AVERAGE-BANDWIDTH="] {
            #expect(master.contains(part), "\(part) missing in\n\(master)")
        }
        // Peak above the average and not below the bitrate of the tech (the bytes of the clip count in full)
        let b = try #require(HLS.bandwidth(i))
        #expect(b.peak >= b.medium && Double(b.medium) > Double(t.bitrate ?? 0) * 0.8, "\(b) against \(String(describing: t.bitrate))")

        // Video unchanged: all 240 frames, HEVC Main 10, PQ and BT.2020 from the SPS
        #expect(try await HLSStreamTests.count(i, "v", l, o) == 240)
        let v = try await Self.probe(o + "/v.mp4", "codec_name,profile,pix_fmt,color_transfer,color_primaries,codec_tag_string")
        #expect(v == "hevc,Main 10,hvc1,yuv420p10le,smpte2084,bt2020", "\(v)")
        let n = try await HLSStreamTests.count(i, "a4352", l, o)
        #expect((311...314).contains(n), "\(n) E-AC-3 frames")

        // Negotiation: title stream first, remux next to it; LPCM (eng) is missing in HLS
        let a = Negotiate.response(titleId: "tit-1", variants: [d], HLSDiscImageOfferTests.app, languages: ["de"], hls: HLS.possible,
                                   hlsWithoutAudio: HLS.possibleWithoutAudio, inner: { _ in .init(path: "title-stream", container: .m2ts) })
        #expect(a.offers.map(\.kind) == [.discImageContent, .remux])
        let r = try #require(a.offers.last)
        #expect(r.hdrEffective == .hdr10 && r.audio?.map(\.track) == [4352] && r.playlist == 800)
        #expect(r.limitations?.contains { $0.textCode == "audio_missing_hls" && $0.textValues?["language"] == .text("eng") } == true)
    }
}
