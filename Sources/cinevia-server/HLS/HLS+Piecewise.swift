import CineviaCore
import CineviaProtocol
import NIOConcurrencyHelpers

/// HLS segments piecewise (server session 32, task 26 item 2). An fMP4 segment starts with
/// `moof`, which states the size of every sample; those are only known once all samples have been read.
/// So far the segment was therefore built entirely in memory (Blu-ray 15 to 25 MB, with intermediate steps
/// three to four times that). Now in two passes with a fixed read window:
///
/// 1. Read in windows of `window` bytes, keeping only time, size and flags per sample (24 bytes).
///    From that, `moof` and the header of `mdat`, and thus also the length for `Content-Length`.
/// 2. Read the same windows once more and output the samples in order (`SegmentStream.data`),
///    in pieces of at most `pieceFrom` bytes. Delivery (HTTP/SegmentDelivery.swift)
///    keeps at most `Conduit.limit` bytes buffered per connection and waits for the client.
///
/// The second pass reads the file a second time (mostly from the kernel's page cache, which
/// does not count toward RSS) and converts the samples a second time; that costs CPU time, but no
/// memory. Audio is small (AC-3 640 kbit/s: about 0.5 MB per segment) and stays in memory from the first
/// pass; it is also read in windows.
extension HLS {
    /// Read window; a multiple of both packet sizes (188 and 192) would be nice, but is not necessary,
    /// it is rounded down to the packet size of each source.
    static let window = 1 << 20
    /// Largest unit the second pass outputs at once.
    static let pieceFrom = 256 << 10

    struct SegmentStream: Sendable {
        /// `moof` and header of `mdat`.
        var header: [UInt8]
        var payload: Int
        var length: Int { header.count + payload }
        /// Second pass: the sample data, exactly `payload` bytes, in pieces to `output`.
        let data: @Sendable (_ output: @escaping (_ piece: [UInt8]) async throws -> Void) async throws -> Void

        /// Entirely in memory (tests, comparison with the earlier build).
        func whole() async throws -> [UInt8] {
            var r = header
            r.reserveCapacity(length)
            try await data { r += $0 }
            guard r.count == length else { throw Problem.unknown(Message("segment_unknown", ["number": .whole(-1)])) }
            return r
        }
    }

    enum PieceError: Error, CustomStringConvertible {
        /// The second pass produced different samples than the first (file changed?).
        case different(expected: Int, preserved: Int)
        var description: String {
            switch self {
            case let .different(e, h): "Segment differs in the second pass: \(h) instead of \(e) bytes (file changed?)"
            }
        }
    }

    /// Counts the memory a segment currently holds (read window, open sample, audio), for
    /// `cinevia_memory_cache_bytes{memory="hls_segments"}`; releases it at the end.
    final class Fraction: Sendable {
        private let snapshot: BufferLevel?
        private let value = NIOLockedValueBox(0)
        init(_ snapshot: BufferLevel?) { self.snapshot = snapshot }
        func set(_ n: Int) {
            guard let snapshot else { return }
            let old = value.withLockedValue { w in defer { w = n }; return w }
            snapshot.change(n - old)
        }
        deinit { snapshot?.change(-value.withLockedValue { $0 }) }
    }

    /// Collects small samples into pieces up to `pieceFrom` and splits large ones; checks the total.
    struct Output {
        let target: (_ piece: [UInt8]) async throws -> Void
        let expected: Int
        private(set) var total = 0
        private var buffer: [UInt8] = []

        init(_ target: @escaping (_ piece: [UInt8]) async throws -> Void, expected: Int) {
            self.target = target
            self.expected = expected
        }

        mutating func give(_ data: [UInt8]) async throws {
            total += data.count
            guard total <= expected else { throw PieceError.different(expected: expected, preserved: total) }
            if buffer.count + data.count <= pieceFrom {
                buffer += data
                if buffer.count == pieceFrom { try await empty() }
                return
            }
            try await empty()
            var i = 0
            while data.count - i > pieceFrom {
                try await target(Array(data[i..<(i + pieceFrom)]))
                i += pieceFrom
            }
            buffer = Array(data[i...])
        }

        mutating func empty() async throws {
            guard !buffer.isEmpty else { return }
            let p = buffer
            buffer = []
            try await target(p)
        }

        mutating func end() async throws {
            try await empty()
            guard total == expected else { throw PieceError.different(expected: expected, preserved: total) }
        }
    }

