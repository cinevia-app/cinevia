#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import NIOSSL

/// Selbst signiertes Zertifikat (ECDSA P-256) fuer den Server. Clients vertrauen ihm ueber den
/// Fingerabdruck (Kopplung), nicht ueber eine Zertifizierungsstelle. Laeuft es bald ab, wird es
/// mit demselben Schluessel neu signiert, damit die Schluessel-Kennung (SPKI) gleich bleibt.
enum Zertifikat {
    static let gueltigTage: Int64 = 825   // Obergrenze, die Apple fuer TLS-Serverzertifikate zulaesst
    static let erneuernTage: Int64 = 30

    struct Material {
        let kette: [NIOSSLCertificate]
        let schluessel: NIOSSLPrivateKey
        /// SHA-256 ueber das Zertifikat (DER), Hex mit Doppelpunkten.
        let fingerabdruck: String
        /// SHA-256 ueber SubjectPublicKeyInfo, Base64 (wie pin-sha256).
        let schluesselKennung: String
        let neuErzeugt: Bool
        /// Ablauf des Blattzertifikats (Unix-Sekunden).
        var gueltigBis: Int64 = 0
    }

    /// Hinweis fuers Log: ab `erneuernTage` vor dem Ablauf eine Warnung, danach ein Fehler. Eigene
    /// Zertifikate (`zertifikat`/`schluessel` in der Konfiguration) erneuert der Server nicht selbst.
    static func ablaufHinweis(_ m: Material, eigenes: Bool, jetzt: Int64 = Int64(time(nil))) -> (fehler: Bool, text: String)? {
        let rest = m.gueltigBis - jetzt
        if rest <= 0 { return (true, "TLS-Zertifikat ist seit \(Zeitformat.iso(m.gueltigBis)) abgelaufen" + (eigenes ? "; bitte erneuern (zertifikat in der Konfiguration)" : "")) }
        guard rest < erneuernTage * 86400 else { return nil }
        let tage = (rest + 86399) / 86400
        return (false, "TLS-Zertifikat laeuft in \(tage) Tagen ab (\(Zeitformat.iso(m.gueltigBis)))"
            + (eigenes ? "; bitte erneuern, der Server tauscht eigene Zertifikate nicht selbst" : "; der Server erneuert es mit demselben Schluessel"))
    }

    static func laden(verzeichnis: String, zertifikat: String?, schluessel: String?, rechnername: String,
                      jetzt: Int64 = Int64(time(nil))) throws -> Material {
        if let z = zertifikat, let s = schluessel {
            return try material(zertifikatPfad: z, schluesselPfad: s, neu: false)
        }
        let zPfad = verzeichnis + "/zertifikat.pem", sPfad = verzeichnis + "/schluessel.pem"
        var neu = false
        if !existiert(zPfad) || !existiert(sPfad) {
            try legeVerzeichnisAn(verzeichnis)
            let k = try P256.Schluessel.neu()
            try schreibe(pem("EC PRIVATE KEY", sec1(k)), nach: sPfad, rechte: 0o600)
            try schreibe(pem("CERTIFICATE", try erzeuge(schluessel: k, rechnername: rechnername, jetzt: jetzt)), nach: zPfad, rechte: 0o644)
            neu = true
        } else {
            guard let z = try NIOSSLCertificate.fromPEMFile(zPfad).first else {
                throw TLSFehler.datei("kein Zertifikat in \(zPfad)")
            }
            if Int64(z.notValidAfter) - jetzt < erneuernTage * 86400,
               let d = ausSEC1(try liesText(sPfad)) {
                // derselbe Schluessel: die Schluessel-Kennung (SPKI), die Clients gepinnt haben, bleibt
                let k = P256.Schluessel(privat: d)
                try schreibe(pem("CERTIFICATE", try erzeuge(schluessel: k, rechnername: rechnername, jetzt: jetzt)), nach: zPfad, rechte: 0o644)
                neu = true
            }
        }
        return try material(zertifikatPfad: zPfad, schluesselPfad: sPfad, neu: neu)
    }

