/// Short-lived access bound to one file, for media URLs (`?access=`, security scheme
/// `access` in protocol-3). This lets players play that cannot set their own headers.
///
///     z1_<file>.<token>.<valid until>.<HMAC-SHA256, 16 bytes hex>
///
/// No state on the server: the key lives in `access.sqlite` (meta `media_key`) and
/// survives a restart. The access is valid only for `/files/{file}/...` and only as long as the
/// issuing token is valid and has `play`; a revocation ends it immediately.
struct MediaAccess: Sendable {
    static let prefix = "z1_"
    /// Default 6 hours (protocol-3).
    static let duration: Int64 = 6 * 3600
    let key: [UInt8]

    func issue(file: Int64, token: Int64, now: Int64, duration: Int64 = Self.duration) -> String {
        let content = "\(file).\(token).\(now + duration)"
        return Self.prefix + content + "." + signature(content)
    }

    /// Token number if `z` is valid for `file` and has not expired; otherwise nil.
    func check(_ z: String, file: Int64, now: Int64) -> Int64? {
        guard z.hasPrefix(Self.prefix), z.utf8.count < 120 else { return nil }
        let parts = z.dropFirst(Self.prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, let d = Int64(parts[0]), let t = Int64(parts[1]), let to = Int64(parts[2]) else { return nil }
        let content = "\(parts[0]).\(parts[1]).\(parts[2])"
        // URLs signed before 2.0.1 (other domain) stay valid until they expire
        guard [Self.domain, LegacyV1.mediaAccessDomain].contains(where: { Self.equal(Array(signature(content, domain: $0).utf8), Array(parts[3].utf8)) }),
              d == file, to > now else { return nil }
        return t
    }

    static let domain = "cinevia-access|"

    func signature(_ content: String, domain: String = Self.domain) -> String {
        hex(Array(Self.hmac(key, Array((domain + content).utf8)).prefix(16))).lowercased()
    }

    /// HMAC-SHA256 (RFC 2104).
    static func hmac(_ k: [UInt8], _ message: [UInt8]) -> [UInt8] {
        var key = k.count > 64 ? SHA256.hash(k) : k
        key += [UInt8](repeating: 0, count: 64 - key.count)
        var inner = SHA256(), outer = SHA256()
        inner.update(key.map { $0 ^ 0x36 })
        inner.update(message)
        outer.update(key.map { $0 ^ 0x5C })
        outer.update(inner.finalize())
        return outer.finalize()
    }

    /// Constant-time comparison.
    static func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var d: UInt8 = 0
        for i in a.indices { d |= a[i] ^ b[i] }
        return d == 0
    }
}
