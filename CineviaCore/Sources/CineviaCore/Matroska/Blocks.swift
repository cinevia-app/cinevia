/// Cues and blocks of an MKV file, for remuxing without transcoding (HLS on the server).
///
/// Times in the file's ticks (`MatroskaHeader.timestampScale`, usually 1 ms). Positions are absolute in
/// the file.
public struct MatroskaMarker: Sendable, Equatable {
    /// CueTime: time of a keyframe.
    public var time: Int64
    /// Start of the cluster that contains it.
    public var cluster: UInt64

    public init(time: Int64, cluster: UInt64) {
        self.time = time
        self.cluster = cluster
    }
}

public struct MatroskaBlock: Sendable, Equatable {
    public var track: UInt64
    /// Presentation time of the first frame (cluster time plus block offset).
    public var time: Int64
    public var key: Bool
    /// One entry per frame; more than one only with lacing.
    public var images: [[UInt8]]
    /// BlockDuration, if given.
    public var duration: Int64?
    /// Position of the block in the file (decoding order).
    public var position: UInt64
}

public struct MatroskaSegment: Sendable, Equatable {
    public var start: UInt64
    public var end: UInt64
}

extension Matroska {
    enum CueID {
        static let cues: UInt32 = 0x1C53BB6B, cuePoint: UInt32 = 0xBB, cueTime: UInt32 = 0xB3
        static let cueTrackPositions: UInt32 = 0xB7, cueTrack: UInt32 = 0xF7, cueClusterPosition: UInt32 = 0xF1
        static let timestamp: UInt32 = 0xE7, simpleBlock: UInt32 = 0xA3, blockGroup: UInt32 = 0xA0
        static let block: UInt32 = 0xA1, blockDuration: UInt32 = 0x9B, referenceBlock: UInt32 = 0xFB
    }

    /// Position of the segment (content, without header).
    public static func segment(_ l: any RangeReader) async throws -> MatroskaSegment {
        guard let eh = try await headerLine(l, 0), eh.id == ID.ebml, eh.size != EBML.unknown else { throw MatroskaError.noEBML }
        var pos = UInt64(eh.header) + eh.size
        while let h = try await headerLine(l, pos) {
            if h.id == ID.segment {
                let start = pos + UInt64(h.header)
                return MatroskaSegment(start: start, end: h.size == EBML.unknown ? l.size : min(l.size, start + h.size))
            }
            guard h.size != EBML.unknown else { break }
            pos += UInt64(h.header) + h.size
        }
        throw MatroskaError.missing("Segment")
    }

    /// Cue points of track `track`, sorted by time, without duplicates. Cues are found via the SeekHead
    /// or, if they come before the first cluster, on level 1. Without cues: empty list.
    public static func markers(_ source: any RangeReader, track: UInt64) async throws -> [MatroskaMarker] {
        let l = Cache(source, blockSize: 64 * 1024, atMostBlocks: 64)
        let seg = try await segment(l)
        var cuesOn: UInt64?
        var pos = seg.start
        while pos < seg.end, cuesOn == nil, let h = try await headerLine(l, pos) {
            if h.id == ID.cluster { break }
            if h.id == CueID.cues { cuesOn = pos }
            if h.id == ID.seekHead {
                let p = try await load(l, h, pos, "SeekHead")
                for s in try p.children() where s.id == ID.seek {
                    var id: UInt32?, target: UInt64?
                    for e in try p.children(s.content) {
                        if e.id == ID.seekID { id = UInt32(truncatingIfNeeded: p.uint(e)) }
                        if e.id == ID.seekPosition { target = p.uint(e) }
                    }
                    if id == CueID.cues, let target { cuesOn = seg.start &+ target }
                }
            }
            guard h.size != EBML.unknown else { break }
            pos += UInt64(h.header) + h.size
        }
        guard let on = cuesOn, on < seg.end, let h = try await headerLine(l, on), h.id == CueID.cues else { return [] }
        let p = try await load(l, h, on, "Cues")
        var r: [MatroskaMarker] = []
        for point in try p.children() where point.id == CueID.cuePoint {
            var time: Int64?
            var cluster: UInt64?
            for e in try p.children(point.content) {
                if e.id == CueID.cueTime { time = Int64(truncatingIfNeeded: p.uint(e)) }
                guard e.id == CueID.cueTrackPositions else { continue }
                var s: UInt64?, c: UInt64?
                for x in try p.children(e.content) {
                    if x.id == CueID.cueTrack { s = p.uint(x) }
                    if x.id == CueID.cueClusterPosition { c = p.uint(x) }
                }
                if s == track, let c { cluster = seg.start &+ c }
            }
            if let time, let cluster, cluster < seg.end { r.append(MatroskaMarker(time: time, cluster: cluster)) }
        }
        r.sort { $0.time < $1.time }
        var withoutDuplicates: [MatroskaMarker] = []
        for m in r where withoutDuplicates.last?.time != m.time { withoutDuplicates.append(m) }
        return withoutDuplicates
    }

    /// Blocks of tracks `tracks` from the clusters that start in `fromPoint..<to`, in file order.
    /// Clusters without a size (live recordings) are not read.
    public static func blocks(_ source: any RangeReader, fromPoint: UInt64, to: UInt64, tracks: Set<UInt64>) async throws -> [MatroskaBlock] {
        var r: [MatroskaBlock] = []
        try await blocks(source, fromPoint: fromPoint, to: to, tracks: tracks) { r.append($0); return true }
        return r
    }