    static func material(zertifikatPfad: String, schluesselPfad: String, neu: Bool) throws -> Material {
        let kette = try NIOSSLCertificate.fromPEMFile(zertifikatPfad)
        guard let blatt = kette.first else { throw TLSFehler.datei("kein Zertifikat in \(zertifikatPfad)") }
        let schluessel = try NIOSSLPrivateKey(file: schluesselPfad, format: .pem)
        let der = try blatt.toDERBytes()
        let spki = try blatt.extractPublicKey().toSPKIBytes()
        return Material(kette: kette, schluessel: schluessel,
                        fingerabdruck: hex(SHA256.hash(der), trenner: ":"),
                        schluesselKennung: Base64.kodiere(SHA256.hash(spki)), neuErzeugt: neu,
                        gueltigBis: Int64(blatt.notValidAfter))
    }

    // MARK: Erzeugen

    static let oidEcdsaSha256 = DER.oid("1.2.840.10045.4.3.2")
    static let oidEcPublicKey = DER.oid("1.2.840.10045.2.1")
    static let oidP256 = DER.oid("1.2.840.10045.3.1.7")

    /// X.509-v3-Zertifikat (RFC 5280), DER. `ca` nur fuer Tests (Kanalvertrauen mit CA-Datei): selbst signiert wie die
    /// Zertifikate von `openssl req -x509`, mit CA:TRUE und keyCertSign, damit es als Wurzel taugt.
    static func erzeuge(schluessel k: P256.Schluessel, rechnername: String, jetzt: Int64 = Int64(time(nil)), ca: Bool = false) throws -> [UInt8] {
        var seriennummer = try P256.zufallsBytes(16)
        seriennummer[0] &= 0x7F
        let name = DER.folge(DER.menge(DER.folge(DER.oid("2.5.4.3"), DER.utf8("\(Produkt.name) \(rechnername)"))))
        let algorithmus = DER.folge(oidEcdsaSha256)
        let gueltigkeit = DER.folge(DER.zeit(jetzt - 86400), DER.zeit(jetzt + gueltigTage * 86400))
        let spki = DER.folge(DER.folge(oidEcPublicKey, oidP256), DER.bitfolge(k.oeffentlichUnkomprimiert))
        var namen = [rechnername, "localhost"]
        if !rechnername.contains(".") { namen.append(rechnername + ".local") }
        let san = DER.folge(namen.flatMap { DER.element(0x82, Array($0.utf8)) } + DER.element(0x87, [127, 0, 0, 1]))
        let erweiterungen = DER.explizit(3, DER.folge(
            DER.folge(DER.oid("2.5.29.19"), DER.boolean(true), DER.oktette(ca ? DER.folge(DER.boolean(true)) : DER.folge())),   // basicConstraints
            DER.folge(DER.oid("2.5.29.15"), DER.boolean(true),
                      DER.oktette(ca ? DER.bitfolgeMitRest([0x84], ungenutzt: 2) : DER.bitfolgeMitRest([0x80], ungenutzt: 7))), // digitalSignature (+ keyCertSign)
            DER.folge(DER.oid("2.5.29.37"), DER.oktette(DER.folge(DER.oid("1.3.6.1.5.5.7.3.1")))),   // serverAuth
            DER.folge(DER.oid("2.5.29.17"), DER.oktette(san))
        ))
        let tbs = DER.folge(DER.explizit(0, DER.ganzzahl(2)), DER.ganzzahl(seriennummer), algorithmus,
                            name, gueltigkeit, name, spki, erweiterungen)
        let (r, s) = try k.signiere(tbs)
        let signatur = DER.folge(DER.ganzzahl(P256.bytes(r)), DER.ganzzahl(P256.bytes(s)))
        return DER.folge(tbs, algorithmus, DER.bitfolge(signatur))
    }

    /// ECPrivateKey (RFC 5915).
    static func sec1(_ k: P256.Schluessel) -> [UInt8] {
        DER.folge(DER.ganzzahl(1), DER.oktette(P256.bytes(k.privat)),
                  DER.explizit(0, oidP256), DER.explizit(1, DER.bitfolge(k.oeffentlichUnkomprimiert)))
    }

