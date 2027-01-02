import CineviaCore
import CineviaProtocol

/// HLS remux from TS and M2TS (docs/offen.md 43). A transport stream has no keyframe index
/// like the cues of an MKV:
///
/// - Up to `wholeTo` bytes the index reads the whole file once and puts the segment boundaries on
///   keyframes (at least 6 s per segment); the durations are exact.
/// - Larger files are split by bytes into pieces of equal length (time estimated linearly); the
///   keyframe at a boundary is only searched for when a segment is fetched, from the estimated position
///   forward (and remembered). The timestamps in the segments (`tfdt`) are still correct, only
///   `EXTINF` is off by up to one GOP.
///
/// Time 0 in the fMP4 is the decode time of the first keyframe. Audio: frames with PTS from the
/// segment boundary to before the next one (both from the keyframes of the video).
extension HLS {
    static let wholeTo: UInt64 = 256 << 20
    static let piece = 16 << 20, overlap = 4 << 20
    /// How far behind the next keyframe a segment looks for its last audio at most. The mux delivers video early (decoder
    /// buffer) and audio only just in time, so audio lies up to about a second after the video of the same time: on UHD
    /// discs (up to 128 Mbit/s) that is far more than `overlap`. This is two seconds at that rate; reading normally ends
    /// long before, at the first audio of the next segment.
    static let audioLag = 32 << 20

    struct Marker: Sendable, Equatable {
        var position: UInt64
        var dts: Int64
        var pts: Int64
    }

    /// `core`: AC-3 from a TrueHD track (only PES packets that start with the AC-3 sync).
    enum AudioKind: Sendable { case dolby, aac, core }

    /// Keyframes at the segment boundaries: known (read in full) or searched for on demand.
    actor Markers {
        private var known: [Int: Marker]
        let estimate: [UInt64]
        init(known: [Int: Marker], estimate: [UInt64]) { self.known = known; self.estimate = estimate }

        func marker(_ n: Int, _ q: TSSource, _ l: any RangeReader) async throws -> Marker {
            if let m = known[n] { return m }
            guard n < estimate.count, let m = try await HLS.nextKeyframe(fromPoint: estimate[n], q, l) else {
                throw Problem.unknown(Message("keyframe_missing", ["number": .whole(n)]))
            }
            known[n] = m
            return m
        }

        /// Position of keyframe `n` if known, otherwise the estimate (without reading; for read-ahead).
        func approximate(_ n: Int) -> UInt64? { known[n]?.position ?? (n < estimate.count ? estimate[n] : nil) }
    }

    struct TSSource: Sendable {
        var packet: Int
        var start: Int
        /// Reading goes up to here (end of file, or on Blu-ray the entry point after OUT).
        var size: UInt64
        var video: Int
        var format: String
        var audio: [Int: AudioKind]
        /// 90 kHz time that is `offset` in the fMP4.
        var null: Int64
        var markers: Markers
        /// Segments of this source.
        var count: Int
        /// Blu-ray disc image: time of the PlayItem in the playlist (90 kHz), OUT of the PlayItem (audio ends
        /// there) and the clip in the disc image (the segment's reader is then the disc image).
        var offset: Int64 = 0
        var end: Int64?
        var clip: DiscImageItem?
        /// SPS and PPS stay in the samples (`TSTracks.parameterInStream`).
        var parameterInStream = false

        /// Distance to `null` with 33-bit wraparound, plus `offset`.
        func rel(_ t: Int64) -> Int64 { HLS.rel(t, null) + offset }
        func reader(_ l: any RangeReader) -> any RangeReader { clip.map { FileInDiscImage(reader: l, item: $0) } ?? l }
    }

    static func rel(_ t: Int64, _ null: Int64) -> Int64 {
        let d = (t - null) & ((1 << 33) - 1)
        return d >= 1 << 32 ? d - (1 << 33) : d
    }

    static func isTransportStream(_ l: any RangeReader) async throws -> Bool {
        let n = min(l.size, 4096)
        guard n >= 1000 else { return false }
        let b = try await l.readInto(0..<n)
        return TSDemux.packetPosition(b) != nil
    }

