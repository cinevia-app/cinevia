/// Minimaler DER-Kodierer (X.690) fuer Zertifikat und Schluessel.
enum DER {
    static func element(_ tag: UInt8, _ inhalt: [UInt8]) -> [UInt8] { [tag] + laenge(inhalt.count) + inhalt }

    static func laenge(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var b: [UInt8] = []
        var x = n
        while x > 0 { b.insert(UInt8(x & 0xFF), at: 0); x >>= 8 }
        return [0x80 | UInt8(b.count)] + b
    }

    static func folge(_ teile: [UInt8]...) -> [UInt8] { element(0x30, teile.flatMap { $0 }) }
    static func menge(_ teile: [UInt8]...) -> [UInt8] { element(0x31, teile.flatMap { $0 }) }

    /// Vorzeichenlose Ganzzahl (Big-Endian).
    static func ganzzahl(_ b: [UInt8]) -> [UInt8] {
        var x = Array(b.drop { $0 == 0 })
        if x.isEmpty { x = [0] }
        if x[0] & 0x80 != 0 { x.insert(0, at: 0) }
        return element(0x02, x)
    }
    static func ganzzahl(_ v: Int) -> [UInt8] {
        ganzzahl((0..<8).reversed().map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) })
    }

    static func bitfolge(_ b: [UInt8]) -> [UInt8] { element(0x03, [0] + b) }
    static func oktette(_ b: [UInt8]) -> [UInt8] { element(0x04, b) }
    static func utf8(_ s: String) -> [UInt8] { element(0x0C, Array(s.utf8)) }
    static func boolean(_ b: Bool) -> [UInt8] { element(0x01, [b ? 0xFF : 0]) }
    static func explizit(_ nr: UInt8, _ inhalt: [UInt8]) -> [UInt8] { element(0xA0 | nr, inhalt) }

    static func oid(_ s: String) -> [UInt8] {
        let t = s.split(separator: ".").map { UInt64($0)! }
        var b: [UInt8] = [UInt8(t[0] * 40 + t[1])]
        for v in t.dropFirst(2) {
            var teil: [UInt8] = [UInt8(v & 0x7F)]
            var x = v >> 7
            while x > 0 { teil.insert(UInt8(x & 0x7F) | 0x80, at: 0); x >>= 7 }
            b += teil
        }
        return element(0x06, b)
    }

    /// UTCTime bis 2049, danach GeneralizedTime (RFC 5280 4.1.2.5).
    static func zeit(_ sekunden: Int64) -> [UInt8] {
        let (j, mo, t, h, mi, s) = kalender(sekunden)
        func z(_ v: Int, _ n: Int) -> String { let s = String(v); return String(repeating: "0", count: max(0, n - s.count)) + s }
        let rest = z(mo, 2) + z(t, 2) + z(h, 2) + z(mi, 2) + z(s, 2) + "Z"
        if j < 2050 { return element(0x17, Array((z(j % 100, 2) + rest).utf8)) }
        return element(0x18, Array((z(j, 4) + rest).utf8))
    }

    /// Unix-Sekunden -> (Jahr, Monat, Tag, Stunde, Minute, Sekunde), UTC (H. Hinnant, civil_from_days).
    static func kalender(_ sekunden: Int64) -> (Int, Int, Int, Int, Int, Int) {
        let tage = Int(sekunden / 86400 - (sekunden % 86400 < 0 ? 1 : 0))
        let rest = Int(sekunden - Int64(tage) * 86400)
        let z = tage + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d, rest / 3600, rest % 3600 / 60, rest % 60)
    }
}
