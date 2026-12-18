/// All blocks of a track (subtitles), without reading the whole file where possible.
///
/// mkvmerge and ffmpeg write a cue with `CueRelativePosition` for every subtitle block; then
/// the core reads exactly those blocks (per block one header line of the cluster and the block). Without such
/// cues it walks over all clusters, reading only header lines and the first bytes of each block.
extension Matroska {
    enum CueID2 {
        static let cueRelativePosition: UInt32 = 0xF0, cueDuration: UInt32 = 0xB2
        static let crc32: UInt32 = 0xBF, void: UInt32 = 0xEC
    }

    struct CuePlace { var time: Int64; var cluster: UInt64; var relative: UInt64? }

    /// All cue entries of the track, unsorted, with relative position if given.
    static func cuePlaces(_ l: any RangeReader, track: UInt64) async throws -> [CuePlace] {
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
        var r: [CuePlace] = []
        for point in try p.children() where point.id == CueID.cuePoint {
            var time: Int64?
            var places: [(UInt64, UInt64?)] = []
            for e in try p.children(point.content) {
                if e.id == CueID.cueTime { time = Int64(truncatingIfNeeded: p.uint(e)) }
                guard e.id == CueID.cueTrackPositions else { continue }
                var s: UInt64?, c: UInt64?, rel: UInt64?
                for x in try p.children(e.content) {
                    if x.id == CueID.cueTrack { s = p.uint(x) }
                    if x.id == CueID.cueClusterPosition { c = p.uint(x) }
                    if x.id == CueID2.cueRelativePosition { rel = p.uint(x) }
                }
                if s == track, let c, seg.start &+ c < seg.end { places.append((seg.start &+ c, rel)) }
            }
            if let time { for (c, rel) in places { r.append(CuePlace(time: time, cluster: c, relative: rel)) } }
        }
        return r
    }

    /// All blocks of the track in time order.
    public static func trackBlocks(_ source: any RangeReader, track: UInt64) async throws -> [MatroskaBlock] {
        let l = Cache(source, blockSize: 16 * 1024, atMostBlocks: 64)
        let places = try await cuePlaces(l, track: track)
        if !places.isEmpty, places.allSatisfy({ $0.relative != nil }), let r = try await overCues(l, places, track: track) { return r }
        return try await run(l, track: track)
    }

    /// Blocks at the cues' relative positions; nil if a cue does not point to a block of the track.
    static func overCues(_ l: any RangeReader, _ places: [CuePlace], track: UInt64) async throws -> [MatroskaBlock]? {
        var clusterTime: [UInt64: (data: UInt64, time: Int64)] = [:]
        var watched = Set<UInt64>()
        var r: [MatroskaBlock] = []
        var sum = Sum()
        for o in places {
            guard let rel = o.relative else { return nil }
            if clusterTime[o.cluster] == nil {
                guard let h = try await headerLine(l, o.cluster), h.id == ID.cluster else { return nil }
                let data = o.cluster + UInt64(h.header)
                // ffmpeg writes a CRC-32 (0xBF) before the timestamp, others a Void (0xEC)
                var on = data
                var t = try await headerLine(l, on)
                var skipped = 0
                while let x = t, x.id == CueID2.crc32 || x.id == CueID2.void, x.size < 1 << 16, skipped < 4 {
                    on += UInt64(x.header) + x.size
                    skipped += 1
                    t = try await headerLine(l, on)
                }
                guard let t, t.id == CueID.timestamp else { return nil }
                let b = try await l.readInto(on + UInt64(t.header)..<on + UInt64(t.header) + min(t.size, 8))
                clusterTime[o.cluster] = (data, Int64(truncatingIfNeeded: EBMLBuffer(b: b).uintWhole()))
            }
            let (data, time) = clusterTime[o.cluster]!
            // CueRelativePosition is a 64-bit number from the file: without a check `data + rel` overflowed
            // (crash, fuzz finding server session 28)
            guard rel < l.size, data < l.size - rel else { return nil }
            let on = data + rel
            guard watched.insert(on).inserted else { continue }
            guard let e = try await headerLine(l, on), let x = try await element(l, e, on, cluster: time), x.track == track else { return nil }
            try sum.count(x)
            r.append(x)
        }
        return r.sorted { ($0.time, $0.position) < ($1.time, $1.position) }
    }

