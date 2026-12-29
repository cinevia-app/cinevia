/// SHA-256 (FIPS 180-4). For fingerprints and the certificate signature; large files
/// also run through here (measurement in `measure`).
struct SHA256 {
    private var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                               0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    private var buffer: [UInt8] = []
    private var length: UInt64 = 0

    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hash(_ d: [UInt8]) -> [UInt8] { var s = SHA256(); s.update(d); return s.finalize() }

    mutating func update(_ d: [UInt8]) { d.withUnsafeBufferPointer { update($0) } }

    mutating func update(_ d: UnsafeBufferPointer<UInt8>) {
        length &+= UInt64(d.count)
        var i = 0
        if !buffer.isEmpty {
            let n = min(64 - buffer.count, d.count)
            buffer += d[0..<n]; i = n
            if buffer.count == 64 { buffer.withUnsafeBufferPointer { block($0, 0) }; buffer.removeAll(keepingCapacity: true) }
        }
        while i + 64 <= d.count { block(d, i); i += 64 }
        if i < d.count { buffer += d[i...] }
    }

    mutating func finalize() -> [UInt8] {
        let bits = length &* 8
        var rest: [UInt8] = [0x80]
        let fill = (56 - (Int(length % 64) + 1) % 64 + 64) % 64
        rest += [UInt8](repeating: 0, count: fill)
        for i in (0..<8).reversed() { rest.append(UInt8(truncatingIfNeeded: bits >> (UInt64(i) * 8))) }
        update(rest)
        return h.flatMap { [UInt8($0 >> 24), UInt8($0 >> 16 & 0xFF), UInt8($0 >> 8 & 0xFF), UInt8($0 & 0xFF)] }
    }

    private mutating func block(_ d: UnsafeBufferPointer<UInt8>, _ o: Int) {
        // No heap: message schedule on the stack.
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 64) { w in
            let p = d.baseAddress! + o
            for t in 0..<16 {
                w[t] = UInt32(p[4 * t]) << 24 | UInt32(p[4 * t + 1]) << 16 | UInt32(p[4 * t + 2]) << 8 | UInt32(p[4 * t + 3])
            }
            h.withUnsafeMutableBufferPointer { Self.compress($0.baseAddress!, w.baseAddress!) }
        }
    }

    /// State after one full block of 64 bytes (HMAC key block, PBKDF2.swift).
    static func state(after block: [UInt8]) -> [UInt32] { var s = SHA256(); s.update(block); return s.h }

    /// One block: `h` are the 8 state words, `w` 64 words of which the first 16 are the message.
    static func compress(_ h: UnsafeMutablePointer<UInt32>, _ w: UnsafeMutablePointer<UInt32>) {
        for t in 16..<64 {
            let s0 = w[t - 15].rotr(7) ^ w[t - 15].rotr(18) ^ (w[t - 15] >> 3)
            let s1 = w[t - 2].rotr(17) ^ w[t - 2].rotr(19) ^ (w[t - 2] >> 10)
            w[t] = w[t - 16] &+ s0 &+ w[t - 7] &+ s1
        }
        var a = h[0], b = h[1], c = h[2], e4 = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
        k.withUnsafeBufferPointer { k in
            for t in 0..<64 {
                let t1 = hh &+ (e.rotr(6) ^ e.rotr(11) ^ e.rotr(25)) &+ ((e & f) ^ (~e & g)) &+ k[t] &+ w[t]
                let t2 = (a.rotr(2) ^ a.rotr(13) ^ a.rotr(22)) &+ ((a & b) ^ (a & c) ^ (b & c))
                hh = g; g = f; f = e; e = e4 &+ t1; e4 = c; c = b; b = a; a = t1 &+ t2
            }
        }
        h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= e4; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
    }
}

extension UInt32 {
    @inline(__always) func rotr(_ n: UInt32) -> UInt32 { (self >> n) | (self << (32 - n)) }
}

func hex(_ b: [UInt8], separator: String = "") -> String {
    let z = Array("0123456789ABCDEF")
    return b.map { String([z[Int($0 >> 4)], z[Int($0 & 0xF)]]) }.joined(separator: separator)
}
