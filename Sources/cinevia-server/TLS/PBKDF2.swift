/// PBKDF2-HMAC-SHA256 (RFC 8018), one output block of 32 bytes. Works on the hash state directly: 600,000 rounds with the
/// general HMAC would allocate several arrays per round.
enum PBKDF2 {
    static func sha256(password: [UInt8], salt: [UInt8], rounds: Int) -> [UInt8] {
        let key = password.count > 64 ? SHA256.hash(password) : password
        let block = key + [UInt8](repeating: 0, count: 64 - key.count)
        let inner = SHA256.state(after: block.map { $0 ^ 0x36 }), outer = SHA256.state(after: block.map { $0 ^ 0x5C })
        let first = MediaAccess.hmac(password, salt + [0, 0, 0, 1])
        return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 64 + 8 + 8 + 8) { m in
            let w = m.baseAddress!, u = w + 64, t = w + 72, h = w + 80
            for i in 0..<8 {
                u[i] = first[4 * i..<4 * i + 4].reduce(0) { $0 << 8 | UInt32($1) }
                t[i] = u[i]
            }
            for _ in 1..<max(1, rounds) {
                for state in 0..<2 {
                    let s = state == 0 ? inner : outer
                    for i in 0..<8 { w[i] = u[i]; h[i] = s[i] }
                    // padding for 64 + 32 bytes
                    w[8] = 0x8000_0000
                    for i in 9..<15 { w[i] = 0 }
                    w[15] = 768
                    SHA256.compress(h, w)
                    for i in 0..<8 { u[i] = h[i] }
                }
                for i in 0..<8 { t[i] ^= u[i] }
            }
            return (0..<8).flatMap { i in [UInt8(t[i] >> 24), UInt8(t[i] >> 16 & 0xFF), UInt8(t[i] >> 8 & 0xFF), UInt8(t[i] & 0xFF)] }
        }
    }
}
