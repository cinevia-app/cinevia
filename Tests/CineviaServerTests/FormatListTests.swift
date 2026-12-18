import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests
private let testMedia = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../check/test-media").standardized.path

/// Brief 68 item 1 (server session 73): `TitleSummary.formats`, `resolution`, `hdr` and the filters `format`, `hdr`.
@Suite("Formats in the title list", .serialized, .timeLimit(.minutes(5)))
struct FormatListTests {
    @Test func grade() {
        #expect(FormatFeature.level(width: 3840, height: 2160) == 3)
        #expect(FormatFeature.level(width: 3840, height: 1600) == 3)   // 4K without bars
        #expect(FormatFeature.level(width: 1920, height: 800) == 2)    // 1080p without bars
        #expect(FormatFeature.level(width: 1280, height: 720) == 2)
        #expect(FormatFeature.level(width: 720, height: 576) == 1)
        #expect(FormatFeature.level(width: 0, height: 0) == nil)

        var m = FormatFeature()
        #expect(m.formats == nil && m.resolution == nil && m.hdrList == nil)
        m.take(width: 720, height: 576, hdrJSON: #"["sdr"]"#)
        #expect(m.formats == ["dvd"] && m.resolution == "576p" && m.hdrList == nil)
        m.take(width: 1920, height: 800, hdrJSON: nil)
        #expect(m.formats == ["bluray", "dvd"] && m.resolution == "1080p")
        m.take(width: 3840, height: 2160, hdrJSON: #"["dv8", "hdr10"]"#)
        #expect(m.formats == ["uhd", "bluray", "dvd"] && m.resolution == "2160p")
        #expect(m.hdrList == [.hdr10, .dv8])
        // a worse variant afterwards does not change the best resolution
        m.take(width: 1280, height: 720, hdrJSON: nil)
        #expect(m.resolution == "2160p")
        var n = FormatFeature()
        n.take(width: 1280, height: 720, hdrJSON: nil)
        n.take(width: 640, height: 480, hdrJSON: #"[]"#)
        #expect(n.resolution == "720p" && n.formats == ["bluray", "dvd"])
        n.take(width: nil, height: nil, hdrJSON: #"["hdr10"]"#)   // without video nothing counts
        #expect(n.hdrList == nil)
    }

    /// Needs three test media (`check/test-media.sh`); if one is missing (such as the HDR10 medium in the public
    /// export), the test is skipped.
    @Test(.enabled(if: ["hevc10-2160p23976-hdr10.mkv", "h264-1080p23976-sdr.mkv", "h264-576p25-pal.mkv"]
        .allSatisfy { FileManager.default.fileExists(atPath: testMedia + "/" + $0) }))
    func overHTTP() async throws {
        try await H.withServer(source: { q in
            let fm = FileManager.default
            try fm.copyItem(atPath: testMedia + "/hevc10-2160p23976-hdr10.mkv", toPath: q + "/Large Format One (2001).mkv")
            try fm.copyItem(atPath: testMedia + "/h264-1080p23976-sdr.mkv", toPath: q + "/Medium Format Two (2002).mkv")
            try fm.copyItem(atPath: testMedia + "/h264-576p25-pal.mkv", toPath: q + "/Small Format Three (2003).mkv")
        }) { u in
            func list(_ query: String) async throws -> (status: Int, title: [TitleSummary]) {
                let a = try await H.curl(u, "/api/v2/titles?" + query)
                guard a.status == 200 else { return (a.status, []) }
                return (a.status, try WireProtocol.decoder.decode(SearchResult.self, from: Data(a.body)).items)
            }
            let all = try await list("limit=100").title
            func item(_ name: String) -> TitleSummary? { all.first { $0.title.contains(name) } }
            let one = try #require(item("One")), two = try #require(item("Two")), three = try #require(item("Three"))
            #expect(one.formats == ["uhd"] && one.resolution == "2160p" && one.hdr == [.hdr10])
            #expect(two.formats == ["bluray"] && two.resolution == "1080p" && two.hdr == nil)
            #expect(three.formats == ["dvd"] && three.resolution == "576p" && three.hdr == nil)

            #expect(try await list("format=uhd").title.map(\.id) == [one.id])
            #expect(Set(try await list("format=uhd&format=dvd").title.map(\.id)) == [one.id, three.id])
            #expect(try await list("hdr=true").title.map(\.id) == [one.id])
            let withoutHDR = try await list("hdr=false")
            // the test server has its own files next to them (gross.m2ts, klein.mkv, leer.mkv)
            let without = Set(withoutHDR.title.map(\.id))
            #expect(without.isSuperset(of: [two.id, three.id]) && !without.contains(one.id), "\(withoutHDR.status) \(withoutHDR.title.map(\.title))")
            #expect(try await list("format=4k").status == 400)
            #expect(try await list("hdr=maybe").status == 400)

            // raw JSON: the fields are named as openapi.yaml names them

            let raw = String(decoding: try await H.curl(u, "/api/v2/titles?format=uhd").body, as: UTF8.self)
            #expect(raw.contains(#""formats":["uhd"]"#) && raw.contains(#""resolution":"2160p""#) && raw.contains(#""hdr":["hdr10"]"#), "\(raw)")
        }
    }
}
