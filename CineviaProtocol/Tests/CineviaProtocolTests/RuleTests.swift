import CineviaProtocol
import Foundation
import Testing

/// Evaluation of `Capabilities.rules` (openapi.yaml, POST /playback/negotiate, steps 1 to 3).
@Suite("Capability rules")
struct CapabilityRuleTests {
    static let uhd = Resolution(width: 3840, height: 2160)

    /// LG webOS 26 as in the example `NegotiateWebOS`.
    static let webos = Capabilities(
        container: [.mkv, .m2ts, .mpegPs, .mp4, .hls], video: [.hevc, .h264, .mpeg2, .av1],
        hdr: [.sdr, .hdr10, .hlg, .dv5, .dv8], audio: [.ac3, .eac3, .aac, .pcm, .opus, .mp2, .dts, .dtshd],
        subtitles: [.webvtt], maxBitrate: 60_000_000, maxResolution: uhd,
        rules: [
            CapabilityRule(when: .init(container: [.mkv, .m2ts, .mp4], fromResolution: uhd),
                             only: .init(video: [.hevc, .h264], audio: [.ac3, .eac3, .aac]), hint: "UHD only DD, DD+, AAC"),
            CapabilityRule(when: .init(container: [.mkv, .m2ts, .mpegPs]), only: .init(hdr: [.sdr, .hdr10, .hlg]),
                             hint: "DV only from MP4 and HLS"),
        ])

    @Test func uhdMkvRestrictsAudioAndHDROne() {
        let w = Self.webos.effective(forValue: .init(container: .mkv, video: .hevc, width: 3840, height: 2160))
        #expect(w.applied == [0, 1])
        #expect(w.capabilities.audio == [.ac3, .eac3, .aac])
        #expect(w.capabilities.hdr == [.sdr, .hdr10, .hlg])
        #expect(w.capabilities.rules == nil)
        #expect(w.rule(audio: .dtshd) == 0)
        #expect(w.rule(audio: .truehd) == nil, "never reported: no rule reason")
        #expect(w.rule(hdr: .dv8) == 1)
        #expect(w.rule(hdr: .hdr10) == nil)
        #expect(w.reason(.audioCodec, "Track 1 not playable", rule: 0).text == "Track 1 not playable (UHD only DD, DD+, AAC)")
    }

    @Test func fhdMkvOnlyHDRRule() {
        let w = Self.webos.effective(forValue: .init(container: .mkv, video: .h264, width: 1920, height: 1080))
        #expect(w.applied == [1])
        #expect(w.capabilities.audio == Self.webos.audio)
    }

    @Test func widthOrHeightSuffices() {
        // 3840x1600 (Scope) is UHD although the height is smaller
        let w = Self.webos.effective(forValue: .init(container: .mp4, video: .hevc, width: 3840, height: 1600))
        #expect(w.applied == [0])
        #expect(w.capabilities.hdr == Self.webos.hdr, "MP4 keeps Dolby Vision")
    }

    @Test func hlsRemainsUntouched() {
        let w = Self.webos.effective(forValue: .init(container: .hls, video: .hevc, width: 3840, height: 2160))
        #expect(w.applied.isEmpty)
        #expect(w.capabilities.rules == nil)
        var withoutRules = Self.webos
        withoutRules.rules = nil
        #expect(w.capabilities == withoutRules)
    }

    @Test func emptyIfAppliesAlwaysAndBitrateIsMinimum() {
        let f = Capabilities(container: [.mkv], video: [.h264], audio: [.aac], audioPassThrough: [.dts], maxBitrate: 50_000_000,
                             rules: [CapabilityRule(when: .init(), only: .init(audio: [.aac], maxBitrate: 20_000_000)),
                                      CapabilityRule(when: .init(video: [.h264]), only: .init(maxBitrate: 30_000_000))])
        let w = f.effective(forValue: .init(container: .mkv, video: .h264))
        #expect(w.applied == [0, 1])
        #expect(w.capabilities.maxBitrate == 20_000_000)
        #expect(w.capabilities.audioPassThrough == [], "audio also applies to audio_pass_through")
        #expect(w.rule(audio: .dts) == 0)
        #expect(w.ruleBitrate() == 0)
    }

    @Test func videoConditionWithoutCodecMatchesNot() {
        let r = RuleCondition(video: [.mpeg2])
        #expect(!r.matchesToo(.init(container: .mkv)))
        #expect(r.matchesToo(.init(container: .mkv, video: .mpeg2)))
    }

    @Test func unknownFieldsInIfMakeTheRuleWider() throws {
        let w = try JSONValue.readInto(Data(#"{"when":{"container":["mkv"],"frame_rate_from":50},"only":{"hdr":["sdr"],"new":[1]}}"#.utf8))
        let r = try w.asValue(CapabilityRule.self)
        #expect(r.when == RuleCondition(container: [.mkv]))
        #expect(r.only == RuleOutcome(hdr: [.sdr]))
    }
}

/// Text of a message: decimal numbers with a decimal separator, whole numbers without (list 54 item 5).
@Suite("Message text")
struct MessageTextTests {
    @Test func decimalWithComma() {
        let m = Message("space_low", ["folder": .text("/srv/movies"), "free_gb": .number(12.5), "at_least_gb": .number(20)])
        #expect(m.text == "Low on space in /srv/movies: 12.5 GB free, at least 20 GB needed")
    }
}
