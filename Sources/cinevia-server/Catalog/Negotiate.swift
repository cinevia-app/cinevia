import CineviaProtocol

/// Capability matching (`POST /playback/negotiate`): client capabilities in, ordered
/// offers out. The server never decodes or transcodes. It offers every variant as it
/// lies, via range (`original`, or `conversion` for converter results), or repackaged as
/// HLS (`remux`) when only the container does not fit.
///
/// In addition `capabilities.rules`, `frame_rate_max`, `frame_rate_smoothing` and the requested `frame_rate`.
///
/// `disc_image_content`: a Blu-ray variant in `.iso`/`.img` whose playlist is a single clip goes
/// as the inner M2TS via `/files/{id}/content/BDMV/STREAM/<clip>.m2ts` to clients that read M2TS but
/// not a disc image (`DiscImageClip`).
///
/// Not yet (docs/offen.md 28): audio from another file (`audio[].file_id`).
enum Negotiate {
    /// HDR formats, best first.
    static let hdrPrecedence: [HDR] = [.dv5, .dv7, .dv8, .hdr10plus, .hdr10, .hlg, .sdr]
    /// Target codecs for a `convert_audio` suggestion, preferred first.
    static let audioTargets: [AudioCodec] = [.eac3, .ac3, .aac, .flac, .pcm]
    static let frameRateReason = ReasonCode(rawValue: "frame_rate")
    static let smoothSuggestion = SuggestionAction(rawValue: "request_conversion")

    struct Rating {
        var offer: Offer?
        var reasons: [Reason]
        var limitations: [Reason]
        /// Rejected only because of the audio (candidate for `convert_audio`).
        var onlyAudio: Bool
        var languageHit: Bool
    }

    /// What a check yields, without rules or with the lists narrowed by rules.
    private struct Check {
        var reasons: [Reason] = []
        var limitations: [Reason] = []
        var audio: [Offer.Audio] = []
        var subtitles: [Offer.Subtitle] = []
        var hdrEffective: HDR?
        var onlyAudio = false
        var languageHit = true
    }

    // MARK: Rules

    enum Field: Hashable { case video, hdr, audio, subtitles, bitrate }

    /// `when` matches if every given field matches (in a list, one hit is enough).
    static func matches(_ w: RuleCondition, container: Container, video: Tech.Video?) -> Bool {
        if let c = w.container, !c.contains(container) { return false }
        if let v = w.video, !(video.map { v.contains($0.codec) } ?? false) { return false }
        if let a = w.fromResolution {
            guard let video, video.width >= a.width || video.height >= a.height else { return false }
        }
        return true
    }

    /// Lists after all matching rules (intersections, `max_bitrate` as minimum) and, per field,
    /// the last rule that narrowed it.
    static func apply(_ rules: [CapabilityRule], _ f: Capabilities, container: Container,
                         video: Tech.Video?) -> (Capabilities, [Field: Int]) {
        var g = f, field: [Field: Int] = [:]
        for (i, r) in rules.enumerated() where matches(r.when, container: container, video: video) {
            if let v = r.only.video { g.video = g.video.filter(v.contains); field[.video] = i }
            if let h = r.only.hdr { g.hdr = (g.hdr ?? []).filter(h.contains); field[.hdr] = i }
            if let a = r.only.audio {
                g.audio = g.audio.filter(a.contains)
                g.audioPassThrough = g.audioPassThrough?.filter(a.contains)
                field[.audio] = i
            }
            if let u = r.only.subtitles { g.subtitles = (g.subtitles ?? []).filter(u.contains); field[.subtitles] = i }
            if let m = r.only.maxBitrate { g.maxBitrate = min(g.maxBitrate ?? Int.max, m); field[.bitrate] = i }
        }
        return (g, field)
    }

    static func field(_ c: ReasonCode) -> Field? {
        switch c {
        case .videoCodec: .video
        case .hdr, .hdrFallback: .hdr
        case .audioCodec, .audioOnlyCore, .language: .audio
        case .subtitles: .subtitles
        case .bitrate: .bitrate
        default: nil
        }
    }

    // MARK: Assessment

    /// Audio codecs the HLS remux carries along (docs/server.md, HLS).
    static let hlsAudio: [AudioCodec] = [.aac, .ac3, .eac3]

