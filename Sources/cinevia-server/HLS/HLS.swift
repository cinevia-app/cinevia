import CineviaCore
import CineviaProtocol

/// HLS remux (`/files/{id}/hls/...`, extension `hls_remux`): repackage MKV, TS and M2TS (HLS+TS.swift) as fMP4 HLS, without
/// re-encoding. Video unchanged (H.264, HEVC), audio only AAC, AC-3 and E-AC-3, each track as its own
/// rendition (demuxed). Text subtitles (SRT, ASS, WebVTT) as WebVTT segments (R4).
///
///     master.m3u8                       video + one group per audio codec, subtitles in group `ut`
///     v.m3u8, v-init.mp4, v-<n>.m4s     Video
///     a<track>.m3u8, a<track>-init.mp4, a<track>-<n>.m4s   audio (track number as in tech.audio)
///     u<track>.m3u8, u<track>-<n>.vtt     subtitles (track number as in tech.subtitles)
///
/// The segment boundaries come from the cues of the video track (keyframes, at least 6 s per
/// segment). A segment reads the clusters from its keyframe to past the next one.
enum HLS {
    static let videoCodecs: [String: VideoCodec] = ["V_MPEG4/ISO/AVC": .h264, "V_MPEGH/ISO/HEVC": .hevc]
    static let targetDuration: Int64 = 6_000_000_000   // ns
    static let videoTimeBase: UInt32 = 90000
    /// Subtitles that the remux carries along as WebVTT.
    static let textCodecs: Set<String> = ["S_TEXT/UTF8", "S_TEXT/ASCII", "S_TEXT/ASS", "S_TEXT/SSA", "S_ASS", "S_SSA", "S_TEXT/WEBVTT"]
    static let textFormats: Set<SubtitleFormat> = [.srt, .ass, .webvtt]

    /// Can the server repackage this file as HLS? (from the catalog, without reading the file)
    static func possible(_ d: File) -> Bool {
        possibleWithoutAudio(d) && d.tech.audio.contains { Negotiate.hlsAudio($0, d.tech.container) != nil }
    }

    /// Would the remux work if the audio fit? (Then `convert_audio` helps, offen.md 49.)
    static func possibleWithoutAudio(_ d: File) -> Bool {
        let t = d.tech
        guard [.mkv, .m2ts].contains(t.container) || discImage(d) != nil, let v = t.video, [.h264, .hevc].contains(v.codec) else { return false }
        // Dolby Vision profile 5 has no HDR10 base layer; the remux does not pass DV on (yet).
        return v.hdr != [.dv5]
    }

    /// Blu-ray variant in a disc image: the number of its playlist (DVD titles have MPEG-2, which HLS does not carry).
    static func discImage(_ d: File) -> Int? {
        guard [.iso, .img].contains(d.tech.container), let p = d.tech.playlist, p.name.lowercased().hasSuffix(".mpls") else { return nil }
        return p.number
    }

    enum Problem: Error, CustomStringConvertible {
        case notPossible(Message), unknown(Message), noCues
        var description: String { message.text }
        /// For `detail` (protocol/messages.md, `hls_*`).
        var message: Message {
            switch self {
            case let .notPossible(m), let .unknown(m): m
            case .noCues: Message("hls_no_cues")
            }
        }
    }

    // MARK: Index

    struct AudioTrack: Sendable {
        var track: MatroskaTrack
        var codec: AudioCodec
        /// Samples per frame (AAC 1024, AC-3 1536, E-AC-3 from the header).
        var samplesPerFrame: Int
        var item: [UInt8]
        var codecs: String
        /// Companion audio: the track comes from the audio file (HLS+CompanionAudio.swift).
        var extern: Extern? = nil
    }

    struct Segment: Sendable, Equatable {
        var start: Int64          // Ticks
        var end: Int64
        var cluster: UInt64
        /// Past the cluster of the next section (that is where its keyframe is).
        var readTo: UInt64
        /// Blu-ray disc image: PlayItem (index in `Index.parts`) and number of the segment within it.
        var part = 0, inPart = 0
    }

