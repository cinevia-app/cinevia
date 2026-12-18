#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import NIOSSL

/// Self-signed certificate (ECDSA P-256) for the server. Clients trust it via the
/// fingerprint (pairing), not via a certificate authority. When it is about to expire, it is
/// re-signed with the same key, so that the key ID (SPKI) stays the same.
enum Certificate {
    static let validDays: Int64 = 825   // upper limit Apple allows for TLS server certificates
    static let renewDays: Int64 = 30

    struct Material {
        let chain: [NIOSSLCertificate]
        let key: NIOSSLPrivateKey
        /// SHA-256 over the certificate (DER), hex with colons.
        let fingerprint: String
        /// SHA-256 over SubjectPublicKeyInfo, Base64 (like pin-sha256).
        let keyId: String
        let newGenerated: Bool
        /// Expiry of the leaf certificate (Unix seconds).
        var validUntil: Int64 = 0
    }

    /// Hint for the log: from `renewDays` before expiry a warning, afterwards an error. The server does not
    /// renew own certificates (`certificate`/`key` in the configuration) by itself.
    static func flowHint(_ m: Material, own: Bool, now: Int64 = Int64(time(nil))) -> (failure: Bool, text: String)? {
        let rest = m.validUntil - now
        if rest <= 0 { return (true, "TLS certificate expired on \(TimeFormat.iso(m.validUntil))" + (own ? "; please renew it (certificate in the configuration)" : "")) }
        guard rest < renewDays * 86400 else { return nil }
        let days = (rest + 86399) / 86400
        return (false, "TLS certificate expires in \(days) days (\(TimeFormat.iso(m.validUntil)))"
            + (own ? "; please renew it, the server does not replace own certificates by itself" : "; the server renews it with the same key"))
    }

    static func load(directory: String, certificate: String?, key: String?, hostname: String,
                      now: Int64 = Int64(time(nil))) throws -> Material {
        if let z = certificate, let s = key {
            return try material(certificatePath: z, keyPath: s, new: false)
        }
        let zPath = directory + "/certificate.pem", sPath = directory + "/key.pem"
        var new = false
        if !exists(zPath) || !exists(sPath) {
            try createDirectoryOn(directory)
            let k = try P256.LookupKey.new()
            try writeFile(pem("EC PRIVATE KEY", sec1(k)), after: sPath, permissions: 0o600)
            try writeFile(pem("CERTIFICATE", try generate(key: k, hostname: hostname, now: now)), after: zPath, permissions: 0o644)
            new = true
        } else {
            guard let z = try NIOSSLCertificate.fromPEMFile(zPath).first else {
                throw TLSError.file("no certificate in \(zPath)")
            }
            if Int64(z.notValidAfter) - now < renewDays * 86400,
               let d = fromSEC1(try readText(sPath)) {
                // same key: the key ID (SPKI) that clients have pinned stays the same
                let k = P256.LookupKey(privateValue: d)
                try writeFile(pem("CERTIFICATE", try generate(key: k, hostname: hostname, now: now)), after: zPath, permissions: 0o644)
                new = true
            }
        }
        return try material(certificatePath: zPath, keyPath: sPath, new: new)
    }

    static func material(certificatePath: String, keyPath: String, new: Bool) throws -> Material {
        let chain = try NIOSSLCertificate.fromPEMFile(certificatePath)
        guard let sheet = chain.first else { throw TLSError.file("no certificate in \(certificatePath)") }
        let key = try NIOSSLPrivateKey(file: keyPath, format: .pem)
        let encoded = try sheet.toDERBytes()
        let spki = try sheet.extractPublicKey().toSPKIBytes()
        return Material(chain: chain, key: key,
                        fingerprint: hex(SHA256.hash(encoded), separator: ":"),
                        keyId: Base64.encode(SHA256.hash(spki)), newGenerated: new,
                        validUntil: Int64(sheet.notValidAfter))
    }

    // MARK: Generating

    static let oidEcdsaSha256 = DER.oid("1.2.840.10045.4.3.2")
    static let oidEcPublicKey = DER.oid("1.2.840.10045.2.1")
    static let oidP256 = DER.oid("1.2.840.10045.3.1.7")

