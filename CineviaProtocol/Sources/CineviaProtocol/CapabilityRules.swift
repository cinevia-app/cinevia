// Rules in `Capabilities`: dependencies between the lists (resolution x audio, HDR x container,
// subtitles per container). Evaluation per openapi.yaml, POST /playback/negotiate.

/// If an offer meets all conditions in `when`, only the values in `only` apply to that offer.
public struct CapabilityRule: Codable, Sendable, Equatable {
    public var when: RuleCondition
    public var only: RuleOutcome
    /// Text for humans, appears in the reason.
    public var hint: String?

    public init(when: RuleCondition, only: RuleOutcome, hint: String? = nil) {
        self.when = when
        self.only = only
        self.hint = hint
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case when, only, hint }
}

/// All given fields must match; within a list, one match is enough.
public struct RuleCondition: Codable, Sendable, Equatable {
    /// Container of the offer (the inner one for `disc_image_content`, `hls` for `remux`).
    public var container: [Container]?
    public var video: [VideoCodec]?
    /// Matches if the width or height of the variant is at least this value.
    public var fromResolution: Resolution?

    public init(container: [Container]? = nil, video: [VideoCodec]? = nil, fromResolution: Resolution? = nil) {
        self.container = container
        self.video = video
        self.fromResolution = fromResolution
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case container, video, fromResolution = "from_resolution" }

    public func matchesToo(_ m: OfferFeatures) -> Bool {
        if let c = container, !c.contains(m.container) { return false }
        if let v = video {
            guard let codec = m.video, v.contains(codec) else { return false }
        }
        if let a = fromResolution {
            guard (m.width ?? 0) >= a.width || (m.height ?? 0) >= a.height else { return false }
        }
        return true
    }
}

/// Allowed values when the rule matches (intersection with the reported lists).
public struct RuleOutcome: Codable, Sendable, Equatable {
    public var video: [VideoCodec]?
    public var hdr: [HDR]?
    /// Applies to `audio` and `audio_pass_through`.
    public var audio: [AudioCodec]?
    /// Embedded subtitles; an empty list means "no embedded ones".
    public var subtitles: [SubtitleFormat]?
    public var maxBitrate: Int?

    public init(video: [VideoCodec]? = nil, hdr: [HDR]? = nil, audio: [AudioCodec]? = nil,
                subtitles: [SubtitleFormat]? = nil, maxBitrate: Int? = nil) {
        self.video = video
        self.hdr = hdr
        self.audio = audio
        self.subtitles = subtitles
        self.maxBitrate = maxBitrate
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case video, hdr, audio, subtitles, maxBitrate = "max_bitrate" }
}

/// What the server looks at for an offer: container by the kind of offer, video and resolution of the variant.
public struct OfferFeatures: Sendable, Equatable {
    public var container: Container
    public var video: VideoCodec?
    public var width: Int?
    public var height: Int?

    public init(container: Container, video: VideoCodec? = nil, width: Int? = nil, height: Int? = nil) {
        self.container = container
        self.video = video
        self.width = width
        self.height = height
    }
}

/// Capabilities after applying the rules for an offer, with the origin of every limitation.
public struct EffectiveCapabilities: Sendable, Equatable {
    /// As reported.
    public let reported: Capabilities
    /// After all matching rules (without `rules`).
    public let capabilities: Capabilities
    /// Indices of the matching rules, ascending.
    public let applied: [Int]

    init(_ f: Capabilities, forValue m: OfferFeatures) {
        reported = f
        var w = f
        w.rules = nil
        var applied: [Int] = []
        for (i, r) in (f.rules ?? []).enumerated() where r.when.matchesToo(m) {
            applied.append(i)
            let n = r.only
            if let v = n.video { w.video = w.video.filter(v.contains) }
            if let h = n.hdr { w.hdr = (w.hdr ?? []).filter(h.contains) }
            if let a = n.audio {
                w.audio = w.audio.filter(a.contains)
                w.audioPassThrough = (w.audioPassThrough ?? []).filter(a.contains)
            }
            if let u = n.subtitles { w.subtitles = (w.subtitles ?? []).filter(u.contains) }
            if let b = n.maxBitrate { w.maxBitrate = min(w.maxBitrate ?? b, b) }
        }
        capabilities = w
        self.applied = applied
    }

    func firstRule(_ closesFrom: (RuleOutcome) -> Bool) -> Int? {
        applied.first { closesFrom(reported.rules![$0].only) }
    }

    /// Rule that excludes `codec` although it is reported (otherwise nil).
    public func rule(video codec: VideoCodec) -> Int? {
        guard reported.video.contains(codec) else { return nil }
        return firstRule { $0.video.map { !$0.contains(codec) } ?? false }
    }

    public func rule(hdr value: HDR) -> Int? {
        guard reported.hdr?.contains(value) == true else { return nil }
        return firstRule { $0.hdr.map { !$0.contains(value) } ?? false }
    }

    public func rule(audio codec: AudioCodec) -> Int? {
        guard reported.audio.contains(codec) || reported.audioPassThrough?.contains(codec) == true else { return nil }
        return firstRule { $0.audio.map { !$0.contains(codec) } ?? false }
    }

    public func rule(subtitles format: SubtitleFormat) -> Int? {
        guard reported.subtitles?.contains(format) == true else { return nil }
        return firstRule { $0.subtitles.map { !$0.contains(format) } ?? false }
    }

    /// Rule that lowers `max_bitrate` below the reported value.
    public func ruleBitrate() -> Int? {
        firstRule { n in n.maxBitrate.map { $0 < (reported.maxBitrate ?? Int.max) } ?? false }
    }

    public func hint(_ rule: Int?) -> String? {
        rule.flatMap { reported.rules?[$0].hint }
    }

    /// Reason with rule index; with the rule's `hint` if present, otherwise `text`.
    public func reason(_ code: ReasonCode, _ text: String, rule: Int?) -> Reason {
        guard let rule else { return Reason(code: code, text: text) }
        return Reason(code: code, text: hint(rule).map { "\(text) (\($0))" } ?? text, rule: rule)
    }
}

extension Capabilities {
    /// Applies `rules` for an offer (openapi.yaml, POST /playback/negotiate, steps 1 to 3).
    public func effective(forValue features: OfferFeatures) -> EffectiveCapabilities {
        EffectiveCapabilities(self, forValue: features)
    }
}