    struct Index: Sendable {
        var tick: Int64           // ns per tick
        var video: MatroskaTrack
        var videoItem: [UInt8]
        var videoCodecs: String
        var audio: [AudioTrack]
        var sections: [Segment]
        /// Text subtitles that go along as WebVTT.
        var texts: [MatroskaTrack] = []
        /// For TS and M2TS (HLS+TS.swift); `sections` are then in nanoseconds.
        var ts: TSSource?
        /// For Blu-ray disc images one source per PlayItem (HLS+DiscImage.swift), `sections` in nanoseconds.
        var parts: [TSSource]?

        func ns(_ ticks: Int64) -> Int64 { ticks &* tick }

        /// Estimated memory: sections, estimates of the segment boundaries and codec details (the
        /// keyframes found in the TS sources do not count, 24 bytes each).
        var bytes: Int {
            let sources = (parts ?? []) + (ts.map { [$0] } ?? [])
            return sections.count * MemoryLayout<Segment>.stride + videoItem.count + (video.codecPrivate?.count ?? 0)
                + audio.reduce(0) { $0 + $1.item.count + MemoryLayout<AudioTrack>.stride }
                + sources.reduce(0) { $0 + $1.markers.estimate.count * 8 + MemoryLayout<TSSource>.stride }
                + texts.count * MemoryLayout<MatroskaTrack>.stride + 1024
        }
    }

    /// Most recently built indexes (per path, size and modification time).
    actor Store: Clipboard {
        static let atMost = 8
        private var items: [(key: String, index: Index)] = []
        private var last = RequestLimit.clock()
        /// `playlist`: Blu-ray disc image, the playlist of the variant; `angle` from 1.
        func index(_ path: String, size: UInt64, changed: Int64, playlist: Int? = nil, angle: Int = 1) async throws -> Index {
            let s = "\(path)|\(size)|\(changed)|\(playlist ?? -1)|\(angle)"
            last = RequestLimit.clock()
            if let i = items.firstIndex(where: { $0.key == s }) {
                let e = items.remove(at: i)
                items.append(e)
                return e.index
            }
            let file = try LocalFile(path: path)
            let new: Index
            if let playlist {
                new = try await HLS.discImageIndex(file, playlist: playlist, angle: angle)
            } else {
                try AngleChoice.check(angle, count: 1)
                new = try await HLS.index(file)
            }
            items.append((s, new))
            if items.count > Self.atMost { items.removeFirst() }
            return new
        }

        func savedStates(now: Double) -> [SavedState] {
            [SavedState(name: "hls_index", items: items.count, bytes: items.reduce(0) { $0 + $1.index.bytes },
                           limitItems: Self.atMost, idle: items.isEmpty ? nil : now - last)]
        }

        /// Survives idle time (server session 45, task 39 item 3): an index takes about 40 KB (dat-1025 on the Pi
        /// 36.7 KB, eight together under 0.5 MB); rebuilding it under outside load costs seconds at the next start
        /// (run 42: `master.m3u8` cold 2.29 s at iowait 38 %, warm 7 ms). The limit of 8 items stays.
        func empty(afterIdle seconds: Double, now: Double) -> Int { 0 }
    }

