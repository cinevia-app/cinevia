#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// NIST P-256 und ECDSA mit SHA-256, nur fuer das einmalige Erzeugen des eigenen Schluessels und
/// das Signieren des selbst signierten Zertifikats. Den TLS-Handshake macht BoringSSL (NIOSSL).
/// Nicht auf konstante Laufzeit optimiert: die Signatur entsteht einmal, lokal, ohne Angreifer
/// mit Zeitmessung.
enum P256 {
    /// 256-Bit-Zahl, vier 64-Bit-Woerter, niedrigstwertiges zuerst.
    typealias Zahl = [UInt64]

    static let p = Montgomery(hex: "FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF")
    static let n = Montgomery(hex: "FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551")
    static let b = zahl(hex: "5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B")
    static let g = Punkt(x: zahl(hex: "6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296"),
                         y: zahl(hex: "4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5"))

    struct Punkt: Equatable { var x: Zahl; var y: Zahl }

    // MARK: Schluessel und Signatur

    struct Schluessel {
        let privat: Zahl
        let oeffentlich: Punkt

        init(privat: Zahl) {
            self.privat = privat
            self.oeffentlich = P256.mal(privat, g)
        }

        /// Neuer Schluessel aus dem Zufall des Systems.
        static func neu() throws -> Schluessel { Schluessel(privat: try zufallsSkalar()) }

        /// 0x04 || X || Y
        var oeffentlichUnkomprimiert: [UInt8] { [4] + bytes(oeffentlich.x) + bytes(oeffentlich.y) }

        /// ECDSA-Signatur ueber SHA-256(nachricht); `k` nur fuer Testvektoren.
        func signiere(_ nachricht: [UInt8], k festesK: Zahl? = nil) throws -> (r: Zahl, s: Zahl) {
            let e = n.reduziere(zahl(bytes: SHA256.hash(nachricht)))
            while true {
                let k = try festesK ?? zufallsSkalar()
                let r = n.reduziere(mal(k, g).x)
                if istNull(r) { continue }
                // s = k^-1 * (e + r*d) mod n
                let rd = n.mul(n.inMont(r), n.inMont(privat))
                let summe = n.add(n.inMont(e), rd)
                let s = n.ausMont(n.mul(n.inv(n.inMont(k)), summe))
                if istNull(s) { continue }
                return (r, s)
            }
        }
    }

    static func zufallsSkalar() throws -> Zahl {
        while true {
            let d = zahl(bytes: try zufallsBytes(32))
            if !istNull(d), vergleiche(d, n.m) < 0 { return d }
        }
    }