    /// X.509 v3 certificate (RFC 5280), DER. `ca` only for tests (channel trust with a CA file): self-signed like the
    /// certificates from `openssl req -x509`, with CA:TRUE and keyCertSign, so that it works as a root.
    static func generate(key k: P256.LookupKey, hostname: String, now: Int64 = Int64(time(nil)), ca: Bool = false) throws -> [UInt8] {
        var serialNumber = try P256.randomBytes(16)
        serialNumber[0] &= 0x7F
        let name = DER.episode(DER.amount(DER.episode(DER.oid("2.5.4.3"), DER.utf8("\(Product.name) \(hostname)"))))
        let algorithm = DER.episode(oidEcdsaSha256)
        let validity = DER.episode(DER.time(now - 86400), DER.time(now + validDays * 86400))
        let spki = DER.episode(DER.episode(oidEcPublicKey, oidP256), DER.bitSequence(k.publicUncompressed))
        var names = [hostname, "localhost"]
        if !hostname.contains(".") { names.append(hostname + ".local") }
        let san = DER.episode(names.flatMap { DER.element(0x82, Array($0.utf8)) } + DER.element(0x87, [127, 0, 0, 1]))
        let extensions = DER.explicit(3, DER.episode(
            DER.episode(DER.oid("2.5.29.19"), DER.boolean(true), DER.octets(ca ? DER.episode(DER.boolean(true)) : DER.episode())),   // basicConstraints
            DER.episode(DER.oid("2.5.29.15"), DER.boolean(true),
                      DER.octets(ca ? DER.bitSequenceWithRest([0x84], unused: 2) : DER.bitSequenceWithRest([0x80], unused: 7))), // digitalSignature (+ keyCertSign)
            DER.episode(DER.oid("2.5.29.37"), DER.octets(DER.episode(DER.oid("1.3.6.1.5.5.7.3.1")))),   // serverAuth
            DER.episode(DER.oid("2.5.29.17"), DER.octets(san))
        ))
        let tbs = DER.episode(DER.explicit(0, DER.integer(2)), DER.integer(serialNumber), algorithm,
                            name, validity, name, spki, extensions)
        let (r, s) = try k.sign(tbs)
        let signature = DER.episode(DER.integer(P256.bytes(r)), DER.integer(P256.bytes(s)))
        return DER.episode(tbs, algorithm, DER.bitSequence(signature))
    }

    /// ECPrivateKey (RFC 5915).
    static func sec1(_ k: P256.LookupKey) -> [UInt8] {
        DER.episode(DER.integer(1), DER.octets(P256.bytes(k.privateValue)),
                  DER.explicit(0, oidP256), DER.explicit(1, DER.bitSequence(k.publicUncompressed)))
    }

    /// Reads the private scalar from our own SEC1 PEM (for renewal).
    static func fromSEC1(_ text: String) -> P256.Number? {
        let b64 = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let encoded = Base64.decode(b64) else { return nil }
        let pattern: [UInt8] = [0x02, 0x01, 0x01, 0x04, 0x20]
        guard let i = (0..<max(0, encoded.count - 37)).first(where: { Array(encoded[$0..<($0 + 5)]) == pattern }) else { return nil }
        return P256.number(bytes: Array(encoded[(i + 5)..<(i + 37)]))
    }

    static func pem(_ kind: String, _ encoded: [UInt8]) -> String {
        let b = Array(Base64.encode(encoded))
        var lines: [String] = []
        var i = 0
        while i < b.count { lines.append(String(b[i..<min(i + 64, b.count)])); i += 64 }
        return "-----BEGIN \(kind)-----\n" + lines.joined(separator: "\n") + "\n-----END \(kind)-----\n"
    }

    // MARK: Files

    static func exists(_ p: String) -> Bool { access(p, F_OK) == 0 }

    static func createDirectoryOn(_ p: String, permissions: mode_t = 0o700) throws {
        var part = p.hasPrefix("/") ? "" : "."
        for k in p.split(separator: "/") {
            part += "/" + k
            if mkdir(part, permissions) != 0, errno != EEXIST {
                throw TLSError.file("cannot create directory \(part) (error \(errno))")
            }
        }
    }

    static func writeFile(_ text: String, after path: String, permissions: mode_t) throws {
        let tmp = path + ".new"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, permissions)
        guard fd >= 0 else { throw TLSError.file("\(tmp) not writable (error \(errno))") }
        let b = Array(text.utf8)
        let n = b.withUnsafeBytes { write(fd, $0.baseAddress, b.count) }
        fchmod(fd, permissions)
        close(fd)
        guard n == b.count, rename(tmp, path) == 0 else { throw TLSError.file("\(path) not written") }
    }

    static func readText(_ path: String) throws -> String {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw TLSError.file("\(path) not readable") }
        defer { close(fd) }
        var result: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, 4096) }
            if n <= 0 { break }
            result += buffer[0..<n]
        }
        return String(decoding: result, as: UTF8.self)
    }
}

extension DER {
    static func bitSequenceWithRest(_ b: [UInt8], unused: UInt8) -> [UInt8] { element(0x03, [unused] + b) }
}

enum Base64 {
    static let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

    static func encode(_ b: [UInt8]) -> String {
        var s: [Character] = []
        var i = 0
        while i < b.count {
            let n = min(3, b.count - i)
            let v = UInt32(b[i]) << 16 | (n > 1 ? UInt32(b[i + 1]) << 8 : 0) | (n > 2 ? UInt32(b[i + 2]) : 0)
            for k in 0..<4 { s.append(k <= n ? characters[Int(v >> UInt32(18 - 6 * k) & 0x3F)] : "=") }
            i += 3
        }
        return String(s)
    }

    static func decode(_ s: String) -> [UInt8]? {
        var value: [Character: UInt32] = [:]
        for (i, z) in characters.enumerated() { value[z] = UInt32(i) }
        var r: [UInt8] = []
        var buffer: UInt32 = 0, bits = 0
        for z in s where z != "=" && !z.isWhitespace {
            guard let v = value[z] else { return nil }
            buffer = buffer << 6 | v; bits += 6
            if bits >= 8 { bits -= 8; r.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits))) }
        }
        return r
    }
}