    /// Like above, but one block at a time (without holding all of them); `perBlock` returns `false`
    /// when it needs no more.
    public static func blocks(_ source: any RangeReader, fromPoint: UInt64, to: UInt64, tracks: Set<UInt64>,
                               perBlock: (MatroskaBlock) async throws -> Bool) async throws {
        let l = Cache(source, blockSize: 1 << 20, atMostBlocks: 8)
        var pos = fromPoint
        while pos < min(to, l.size), let h = try await headerLine(l, pos) {
            guard h.size != EBML.unknown else { throw MatroskaError.broken("cluster without size at byte \(pos)") }
            let end = min(l.size, pos + UInt64(h.header) + h.size)
            if h.id == ID.cluster {
                var time: Int64 = 0
                var i = pos + UInt64(h.header)
                while i < end, let e = try await headerLine(l, i) {
                    guard e.size != EBML.unknown else { break }
                    let content = i + UInt64(e.header)
                    switch e.id {
                    case CueID.timestamp:
                        time = Int64(truncatingIfNeeded: try await load(l, e, i, "Timestamp").uintWhole())
                    case CueID.simpleBlock:
                        let b = try await l.readInto(content..<min(end, content + e.size))
                        if let x = try block(b, cluster: time, key: nil, on: i), tracks.contains(x.track) {
                            guard try await perBlock(x) else { return }
                        }
                    case CueID.blockGroup:
                        let g = try await load(l, e, i, "BlockGroup")
                        var raw: [UInt8]?, duration: Int64?, reference = false
                        for k in try g.children() {
                            if k.id == CueID.block { raw = g.bytes(k) }
                            if k.id == CueID.blockDuration { duration = Int64(truncatingIfNeeded: g.uint(k)) }
                            if k.id == CueID.referenceBlock { reference = true }
                        }
                        if let raw, var x = try block(raw, cluster: time, key: !reference, on: i), tracks.contains(x.track) {
                            x.duration = duration
                            guard try await perBlock(x) else { return }
                        }
                    default: break
                    }
                    i = content + e.size
                }
            }
            pos = end
        }
    }

    /// SimpleBlock or Block: track number, offset (Int16), flags, then the frames (lacing).
    /// `key` nil: taken from the SimpleBlock's flag.
    static func block(_ b: [UInt8], cluster: Int64, key: Bool?, on: UInt64) throws -> MatroskaBlock? {
        guard let (track, sl) = EBML.size(b, 0), b.count >= sl + 3 else { throw MatroskaError.broken("block at byte \(on)") }
        let offset = Int16(bitPattern: UInt16(b[sl]) << 8 | UInt16(b[sl + 1]))
        let flags = b[sl + 2]
        var i = sl + 3
        let payload: [[UInt8]]
        switch (flags >> 1) & 3 {
        case 0:
            payload = [Array(b[i...])]
        default:
            guard i < b.count else { throw MatroskaError.broken("lacing at byte \(on)") }
            let count = Int(b[i]) + 1
            i += 1
            var sizes: [Int] = []
            switch (flags >> 1) & 3 {
            case 1:   // Xiph
                for _ in 0..<(count - 1) {
                    var g = 0
                    while true {
                        guard i < b.count else { throw MatroskaError.broken("Xiph lacing at byte \(on)") }
                        g += Int(b[i]); i += 1
                        if b[i - 1] != 255 { break }
                    }
                    sizes.append(g)
                }
            case 3:   // EBML: first size as vint, then signed differences
                guard let (first, el) = EBML.size(b, i) else { throw MatroskaError.broken("EBML lacing at byte \(on)") }
                i += el
                // sizes at most as large as the block (corrupted lengths, unknown size 0xFF..)
                guard first <= UInt64(b.count) else { throw MatroskaError.broken("EBML lacing at byte \(on)") }
                var g = Int(first)
                sizes.append(g)
                for _ in 1..<max(1, count - 1) where count > 2 {
                    guard let (raw, dl) = EBML.size(b, i), dl <= 8, raw <= UInt64(Int64.max) else { throw MatroskaError.broken("EBML lacing at byte \(on)") }
                    i += dl
                    let bias = (Int64(1) << (7 * dl - 1)) - 1
                    let d = Int64(raw) - bias
                    guard abs(d) <= Int64(b.count) else { throw MatroskaError.broken("EBML lacing at byte \(on)") }
                    g += Int(d)
                    sizes.append(g)
                }
            default:  // fixed: equal sizes
                let rest = b.count - i
                guard rest % count == 0 else { throw MatroskaError.broken("fixed lacing at byte \(on)") }
                sizes = Array(repeating: rest / count, count: count - 1)
            }
            let sum = sizes.reduce(0, +)
            guard sum >= 0, i + sum <= b.count, sizes.allSatisfy({ $0 >= 0 }) else { throw MatroskaError.broken("lacing at byte \(on)") }
            var parts: [[UInt8]] = []
            for g in sizes { parts.append(Array(b[i..<(i + g)])); i += g }
            parts.append(Array(b[i...]))
            payload = parts
        }
        return MatroskaBlock(track: track, time: cluster &+ Int64(offset), key: key ?? (flags & 0x80 != 0),
                             images: payload, duration: nil, position: on)
    }
}

extension EBMLBuffer {
    /// Whole buffer as an unsigned integer (content of a separately loaded element).
    func uintWhole() -> UInt64 {
        var v: UInt64 = 0
        for x in b.prefix(8) { v = v << 8 | UInt64(x) }
        return v
    }
}
