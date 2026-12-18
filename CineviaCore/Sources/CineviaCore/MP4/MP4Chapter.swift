/// Chapters of an MP4/MOV with times and names: from the chapter track (QuickTime `chap` reference, a
/// text track, one chapter per sample with 16-bit length and text) or, without it, from Nero `moov/udta/chpl`.
/// Reads `moov` and one sample per chapter from `mdat`.
extension MP4 {
    public static func chapters(_ q: any RangeReader) async throws -> [Chapter] {
        let moov = try await moovContent(q)
        var tracks: [UInt32: SampleTable] = [:]
        var references: [UInt32] = []
        var nero: [Chapter] = []
        for (type, content) in try children(moov) {
            switch type {
            case "trak":
                let (id, refs, t) = try sampleTable(content)
                tracks[id] = t
                references += refs
            case "udta":
                for (t2, i2) in try children(content) where t2 == "chpl" { nero = chpl(i2) }
            default: break
            }
        }
        guard let id = references.first, let t = tracks[id], t.timeScale > 0, !t.sizes.isEmpty else { return nero }
        var r: [Chapter] = []
        let situations = t.situations()
        var time: UInt64 = 0
        let durations = t.durations()
        for (i, situation) in situations.enumerated() {
            let size = UInt64(t.sizes[i])
            var title: String?
            if size >= 2, situation <= q.size, size <= q.size - situation {
                let b = try await q.readInto(situation..<situation + min(size, 4096))
                let n = Int(be16(b, 0))
                if n > 0, 2 + n <= b.count { title = text(Array(b[2..<(2 + n)])) }
            }
            // corrupted durations: clamp a product above 2^64 to the end instead of crashing (FuzzTests)
            let ns = time.multipliedReportingOverflow(by: 1_000_000_000)
            let start = ns.overflow ? Nanoseconds.max : Nanoseconds(clamping: ns.partialValue / UInt64(t.timeScale))
            r.append(Chapter(uid: UInt64(i + 1), start: start, title: title))
            time += i < durations.count ? durations[i] : 0
        }
        return r
    }

    /// `moov` without header.
    static func moovContent(_ q: any RangeReader) async throws -> ArraySlice<UInt8> {
        var pos: UInt64 = 0
        while pos + 8 <= q.size {
            let h = try await q.readInto(fromPoint: pos, atMost: 16)
            guard h.count >= 8 else { break }
            var size = UInt64(be32(h, 0))
            var header: UInt64 = 8
            if size == 1, h.count >= 16 { size = be64(h, 8); header = 16 } else if size == 0 { size = q.size - pos }
            guard size >= header else { throw MP4Error.broken("box at \(pos)") }
            if String(decoding: h[4..<8], as: UTF8.self) == "moov" {
                guard size - header <= atMostMoov, size <= q.size - pos else { throw MP4Error.broken("moov too large") }
                return try await q.readInto((pos + header)..<(pos + size))[...]
            }
            guard size <= q.size - pos else { break }
            pos += size
        }
        throw MP4Error.withoutMoov
    }

    struct SampleTable {
        var timeScale: UInt32 = 0
        var stts: [(count: UInt32, duration: UInt32)] = []
        var sizes: [UInt32] = []
        var stsc: [(firstBlock: UInt32, samples: UInt32)] = []
        var blocks: [UInt64] = []

        /// At most this many samples (chapter tracks have few; corrupted counts must not run on forever).
        static let atMostSamples = 100_000

        func durations() -> [UInt64] {
            var r: [UInt64] = []
            for e in stts {
                let n = min(Int(e.count), Self.atMostSamples - r.count)
                guard n > 0 else { break }
                r += repeatElement(UInt64(e.duration), count: n)
            }
            return r
        }

        /// Position of each sample in the file, from stsc, stco/co64 and stsz.
        func situations() -> [UInt64] {
            var r: [UInt64] = []
            var probe = 0
            for (b, start) in blocks.enumerated() {
                let nr = UInt32(b + 1)
                guard let e = stsc.last(where: { $0.firstBlock <= nr }) else { break }
                var pos = start
                guard probe < sizes.count else { break }
                for _ in 0..<min(Int(e.samples), sizes.count - probe) {
                    r.append(pos)
                    pos += UInt64(sizes[probe])
                    probe += 1
                }
            }
            return r
        }
    }

