/// Finds places of a movie that could not be read from the disc.
///
/// A ripper that cannot read (or decrypt) a sector keeps its place in the image: zeros or garbage instead of stream
/// packets. Three formats, three checks, none of them decodes a picture:
///
/// - Blu-ray clip (M2TS): every 192-byte source packet has the sync byte 0x47 at offset 4.
/// - DVD (MPEG program stream): every 2048-byte sector starts with a pack header.
/// - Matroska: the element structure is intact, H.264/HEVC frames consist of whole NAL units, and the video track has
///   no hole in its timestamps (a remux drops what it could not read).
///
/// Not found: bit errors inside a packet whose frame is intact.
public enum StreamIntegrity {
    /// A stretch of the movie with missing data, in seconds of playback time.
    public struct Damage: Sendable, Equatable {
        public var from: Double
        public var to: Double
        /// Bytes that are not a stream; 0 for a hole in the timestamps.
        public var bytes: UInt64
        public init(from: Double, to: Double, bytes: UInt64) { self.from = from; self.to = to; self.bytes = bytes }
    }

    public struct Report: Sendable, Equatable {
        public var bytes: UInt64 = 0
        public var damage: [Damage] = []
        public var lost: UInt64 { damage.reduce(0) { $0 + $1.bytes } }
        public init(bytes: UInt64 = 0, damage: [Damage] = []) { self.bytes = bytes; self.damage = damage }
    }

    /// Stretches closer together than this count as one.
    static let mergeSeconds = 10.0
    /// At most this many stretches; beyond that the closest ones are joined.
    static let atMost = 50
    /// A video track without a frame for longer than this has a hole.
    static let holeSeconds = 1.0

    /// DVD cells shorter than this do not count: discs with copy protection carry decoy cells of about a second whose
    /// sectors are unreadable on purpose and which the cell commands skip. Reading the disc again changes nothing there.
    static let decoySeconds = 3.0

    /// Called after every piece with the bytes read since the last call; throws to cancel.
    public typealias Step = @Sendable (Int) async throws -> Void

    /// The assembled stream of a Blu-ray playlist or DVD title.
    public static func check(_ stream: TitleStream, _ discImage: any RangeReader, step: Step) async throws -> Report {
        let l = stream.reader(discImage)
        var found = Collector()
        var start = 0.0
        for p in stream.parts {
            let end = min(l.size, p.from + p.length)
            switch stream.kind {
            case .m2ts:
                var c = PacketCheck(start: start, duration: p.duration, origin: Int64(p.inTime) * 2)
                try await pieces(l, p.from..<max(p.from, end), unit: 192, step: step) { b in c.feed(b, &found) }
                c.finish(&found)
            case .mpegPs:
                var c = SectorCheck(start: start, duration: p.duration, sectors: Int(p.length / 2048))
                var cell = found
                try await pieces(l, p.from..<max(p.from, end), unit: 2048, step: step) { b in c.feed(b, &cell) }
                c.finish(&cell)
                if p.duration >= decoySeconds || stream.parts.count == 1 { found = cell }
            }
            start += p.duration
        }
        return Report(bytes: l.size, damage: found.result)
    }

    /// A single M2TS file. `duration` in seconds, as far as known.
    public static func m2ts(_ l: any RangeReader, duration: Double, step: Step) async throws -> Report {
        var found = Collector()
        var c = PacketCheck(start: 0, duration: duration, origin: nil)
        try await pieces(l, 0..<l.size, unit: 192, step: step) { b in c.feed(b, &found) }
        c.finish(&found)
        return Report(bytes: l.size, damage: found.result)
    }

    /// Reads `range` in order, about 1 MiB at a time, in whole units (a rest at the end is not checked).
    private static func pieces(_ l: any RangeReader, _ range: Range<UInt64>, unit: UInt64, step: Step, _ work: ([UInt8]) -> Void) async throws {
        let end = range.lowerBound + UInt64(range.count) / unit * unit
        let piece = (1 << 20) / unit * unit
        var pos = range.lowerBound
        while pos < end {
            let to = min(end, pos + piece)
            work(try await l.readInto(pos..<to))
            try await step(Int(to - pos))
            pos = to
        }
    }