    static func index(_ l: any RangeReader) async throws -> Index {
        if try await isTransportStream(l) { return try await tsIndex(l) }
        let header = try await Matroska.header(l)
        guard let video = header.tracks.first(where: { $0.kind == .video }), let vc = videoCodecs[video.codecID],
              let conf = video.codecPrivate, let vv = video.video else {
            throw Problem.notPossible(Message("hls_video_codec"))
        }
        let markers = try await Matroska.markers(l, track: video.number)
        guard !markers.isEmpty else { throw Problem.noCues }
        let tick = Int64(clamping: header.timestampScale)
        let duration = header.duration.map { Int64($0) / tick } ?? markers.last!.time
        let seg = try await Matroska.segment(l)

        // Sections: from each marker that lies at least targetDuration after the start of the current one
        var starts: [MatroskaMarker] = []
        for m in markers where starts.last.map({ (m.time &- $0.time) &* tick >= targetDuration }) ?? true { starts.append(m) }
        func behind(_ c: UInt64) -> UInt64 { markers.first { $0.cluster > c }?.cluster ?? seg.end }
        var sections: [Segment] = []
        for (i, m) in starts.enumerated() {
            let next = i + 1 < starts.count ? starts[i + 1] : nil
            sections.append(Segment(start: m.time, end: next?.time ?? max(duration, m.time + 1), cluster: m.cluster,
                                        readTo: next.map { behind($0.cluster) } ?? seg.end))
        }

        let width = vv.width, height = vv.height
        let videoItem = FMP4.videoItem(vc == .h264 ? "avc1" : "hvc1", width: width, height: height,
                                             configuration: FMP4.box(vc == .h264 ? "avcC" : "hvcC", conf))
        let videoCodecs = vc == .h264 ? avcCodecs(conf) : hevcCodecs(conf)

        // Audio: first blocks for dac3/dec3 and the frame length
        let audioTracks = header.tracks.filter { $0.kind == .audio && audioCodec($0.codecID) != nil }
        var first: [UInt64: [UInt8]] = [:]
        if !audioTracks.isEmpty {
            let to = sections.count > 1 ? sections[1].readTo : seg.end
            for b in try await Matroska.blocks(l, fromPoint: markers[0].cluster, to: to, tracks: Set(audioTracks.map(\.number)))
            where first[b.track] == nil { first[b.track] = b.images.first }
        }
        var audio: [AudioTrack] = []
        for s in audioTracks {
            guard let codec = audioCodec(s.codecID), let a = s.audio, let frame = first[s.number] else { continue }
            let rate = Int(saturating: a.sampleRate.rounded())
            switch codec {
            case .ac3:
                guard let dac3 = AC3.dac3(frame) else { continue }
                audio.append(AudioTrack(track: s, codec: codec, samplesPerFrame: 1536,
                                   item: FMP4.audioItem("ac-3", channels: a.channels, sampleRate: rate, configuration: FMP4.box("dac3", dac3)),
                                   codecs: "ac-3"))
            case .eac3:
                guard let (dec3, blocks) = AC3.dec3(frame) else { continue }
                audio.append(AudioTrack(track: s, codec: codec, samplesPerFrame: 256 * blocks,
                                   item: FMP4.audioItem("ec-3", channels: a.channels, sampleRate: rate, configuration: FMP4.box("dec3", dec3)),
                                   codecs: "ec-3"))
            default:   // AAC
                let asc = s.codecPrivate ?? AC3.asc(sampleRate: rate, channels: a.channels)
                guard let first = asc.first else { continue }
                audio.append(AudioTrack(track: s, codec: codec, samplesPerFrame: 1024,
                                   item: FMP4.audioItem("mp4a", channels: a.channels, sampleRate: rate,
                                                              configuration: FMP4.esds(asc, bitrate: 0)),
                                   codecs: "mp4a.40.\(first >> 3)"))
            }
        }
        let texts = header.tracks.filter { $0.kind == .subtitles && textCodecs.contains($0.codecID) }
        return Index(tick: tick, video: video, videoItem: videoItem, videoCodecs: videoCodecs, audio: audio, sections: sections,
                     texts: texts)
    }

    static func audioCodec(_ id: String) -> AudioCodec? {
        switch id {
        case "A_AC3": .ac3
        case "A_EAC3": .eac3
        case _ where id.hasPrefix("A_AAC"): .aac
        default: nil
        }
    }

    // MARK: Codec details for CODECS

    static func avcCodecs(_ c: [UInt8]) -> String {
        guard c.count >= 4 else { return "avc1" }
        return "avc1." + hex(Array(c[1...3])).lowercased()
    }

    /// ISO/IEC 14496-15 Annex E: hvc1.<profile>.<compatibility reversed>.<L|H><level>.<constraints>
    static func hevcCodecs(_ c: [UInt8]) -> String {
        guard c.count >= 13 else { return "hvc1" }
        let room = ["", "A", "B", "C"][Int(c[1] >> 6)]
        let level = c[1] & 0x20 != 0 ? "H" : "L"
        let profile = c[1] & 0x1F
        var compat: UInt32 = 0
        for i in 0..<4 { compat = compat << 8 | UInt32(c[2 + i]) }
        var reversed: UInt32 = 0
        for i in 0..<32 where compat & (1 << i) != 0 { reversed |= 1 << (31 - i) }
        var constraints = Array(c[6...11])
        while constraints.last == 0 { constraints.removeLast() }
        let parts = ["hvc1", room + String(profile), String(reversed, radix: 16).uppercased(), level + String(c[12])]
            + constraints.map { String($0, radix: 16).uppercased() }
        return parts.joined(separator: ".")
    }

    // MARK: Playlists

