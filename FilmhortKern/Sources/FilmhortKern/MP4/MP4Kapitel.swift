/// Kapitel einer MP4/MOV mit Zeiten und Namen: aus der Kapitelspur (QuickTime `chap`-Verweis, eine
/// Textspur, je Probe ein Kapitel mit 16-Bit-Laenge und Text) oder, ohne sie, aus Nero `moov/udta/chpl`.
/// Liest `moov` und je Kapitel eine Probe aus `mdat`.
extension MP4 {
    public static func kapitel(_ q: any Bereichsleser) async throws -> [Chapter] {
        let moov = try await moovInhalt(q)
        var spuren: [UInt32: Probentabelle] = [:]
        var verweise: [UInt32] = []
        var nero: [Chapter] = []
        for (typ, inhalt) in try kinder(moov) {
            switch typ {
            case "trak":
                let (id, refs, t) = try probentabelle(inhalt)
                spuren[id] = t
                verweise += refs
            case "udta":
                for (t2, i2) in try kinder(inhalt) where t2 == "chpl" { nero = chpl(i2) }
            default: break
            }
        }
        guard let id = verweise.first, let t = spuren[id], t.zeitskala > 0, !t.groessen.isEmpty else { return nero }
        var r: [Chapter] = []
        let lagen = t.lagen()
        var zeit: UInt64 = 0
        let dauern = t.dauern()
        for (i, lage) in lagen.enumerated() {
            let groesse = UInt64(t.groessen[i])
            var titel: String?
            if groesse >= 2, lage <= q.groesse, groesse <= q.groesse - lage {
                let b = try await q.lies(lage..<lage + min(groesse, 4096))
                let n = Int(be16(b, 0))
                if n > 0, 2 + n <= b.count { titel = text(Array(b[2..<(2 + n)])) }
            }
            // verfaelschte Dauern: Produkt ueber 2^64 auf das Ende klemmen statt abzustuerzen (FuzzTests)
            let ns = zeit.multipliedReportingOverflow(by: 1_000_000_000)
            let start = ns.overflow ? Nanoseconds.max : Nanoseconds(clamping: ns.partialValue / UInt64(t.zeitskala))
            r.append(Chapter(uid: UInt64(i + 1), start: start, title: titel))
            zeit += i < dauern.count ? dauern[i] : 0
        }
        return r
    }

    /// `moov` ohne Kopf.
    static func moovInhalt(_ q: any Bereichsleser) async throws -> ArraySlice<UInt8> {
        var pos: UInt64 = 0
        while pos + 8 <= q.groesse {
            let h = try await q.lies(ab: pos, hoechstens: 16)
            guard h.count >= 8 else { break }
            var groesse = UInt64(be32(h, 0))
            var kopf: UInt64 = 8
            if groesse == 1, h.count >= 16 { groesse = be64(h, 8); kopf = 16 } else if groesse == 0 { groesse = q.groesse - pos }
            guard groesse >= kopf else { throw MP4Fehler.kaputt("Kasten bei \(pos)") }
            if String(decoding: h[4..<8], as: UTF8.self) == "moov" {
                guard groesse - kopf <= hoechstensMoov, groesse <= q.groesse - pos else { throw MP4Fehler.kaputt("moov zu gross") }
                return try await q.lies((pos + kopf)..<(pos + groesse))[...]
            }
            guard groesse <= q.groesse - pos else { break }
            pos += groesse
        }
        throw MP4Fehler.ohneMoov
    }

    struct Probentabelle {
        var zeitskala: UInt32 = 0
        var stts: [(anzahl: UInt32, dauer: UInt32)] = []
        var groessen: [UInt32] = []
        var stsc: [(ersterBlock: UInt32, proben: UInt32)] = []
        var bloecke: [UInt64] = []

        /// Hoechstens so viele Proben (Kapitelspuren haben wenige; verfaelschte Anzahlen nicht ins Unendliche).
        static let hoechstensProben = 100_000

        func dauern() -> [UInt64] {
            var r: [UInt64] = []
            for e in stts {
                let n = min(Int(e.anzahl), Self.hoechstensProben - r.count)
                guard n > 0 else { break }
                r += repeatElement(UInt64(e.dauer), count: n)
            }
            return r
        }

