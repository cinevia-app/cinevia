/// Inflate (RFC 1950/1951) without zlib (server session 26): mkvmerge stores VobSub tracks
/// zlib-compressed, each SPU packet its own zlib stream. Stored, fixed and dynamic blocks;
/// `limit` protects against bombs (an SPU packet has at most 64 KB).
enum Inflate {
    enum Problem: Error { case broken, tooLarge }

    /// zlib stream (with header) or, if the header does not match, raw deflate stream.
    static func zlib(_ d: [UInt8], limit: Int = 1 << 20) throws -> [UInt8] {
        if d.count >= 2, d[0] & 0x0F == 8, (UInt16(d[0]) << 8 | UInt16(d[1])) % 31 == 0 {
            return try raw(Array(d.dropFirst(2)), limit: limit)
        }
        return try raw(d, limit: limit)
    }

    private struct Reader {
        let d: [UInt8]
        var pos = 0
        var buffer: UInt32 = 0
        var count: UInt32 = 0
        mutating func bits(_ n: UInt32) throws -> UInt32 {
            while count < n {
                guard pos < d.count else { throw Problem.broken }
                buffer |= UInt32(d[pos]) << count
                pos += 1
                count += 8
            }
            let v = buffer & ((1 << n) - 1)
            buffer >>= n
            count -= n
            return v
        }
        mutating func byteLimit() { buffer = 0; count = 0 }
    }

    /// Canonical Huffman tree from code lengths (count per length, symbols sorted by code).
    private struct Tree {
        var number = [Int](repeating: 0, count: 16)
        var symbols: [Int] = []
        init(_ lengths: [Int]) throws {
            for l in lengths { number[l] += 1 }
            number[0] = 0
            var offset = [Int](repeating: 0, count: 16)
            for i in 1..<16 { offset[i] = offset[i - 1] + number[i - 1] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (s, l) in lengths.enumerated() where l > 0 {
                symbols[offset[l]] = s
                offset[l] += 1
            }
        }
        func readInto(_ r: inout Reader) throws -> Int {
            var code = 0, earliest = 0, index = 0
            for l in 1..<16 {
                code |= Int(try r.bits(1))
                let n = number[l]
                if code - n < earliest { return symbols[index + code - earliest] }
                index += n
                earliest += n
                earliest <<= 1
                code <<= 1
            }
            throw Problem.broken
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra: [UInt32] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073,
                                       4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra: [UInt32] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    static func raw(_ d: [UInt8], limit: Int = 1 << 20) throws -> [UInt8] {
        var r = Reader(d: d)
        var out: [UInt8] = []
        var last = false
        let fixedL = try Tree((0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 })
        let fixedA = try Tree([Int](repeating: 5, count: 30))
        while !last {
            last = try r.bits(1) == 1
            switch try r.bits(2) {
            case 0:
                r.byteLimit()
                guard r.pos + 4 <= d.count else { throw Problem.broken }
                let n = Int(d[r.pos]) | Int(d[r.pos + 1]) << 8
                r.pos += 4
                guard r.pos + n <= d.count else { throw Problem.broken }
                guard out.count + n <= limit else { throw Problem.tooLarge }
                out += d[r.pos..<r.pos + n]
                r.pos += n
            case 1: try block(&r, &out, fixedL, fixedA, limit)
            case 2:
                let hlit = Int(try r.bits(5)) + 257, hdist = Int(try r.bits(5)) + 1, hclen = Int(try r.bits(4)) + 4
                var cl = [Int](repeating: 0, count: 19)
                for i in 0..<hclen { cl[order[i]] = Int(try r.bits(3)) }
                let cb = try Tree(cl)
                var lengths: [Int] = []
                while lengths.count < hlit + hdist {
                    let s = try cb.readInto(&r)
                    switch s {
                    case 0...15: lengths.append(s)
                    case 16:
                        guard let v = lengths.last else { throw Problem.broken }
                        lengths += [Int](repeating: v, count: 3 + Int(try r.bits(2)))
                    case 17: lengths += [Int](repeating: 0, count: 3 + Int(try r.bits(3)))
                    default: lengths += [Int](repeating: 0, count: 11 + Int(try r.bits(7)))
                    }
                }
                guard lengths.count == hlit + hdist else { throw Problem.broken }
                try block(&r, &out, try Tree(Array(lengths[..<hlit])), try Tree(Array(lengths[hlit...])), limit)
            default: throw Problem.broken
            }
            if out.count > limit { throw Problem.tooLarge }
        }
        return out
    }

    private static func block(_ r: inout Reader, _ out: inout [UInt8], _ l: Tree, _ a: Tree, _ limit: Int) throws {
        while true {
            let s = try l.readInto(&r)
            if s < 256 {
                guard out.count < limit else { throw Problem.tooLarge }
                out.append(UInt8(s))
                continue
            }
            if s == 256 { return }
            let i = s - 257
            guard i < lengthBase.count else { throw Problem.broken }
            let length = lengthBase[i] + Int(try r.bits(lengthExtra[i]))
            let j = try a.readInto(&r)
            guard j < distanceBase.count else { throw Problem.broken }
            let distance = distanceBase[j] + Int(try r.bits(distanceExtra[j]))
            guard distance <= out.count, out.count + length <= limit else { throw distance > out.count ? Problem.broken : Problem.tooLarge }
            let start = out.count - distance
            for k in 0..<length { out.append(out[start + k]) }
        }
    }
}
