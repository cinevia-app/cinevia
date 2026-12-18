/// Ed25519 (RFC 8032) without dependencies, for the approval list's signature (ApprovalList.swift).
/// Structure after TweetNaCl (public domain): field elements as 16 limbs of 16 bits in Int64, points in extended
/// coordinates. The code computes the constants (d, 2d, sqrt(-1), base point) from their definition on first use
/// instead of copying them. Checking is not meant to be constant-time (everything is public);
/// only the owner's tool needs signing (`cinevia-server update list`).
enum Ed25519 {
    typealias GF = [Int64]

    static func gf(_ v: Int64 = 0) -> GF {
        var r = GF(repeating: 0, count: 16)
        r[0] = v & 0xFFFF
        r[1] = v >> 16
        return r
    }

    // MARK: Field GF(2^255 - 19)

    static func car(_ o: inout GF) {
        for i in 0..<16 {
            o[i] += 1 << 16
            let c = o[i] >> 16
            if i < 15 { o[i + 1] += c - 1 } else { o[0] += 38 * (c - 1) }
            o[i] -= c << 16
        }
    }

    static func sel(_ p: inout GF, _ q: inout GF, _ b: Int64) {
        let c = ~(b - 1)
        for i in 0..<16 {
            let t = c & (p[i] ^ q[i])
            p[i] ^= t
            q[i] ^= t
        }
    }

    static func pack(_ n: GF) -> [UInt8] {
        var t = n
        car(&t); car(&t); car(&t)
        var m = gf()
        for _ in 0..<2 {
            m[0] = t[0] - 0xFFED
            for i in 1..<15 {
                m[i] = t[i] - 0xFFFF - ((m[i - 1] >> 16) & 1)
                m[i - 1] &= 0xFFFF
            }
            m[15] = t[15] - 0x7FFF - ((m[14] >> 16) & 1)
            let b = (m[15] >> 16) & 1
            m[14] &= 0xFFFF
            sel(&t, &m, 1 - b)
        }
        var o = [UInt8](repeating: 0, count: 32)
        for i in 0..<16 {
            o[2 * i] = UInt8(t[i] & 0xFF)
            o[2 * i + 1] = UInt8((t[i] >> 8) & 0xFF)
        }
        return o
    }

    static func equal(_ a: GF, _ b: GF) -> Bool { pack(a) == pack(b) }
    static func parity(_ a: GF) -> UInt8 { pack(a)[0] & 1 }

    static func unpack(_ n: [UInt8]) -> GF {
        var o = gf()
        for i in 0..<16 { o[i] = Int64(n[2 * i]) + (Int64(n[2 * i + 1]) << 8) }
        o[15] &= 0x7FFF
        return o
    }

    static func add(_ a: GF, _ b: GF) -> GF { (0..<16).map { a[$0] + b[$0] } }
    static func sub(_ a: GF, _ b: GF) -> GF { (0..<16).map { a[$0] - b[$0] } }

    static func mul(_ a: GF, _ b: GF) -> GF {
        var t = [Int64](repeating: 0, count: 31)
        for i in 0..<16 { for j in 0..<16 { t[i + j] += a[i] * b[j] } }
        for i in 0..<15 { t[i] += 38 * t[i + 16] }
        var o = Array(t[0..<16])
        car(&o); car(&o)
        return o
    }

    static func square(_ a: GF) -> GF { mul(a, a) }

    /// a^e mod p, `e` as 32 bytes little-endian.
    static func power(_ a: GF, _ e: [UInt8]) -> GF {
        var r = gf(1)
        for i in stride(from: 255, through: 0, by: -1) {
            r = square(r)
            if (e[i / 8] >> (i & 7)) & 1 == 1 { r = mul(r, a) }
        }
        return r
    }

    /// p - 2 (inverse), (p - 5) / 8 (root), (p - 1) / 4 (sqrt(-1)), little-endian.
    static let pMinus2: [UInt8] = [0xEB] + [UInt8](repeating: 0xFF, count: 30) + [0x7F]
    static let pMinus5Through8: [UInt8] = [0xFD] + [UInt8](repeating: 0xFF, count: 30) + [0x0F]
    static let pMinus1Through4: [UInt8] = [0xFB] + [UInt8](repeating: 0xFF, count: 30) + [0x1F]

    static func inverse(_ a: GF) -> GF { power(a, pMinus2) }

    // MARK: Constants from the definition

    struct Constants: Sendable {
        let d: GF, d2: GF, rootMinusOne: GF
        let base: [GF]
    }

