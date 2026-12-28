import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

@Suite("Negotiation", .timeLimit(.minutes(3)))
struct NegotiateTests {
    static func variant(_ id: String, role: FileRole = .original, container: Container = .mkv, video: VideoCodec = .hevc,
                        hdr: [HDR] = [.hdr10], audio: [AudioTrack], reachable: Bool = true, bitrate: Int = 40_000_000) -> File {
        File(id: id, titleId: "tit-1", kind: .mkv, role: role, derivedFrom: role == .conversion ? "dat-1" : nil,
              locations: [Location(id: "ort-\(id)", sourceId: "qu-filme", path: "\(id).mkv", reachable: reachable)],
              tech: Tech(duration: 7200, bitrate: bitrate, container: container,
                               video: .init(codec: video, width: 3840, height: 2160, frameRate: 23.976, hdr: hdr),
                               audio: audio, subtitles: [SubtitleTrack(track: 5, format: .pgs, language: "de")]))
    }

    static let appleTV = Capabilities(container: [.mkv, .mp4], video: [.hevc, .h264], hdr: [.hdr10, .hlg],
                                      audio: [.ac3, .eac3, .aac], subtitles: [.pgs], maxBitrate: 95_000_000,
                                      maxResolution: Resolution(width: 3840, height: 2160))

    @Test func originalAndFallback() {
        let dv = Self.variant("dat-1", hdr: [.dv7, .hdr10], audio: [AudioTrack(track: 2, codec: .dtshd, core: .dts, language: "en"),
                                                                    AudioTrack(track: 3, codec: .ac3, language: "de")])
        let a = Negotiate.response(titleId: "tit-1", variants: [dv], Self.appleTV, languages: ["de"])
        #expect(a.offers.count == 1 && a.rejected.isEmpty)
        let o = a.offers[0]
        #expect(o.rank == 1 && o.kind == .original && o.proto == .range && o.url == "/api/v2/files/dat-1/stream")
        #expect(o.hdrEffective == .hdr10 && o.suitability == .limited && o.audio?.map(\.track) == [3])
        #expect(Set(o.limitations?.map(\.code) ?? []) == [.hdrFallback, .audioCodec])
        #expect(o.subtitles?.first?.method == .embedded)
        // with DTS core
        var withDTS = Self.appleTV
        withDTS.audioPassThrough = [.dts]
        let k = Negotiate.response(titleId: "tit-1", variants: [dv], withDTS, languages: [])
        #expect(k.offers[0].audio?.first { $0.track == 2 }?.viaCore == true)
        #expect(k.offers[0].limitations?.contains { $0.code == .audioOnlyCore } == true)
    }

    /// Addendum g: VobSub from a DVD can be displayed if the client reports `vobsub` (embedded);
    /// otherwise limited, because there is no WebVTT from a disc image.
    @Test func locationInTheURL() throws {
        var d = Self.variant("dat-1", audio: [AudioTrack(track: 1, codec: .eac3, channels: 6, language: "ger")])
        let a = Negotiate.response(titleId: "tit-1", variants: [d], Self.appleTV, languages: [])
        #expect(try #require(a.offers.first).url == "/api/v2/files/dat-1/stream")
        // two locations, the first offline: offer and URL name the second
        d.locations[0].reachable = false
        d.locations.append(Location(id: "ort-9", sourceId: "qu-library", path: "Film.mkv", reachable: true))
        let b = try #require(Negotiate.response(titleId: "tit-1", variants: [d], Self.appleTV, languages: []).offers.first)
        #expect(b.locationId == "ort-9" && b.url == "/api/v2/files/dat-1/stream?location=ort-9")
    }

