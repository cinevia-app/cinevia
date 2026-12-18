import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// `hls_disc_image` (server brief 69, path 2): also offer Blu-ray and UHD disc images as an HLS remux, next to the inner
/// file or the title stream; Dolby Vision in the remux only as the HDR10 base; name languages without HLS-capable audio;
/// `BANDWIDTH` as the peak.
@Suite("Negotiate hls_disc_image", .timeLimit(.minutes(3)))
struct HLSDiscImageOfferTests {
    /// UHD Blu-ray as on the disc: HEVC Main10, HDR10 with DV 7, TrueHD with AC-3 core (eng), DTS (ger), PGS.
    static func uhd() -> File {
        var d = NegotiateTests.variant("dat-9", container: .img, hdr: [.hdr10, .dv7], audio: [
            AudioTrack(track: 4352, codec: .truehd, core: .ac3, language: "eng"),
            AudioTrack(track: 4353, codec: .dts, language: "ger"),
        ], bitrate: 74_000_000)
        d.tech.playlist = .init(number: 800, name: "00800.mpls")
        return d
    }

    /// Engine client like the app: reads M2TS itself (title stream) and can do HLS via the system player.
    static let app = Capabilities(container: [.mkv, .mp4, .m2ts, .hls], video: [.hevc, .h264], hdr: [.hdr10, .dv7, .hlg],
                                  audio: [.ac3, .eac3, .aac], subtitles: [.pgs, .webvtt], maxBitrate: 150_000_000,
                                  maxResolution: Resolution(width: 3840, height: 2160))

    static func response(_ d: File, _ f: Capabilities) -> NegotiateResponse {
        Negotiate.response(titleId: "tit-1", variants: [d], f, languages: ["de"], hls: HLS.possible, hlsWithoutAudio: HLS.possibleWithoutAudio,
                           inner: { _ in .init(path: "title-stream", container: .m2ts) })
    }

    @Test func titleStreamAndRemux() throws {
        let d = Self.uhd()
        #expect(HLS.possible(d))
        let a = Self.response(d, Self.app)
        #expect(a.rejected.isEmpty)
        #expect(a.offers.map(\.kind) == [.discImageContent, .remux] && a.offers.map(\.rank) == [1, 2])
        let titleStream = a.offers[0], remux = a.offers[1]
        #expect(titleStream.url.hasPrefix("/api/v2/files/dat-9/title-stream") && titleStream.hdrEffective == .dv7)
        #expect(remux.url.hasPrefix("/api/v2/files/dat-9/hls/master.m3u8") && remux.url.contains("languages=de"))
        #expect(remux.proto == .hls && remux.container == .hls && remux.playlist == 800 && remux.videoCodec == .hevc)
        // DV 7: in the remux only the HDR10 base, even if the client can do DV, and that is stated
        #expect(remux.hdrEffective == .hdr10)
        let fallback = try #require(remux.limitations?.first { $0.code == .hdrFallback })
        #expect(fallback.textCode == "hdr_fallback" && fallback.textValues?["hdr"] == .text("dv7") && fallback.textValues?["as"] == .text("hdr10"))
        // Audio: TrueHD via the AC-3 core; German has only DTS and is missing in the HLS (audio_missing_hls)
        #expect(remux.audio?.map(\.track) == [4352] && remux.audio?.first?.viaCore == true)
        let missing = remux.limitations?.filter { $0.textCode == "audio_missing_hls" } ?? []
        #expect(missing.count == 1 && missing.first?.textValues?["language"] == .text("ger") && missing.first?.textValues?["codecs"] == .list([.text("dts")]))
        #expect(missing.first?.code == .audioCodec)
        // PGS does not go into the HLS: named as with M2TS
        #expect(remux.limitations?.contains { $0.textCode == "subtitle_not_in_remux" } == true)
        // The inner file does not know audio_missing_hls
        #expect(titleStream.limitations?.contains { $0.textCode == "audio_missing_hls" } != true)
    }

    /// By rule the client chooses only HLS for UHD from the disc image (say an old Apple TV whose engine cannot handle UHD).
    @Test func ruleOnlyHLSForUHD() throws {
        var f = Self.app
        f.rules = [CapabilityRule(when: RuleCondition(container: [.m2ts], fromResolution: Resolution(width: 3840, height: 2160)),
                                     only: RuleOutcome(video: []), hint: "UHD only via HLS")]
        let a = Self.response(Self.uhd(), f)
        #expect(a.offers.map(\.kind) == [.remux] && a.offers.first?.rank == 1 && a.rejected.isEmpty)
        // Blu-ray (1080p) from the same disc image path keeps the title stream first
        var bd = Self.uhd()
        bd.tech.video = .init(codec: .h264, width: 1920, height: 1080, frameRate: 23.976, hdr: [])
        #expect(Self.response(bd, f).offers.map(\.kind) == [.discImageContent, .remux])
    }

