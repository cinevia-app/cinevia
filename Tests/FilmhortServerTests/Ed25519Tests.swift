#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import Testing
@testable import filmhort_server

/// Ed25519 und SHA-512 ohne Abhaengigkeit (Aktualisierung/Ed25519.swift).
@Suite("Ed25519")
struct Ed25519Tests {
    static func bytes(_ h: String) -> [UInt8] {
        var r: [UInt8] = []
        var i = h.startIndex
        while i < h.endIndex {
            let j = h.index(i, offsetBy: 2)
            r.append(UInt8(h[i..<j], radix: 16)!)
            i = j
        }
        return r
    }

    @Test func sha512Pruefwerte() {
        #expect(hex(SHA512.hash(Array("abc".utf8))).lowercased() == "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
        #expect(hex(SHA512.hash([])).lowercased() == "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e")
        // ueber eine Blockgrenze (112 + 16 Bytes Laenge)
        let lang = [UInt8](repeating: 0x61, count: 1000)
        #if canImport(CryptoKit)
        #expect(SHA512.hash(lang) == Array(CryptoKit.SHA512.hash(data: Data(lang))))
        for n in [111, 112, 127, 128, 129, 239, 240] {
            let d = (0..<n).map { UInt8($0 & 0xFF) }
            #expect(SHA512.hash(d) == Array(CryptoKit.SHA512.hash(data: Data(d))), "\(n) Bytes")
        }
        #endif
    }

    /// RFC 8032 7.1, Test 1 (leere Nachricht) und Test 2 (ein Byte).
    @Test func rfc8032() {
        let seed1 = Self.bytes("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
        let pk1 = Self.bytes("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
        let sig1 = Self.bytes("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
        #expect(Ed25519.oeffentlich(seed: seed1) == pk1)
        #expect(Ed25519.signiere([], seed: seed1) == sig1)
        #expect(Ed25519.pruefe(signatur: sig1, nachricht: [], schluessel: pk1))
        let seed2 = Self.bytes("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
        let pk2 = Self.bytes("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
        let sig2 = Self.bytes("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
        #expect(Ed25519.oeffentlich(seed: seed2) == pk2)
        #expect(Ed25519.pruefe(signatur: sig2, nachricht: [0x72], schluessel: pk2))
        #expect(!Ed25519.pruefe(signatur: sig2, nachricht: [0x73], schluessel: pk2))
        #expect(!Ed25519.pruefe(signatur: sig2, nachricht: [0x72], schluessel: pk1))
    }

    @Test func falscheSignaturen() {
        let seed = [UInt8](repeating: 7, count: 32)
        let pk = Ed25519.oeffentlich(seed: seed)
        let n = Array("filmhort 0.3.1".utf8)
        let s = Ed25519.signiere(n, seed: seed)
        #expect(Ed25519.pruefe(signatur: s, nachricht: n, schluessel: pk))
        for i in [0, 31, 32, 63] {
            var f = s
            f[i] ^= 1
            #expect(!Ed25519.pruefe(signatur: f, nachricht: n, schluessel: pk), "Byte \(i)")
        }
        // S + L: dieselbe Gruppe, aber formbar; muss abgelehnt werden
        var plusL = s
        var uebertrag = 0
        for i in 32..<64 {
            let v = Int(s[i]) + Int(Ed25519.l[i - 32]) + uebertrag
            plusL[i] = UInt8(v & 0xFF)
            uebertrag = v >> 8
        }
        #expect(!Ed25519.pruefe(signatur: plusL, nachricht: n, schluessel: pk))
        #expect(!Ed25519.pruefe(signatur: Array(s.prefix(63)), nachricht: n, schluessel: pk))
        #expect(!Ed25519.pruefe(signatur: s, nachricht: n, schluessel: [UInt8](repeating: 0xFF, count: 32)))
    }

    #if canImport(CryptoKit)
    /// Gegen CryptoKit: Signaturen von dort pruefen, eigene dort pruefen lassen.
    @Test func gegenCryptoKit() throws {
        for i in 0..<8 {
            let k = Curve25519.Signing.PrivateKey()
            let pk = Array(k.publicKey.rawRepresentation)
            #expect(Ed25519.oeffentlich(seed: Array(k.rawRepresentation)) == pk)
            let n = (0..<(i * 37)).map { UInt8(truncatingIfNeeded: $0 &* 13) }
            let s = Array(try k.signature(for: Data(n)))
            #expect(Ed25519.pruefe(signatur: s, nachricht: n, schluessel: pk))
            let eigene = Ed25519.signiere(n, seed: Array(k.rawRepresentation))
            #expect(k.publicKey.isValidSignature(Data(eigene), for: Data(n)))
        }
    }
    #endif
}