    @Test func vobsubDisplayable() {
        var dvd = Self.variant("dat-157", container: .iso, video: .mpeg2, hdr: [.sdr], audio: [AudioTrack(track: 128, codec: .ac3, language: "en")],
                               bitrate: 8_000_000)
        dvd.tech.video?.width = 720
        dvd.tech.video?.height = 576
        dvd.tech.subtitles = [SubtitleTrack(track: 32, format: .vobsub, language: "en"), SubtitleTrack(track: 33, format: .vobsub, language: "de")]
        var app = Self.appleTV
        app.container = [.iso, .mkv]
        app.video = [.mpeg2, .hevc]
        app.hdr = [.sdr]
        app.subtitles = [.vobsub, .pgs, .webvtt]
        let a = Negotiate.response(titleId: "tit-1", variants: [dvd], app, languages: ["en"])
        #expect(a.offers.count == 1 && a.offers[0].suitability == .full, "\(a.offers.first?.limitations ?? [])")
        #expect(a.offers[0].subtitles?.map(\.method) == [.embedded, .embedded])
        app.subtitles = [.pgs, .webvtt]
        let b = Negotiate.response(titleId: "tit-1", variants: [dvd], app, languages: ["en"])
        #expect(b.offers[0].suitability == .limited && b.offers[0].subtitles?.isEmpty != false)
        #expect(b.offers[0].limitations?.contains { $0.code == .subtitles } == true)
    }

    @Test func rejectAndSuggestion() {
        let onlyDTS = Self.variant("dat-1", audio: [AudioTrack(track: 2, codec: .dts, language: "de")])
        var tv = Self.appleTV
        let a = Negotiate.response(titleId: "tit-1", variants: [onlyDTS], tv, languages: ["de"])
        #expect(a.offers.isEmpty && a.rejected.first?.reasons.map(\.code) == [.audioCodec])
        #expect(a.suggestion?.action == .requestConversion && a.suggestion?.job?.kind == .convertAudio)
        #expect(a.suggestion?.job?.target?.audio == .eac3 && a.suggestion?.job?.fileId == "dat-1")

        // conversion with E-AC-3 present: it comes, full, no suggestion
        let audio = Self.variant("dat-2", role: .conversion, audio: [AudioTrack(track: 2, codec: .eac3, language: "de")])
        let b = Negotiate.response(titleId: "tit-1", variants: [onlyDTS, audio], tv, languages: ["de"])
        #expect(b.offers.map(\.fileId) == ["dat-2"] && b.offers[0].kind == .conversion && b.offers[0].suitability == .full)
        #expect(b.suggestion == nil)

        // video, container, bitrate, source
        tv.video = [.h264]
        tv.container = [.mp4]
        tv.maxBitrate = 20_000_000
        let c = Negotiate.response(titleId: "tit-1", variants: [Self.variant("dat-3", audio: [], reachable: false)], tv, languages: [])
        #expect(Set(c.rejected[0].reasons.map(\.code)) == [.sourceOffline, .container, .videoCodec, .bitrate])
        #expect(c.suggestion?.action == .checkSource)
    }

    /// HD DVD: the encrypted image is rejected with a reason that helps, the MKV of the same title plays
    @Test func encryptedImage() {
        var image = Self.variant("dat-1", container: .img, audio: [])
        image.tech = Tech(container: .img, discFormat: .hddvd, encrypted: true)
        var client = Self.appleTV
        client.container.append(.img)
        let movie = Self.variant("dat-2", audio: [AudioTrack(track: 2, codec: .eac3, language: "ger")])
        let both = Negotiate.response(titleId: "tit-1", variants: [image, movie], client, languages: ["de"])
        #expect(both.offers.map(\.fileId) == ["dat-2"] && both.rejected.map(\.fileId) == ["dat-1"])
        let alone = Negotiate.response(titleId: "tit-1", variants: [image], client, languages: ["de"])
        #expect(alone.offers.isEmpty && alone.rejected[0].reasons.map(\.textCode) == ["disc_encrypted"])
        // readable image: the client decides
        image.tech.encrypted = nil
        #expect(Negotiate.response(titleId: "tit-1", variants: [image], client, languages: []).offers.count == 1)
    }