    static let k: Constants = {
        // d = -121665 / 121666
        let d = sub(gf(), mul(gf(121665), inverse(gf(121666))))
        let i = power(gf(2), pMinus1Through4)
        // Base point: y = 4/5, x even (sign bit 0)
        let y = mul(gf(4), inverse(gf(5)))
        var const = Constants(d: d, d2: add(d, d), rootMinusOne: i, base: [])
        let negated = unwrap(pack(y), const)!     // yields -B
        let x = sub(gf(), negated[0])
        const = Constants(d: d, d2: add(d, d), rootMinusOne: i, base: [x, y, gf(1), mul(x, y)])
        return const
    }()

    // MARK: Points (extended coordinates X, Y, Z, T)

    static func add(_ p: inout [GF], _ q: [GF], _ kk: Constants = k) {
        var a = sub(p[1], p[0]), t = sub(q[1], q[0])
        a = mul(a, t)
        var b = add(p[0], p[1])
        t = add(q[0], q[1])
        b = mul(b, t)
        var c = mul(p[3], q[3])
        c = mul(c, kk.d2)
        var d = mul(p[2], q[2])
        d = add(d, d)
        let e = sub(b, a), f = sub(d, c), g = add(d, c), h = add(b, a)
        p[0] = mul(e, f)
        p[1] = mul(h, g)
        p[2] = mul(g, f)
        p[3] = mul(e, h)
    }

    static func swap(_ p: inout [GF], _ q: inout [GF], _ b: Int64) {
        for i in 0..<4 { sel(&p[i], &q[i], b) }
    }

    static func pack(_ p: [GF]) -> [UInt8] {
        let zi = inverse(p[2])
        let tx = mul(p[0], zi), ty = mul(p[1], zi)
        var r = pack(ty)
        r[31] ^= parity(tx) << 7
        return r
    }

    /// s * q, `s` 32 bytes little-endian.
    static func times(_ q0: [GF], _ s: [UInt8]) -> [GF] {
        var p = [gf(), gf(1), gf(1), gf()]
        var q = q0
        for i in stride(from: 255, through: 0, by: -1) {
            let b = Int64((s[i / 8] >> (i & 7)) & 1)
            swap(&p, &q, b)
            add(&q, p)
            let pp = p
            add(&p, pp)
            swap(&p, &q, b)
        }
        return p
    }

    /// Point from 32 bytes, negated (like `unpackneg` in TweetNaCl); nil if not a point on the curve.
    static func unwrap(_ n: [UInt8], _ kk: Constants) -> [GF]? {
        let z = gf(1)
        let y = unpack(n)
        var num = square(y)
        var den = mul(num, kk.d)
        num = sub(num, z)
        den = add(z, den)
        let den2 = square(den), den4 = square(den2), den6 = mul(den4, den2)
        var t = mul(den6, num)
        t = mul(t, den)
        t = power(t, pMinus5Through8)
        t = mul(t, num)
        t = mul(t, den)
        t = mul(t, den)
        var x = mul(t, den)
        var chk = mul(square(x), den)
        if !equal(chk, num) { x = mul(x, kk.rootMinusOne) }
        chk = mul(square(x), den)
        guard equal(chk, num) else { return nil }
        if parity(x) == n[31] >> 7 { x = sub(gf(), x) }
        return [x, y, z, mul(x, y)]
    }

    // MARK: Scalars modulo L

    static let l: [Int64] = [0xED, 0xD3, 0xF5, 0x5C, 0x1A, 0x63, 0x12, 0x58, 0xD6, 0x9C, 0xF7, 0xA2, 0xDE, 0xF9, 0xDE, 0x14,
                             0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10]

    static func modL(_ x0: [Int64]) -> [UInt8] {
        var x = x0
        for i in stride(from: 63, through: 32, by: -1) {
            var carry: Int64 = 0
            var j = i - 32
            while j < i - 12 {
                x[j] += carry - 16 * x[i] * l[j - (i - 32)]
                carry = (x[j] + 128) >> 8
                x[j] -= carry << 8
                j += 1
            }
            x[j] += carry
            x[i] = 0
        }
        var carry: Int64 = 0
        for j in 0..<32 {
            x[j] += carry - (x[31] >> 4) * l[j]
            carry = x[j] >> 8
            x[j] &= 255
        }
        for j in 0..<32 { x[j] -= carry * l[j] }
        var r = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 {
            x[i + 1] += x[i] >> 8
            r[i] = UInt8(x[i] & 255)
        }
        return r
    }

    static func reduce(_ h: [UInt8]) -> [UInt8] { modL(h.map { Int64($0) } + [Int64](repeating: 0, count: 64 - h.count)) }

