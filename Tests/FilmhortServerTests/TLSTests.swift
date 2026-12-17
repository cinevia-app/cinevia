import Foundation
import NIOSSL
import Testing
@testable import filmhort_server
#if canImport(Security)
import Security
#endif

@Suite("TLS: SHA-256, P-256, Zertifikat", .timeLimit(.minutes(3)))
struct TLSTests {
    @Test func sha256Vektoren() {
        // FIPS 180-4 / NIST CAVP
        #expect(hex(SHA256.hash([])) == "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855")
        #expect(hex(SHA256.hash(Array("abc".utf8))) == "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD")
        #expect(hex(SHA256.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
                == "248D6A61D20638B8E5C026930C3E6039A33CE45964FF2167F6ECEDD419DB06C1")
        // In ungleichen Stuecken: eine Million "a"
        var s = SHA256()
        var rest = 1_000_000, n = 1
        while rest > 0 { let k = min(n, rest); s.update([UInt8](repeating: 0x61, count: k)); rest -= k; n = n * 3 + 1 }
        #expect(hex(s.finalize()) == "CDC76E5C9914FB9281A1C7E284D73E67F1809A48A497200E046D39CCC7112CD0")
    }

    @Test func p256OeffentlicherSchluesselUndSignaturNachRFC6979() throws {
        // RFC 6979 A.2.5, ECDSA P-256 mit SHA-256, Nachricht "sample"
        let k = P256.Schluessel(privat: P256.zahl(hex: "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721"))
        #expect(k.oeffentlich.x == P256.zahl(hex: "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6"))
        #expect(k.oeffentlich.y == P256.zahl(hex: "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299"))
        #expect(P256.liegtAufKurve(k.oeffentlich))
        let (r, s) = try k.signiere(Array("sample".utf8),
                                    k: P256.zahl(hex: "A6E3C57DD01ABE90086538398355DD4C3B17AA873382B0F24D6129493D8AAD60"))
        #expect(r == P256.zahl(hex: "EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716"))
        #expect(s == P256.zahl(hex: "F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8"))
        // "test"
        let (r2, s2) = try k.signiere(Array("test".utf8),
                                      k: P256.zahl(hex: "D16B6AE827F17175E040871A1C7EC3500192C4C92677336EC2537ACAEE0008E0"))
        #expect(r2 == P256.zahl(hex: "F1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367"))
        #expect(s2 == P256.zahl(hex: "019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083"))
    }

    @Test func zufallsschluesselLiegenAufKurve() throws {
        for _ in 0..<5 { #expect(P256.liegtAufKurve(try P256.Schluessel.neu().oeffentlich)) }
    }

    @Test func kalender() {
        #expect(DER.kalender(0) == (1970, 1, 1, 0, 0, 0))
        #expect(DER.kalender(1_794_150_000) == (2026, 11, 8, 15, 0, 0))
        #expect(DER.kalender(951_782_400) == (2000, 2, 29, 0, 0, 0))
        #expect(DER.zeit(2_524_608_000) == [0x18, 15] + Array("20500101000000Z".utf8))
    }

    @Test func base64() {
        for n in 0..<10 {
            let b = (0..<n).map { UInt8($0 * 37 & 0xFF) }
            #expect(Base64.kodiere(b) == Data(b).base64EncodedString())
            #expect(Base64.dekodiere(Base64.kodiere(b)) == b)
        }
    }

    static func tempVerzeichnis() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("tls-\(UUID().uuidString)").path
    }

    @Test func zertifikatErzeugenLadenWiederverwenden() throws {
        let basis = Self.tempVerzeichnis()
        defer { try? FileManager.default.removeItem(atPath: basis) }
        let v = basis + "/tls"
        let m1 = try Zertifikat.laden(verzeichnis: v, zertifikat: nil, schluessel: nil, rechnername: "pi")
        #expect(m1.neuErzeugt)
        #expect(m1.fingerabdruck.count == 32 * 3 - 1)
        let rechte = try FileManager.default.attributesOfItem(atPath: v + "/schluessel.pem")[.posixPermissions] as? Int
        #expect(rechte == 0o600)
        let m2 = try Zertifikat.laden(verzeichnis: v, zertifikat: nil, schluessel: nil, rechnername: "pi")
        #expect(!m2.neuErzeugt)
        #expect(m2.fingerabdruck == m1.fingerabdruck)
        // Der private Schluessel laesst sich fuer die Erneuerung zuruecklesen.
        let d = Zertifikat.ausSEC1(try Zertifikat.liesText(v + "/schluessel.pem"))
        #expect(d != nil)
        let neu = try Zertifikat.erzeuge(schluessel: P256.Schluessel(privat: d!), rechnername: "pi")
        let spki = try NIOSSLCertificate(bytes: neu, format: .der).extractPublicKey().toSPKIBytes()
        #expect(Base64.kodiere(SHA256.hash(spki)) == m1.schluesselKennung)
    }

    /// 30 Tage vor Ablauf: Warnung im Log, Erneuerung mit demselben Schluessel (Schluessel-Kennung
    /// bleibt, Fingerabdruck des Zertifikats aendert sich); abgelaufen: Fehler.
    @Test func erneuernVorAblaufMitGleichemSchluessel() throws {
        let basis = Self.tempVerzeichnis()
        defer { try? FileManager.default.removeItem(atPath: basis) }
        let v = basis + "/tls"
        let jetzt = Int64(time(nil))
        let alt = try Zertifikat.laden(verzeichnis: v, zertifikat: nil, schluessel: nil, rechnername: "pi", jetzt: jetzt - 800 * 86400)
        #expect(abs(alt.gueltigBis - (jetzt + 25 * 86400)) < 5)
        let h = try #require(Zertifikat.ablaufHinweis(alt, eigenes: false, jetzt: jetzt))
        #expect(!h.fehler && h.text.contains("in 25 Tagen") && h.text.contains("demselben Schluessel"))
        #expect(Zertifikat.ablaufHinweis(alt, eigenes: true, jetzt: alt.gueltigBis + 1)?.fehler == true)
        let neu = try Zertifikat.laden(verzeichnis: v, zertifikat: nil, schluessel: nil, rechnername: "pi", jetzt: jetzt)
        #expect(neu.neuErzeugt)
        #expect(neu.schluesselKennung == alt.schluesselKennung)
        #expect(neu.fingerabdruck != alt.fingerabdruck)
        #expect(abs(neu.gueltigBis - (jetzt + Zertifikat.gueltigTage * 86400)) < 5)
        #expect(Zertifikat.ablaufHinweis(neu, eigenes: false, jetzt: jetzt) == nil)
        // noch weit vom Ablauf: kein neues Zertifikat
        #expect(!(try Zertifikat.laden(verzeichnis: v, zertifikat: nil, schluessel: nil, rechnername: "pi", jetzt: jetzt)).neuErzeugt)
        // Tausch im Betrieb
        let t = TLSKontext(try Server.tlsKontext(alt))
        let k2 = try Server.tlsKontext(neu)
        t.tauschen(k2)
        #expect(t.kontext === k2)
    }

    #if canImport(Security)
    /// Unabhaengige Pruefung mit Apples Security-Framework: Signatur des Zertifikats stimmt.
    @Test func signaturPruefenMitSecurityFramework() throws {
        let k = try P256.Schluessel.neu()
        let der = try Zertifikat.erzeuge(schluessel: k, rechnername: "pruefung")
        let cert = try #require(SecCertificateCreateWithData(nil, Data(der) as CFData))
        let key = try #require(SecCertificateCopyKey(cert))
        // tbsCertificate und Signatur aus dem DER herauslesen
        let (tbs, sig) = try Self.zerlege(der)
        var fehler: Unmanaged<CFError>?
        let ok = SecKeyVerifySignature(key, .ecdsaSignatureMessageX962SHA256, Data(tbs) as CFData, Data(sig) as CFData, &fehler)
        #expect(ok, "\(String(describing: fehler?.takeRetainedValue()))")
        #expect(SecCertificateCopySubjectSummary(cert) as String? == "Cinevia pruefung")
    }

    static func zerlege(_ der: [UInt8]) throws -> ([UInt8], [UInt8]) {
        func kopf(_ o: Int) -> (inhalt: Int, laenge: Int) {
            let l = Int(der[o + 1])
            if l < 0x80 { return (o + 2, l) }
            let n = l & 0x7F
            var v = 0
            for i in 0..<n { v = v << 8 | Int(der[o + 2 + i]) }
            return (o + 2 + n, v)
        }
        let aussen = kopf(0)
        let t = kopf(aussen.inhalt)
        let tbs = Array(der[aussen.inhalt..<(t.inhalt + t.laenge)])
        let alg = kopf(t.inhalt + t.laenge)
        let bits = kopf(alg.inhalt + alg.laenge)
        return (tbs, Array(der[(bits.inhalt + 1)..<(bits.inhalt + bits.laenge)]))
    }
    #endif
}
