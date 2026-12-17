/// Inflate (RFC 1950/1951) ohne zlib (Server-Sitzung 26): mkvmerge legt VobSub-Spuren mit zlib
/// komprimiert ab, jedes SPU-Paket ein eigener zlib-Strom. Gespeicherte, feste und dynamische Bloecke;
/// `grenze` schuetzt vor Bomben (ein SPU-Paket hat hoechstens 64 KB).
enum Inflate {
    enum Fehler: Error { case kaputt, zuGross }

    /// zlib-Strom (mit Kopf) oder, wenn der Kopf nicht passt, roher Deflate-Strom.
    static func zlib(_ d: [UInt8], grenze: Int = 1 << 20) throws -> [UInt8] {
        if d.count >= 2, d[0] & 0x0F == 8, (UInt16(d[0]) << 8 | UInt16(d[1])) % 31 == 0 {
            return try roh(Array(d.dropFirst(2)), grenze: grenze)
        }
        return try roh(d, grenze: grenze)
    }

    private struct Leser {
        let d: [UInt8]
        var pos = 0
        var puffer: UInt32 = 0
        var anzahl: UInt32 = 0
        mutating func bits(_ n: UInt32) throws -> UInt32 {
            while anzahl < n {
                guard pos < d.count else { throw Fehler.kaputt }
                puffer |= UInt32(d[pos]) << anzahl
                pos += 1
                anzahl += 8
            }
            let v = puffer & ((1 << n) - 1)
            puffer >>= n
            anzahl -= n
            return v
        }
        mutating func byteGrenze() { puffer = 0; anzahl = 0 }
    }

    /// Kanonischer Huffman-Baum aus Codelaengen (Zaehlung je Laenge, Symbole nach Code sortiert).
    private struct Baum {
        var zahl = [Int](repeating: 0, count: 16)
        var symbole: [Int] = []
        init(_ laengen: [Int]) throws {
            for l in laengen { zahl[l] += 1 }
            zahl[0] = 0
            var versatz = [Int](repeating: 0, count: 16)
            for i in 1..<16 { versatz[i] = versatz[i - 1] + zahl[i - 1] }
            symbole = [Int](repeating: 0, count: laengen.count)
            for (s, l) in laengen.enumerated() where l > 0 {
                symbole[versatz[l]] = s
                versatz[l] += 1
            }
        }
        func lies(_ r: inout Leser) throws -> Int {
            var code = 0, erster = 0, index = 0
            for l in 1..<16 {
                code |= Int(try r.bits(1))
                let n = zahl[l]
                if code - n < erster { return symbole[index + code - erster] }
                index += n
                erster += n
                erster <<= 1
                code <<= 1
            }
            throw Fehler.kaputt
        }
    }

    private static let laengeBasis = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let laengeExtra: [UInt32] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let abstandBasis = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073,
                                       4097, 6145, 8193, 12289, 16385, 24577]
    private static let abstandExtra: [UInt32] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let reihenfolge = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    static func roh(_ d: [UInt8], grenze: Int = 1 << 20) throws -> [UInt8] {
        var r = Leser(d: d)
        var out: [UInt8] = []
        var letzter = false
        let festL = try Baum((0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 })
        let festA = try Baum([Int](repeating: 5, count: 30))
        while !letzter {
            letzter = try r.bits(1) == 1
            switch try r.bits(2) {
            case 0:
                r.byteGrenze()
                guard r.pos + 4 <= d.count else { throw Fehler.kaputt }
                let n = Int(d[r.pos]) | Int(d[r.pos + 1]) << 8
                r.pos += 4
                guard r.pos + n <= d.count else { throw Fehler.kaputt }
                guard out.count + n <= grenze else { throw Fehler.zuGross }
                out += d[r.pos..<r.pos + n]
                r.pos += n
            case 1: try block(&r, &out, festL, festA, grenze)
            case 2:
                let hlit = Int(try r.bits(5)) + 257, hdist = Int(try r.bits(5)) + 1, hclen = Int(try r.bits(4)) + 4
                var cl = [Int](repeating: 0, count: 19)
                for i in 0..<hclen { cl[reihenfolge[i]] = Int(try r.bits(3)) }
                let cb = try Baum(cl)
                var laengen: [Int] = []
                while laengen.count < hlit + hdist {
                    let s = try cb.lies(&r)
                    switch s {
                    case 0...15: laengen.append(s)
                    case 16:
                        guard let v = laengen.last else { throw Fehler.kaputt }
                        laengen += [Int](repeating: v, count: 3 + Int(try r.bits(2)))
                    case 17: laengen += [Int](repeating: 0, count: 3 + Int(try r.bits(3)))
                    default: laengen += [Int](repeating: 0, count: 11 + Int(try r.bits(7)))
                    }
                }
                guard laengen.count == hlit + hdist else { throw Fehler.kaputt }
                try block(&r, &out, try Baum(Array(laengen[..<hlit])), try Baum(Array(laengen[hlit...])), grenze)
            default: throw Fehler.kaputt
            }
            if out.count > grenze { throw Fehler.zuGross }
        }
        return out
    }

    private static func block(_ r: inout Leser, _ out: inout [UInt8], _ l: Baum, _ a: Baum, _ grenze: Int) throws {
        while true {
            let s = try l.lies(&r)
            if s < 256 {
                guard out.count < grenze else { throw Fehler.zuGross }
                out.append(UInt8(s))
                continue
            }
            if s == 256 { return }
            let i = s - 257
            guard i < laengeBasis.count else { throw Fehler.kaputt }
            let laenge = laengeBasis[i] + Int(try r.bits(laengeExtra[i]))
            let j = try a.lies(&r)
            guard j < abstandBasis.count else { throw Fehler.kaputt }
            let abstand = abstandBasis[j] + Int(try r.bits(abstandExtra[j]))
            guard abstand <= out.count, out.count + laenge <= grenze else { throw abstand > out.count ? Fehler.kaputt : Fehler.zuGross }
            let start = out.count - abstand
            for k in 0..<laenge { out.append(out[start + k]) }
        }
    }
}