    @Test func order() {
        let de = Self.variant("dat-1", audio: [AudioTrack(track: 2, codec: .ac3, language: "en")])
        let en = Self.variant("dat-2", audio: [AudioTrack(track: 2, codec: .ac3, language: "de")])
        let a = Negotiate.response(titleId: "tit-1", variants: [de, en], Self.appleTV, languages: ["de"])
        #expect(a.offers.map(\.fileId) == ["dat-2", "dat-1"] && a.offers.map(\.rank) == [1, 2])
        #expect(a.offers[1].limitations?.map(\.code) == [.language])
    }
}

@Suite("Negotiation with rules, frame rate, access", .timeLimit(.minutes(3)))
struct NegotiateRulesTests {
    static let webOSRules = [
        CapabilityRule(when: RuleCondition(container: [.mkv, .m2ts, .mp4], fromResolution: Resolution(width: 3840, height: 2160)),
                         only: RuleOutcome(video: [.hevc, .h264], audio: [.ac3, .eac3, .aac]),
                         hint: "webOS - for UHD in MKV, MP4 and TS only H.264/HEVC with DD, DD+ or AAC"),
        CapabilityRule(when: RuleCondition(container: [.mkv, .m2ts, .mpegPs]), only: RuleOutcome(hdr: [.sdr, .hdr10, .hlg]),
                         hint: "webOS - Dolby Vision only from MP4 and HLS"),
    ]
    static func webOS(_ rules: [CapabilityRule]? = nil) -> Capabilities {
        Capabilities(container: [.mkv, .m2ts, .mpegPs, .mp4, .hls], video: [.hevc, .h264, .mpeg2, .av1],
                     hdr: [.sdr, .hdr10, .hlg, .dv5, .dv8], audio: [.ac3, .eac3, .aac, .pcm, .opus, .dts, .dtshd],
                     subtitles: [.webvtt], maxBitrate: 60_000_000, maxResolution: Resolution(width: 3840, height: 2160), rules: rules)
    }

    /// Example NegotiateRulesWebOS from protocol/openapi.yaml: both rules apply.
    @Test func rulesWebOS() throws {
        let d = NegotiateTests.variant("dat-7", hdr: [.hdr10, .dv8], audio: [AudioTrack(track: 1, codec: .dtshd, core: .dts, language: "en"),
                                                                           AudioTrack(track: 2, codec: .eac3, language: "de")],
                                        bitrate: 52_000_000)
        let without = Negotiate.response(titleId: "tit-1", variants: [d], Self.webOS(), languages: ["de", "en"])
        #expect(without.offers[0].hdrEffective == .dv8 && without.offers[0].audio?.count == 2)

        let e = Negotiate.response(titleId: "tit-1", variants: [d], Self.webOS(Self.webOSRules), languages: ["de", "en"])
        let a = try #require(e.offers.first)
        #expect(a.kind == .original && a.suitability == .limited && a.hdrEffective == .hdr10)
        #expect(a.audio?.map(\.track) == [2])
        let reasons = a.limitations ?? []
        let hdr = try #require(reasons.first { $0.code == .hdrFallback })
        let audio = try #require(reasons.first { $0.code == .audioCodec })
        #expect(hdr.text == "dv8 is shown as hdr10 (webOS - Dolby Vision only from MP4 and HLS)" && hdr.rule == 1)
        #expect(audio.text.hasSuffix("(webOS - for UHD in MKV, MP4 and TS only H.264/HEVC with DD, DD+ or AAC)") && audio.rule == 0)
        // PGS subtitles without a rule cannot be displayed: no index
        #expect(reasons.first { $0.code == .subtitles }?.rule == nil)
        // im JSON
        let j = try JSONValue.off(e)
        #expect(j["offers"]?.list?.first?["limitations"]?.list?.compactMap { $0["rule"]?.whole }.sorted() == [0, 1])

        // HD variant: rule 0 does not apply (below 3840x2160)
        var hd = d
        hd.tech.video?.width = 1920
        hd.tech.video?.height = 1080
        let h = Negotiate.response(titleId: "tit-1", variants: [hd], Self.webOS(Self.webOSRules), languages: [])
        #expect(h.offers[0].audio?.count == 2 && h.offers[0].limitations?.compactMap(\.rule) == [1])

        // rule scales down so far that it is rejected: reason with index
        let strict = [CapabilityRule(when: RuleCondition(video: [.hevc]), only: RuleOutcome(audio: [.aac]))]
        let s = Negotiate.response(titleId: "tit-1", variants: [d], Self.webOS(strict), languages: [])
        #expect(s.offers.isEmpty && s.rejected[0].reasons.map(\.code) == [.audioCodec] && s.rejected[0].reasons[0].rule == 0)

        // max_bitrate als Minimum
        let bit = [CapabilityRule(when: RuleCondition(), only: RuleOutcome(maxBitrate: 40_000_000), hint: "Wi-Fi")]
        let b = Negotiate.response(titleId: "tit-1", variants: [d], Self.webOS(bit), languages: [])
        #expect(b.rejected[0].reasons.first?.text == "52 Mbit/s above 40 Mbit/s (Wi-Fi)" && b.rejected[0].reasons.first?.rule == 0)
    }