    // MARK: Collecting

    struct Collector {
        private(set) var result: [Damage] = []

        mutating func add(_ from: Double, _ to: Double, _ bytes: UInt64) {
            let to = max(from, to)
            if let l = result.last, from - l.to <= mergeSeconds, from >= l.from {
                result[result.count - 1].to = max(l.to, to)
                result[result.count - 1].bytes += bytes
                return
            }
            result.append(Damage(from: from, to: to, bytes: bytes))
            guard result.count > atMost else { return }
            var k = 1
            for i in 1..<result.count where result[i].from - result[i - 1].to < result[k].from - result[k - 1].to { k = i }
            result[k - 1].to = max(result[k - 1].to, result[k].to)
            result[k - 1].bytes += result[k].bytes
            result.remove(at: k)
        }
    }

    // MARK: M2TS

    struct PacketCheck {
        let start: Double
        let duration: Double
        /// Clip time (90 kHz) that corresponds to `start`; nil: the first clock reference.
        var origin: Int64?
        private var clockPID: Int?
        /// Playback time of the last clock reference.
        private var last: Double
        private var good = 0
        private var lost: UInt64 = 0
        private var lostFrom = 0.0

        init(start: Double, duration: Double, origin: Int64?) {
            self.start = start; self.duration = duration; self.origin = origin; last = start
        }

        mutating func feed(_ data: [UInt8], _ found: inout Collector) {
            data.withUnsafeBufferPointer { b in
                var i = 0
                while i + 192 <= b.count {
                    defer { i += 192 }
                    guard b[i + 4] == 0x47 else {
                        if lost == 0 { lostFrom = last }
                        lost += 192
                        good = 0
                        continue
                    }
                    good += 1
                    // Program clock reference: adaptation field with the PCR flag
                    guard b[i + 7] & 0x20 != 0, b[i + 8] >= 7, b[i + 9] & 0x10 != 0 else { continue }
                    let pid = Int(b[i + 5] & 0x1F) << 8 | Int(b[i + 6])
                    if clockPID == nil {
                        // A stray 0x47 in garbage must not decide which track carries the clock
                        guard good >= 32 || (lost == 0 && good > 0) else { continue }
                        clockPID = pid
                    }
                    guard pid == clockPID else { continue }
                    let clock = Int64(b[i + 10]) << 25 | Int64(b[i + 11]) << 17 | Int64(b[i + 12]) << 9 | Int64(b[i + 13]) << 1 | Int64(b[i + 14]) >> 7
                    if origin == nil { origin = clock }
                    let t = Double(clock - origin!) / 90_000
                    let time = start + max(0, duration > 0 ? min(t, duration) : t)
                    if lost > 0 {
                        found.add(lostFrom, time, lost)
                        lost = 0
                    }
                    last = time
                }
            }
        }

        mutating func finish(_ found: inout Collector) {
            if lost > 0 { found.add(lostFrom, max(lostFrom, start + duration), lost) }
            lost = 0
        }
    }

    // MARK: DVD

    struct SectorCheck {
        let start: Double
        let duration: Double
        let sectors: Int
        private var sector = 0
        private var lostFrom: Int?

        init(start: Double, duration: Double, sectors: Int) { self.start = start; self.duration = duration; self.sectors = max(1, sectors) }

        /// The clock of a program stream starts over in every cell: the time comes from the position in the cell.
        private func time(_ s: Int) -> Double { start + duration * Double(s) / Double(sectors) }

        mutating func feed(_ data: [UInt8], _ found: inout Collector) {
            data.withUnsafeBufferPointer { b in
                var i = 0
                while i + 2048 <= b.count {
                    let pack = b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 && b[i + 3] == 0xBA
                    if !pack { if lostFrom == nil { lostFrom = sector } } else { close(&found) }
                    sector += 1
                    i += 2048
                }
            }
        }