    /// Codec as which the HLS remux delivers the track, or `nil`. TrueHD on Blu-ray (M2TS, also in a
    /// disc image) carries an AC-3 core in its own PES packets, which the remux extracts (offen.md 49);
    /// in MKV there is no core. HLS does not carry DTS, DTS-HD and LPCM (converter).
    static func hlsAudio(_ s: AudioTrack, _ container: Container) -> AudioCodec? {
        // E-AC-3 with AC-3 core (Blu-ray 0x84): the remux delivers the core (offen.md 51)
        if [.truehd, .eac3].contains(s.codec), s.core == .ac3, container != .mkv { return .ac3 }
        if hlsAudio.contains(s.codec) { return s.codec }
        return nil
    }

    /// HDR as the remux delivers it: without Dolby Vision. If nothing is left (DV 7 or 8 without a named base),
    /// HDR10 applies (profile 7 on UHD BD and 8.1 have an HDR10 base); pure DV 5 stays, the remux rejects it anyway.
    static func withoutDolbyVision(_ hdr: [HDR]) -> [HDR] {
        let dv: [HDR] = [.dv5, .dv7, .dv8]
        let without = hdr.filter { !dv.contains($0) }
        if !without.isEmpty { return without }
        return hdr.contains(.dv7) || hdr.contains(.dv8) ? [.hdr10] : hdr
    }