        /// Lage jeder Probe in der Datei aus stsc, stco/co64 und stsz.
        func lagen() -> [UInt64] {
            var r: [UInt64] = []
            var probe = 0
            for (b, start) in bloecke.enumerated() {
                let nr = UInt32(b + 1)
                guard let e = stsc.last(where: { $0.ersterBlock <= nr }) else { break }
                var pos = start
                guard probe < groessen.count else { break }
                for _ in 0..<min(Int(e.proben), groessen.count - probe) {
                    r.append(pos)
                    pos += UInt64(groessen[probe])
                    probe += 1
                }
            }
            return r
        }
    }

    /// track_ID, `chap`-Verweise und Probentabelle eines `trak`.
    static func probentabelle(_ t: ArraySlice<UInt8>) throws -> (UInt32, [UInt32], Probentabelle) {
        var id: UInt32 = 0
        var refs: [UInt32] = []
        var p = Probentabelle()
        for (typ, inhalt) in try kinder(t) {
            switch typ {
            case "tkhd":
                guard let v = inhalt.first else { continue }
                let ab = inhalt.startIndex + (v == 1 ? 20 : 12)
                if ab + 4 <= inhalt.endIndex { id = be32(inhalt, ab) }
            case "tref":
                for (art, ids) in try kinder(inhalt) where art == "chap" {
                    var i = ids.startIndex
                    while i + 4 <= ids.endIndex { refs.append(be32(ids, i)); i += 4 }
                }
            case "mdia":
                for (t2, i2) in try kinder(inhalt) {
                    if t2 == "mdhd", let v = i2.first {
                        let o = i2.startIndex + (v == 1 ? 20 : 12)
                        if o + 4 <= i2.endIndex { p.zeitskala = be32(i2, o) }
                    }
                    guard t2 == "minf" else { continue }
                    for (t3, i3) in try kinder(i2) where t3 == "stbl" {
                        for (t4, b) in try kinder(i3) {
                            let s = b.startIndex
                            // Anzahl aus der Datei hoechstens so gross, wie Eintraege in den Kasten passen
                            // (sonst bis 2^32 Runden ohne Treffer; FuzzTests, Server-Sitzung 14)
                            let n = b.count >= 8 ? Int(be32(b, s + 4)) : 0
                            func passt(_ kopf: Int, _ breite: Int) -> Int { min(n, max(0, (b.count - kopf) / breite)) }
                            switch t4 {
                            case "stts":
                                for k in 0..<passt(8, 8) where s + 16 + 8 * k <= b.endIndex { p.stts.append((be32(b, s + 8 + 8 * k), be32(b, s + 12 + 8 * k))) }
                            case "stsz" where b.count >= 12:
                                let fest = be32(b, s + 4), anzahl = Int(be32(b, s + 8))
                                p.groessen = fest != 0 ? Array(repeating: fest, count: min(anzahl, 100_000))
                                    : (0..<min(anzahl, max(0, (b.count - 12) / 4))).compactMap { k in s + 16 + 4 * k <= b.endIndex ? be32(b, s + 12 + 4 * k) : nil }
                            case "stsc":
                                for k in 0..<passt(8, 12) where s + 20 + 12 * k <= b.endIndex { p.stsc.append((be32(b, s + 8 + 12 * k), be32(b, s + 12 + 12 * k))) }
                            case "stco":
                                for k in 0..<passt(8, 4) where s + 12 + 4 * k <= b.endIndex { p.bloecke.append(UInt64(be32(b, s + 8 + 4 * k))) }
                            case "co64":
                                for k in 0..<passt(8, 8) where s + 16 + 8 * k <= b.endIndex { p.bloecke.append(be64(b, s + 8 + 8 * k)) }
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

    /// Nero-Kapitel: Version, Flags, bei Version 1 vier reservierte Bytes, Anzahl, dann je Kapitel
    /// Start (64 Bit, 100 ns), Laenge und Titel.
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
            // 100-ns-Einheiten: ein verfaelschter Start ueber Int64 / 100 liefe ueber (FuzzTests)
            guard start <= UInt64(Int64.max / 100) else { i += l; continue }
            r.append(Chapter(uid: UInt64(k + 1), start: Nanoseconds(start * 100), title: text(Array(b[i..<(i + l)]))))
            i += l
        }
        return r
    }

    /// UTF-8, mit BOM FEFF auch UTF-16 BE.
    static func text(_ b: [UInt8]) -> String {
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF {
            let einheiten = stride(from: 2, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }
            return String(decoding: einheiten, as: UTF16.self)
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
