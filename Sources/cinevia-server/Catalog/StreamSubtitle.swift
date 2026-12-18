/// Bitmap subtitles from program and transport streams (server session 27, job 21 item 2): VobSub from
/// DVD titles and loose VOBs (PES 0xBD, substream 0x20...0x3F), PGS from Blu-ray playlists and M2TS
/// (PID 0x1200...). The subtitles are scattered across the whole stream; the parser therefore gets it in
/// pieces, keeps only started packets and emits finished SPUs or display sets with their PTS.
///
/// Time base like the chapters: every section (DVD cell, Blu-ray PlayItem, whole file) starts at
/// `startNs`; its PTS count from `origin` (Blu-ray: IN of the playlist) or, if that is missing, from the first
/// time anchor in the section (DVD: `vobu_s_ptm` of the first NAV packet, otherwise the first video PTS).
enum StreamSubtitle {
    struct Segment: Sendable, Equatable {
        /// Position in the stream
        var from: UInt64, to: UInt64
        /// Start in ns from the start of the title
        var startNs: Int64
        /// PTS (90 kHz) at `startNs`; nil: first anchor in the section
        var origin: Int64? = nil
        /// Blu-ray: only PTS in `one..<off` (90 kHz); later empty display sets end at the end of the section
        var one: Int64? = nil, off: Int64? = nil
    }

    enum Kind: Sendable, Equatable { case ps, ts(packet: Int, start: Int) }

    /// A finished SPU or display set.
    struct Discovery: Sendable, Equatable {
        var track: Int
        var pts: Int64
        var section: Int
        var data: [UInt8]
    }

    static let ptsMask: Int64 = (1 << 33) - 1

    /// Parser limits (server session 28): a PES without a length collects at most 1 MB, a
    /// display set without END at most 8 MB (a full-frame object in 1080p is under 3 MB). Beyond that
    /// the started data is dropped instead of growing over a whole film.
    static let atMostPES = 1 << 20, atMostRecord = 8 << 20

    /// `b - a` in 90 kHz across the overflow of the 33-bit PTS.
    static func distance(_ a: Int64, _ b: Int64) -> Int64 {
        let d = (b - a) & ptsMask
        return d >= 1 << 32 ? d - (1 << 33) : d
    }