    @Test func frameRateAndSmoothing() throws {
        let o = NegotiateTests.variant("dat-1", hdr: [.hdr10, .dv8], audio: [AudioTrack(track: 2, codec: .eac3, language: "de")])
        var g = NegotiateTests.variant("dat-2", role: .conversion, hdr: [.hdr10], audio: [AudioTrack(track: 2, codec: .eac3, language: "de")])
        g.tech.video?.frameRate = 59.94
        g.origin = .converter
        var f = NegotiateTests.appleTV
        f.hdr = [.hdr10, .dv8]
        f.frameRateMax = 60

        f.frameRateSmoothing = .upfront
        let v = Negotiate.response(titleId: "tit-1", variants: [o, g], f, languages: ["de"])
        #expect(v.offers.map(\.fileId) == ["dat-2", "dat-1"] && v.suggestion == nil)
        #expect(v.offers[0].limitations?.contains { $0.code == .hdrFallback && $0.text == "Dolby Vision only in the original" } == true)

        f.frameRateSmoothing = .none
        #expect(Negotiate.response(titleId: "tit-1", variants: [o, g], f, languages: ["de"]).offers.map(\.fileId) == ["dat-1", "dat-2"])

        // requested 50: the 59.94 variant is above it and does not move to the front; rejected via frame_rate_max
        f.frameRateSmoothing = .upfront
        f.frameRateMax = 50
        let w = Negotiate.response(titleId: "tit-1", variants: [o, g], f, languages: ["de"])
        #expect(w.offers.map(\.fileId) == ["dat-1"] && w.rejected.first?.reasons.map(\.code.rawValue) == ["frame_rate"])
        // ... and because no matching smoothed variant exists: suggestion smooth with 50
        #expect(w.suggestion?.job?.kind == .smooth && w.suggestion?.job?.parameter?["frame_rate"]?.number == 50)
        // the rate requested in the request takes precedence over frame_rate_max
        f.frameRateMax = 60
        let x = Negotiate.response(titleId: "tit-1", variants: [o, g], f, languages: ["de"], frameRate: 30)
        #expect(x.offers.first?.fileId == "dat-1" && x.suggestion?.job?.parameter?["frame_rate"]?.number == 30)
    }

