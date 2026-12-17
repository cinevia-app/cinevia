#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CSQLite
import FilmhortProtokoll
import Foundation

/// Sicherung pruefen ohne Handarbeit (Server-Sitzung 44, Auftrag 38 Punkt 3): eine Sicherung ist nur so gut wie ihre
/// Wiederherstellung. Nach jeder Sicherung spielt der Server den neuen Stand mit demselben Code wie
/// `filmhort-server wiederherstellen` in ein Wegwerf-Verzeichnis zurueck und prueft dort, was zurueckkam:
/// - jede Datei mit Groesse und SHA-256 wie in `stand.json` (vor und nach dem Kopieren),
/// - jede Datenbank oeffnet nur lesend und besteht `PRAGMA quick_check`,
/// - Tokens, Kopplungen, Titel, Wiedergabestaende, Listeneintraege (Merkliste), Einstellungen und Quellen in derselben
///   Zahl wie beim Sichern (`stand.json` `inhalt`, gezaehlt an den Kopien im Stand, bevor er fertig war).
/// Das Wegwerf-Verzeichnis liegt im Ordner der Sicherungen (`.pruefen-<Stand>`, dort ist Platz, und es landet nicht auf
/// der Karte, wenn die Sicherungen auf der Platte liegen) und wird danach geloescht. Das Ergebnis steht als
/// `sicherung_geprueft` in `/server`, `/gesundheit` und `/einstellungen` und ueberlebt Neustarts in
/// `<daten>/sicherung-geprueft.json`.
extension Sicherung {
    static let geprueftDatei = "sicherung-geprueft.json"
    static let pruefPraefix = ".pruefen-"

    /// Was ein Stand enthaelt (`stand.json` `inhalt`, seit Server-Sitzung 44); nil = Datei oder Tabelle fehlt.
    struct Inhalt: Codable, Sendable, Equatable {
        var tokens: Int?
        var kopplungen: Int?
        var titel: Int?
        var wiedergabestaende: Int?
        var listeneintraege: Int?
        var einstellungen: Int?
        var quellen: Int?

        /// "3 Tokens, 2 Kopplungen, 135 Titel, ..." (fuer Log und Audit, nie fuer `/gesundheit`).
        var text: String {
            let teile: [(String, Int?)] = [("Tokens", tokens), ("Kopplungen", kopplungen), ("Titel", titel), ("Wiedergabestaende", wiedergabestaende),
                                          ("Listeneintraege", listeneintraege), ("Einstellungen", einstellungen), ("Quellen", quellen)]
            return teile.compactMap { n, w in w.map { "\($0) \(n)" } }.joined(separator: ", ")
        }
    }

