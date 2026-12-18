import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let testMedia = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../check/test-media").standardized.path

/// Titles with angles from the images `dvd-pal-angles` (interleaved cells, ILVU chain) and
/// `bdmv-angles` (multi-angle PlayItem): title stream, chapters, subtitles from the stream and HLS deliver
/// the first angle with the times of the title.
@Suite("Titles with angles over HTTP", .enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")
                                                && FileManager.default.fileExists(atPath: testMedia + "/dvd-pal-angles")
                                                && FileManager.default.fileExists(atPath: testMedia + "/bdmv-angles")),
       .timeLimit(.minutes(3)))
struct AngleTests {
    typealias H = HTTPTests

    struct Expected: Decodable {
        struct Title: Decodable {
            var title_stream_bytes: Int, title_stream_sha256: String
            var title_stream_angle2_bytes: Int?, title_stream_angle2_sha256: String?
        }
        struct ChapterInfo: Decodable { var start: Double }
        var title: [Title]?
        var chapters: [ChapterInfo]
        var duration: Double
    }

    static func expected(_ name: String) throws -> Expected {
        try JSONDecoder().decode(Expected.self, from: Data(contentsOf: URL(fileURLWithPath: testMedia + "/\(name).expected.json")))
    }

    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

    /// Images of the display sets of a subtitle track, waiting for the store.
    static func show(_ u: H.Environment, _ id: String, _ track: Int, angle: Int? = nil) async throws -> SubtitleImages {
        let base = "/api/v2/files/\(id)/subtitles/\(track)" + (angle.map { "?angle=\($0)" } ?? "")
        var plan = try await H.curl(u, base)
        for _ in 0..<100 where plan.status == 503 {
            try await Task.sleep(for: .milliseconds(100))
            plan = try await H.curl(u, base)
        }
        #expect(plan.status == 200, "\(id) \(track): \(String(decoding: plan.body, as: UTF8.self))")
        return try WireProtocol.decoder.decode(SubtitleImages.self, from: Data(plan.body))
    }

    @Test func dvdAndBluray() async throws {
        try await H.withServer(source: { q in
            try await StreamSubtitleTests.iso("dvd-pal-angles", q + "/dvd.iso")
            try await StreamSubtitleTests.iso("bdmv-angles", q + "/bd.iso")
        }, adjust: { d, v in d.subtitles = Subtitle.Store(folder: v + "/subtitles") }) { u in
            let dvd = try #require(u.ids["dvd.iso"]), bd = try #require(u.ids["bd.iso"])

            // DVD: cell 1 and the ILVU chain of the first angle, nothing from the second
            let sd = try Self.expected("dvd-pal-angles"), t = try #require(sd.title?.first)
            let stream = try await H.curl(u, "/api/v2/files/\(dvd)/title-stream")
            #expect(stream.status == 200 && stream.header["content-type"] == "video/mpeg")
            #expect(stream.body.count == t.title_stream_bytes && Self.hex(SHA256.hash(stream.body)) == t.title_stream_sha256,
                    "\(stream.body.count) bytes instead of \(t.title_stream_bytes)")
            // range across an ILVU boundary
            let middle = t.title_stream_bytes / 2
            let part = try await H.curl(u, "/api/v2/files/\(dvd)/title-stream", ["-H", "Range: bytes=\(middle)-\(middle + 99_999)"])
            #expect(part.status == 206 && part.body == Array(stream.body[middle..<middle + 100_000]))
            let dk = try await H.curl(u, "/api/v2/files/\(dvd)/chapters")
            let dvdChapter = try WireProtocol.decoder.decode(Listing<ChapterInfo>.self, from: Data(dk.body)).items
            #expect(dvdChapter.map(\.start) == sd.chapters.map(\.start), "\(dvdChapter)")
            let file = try WireProtocol.decoder.decode(File.self, from: Data(try await H.curl(u, "/api/v2/files/\(dvd)").body))
            #expect(abs((file.tech.duration ?? 0) - sd.duration) < 0.1, "\(String(describing: file.tech.duration))")

            // subtitles from the stream: times and position of the first angle
            for (id, track, expected) in [(dvd, 0x20, [(1.0, 2.5, 100, 460), (7.0, 8.0, 300, 500)]),
                                     (bd, 0x1200, [(1.0, 2.0, 100, 900), (7.0, 8.5, 700, 960)])] {
                let b = try await Self.show(u, id, track)
                #expect(b.items.count == expected.count, "\(id): \(b.items)")
                for (e, s) in zip(b.items, expected) {
                    #expect(abs(e.start - s.0) < 0.05 && abs(e.end - s.1) < 0.05 && abs(e.x - s.2) <= 2 && abs(e.y - s.3) <= 2,
                            "\(id): \(e.start)-\(e.end) at \(e.x),\(e.y)")
                }
            }