    @Test func remux() throws {
        let d = NegotiateTests.variant("dat-1", video: .h264, hdr: [], audio: [AudioTrack(track: 2, codec: .dtshd, core: .dts, language: "en"),
                                                                         AudioTrack(track: 3, codec: .ac3, language: "de")])
        #expect(HLS.possible(d))
        var f = Capabilities(container: [.mp4, .hls], video: [.h264], audio: [.ac3, .eac3, .aac], audioPassThrough: [.dts], subtitles: [.webvtt])
        let a = try #require(Negotiate.response(titleId: "tit-1", variants: [d], f, languages: ["de"], hls: HLS.possible,
                                                access: { _ in "z1_t" }).offers.first)
        #expect(a.kind == .remux && a.proto == .hls && a.container == .hls && a.url == "/api/v2/files/dat-1/hls/master.m3u8?access=z1_t&languages=de")
        // DTS core does not work in remux: only AC-3, and the subtitles are missing (still)
        #expect(a.audio?.map(\.track) == [3] && a.audio?.allSatisfy { $0.viaCore == false } == true)
        #expect(Set(a.limitations?.map(\.code) ?? []) == [.audioCodec, .subtitles])
        // Without hls in the capabilities: rejected because of the container; likewise without remux on the server
        f.container = [.mp4]
        #expect(Negotiate.response(titleId: "tit-1", variants: [d], f, languages: [], hls: HLS.possible).rejected.first?.reasons.first?.code == .container)
        f.container = [.mp4, .hls]
        #expect(Negotiate.response(titleId: "tit-1", variants: [d], f, languages: []).rejected.first?.reasons.first?.code == .container)
        // container fits: original, no remux
        f.container = [.mkv, .hls]
        #expect(Negotiate.response(titleId: "tit-1", variants: [d], f, languages: [], hls: HLS.possible).offers.first?.kind == .original)
        // only DTS: no remux possible
        let onlyDTS = NegotiateTests.variant("dat-2", video: .h264, hdr: [], audio: [AudioTrack(track: 2, codec: .dts, language: "de")])
        #expect(!HLS.possible(onlyDTS))
    }

    /// Only DTS-HD (Arbitrage, `dat-296`) or only LPCM: no remux with audio, suggestion `convert_audio` (offen.md 49).
    @Test(arguments: [AudioCodec.dtshd, .pcm, .dts])
    func onlyAudioWithoutHLS(_ codec: AudioCodec) throws {
        var d = NegotiateTests.variant("dat-1", container: .m2ts, video: .h264, hdr: [], audio: [AudioTrack(track: 4352, codec: codec, core: codec == .dtshd ? .dts : nil, language: "en")])
        d.kind = .m2ts
        let f = Capabilities(container: [.mp4, .hls], video: [.h264], audio: [.ac3, .eac3, .aac], subtitles: [.webvtt])
        let response = Negotiate.response(titleId: "tit-1", variants: [d], f, languages: ["en"], hls: HLS.possible, hlsWithoutAudio: HLS.possibleWithoutAudio)
        #expect(response.offers.isEmpty)
        #expect(response.suggestion?.job?.kind == .convertAudio && response.suggestion?.job?.target?.audio == .eac3,
                "\(String(describing: response.suggestion)) \(response.rejected)")
        // VC-1 (Blade Runner, dat-301) cannot be carried by HLS: no suggestion for the audio
        var vc1 = d
        vc1.tech.video?.codec = .vc1
        #expect(Negotiate.response(titleId: "tit-1", variants: [vc1], f, languages: [], hls: HLS.possible, hlsWithoutAudio: HLS.possibleWithoutAudio).suggestion == nil)
    }

    /// TrueHD on Blu-ray (M2TS, also in the disc image): the remux delivers the AC-3 core (offen.md 49); in MKV
    /// there is none. DTS-HD stays out, and there is the suggestion `convert_audio`.
    @Test func trueHDCoreInRemux() throws {
        let tracks = [AudioTrack(track: 4352, codec: .truehd, core: .ac3, language: "en"), AudioTrack(track: 4353, codec: .dtshd, core: .dts, language: "de")]
        let m2ts = NegotiateTests.variant("dat-1", container: .m2ts, video: .h264, hdr: [], audio: tracks)
        #expect(HLS.possible(m2ts))
        let f = Capabilities(container: [.mp4, .hls], video: [.h264], audio: [.ac3, .aac], subtitles: [.webvtt])
        let response = Negotiate.response(titleId: "tit-1", variants: [m2ts], f, languages: ["en"], hls: HLS.possible)
        let a = try #require(response.offers.first)
        #expect(a.kind == .remux && a.audio?.map(\.track) == [4352] && a.audio?.first?.codec == .ac3 && a.audio?.first?.viaCore == true)
        let codes = Set(a.limitations?.map(\.code) ?? [])
        #expect(codes.contains(.audioOnlyCore) && codes.contains(.audioCodec))
        #expect(response.suggestion?.job?.kind == .convertAudio && response.suggestion?.textCode == "suggestion_convert_audio")
        // E-AC-3 with AC-3 core (Blu-ray 0x84, dat-456): the core in the remux, E-AC-3 in the original
        let dd = NegotiateTests.variant("dat-3", container: .m2ts, video: .h264, hdr: [], audio: [AudioTrack(track: 4353, codec: .eac3, core: .ac3, language: "de")])
        let g = Capabilities(container: [.mp4, .hls], video: [.h264], audio: [.ac3, .eac3], subtitles: [.webvtt])
        let r = try #require(Negotiate.response(titleId: "tit-1", variants: [dd], g, languages: ["de"], hls: HLS.possible).offers.first)
        #expect(r.kind == .remux && r.audio?.first?.codec == .ac3 && r.audio?.first?.viaCore == true)
        var withMKV = g
        withMKV.container.append(.m2ts)
        let o = try #require(Negotiate.response(titleId: "tit-1", variants: [dd], withMKV, languages: ["de"], hls: HLS.possible).offers.first)
        #expect(o.kind == .original && o.audio?.first?.codec == .eac3 && o.audio?.first?.viaCore == false)
        // MKV: TrueHD without a core, only DTS-HD next to it: no remux
        var mkv = m2ts
        mkv.tech.container = .mkv
        mkv.tech.audio[0].core = nil
        #expect(!HLS.possible(mkv))
        mkv.tech.audio[0].core = .ac3
        #expect(!HLS.possible(mkv))
    }

    @Test func access() {
        let m = MediaAccess(key: Array("geheim".utf8))
        let z = m.issue(file: 7, token: 3, now: 1000)
        #expect(z.hasPrefix("z1_7.3.22600."))
        #expect(m.check(z, file: 7, now: 1001) == 3)
        #expect(m.check(z, file: 8, now: 1001) == nil)
        #expect(m.check(z, file: 7, now: 22600) == nil)
        #expect(m.check(z.replacingOccurrences(of: "z1_7.3.22600", with: "z1_7.3.99999"), file: 7, now: 1001) == nil)
        #expect(MediaAccess(key: Array("different".utf8)).check(z, file: 7, now: 1001) == nil)
        // RFC 4231, Fall 2
        let h = MediaAccess.hmac(Array("Jefe".utf8), Array("what do ya want for nothing?".utf8))
        #expect(hex(h).lowercased() == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
    }
}