    static func zufallsBytes(_ anzahl: Int) throws -> [UInt8] {
        var b = [UInt8](repeating: 0, count: anzahl)
        #if canImport(Darwin)
        arc4random_buf(&b, anzahl)
        #else
        let fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw TLSFehler.zufall }
        defer { close(fd) }
        var gelesen = 0
        while gelesen < anzahl {
            let r = b.withUnsafeMutableBytes { read(fd, $0.baseAddress! + gelesen, anzahl - gelesen) }
            if r <= 0 { throw TLSFehler.zufall }
            gelesen += r
        }
        #endif
        return b
    }

    // MARK: Punkte (Jacobi-Koordinaten, Feldelemente in Montgomery-Form)

    struct Jacobi { var x: Zahl; var y: Zahl; var z: Zahl }

    static func mal(_ k: Zahl, _ punkt: Punkt) -> Punkt {
        let basis = Jacobi(x: p.inMont(punkt.x), y: p.inMont(punkt.y), z: p.eins)
        var r = Jacobi(x: p.eins, y: p.eins, z: [0, 0, 0, 0])
        for bit in (0..<256).reversed() {
            r = verdopple(r)
            if (k[bit / 64] >> UInt64(bit % 64)) & 1 == 1 { r = addiere(r, basis) }
        }
        return affin(r)
    }

    static func affin(_ q: Jacobi) -> Punkt {
        let zi = p.inv(q.z), zi2 = p.mul(zi, zi), zi3 = p.mul(zi2, zi)
        return Punkt(x: p.ausMont(p.mul(q.x, zi2)), y: p.ausMont(p.mul(q.y, zi3)))
    }

    static func verdopple(_ q: Jacobi) -> Jacobi {
        if istNull(q.z) { return q }
        let delta = p.mul(q.z, q.z), gamma = p.mul(q.y, q.y), beta = p.mul(q.x, gamma)
        let t = p.mul(p.sub(q.x, delta), p.add(q.x, delta))
        let alpha = p.add(p.add(t, t), t)
        let beta4 = p.add(p.add(beta, beta), p.add(beta, beta))
        let x3 = p.sub(p.mul(alpha, alpha), p.add(beta4, beta4))
        let yz = p.add(q.y, q.z)
        let z3 = p.sub(p.sub(p.mul(yz, yz), gamma), delta)
        let g2 = p.mul(gamma, gamma)
        let g8 = p.add(p.add(p.add(g2, g2), p.add(g2, g2)), p.add(p.add(g2, g2), p.add(g2, g2)))
        let y3 = p.sub(p.mul(alpha, p.sub(beta4, x3)), g8)
        return Jacobi(x: x3, y: y3, z: z3)
    }

    static func addiere(_ a: Jacobi, _ b: Jacobi) -> Jacobi {
        if istNull(a.z) { return b }
        if istNull(b.z) { return a }
        let z1z1 = p.mul(a.z, a.z), z2z2 = p.mul(b.z, b.z)
        let u1 = p.mul(a.x, z2z2), u2 = p.mul(b.x, z1z1)
        let s1 = p.mul(p.mul(a.y, b.z), z2z2), s2 = p.mul(p.mul(b.y, a.z), z1z1)
        let h = p.sub(u2, u1)
        let rr = p.add(p.sub(s2, s1), p.sub(s2, s1))
        if istNull(h) {
            return istNull(rr) ? verdopple(a) : Jacobi(x: p.eins, y: p.eins, z: [0, 0, 0, 0])
        }
        let h2 = p.add(h, h), i = p.mul(h2, h2), j = p.mul(h, i), v = p.mul(u1, i)
        let x3 = p.sub(p.sub(p.mul(rr, rr), j), p.add(v, v))
        let s1j = p.mul(s1, j)
        let y3 = p.sub(p.mul(rr, p.sub(v, x3)), p.add(s1j, s1j))
        let zz = p.add(a.z, b.z)
        let z3 = p.mul(p.sub(p.sub(p.mul(zz, zz), z1z1), z2z2), h)
        return Jacobi(x: x3, y: y3, z: z3)
    }

    /// Prueft y^2 = x^3 - 3x + b.
    static func liegtAufKurve(_ q: Punkt) -> Bool {
        let x = p.inMont(q.x), y = p.inMont(q.y)
        let x3 = p.mul(p.mul(x, x), x)
        let dreiX = p.add(p.add(x, x), x)
        let rechts = p.add(p.sub(x3, dreiX), p.inMont(b))
        return p.mul(y, y) == rechts
    }

    // MARK: Zahlen

    static func zahl(hex s: String) -> Zahl {
        var b: [UInt8] = []
        var it = Array(s.utf8)[...]
        while it.count >= 2 {
            b.append(UInt8(String(decoding: it.prefix(2), as: UTF8.self), radix: 16)!)
            it = it.dropFirst(2)
        }
        return zahl(bytes: b)
    }

    /// Big-Endian, hoechstens 32 Bytes.
    static func zahl(bytes b: [UInt8]) -> Zahl {
        let voll = [UInt8](repeating: 0, count: 32 - b.count) + b
        return (0..<4).map { w in
            var v: UInt64 = 0
            for i in 0..<8 { v = v << 8 | UInt64(voll[32 - 8 * (w + 1) + i]) }
            return v
        }
    }

    static func bytes(_ z: Zahl) -> [UInt8] {
        (0..<4).reversed().flatMap { w in (0..<8).reversed().map { UInt8(truncatingIfNeeded: z[w] >> UInt64(8 * $0)) } }
    }

    static func istNull(_ a: Zahl) -> Bool { a.allSatisfy { $0 == 0 } }

    static func vergleiche(_ a: Zahl, _ b: Zahl) -> Int {
        for i in (0..<4).reversed() where a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
        return 0
    }

    /// a - b ohne Modul; Uebertrag zurueck.
    static func subtrahiere(_ a: Zahl, _ b: Zahl) -> (Zahl, Bool) {
        var r = a, borgen: UInt64 = 0
        for i in 0..<4 {
            let (d1, u1) = a[i].subtractingReportingOverflow(b[i])
            let (d2, u2) = d1.subtractingReportingOverflow(borgen)
            r[i] = d2; borgen = (u1 || u2) ? 1 : 0
        }
        return (r, borgen != 0)
    }

    static func addiere(_ a: Zahl, _ b: Zahl) -> (Zahl, Bool) {
        var r = a, ueber: UInt64 = 0
        for i in 0..<4 {
            let (s1, u1) = a[i].addingReportingOverflow(b[i])
            let (s2, u2) = s1.addingReportingOverflow(ueber)
            r[i] = s2; ueber = (u1 || u2) ? 1 : 0
        }
        return (r, ueber != 0)
    }

    /// Montgomery-Arithmetik modulo einer ungeraden 256-Bit-Zahl m > 2^255.
    struct Montgomery {
        let m: Zahl
        let mInv: UInt64   // -m^-1 mod 2^64
        let r2: Zahl       // R^2 mod m, R = 2^256
        let eins: Zahl     // R mod m

        init(hex: String) {
            m = P256.zahl(hex: hex)
            var inv: UInt64 = 1
            for _ in 0..<6 { inv = inv &* (2 &- m[0] &* inv) }
            mInv = 0 &- inv
            // R mod m = 2^256 - m (weil m > 2^255)
            let r = P256.subtrahiere([0, 0, 0, 0], m).0
            eins = r
            var x = r
            for _ in 0..<256 {
                let (d, ueber) = P256.addiere(x, x)
                let (s, unter) = P256.subtrahiere(d, m)
                x = (ueber || !unter) ? s : d
            }
            r2 = x
        }

        func add(_ a: Zahl, _ b: Zahl) -> Zahl {
            let (s, ueber) = P256.addiere(a, b)
            let (d, unter) = P256.subtrahiere(s, m)
            return (ueber || !unter) ? d : s
        }

        func sub(_ a: Zahl, _ b: Zahl) -> Zahl {
            let (d, unter) = P256.subtrahiere(a, b)
            return unter ? P256.addiere(d, m).0 : d
        }

        /// a * b * R^-1 mod m (CIOS).
        func mul(_ a: Zahl, _ b: Zahl) -> Zahl {
            var t = [UInt64](repeating: 0, count: 6)
            for i in 0..<4 {
                var c: UInt64 = 0
                for j in 0..<4 { (c, t[j]) = Self.mac(t[j], a[j], b[i], c) }
                let (s4, u4) = t[4].addingReportingOverflow(c)
                t[4] = s4; t[5] = u4 ? 1 : 0
                let q = t[0] &* mInv
                (c, _) = Self.mac(t[0], q, m[0], 0)
                for j in 1..<4 { (c, t[j - 1]) = Self.mac(t[j], q, m[j], c) }
                let (s3, u3) = t[4].addingReportingOverflow(c)
                t[3] = s3
                t[4] = t[5] &+ (u3 ? 1 : 0)
            }
            let r = Array(t[0..<4])
            let (d, unter) = P256.subtrahiere(r, m)
            return (t[4] != 0 || !unter) ? d : r
        }

        /// a + b*c + carry als (hoch, niedrig).
        @inline(__always) static func mac(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ carry: UInt64) -> (UInt64, UInt64) {
            let (hi, lo) = b.multipliedFullWidth(by: c)
            let (l1, u1) = lo.addingReportingOverflow(a)
            let (l2, u2) = l1.addingReportingOverflow(carry)
            return (hi &+ (u1 ? 1 : 0) &+ (u2 ? 1 : 0), l2)
        }

        func inMont(_ a: Zahl) -> Zahl { mul(reduziere(a), r2) }
        func ausMont(_ a: Zahl) -> Zahl { mul(a, [1, 0, 0, 0]) }

        /// a mod m fuer a < 2^256 (eine Subtraktion genuegt, weil m > 2^255).
        func reduziere(_ a: Zahl) -> Zahl {
            let (d, unter) = P256.subtrahiere(a, m)
            return unter ? a : d
        }

        /// Inverses nach Fermat: a^(m-2), Eingabe und Ergebnis in Montgomery-Form.
        func inv(_ a: Zahl) -> Zahl {
            let e = P256.subtrahiere(m, [2, 0, 0, 0]).0
            var r = eins
            for bit in (0..<256).reversed() {
                r = mul(r, r)
                if (e[bit / 64] >> UInt64(bit % 64)) & 1 == 1 { r = mul(r, a) }
            }
            return r
        }
    }
}

enum TLSFehler: Error, CustomStringConvertible {
    case zufall
    case datei(String)
    var description: String {
        switch self {
        case .zufall: "kein Zufall vom System"
        case let .datei(s): s
        }
    }
}
