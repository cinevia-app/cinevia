#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// NIST P-256 and ECDSA with SHA-256, only for generating our own key once and
/// signing the self-signed certificate. BoringSSL (NIOSSL) does the TLS handshake.
/// Not optimized for constant time: the signature is created once, locally, with no attacker
/// measuring timing.
enum P256 {
    /// 256-bit number, four 64-bit words, least significant first.
    typealias Number = [UInt64]

    static let p = Montgomery(hex: "FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF")
    static let n = Montgomery(hex: "FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551")
    static let b = number(hex: "5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B")
    static let g = Point(x: number(hex: "6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296"),
                         y: number(hex: "4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5"))

    struct Point: Equatable { var x: Number; var y: Number }

    // MARK: Key and signature

    struct LookupKey {
        let privateValue: Number
        let isPublic: Point

        init(privateValue: Number) {
            self.privateValue = privateValue
            self.isPublic = P256.times(privateValue, g)
        }

        /// New key from the system's randomness.
        static func new() throws -> LookupKey { LookupKey(privateValue: try randomScalar()) }

        /// 0x04 || X || Y
        var publicUncompressed: [UInt8] { [4] + bytes(isPublic.x) + bytes(isPublic.y) }

        /// ECDSA signature over SHA-256(message); `k` only for test vectors.
        func sign(_ message: [UInt8], k fixedK: Number? = nil) throws -> (r: Number, s: Number) {
            let e = n.reduce(number(bytes: SHA256.hash(message)))
            while true {
                let k = try fixedK ?? randomScalar()
                let r = n.reduce(times(k, g).x)
                if isZero(r) { continue }
                // s = k^-1 * (e + r*d) mod n
                let rd = n.mul(n.inMont(r), n.inMont(privateValue))
                let sum = n.add(n.inMont(e), rd)
                let s = n.fromMont(n.mul(n.inv(n.inMont(k)), sum))
                if isZero(s) { continue }
                return (r, s)
            }
        }
    }

    static func randomScalar() throws -> Number {
        while true {
            let d = number(bytes: try randomBytes(32))
            if !isZero(d), compare(d, n.m) < 0 { return d }
        }
    }