    /// Query that every URI in the playlists carries along: `access`, the chosen playlist of a disc image
    /// and the angle (from the second one on).
    static func attachment(_ access: String?, _ playlist: Int? = nil, _ angle: Int = 1) -> String {
        let parts = [access.map { "access=\($0)" }, playlist.map { "playlist=\($0)" }, angle == 1 ? nil : "angle=\(angle)"].compactMap { $0 }
        return parts.isEmpty ? "" : "?" + parts.joined(separator: "&")
    }

    /// Per group the audio track with `DEFAULT=YES`: the first one in the first preferred language (`languages` from
    /// negotiation, order matters), otherwise the one marked as default, otherwise the first.
    static func standardAudio(_ list: [AudioTrack], languages: [String]) -> Int {
        for s in languages {
            if let i = list.firstIndex(where: { LanguageCode.equal($0.track.languageBCP47 ?? $0.track.language, s) }) { return i }
        }
        return list.firstIndex { $0.track.standard } ?? 0
    }

    /// Order of the audio groups; players start with the first one and often only know its tracks. First the group
    /// with the most preferred language, then the one whose track in it has more channels (up to 5.1), then
    /// E-AC-3 before AC-3. Companion audio often exists for one language only (its E-AC-3 group then has a single track):
    /// without the language in front, everyone else would start with a foreign language.
    static func groupOrder(_ groups: [String: [AudioTrack]], languages: [String]) -> [String] {
        func rank(_ g: String) -> (Int, Int, Int) {
            let list = groups[g] ?? []
            let codec = ["ec-3": 0, "ac-3": 1][g] ?? 2
            for (n, s) in languages.enumerated() {
                let matching = list.filter { LanguageCode.equal($0.track.languageBCP47 ?? $0.track.language, s) }
                if let first = matching.first { return (n, -min(first.track.audio?.channels ?? 2, 6), codec) }
            }
            return (languages.count, 0, codec)
        }
        return groups.keys.sorted { a, b in
            let x = rank(a), y = rank(b)
            return x == y ? a < b : x < y
        }
    }