    // MARK: Index

    static func tsIndex(_ l: any RangeReader, wholeTo: UInt64 = HLS.wholeTo) async throws -> Index {
        let sp = try await tsTracks(l)
        let header = sp.header, packet = sp.packet, start = sp.start, v = sp.video, first = sp.first, units = sp.units
        let videoTrack = sp.videoTrack, videoItem = sp.videoItem, audio = sp.audio, kinds = sp.kinds
        let size = l.size
        let duration = header.duration ?? 0
        var sections: [Segment] = []
        var known: [Int: Marker] = [:], estimate: [UInt64] = []
        let null = first.dts
        func ns(_ t90: Int64) -> Int64 { t90 * 100_000 / 9 }
        func rel(_ t: Int64) -> Int64 { HLS.rel(t, null) }
        if size <= wholeTo {
            // All keyframes, boundaries from targetDuration on
            var all: [Marker] = []
            let step = UInt64(piece / packet * packet)     // whole packets, otherwise the next piece starts mid-packet
            var fromPoint = UInt64(start)
            while fromPoint < size {
                let to = min(size, fromPoint + UInt64(piece + overlap))
                let b = try await l.readInto(fromPoint..<to)
                for e in TSDemux.units(b, base: fromPoint, packet: packet, pids: [v.identifier], toEnd: to == size)
                where e.position < fromPoint + step && e.position >= first.position {
                    if let p = e.pts, TSDemux.keyframe(e.data, format: v.format) { all.append(Marker(position: e.position, dts: e.dts ?? p, pts: p)) }
                }
                fromPoint += step
            }
            var limits: [Marker] = []
            for m in all where limits.last.map({ ns(rel(m.pts) - rel($0.pts)) >= targetDuration }) ?? true { limits.append(m) }
            let durationNs = Int64(saturating: duration * 1e9)
            for (n, m) in limits.enumerated() {
                known[n] = m
                let next = n + 1 < limits.count ? limits[n + 1] : nil
                // Playlist times from the presentation of the first keyframe
                func time(_ x: Marker) -> Int64 { ns(HLS.rel(x.pts, first.pts)) }
                sections.append(Segment(start: n == 0 ? 0 : time(m), end: next.map(time) ?? max(durationNs, time(m) + 1),
                                            cluster: m.position, readTo: next?.position ?? size))
            }
        } else {
            // Roughly by bytes; the segment searches for its keyframe itself
            let gop = gopLength(units, v.identifier, v.format)
            let segment = max(Double(targetDuration) / 1e9, gop.map { $0 * 2.5 } ?? 20)
            let count = max(1, Int(saturating: (duration / segment).rounded()))
            let span = size - first.position
            for n in 0..<count {
                let p = n == 0 ? first.position
                    : TSDemux.align(first.position + span / UInt64(count) * UInt64(n), packet: packet, start: start)
                estimate.append(p)
            }
            known[0] = first
            for n in 0..<count {
                let from = Int64(saturating: duration * 1e9 * Double(n) / Double(count)), to = Int64(saturating: duration * 1e9 * Double(n + 1) / Double(count))
                sections.append(Segment(start: from, end: to, cluster: estimate[n], readTo: n + 1 < count ? estimate[n + 1] : size))
            }
        }
        guard !sections.isEmpty else { throw Problem.notPossible(Message("hls_no_keyframes")) }
        var q = TSSource(packet: packet, start: start, size: size, video: v.identifier, format: v.format, audio: kinds, null: null,
                         markers: Markers(known: known, estimate: estimate), count: sections.count)
        q.parameterInStream = sp.parameterInStream
        var i = Index(tick: 1, video: videoTrack, videoItem: videoItem, videoCodecs: sp.videoCodecs, audio: audio, sections: sections)
        i.ts = q
        return i
    }