    /// Segment entirely in memory (tests and comparison); the server delivers `segmentStream`.
    static func segment(_ i: Index, _ prefix: String, _ n: Int, _ l: any RangeReader) async throws -> [UInt8] {
        try await segmentStream(i, prefix, n, l).whole()
    }

    /// `stock` (warmup of a stream, HLS+Warmup.swift): also request the range of the next segment in advance.
    /// Each segment requests its own range before the first pass (`Speakable`): under outside load, this way not every
    /// read window waits separately in the disk queue.
    static func segmentStream(_ i: Index, _ prefix: String, _ n: Int, _ l: any RangeReader, snapshot: BufferLevel? = nil,
                             stock: Bool = false) async throws -> SegmentStream {
        guard n < i.sections.count else { throw Problem.unknown(Message("segment_unknown", ["number": .whole(n)])) }
        if let t = audioTrack(i, prefix), let x = t.extern { return try await companionAudioSegment(i, t, x, n, snapshot: snapshot) }
        if let q = i.ts { return try await tsSegment(i, q, prefix, n, number: n, l, snapshot: snapshot, stock: stock) }
        if let parts = i.parts {
            let a = i.sections[n]
            return try await tsSegment(i, parts[a.part], prefix, a.inPart, number: n, l, snapshot: snapshot, stock: stock)
        }
        let a = i.sections[n]
        if let v = l as? any Speakable {
            v.readAloud(a.cluster..<a.readTo)
            if stock, n + 1 < i.sections.count { v.readAloud(i.sections[n + 1].cluster..<i.sections[n + 1].readTo) }
        }
        if prefix == "v" { return try await mkvVideo(i, a, n, l, snapshot: snapshot) }
        guard let t = audioTrack(i, prefix), let au = t.track.audio else { throw Problem.unknown(Message("hls_part_unknown", ["name": .text(prefix)])) }
        let rate = Int64(au.sampleRate.rounded())
        let blocks = try await Matroska.blocks(l, fromPoint: a.cluster, to: a.readTo, tracks: [t.track.number])
            .filter { $0.time >= a.start && $0.time < a.end }
        let frame = blocks.flatMap(\.images)
        let beginning = blocks.first.map { i.ns($0.time) * rate / 1_000_000_000 } ?? i.ns(a.start) * rate / 1_000_000_000
        let samples = frame.map { r in
            FMP4.Probe(data: r, duration: UInt32(t.codec == .eac3 ? (AC3.dec3(r)?.1 ?? t.samplesPerFrame / 256) * 256 : t.samplesPerFrame),
                       offset: 0, key: true)
        }
        return inMemory(number: UInt32(n + 1), beginning: UInt64(max(0, beginning)), samples: samples, snapshot: snapshot)
    }

    /// Audio: samples already in memory (small); the second pass only outputs them.
    static func inMemory(number: UInt32, beginning: UInt64, samples: [FMP4.Probe], snapshot: BufferLevel?) -> SegmentStream {
        let headers = samples.map { FMP4.SampleHeader(duration: $0.duration, size: $0.data.count, offset: $0.offset, key: $0.key) }
        let payload = headers.reduce(0) { $0 + $1.size }
        let fraction = Fraction(snapshot)
        fraction.set(payload)
        return SegmentStream(header: FMP4.segmentHeader(number: number, beginning: beginning, samples: headers), payload: payload) { target in
            var off = Output(target, expected: payload)
            for p in samples { try await off.give(p.data) }
            try await off.end()
            _ = fraction
        }
    }

    // MARK: MKV