/// `disc_image_content` (docs/offen.md 28): Blu-ray in a disc image as the inner M2TS for clients without a UDF reader.
@Suite("Aushandeln abbild_inhalt", .timeLimit(.minutes(3)))
struct DiscImageContentTests {
    static func iso() -> File {
        var d = NegotiateTests.variant("dat-7", container: .iso, audio: [AudioTrack(track: 2, codec: .ac3, language: "de")])
        d.tech.playlist = .init(number: 21, name: "00021.mpls")
        return d
    }

    @Test func innerFileInsteadOfDiscImage() {
        let d = Self.iso()
        var f = NegotiateTests.appleTV
        f.container = [.mkv, .m2ts]
        #expect(DiscImageClip.asked(d, f))
        let a = Negotiate.response(titleId: "tit-1", variants: [d], f, languages: [], inner: { _ in .init(path: "content/BDMV/STREAM/00021.m2ts", container: .m2ts) })
        let o = try? #require(a.offers.first)
        #expect(o?.kind == .discImageContent && o?.proto == .range && o?.container == .m2ts && o?.playlist == 21)
        #expect(o?.url == "/api/v2/files/dat-7/content/BDMV/STREAM/00021.m2ts")
        #expect(o?.audio?.map(\.track) == [2] && o?.subtitles?.first?.method == .embedded)
        // without a single clip: rejected as before
        let without = Negotiate.response(titleId: "tit-1", variants: [d], f, languages: [])
        #expect(without.offers.isEmpty && without.rejected.first?.reasons.first?.code == .container)
        // client reads disc images itself: original, not asked
        f.container = [.iso, .m2ts]
        #expect(!DiscImageClip.asked(d, f))
        #expect(Negotiate.response(titleId: "tit-1", variants: [d], f, languages: [], inner: { _ in .init(path: "x", container: .m2ts) }).offers.first?.kind == .original)
        // without M2TS: nothing
        f.container = [.mkv]
        #expect(!DiscImageClip.asked(d, f))
        // several clips: title stream
        f.container = [.mkv, .m2ts]
        let t = Negotiate.response(titleId: "tit-1", variants: [d], f, languages: [], inner: { _ in .init(path: "title-stream", container: .m2ts) })
        #expect(t.offers.first?.kind == .discImageContent && t.offers.first?.url == "/api/v2/files/dat-7/title-stream")
    }