    /// Checks a variant against `f` for delivery in the container `container`.
    private static func check(_ d: File, _ f: Capabilities, container: Container,
                               remux: Bool, languages: [String], files: [SubtitleTrack] = []) -> Check {
        var p = Check()
        let t = d.tech
        // Encrypted image: nobody can play it, whatever the client reads
        if t.encrypted == true { p.reasons.append(.init(code: .container, Message("disc_encrypted"))) }
        if !f.container.contains(container) {
            p.reasons.append(.init(code: .container, Message("container_unreadable", ["container": .text(t.container.rawValue)])))
        }
        if let v = t.video {
            if !f.video.contains(v.codec) {
                p.reasons.append(.init(code: .videoCodec, Message("video_not_decodable", ["codec": .text(v.codec.rawValue)])))
            }
            if let m = f.maxResolution, v.width > m.width || v.height > m.height {
                p.reasons.append(.init(code: .resolution, Message("resolution_too_high", ["width": .whole(v.width), "height": .whole(v.height), "max_width": .whole(m.width), "max_height": .whole(m.height)])))
            }
            if let max = f.frameRateMax, let b = v.frameRate, b > max + 0.01 {
                p.reasons.append(.init(code: frameRateReason, Message("frame_rate_too_high", ["frame_rate": .number(b), "max": .number(max)])))
            }
            let hdr = v.hdr.isEmpty ? [HDR.sdr] : v.hdr
            let supports = f.hdr ?? []
            // The remux does not pass on Dolby Vision (HEVC as `hvc1` without RPU signaling, for profile 7 only the
            // base layer): the base is delivered, even if the client supports DV (server job 69, requirement 1).
            let deliverable = remux ? Self.withoutDolbyVision(hdr) : hdr
            if let matching = hdrPrecedence.first(where: { deliverable.contains($0) && (supports.contains($0) || $0 == .sdr) }) {
                p.hdrEffective = matching
                if let better = hdrPrecedence.prefix(while: { $0 != matching }).first(where: hdr.contains) {
                    p.limitations.append(.init(code: .hdrFallback, Message("hdr_fallback", ["hdr": .text(better.rawValue), "as": .text(matching.rawValue)])))
                }
            } else {
                p.reasons.append(.init(code: .hdr, Message("hdr_not_displayable", ["hdr": .text(hdr.map(\.rawValue).joined(separator: "/"))])))
            }
        }
        if let max = f.maxBitrate, let b = t.bitrate, b > max {
            p.reasons.append(.init(code: .bitrate, Message("bitrate_too_high", ["mbit": .whole(Int(b / 1_000_000)), "max_mbit": .whole(Int(max / 1_000_000))])))
        }
        let canAudio = (f.audio + (f.audioPassThrough ?? [])).filter { !remux || hlsAudio.contains($0) }
        // Companion audio (server job 70): tracks from 20001 on from the audio file replace their source track if the client
        // cannot fully play it (not at all, not in the remux, or only limited according to `audio_limited`)
        let limited = f.audioLimited ?? []
        let companion = Dictionary(t.audio.filter { $0.fileId != nil }.compactMap { b in b.derivedFrom.map { ($0, b) } }, uniquingKeysWith: { a, _ in a })
        func full(_ s: AudioTrack) -> Bool {
            canAudio.contains(s.codec) && (!remux || hlsAudio(s, t.container) == s.codec) && !limited.contains(s.codec)
        }
        for s in t.audio where s.fileId == nil {
            let trackValues: [String: JSONValue] = ["track": .whole(s.track), "codec": .text(s.codec.rawValue), "language": .text(s.language ?? "?")]
            if let b = companion[s.track], let id = b.fileId, canAudio.contains(b.codec), !full(s) {
                // in the remux it is a rendition of the master playlist, otherwise it comes via range from the audio file
                p.audio.append(.init(track: b.track, codec: b.codec, language: b.language, viaCore: false, fileId: remux ? nil : id,
                                     url: remux ? nil : "/api/\(Product.apiVersion)/files/\(id)/stream"))
            } else if canAudio.contains(s.codec), !remux || hlsAudio(s, t.container) == s.codec {
                p.audio.append(.init(track: s.track, codec: s.codec, language: s.language, viaCore: false))
                if limited.contains(s.codec) {
                    p.limitations.append(.init(code: .audioCodec, Message("audio_limited", trackValues)))
                }
            } else if let k = s.core, canAudio.contains(k), !remux || hlsAudio(s, t.container) == k {
                p.audio.append(.init(track: s.track, codec: k, language: s.language, viaCore: true))
                p.limitations.append(.init(code: .audioOnlyCore, Message("audio_core_only", trackValues.merging(["core": .text(k.rawValue)]) { a, _ in a })))
            } else {
                p.limitations.append(.init(code: .audioCodec, Message("audio_not_playable", trackValues)))
            }
        }
        if remux {
            // Languages missing from HLS entirely because they only carry tracks HLS does not know (DTS, DTS-HD, LPCM, TrueHD
            // without core): name each language once (server job 69, requirement 2). Converting would be a separate step.
            let delivered = Set(p.audio.compactMap { $0.language.flatMap(LanguageCode.normalize) })
            var named = Set<String>()
            for s in t.audio where s.fileId == nil {
                guard let raw = s.language, let language = LanguageCode.normalize(raw), !delivered.contains(language),
                      named.insert(language).inserted else { continue }
                let codecs = Set(t.audio.filter { $0.language.flatMap(LanguageCode.normalize) == language }.map(\.codec.rawValue)).sorted()
                p.limitations.append(.init(code: .audioCodec, Message("audio_missing_hls", ["language": .text(raw),
                                                                                             "codecs": .list(codecs.map { .text($0) })])))
            }
        }
        if !t.audio.isEmpty, p.audio.isEmpty {
            p.onlyAudio = p.reasons.isEmpty
            p.reasons.append(.init(code: .audioCodec, Message("no_audio_playable", ["codecs": .list(Set(t.audio.map(\.codec.rawValue)).sorted().map { .text($0) })])))
        }
        let requested = languages.compactMap(LanguageCode.normalize)
        p.languageHit = requested.isEmpty || p.audio.contains { a in a.language.flatMap(LanguageCode.normalize).map { requested.contains($0) } ?? false }
        if !p.languageHit, !p.audio.isEmpty {
            p.limitations.append(.init(code: .language, Message("no_preferred_language", ["languages": .list(languages.map { .text($0) })])))
        }
        if remux {
            // The remux carries text subtitles as WebVTT (R4), bitmap subtitles not.
            p.subtitles = t.subtitles.filter { HLS.textFormats.contains($0.format) }
                .map { offer($0, method: .webvtt) }
            // Subtitle files next to the movie appear as s<n> in the same group (server session 39)
            p.subtitles += files.map { offer($0, method: .webvtt) }
            let without = t.subtitles.filter { !HLS.textFormats.contains($0.format) }
            if !without.isEmpty {
                p.limitations.append(.init(code: .subtitles, Message("subtitle_not_in_remux", ["count": .whole(without.count)])))
            }
        } else {
            // What the client cannot handle itself goes as WebVTT via /subtitles/{track}, if it supports WebVTT
            let canUT = f.subtitles ?? []
            let asVTT = { (u: SubtitleTrack) in
                !canUT.contains(u.format) && canUT.contains(.webvtt) && Subtitle.offered(u.format, container: t.container).contains(.webvtt)
            }
            p.subtitles = t.subtitles.filter { canUT.contains($0.format) || asVTT($0) }
                .map { offer($0, method: canUT.contains($0.format) ? .embedded : .webvtt) }
            // Subtitle files (server session 40): as WebVTT, otherwise in the original if the client supports the format
            let fileGone = { (u: SubtitleTrack) -> SubtitleGone? in canUT.contains(.webvtt) ? .webvtt : canUT.contains(u.format) ? .file : nil }
            p.subtitles += files.compactMap { u in fileGone(u).map { offer(u, method: $0) } }
            // Files the client cannot handle are only missing from the offer: no limitation, otherwise a
            // subtitle file next to the movie would change the suitability and thus the order of the offers
            let without = t.subtitles.filter { !canUT.contains($0.format) && !asVTT($0) }
            if !without.isEmpty {
                p.limitations.append(.init(code: .subtitles, Message("subtitle_not_displayable", [
                    "count": .whole(without.count), "formats": .list(Set(without.map(\.format.rawValue)).sorted().map { .text($0) })])))
            }
        }
        return p
    }