    @Test func withoutHLSOnlyTitleStream() {
        var f = Self.app
        f.container = [.mkv, .mp4, .m2ts]
        #expect(Self.response(Self.uhd(), f).offers.map(\.kind) == [.discImageContent])
        // Client without M2TS: as before only the remux (once)
        f.container = [.mp4, .hls]
        #expect(Self.response(Self.uhd(), f).offers.map(\.kind) == [.remux])
    }

    /// Only DTS (The Odyssey UHD on the Pi): no remux, suggestion convert_audio; the title stream stays for an engine with DTS.
    @Test func onlyDTS() {
        var d = Self.uhd()
        d.tech.audio = [AudioTrack(track: 4352, codec: .dtshd, core: .dts, language: "eng"), AudioTrack(track: 4354, codec: .dts, language: "ger")]
        #expect(!HLS.possible(d) && HLS.possibleWithoutAudio(d))
        var f = Self.app
        f.audio = [.ac3, .eac3, .aac, .dts, .dtshd]
        #expect(Self.response(d, f).offers.map(\.kind) == [.discImageContent])
        f.audio = [.ac3, .eac3, .aac]
        f.container = [.mp4, .hls]
        let without = Self.response(d, f)
        #expect(without.offers.isEmpty && without.suggestion?.job?.kind == .convertAudio)
    }

    @Test func withoutDolbyVision() {
        #expect(Negotiate.withoutDolbyVision([.hdr10, .dv7]) == [.hdr10])
        #expect(Negotiate.withoutDolbyVision([.dv8]) == [.hdr10])
        #expect(Negotiate.withoutDolbyVision([.dv8, .hlg]) == [.hlg])
        #expect(Negotiate.withoutDolbyVision([.dv5]) == [.dv5])
        #expect(Negotiate.withoutDolbyVision([.hdr10, .hdr10plus]) == [.hdr10, .hdr10plus])
        // MKV with DV 8 in the remux, client without DV: HDR10 with fallback, as before
        let mkv = NegotiateTests.variant("dat-2", hdr: [.dv8, .hdr10], audio: [AudioTrack(track: 2, codec: .eac3, language: "de")])
        let f = Capabilities(container: [.mp4, .hls], video: [.hevc], hdr: [.hdr10, .dv8], audio: [.eac3])
        let a = Negotiate.response(titleId: "tit-1", variants: [mkv], f, languages: [], hls: HLS.possible).offers.first
        #expect(a?.kind == .remux && a?.hdrEffective == .hdr10 && a?.limitations?.contains { $0.code == .hdrFallback } == true)
    }

    /// BANDWIDTH is the peak of a segment of 2 s or more, AVERAGE-BANDWIDTH the mean (from the bytes between the boundaries).
    @Test func bandwidthFromTheIndex() {
        var v = MatroskaTrack()
        v.kind = .video
        let mb: UInt64 = 1_000_000
        let s: Int64 = 1_000_000_000
        let sections = [
            HLS.Segment(start: 0, end: 6 * s, cluster: 0, readTo: 6 * mb),
            HLS.Segment(start: 6 * s, end: 12 * s, cluster: 6 * mb, readTo: 18 * mb),
            HLS.Segment(start: 12 * s, end: 13 * s, cluster: 18 * mb, readTo: 23 * mb),   // short: does not count toward the peak
        ]
        let i = HLS.Index(tick: 1, video: v, videoItem: [], videoCodecs: "hvc1", audio: [], sections: sections)
        let b = HLS.bandwidth(i)
        #expect(b?.peak == 16_000_000 && b?.medium == Int((23e6 * 8 / 13).rounded()), "\(String(describing: b))")
        let d = Self.uhd()
        let m = HLS.master(i, d, access: nil)
        #expect(m.contains("BANDWIDTH=16000000,AVERAGE-BANDWIDTH=\(b!.medium),RESOLUTION=3840x2160,FRAME-RATE=23.976"))
        #expect(m.contains("VIDEO-RANGE=PQ"))
        // sections of two PlayItems: the boundary to the next clip is readTo, not its position
        var two = sections
        two[2].part = 1
        two[2].cluster = 0
        two[2].readTo = 5 * mb
        #expect(HLS.bandwidth(HLS.Index(tick: 1, video: v, videoItem: [], videoCodecs: "", audio: [], sections: two))?.peak == 16_000_000)
    }
}