    static func be16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }

    /// 33-bit PTS from five bytes at `i` (with marker bits).
    static func pts(_ b: [UInt8], _ i: Int) -> Int64? {
        guard i + 5 <= b.count, b[i] & 1 == 1, b[i + 2] & 1 == 1, b[i + 4] & 1 == 1 else { return nil }
        return Int64(b[i] >> 1 & 7) << 30 | Int64(b[i + 1]) << 22 | Int64(b[i + 2] >> 1) << 15 | Int64(b[i + 3]) << 7 | Int64(b[i + 4] >> 1)
    }

    /// PTS from an MPEG-2 PES header (`d[i]` is the start `00 00 01`), if present.
    static func pesPTS(_ d: [UInt8], _ i: Int, _ end: Int) -> Int64? {
        guard i + 14 <= end, d[i + 6] & 0xC0 == 0x80, d[i + 7] & 0x80 != 0 else { return nil }
        return StreamSubtitle.pts(d, i + 9)
    }

    struct Parser {
        let kind: Kind
        /// PS: substreams 0x20...0x3F; TS: PIDs
        let tracks: Set<Int>
        let sections: [Segment]
        /// First anchor per section (NAV before video)
        private(set) var anchor: [Int64?]
        private var navAnchor: [Bool]
        private var current = 0
        private var rest: [UInt8] = []
        private var restFrom: UInt64 = 0
        private var spu: [Int: (pts: Int64, section: Int, size: Int, data: [UInt8])] = [:]
        private var pes: [Int: [UInt8]] = [:]
        private var record: [Int: (pts: Int64, section: Int, data: [UInt8])] = [:]
        private var videoPID: Int?

        init(kind: Kind, tracks: Set<Int>, sections: [Segment]) {
            self.kind = kind
            self.tracks = tracks
            self.sections = sections
            anchor = sections.map(\.origin)
            navAnchor = sections.map { $0.origin != nil }
        }

        /// Index of the section at `pos` (positions come in ascending order); nil between or after the sections.
        private mutating func section(_ pos: UInt64) -> Int? {
            while current < sections.count, pos >= sections[current].to { current += 1 }
            guard current < sections.count, pos >= sections[current].from else { return nil }
            return current
        }

        private mutating func setAnchor(_ a: Int, _ pts: Int64, nav: Bool) {
            if nav, !navAnchor[a] { anchor[a] = pts; navAnchor[a] = true }
            else if anchor[a] == nil { anchor[a] = pts }
        }

        /// `b` starts at stream byte `fromPoint` and continues the last piece.
        mutating func fodder(_ b: [UInt8], fromPoint: UInt64) -> [Discovery] {
            let d: [UInt8]
            let base: UInt64
            if rest.isEmpty { d = b; base = fromPoint } else { d = rest + b; base = restFrom }
            var r: [Discovery] = []
            let next: Int
            switch kind {
            case .ps: next = ps(d, base, &r)
            case let .ts(packet, start): next = ts(d, base, packet: packet, start: start, &r)
            }
            rest = next < d.count ? Array(d[next...]) : []
            restFrom = base + UInt64(next)
            return r
        }

        /// Bytes the parser holds between two pieces (tests of the limits).
        var buffered: Int {
            rest.count + spu.values.reduce(0) { $0 + $1.data.count } + pes.values.reduce(0) { $0 + $1.count }
                + record.values.reduce(0) { $0 + $1.data.count }
        }

        /// At the end: display sets without END are dropped, half SPUs too.
        mutating func end() -> [Discovery] {
            var r: [Discovery] = []
            for pid in pes.keys.sorted() { if let d = pes.removeValue(forKey: pid) { pgsPES(pid, d, &r) } }
            return r
        }

        // MARK: Program stream

        private mutating func ps(_ d: [UInt8], _ base: UInt64, _ r: inout [Discovery]) -> Int {
            var i = 0
            let n = d.count
            while i + 4 <= n {
                guard d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 else { i += 1; continue }
                let id = d[i + 3]
                if id == 0xBA {
                    guard i + 14 <= n else { break }
                    i += d[i + 4] & 0xC0 == 0x40 ? 14 + Int(d[i + 13] & 7) : 12
                    continue
                }
                if id == 0xB9 { i += 4; continue }
                guard id > 0xB9 else { i += 1; continue }
                guard i + 6 <= n else { break }
                let length = 6 + be16(d, i + 4)
                guard i + length <= n else { break }
                if let a = section(base + UInt64(i)) { psPacket(d, i, i + length, id, a, &r) }
                i += length
            }
            return min(i, n)
        }

        private mutating func psPacket(_ d: [UInt8], _ i: Int, _ end: Int, _ id: UInt8, _ a: Int, _ r: inout [Discovery]) {
            switch id {
            case 0xBF:
                // NAV: PCI (substream 0) with vobu_s_ptm; ffmpeg leaves it empty (0), then the video counts
                guard i + 6 + 17 <= end, d[i + 6] == 0 else { return }
                let p = i + 7 + 12
                let pts = Int64(d[p]) << 24 | Int64(d[p + 1]) << 16 | Int64(d[p + 2]) << 8 | Int64(d[p + 3])
                if pts != 0 { setAnchor(a, pts, nav: true) }
            case 0xE0...0xEF:
                if let pts = pesPTS(d, i, end) { setAnchor(a, pts, nav: false) }
            case 0xBD:
                guard i + 9 <= end, d[i + 6] & 0xC0 == 0x80 else { return }
                let use = i + 9 + Int(d[i + 8])
                guard use < end else { return }
                let under = Int(d[use])
                guard tracks.contains(under) else { return }
                let part = Array(d[(use + 1)..<end])
                if let pts = pesPTS(d, i, end) {
                    // New SPU; an unfinished one before it is dropped. Under 4 bytes is not an SPU, it would
                    // never finish and would collect until the end of the stream
                    let size = part.count >= 2 ? StreamSubtitle.be16(part, 0) : 0
                    spu[under] = size >= 4 ? (pts, a, size, part) : nil
                } else if spu[under] != nil {
                    spu[under]!.data += part
                }
                if let s = spu[under], s.size >= 4, s.data.count >= s.size {
                    r.append(Discovery(track: under, pts: s.pts, section: s.section, data: Array(s.data.prefix(s.size))))
                    spu[under] = nil
                }
            default:
                break
            }
        }

        // MARK: Transport stream

        private mutating func ts(_ d: [UInt8], _ base: UInt64, packet: Int, start: Int, _ r: inout [Discovery]) -> Int {
            let o = packet == 192 ? 4 : 0
            // First piece: from the first packet; after that `base` is always at a packet start
            var i = base == 0 ? start : 0
            while i + packet <= d.count {
                defer { i += packet }
                let p = i + o
                guard d[p] == 0x47 else { continue }
                let pid = Int(d[p + 1] & 0x1F) << 8 | Int(d[p + 2])
                let start = d[p + 1] & 0x40 != 0
                let afc = d[p + 3] >> 4 & 3
                guard afc & 1 != 0 else { continue }
                let use = p + 4 + (afc & 2 != 0 ? 1 + Int(d[p + 4]) : 0)
                guard use < p + 188 else { continue }
                if tracks.contains(pid) {
                    if start, let old = pes.removeValue(forKey: pid) { pgsPES(pid, old, &r) }
                    guard start || pes[pid] != nil else { continue }
                    if start, let a = section(base + UInt64(i)) {
                        pes[pid] = Array(d[use..<(p + 188)])
                        recordSection[pid] = a
                    } else if !start {
                        pes[pid]! += d[use..<(p + 188)]
                        if pes[pid]!.count > StreamSubtitle.atMostPES { pes[pid] = nil; continue }
                    }
                    // With a length: finished right away
                    if let x = pes[pid], x.count >= 6, StreamSubtitle.be16(x, 4) > 0, x.count >= 6 + StreamSubtitle.be16(x, 4) {
                        pes[pid] = nil
                        pgsPES(pid, Array(x.prefix(6 + StreamSubtitle.be16(x, 4))), &r)
                    }
                } else if start, videoPID == nil || videoPID == pid, use + 14 <= p + 188,
                          d[use] == 0, d[use + 1] == 0, d[use + 2] == 1, (0xE0...0xEF).contains(d[use + 3]) {
                    videoPID = pid
                    if let a = section(base + UInt64(i)), let pts = pesPTS(d, use, p + 188) { setAnchor(a, pts, nav: false) }
                }
            }
            return min(i, d.count)
        }

        private var recordSection: [Int: Int] = [:]

        /// PES of a PGS track: segments (type, 16-bit length); PCS starts a display set, END closes it.
        private mutating func pgsPES(_ pid: Int, _ d: [UInt8], _ r: inout [Discovery]) {
            guard d.count >= 9, d[0] == 0, d[1] == 0, d[2] == 1, d[6] & 0xC0 == 0x80 else { return }
            let pts = d[7] & 0x80 != 0 && d.count >= 14 ? StreamSubtitle.pts(d, 9) : nil
            var i = 9 + Int(d[8])
            let a = recordSection[pid] ?? 0
            while i + 3 <= d.count {
                let type = d[i], length = StreamSubtitle.be16(d, i + 1)
                let end = min(d.count, i + 3 + length)
                let seg = d[i..<end]
                if type == 0x16 {
                    record[pid] = (pts ?? record[pid]?.pts ?? 0, a, Array(seg))
                } else if record[pid] != nil {
                    record[pid]!.data += seg
                    if record[pid]!.data.count > StreamSubtitle.atMostRecord { record[pid] = nil }
                }
                if type == 0x80, let s = record.removeValue(forKey: pid) {
                    r.append(Discovery(track: pid, pts: s.pts, section: s.section, data: s.data))
                }
                i = end
            }
        }
    }

    // MARK: Times

    /// An item with title time; nil if it lies outside its section.
    static func time(_ f: Discovery, _ sections: [Segment], anchor: [Int64?], fallback: Int64?) -> Int64? {
        let a = sections[f.section]
        guard let u = anchor[f.section] ?? fallback else { return nil }
        var d = distance(u, f.pts)
        if let one = a.one, distance(one, f.pts) < 0 { return nil }
        if let off = a.off, distance(off, f.pts) >= 0 {
            // After OUT only sets that clear the picture: they end the display at the end of the section
            guard PGSEmpty.isEmpty(f.data) else { return nil }
            d = distance(u, off)
        }
        return a.startNs + d * 100_000 / 9
    }
}

enum PGSEmpty {
    /// Display set whose PCS shows no objects (clears the picture).
    static func isEmpty(_ d: [UInt8]) -> Bool {
        guard d.count >= 3 + 11, d[0] == 0x16 else { return false }
        return d[3 + 10] == 0
    }
}