    /// Track in the offer; `forced`, `sdh` and `file` only if set.
    static func offer(_ u: SubtitleTrack, method: SubtitleGone) -> Offer.Subtitle {
        Offer.Subtitle(track: u.track, language: u.language, method: method, forced: u.forced == true ? true : nil,
                           sdh: u.sdh == true ? true : nil, file: u.file)
    }

    static func number(_ d: Double) -> String {
        d.rounded() == d ? String(Int(saturating: d)) : String((d * 1000).rounded() / 1000)
    }

    /// Assesses a variant. `hls`: the server can repackage this file as HLS; `hlsWithoutAudio`: it
    /// could if the audio fit (then the variant counts as `onlyAudio` if only the audio is missing).
    /// `inner`: inner file or title stream if the variant lies in a disc image (DiscImageClip).
    static func assess(_ d: File, _ f: Capabilities, languages: [String],
                        hls: Bool = false, hlsWithoutAudio: Bool = false, inner: DiscImageClip.Inner? = nil,
                        subtitleFiles: [SubtitleTrack] = []) -> Rating {
        let t = d.tech
        let place = d.locations.first { $0.reachable }
        // Inner file or remux only if the container does not fit (never to evade a rule).
        let discImage = inner.map { !f.container.contains(t.container) && f.container.contains($0.container) } ?? false
        let remux = !discImage && hls && !f.container.contains(t.container) && f.container.contains(.hls)
        let container = remux ? Container.hls : discImage ? inner!.container : t.container
        let rules = f.rules ?? []
        let (g, fieldRule) = apply(rules, f, container: container, video: t.video)
        let without = check(d, f, container: container, remux: remux, languages: languages, files: subtitleFiles)
        var with = rules.isEmpty ? without : check(d, g, container: container, remux: remux, languages: languages, files: subtitleFiles)
        // Reasons that only arise from a rule get its index and its hint.
        func mark(_ list: inout [Reason], _ before: [Reason]) {
            for i in list.indices where !before.contains(list[i]) {
                guard let fe = field(list[i].code), let r = fieldRule[fe] else { continue }
                list[i].rule = r
                if let h = rules[r].hint, !h.isEmpty { list[i].text += " (\(h))" }
            }
        }
        mark(&with.reasons, without.reasons)
        mark(&with.limitations, without.limitations)
        var reasons = with.reasons
        if place == nil { reasons.insert(.init(code: .sourceOffline, Message("no_location")), at: 0) }
        guard reasons.isEmpty, let place else {
            var onlyAudio = with.onlyAudio && place != nil
            // Only DTS, DTS-HD or LPCM: the remux fails on the audio alone
            if !onlyAudio, place != nil, !remux, !discImage, !hls, hlsWithoutAudio, f.container.contains(.hls), !f.container.contains(t.container) {
                onlyAudio = check(d, f, container: .hls, remux: true, languages: languages).onlyAudio
            }
            return Rating(offer: nil, reasons: reasons, limitations: [], onlyAudio: onlyAudio, languageHit: with.languageHit)
        }
        let kind: OfferKind = remux ? .remux : discImage ? .discImageContent : d.role == .conversion ? .conversion : .original
        let path = remux ? "hls/master.m3u8" : discImage ? inner!.path : "stream"
        let e = with.limitations
        let a = Offer(rank: 0, kind: kind, fileId: d.id, locationId: place.id,
                        url: "/api/\(Product.apiVersion)/files/\(d.id)/\(path)", proto: remux ? .hls : .range,
                        container: container, videoCodec: t.video?.codec, hdrEffective: with.hdrEffective, audio: with.audio,
                        subtitles: with.subtitles, bitrate: t.bitrate, suitability: e.isEmpty ? .full : .limited,
                        limitations: e.isEmpty ? nil : e, playlist: t.playlist?.number)
        return Rating(offer: a, reasons: [], limitations: e, onlyAudio: false, languageHit: with.languageHit)
    }