    /// Video from an MKV: decode order from the keyframe at the start to before that of the next
    /// section. The first pass keeps time, key flag and size per block.
    static func mkvVideo(_ i: Index, _ a: Segment, _ n: Int, _ l: any RangeReader, snapshot: BufferLevel?) async throws -> SegmentStream {
        let isLast = n + 1 == i.sections.count
        struct Header { var time: Int64; var key: Bool; var size: Int }
        var headers: [Header] = []
        var from: Int?, to: Int?
        let fraction = Fraction(snapshot)
        try await Matroska.blocks(l, fromPoint: a.cluster, to: a.readTo, tracks: [i.video.number]) { b in
            let k = headers.count
            if from == nil, b.key, b.time >= a.start { from = k }
            if let v = from, k > v, !isLast, b.key, b.time >= a.end { to = k; return false }
            headers.append(Header(time: b.time, key: b.key, size: b.images.first?.count ?? 0))
            fraction.set(headers.count * MemoryLayout<Header>.stride + (b.images.first?.count ?? 0))
            return true
        }
        guard let from else { throw Problem.unknown(Message("keyframe_missing", ["number": .whole(n)])) }
        let end = to ?? headers.endIndex
        let part = headers[from..<end]
        func z90(_ ticks: Int64) -> Int64 { i.ns(ticks) * 9 / 100_000 }
        let pts = part.map { z90($0.time) }
        let dts = pts.sorted()
        let image = i.video.frameDuration.map { Int64($0) * 9 / 100_000 } ?? 3754
        var samples: [FMP4.SampleHeader] = []
        for (k, b) in part.enumerated() {
            let duration = k + 1 < dts.count ? dts[k + 1] - dts[k] : (isLast ? image : max(1, z90(a.end) - dts[k]))
            samples.append(FMP4.SampleHeader(duration: UInt32(clamping: max(1, duration)), size: b.size,
                                          offset: Int32(clamping: pts[k] - dts[k]), key: b.key))
        }
        fraction.set(samples.count * MemoryLayout<FMP4.SampleHeader>.stride)
        let payload = samples.reduce(0) { $0 + $1.size }
        let header = FMP4.segmentHeader(number: UInt32(n + 1), beginning: UInt64(max(0, dts.first ?? 0)), samples: samples)
        let track = i.video.number
        return SegmentStream(header: header, payload: payload) { target in
            var off = Output(target, expected: payload)
            var k = 0
            try await Matroska.blocks(l, fromPoint: a.cluster, to: a.readTo, tracks: [track]) { b in
                defer { k += 1 }
                guard k >= from else { return true }
                guard k < end else { return false }
                let d = b.images.first ?? []
                fraction.set(d.count)
                try await off.give(d)
                return true
            }
            try await off.end()
            fraction.set(0)
        }
    }

    // MARK: Transport stream

    /// Reads `from..<to` in windows and passes on the complete PES units of `pid`
    /// (`toEnd`: the last open unit counts too). Stops after the window in which `until` becomes true.
    static func tsUnits(_ l: any RangeReader, _ q: TSSource, from: UInt64, to: UInt64, pid: Int, toEnd: Bool,
                            fraction: Fraction?, until: () -> Bool = { false }, perUnit: (PESUnit) async throws -> Void) async throws {
        var f = TSDemux.Sequential(packet: q.packet, pids: [pid])
        let step = UInt64(max(q.packet, window / q.packet * q.packet))
        var pos = from
        while pos < to, !until() {
            let end = min(to, pos + step)
            let b = try await l.readInto(pos..<end)
            fraction?.set(b.count + f.held)
            for e in f.feed(b, base: pos) { try await perUnit(e) }
            pos = end
        }
        if toEnd { for e in f.end() { try await perUnit(e) } }
        fraction?.set(0)
    }

    /// Video of a transport stream from keyframe `k` to before `next`: units without PTS
    /// belong to the sample before. `perProbe` gets header, data (only with `withData`) and DTS.
    static func tsVideoSamples(_ i: Index, _ q: TSSource, _ k: Marker, _ next: Marker?, _ l: any RangeReader, withData: Bool,
                              fraction: Fraction?, perProbe: (FMP4.SampleHeader, [UInt8], Int64) async throws -> Void) async throws {
        let to = next.map { min(q.size, $0.position + UInt64(q.packet)) } ?? q.size
        let image = i.video.frameDuration.map { $0 * 9 / 100_000 } ?? 3754
        var open: PESUnit?
        func complete(_ e: PESUnit, following: Int64?) async throws {
            let dts = q.rel(e.dts ?? e.pts!), pts = q.rel(e.pts!)
            let data = TSDemux.probe(e.data, format: q.format, parameter: q.parameterInStream)
            let header = FMP4.SampleHeader(duration: UInt32(clamping: max(1, (following ?? dts + image) - dts)), size: data.count,
                                       offset: Int32(clamping: pts - dts), key: TSDemux.keyframe(e.data, format: q.format))
            try await perProbe(header, withData ? data : [], dts)
        }
        try await tsUnits(l, q, from: k.position, to: to, pid: q.video, toEnd: next == nil, fraction: fraction) { e in
            if e.pts == nil {
                open?.data += e.data
                return
            }
            if let o = open { try await complete(o, following: q.rel(e.dts ?? e.pts!)) }
            open = e
        }
        if let o = open { try await complete(o, following: next.map { q.rel($0.dts) }) }
    }
}
