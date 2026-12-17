#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll
import NIOConcurrencyHelpers

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Quellen zur Laufzeit (Server-Sitzung 31, Einrichtung im Browser): die aus der Konfiguration bleiben
/// fest, dazu kommen Ordner aus `POST /quellen`, gemerkt in `<daten>/quellen.json`. Jede Aenderung
/// meldet `geaendert` mit der neuen Liste (Katalog setzen, Einlesen anstossen).
final class Quellenverwaltung: Sendable {
    enum Fehler: Error, Equatable {
        /// Feld `pfad` ungueltig: Meldung fuer `feld_ungueltig`.
        case feld(Meldung)
        /// Schon Quelle, liegt in einer oder enthaelt eine (409 `quelle_ueberschneidung`).
        case ueberschneidung(pfad: String, quelle: String)
        /// Aus der Konfiguration (409 `quelle_fest`).
        case fest(String)
        case unbekannt(String)
    }

    struct Stand: Sendable {
        var konfiguriert: [String]
        var api: [String]
        var alle: [String] { konfiguriert + api.filter { !konfiguriert.contains($0) } }
    }

    static let dateiname = "quellen.json"
    let datei: String
    private let stand: NIOLockedValueBox<Stand>
    private let geaendertBox = NIOLockedValueBox<Rueckruf<@Sendable ([Katalog.Quelle], _ neu: String?) -> Void>?>(nil)

    /// Ordner, die weder Quelle sein noch eine enthalten duerfen (ohne Links): das Datenverzeichnis (Schluessel,
    /// Token-Datenbank). Dazu gelten `/` und die Systemordner in `systemordner` (SECURITY.md "Files").
    let gesperrt: [String]
    static let systemordner = ["/proc", "/sys", "/dev", "/run", "/etc", "/boot", "/root", "/usr", "/bin", "/sbin", "/lib", "/private/etc", "/System"]
    /// Nur genau diese (darunter darf eine Quelle liegen, etwa `/var/lib/medien`).
    static let systemordnerGenau = ["/", "/var", "/var/lib", "/private", "/private/var", "/home", "/Users", "/mnt", "/media"]

    init(konfiguriert: [String], datenverzeichnis: String) {
        datei = datenverzeichnis + "/" + Self.dateiname
        gesperrt = [Posix.echterPfad(datenverzeichnis) ?? Posix.absolut(datenverzeichnis)]
        stand = NIOLockedValueBox(Stand(konfiguriert: konfiguriert, api: Self.lesen(datei)))
    }

    /// Wird nach jeder Aenderung mit allen Quellen und dem neuen bzw. entfernten Pfad gerufen.
    func beiAenderung(_ f: @escaping @Sendable ([Katalog.Quelle], _ pfad: String?) -> Void) {
        geaendertBox.withLockedValue { $0 = Rueckruf(f) }
    }

    var pfade: [String] { stand.withLockedValue { $0.alle } }
    var quellen: [Katalog.Quelle] { Katalog.quellen(aus: pfade) }
    /// Aus `POST /quellen` (in `quellen.json`), also entfernbar.
    func entfernbar(_ pfad: String) -> Bool { stand.withLockedValue { !$0.konfiguriert.contains(pfad) && $0.api.contains(pfad) } }

    /// Liegt `pfad` in einer Quelle (oder ist eine)?
    func istQuelle(_ pfad: String) -> Bool {
        pfade.contains { Self.liegtIn(pfad, $0) }
    }

    static func liegtIn(_ pfad: String, _ ordner: String) -> Bool {
        pfad == ordner || ordner == "/" || pfad.hasPrefix(ordner + "/")
    }

    /// Prueft und merkt sich den Ordner; liefert die neue Quelle.
    func hinzufuegen(_ eingabe: String) throws(Fehler) -> Katalog.Quelle {
        let roh = eingabe.ohneRand(" ")
        guard roh.hasPrefix("/"), !roh.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else {
            throw .feld(Meldung("pfad_absolut"))
        }
        let pfad = Posix.absolut(roh)
        guard Posix.info(pfad)?.istVerzeichnis == true else { throw .feld(Meldung("kein_ordner", ["pfad": .text(pfad)])) }
        guard access(pfad, R_OK | X_OK) == 0 else { throw .feld(Meldung("nicht_lesbar", ["pfad": .text(pfad)])) }
        guard !gesperrt(pfad) else { throw .feld(Meldung("quelle_gesperrt", ["pfad": .text(pfad)])) }
        let ergebnis: Result<[Katalog.Quelle], Fehler> = stand.withLockedValue { s in
            let alle = Katalog.quellen(aus: s.alle)
            if let q = alle.first(where: { Self.liegtIn(pfad, $0.pfad) || Self.liegtIn($0.pfad, pfad) }) {
                return .failure(.ueberschneidung(pfad: pfad, quelle: q.id))
            }
            var neu = s
            neu.api.append(pfad)
            do { try Self.schreiben(datei, neu.api) } catch { return .failure(.feld(Meldung("nicht_lesbar", ["pfad": .text(datei)]))) }
            s = neu
            return .success(Katalog.quellen(aus: neu.alle))
        }
        let alle = try ergebnis.get()
        geaendertBox.withLockedValue { $0 }?.aufruf(alle, pfad)
        return alle.first { $0.pfad == pfad }!
    }

    /// `/`, ein Systemordner (oder einer darin), oder ein Ordner, der das Datenverzeichnis enthaelt oder darin liegt;
    /// ueber Links aufgeloest. Mit einer solchen Quelle waeren Links auf Schluessel und Token-Datenbank "in einer Quelle".
    func gesperrt(_ pfad: String) -> Bool {
        let echt = Posix.echterPfad(pfad) ?? pfad
        if Self.systemordnerGenau.contains(echt) || Self.systemordner.contains(where: { Self.liegtIn(echt, $0) }) { return true }
        return gesperrt.contains { Self.liegtIn(echt, $0) || Self.liegtIn($0, echt) }
    }

    /// Vergisst eine mit `hinzufuegen` aufgenommene Quelle.
    func entfernen(id: String) throws(Fehler) -> Katalog.Quelle {
        let ergebnis: Result<(Katalog.Quelle, [Katalog.Quelle]), Fehler> = stand.withLockedValue { s in
            guard let q = Katalog.quellen(aus: s.alle).first(where: { $0.id == id }) else { return .failure(.unbekannt(id)) }
            guard !s.konfiguriert.contains(q.pfad) else { return .failure(.fest(id)) }
            var neu = s
            neu.api.removeAll { $0 == q.pfad }
            do { try Self.schreiben(datei, neu.api) } catch { return .failure(.feld(Meldung("nicht_lesbar", ["pfad": .text(datei)]))) }
            s = neu
            return .success((q, Katalog.quellen(aus: neu.alle)))
        }
        let (q, alle) = try ergebnis.get()
        geaendertBox.withLockedValue { $0 }?.aufruf(alle, q.pfad)
        return q
    }

    private struct Datei: Codable { var quellen: [String] }

    static func lesen(_ pfad: String) -> [String] {
        guard let b = Posix.lesen(pfad, hoechstens: 1 << 20), let d = try? JSONDecoder().decode(Datei.self, from: Data(b)) else { return [] }
        return d.quellen.filter { $0.hasPrefix("/") }.map(Posix.absolut)
    }

    static func schreiben(_ pfad: String, _ quellen: [String]) throws {
        let e = JSONEncoder()
        // lesbar fuer den, der die Datei oeffnet: Pfade ohne \/
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try Posix.schreibeAtomar(pfad, Array(try e.encode(Datei(quellen: quellen))))
    }
}