    // MARK: Response

    /// Order: with `frame_rate_smoothing: upfront` the matching smoothed variant first; then full
    /// before limited, language hit, original before remux before conversion, order of the variants.
    ///
    /// - `hls`: files the server can repackage as HLS.
    /// - `access`: short-lived access per file ID for `url` (nil: none).
    /// - `subtitleFiles`: subtitle files next to the variant as tracks from 10001 on (SubtitleFiles.tracks).
    /// - `frameRate`: wish from the request; if absent, with `upfront` `frame_rate_max` applies.
    static func response(titleId: String, variants: [File], _ f: Capabilities, languages: [String], frameRate: Double? = nil,
                        hls: (File) -> Bool = { _ in false }, hlsWithoutAudio: (File) -> Bool = { _ in false },
                        inner: (File) -> DiscImageClip.Inner? = { _ in nil },
                        access: (String) -> String? = { _ in nil },
                        subtitleFiles: (File) -> [SubtitleTrack] = { _ in [] }) -> NegotiateResponse {
        var b = variants.map { assess($0, f, languages: languages, hls: hls($0), hlsWithoutAudio: hlsWithoutAudio($0), inner: inner($0),
                                        subtitleFiles: subtitleFiles($0)) }
        // Blu-ray in a disc image (`hls_disc_image`, server job 69): besides the inner file or the title stream, also offer the
        // HLS remux if the client supports HLS. Then it chooses itself (or by rule) whether to play the disc image with its
        // own engine or through the system player; the inner file stays ahead (rank as before).
        var addition: [Int: Rating] = [:]
        for n in variants.indices where inner(variants[n]) != nil && hls(variants[n]) && b[n].offer?.kind != .remux {
            let r = assess(variants[n], f, languages: languages, hls: true, subtitleFiles: subtitleFiles(variants[n]))
            if r.offer?.kind == .remux { addition[n] = r }
        }

        // Smoothed variants: from the converter, with a higher frame rate than their original.
        func rate(_ d: File) -> Double? { d.tech.video?.frameRate }
        func original(_ d: File) -> File? { d.derivedFrom.flatMap { id in variants.first { $0.id == id } } }
        let smoothed = variants.indices.filter { i in
            let d = variants[i]
            guard d.origin == .converter || d.role == .conversion, let r = rate(d), let o = original(d).flatMap(rate) else { return false }
            return r > o + 0.5
        }
        // Dolby Vision exists only in the original (the converter writes HEVC without RPU).
        for i in smoothed where b[i].offer != nil {
            guard let o = original(variants[i]), let hdr = o.tech.video?.hdr else { continue }
            let dv = hdr.filter { [.dv5, .dv7, .dv8].contains($0) && (f.hdr ?? []).contains($0) }
            guard !dv.isEmpty else { continue }
            let e = Reason(code: .hdrFallback, Message("dv_only_in_original"))
            b[i].limitations.append(e)
            b[i].offer!.limitations = b[i].limitations
            b[i].offer!.suitability = .limited
        }
        let smoothing = f.frameRateSmoothing ?? .none
        let wish = frameRate ?? f.frameRateMax
        var front: Int?
        if smoothing == .upfront, let wish {
            front = smoothed.filter { b[$0].offer != nil && (rate(variants[$0]) ?? .infinity) <= wish + 0.01 }
                .min { abs(rate(variants[$0])! - wish) < abs(rate(variants[$1])! - wish) }
        }

        func kindRank(_ a: OfferKind) -> Int { a == .original ? 0 : a == .discImageContent ? 1 : a == .remux ? 2 : 3 }
        // Per entry the variant and its rating; a disc image can have two (inner file and remux)
        let items: [(n: Int, b: Rating)] = b.indices.flatMap { n in
            [(n, b[n])] + (addition[n].map { [(n, $0)] } ?? [])
        }.filter { $0.b.offer != nil }
        let row = items.sorted { x, y in
            let a = x.b.offer!, c = y.b.offer!
            let k1 = (x.n == front ? 0 : 1, a.suitability == .full ? 0 : 1, x.b.languageHit ? 0 : 1, kindRank(a.kind), x.n)
            let k2 = (y.n == front ? 0 : 1, c.suitability == .full ? 0 : 1, y.b.languageHit ? 0 : 1, kindRank(c.kind), y.n)
            return k1 < k2
        }
        let offers = row.enumerated().map { (i, e) -> Offer in
            let n = e.n
            var a = e.b.offer!
            a.rank = i + 1
            var query: [String] = []
            if let z = access(a.fileId) { query.append("access=\(z)") }
        // Companion audio via range: own URL with its own access
            if var list = a.audio {
                for k in list.indices where list[k].url != nil {
                    if let id = list[k].fileId, let z = access(id) { list[k].url! += "?access=\(z)" }
                }
                a.audio = list
            }
            // Several locations (hard links, links): name exactly the one `location_id` means
            if a.proto == .range, let o = a.locationId, (variants[n].locations.count) > 1 { query.append("location=\(o)") }
            // With HLS the player picks the audio track from the master playlist: pass the preferred languages (R5)
            let s = languages.filter { !$0.isEmpty && $0.utf8.allSatisfy { $0 < 0x80 && $0 != 0x26 && $0 != 0x3D && $0 != 0x23 && $0 > 0x20 } }
            if a.proto == .hls, !s.isEmpty { query.append("languages=" + s.joined(separator: ",")) }
            if !query.isEmpty { a.url += "?" + query.joined(separator: "&") }
            return a
        }
        let rejected = variants.indices.filter { b[$0].offer == nil && addition[$0]?.offer == nil }
        let rejections = rejected.map { NegotiateResponse.Rejection(fileId: variants[$0].id, reasons: b[$0].reasons) }

        var suggestion: NegotiateResponse.Suggestion?
        let audioTarget = audioTargets.first { f.audio.contains($0) }
        let noFull = !offers.contains { $0.suitability == .full }
        let firstOriginal = variants.indices.first { variants[$0].role == .original }
        // DVD with MPEG-2 on a client without MPEG-2 (Apple TV): have the video converted
        let dvdOriginal = variants.indices.first { n in
            variants[n].role == .original && [.iso, .img].contains(variants[n].tech.container) && variants[n].tech.video?.codec == .mpeg2
                && b[n].reasons.contains { $0.code == .videoCodec }
        }
        if offers.isEmpty, let o = dvdOriginal, f.video.contains(.h264) {
            suggestion = .init(action: .requestConversion,
                              Message("suggestion_convert_video", ["file_id": .text(variants[o].id), "codec": .text(VideoCodec.h264.rawValue)]),
                              job: JobCreation(kind: .convertVideo, fileId: variants[o].id, target: ConversionTarget(container: .mkv, video: .h264)))
        } else if noFull, let audioTarget,
           let o = variants.indices.first(where: { variants[$0].role == .original && (b[$0].onlyAudio || audioMissing(b[$0])) }) {
            suggestion = .init(action: .requestConversion,
                              Message("suggestion_convert_audio", ["file_id": .text(variants[o].id), "codec": .text(audioTarget.rawValue)]),
                              job: JobCreation(kind: .convertAudio, fileId: variants[o].id, target: ConversionTarget(audio: audioTarget)))
        } else if offers.isEmpty, !variants.isEmpty, b.allSatisfy({ $0.reasons.contains { $0.code == .sourceOffline } }) {
            suggestion = .init(action: .checkSource, Message("suggestion_check_source"))
        } else if smoothing == .upfront, front == nil, let wish, let o = firstOriginal,
                  let r = rate(variants[o]), r + 0.5 < wish {
            // With `upfront` and no smoothed variant: suggest a `smooth` job, even if there are offers.
            suggestion = .init(action: smoothSuggestion,
                              Message("suggestion_smooth", ["frame_rate": .number(wish), "file_id": .text(variants[o].id)]),
                              job: JobCreation(kind: .smooth, fileId: variants[o].id, parameter: ["frame_rate": .number(wish)]))
        }
        return NegotiateResponse(titleId: titleId, offers: offers, rejected: rejections, suggestion: suggestion)
    }

    /// Offer is limited only because of unplayable audio tracks.
    private static func audioMissing(_ b: Rating) -> Bool {
        b.limitations.contains { $0.code == .audioCodec }
    }
}

extension Reason {
    init(_ code: ReasonCode, _ text: String) { self.init(code: code, text: text) }
}
