import CineviaCore
import CineviaProtocol

/// Companion audio in the HLS remux (server task 70): the tracks of the audio file (`.mka`, E-AC-3, time 0 = time 0 of the variant)
/// as renditions `a20001` etc. in the same group as the tracks of the original. Per video segment, the segments take
/// the E-AC-3 frames whose start lies within the segment's time span (32 ms per frame, nothing doubled, nothing missing);
/// `tfdt` is the start of the first frame plus the lead-in the video has in the fMP4 (Blu-ray disc images).
extension HLS {
    /// Where a companion audio track comes from.
    struct Extern: Sendable {
        var path: String
        /// Track in the audio file, time base (ns per tick) and cues.
        var track: UInt64
        var tick: Int64
        var markers: [MatroskaMarker]
        var segEnd: UInt64
    }

    struct CompanionSource: Sendable {
        var number: Int
        var language: String?
        var name: String?
        var path: String
        var size: UInt64
        var changed: Int64
        /// Position of the track in the audio file (0 = first audio track).
        var spot: Int
    }

    /// Audio tracks of the audio files, read once per file (path, size, time).
    actor CompanionStore {
        private var items: [String: [AudioTrack]] = [:]
        private var row: [String] = []

        func tracks(_ path: String, size: UInt64, changed: Int64) async throws -> [AudioTrack] {
            let key = "\(path)|\(size)|\(changed)"
            if let e = items[key] { return e }
            let l = try LocalFile(path: path)
            let header = try await Matroska.header(l)
            let seg = try await Matroska.segment(l)
            let tick = Int64(clamping: header.timestampScale)
            var r: [AudioTrack] = []
            for s in header.tracks where s.kind == .audio && HLS.audioCodec(s.codecID) == .eac3 {
                let markers = try await Matroska.markers(l, track: s.number)
                guard let m0 = markers.first, let a = s.audio else { continue }
                var first: [UInt8]?
                try await Matroska.blocks(l, fromPoint: m0.cluster, to: seg.end, tracks: [s.number]) { b in first = b.images.first; return false }
                guard let frame = first, let (dec3, blocks) = AC3.dec3(frame) else { continue }
                r.append(AudioTrack(track: s, codec: .eac3, samplesPerFrame: 256 * blocks,
                                 item: FMP4.audioItem("ec-3", channels: a.channels, sampleRate: Int(saturating: a.sampleRate.rounded()),
                                                            configuration: FMP4.box("dec3", dec3)),
                                 codecs: "ec-3", extern: Extern(path: path, track: s.number, tick: tick, markers: markers, segEnd: seg.end)))
            }
            items[key] = r
            row.append(key)
            if row.count > 16 { items[row.removeFirst()] = nil }
            return r
        }
    }

    /// Index with the companion audio tracks of the variant (from `tech.audio`, tracks from 20001 with `file_id`).
    static func withCompanionAudio(_ i: Index, _ sources: [CompanionSource], store: CompanionStore) async -> Index {
        var r = i
        for q in sources {
            guard let all = try? await store.tracks(q.path, size: q.size, changed: q.changed), q.spot < all.count else { continue }
            var t = all[q.spot]
            t.track.number = UInt64(q.number)
            if let s = q.language, !s.isEmpty { t.track.language = s; t.track.languageBCP47 = nil }
            if let n = q.name { t.track.name = n }
            r.audio.removeAll { $0.track.number == t.track.number }
            r.audio.append(t)
        }
        return r
    }

    /// Nanoseconds as a number of samples. Seconds and rest separately: the product of a late position and a high (or damaged) rate
    /// does not fit into Int64.
    static func samplePosition(_ ns: Int64, _ rate: Int64) -> Int64 { ns / 1_000_000_000 * rate + ns % 1_000_000_000 * rate / 1_000_000_000 }

    /// Lead-in of the video in the fMP4 (ns): for disc images the first PlayItem starts at `offset` (90 kHz), otherwise 0.
    static func leadInNs(_ i: Index) -> Int64 {
        guard let q = i.parts?.first ?? i.ts else { return 0 }
        return q.offset * 100_000 / 9
    }

    /// Segment `n` of a companion audio track.
    static func companionAudioSegment(_ i: Index, _ t: AudioTrack, _ x: Extern, _ n: Int, snapshot: BufferLevel?) async throws -> SegmentStream {
        let a = i.sections[n]
        let from = i.ns(a.start), to = n + 1 == i.sections.count ? Int64.max : i.ns(a.end)
        // Clusters: from the last marker 1 s before the start to the first 1 s after the end
        let fromPoint = x.markers.last { $0.time &* x.tick <= from - 1_000_000_000 }?.cluster ?? x.markers.first?.cluster ?? 0
        let end = to == .max ? x.segEnd : (x.markers.first { $0.time &* x.tick > to &+ 1_000_000_000 }?.cluster ?? x.segEnd)
        let rate = Int64(saturating: (t.track.audio?.sampleRate ?? 48_000).rounded())
        var samples: [FMP4.Probe] = []
        var earliest: Int64?
        let l = try LocalFile(path: x.path)
        try await Matroska.blocks(l, fromPoint: fromPoint, to: end, tracks: [x.track]) { b in
            let time = b.time &* x.tick
            guard time >= from else { return true }
            guard time < to else { return false }
            if earliest == nil { earliest = time }
            for r in b.images {
                samples.append(FMP4.Probe(data: r, duration: UInt32((AC3.dec3(r)?.1 ?? t.samplesPerFrame / 256) * 256), offset: 0, key: true))
            }
            return true
        }
        let beginning = samplePosition((earliest ?? from) &+ leadInNs(i), rate)
        return inMemory(number: UInt32(n + 1), beginning: UInt64(max(0, beginning)), samples: samples, snapshot: snapshot)
    }
}
