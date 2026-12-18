import Foundation
import NIOSSL
import Testing
@testable import cinevia_server
#if canImport(Security)
import Security
#endif

@Suite("TLS: SHA-256, P-256, certificate", .timeLimit(.minutes(3)))
struct TLSTests {
    @Test func sha256Vectors() {
        // FIPS 180-4 / NIST CAVP
        #expect(hex(SHA256.hash([])) == "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855")
        #expect(hex(SHA256.hash(Array("abc".utf8))) == "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD")
        #expect(hex(SHA256.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
                == "248D6A61D20638B8E5C026930C3E6039A33CE45964FF2167F6ECEDD419DB06C1")
        // In uneven chunks: one million "a"
        var s = SHA256()
        var rest = 1_000_000, n = 1
        while rest > 0 { let k = min(n, rest); s.update([UInt8](repeating: 0x61, count: k)); rest -= k; n = n * 3 + 1 }
        #expect(hex(s.finalize()) == "CDC76E5C9914FB9281A1C7E284D73E67F1809A48A497200E046D39CCC7112CD0")
    }

    @Test func p256PublicKeyAndSignatureAfterRFC6979() throws {
        // RFC 6979 A.2.5, ECDSA P-256 with SHA-256, message "sample"
        let k = P256.LookupKey(privateValue: P256.number(hex: "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721"))
        #expect(k.isPublic.x == P256.number(hex: "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6"))
        #expect(k.isPublic.y == P256.number(hex: "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299"))
        #expect(P256.liesOnCurve(k.isPublic))
        let (r, s) = try k.sign(Array("sample".utf8),
                                    k: P256.number(hex: "A6E3C57DD01ABE90086538398355DD4C3B17AA873382B0F24D6129493D8AAD60"))
        #expect(r == P256.number(hex: "EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716"))
        #expect(s == P256.number(hex: "F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8"))
        // "test"
        let (r2, s2) = try k.sign(Array("test".utf8),
                                      k: P256.number(hex: "D16B6AE827F17175E040871A1C7EC3500192C4C92677336EC2537ACAEE0008E0"))
        #expect(r2 == P256.number(hex: "F1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367"))
        #expect(s2 == P256.number(hex: "019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083"))
    }

    @Test func randomKeysLieOnCurve() throws {
        for _ in 0..<5 { #expect(P256.liesOnCurve(try P256.LookupKey.new().isPublic)) }
    }

    @Test func calendar() {
        #expect(DER.calendar(0) == (1970, 1, 1, 0, 0, 0))
        #expect(DER.calendar(1_794_150_000) == (2026, 11, 8, 15, 0, 0))
        #expect(DER.calendar(951_782_400) == (2000, 2, 29, 0, 0, 0))
        #expect(DER.time(2_524_608_000) == [0x18, 15] + Array("20500101000000Z".utf8))
    }

    @Test func base64() {
        for n in 0..<10 {
            let b = (0..<n).map { UInt8($0 * 37 & 0xFF) }
            #expect(Base64.encode(b) == Data(b).base64EncodedString())
            #expect(Base64.decode(Base64.encode(b)) == b)
        }
    }

    static func tempDirectory() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("tls-\(UUID().uuidString)").path
    }

    @Test func certificateGenerateLoadReuse() throws {
        let base = Self.tempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let v = base + "/tls"
        let m1 = try Certificate.load(directory: v, certificate: nil, key: nil, hostname: "pi")
        #expect(m1.newGenerated)
        #expect(m1.fingerprint.count == 32 * 3 - 1)
        let permissions = try FileManager.default.attributesOfItem(atPath: v + "/key.pem")[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        let m2 = try Certificate.load(directory: v, certificate: nil, key: nil, hostname: "pi")
        #expect(!m2.newGenerated)
        #expect(m2.fingerprint == m1.fingerprint)
        // The private key can be read back for the renewal.
        let d = Certificate.fromSEC1(try Certificate.readText(v + "/key.pem"))
        #expect(d != nil)
        let new = try Certificate.generate(key: P256.LookupKey(privateValue: d!), hostname: "pi")
        let spki = try NIOSSLCertificate(bytes: new, format: .der).extractPublicKey().toSPKIBytes()   // language-check: german-data (false positive: NIOSSL format name .der)
        #expect(Base64.encode(SHA256.hash(spki)) == m1.keyId)
    }

    /// 30 days before expiry: warning in the log, renewal with the same key (key ID
    /// stays, the certificate fingerprint changes); expired: error.
    @Test func renewBeforeExpiryWithSameKey() throws {
        let base = Self.tempDirectory()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let v = base + "/tls"
        let now = Int64(time(nil))
        let old = try Certificate.load(directory: v, certificate: nil, key: nil, hostname: "pi", now: now - 800 * 86400)
        #expect(abs(old.validUntil - (now + 25 * 86400)) < 5)
        let h = try #require(Certificate.flowHint(old, own: false, now: now))
        #expect(!h.failure && h.text.contains("in 25 days") && h.text.contains("the same key"))
        #expect(Certificate.flowHint(old, own: true, now: old.validUntil + 1)?.failure == true)
        let new = try Certificate.load(directory: v, certificate: nil, key: nil, hostname: "pi", now: now)
        #expect(new.newGenerated)
        #expect(new.keyId == old.keyId)
        #expect(new.fingerprint != old.fingerprint)
        #expect(abs(new.validUntil - (now + Certificate.validDays * 86400)) < 5)
        #expect(Certificate.flowHint(new, own: false, now: now) == nil)
        // still far from expiry: no new certificate
        #expect(!(try Certificate.load(directory: v, certificate: nil, key: nil, hostname: "pi", now: now)).newGenerated)
        // swap during operation
        let t = TLSContext(try Server.tlsContext(old))
        let k2 = try Server.tlsContext(new)
        t.swap(k2)
        #expect(t.context === k2)
    }

    #if canImport(Security)
    /// Independent check with Apple's Security framework: the certificate signature is valid.
    @Test func signatureCheckWithSecurityFramework() throws {
        let k = try P256.LookupKey.new()
        let encoded = try Certificate.generate(key: k, hostname: "check")
        let cert = try #require(SecCertificateCreateWithData(nil, Data(encoded) as CFData))
        let key = try #require(SecCertificateCopyKey(cert))
        // extract tbsCertificate and signature from the DER
        let (tbs, sig) = try Self.parse(encoded)
        var failure: Unmanaged<CFError>?
        let ok = SecKeyVerifySignature(key, .ecdsaSignatureMessageX962SHA256, Data(tbs) as CFData, Data(sig) as CFData, &failure)
        #expect(ok, "\(String(describing: failure?.takeRetainedValue()))")
        #expect(SecCertificateCopySubjectSummary(cert) as String? == "Cinevia check")
    }

    static func parse(_ encoded: [UInt8]) throws -> ([UInt8], [UInt8]) {
        func header(_ o: Int) -> (content: Int, length: Int) {
            let l = Int(encoded[o + 1])
            if l < 0x80 { return (o + 2, l) }
            let n = l & 0x7F
            var v = 0
            for i in 0..<n { v = v << 8 | Int(encoded[o + 2 + i]) }
            return (o + 2 + n, v)
        }
        let outer = header(0)
        let t = header(outer.content)
        let tbs = Array(encoded[outer.content..<(t.content + t.length)])
        let alg = header(t.content + t.length)
        let bits = header(alg.content + alg.length)
        return (tbs, Array(encoded[(bits.content + 1)..<(bits.content + bits.length)]))
    }
    #endif
}