    /// DVD title as MPEG-PS for clients that report `mpeg_ps` and MPEG-2, but not disc images.
    @Test func dvdTitleStream() {
        var d = NegotiateTests.variant("dat-8", container: .iso, audio: [AudioTrack(track: 128, codec: .ac3, language: "de")])
        d.tech.video = .init(codec: .mpeg2, width: 720, height: 576)
        d.tech.playlist = .init(number: 1, name: "title-1")
        var f = NegotiateTests.appleTV
        f.container = [.mkv, .m2ts]
        #expect(!DiscImageClip.asked(d, f))
        f.container = [.mkv, .mpegPs]
        f.video.append(.mpeg2)
        #expect(DiscImageClip.asked(d, f))
        let a = Negotiate.response(titleId: "tit-1", variants: [d], f, languages: [], inner: { _ in .init(path: "title-stream", container: .mpegPs) })
        let o = a.offers.first
        #expect(o?.kind == .discImageContent && o?.container == .mpegPs && o?.url == "/api/v2/files/dat-8/title-stream", "\(a)")
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func clipFromTheDiscImage() async throws {
        try await withTempDirectory { v in
            let folder = v + "/disc"
            try writeFile(folder + "/BDMV/index.bdmv", Array("INDX0200".utf8))
            try writeFile(folder + "/BDMV/PLAYLIST/00021.mpls", MainPlaylistTests.mpls([("00021", 0, 6404)]))
            try writeFile(folder + "/BDMV/PLAYLIST/00030.mpls", MainPlaylistTests.mpls([("00030", 0, 3000), ("00031", 0, 3000)]))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-udf-version", "2.50", "-o", v + "/a.iso", "-default-volume-name", "A", folder]
            try await p.runLet()
            try #require(p.terminationStatus == 0)
            func variant(_ n: Int) -> File {
                var d = Self.iso()
                d.tech.playlist = .init(number: n, name: String(100_000 + n).dropFirst() + ".mpls")
                return d
            }
            #expect(await DiscImageClip.inner(v + "/a.iso", variant(21)) == .init(path: "content/BDMV/STREAM/00021.m2ts", container: .m2ts))
            #expect(await DiscImageClip.inner(v + "/a.iso", variant(30)) == .init(path: "title-stream", container: .m2ts))    // zwei Clips
            #expect(await DiscImageClip.inner(v + "/a.iso", variant(99)) == nil)
            #expect(await DiscImageClip.inner(v + "/fehlt.iso", variant(21)) == nil)
        }
    }
}