    /// s < L (otherwise the signature would be malleable, RFC 8032 5.1.7).
    static func smallL(_ s: ArraySlice<UInt8>) -> Bool {
        let s = Array(s)
        for i in stride(from: 31, through: 0, by: -1) {
            if Int64(s[i]) < l[i] { return true }
            if Int64(s[i]) > l[i] { return false }
        }
        return false
    }

    // MARK: Public

    /// Checks a signature (64 bytes) over `message` with the public key (32 bytes).
    static func check(signature: [UInt8], message: [UInt8], key: [UInt8]) -> Bool {
        guard signature.count == 64, key.count == 32, smallL(signature[32...]) else { return false }
        let kk = k
        guard let minusA = unwrap(key, kk) else { return false }
        let h = reduce(SHA512.hash(Array(signature[0..<32]) + key + message))
        var p = times(minusA, h)
        let sB = times(kk.base, Array(signature[32..<64]))
        add(&p, sB)
        return pack(p) == Array(signature[0..<32])
    }

    /// Public key for a seed (32 bytes, the private key per RFC 8032).
    static func isPublic(seed: [UInt8]) -> [UInt8] {
        pack(times(k.base, clamped(seed)))
    }

    static func clamped(_ seed: [UInt8]) -> [UInt8] {
        var a = Array(SHA512.hash(seed)[0..<32])
        a[0] &= 248
        a[31] &= 127
        a[31] |= 64
        return a
    }

    static func sign(_ message: [UInt8], seed: [UInt8]) -> [UInt8] {
        let d = SHA512.hash(seed)
        let a = clamped(seed)
        let pk = pack(times(k.base, a))
        let r = reduce(SHA512.hash(Array(d[32..<64]) + message))
        let gR = pack(times(k.base, r))
        let h = reduce(SHA512.hash(gR + pk + message))
        var x = [Int64](repeating: 0, count: 64)
        for i in 0..<32 { x[i] = Int64(r[i]) }
        for i in 0..<32 { for j in 0..<32 { x[i + j] += Int64(h[i]) * Int64(a[j]) } }
        return gR + modL(x)
    }
}

/// SHA-512 (FIPS 180-4), for Ed25519.
struct SHA512 {
    private static let k: [UInt64] = [
        0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc, 0x3956c25bf348b538, 0x59f111f1b605d019,
        0x923f82a4af194f9b, 0xab1c5ed5da6d8118, 0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
        0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694, 0xe49b69c19ef14ad2, 0xefbe4786384f25e3,
        0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65, 0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
        0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4, 0xc6e00bf33da88fc2, 0xd5a79147930aa725,
        0x06ca6351e003826f, 0x142929670a0e6e70, 0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
        0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b, 0xa2bfe8a14cf10364, 0xa81a664bbc423001,
        0xc24b8b70d0f89791, 0xc76c51a30654be30, 0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
        0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8, 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb,
        0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3, 0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
        0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b, 0xca273eceea26619c, 0xd186b8c721c0c207,
        0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178, 0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
        0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c, 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a,
        0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
    ]

    static func hash(_ d: [UInt8]) -> [UInt8] {
        var h: [UInt64] = [0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
                           0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179]
        var m = d
        let bits = UInt64(d.count) &* 8
        m.append(0x80)
        while m.count % 128 != 112 { m.append(0) }
        m += [UInt8](repeating: 0, count: 8)
        for i in stride(from: 56, through: 0, by: -8) { m.append(UInt8(truncatingIfNeeded: bits >> UInt64(i))) }
        var w = [UInt64](repeating: 0, count: 80)
        for block in stride(from: 0, to: m.count, by: 128) {
            for t in 0..<16 {
                var v: UInt64 = 0
                for b in 0..<8 { v = v << 8 | UInt64(m[block + t * 8 + b]) }
                w[t] = v
            }
            for t in 16..<80 {
                let s0 = w[t - 15].rotr(1) ^ w[t - 15].rotr(8) ^ (w[t - 15] >> 7)
                let s1 = w[t - 2].rotr(19) ^ w[t - 2].rotr(61) ^ (w[t - 2] >> 6)
                w[t] = w[t - 16] &+ s0 &+ w[t - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], dd = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for t in 0..<80 {
                let s1 = e.rotr(14) ^ e.rotr(18) ^ e.rotr(41)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[t] &+ w[t]
                let s0 = a.rotr(28) ^ a.rotr(34) ^ a.rotr(39)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = dd &+ t1; dd = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= dd; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
        var r: [UInt8] = []
        r.reserveCapacity(64)
        for v in h { for i in stride(from: 56, through: 0, by: -8) { r.append(UInt8(truncatingIfNeeded: v >> UInt64(i))) } }
        return r
    }
}

extension UInt64 {
    @inline(__always) func rotr(_ n: UInt64) -> UInt64 { (self >> n) | (self << (64 - n)) }
}