            // Blu-ray: the clips of the first angle (00000, 00001), not 00002
            let sb = try Self.expected("bdmv-angles")
            let clips = try ["00000", "00001"].map { Array(try Data(contentsOf: URL(fileURLWithPath: testMedia + "/bdmv-angles/BDMV/STREAM/\($0).m2ts"))) }
            let bs = try await H.curl(u, "/api/v2/files/\(bd)/title-stream")
            #expect(bs.status == 200 && bs.body == clips[0] + clips[1], "\(bs.status) \(bs.body.count)")
            let bk = try await H.curl(u, "/api/v2/files/\(bd)/chapters")
            let bdChapter = try WireProtocol.decoder.decode(Listing<ChapterInfo>.self, from: Data(bk.body)).items
            #expect(bdChapter.map(\.start) == sb.chapters.map(\.start), "\(bdChapter)")
            let master = try await H.curl(u, "/api/v2/files/\(bd)/hls/master.m3u8")
            #expect(master.status == 200, "\(String(decoding: master.body, as: UTF8.self))")
            let v = String(decoding: try await H.curl(u, "/api/v2/files/\(bd)/hls/v.m3u8").body, as: UTF8.self)
            let duration = v.split(separator: "\n").compactMap { $0.hasPrefix("#EXTINF:") ? Double($0.dropFirst(8).prefix { $0 != "," }) : nil }.reduce(0, +)
            #expect(abs(duration - sb.duration) < 0.05, "\(v)")
            let last = try #require(v.split(separator: "\n").last { $0.hasPrefix("v-") })
            #expect(try await H.curl(u, "/api/v2/files/\(bd)/hls/\(last)").status == 200)
        }
    }

    /// `?angle=` (server session 29): angle 2 on title stream, chapters, subtitles and HLS, the number
    /// of angles in the tech, `400` for angles that do not exist.
    @Test func secondAngle() async throws {
        try await H.withServer(source: { q in
            try await StreamSubtitleTests.iso("dvd-pal-angles", q + "/dvd.iso")
            try await StreamSubtitleTests.iso("bdmv-angles", q + "/bd.iso")
        }, adjust: { d, v in d.subtitles = Subtitle.Store(folder: v + "/subtitles") }) { u in
            let dvd = try #require(u.ids["dvd.iso"]), bd = try #require(u.ids["bd.iso"])
            for id in [dvd, bd] {
                let file = try WireProtocol.decoder.decode(File.self, from: Data(try await H.curl(u, "/api/v2/files/\(id)").body))
                #expect(file.tech.playlist?.angle == 2, "\(id): \(String(describing: file.tech.playlist))")
                // MCP: check_title names the angles
                let p = MCPTests.structure(try await MCPTests.call(u, "check_title", ["title_id": file.titleId]))
                let hints = ((p["rating"] as? [String: Any])?["hints"] as? [String]) ?? []
                #expect(hints.contains("\(id): 2 angles; without a choice the first one plays (angle on title stream, chapters, subtitles and HLS)."), "\(hints)")
            }

            // DVD: cell 1, then the ILVU chain of the second angle (checksum from check/tools/dvd_angles.py)
            let t = try #require(try Self.expected("dvd-pal-angles").title?.first)
            let stream = try await H.curl(u, "/api/v2/files/\(dvd)/title-stream?angle=2")
            #expect(stream.status == 200 && stream.body.count == t.title_stream_angle2_bytes
                    && Self.hex(SHA256.hash(stream.body)) == t.title_stream_angle2_sha256, "\(stream.status) \(stream.body.count) bytes")
            let one = try await H.curl(u, "/api/v2/files/\(dvd)/title-stream?angle=1", ["-I"])
            #expect(one.header["content-length"] == "\(t.title_stream_bytes)" && one.header["etag"] != stream.header["etag"])

            // Blu-ray: 00000, then the angle clip 00002 instead of 00001
            let clips = try ["00000", "00002"].map { Array(try Data(contentsOf: URL(fileURLWithPath: testMedia + "/bdmv-angles/BDMV/STREAM/\($0).m2ts"))) }
            let bs = try await H.curl(u, "/api/v2/files/\(bd)/title-stream?angle=2")
            #expect(bs.status == 200 && bs.body == clips[0] + clips[1], "\(bs.status) \(bs.body.count)")

            // chapters: the same as in the first angle
            for id in [dvd, bd] {
                let k1 = try await H.curl(u, "/api/v2/files/\(id)/chapters"), k2 = try await H.curl(u, "/api/v2/files/\(id)/chapters?angle=2")
                #expect(k2.status == 200 && k2.body == k1.body)
            }

            // subtitles from the stream of the second angle: the same times, image URLs with the angle
            for (id, track) in [(dvd, 0x20), (bd, 0x1200)] {
                let w1 = try await Self.show(u, id, track), w2 = try await Self.show(u, id, track, angle: 2)
                #expect(w2.items.map(\.start) == w1.items.map(\.start) && w2.items.map(\.end) == w1.items.map(\.end))
                let image = try #require(w2.items.first?.image)
                #expect(image.hasSuffix("?angle=2"), "\(image)")
                let png = try await H.curl(u, image)
                #expect(png.status == 200 && png.header["content-type"] == "image/png")
            }

            // HLS: every URI carries the angle on, the segments come from 00002
            let master = String(decoding: try await H.curl(u, "/api/v2/files/\(bd)/hls/master.m3u8?angle=2").body, as: UTF8.self)
            let uris = master.split(separator: "\n").filter { $0.hasPrefix("v.m3u8") || $0.contains("URI=") }
            #expect(!uris.isEmpty && uris.allSatisfy { $0.contains("angle=2") }, "\(master)")
            let v = String(decoding: try await H.curl(u, "/api/v2/files/\(bd)/hls/v.m3u8?angle=2").body, as: UTF8.self)
            let last = try #require(v.split(separator: "\n").last { $0.hasPrefix("v-") })
            #expect(last.hasSuffix("?angle=2"))
            let s2 = try await H.curl(u, "/api/v2/files/\(bd)/hls/\(last)")
            let s1 = try await H.curl(u, "/api/v2/files/\(bd)/hls/\(last.prefix { $0 != "?" })")
            #expect(s2.status == 200 && s1.status == 200 && s2.body != s1.body)

            // 400: angles that do not exist
            for path in ["title-stream?angle=3", "title-stream?angle=0", "title-stream?angle=two", "chapters?angle=3",
                         "subtitles/\(0x1200)?angle=3", "hls/master.m3u8?angle=3"] {
                let r = try await H.curl(u, "/api/v2/files/\(bd)/\(path)")
                let text = String(decoding: r.body, as: UTF8.self)
                #expect(r.status == 400 && text.contains("\"field\":\"angle\"") && text.contains("\"to\":2"), "\(path): \(r.status) \(text)")
            }
            #expect(try await H.curl(u, "/api/v2/files/\(dvd)/title-stream?angle=3").status == 400)

        }
    }
}