    /// Zaehlt in einem Ordner mit den Dateien eines Standes (der Stand selbst oder das zurueckgespielte
    /// Datenverzeichnis). Wirft, wenn eine Datenbank nicht lesbar ist oder `quick_check` nicht "ok" sagt, oder wenn
    /// `einstellungen.json`/`quellen.json` kein gueltiges JSON sind. Schreibt nichts (Datenbanken `immutable`).
    static func inhaltZaehlen(_ ordner: String) throws -> Inhalt {
        var i = Inhalt()
        if Posix.info(ordner + "/zugang.sqlite") != nil {
            let z = try zaehlen(ordner + "/zugang.sqlite", ["token", "geraet"])
            i.tokens = z["token"]; i.kopplungen = z["geraet"]
        }
        if Posix.info(ordner + "/katalog.sqlite") != nil {
            let k = try zaehlen(ordner + "/katalog.sqlite", ["titel", "fortschritt", "liste_eintrag"])
            i.titel = k["titel"]; i.wiedergabestaende = k["fortschritt"]; i.listeneintraege = k["liste_eintrag"]
        }
        if Posix.info(ordner + "/abgleich.sqlite") != nil { _ = try zaehlen(ordner + "/abgleich.sqlite", []) }
        if let b = Posix.lesen(ordner + "/einstellungen.json", hoechstens: 1 << 20) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(b)) as? [String: Any] else { throw Fehler.kein("einstellungen.json ist kein JSON-Objekt") }
            i.einstellungen = o.count
        }
        if let b = Posix.lesen(ordner + "/" + Quellenverwaltung.dateiname, hoechstens: 1 << 20) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(b)) as? [String: Any], let q = o["quellen"] as? [Any] else {
                throw Fehler.kein("\(Quellenverwaltung.dateiname) ist nicht lesbar")
            }
            i.quellen = q.count
        }
        return i
    }

    /// Oeffnet eine Datenbank nur lesend und unveraenderlich (kein -wal, kein -shm, keine Sperre: die Pruefsummen der
    /// Kopie bleiben), prueft sie mit `quick_check` und zaehlt die Zeilen der genannten Tabellen (fehlt eine: nicht im
    /// Ergebnis).
    static func zaehlen(_ pfad: String, _ tabellen: [String]) throws -> [String: Int] {
        var uri = "file:"
        for c in pfad.unicodeScalars {
            switch c {
            case "%": uri += "%25"
            case "?": uri += "%3f"
            case "#": uri += "%23"
            default: uri.unicodeScalars.append(c)
            }
        }
        uri += "?immutable=1"
        var h: OpaquePointer?
        guard sqlite3_open_v2(uri, &h, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let h else {
            let m = h.map { String(cString: sqlite3_errmsg($0)) } ?? "oeffnen"
            if let h { sqlite3_close(h) }
            throw Fehler.sqlite("\(Posix.dateiname(pfad)): \(m)")
        }
        defer { sqlite3_close(h) }
        func erste(_ sql: String) throws -> String? {
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(h, sql, -1, &s, nil) == SQLITE_OK, let s else {
                throw Fehler.sqlite("\(Posix.dateiname(pfad)): \(String(cString: sqlite3_errmsg(h)))")
            }
            defer { sqlite3_finalize(s) }
            switch sqlite3_step(s) {
            case SQLITE_ROW: return sqlite3_column_text(s, 0).map { String(cString: $0) }
            case SQLITE_DONE: return nil
            default: throw Fehler.sqlite("\(Posix.dateiname(pfad)): \(String(cString: sqlite3_errmsg(h)))")
            }
        }
        let pruefung = try erste("PRAGMA quick_check")
        guard pruefung == "ok" else { throw Fehler.sqlite("\(Posix.dateiname(pfad)): quick_check \(pruefung ?? "ohne Ergebnis")") }
        var r: [String: Int] = [:]
        for t in tabellen where try erste("SELECT name FROM sqlite_master WHERE type = 'table' AND name = '\(t)'") != nil {
            r[t] = Int(try erste("SELECT count(*) FROM \(t)") ?? "") ?? 0
        }
        return r
    }

    /// Spielt `ordner` (ein Stand) probeweise in `<Ordner der Sicherungen>/.pruefen-<Stand>` zurueck und prueft, was
    /// zurueckkam; loescht das Wegwerf-Verzeichnis danach in jedem Fall. Wirft nie: ein Fehler wird zum Befund.
    static func trockenlauf(_ ordner: String, jetzt: Int64 = Posix.jetzt) -> (SicherungGeprueft, Inhalt?) {
        let am = Zeitformat.iso(jetzt)
        var standZeit = Posix.dateiname(ordner)
        func fehler(_ code: String, _ text: String) -> (SicherungGeprueft, Inhalt?) {
            (SicherungGeprueft(stand: standZeit, am: am, ergebnis: SicherungGeprueft.fehler, befund: text, befundCode: code), nil)
        }
        let eltern = String(ordner.split(separator: "/", omittingEmptySubsequences: false).dropLast().joined(separator: "/"))
        let ziel = (eltern.isEmpty ? "." : eltern) + "/" + pruefPraefix + Posix.dateiname(ordner)
        do {
            // Vorher: stand.json und jede Datei gegen Groesse und SHA-256 (wie `wiederherstellen`)
            let stand: Stand
            do { stand = try pruefen(ordner) } catch let f as Fehler {
                if case let .pruefsumme(n) = f { return fehler("pruefsumme", "Pruefsumme von \(n) stimmt nicht; die Sicherung ist beschaedigt") }
                return fehler(Posix.info(ordner + "/" + standDatei) == nil ? "keine_sicherung" : "nicht_lesbar", "Stand nicht lesbar: \(Self.ohnePfad(f.description, ordner))")
            }
            standZeit = stand.zeit
            guard stand.schema <= Katalog.schemaVersion else { return fehler("schema_neuer", Fehler.neuer(stand.schema).description) }
            try? loeschenRekursiv(ziel)
            defer { try? loeschenRekursiv(ziel) }
            let w = try wiederherstellen(von: ordner, daten: ziel, jetzt: jetzt)
            // Nachher: dieselben Bytes im zurueckgespielten Verzeichnis
            for e in stand.dateien where w.dateien.contains(e.name) {
                guard Posix.info(ziel + "/" + e.name).map({ Int64($0.groesse) }) == e.bytes, try summe(ziel + "/" + e.name) == e.sha256 else {
                    return fehler("pruefsumme", "\(e.name) kam beim Zurueckspielen anders an (Groesse oder Pruefsumme)")
                }
            }
            let inhalt: Inhalt
            do { inhalt = try inhaltZaehlen(ziel) } catch {
                return fehler("nicht_lesbar", "Nach dem Zurueckspielen nicht lesbar: \(Self.ohnePfad(String(describing: error), ziel))")
            }
            if let soll = stand.inhalt, soll != inhalt {
                return fehler("unvollstaendig", "Nach dem Zurueckspielen fehlt etwas: gesichert \(soll.text), zurueck \(inhalt.text)")
            }
            let n = w.dateien.count
            let text = "Zurueckgespielt und geprueft: \(n) Dateien, Pruefsummen gleich, Datenbanken lesbar"
                + (stand.inhalt == nil ? " (Stand ohne Zaehlung, aelter als Server-Sitzung 44)" : ", Inhalt vollstaendig")
            return (SicherungGeprueft(stand: stand.zeit, am: am, ergebnis: SicherungGeprueft.ok, befund: text), inhalt)
        } catch {
            return fehler("fehler", "Trockenlauf fehlgeschlagen: \(Self.ohnePfad(String(describing: error), ziel))")
        }
    }

    /// Pfade aus Meldungen nehmen (`/gesundheit` ist ohne Token lesbar).
    static func ohnePfad(_ text: String, _ pfad: String) -> String {
        text.split(separator: pfad + "/", omittingEmptySubsequences: false).joined()
            .split(separator: pfad, omittingEmptySubsequences: false).joined()
    }

    /// Letzter Befund aus dem Datenverzeichnis (ueberlebt Neustarts).
    static func geprueftLesen(daten: String) -> SicherungGeprueft? {
        Posix.lesen(daten + "/" + geprueftDatei, hoechstens: 1 << 16).flatMap { try? Protokoll.decoder.decode(SicherungGeprueft.self, from: Data($0)) }
    }

    static func geprueftSchreiben(_ g: SicherungGeprueft, daten: String) throws {
        let teil = daten + "/" + geprueftDatei + ".teil"
        try schreiben(Array(try Protokoll.encoder.encode(g)), teil)
        try Posix.umbenennen(teil, daten + "/" + geprueftDatei)
    }
}
