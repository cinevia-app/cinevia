import Foundation
import Testing
import CineviaCore
import CineviaProtocol
import NIOCore
@testable import cinevia_server

/// `/files/{id}/content/...`, `/chapters`, `/subtitles` on a disc image made by `hdiutil makehybrid` (macOS only).
@Suite(.timeLimit(.minutes(3))) struct ContentTests {
    typealias H = HTTPTests
    static let stream = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 9) }

    static func withDiscImage(_ work: (H.Environment) async throws -> Void) async throws {
        try await H.withServer(source: { q in
            let folder = q + "/../disc"
            try writeFile(folder + "/BDMV/STREAM/00001.m2ts", stream)
            try writeFile(folder + "/BDMV/index.bdmv", Array("INDX0200".utf8))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-udf-version", "2.50", "-o", q + "/disc.iso",
                           "-default-volume-name", "TESTDISC", folder]
            try await p.runLet()
            #expect(p.terminationStatus == 0)
        }, work)
    }

    @Test func pathForms() {
        #expect(Target(uri: "/api/v2/files/dat-1/content/BDMV%2FSTREAM%2F00001.m2ts") == .content("dat-1", "BDMV/STREAM/00001.m2ts"))
        #expect(Target(uri: "/api/v2/files/dat-1/content/BDMV/STREAM/00001.m2ts?access=x") == .content("dat-1", "BDMV/STREAM/00001.m2ts"))
        #expect(Target(uri: "/api/v2/files/dat-1/content/") == .content("dat-1", ""))
        // T4: percent-encoded segments (`-` as `%2D`) are the same
        #expect(Target(uri: "/api/v2/files/dat%2D1/content/BDMV%2F") == .content("dat-1", "BDMV/"))
        #expect(Target(uri: "/api/v2/titles/tit%2D7") == Target(uri: "/api/v2/titles/tit-7"))
        #expect(Target(uri: "/api/v2/files/dat%2D3/stream") == Target(uri: "/api/v2/files/dat-3/stream"))
        #expect(Target(uri: "/api/v2/files/dat-1/content") == .content("dat-1", ""))
        #expect(Target(uri: "/api/v2/files/dat-1/content/BDMV/") == .content("dat-1", "BDMV/"))
        #expect(Target(uri: "/api/v2/files/dat-1/content/a+b%20c") == .content("dat-1", "a+b c"))
        #expect(Target(uri: "/api/v2/files/dat-1/contentx") == nil)
        #expect(Target(uri: "/api/v2/files/dat-1/content/x")?.mediaFile == 1)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func filesAndFolder() async throws {
        try await Self.withDiscImage { u in
            let id = try #require(u.ids["disc.iso"])
            let base = "/api/v2/files/\(id)/content/"
            let root = try await H.curl(u, base)
            #expect(root.status == 200)
            let w = try JSONDecoder().decode(DiscImageFolder.self, from: Data(root.body))
            #expect(w.path == "" && w.items.contains(.init(name: "BDMV", directory: true, size: nil)))
            let bdmv = try JSONDecoder().decode(DiscImageFolder.self, from: Data(try await H.curl(u, base + "BDMV%2F").body))
            #expect(bdmv.path == "BDMV/")
            #expect(bdmv.items == [.init(name: "STREAM", directory: true, size: nil), .init(name: "index.bdmv", directory: false, size: 8)])

            let whole = try await H.curl(u, base + "BDMV%2FSTREAM%2F00001.m2ts")
            #expect(whole.status == 200 && whole.body == Self.stream)
            #expect(whole.header["content-type"] == "video/mp2t" && whole.header["accept-ranges"] == "bytes")
            let part = try await H.curl(u, base + "BDMV/STREAM/00001.m2ts", ["-H", "Range: bytes=200000-200999"])
            #expect(part.status == 206 && part.body == Array(Self.stream[200_000..<201_000]))
            #expect(part.header["content-range"] == "bytes 200000-200999/300000")
            #expect(try await H.curl(u, base + "BDMV%2Fstream%2F00001.M2TS").status == 200)   // ISO names are case-insensitive
            #expect(try await H.curl(u, base + "BDMV%2FSTREAM%2F00001.m2ts", ["-H", "Range: bytes=400000-"]).status == 416)
            #expect(try await H.curl(u, base + "BDMV%2Fmissing.m2ts").status == 404)
            #expect(try await H.curl(u, base + "BDMV%2Findex.bdmv%2F").status == 404)
            #expect(try await H.curl(u, base + "..%2F..%2Fetc%2Fpasswd").status == 404)
            #expect(try await H.curl(u, "/api/v2/files/\(u.ids["klein.mkv"]!)/content/").status == 404)
            // Without a token, access as for /stream
            #expect(try await H.curl(u, base + "BDMV%2Findex.bdmv", register: false).status == 401)

            let chapters = try await H.curl(u, "/api/v2/files/\(id)/chapters")
            #expect(chapters.status == 200 && String(decoding: chapters.body, as: UTF8.self).contains("\"items\":[]"))
            let ut = try await H.curl(u, "/api/v2/files/\(id)/subtitles")
            #expect(ut.status == 200 && String(decoding: ut.body, as: UTF8.self).contains("\"items\":[]"))
            #expect(try await H.curl(u, "/api/v2/files/dat-999/subtitles").status == 404)

            let server = try await H.curl(u, "/api/v2/server", register: false)
            #expect(String(decoding: server.body, as: UTF8.self).contains("disc_image_content"))
        }
    }

    @Test func readOverSections() async throws {
        try await withTempDirectory { v in
            let bytes = (0..<100).map { UInt8($0) }
            try writeFile(v + "/a", bytes)
            let fd = open(v + "/a", O_RDONLY)
            defer { close(fd) }
            // File: 10 bytes from 50, 5-byte gap, 10 bytes from 20
            let map = [Segment(position: 50, length: 10), Segment(position: nil, length: 5), Segment(position: 20, length: 10)]
            let b = try Delivery.readInto(fd: fd, fromPoint: 8, count: 12, map: map, in: ByteBufferAllocator().buffer(capacity: 12))
            #expect(Array(b.readableBytesView) == [58, 59, 0, 0, 0, 0, 0, 20, 21, 22, 23, 24])
            #expect(throws: DeliveryError.self) {
                try Delivery.readInto(fd: fd, fromPoint: 20, count: 10, map: map, in: ByteBufferAllocator().buffer(capacity: 10))
            }
        }
    }

    /// Real Blu-ray disc image: chapters of the main playlist with times.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Testdaten/the-loved-ones.img")))
    func chapterOneBluray() async throws {
        let p = NSHomeDirectory() + "/Testdaten/the-loved-ones.img"
        let k = try await RequestHandler.chapterRead(p, tech: Tech(container: .img), playlist: nil)
        #expect(k.count > 5)
        #expect(k.first?.start == 0 && k.first?.number == 1)
        #expect(zip(k, k.dropFirst()).allSatisfy { $0.start < $1.start })
    }
}
