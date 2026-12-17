#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif
import FilmhortProtokoll

/// Schluessel fuer die Kommandozeile am Server-Rechner (Server-Sitzung 86): `cinevia-server kopplung` und `web-link`
/// fragen den laufenden Server, denn wartende Kopplungen liegen nur in seinem Speicher. Der Server legt bei jedem Start
/// einen neuen Schluessel in `<daten>/ort.schluessel` (0600, nur der Dienstnutzer und root lesen ihn). Er gilt nur
/// fuer Anfragen vom selben Rechner ohne Proxy-Kopfzeilen und nur fuer die wenigen Endpunkte in `erlaubt`; in die
/// Datenbank schreibt die Kommandozeile so nie (als root entstuenden sonst Dateien, die dem Dienst nicht gehoeren).
enum Ortsschluessel {
    static let dateiname = "ort.schluessel"
    static let praefix = "mhl_"

    /// Neuer Schluessel, geschrieben nach `<daten>/ort.schluessel`; in der zweiten Zeile die Adresse, unter der der Server
    /// auf diesem Rechner antwortet (Port und TLS auch von der Kommandozeile, nicht nur aus konfiguration.json).
    static func anlegen(_ datenverzeichnis: String, adresse: String) throws -> String {
        let s = praefix + hex(try P256.zufallsBytes(32)).lowercased()
        let pfad = datenverzeichnis + "/" + dateiname, tmp = pfad + ".neu"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PosixFehler.datei(tmp, errno) }
        _ = fchmod(fd, 0o600)
        let b = Array((s + "\n" + adresse + "\n").utf8)
        let n = b.withUnsafeBytes { write(fd, $0.baseAddress, b.count) }
        let e = errno
        close(fd)
        guard n == b.count else { unlink(tmp); throw PosixFehler.datei(tmp, e) }
        guard rename(tmp, pfad) == 0 else { let e = errno; unlink(tmp); throw PosixFehler.datei(pfad, e) }
        return s
    }

    /// Schluessel und Adresse des laufenden Servers, nil ohne Datei oder ohne Leserecht.
    static func lesen(_ datenverzeichnis: String) -> (schluessel: String, adresse: String?)? {
        guard let t = Posix.text(datenverzeichnis + "/" + dateiname, hoechstens: 1024) else { return nil }
        let z = t.split(separator: "\n").map { $0.ohneRand(" \r\t") }
        guard let s = z.first, s.hasPrefix(praefix) else { return nil }
        return (s, z.count > 1 && !z[1].isEmpty ? z[1] : nil)
    }

    /// `https://127.0.0.1:8443`: bei `::` oder `0.0.0.0` die Loopback-Adresse, sonst die gebundene. IPv6 ohne Klammern
    /// (`Abruf.zerlegen` trennt den Port am letzten Doppelpunkt ab).
    static func adresse(tls: Bool, rechner: String, port: Int) -> String {
        let r = ["::", "0.0.0.0", ""].contains(rechner) ? "127.0.0.1" : rechner
        return "\(tls ? "https" : "http")://\(r):\(port)"
    }

    /// Das Token, unter dem Anfragen mit dem Schluessel laufen (nicht in der Datenbank; Audit und Log nennen es).
    static let token = Zugang.Token(nummer: 0, name: "Kommandozeile am Server", geraet: nil, rechte: [.verwalten], angelegt: 0)

    /// Was die Kommandozeile darf: wartende Kopplungen lesen und freigeben, ein Token fuer den Einmal-Link anlegen.
    static func erlaubt(_ ziel: Ziel, _ m: HTTPMethodName) -> Bool {
        switch (ziel, m) {
        case (.pairing, "GET"), (.pairingFreigeben, "POST"), (.tokens, "POST"): true
        default: false
        }
    }
    typealias HTTPMethodName = String

    /// Vom selben Rechner: Gegenstelle ist eine Loopback-Adresse oder die eigene Adresse der Verbindung.
    static func vomSelbenRechner(gegenstelle: String?, eigene: String?) -> Bool {
        guard let g = gegenstelle else { return false }
        if g == "::1" || g.hasPrefix("127.") || g.hasPrefix("::ffff:127.") { return true }
        return g == eigene
    }
}