    /// track_ID, `chap` references and sample table of a `trak`.
    static func sampleTable(_ t: ArraySlice<UInt8>) throws -> (UInt32, [UInt32], SampleTable) {
        var id: UInt32 = 0
        var refs: [UInt32] = []
        var p = SampleTable()
        for (type, content) in try children(t) {
            switch type {
            case "tkhd":
                guard let v = content.first else { continue }
                let fromPoint = content.startIndex + (v == 1 ? 20 : 12)
                if fromPoint + 4 <= content.endIndex { id = be32(content, fromPoint) }
            case "tref":
                for (kind, ids) in try children(content) where kind == "chap" {
                    var i = ids.startIndex
                    while i + 4 <= ids.endIndex { refs.append(be32(ids, i)); i += 4 }
                }
            case "mdia":
                for (t2, i2) in try children(content) {
                    if t2 == "mdhd", let v = i2.first {
                        let o = i2.startIndex + (v == 1 ? 20 : 12)
                        if o + 4 <= i2.endIndex { p.timeScale = be32(i2, o) }
                    }
                    guard t2 == "minf" else { continue }
                    for (t3, i3) in try children(i2) where t3 == "stbl" {
                        for (t4, b) in try children(i3) {
                            let s = b.startIndex
                            // count from the file at most as large as the number of entries that fit in the box
                            // (otherwise up to 2^32 rounds without a hit; FuzzTests, server session 14)
                            let n = b.count >= 8 ? Int(be32(b, s + 4)) : 0
                            func matches(_ header: Int, _ width: Int) -> Int { min(n, max(0, (b.count - header) / width)) }
                            switch t4 {
                            case "stts":
                                for k in 0..<matches(8, 8) where s + 16 + 8 * k <= b.endIndex { p.stts.append((be32(b, s + 8 + 8 * k), be32(b, s + 12 + 8 * k))) }
                            case "stsz" where b.count >= 12:
                                let fixed = be32(b, s + 4), count = Int(be32(b, s + 8))
                                p.sizes = fixed != 0 ? Array(repeating: fixed, count: min(count, 100_000))
                                    : (0..<min(count, max(0, (b.count - 12) / 4))).compactMap { k in s + 16 + 4 * k <= b.endIndex ? be32(b, s + 12 + 4 * k) : nil }
                            case "stsc":
                                for k in 0..<matches(8, 12) where s + 20 + 12 * k <= b.endIndex { p.stsc.append((be32(b, s + 8 + 12 * k), be32(b, s + 12 + 12 * k))) }
                            case "stco":
                                for k in 0..<matches(8, 4) where s + 12 + 4 * k <= b.endIndex { p.blocks.append(UInt64(be32(b, s + 8 + 4 * k))) }
                            case "co64":
                                for k in 0..<matches(8, 8) where s + 16 + 8 * k <= b.endIndex { p.blocks.append(be64(b, s + 8 + 8 * k)) }
                            default: break
                            }
                        }
                    }
                }
            default: break
            }
        }
        return (id, refs, p)
    }

    /// Nero chapters: version, flags, for version 1 four reserved bytes, count, then per chapter
    /// start (64 bits, 100 ns), length and title.
    static func chpl(_ b: ArraySlice<UInt8>) -> [Chapter] {
        guard let v = b.first else { return [] }
        var i = b.startIndex + 4 + (v == 1 ? 4 : 0)
        guard i < b.endIndex else { return [] }
        let n = Int(b[i]); i += 1
        var r: [Chapter] = []
        for k in 0..<n {
            guard i + 9 <= b.endIndex else { break }
            let start = be64(b, i), l = Int(b[i + 8])
            i += 9
            guard i + l <= b.endIndex else { break }
            // 100 ns units: a corrupted start above Int64 / 100 would overflow (FuzzTests)
            guard start <= UInt64(Int64.max / 100) else { i += l; continue }
            r.append(Chapter(uid: UInt64(k + 1), start: Nanoseconds(start * 100), title: text(Array(b[i..<(i + l)]))))
            i += l
        }
        return r
    }

    /// UTF-8; with BOM FEFF, UTF-16 BE.
    static func text(_ b: [UInt8]) -> String {
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF {
            let units = stride(from: 2, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }
            return String(decoding: units, as: UTF16.self)
        }
        return String(decoding: b, as: UTF8.self)
    }
}
@inline(__always) private func be16<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt16 where C.Element == UInt8, C.Index == Int {
    guard i >= b.startIndex, i + 2 <= b.endIndex else { return 0 }
    return UInt16(b[i]) << 8 | UInt16(b[i + 1])
}

@inline(__always) private func be32<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt32 where C.Element == UInt8, C.Index == Int {
    UInt32(be16(b, i)) << 16 | UInt32(be16(b, i + 2))
}

@inline(__always) private func be64<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt64 where C.Element == UInt8, C.Index == Int {
    UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4))
}