    /// Over all clusters: read header lines, read only the track's blocks in full.
    static func run(_ l: any RangeReader, track: UInt64) async throws -> [MatroskaBlock] {
        let seg = try await segment(l)
        var r: [MatroskaBlock] = []
        var sum = Sum()
        var pos = seg.start
        while pos < seg.end, let h = try await headerLine(l, pos) {
            guard h.size != EBML.unknown else { throw MatroskaError.broken("element without size at byte \(pos)") }
            let end = min(seg.end, pos + UInt64(h.header) + h.size)
            if h.id == ID.cluster {
                var time: Int64 = 0
                var i = pos + UInt64(h.header)
                while i < end, let e = try await headerLine(l, i) {
                    guard e.size != EBML.unknown else { break }
                    let content = i + UInt64(e.header)
                    switch e.id {
                    case CueID.timestamp:
                        let b = try await l.readInto(content..<content + min(e.size, 8))
                        time = Int64(truncatingIfNeeded: EBMLBuffer(b: b).uintWhole())
                    case CueID.simpleBlock:
                        let header = try await l.readInto(fromPoint: content, atMost: 8)
                        if let (s, _) = EBML.size(header, 0), s == track, let x = try await element(l, e, i, cluster: time) { try sum.count(x); r.append(x) }
                    case CueID.blockGroup:
                        // Block almost always comes first; its track decides whether the group is loaded
                        if let k = try await headerLine(l, content), k.id == CueID.block {
                            let header = try await l.readInto(fromPoint: content + UInt64(k.header), atMost: 8)
                            guard let (s, _) = EBML.size(header, 0), s == track else { break }
                        }
                        if let x = try await element(l, e, i, cluster: time), x.track == track { try sum.count(x); r.append(x) }
                    default: break
                    }
                    i = content + e.size
                }
            }
            pos = end
        }
        return r.sorted { ($0.time, $0.position) < ($1.time, $1.position) }
    }

    /// Counts blocks and bytes of a track against `atMostTrack` and `atMostBlocks`: cues can point to
    /// overlapping places, a block can be read as often as there are cues.
    struct Sum {
        var bytes: UInt64 = 0, blocks = 0
        mutating func count(_ x: MatroskaBlock) throws {
            bytes += x.images.reduce(UInt64(0)) { $0 + UInt64($1.count) }
            blocks += 1
            guard bytes <= atMostTrack else { throw MatroskaError.tooLarge("track", bytes) }
            guard blocks <= atMostBlocks else { throw MatroskaError.tooLarge("blocks of the track", UInt64(blocks)) }
        }
    }

    /// SimpleBlock or BlockGroup at `on` as a block (with BlockDuration).
    static func element(_ l: any RangeReader, _ e: HeaderLine, _ on: UInt64, cluster time: Int64) async throws -> MatroskaBlock? {
        let content = on + UInt64(e.header)
        switch e.id {
        case CueID.simpleBlock:
            guard e.size <= atMostElement else { throw MatroskaError.tooLarge("SimpleBlock", e.size) }
            return try block(try await l.readInto(content..<content + e.size), cluster: time, key: nil, on: on)
        case CueID.blockGroup:
            let g = try await load(l, e, on, "BlockGroup")
            var raw: [UInt8]?, duration: Int64?, reference = false
            for k in try g.children() {
                if k.id == CueID.block { raw = g.bytes(k) }
                if k.id == CueID.blockDuration { duration = Int64(truncatingIfNeeded: g.uint(k)) }
                if k.id == CueID.referenceBlock { reference = true }
            }
            guard let raw, var x = try block(raw, cluster: time, key: !reference, on: on) else { return nil }
            x.duration = duration
            return x
        default:
            return nil
        }
    }
}