    /// What the start of a transport stream says about video and audio.
    struct TSTracks: Sendable {
        var header: StreamHeader
        var packet: Int, start: Int
        var video: StreamTrack, vv: StreamTrack.Video
        var conf: [UInt8]
        var first: Marker
        var units: [PESUnit]
        var videoTrack: MatroskaTrack, videoItem: [UInt8], videoCodecs: String
        var audio: [AudioTrack], kinds: [Int: AudioKind]
        /// H.264 always (like `ffmpeg -c copy`; Blu-rays often redefine PPS 0), HEVC only if
        /// an ID contradicts itself in the start that was read (`hvc1` otherwise wants them only in the sample entry).
        var parameterInStream: Bool
    }

    static func tsTracks(_ l: any RangeReader) async throws -> TSTracks {
        guard let header = try await MediaStream.header(l), case let .transportStream(packet) = header.format,
              let (_, start) = TSDemux.packetPosition(try await l.readInto(0..<min(l.size, 4096))) else {
            throw Problem.notPossible(Message("hls_no_ts"))
        }
        guard let v = header.tracks.first(where: { $0.kind == .video && ["h264", "hevc"].contains($0.format) }), let vv = v.video,
              vv.width > 0 else {
            throw Problem.notPossible(Message("hls_video_codec"))
        }
        let size = l.size
        let audioTracks = header.tracks.filter { $0.kind == .audio && (["ac3", "eac3", "aac"].contains($0.format) || $0.format == "truehd" && $0.core == "ac3") }
        let front = try await l.readInto(UInt64(start)..<min(size, UInt64(start + piece)))
        let units = TSDemux.units(front, base: UInt64(start), packet: packet, pids: Set([v.identifier] + audioTracks.map(\.identifier)),
                                          toEnd: size <= UInt64(start + piece))

        // Video: parameter sets and first keyframe
        // All parameter sets in the start that was read (multiple PPS are common on Blu-ray)
        let ps = TSDemux.allParameterSets(units.filter { $0.pid == v.identifier }.map(\.data), format: v.format)
        let conf = v.format == "hevc" ? TSDemux.hvcC(vps: ps.vps, sps: ps.sps, pps: ps.pps) : TSDemux.avcC(sps: ps.sps, pps: ps.pps)
        let first = units.first { $0.pid == v.identifier && $0.pts != nil && TSDemux.keyframe($0.data, format: v.format) }
            .map { Marker(position: $0.position, dts: $0.dts ?? $0.pts!, pts: $0.pts!) }
        guard let conf, let first else { throw Problem.notPossible(Message("hls_no_start")) }
        let hevc = v.format == "hevc"
        var videoTrack = MatroskaTrack()
        videoTrack.number = UInt64(v.identifier)
        videoTrack.kind = .video
        videoTrack.codecID = hevc ? "V_MPEGH/ISO/HEVC" : "V_MPEG4/ISO/AVC"
        videoTrack.codecPrivate = conf
        videoTrack.language = "und"  // language-check: german-data
        var mv = MatroskaTrack.Video()
        mv.width = vv.width
        mv.height = vv.height
        videoTrack.video = mv
        videoTrack.frameDuration = vv.frameRate.map { Nanoseconds(saturating: 1e9 / $0) }
        let videoItem = FMP4.videoItem(hevc ? "hvc1" : "avc1", width: vv.width, height: vv.height,
                                             configuration: FMP4.box(hevc ? "hvcC" : "avcC", conf))

        // Audio: first frame per track for dac3/dec3/ASC
        var audio: [AudioTrack] = []
        var kinds: [Int: AudioKind] = [:]
        for s in audioTracks {
            // TrueHD always, E-AC-3 on Blu-ray if its first frame is AC-3: only the AC-3 core
            let earliest = units.first { $0.pid == s.identifier && !$0.data.isEmpty }
            let core = s.format == "truehd" || s.format == "eac3" && earliest.map(TSDemux.ac3Core) == true
            guard let e = units.first(where: { $0.pid == s.identifier && !$0.data.isEmpty && (!core || TSDemux.ac3Core($0)) }) else { continue }
            var track = MatroskaTrack()
            track.number = UInt64(s.identifier)
            track.kind = .audio
            track.language = s.language ?? "und"  // language-check: german-data
            track.standard = audio.isEmpty
            var a = MatroskaTrack.Audio()
            if s.format == "aac" {
                guard let r = TSDemux.adts(e.data).first, r.rateIndex < TSDemux.aacRates.count else { continue }
                let rate = TSDemux.aacRates[r.rateIndex], channels = s.channels ?? max(1, r.channels)
                a.sampleRate = Double(rate); a.channels = channels; track.audio = a; track.codecID = "A_AAC"
                let asc = AC3.asc(sampleRate: rate, channels: channels)
                audio.append(AudioTrack(track: track, codec: .aac, samplesPerFrame: 1024,
                                   item: FMP4.audioItem("mp4a", channels: channels, sampleRate: rate, configuration: FMP4.esds(asc, bitrate: 0)),
                                   codecs: "mp4a.40.\(asc[0] >> 3)"))
                kinds[s.identifier] = .aac
                continue
            }
            guard let r = TSDemux.dolbyFrame(e.data).first else { continue }
            a.sampleRate = Double(r.sampleRate); a.channels = s.channels ?? 2; track.audio = a
            if s.format == "ac3" || core, let dac3 = AC3.dac3(r.data) {
                track.codecID = "A_AC3"
                audio.append(AudioTrack(track: track, codec: .ac3, samplesPerFrame: 1536,
                                   item: FMP4.audioItem("ac-3", channels: a.channels, sampleRate: r.sampleRate, configuration: FMP4.box("dac3", dac3)),
                                   codecs: "ac-3"))
            } else if s.format == "eac3", let (dec3, blocks) = AC3.dec3(r.data) {
                track.codecID = "A_EAC3"
                audio.append(AudioTrack(track: track, codec: .eac3, samplesPerFrame: 256 * blocks,
                                   item: FMP4.audioItem("ec-3", channels: a.channels, sampleRate: r.sampleRate, configuration: FMP4.box("dec3", dec3)),
                                   codecs: "ec-3"))
            } else { continue }
            kinds[s.identifier] = core ? .core : .dolby
        }
        return TSTracks(header: header, packet: packet, start: start, video: v, vv: vv, conf: conf, first: first, units: units,
                        videoTrack: videoTrack, videoItem: videoItem, videoCodecs: hevc ? hevcCodecs(conf) : avcCodecs(conf),
                        audio: audio, kinds: kinds, parameterInStream: v.format == "h264" || ps.newDefined)
    }