    static func randomBytes(_ count: Int) throws -> [UInt8] {
        var b = [UInt8](repeating: 0, count: count)
        #if canImport(Darwin)
        arc4random_buf(&b, count)
        #else
        let fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw TLSError.random }
        defer { close(fd) }
        var bytesRead = 0
        while bytesRead < count {
            let r = b.withUnsafeMutableBytes { read(fd, $0.baseAddress! + bytesRead, count - bytesRead) }
            if r <= 0 { throw TLSError.random }
            bytesRead += r
        }
        #endif
        return b
    }

    // MARK: Points (Jacobian coordinates, field elements in Montgomery form)

    struct Jacobi { var x: Number; var y: Number; var z: Number }

    static func times(_ k: Number, _ point: Point) -> Point {
        let base = Jacobi(x: p.inMont(point.x), y: p.inMont(point.y), z: p.one)
        var r = Jacobi(x: p.one, y: p.one, z: [0, 0, 0, 0])
        for bit in (0..<256).reversed() {
            r = double(r)
            if (k[bit / 64] >> UInt64(bit % 64)) & 1 == 1 { r = add(r, base) }
        }
        return affine(r)
    }

    static func affine(_ q: Jacobi) -> Point {
        let zi = p.inv(q.z), zi2 = p.mul(zi, zi), zi3 = p.mul(zi2, zi)
        return Point(x: p.fromMont(p.mul(q.x, zi2)), y: p.fromMont(p.mul(q.y, zi3)))
    }

    static func double(_ q: Jacobi) -> Jacobi {
        if isZero(q.z) { return q }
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

    static func add(_ a: Jacobi, _ b: Jacobi) -> Jacobi {
        if isZero(a.z) { return b }
        if isZero(b.z) { return a }
        let z1z1 = p.mul(a.z, a.z), z2z2 = p.mul(b.z, b.z)
        let u1 = p.mul(a.x, z2z2), u2 = p.mul(b.x, z1z1)
        let s1 = p.mul(p.mul(a.y, b.z), z2z2), s2 = p.mul(p.mul(b.y, a.z), z1z1)
        let h = p.sub(u2, u1)
        let rr = p.add(p.sub(s2, s1), p.sub(s2, s1))
        if isZero(h) {
            return isZero(rr) ? double(a) : Jacobi(x: p.one, y: p.one, z: [0, 0, 0, 0])
        }
        let h2 = p.add(h, h), i = p.mul(h2, h2), j = p.mul(h, i), v = p.mul(u1, i)
        let x3 = p.sub(p.sub(p.mul(rr, rr), j), p.add(v, v))
        let s1j = p.mul(s1, j)
        let y3 = p.sub(p.mul(rr, p.sub(v, x3)), p.add(s1j, s1j))
        let zz = p.add(a.z, b.z)
        let z3 = p.mul(p.sub(p.sub(p.mul(zz, zz), z1z1), z2z2), h)
        return Jacobi(x: x3, y: y3, z: z3)
    }

    /// Checks y^2 = x^3 - 3x + b.
    static func liesOnCurve(_ q: Point) -> Bool {
        let x = p.inMont(q.x), y = p.inMont(q.y)
        let x3 = p.mul(p.mul(x, x), x)
        let threeX = p.add(p.add(x, x), x)
        let right = p.add(p.sub(x3, threeX), p.inMont(b))
        return p.mul(y, y) == right
    }

    // MARK: Numbers

    static func number(hex s: String) -> Number {
        var b: [UInt8] = []
        var it = Array(s.utf8)[...]
        while it.count >= 2 {
            b.append(UInt8(String(decoding: it.prefix(2), as: UTF8.self), radix: 16)!)
            it = it.dropFirst(2)
        }
        return number(bytes: b)
    }

    /// Big-endian, at most 32 bytes.
    static func number(bytes b: [UInt8]) -> Number {
        let full = [UInt8](repeating: 0, count: 32 - b.count) + b
        return (0..<4).map { w in
            var v: UInt64 = 0
            for i in 0..<8 { v = v << 8 | UInt64(full[32 - 8 * (w + 1) + i]) }
            return v
        }
    }

    static func bytes(_ z: Number) -> [UInt8] {
        (0..<4).reversed().flatMap { w in (0..<8).reversed().map { UInt8(truncatingIfNeeded: z[w] >> UInt64(8 * $0)) } }
    }

    static func isZero(_ a: Number) -> Bool { a.allSatisfy { $0 == 0 } }

    static func compare(_ a: Number, _ b: Number) -> Int {
        for i in (0..<4).reversed() where a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
        return 0
    }

    /// a - b without modulus; returns the borrow.
    static func subtract(_ a: Number, _ b: Number) -> (Number, Bool) {
        var r = a, borrow: UInt64 = 0
        for i in 0..<4 {
            let (d1, u1) = a[i].subtractingReportingOverflow(b[i])
            let (d2, u2) = d1.subtractingReportingOverflow(borrow)
            r[i] = d2; borrow = (u1 || u2) ? 1 : 0
        }
        return (r, borrow != 0)
    }

    static func add(_ a: Number, _ b: Number) -> (Number, Bool) {
        var r = a, over: UInt64 = 0
        for i in 0..<4 {
            let (s1, u1) = a[i].addingReportingOverflow(b[i])
            let (s2, u2) = s1.addingReportingOverflow(over)
            r[i] = s2; over = (u1 || u2) ? 1 : 0
        }
        return (r, over != 0)
    }

    /// Montgomery arithmetic modulo an odd 256-bit number m > 2^255.
    struct Montgomery {
        let m: Number
        let mInv: UInt64   // -m^-1 mod 2^64
        let r2: Number       // R^2 mod m, R = 2^256
        let one: Number     // R mod m

        init(hex: String) {
            m = P256.number(hex: hex)
            var inv: UInt64 = 1
            for _ in 0..<6 { inv = inv &* (2 &- m[0] &* inv) }
            mInv = 0 &- inv
            // R mod m = 2^256 - m (because m > 2^255)
            let r = P256.subtract([0, 0, 0, 0], m).0
            one = r
            var x = r
            for _ in 0..<256 {
                let (d, over) = P256.add(x, x)
                let (s, under) = P256.subtract(d, m)
                x = (over || !under) ? s : d
            }
            r2 = x
        }

        func add(_ a: Number, _ b: Number) -> Number {
            let (s, over) = P256.add(a, b)
            let (d, under) = P256.subtract(s, m)
            return (over || !under) ? d : s
        }

        func sub(_ a: Number, _ b: Number) -> Number {
            let (d, under) = P256.subtract(a, b)
            return under ? P256.add(d, m).0 : d
        }

        /// a * b * R^-1 mod m (CIOS).
        func mul(_ a: Number, _ b: Number) -> Number {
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
            let (d, under) = P256.subtract(r, m)
            return (t[4] != 0 || !under) ? d : r
        }

        /// a + b*c + carry as (high, low).
        @inline(__always) static func mac(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ carry: UInt64) -> (UInt64, UInt64) {
            let (hi, lo) = b.multipliedFullWidth(by: c)
            let (l1, u1) = lo.addingReportingOverflow(a)
            let (l2, u2) = l1.addingReportingOverflow(carry)
            return (hi &+ (u1 ? 1 : 0) &+ (u2 ? 1 : 0), l2)
        }

        func inMont(_ a: Number) -> Number { mul(reduce(a), r2) }
        func fromMont(_ a: Number) -> Number { mul(a, [1, 0, 0, 0]) }

        /// a mod m for a < 2^256 (one subtraction suffices, because m > 2^255).
        func reduce(_ a: Number) -> Number {
            let (d, under) = P256.subtract(a, m)
            return under ? a : d
        }

        /// Inverse via Fermat: a^(m-2), input and result in Montgomery form.
        func inv(_ a: Number) -> Number {
            let e = P256.subtract(m, [2, 0, 0, 0]).0
            var r = one
            for bit in (0..<256).reversed() {
                r = mul(r, r)
                if (e[bit / 64] >> UInt64(bit % 64)) & 1 == 1 { r = mul(r, a) }
            }
            return r
        }
    }
}

enum TLSError: Error, CustomStringConvertible {
    case random
    case file(String)
    var description: String {
        switch self {
        case .random: "no randomness from the system"
        case let .file(s): s
        }
    }
}
