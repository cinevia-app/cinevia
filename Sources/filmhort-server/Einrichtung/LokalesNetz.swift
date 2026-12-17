/// Adressen des eigenen Netzes fuer `POST /einrichtung` (Server-Sitzung 31): Loopback, private IPv4
/// (10/8, 172.16/12, 192.168/16), Link-local (169.254/16, fe80::/10), IPv6 ULA (fc00::/7) und IPv4 in
/// IPv6 (`::ffff:a.b.c.d`). Alles andere, auch eine unlesbare Adresse, gilt als fremd.
enum LokalesNetz {
    static func enthaelt(_ adresse: String) -> Bool {
        var a = adresse.lowercased()
        if let p = a.firstIndex(of: "%") { a = String(a[..<p]) }  // Zone (fe80::1%eth0)
        if a.hasPrefix("::ffff:"), a.contains(".") { a = String(a.dropFirst(7)) }
        if let v4 = ipv4(a) {
            let (x, y) = (v4[0], v4[1])
            return x == 127 || x == 10 || (x == 172 && (16...31).contains(y)) || (x == 192 && y == 168) || (x == 169 && y == 254)
        }
        guard a.contains(":") else { return false }
        if a == "::1" { return true }
        guard let erstes = a.split(separator: ":", omittingEmptySubsequences: false).first, !erstes.isEmpty,
              erstes.count <= 4, let w = UInt16(erstes, radix: 16) else { return false }
        return w & 0xfe00 == 0xfc00 || w & 0xffc0 == 0xfe80
    }

    private static func ipv4(_ a: String) -> [Int]? {
        let t = a.split(separator: ".", omittingEmptySubsequences: false)
        guard t.count == 4 else { return nil }
        let z = t.compactMap { s -> Int? in
            guard !s.isEmpty, s.count <= 3, s.allSatisfy(\.isNumber), let n = Int(s), n <= 255 else { return nil }
            return n
        }
        return z.count == 4 ? z : nil
    }
}