    /// Longest distance between two keyframes in the start that was read, in seconds.
    static func gopLength(_ e: [PESUnit], _ pid: Int, _ format: String) -> Double? {
        let pts = e.filter { $0.pid == pid && $0.pts != nil && TSDemux.keyframe($0.data, format: format) }.map { $0.pts! }
        guard pts.count >= 2 else { return nil }
        return Double(zip(pts, pts.dropFirst()).map { $1 - $0 }.max()!) / 90000
    }

    /// First keyframe from `p` on (forward, in growing pieces up to 64 MiB).
    static func nextKeyframe(fromPoint p: UInt64, _ q: TSSource, _ l: any RangeReader) async throws -> Marker? {
        var length: UInt64 = 1 << 20
        while true {
            let to = min(q.size, p + length)
            let b = try await l.readInto(p..<to)
            for e in TSDemux.units(b, base: p, packet: q.packet, pids: [q.video], toEnd: to == q.size) {
                if let t = e.pts, TSDemux.keyframe(e.data, format: q.format) { return Marker(position: e.position, dts: e.dts ?? t, pts: t) }
            }
            if to == q.size || length >= 64 << 20 { return nil }
            length *= 4
        }
    }

    // MARK: Segments

    /// Segment `n` of source `q` (for Blu-ray disc images the number within the PlayItem), `number` in the playlist.
    static func tsSegment(_ i: Index, _ q: TSSource, _ prefix: String, _ n: Int, number: Int, _ discImage: any RangeReader,
                          snapshot: BufferLevel? = nil, stock: Bool = false) async throws -> SegmentStream {
        let l = q.reader(discImage)
        let last = n + 1 == q.count
        let k = try await q.markers.marker(n, q, l)
        let next = last ? nil : try await q.markers.marker(n + 1, q, l)
        if let m = next, m.position <= k.position { throw Problem.unknown(Message("keyframes_too_far", ["number": .whole(n)])) }
        // Request the range of video and audio (with the audio margin) in advance, during warmup also the next segment
        if let v = l as? any Speakable {
            let border = UInt64(overlap)
            let end = min(l.size, q.size + border)
            v.readAloud((k.position > border ? k.position - border : 0)..<min(end, (next?.position ?? q.size) + border))
            if stock, let m = next, n + 2 <= q.count {
                let to = n + 2 < q.count ? await q.markers.approximate(n + 2) ?? q.size : q.size
                v.readAloud(m.position..<min(end, max(to, m.position) + border))
            }
        }
        if prefix == "v" {
            let fraction = Fraction(snapshot)
            var samples: [FMP4.SampleHeader] = []
            var beginning: Int64?
            try await tsVideoSamples(i, q, k, next, l, withData: false, fraction: fraction) { header, _, dts in
                if beginning == nil { beginning = dts }
                samples.append(header)
            }
            guard let beginning else { throw Problem.unknown(Message("segment_unknown", ["number": .whole(n)])) }
            let payload = samples.reduce(0) { $0 + $1.size }
            let header = FMP4.segmentHeader(number: UInt32(number + 1), beginning: UInt64(max(0, beginning)), samples: samples)
            return SegmentStream(header: header, payload: payload) { target in
                var off = Output(target, expected: payload)
                try await tsVideoSamples(i, q, k, next, l, withData: true, fraction: fraction) { _, data, _ in try await off.give(data) }
                try await off.end()
            }
        }
        guard let t = audioTrack(i, prefix), let au = t.track.audio, let kind = q.audio[Int(t.track.number)] else { throw Problem.unknown(Message("hls_part_unknown", ["name": .text(prefix)])) }
        let rate = Int64(saturating: au.sampleRate.rounded())
        // Audio lies slightly before or after the video frame of the same time in the stream
        let border = UInt64(overlap)
        let from = k.position > border + UInt64(q.start) ? TSDemux.align(k.position - border, packet: q.packet, start: q.start) : UInt64(q.start)
        let to = min(l.size, (next?.position ?? q.size) + UInt64(audioLag))
        let lower: Int64 = n == 0 ? q.offset : q.rel(k.pts), upper = next.map { q.rel($0.pts) } ?? q.end.map(q.rel) ?? .max
        var samples: [FMP4.Probe] = []
        var beginning: Int64?
        var taken = false, complete = false
        let fraction = Fraction(snapshot)
        try await tsUnits(l, q, from: from, to: to, pid: Int(t.track.number), toEnd: to == l.size, fraction: fraction,
                          until: { complete }) { e in
            guard !complete, let p0 = e.pts else { return }
            // TrueHD and AC-3 core share the PID; the TrueHD units stay out
            if kind == .core, !TSDemux.ac3Core(e) { return }
            var time = q.rel(p0)
            if time >= upper { complete = true; return }
            switch kind {
            case .aac:
                for r in TSDemux.adts(e.data) {
                    if time >= lower, time < upper {
                        if beginning == nil { beginning = time }
                        samples.append(FMP4.Probe(data: r.raw, duration: 1024, offset: 0, key: true))
                    }
                    time += 1024 * 90000 / rate
                }
            case .dolby, .core:
                for r in TSDemux.dolbyFrame(e.data) {
                    // a dependent E-AC-3 substream belongs to the sample before
                    guard r.independent else { if taken { samples[samples.count - 1].data += r.data }; continue }
                    taken = time >= lower && time < upper
                    if taken {
                        if beginning == nil { beginning = time }
                        samples.append(FMP4.Probe(data: r.data, duration: UInt32(r.samples), offset: 0, key: true))
                    }
                    time += Int64(r.samples) * 90000 / rate
                }
            }
        }
        let start = (beginning ?? lower) * rate / 90000
        return inMemory(number: UInt32(number + 1), beginning: UInt64(max(0, start)), samples: samples, snapshot: snapshot)
    }
}
