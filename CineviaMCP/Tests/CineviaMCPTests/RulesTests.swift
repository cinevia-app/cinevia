@testable import ExampleCatalog
import CineviaProtocol
import Foundation
import Testing

/// Rules in `Capabilities` during negotiation, and the platform examples in openapi.yaml match
/// the profiles of the example catalog.
@Suite("Negotiation with rules")
struct RulesTests {
    /// Examples from openapi.yaml, as CineviaProtocol extracts them for its tests.
    static func example(_ place: String) throws -> JSONValue {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../CineviaProtocol/Tests/CineviaProtocolTests/Examples.json").standardized
        let all = try JSONValue.readInto(Data(contentsOf: path))["examples"]?.list ?? []
        return try #require(all.first { $0["place"]?.text == place }?["value"], "\(place) missing")
    }

    @Test(arguments: [("apple_tv", "ger-living-room"), ("webos", "ger-bedroom"), ("tizen", "ger-kitchen"), ("android_tv", "ger-shield")])
    func profileEqualExample(_ name: String, _ device: String) throws {
        let request = try Self.example("POST /playback/negotiate request \(name)").asValue(NegotiateRequest.self)
        let g = try #require(ExampleData.devices.first { $0.id == device })
        #expect(request.deviceId == device)
        #expect(request.capabilities == g.capabilities, "\(name): profile in openapi.yaml and example data differ")
    }

    @Test func responseExampleWebOSIsOutputTheCatalog() async throws {
        let expected = try Self.example("POST /playback/negotiate response 200 rules_webos")
        let actual = try JSONValue.off(await Catalog().handleFrom(titleID: "tit-0006", deviceID: "ger-bedroom"))
        #expect(expected.deviation(from: actual) == nil, "\(expected.deviation(from: actual) ?? "")")
    }

    func first(_ title: String, _ device: String) async throws -> Offer {
        try #require(try await Catalog().handleFrom(titleID: title, deviceID: device).offers.first)
    }

    @Test func webOSUHDWithoutDTSundWithoutDV() async throws {
        let a = try await first("tit-0006", "ger-bedroom")
        #expect(a.suitability == .limited)
        #expect(a.hdrEffective == .hdr10)
        #expect(a.audio?.map(\.codec) == [.eac3], "the UHD rule drops DTS-HD and the DTS core")
        #expect(a.limitations?.compactMap(\.rule).sorted() == [0, 1])
        #expect(a.subtitles?.first?.method == .images)
    }

    @Test func webOSFHDKeepsDTS() async throws {
        // The Divide (1080p) on webOS: UHD rule does not apply, DTS-HD stays
        let a = try await first("tit-0001", "ger-bedroom")
        #expect(a.audio?.contains { $0.codec == .dtshd } == true)
        #expect(a.limitations?.contains { $0.rule != nil } != true)
    }

    @Test func androidTVSufficesThroughButNoDVausMKV() async throws {
        let a = try await first("tit-0006", "ger-shield")
        #expect(a.audio?.first?.codec == .dtshd)
        #expect(a.hdrEffective == .hdr10)
        #expect(a.limitations?.first?.code == .hdrFallback)
        #expect(a.limitations?.first?.rule == 0)
        #expect(a.subtitles?.first?.method == .embedded)
    }

    @Test func appleTVShowsDVausMKV() async throws {
        let a = try await first("tit-0006", "ger-living-room")
        #expect(a.hdrEffective == .dv8)
        #expect(a.limitations?.allSatisfy { $0.rule == nil } == true)
    }

    @Test func tizenWithoutDVohneRuleReason() async throws {
        // Tizen cannot do DV at all: fallback without a rule, because never reported
        let a = try await first("tit-0006", "ger-kitchen")
        #expect(a.hdrEffective == .hdr10)
        #expect(a.limitations?.first { $0.code == .hdrFallback }?.rule == nil)
    }

    @Test func subtitleRulePerContainer() async throws {
        // Apple TV: in MKV PGS embedded, via HLS (rule) only as an image schedule
        let k = Catalog()
        var f = ExampleData.appleTV
        f.container = [.hls]
        let a = try #require(try await k.handleFrom(titleID: "tit-0006", capabilities: f, languages: ["de"]).offers.first)
        #expect(a.kind == .remux)
        #expect(a.subtitles?.first?.method == .images)
        let reason = try #require(a.limitations?.first { $0.code == .subtitles })
        #expect(reason.rule == 0)
    }
}
