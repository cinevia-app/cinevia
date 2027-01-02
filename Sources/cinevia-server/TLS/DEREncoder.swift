/// Minimal DER encoder (X.690) for certificate and key.
enum DER {
    static func element(_ day: UInt8, _ content: [UInt8]) -> [UInt8] { [day] + length(content.count) + content }

    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var b: [UInt8] = []
        var x = n
        while x > 0 { b.insert(UInt8(x & 0xFF), at: 0); x >>= 8 }
        return [0x80 | UInt8(b.count)] + b
    }

    static func episode(_ parts: [UInt8]...) -> [UInt8] { element(0x30, parts.flatMap { $0 }) }
    static func amount(_ parts: [UInt8]...) -> [UInt8] { element(0x31, parts.flatMap { $0 }) }

    /// Unsigned integer (big-endian).
    static func integer(_ b: [UInt8]) -> [UInt8] {
        var x = Array(b.drop { $0 == 0 })
        if x.isEmpty { x = [0] }
        if x[0] & 0x80 != 0 { x.insert(0, at: 0) }
        return element(0x02, x)
    }
    static func integer(_ v: Int) -> [UInt8] {
        integer((0..<8).reversed().map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) })
    }

    static func bitSequence(_ b: [UInt8]) -> [UInt8] { element(0x03, [0] + b) }
    static func octets(_ b: [UInt8]) -> [UInt8] { element(0x04, b) }
    static func utf8(_ s: String) -> [UInt8] { element(0x0C, Array(s.utf8)) }
    static func boolean(_ b: Bool) -> [UInt8] { element(0x01, [b ? 0xFF : 0]) }
    static func explicit(_ nr: UInt8, _ content: [UInt8]) -> [UInt8] { element(0xA0 | nr, content) }

    static func oid(_ s: String) -> [UInt8] {
        let t = s.split(separator: ".").map { UInt64($0)! }
        var b: [UInt8] = [UInt8(t[0] * 40 + t[1])]
        for v in t.dropFirst(2) {
            var part: [UInt8] = [UInt8(v & 0x7F)]
            var x = v >> 7
            while x > 0 { part.insert(UInt8(x & 0x7F) | 0x80, at: 0); x >>= 7 }
            b += part
        }
        return element(0x06, b)
    }

    /// UTCTime up to 2049, GeneralizedTime afterwards (RFC 5280 4.1.2.5).
    static func time(_ seconds: Int64) -> [UInt8] {
        let (j, mo, t, h, mi, s) = calendar(seconds)
        func z(_ v: Int, _ n: Int) -> String { let s = String(v); return String(repeating: "0", count: max(0, n - s.count)) + s }
        let rest = z(mo, 2) + z(t, 2) + z(h, 2) + z(mi, 2) + z(s, 2) + "Z"
        if j < 2050 { return element(0x17, Array((z(j % 100, 2) + rest).utf8)) }
        return element(0x18, Array((z(j, 4) + rest).utf8))
    }

    /// Unix seconds -> (year, month, day, hour, minute, second), UTC (H. Hinnant, civil_from_days).
    /// Limited to the years 0 to 9999, which is all the time formats can write.
    static func calendar(_ seconds: Int64) -> (Int, Int, Int, Int, Int, Int) {
        let seconds = min(max(seconds, -62_167_219_200), 253_402_300_799)
        let days = Int(seconds / 86400 - (seconds % 86400 < 0 ? 1 : 0))
        let rest = Int(seconds - Int64(days) * 86400)
        let z = days + 719468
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