    /// Liest den privaten Skalar aus einem eigenen SEC1-PEM (fuer die Erneuerung).
    static func ausSEC1(_ text: String) -> P256.Zahl? {
        let b64 = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Base64.dekodiere(b64) else { return nil }
        let muster: [UInt8] = [0x02, 0x01, 0x01, 0x04, 0x20]
        guard let i = (0..<max(0, der.count - 37)).first(where: { Array(der[$0..<($0 + 5)]) == muster }) else { return nil }
        return P256.zahl(bytes: Array(der[(i + 5)..<(i + 37)]))
    }

    static func pem(_ art: String, _ der: [UInt8]) -> String {
        let b = Array(Base64.kodiere(der))
        var zeilen: [String] = []
        var i = 0
        while i < b.count { zeilen.append(String(b[i..<min(i + 64, b.count)])); i += 64 }
        return "-----BEGIN \(art)-----\n" + zeilen.joined(separator: "\n") + "\n-----END \(art)-----\n"
    }

    // MARK: Dateien

    static func existiert(_ p: String) -> Bool { access(p, F_OK) == 0 }

    static func legeVerzeichnisAn(_ p: String, rechte: mode_t = 0o700) throws {
        var teil = p.hasPrefix("/") ? "" : "."
        for k in p.split(separator: "/") {
            teil += "/" + k
            if mkdir(teil, rechte) != 0, errno != EEXIST {
                throw TLSFehler.datei("Verzeichnis \(teil) nicht anlegbar (Fehler \(errno))")
            }
        }
    }

    static func schreibe(_ text: String, nach pfad: String, rechte: mode_t) throws {
        let tmp = pfad + ".neu"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, rechte)
        guard fd >= 0 else { throw TLSFehler.datei("\(tmp) nicht schreibbar (Fehler \(errno))") }
        let b = Array(text.utf8)
        let n = b.withUnsafeBytes { write(fd, $0.baseAddress, b.count) }
        fchmod(fd, rechte)
        close(fd)
        guard n == b.count, rename(tmp, pfad) == 0 else { throw TLSFehler.datei("\(pfad) nicht geschrieben") }
    }

    static func liesText(_ pfad: String) throws -> String {
        let fd = open(pfad, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw TLSFehler.datei("\(pfad) nicht lesbar") }
        defer { close(fd) }
        var ergebnis: [UInt8] = []
        var puffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = puffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, 4096) }
            if n <= 0 { break }
            ergebnis += puffer[0..<n]
        }
        return String(decoding: ergebnis, as: UTF8.self)
    }
}

extension DER {
    static func bitfolgeMitRest(_ b: [UInt8], ungenutzt: UInt8) -> [UInt8] { element(0x03, [ungenutzt] + b) }
}

enum Base64 {
    static let zeichen = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

    static func kodiere(_ b: [UInt8]) -> String {
        var s: [Character] = []
        var i = 0
        while i < b.count {
            let n = min(3, b.count - i)
            let v = UInt32(b[i]) << 16 | (n > 1 ? UInt32(b[i + 1]) << 8 : 0) | (n > 2 ? UInt32(b[i + 2]) : 0)
            for k in 0..<4 { s.append(k <= n ? zeichen[Int(v >> UInt32(18 - 6 * k) & 0x3F)] : "=") }
            i += 3
        }
        return String(s)
    }

    static func dekodiere(_ s: String) -> [UInt8]? {
        var wert: [Character: UInt32] = [:]
        for (i, z) in zeichen.enumerated() { wert[z] = UInt32(i) }
        var r: [UInt8] = []
        var puffer: UInt32 = 0, bits = 0
        for z in s where z != "=" && !z.isWhitespace {
            guard let v = wert[z] else { return nil }
            puffer = puffer << 6 | v; bits += 6
            if bits >= 8 { bits -= 8; r.append(UInt8(truncatingIfNeeded: puffer >> UInt32(bits))) }
        }
        return r
    }
}