        private mutating func close(_ found: inout Collector) {
            guard let f = lostFrom else { return }
            found.add(time(f), time(sector), UInt64(sector - f) * 2048)
            lostFrom = nil
        }

        mutating func finish(_ found: inout Collector) { close(&found) }
    }

    // MARK: Matroska

    /// Length of the NAL size field, or nil if the track's frames cannot be checked.
    static func nalSize(_ t: MatroskaTrack) -> Int? {
        guard t.compression == nil, let p = t.codecPrivate else { return nil }
        switch t.codecID {
        case "V_MPEG4/ISO/AVC": return p.count > 6 && p[0] == 1 ? Int(p[4] & 3) + 1 : nil
        case "V_MPEGH/ISO/HEVC": return p.count > 22 && p[0] == 1 ? Int(p[21] & 3) + 1 : nil
        default: return nil
        }
    }

    /// Does the frame consist of whole NAL units?
    static func wholeFrame(_ b: ArraySlice<UInt8>, nalSize n: Int) -> Bool {
        var i = b.startIndex
        while i < b.endIndex {
            guard i + n <= b.endIndex else { return false }
            var length = 0
            for k in 0..<n { length = length << 8 | Int(b[i + k]) }
            i += n
            guard length > 0, length <= b.endIndex - i else { return false }
            i += length
        }
        return !b.isEmpty
    }

    public static func matroska(_ source: any RangeReader, step: Step) async throws -> Report {
        let header = try await Matroska.header(source)
        let segment = try await Matroska.segment(source)
        let declared = try await declaredEnd(source)
        let truncated = declared > source.size
        let l = Cache(source, blockSize: 1 << 20, atMostBlocks: 4)
        let video = header.tracks.first { $0.kind == .video }
        let nal = video.flatMap(nalSize)
        let tick = Double(header.timestampScale) / 1e9
        let total = header.duration?.seconds ?? 0
        var found = Collector()
        var last: Double?
        var reported: UInt64 = 0
        var pos = segment.start
        var broken: UInt64 = 0
        var brokenFrom = 0.0

        func report(_ to: UInt64) async throws {
            guard to > reported, to - reported >= 1 << 20 || to >= segment.end else { return }
            try await step(Int(to - reported))
            reported = to
        }

        while pos < segment.end {
            // A cluster without a size (live recording) ends where the next one starts
            guard let h = try await element(l, pos), level1.contains(h.id), h.size != EBML.unknown || h.id == Matroska.ID.cluster,
                  h.size == EBML.unknown || truncated || h.size <= segment.end - min(segment.end, pos + UInt64(h.header)) else {
                // Not an element: go on at the next cluster
                let next = try await nextCluster(l, after: pos, end: segment.end, report)
                if broken == 0 { brokenFrom = last ?? 0 }
                broken += next - pos
                pos = next
                continue
            }
            let end = h.size == EBML.unknown ? segment.end : min(segment.end, pos + UInt64(h.header) + h.size)
            guard h.id == Matroska.ID.cluster else { pos = end; continue }
            var cluster: Int64 = 0
            var i = pos + UInt64(h.header)
            var next = end
            while i < end {
                let line = try await element(l, i)
                if h.size == EBML.unknown, let line, level1.contains(line.id), !inCluster.contains(line.id) { next = i; break }
                guard let e = line, e.size != EBML.unknown, inCluster.contains(e.id),
                      truncated || e.size <= end - min(end, i + UInt64(e.header)) else {
                    // The cluster's own length may be wrong as well: look for the next one from here
                    next = try await nextCluster(l, after: i, end: segment.end, report)
                    if broken == 0 { brokenFrom = last ?? 0 }
                    broken += next - i
                    break
                }
                let content = i + UInt64(e.header)
                let to = min(end, content + e.size)
                switch e.id {
                case Matroska.CueID.timestamp:
                    cluster = 0
                    for x in try await l.readInto(content..<min(to, content + 8)) { cluster = cluster << 8 | Int64(x) }
                case Matroska.CueID.simpleBlock, Matroska.CueID.blockGroup:
                    var from = content, until = to
                    if e.id == Matroska.CueID.blockGroup {
                        guard let k = try await element(l, content), k.id == Matroska.CueID.block, k.size != EBML.unknown else { break }
                        from = content + UInt64(k.header)
                        until = min(to, from + k.size)
                    }
                    let head = try await l.readInto(from..<min(until, from + 12))
                    guard let (track, n) = EBML.size(head, 0), head.count >= n + 3, track == video?.number else { break }
                    let time = Double(cluster + Int64(Int16(bitPattern: UInt16(head[n]) << 8 | UInt16(head[n + 1])))) * tick
                    if broken > 0 { found.add(brokenFrom, time, broken); broken = 0 }
                    // Frames are in decoding order: a hole is a jump beyond the latest time so far
                    if let l = last, time - l > holeSeconds { found.add(l, time, 0) }
                    last = max(last ?? time, time)
                    if let nal, head[n + 2] & 0x06 == 0 {
                        let b = try await l.readInto(from..<until)
                        if !wholeFrame(b[(n + 3)...], nalSize: nal) { found.add(time, time, UInt64(b.count)) }
                    }
                default: break
                }
                i = to
                try await report(i)
            }
            pos = next
            try await report(pos)
        }
        // The file ends before the segment does
        if truncated {
            if broken == 0 { brokenFrom = last ?? 0 }
            broken += declared - l.size
        }
        if broken > 0 { found.add(brokenFrom, max(brokenFrom, total), broken) }
        return Report(bytes: source.size, damage: found.result)
    }