    static func master(_ i: Index, _ d: File, access: String?, playlist: Int? = nil, angle: Int = 1, languages: [String] = [],
                       files: [SubtitleFiles.File] = []) -> String {
        var z = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        let groups = Dictionary(grouping: i.audio, by: \.codecs)
        let sorted = groupOrder(groups, languages: languages)
        for g in sorted {
            // NAME must be unique within the group (otherwise AVPlayer rejects playback, -12642)
            var assign = Set<String>()
            let standard = standardAudio(groups[g]!, languages: languages)
            for (n, t) in groups[g]!.enumerated() {
                let language = t.track.languageBCP47 ?? LanguageCode.twoLetters(t.track.language) ?? t.track.language.lowercased()
                var name = (t.track.name.flatMap { $0.isEmpty ? nil : $0 } ?? language) + " (\(t.codec.rawValue))"
                if !assign.insert(name).inserted { name += " track \(t.track.number)"; assign.insert(name) }
                z.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio-\(g)\",NAME=\"\(name.replacing("\"", with: "'"))\",LANGUAGE=\"\(language)\","
                         + "DEFAULT=\(n == standard ? "YES" : "NO"),AUTOSELECT=YES,CHANNELS=\"\(t.track.audio?.channels ?? 2)\","
                         + "URI=\"a\(t.track.number).m3u8\(attachment(access, playlist, angle))\"")
            }
        }
        // Subtitles: one group, none preselected; forced ones with FORCED=YES
        var assign = Set<String>()
        for t in i.texts {
            let language = t.languageBCP47 ?? LanguageCode.twoLetters(t.language) ?? t.language.lowercased()
            var name = t.name.flatMap { $0.isEmpty ? nil : $0 } ?? language
            if !assign.insert(name).inserted { name += " track \(t.number)"; assign.insert(name) }
            z.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"\(name.replacing("\"", with: "'"))\",LANGUAGE=\"\(language)\","
                     + "DEFAULT=NO,AUTOSELECT=YES" + (t.forced ? ",FORCED=YES" : "") + ",URI=\"u\(t.number).m3u8\(attachment(access, playlist, angle))\"")
        }
        // Subtitle files next to the movie (SubtitleFiles.swift): s1, s2, ... in the order of their names
        // The reference web client (clients/reference-web/core/text-tracks.js) detects subtitle files by " (file)"
        for (n, f) in files.enumerated() {
            let language = f.language.map { LanguageCode.twoLetters($0) ?? $0 }
            var name = (language ?? "und") + (f.sdh ? " SDH" : "") + (f.forced ? " forced" : "") + (f.detected ? " (detected)" : " (file)")  // language-check: german-data (ISO 639 "und")
            if !assign.insert(name).inserted { name += " \(n + 1)"; assign.insert(name) }
            z.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"\(name.replacing("\"", with: "'"))\""
                     + (language.map { ",LANGUAGE=\"\($0)\"" } ?? "") + ",DEFAULT=NO,AUTOSELECT=YES" + (f.forced ? ",FORCED=YES" : "")
                     + (f.sdh ? ",CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound\"" : "")
                     + ",URI=\"s\(n + 1).m3u8\(attachment(access, playlist, angle))\"")
        }
        let v = d.tech.video
        // Per RFC 8216, BANDWIDTH is the peak of a segment, not the average (server task 69, requirement 1)
        var attr: String
        if let b = bandwidth(i) {
            attr = "BANDWIDTH=\(b.peak),AVERAGE-BANDWIDTH=\(b.medium)"
        } else {
            attr = "BANDWIDTH=\(Int(saturating: Double(d.tech.bitrate ?? 20_000_000) * 1.1))"
        }
        if let v { attr += ",RESOLUTION=\(v.width)x\(v.height)" }
        if let r = v?.frameRate { attr += ",FRAME-RATE=\(String(format3: r))" }
        if !i.texts.isEmpty || !files.isEmpty { attr += ",SUBTITLES=\"subs\"" }
        let hdr = v?.hdr ?? []
        attr += ",VIDEO-RANGE=" + (hdr.contains(.hlg) && !hdr.contains(.hdr10) ? "HLG" : hdr.contains { $0 != .sdr } ? "PQ" : "SDR")
        if sorted.isEmpty {
            z.append("#EXT-X-STREAM-INF:\(attr),CODECS=\"\(i.videoCodecs)\"")
            z.append("v.m3u8\(attachment(access, playlist, angle))")
        }
        for g in sorted {
            z.append("#EXT-X-STREAM-INF:\(attr),CODECS=\"\(i.videoCodecs),\(g)\",AUDIO=\"audio-\(g)\"")
            z.append("v.m3u8\(attachment(access, playlist, angle))")
        }
        return z.joined(separator: "\n") + "\n"
    }

    /// Bitrate per segment from the index (bytes from one keyframe to the next, audio and everything else in the
    /// container included, so rather too high): the highest of a segment of 2 s or more, and the average, in bit/s.
    /// For large loose TS files the boundaries are estimated by bytes; the peak is then hardly more than the average.
    static func bandwidth(_ i: Index) -> (peak: Int, medium: Int)? {
        var peak = 0.0, bytes = 0.0, duration = 0.0
        let a = i.sections
        for n in a.indices {
            let follows = n + 1 < a.count && a[n + 1].part == a[n].part && a[n + 1].cluster > a[n].cluster
            let end = follows ? a[n + 1].cluster : a[n].readTo
            guard end > a[n].cluster else { continue }
            let b = Double(end - a[n].cluster), d = Double(i.ns(a[n].end - a[n].start)) / 1e9
            guard d > 0 else { continue }
            bytes += b
            duration += d
            if d >= 2 { peak = max(peak, b * 8 / d) }
        }
        guard duration > 0, bytes > 0 else { return nil }
        let medium = bytes * 8 / duration
        return (Int(saturating: max(peak, medium).rounded(.up)), Int(saturating: medium.rounded()))
    }

    /// Media playlist; `prefix` is `v`, `a<track>`, `u<track>` or `s<n>` (WebVTT, without init segment).
    static func playlist(_ i: Index, prefix: String, access: String?, playlist: Int? = nil, angle: Int = 1) -> String {
        let durations = i.sections.map { Double(i.ns($0.end - $0.start)) / 1e9 }
        let text = prefix.hasPrefix("u") || prefix.hasPrefix("s")
        var z = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(Int(saturating: (durations.max() ?? 1).rounded(.up)))",
                 "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-INDEPENDENT-SEGMENTS"]
        if !text { z.append("#EXT-X-MAP:URI=\"\(prefix)-init.mp4\(attachment(access, playlist, angle))\"") }
        for (n, d) in durations.enumerated() {
            z.append("#EXTINF:\(String(format3: d)),")
            z.append("\(prefix)-\(n).\(text ? "vtt" : "m4s")\(attachment(access, playlist, angle))")
        }
        z.append("#EXT-X-ENDLIST")
        return z.joined(separator: "\n") + "\n"
    }

    // MARK: Segments

    /// What a name under `/hls/` means.
    enum Part: Equatable {
        case master, playlist(String), initSegment(String), segment(String, Int), text(String, Int)
    }

    static func part(_ name: String) -> Part? {
        if name == "master.m3u8" { return .master }
        if name.hasSuffix(".m3u8") { return .playlist(String(name.dropLast(5))) }
        if name.hasSuffix("-init.mp4") { return .initSegment(String(name.dropLast(9))) }
        guard name.hasSuffix(".m4s") || name.hasSuffix(".vtt"), let dash = name.lastIndex(of: "-"),
              let n = Int(name[name.index(after: dash)..<name.index(name.endIndex, offsetBy: -4)]), n >= 0 else { return nil }
        if name.hasSuffix(".vtt") { return name.hasPrefix("u") || name.hasPrefix("s") ? .text(String(name[..<dash]), n) : nil }
        if name.hasPrefix("u") || name.hasPrefix("s") { return nil }
        return .segment(String(name[..<dash]), n)
    }

    static func audioTrack(_ i: Index, _ prefix: String) -> AudioTrack? {
        guard prefix.hasPrefix("a"), let n = UInt64(prefix.dropFirst()) else { return nil }
        return i.audio.first { $0.track.number == n }
    }

    static func valid(_ i: Index, _ prefix: String) -> Bool { prefix == "v" || audioTrack(i, prefix) != nil || textTrack(i, prefix) != nil }

    /// `s<n>`: the n-th subtitle file (from 1) from `SubtitleFiles.find`.
    static func subtitleFile(_ files: [SubtitleFiles.File], _ prefix: String) -> SubtitleFiles.File? {
        guard prefix.hasPrefix("s"), let n = Int(prefix.dropFirst()), n >= 1, n <= files.count else { return nil }
        return files[n - 1]
    }

    static func textTrack(_ i: Index, _ prefix: String) -> MatroskaTrack? {
        guard prefix.hasPrefix("u"), let n = UInt64(prefix.dropFirst()) else { return nil }
        return i.texts.first { $0.number == n }
    }

    /// WebVTT segment `n`: all texts that reach into the section (across boundaries, in
    /// both). Times are absolute; the fMP4 video starts at MKV time 0 = 90 kHz time 0.
    static func textSegment(_ i: Index, _ s: Subtitle.MediaTrack, _ n: Int) throws -> String {
        guard n < i.sections.count else { throw Problem.unknown(Message("segment_unknown", ["number": .whole(n)])) }
        let a = i.sections[n]
        let from = i.ns(a.start), to = n + 1 == i.sections.count ? Int64.max : i.ns(a.end)
        return Subtitle.webvtt(s, from: from, to: to, header: ["X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000"])
    }

    static func initSegment(_ i: Index, _ prefix: String) throws -> [UInt8] {
        if prefix == "v" {
            let v = i.video.video!
            return FMP4.initSegment(FMP4.MediaTrack(kind: .video(width: v.width, height: v.height), timeBase: videoTimeBase,
                                              item: i.videoItem, language: "und"))  // language-check: german-data
        }
        guard let t = audioTrack(i, prefix), let a = t.track.audio else { throw Problem.unknown(Message("hls_part_unknown", ["name": .text(prefix)])) }
        return FMP4.initSegment(FMP4.MediaTrack(kind: .audio(sampleRate: Int(saturating: a.sampleRate.rounded()), channels: a.channels),
                                          timeBase: UInt32(saturating: a.sampleRate.rounded()), item: t.item, language: t.track.language))
    }
}

extension String {
    /// At most three decimal places, without Foundation.
    init(format3 d: Double) {
        let thousandths = Int64(saturating: (d * 1000).rounded())
        let whole = thousandths / 1000, rest = thousandths % 1000
        var after = String(String(rest + 1000).dropFirst())
        while after.hasSuffix("0") { after.removeLast() }
        self = after.isEmpty ? "\(whole)" : "\(whole).\(after)"
    }
}