    static let level1: Set<UInt32> = [Matroska.ID.cluster, Matroska.ID.seekHead, Matroska.ID.info, Matroska.ID.tracks, Matroska.ID.chapters,
                                      Matroska.CueID.cues, 0x1254C367 /* Tags */, 0x1941A469 /* Attachments */, 0xEC /* Void */, 0xBF /* CRC-32 */]
    /// Timestamp, SilentTracks, Position, PrevSize, SimpleBlock, BlockGroup, EncryptedBlock, Void, CRC-32
    static let inCluster: Set<UInt32> = [Matroska.CueID.timestamp, 0x5854, 0xA7, 0xAB, Matroska.CueID.simpleBlock, Matroska.CueID.blockGroup, 0xAF, 0xEC, 0xBF]

    /// nil when there is no element header at `pos`; read errors are thrown.
    private static func element(_ l: any RangeReader, _ pos: UInt64) async throws -> Matroska.HeaderLine? {
        do { return try await Matroska.headerLine(l, pos) } catch is MatroskaError { return nil }
    }

    /// Where the segment should end according to its header; 0 without a length.
    private static func declaredEnd(_ l: any RangeReader) async throws -> UInt64 {
        var pos: UInt64 = 0
        while let h = try await element(l, pos), h.size != EBML.unknown, h.size < 1 << 60 {
            pos += UInt64(h.header) + h.size
            if h.id == Matroska.ID.segment { return pos }
        }
        return 0
    }

    private static func nextCluster(_ l: any RangeReader, after: UInt64, end: UInt64, _ report: (UInt64) async throws -> Void) async throws -> UInt64 {
        var pos = after + 1
        while pos + 4 <= end {
            let b = try await l.readInto(pos..<min(end, pos + (1 << 20) + 3))
            if b.count >= 4 {
                for i in 0...(b.count - 4) where b[i] == 0x1F && b[i + 1] == 0x43 && b[i + 2] == 0xB6 && b[i + 3] == 0x75 { return pos + UInt64(i) }
            }
            pos += UInt64(max(1, b.count - 3))
            try await report(pos)
        }
        return end
    }
}
