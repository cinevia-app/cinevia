#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CSQLite
import FilmhortProtokoll
import Logging

/// Sicherung des Datenverzeichnisses (Server-Sitzung 22, docs/betrieb.md 11): `sichern` legt unter
/// `<nach>/sicherung-<UTC-Zeit>/` einen vollstaendigen Stand an, `wiederherstellen` spielt ihn zurueck.
///
/// - Datenbanken (`katalog.sqlite`, `zugang.sqlite`, `abgleich.sqlite`) mit `VACUUM INTO`: eine Lese-
///   transaktion, also konsistent, auch waehrend der Server schreibt; ohne `-wal`/`-shm`.
/// - Tokens liegen in `zugang.sqlite` nur als SHA-256 (nie im Klartext); Geraete und Kopplungen ebenso.
/// - `einstellungen.json`, `konfiguration.json`, `quellen.json` und `tls/` (Zertifikat und Schluessel: ohne sie aendert sich
///   der Fingerabdruck und jedes gekoppelte Geraet muesste neu koppeln) als Kopie, dazu `aktualisierung/kanal-vertrauen.json`
///   (im Web-Client bestaetigter Fingerabdruck des Aktualisierungskanals), wenn es sie gibt.
/// - `export.json`: Katalogexport Version 4 ohne Tokens als Beilage (lesbar, auf jeden Server importierbar).
/// - `stand.json`: Zeit, Version, Schema und je Datei Groesse und SHA-256; der Ordner entsteht als `.teil`
///   und wird erst am Ende umbenannt, ein abgebrochener Lauf hinterlaesst keinen halben Stand.
/// Nicht dabei: `audit.jsonl` (Protokoll, waechst), `bilder/` (Zwischenspeicher, laedt neu), `web/`.
enum Sicherung {
    static let datenbanken = ["katalog.sqlite", "zugang.sqlite", "abgleich.sqlite"]
    /// `quellen.json`: Quellen aus `POST /quellen` (Einrichtung im Browser); fehlte bis Server-Sitzung 38, nach dem
    /// Wiederherstellen waren die im Browser gewaehlten Ordner weg.
    static let dateien = ["einstellungen.json", "konfiguration.json", Quellenverwaltung.dateiname]
    /// Im Web-Client bestaetigtes Vertrauen in den Aktualisierungskanal (Kanalvertrauen); fehlte bis Server-Sitzung 54,
    /// nach dem Wiederherstellen musste der Fingerabdruck neu bestaetigt werden (Liste 54 Punkt 5).
    static let kanalvertrauen = "aktualisierung/kanal-vertrauen.json"
    /// Vermerk im Datenverzeichnis: aus welchem Stand zuletzt wiederhergestellt (`sicherung_wiederhergestellt`).
    static let vermerkDatei = "wiederhergestellt.json"
    static let tlsOrdner = "tls"
    static let praefix = "sicherung-"
    static let standDatei = "stand.json"
    static let exportDatei = "export.json"
    /// So viele Staende behaelt die taegliche Sicherung.
    static let aufbewahrenStandard = 7

    struct Eintrag: Codable, Sendable, Equatable {
        var name: String
        var bytes: Int64
        var sha256: String
    }

    struct Stand: Codable, Sendable, Equatable {
        var format = 1
        var zeit: String
        var version: String
        var schema: Int
        var titel: Int?
        var dateien: [Eintrag]
        /// Gezaehlt an den Kopien, bevor der Stand fertig war (Server-Sitzung 44); der Trockenlauf vergleicht damit.
        var inhalt: Inhalt?
    }

    enum Fehler: Error, CustomStringConvertible {
        case sqlite(String)
        case pruefsumme(String)
        case kein(String)
        case laeuft(String)
        case neuer(Int)
        var description: String {
            switch self {
            case let .sqlite(m): "SQLite: \(m)"
            case let .pruefsumme(n): "Pruefsumme von \(n) stimmt nicht; die Sicherung ist beschaedigt"
            case let .kein(m): m
            case let .laeuft(d): "Der Server laeuft mit \(d) (Sperre \(d)/\(sperrdatei)); erst stoppen"
            case let .neuer(s): "Die Sicherung stammt von einer neueren Fassung (Schema \(s), diese kennt \(Katalog.schemaVersion)); erst diese Fassung installieren"
            }
        }
    }

    /// `sicherung-2026-11-10T033000Z`: sortiert nach Zeit, ohne Doppelpunkte (Windows, Samba).
    static func name(_ jetzt: Int64) -> String {
        praefix + String(Zeitformat.iso(jetzt).filter { $0 != ":" })
    }

    /// Ordner mit Sicherungen unter `nach`, aelteste zuerst (ohne `.teil`).
    static func staende(_ nach: String) -> [String] {
        Posix.eintraege(nach).filter { $0.hasPrefix(praefix) && !$0.hasSuffix(".teil") && Posix.info(nach + "/" + $0)?.istVerzeichnis == true }.sorted()
    }

    // MARK: Sichern

    /// Legt einen Stand an und liefert seinen Ordner. `katalog`: offener Katalog des laufenden Servers
    /// (sonst wird er geoeffnet) fuer den Export.
    @discardableResult
    /// `konfiguration`: Pfad der konfiguration.json, wenn sie nicht im Datenverzeichnis liegt (systemd: /etc/filmhort).
    static func sichern(daten: String, nach: String, konfiguration: String? = nil, katalog offen: Katalog? = nil,
                        jetzt: Int64 = Posix.jetzt) throws -> (ordner: String, stand: Stand) {
        guard Posix.info(daten + "/katalog.sqlite") != nil else { throw Fehler.kein("Kein Katalog in \(daten)") }
        // gebuendelte Wiedergabestaende gehoeren in die Sicherung (die Kopie liest die Datei, nicht den Speicher)
        try offen?.fortschrittSichern()
        try ordnerAnlegen(nach, rechte: 0o700)
        let ziel = nach + "/" + name(jetzt)
        let teil = ziel + ".teil"
        if Posix.info(ziel) != nil { throw Fehler.kein("\(ziel) gibt es schon") }
        try loeschenRekursiv(teil)
        try ordnerAnlegen(teil, rechte: 0o700)
        do {
            for d in datenbanken where Posix.info(daten + "/" + d) != nil {
                try vacuumInto(daten + "/" + d, teil + "/" + d)
            }
            for d in dateien {
                let quelle = d == Konfiguration.dateiname ? konfiguration ?? daten + "/" + d : daten + "/" + d
                if Posix.info(quelle) != nil { try kopieren(quelle, teil + "/" + d) }
            }
            if Posix.info(daten + "/" + kanalvertrauen)?.istVerzeichnis == false, !Posix.istLink(daten + "/" + kanalvertrauen) {
                try ordnerAnlegen(teil + "/aktualisierung", rechte: 0o700)
                try kopieren(daten + "/" + kanalvertrauen, teil + "/" + kanalvertrauen)
            }
            if Posix.info(daten + "/" + tlsOrdner)?.istVerzeichnis == true {
                try ordnerAnlegen(teil + "/" + tlsOrdner, rechte: 0o700)
                for d in Posix.eintraege(daten + "/" + tlsOrdner).sorted() where Posix.info(daten + "/" + tlsOrdner + "/" + d)?.istVerzeichnis == false {
                    try kopieren(daten + "/" + tlsOrdner + "/" + d, teil + "/" + tlsOrdner + "/" + d)
                }
            }
            // Der Export liest aus dem Original (wie `exportieren`), nie aus der Kopie: die bliebe sonst nicht unberuehrt
            let katalog = try offen ?? Katalog(pfad: daten + "/katalog.sqlite")
            let e = try katalog.exportieren(jetzt: jetzt)
            try schreiben(Array(try e.text().utf8), teil + "/" + exportDatei)
            var eintraege: [Eintrag] = []
            for n in inhalt(teil) { eintraege.append(Eintrag(name: n, bytes: Int64(Posix.info(teil + "/" + n)?.groesse ?? 0), sha256: try summe(teil + "/" + n))) }
            let stand = Stand(zeit: Zeitformat.iso(jetzt), version: Produkt.version, schema: Katalog.schemaVersion, titel: e.titel.count, dateien: eintraege,
                              inhalt: try inhaltZaehlen(teil))
            try schreiben(Array(try Protokoll.encoder.encode(stand)), teil + "/" + standDatei)
            try Posix.umbenennen(teil, ziel)
            return (ziel, stand)
        } catch {
            try? loeschenRekursiv(teil)
            throw error
        }
    }

    /// Aeltere Staende ueber `behalten` hinaus loeschen; liefert die geloeschten Namen.
    @discardableResult
    static func aufraeumen(_ nach: String, behalten: Int) throws -> [String] {
        let alle = staende(nach)
        guard alle.count > behalten else { return [] }
        let weg = Array(alle.prefix(alle.count - behalten))
        for n in weg { try loeschenRekursiv(nach + "/" + n) }
        return weg
    }

    // MARK: Taeglich

    /// Zeit eines Standes aus seinem Namen (`sicherung-2026-11-10T033000Z`).
    static func zeit(_ name: String) -> Int64? {
        guard name.hasPrefix(praefix) else { return nil }
        var t = String(name.dropFirst(praefix.count))
        guard t.count == 18 else { return nil }
        t.insert(":", at: t.index(t.startIndex, offsetBy: 13))
        t.insert(":", at: t.index(t.startIndex, offsetBy: 16))
        return Zeitformat.ausISO(t)
    }

    /// So lange nach der eingestellten Uhrzeit holt der Server eine verpasste Sicherung nach (Neustart,
    /// Stromausfall); danach wartet er auf den naechsten Tag.
    static let nachholenSekunden: Int64 = 6 * 3600
    /// Bis so lange nach der Uhrzeit gilt eine Sicherung als puenktlich (die Schleife prueft alle 30 s).
    static let puenktlichSekunden: Int64 = 120

    /// Ist eine taegliche Sicherung faellig? `minute`: eingestellte Minute des Tages (Ortszeit), `letzte`:
    /// Zeit des neuesten Standes im Ordner (ueberlebt Neustarts), `gesetzt`: wann `sicherung_taeglich` seit dem
    /// Start ueber die API eingeschaltet oder geaendert wurde.
    ///
    /// Puenktlich (bis 2 Minuten nach der Uhrzeit) sichert der Server, wenn es seit der Uhrzeit noch keinen
    /// Stand gibt. Spaeter holt er nur nach, was er wirklich verpasst hat (Server-Sitzung 25, Befund der
    /// App-Sitzung): die Einstellung galt zur Uhrzeit schon (nicht erst danach eingeschaltet oder auf eine
    /// schon vergangene Uhrzeit gestellt), und die letzte Sicherung fehlt oder ist aelter als 24 Stunden.
    /// Sonst wartet er bis zur Uhrzeit am naechsten Tag.
    static func faellig(minute m: Int?, jetzt: Int64, letzte: Int64?, gesetzt: Int64? = nil) -> Bool {
        guard let m else { return false }
        let seit = Int64((Nachtfenster.minute(jetzt) - m + 1440) % 1440) * 60 + jetzt % 60
        let termin = jetzt - seit
        guard seit < nachholenSekunden, (letzte ?? 0) < termin else { return false }
        if seit < puenktlichSekunden { return true }
        if let gesetzt, gesetzt > termin { return false }
        if let letzte, jetzt - letzte < 86_400 { return false }
        return true
    }

    /// Wann die naechste taegliche Sicherung beginnt (`naechste_sicherung`): `jetzt`, wenn sie faellig ist
    /// (die Schleife beginnt binnen 30 s), sonst die Uhrzeit am naechsten Tag; nil = aus.
    static func naechste(minute m: Int?, jetzt: Int64, letzte: Int64?, gesetzt: Int64? = nil) -> Int64? {
        guard let m else { return nil }
        if faellig(minute: m, jetzt: jetzt, letzte: letzte, gesetzt: gesetzt) { return jetzt }
        let seit = Int64((Nachtfenster.minute(jetzt) - m + 1440) % 1440) * 60 + jetzt % 60
        return jetzt - seit + 86_400
    }

    /// Zeit des neuesten Standes im Ordner.
    static func letzte(_ ordner: String) -> Int64? {
        staende(ordner).last.flatMap(zeit)
    }

    /// Fehlt ein Sicherungsordner ausserhalb des Datenverzeichnisses, legt die taegliche Sicherung ihn nicht an
    /// (Server-Sitzung 38): installieren.sh legt ihn auf der Platte an (`/srv/filmhort/<Name>/.filmhort-sicherung`);
    /// fehlt er, ist meist die Platte nicht eingehaengt, und ein neuer Ordner laege auf der Karte unter dem leeren
    /// Einhaengepunkt. Der Standard `<daten>/sicherungen` entsteht weiter von selbst.
    /// Ordner aus `PATCH /einstellungen` (`sicherung_ordner`, Server-Sitzung 59) pruefen und anlegen; nil = taugt.
    /// Erlaubt: der Ordner aus konfiguration.json, alles im Datenverzeichnis und Ordner auf Laufwerken unter
    /// /srv, /mnt, /media, /run/media (macOS /Volumes), auch nach dem Aufloesen von Links. Der Elternordner muss
    /// da sein (sonst laege der neue Ordner unter einem leeren Einhaengepunkt auf der Karte); angelegt wird nur der
    /// letzte Teil (0700). Eine Probedatei zeigt, ob der Dienst dort schreiben darf (ProtectSystem, Dateirechte).
    static func ordnerTauglich(_ pfad: String, daten: String, konfiguriert: String) -> Meldung? {
        let p = Posix.absolut(pfad), d = Posix.absolut(daten), k = Posix.absolut(konfiguriert)
        let werte: [String: JSONWert] = ["pfad": .text(p)]
        let datenOrte = [d, Posix.echterPfad(d) ?? d]
        func erlaubt(_ x: String) -> Bool {
            x == k || datenOrte.contains { x == $0 || x.hasPrefix($0 + "/") }
                || Laufwerkssuche.erlaubtUnterSystem.contains { x.hasPrefix($0) && x.count > $0.count }
        }
        guard erlaubt(p) else { return Meldung("sicherung_ordner_ort", werte) }
        let eltern = Posix.elternordner(p)
        guard Posix.info(eltern)?.istVerzeichnis == true, let echtEltern = Posix.echterPfad(eltern) else {
            return Meldung("sicherung_ordner_fehlt", ["pfad": .text(eltern)])
        }
        // Links: der echte Ort muss ebenso erlaubt sein (sonst fuehrte /mnt/x -> /etc aus dem Rahmen)
        let echt = echtEltern == "/" ? "/" + Posix.dateiname(p) : echtEltern + "/" + Posix.dateiname(p)
        guard echt == p || echt == Posix.echterPfad(k) || erlaubt(echt) else { return Meldung("sicherung_ordner_ort", ["pfad": .text(echt)]) }
        if let i = Posix.info(p, folgeLinks: false) {
            guard i.istVerzeichnis else { return Meldung("kein_ordner", werte) }
        } else {
            do { try Posix.ordnerAnlegen(p, rechte: 0o700) } catch let PosixFehler.datei(_, e) {
                return schreibfehler(p, e)
            } catch { return Meldung("sicherung_ordner_schreiben", ["pfad": .text(p), "grund": .text("\(error)")]) }
        }
        if let e = Posix.schreibprobe(p) { return schreibfehler(p, e) }
        return nil
    }

    private static func schreibfehler(_ p: String, _ e: Int32) -> Meldung {
        e == EROFS ? Meldung("sicherung_ordner_nur_lesbar", ["pfad": .text(p)])
            : Meldung("sicherung_ordner_schreiben", ["pfad": .text(p), "grund": .text(String(cString: strerror(e)))])
    }

    static func ordnerFehlt(_ ordner: String, daten: String) -> Bool {
        guard Posix.info(ordner)?.istVerzeichnis != true else { return false }
        let d = Posix.absolut(daten), o = Posix.absolut(ordner)
        return !(o == d || o.hasPrefix(d + "/"))
    }

    /// Prueft jede Minute, ob die taegliche Sicherung faellig ist, sichert dann und raeumt auf.
    /// Laeuft ein Stream, wartet die faellige Sicherung (Stream hat Vorrang, Server-Sitzung 36), hoechstens so lange.
    static let aufschubSekunden: Int64 = 3 * 3600

    /// Faellige Sicherung jetzt aufschieben? Nur solange ein Stream laeuft oder die Last des Rechners hoch ist
    /// (`Lastdruck`, Server-Sitzung 43) und noch nicht `aufschubSekunden` gewartet.
    static func aufschieben(streamLaeuft: Bool, lastHoch: Bool = false, wartetSeit: Int64?, jetzt: Int64) -> Bool {
        guard streamLaeuft || lastHoch else { return false }
        return jetzt - (wartetSeit ?? jetzt) < aufschubSekunden
    }

    /// Grund des Aufschubs fuer das Log: bei einem Stream die Anfrage, die zuletzt als Stream zaehlte.
    static func aufschubGrund(stream: Bool, wer: String?) -> String {
        guard stream else { return "die Last ist hoch" }
        return "ein Stream laeuft" + (wer.map { ": \($0)" } ?? "")
    }

    static func taeglichStarten(daten: String, ordner: String, konfiguration: String?, behalten: Int, einstellungen: Einstellungsablage, katalog: Katalog,
                                audit: Audit?, logger: Logger, platz: Platzwache? = nil, streamLaeuft: (@Sendable () -> Bool)? = nil,
                                lastHoch: (@Sendable () -> Bool)? = nil, hintergrund: Hintergrund? = nil,
                                streamWer: (@Sendable () -> String?)? = nil) {
        einstellungen.sicherungOrdner.withLockedValue { $0 = ordner }
        let standardOrdner = ordner
        Task.detached {
            var wartetSeit: Int64?
            var wartetAuf: String?
            while true {
                try? await Task.sleep(for: .seconds(30))
                let jetzt = Posix.jetzt
                let gesetzt = einstellungen.sicherungGesetzt.withLockedValue { $0 }
                // Ordner und Staende koennen sich ueber PATCH /einstellungen aendern (Server-Sitzung 59)
                let ziel = einstellungen.sicherungZiel
                let ordner = ziel.ordner ?? standardOrdner, behalten = ziel.behalten
                platz?.umlenken(.sicherungPlatzKnapp, nach: ordner)
                guard faellig(minute: einstellungen.sicherungMinute, jetzt: jetzt, letzte: letzte(ordner), gesetzt: gesetzt) else { continue }
                // Waehrend eines Streams warten (VACUUM INTO liest den ganzen Katalog und schreibt ihn neu)
                // ebenso bei hoher Last des Rechners, auch durch andere Programme (Server-Sitzung 43)
                let stream = streamLaeuft?() ?? false, last = lastHoch?() ?? false
                if aufschieben(streamLaeuft: stream, lastHoch: last, wartetSeit: wartetSeit, jetzt: jetzt) {
                    let grund = aufschubGrund(stream: stream, wer: streamWer?())
                    if wartetSeit == nil { logger.info("Sicherung wartet: \(grund) (hoechstens \(aufschubSekunden / 3600) h)") }
                    wartetSeit = wartetSeit ?? jetzt
                    wartetAuf = grund
                    continue
                }
                if let w = wartetSeit { logger.info("Sicherung nach \((jetzt - w) / 60) min Aufschub (zuletzt: \(wartetAuf ?? "Stream oder Last"))") }
                wartetSeit = nil
                wartetAuf = nil
                // Ordner auf einer Platte, die gerade fehlt: nicht unter dem leeren Einhaengepunkt auf der Karte anlegen
                if ordnerFehlt(ordner, daten: daten) {
                    logger.error("Sicherung nach \(ordner) faellt aus: Ordner fehlt (Platte nicht eingehaengt?)")
                    audit?.schreiben("sicherung", von: "server", "ausgefallen: Ordner \(ordner) fehlt")
                    try? await Task.sleep(for: .seconds(nachholenSekunden))
                    continue
                }
                // Platte voll: nicht halb sichern, sondern ausfallen lassen und es sagen (Selbstschutz)
                if let platz, platz.istKnapp(.sicherungPlatzKnapp) || platz.istKnapp(.platzKnapp) {
                    logger.error("Sicherung nach \(ordner) faellt aus: Platz knapp (GET /gesundheit)")
                    audit?.schreiben("sicherung", von: "server", "ausgefallen: Platz knapp")
                    try? await Task.sleep(for: .seconds(nachholenSekunden))
                    continue
                }
                let beginn = Anfragegrenze.uhr()
                do {
                    // auf einem Thread mit niedriger Prioritaet (Hintergrund.swift), nicht auf einem der Swift-Nebenlaeufigkeit
                    @Sendable func arbeit() throws -> (String, Stand, [String]) {
                        let (z, s) = try sichern(daten: daten, nach: ordner, konfiguration: konfiguration, katalog: katalog, jetzt: jetzt)
                        return (z, s, try aufraeumen(ordner, behalten: behalten))
                    }
                    let (ziel, stand, weg) = if let hintergrund { try await hintergrund.ausfuehren(arbeit) } else { try arbeit() }
                    let bytes = stand.dateien.reduce(Int64(0)) { $0 + $1.bytes }
                    let text = "Sicherung \(ziel): \(stand.dateien.count) Dateien, \(bytes / 1024) KiB, \(stand.titel ?? 0) Titel, \(Int(Anfragegrenze.uhr() - beginn)) s"
                        + (weg.isEmpty ? "" : "; entfernt: \(weg.joined(separator: ", "))")
                    logger.info("\(text)")
                    audit?.schreiben("sicherung", von: "server", text)
                    einstellungen.sicherungLetzte.withLockedValue { $0 = stand.zeit + " " + (ziel.split(separator: "/").last.map(String.init) ?? ziel) }
                    // Eine Sicherung ist nur so gut wie ihre Wiederherstellung: gleich probeweise zurueckspielen (Server-Sitzung 44)
                    let (g, inhalt) = if let hintergrund { try await hintergrund.ausfuehren { trockenlauf(ziel) } } else { trockenlauf(ziel) }
                    einstellungen.sicherungGeprueft.withLockedValue { $0 = g }
                    do { try geprueftSchreiben(g, daten: daten) } catch { logger.warning("Befund der Pruefung nicht gespeichert: \(error)") }
                    if g.ergebnis == SicherungGeprueft.ok {
                        logger.info("Sicherung geprueft: \(g.befund ?? "ok")\(inhalt.map { " (\($0.text))" } ?? "")")
                        audit?.schreiben("sicherung_geprueft", von: "server", "ok, Stand \(g.stand)")
                    } else {
                        logger.error("Sicherung \(ziel) nicht wiederherstellbar: \(g.befund ?? "?") (GET /gesundheit: sicherung_nicht_wiederherstellbar)")
                        audit?.schreiben("sicherung_geprueft", von: "server", "fehler, Stand \(g.stand): \(g.befund ?? "?")")
                    }
                } catch {
                    logger.error("Sicherung nach \(ordner): \(error)")
                    audit?.schreiben("sicherung", von: "server", "fehlgeschlagen: \(error)")
                    // nicht jede halbe Minute neu versuchen: bis zum naechsten Termin warten
                    try? await Task.sleep(for: .seconds(nachholenSekunden))
                }
            }
        }
    }

    // MARK: Pruefen und Wiederherstellen

    /// `stand.json` lesen und jede Datei gegen Groesse und SHA-256 pruefen.
    static func pruefen(_ ordner: String) throws -> Stand {
        guard let b = Posix.lesen(ordner + "/" + standDatei, hoechstens: 1 << 20) else { throw Fehler.kein("\(ordner): kein \(standDatei), keine Sicherung") }
        let stand = try Protokoll.decoder.decode(Stand.self, from: Data(b))
        guard stand.format == 1 else { throw Fehler.kein("\(ordner): Format \(stand.format) unbekannt") }
        for e in stand.dateien {
            guard erlaubt(e.name) else { throw Fehler.kein("\(ordner): Name \(e.name) unzulaessig") }
            // Kein Link in der Sicherung: sonst kopierte `wiederherstellen` eine Datei von ausserhalb ins Datenverzeichnis
            guard !Posix.istLink(ordner + "/" + e.name),
                  !(e.name.contains("/") && Posix.istLink(ordner + "/" + String(e.name.prefix { $0 != "/" }))) else {
                throw Fehler.kein("\(ordner): \(e.name) ist ein Link")
            }
            guard Posix.info(ordner + "/" + e.name).map({ Int64($0.groesse) }) == e.bytes, try summe(ordner + "/" + e.name) == e.sha256 else { throw Fehler.pruefsumme(e.name) }
        }
        guard stand.dateien.contains(where: { $0.name == "katalog.sqlite" }) else { throw Fehler.kein("\(ordner): ohne katalog.sqlite") }
        return stand
    }

    /// Nur was `sichern` schreibt: die Datenbanken, die Dateien, der Export, das Kanalvertrauen und Dateien direkt in `tls/`
    /// (Server-Sitzung 24: vorher genuegte ein Name ohne `..`, eine fremde Sicherung konnte beliebige Dateien
    /// im Datenverzeichnis anlegen, etwa unter `web/`).
    static func erlaubt(_ name: String) -> Bool {
        if datenbanken.contains(name) || dateien.contains(name) || name == exportDatei || name == kanalvertrauen { return true }
        let teile = name.split(separator: "/", omittingEmptySubsequences: false)
        return teile.count == 2 && teile[0] == tlsOrdner && !teile[1].isEmpty && teile[1] != "." && teile[1] != ".."
    }

    struct Wiederherstellung: Sendable {
        var stand: Stand
        /// Hierhin ist der bisherige Stand gewandert (nil bei `probe` oder leerem Datenverzeichnis).
        var beiseite: String?
        var dateien: [String]
    }

    /// Prueft die Sicherung, legt die bisherigen Dateien nach `<daten>/vor-wiederherstellen-<zeit>/`
    /// (nichts wird geloescht) und kopiert die gesicherten an ihren Platz. Nicht, solange der Server
    /// mit diesem Datenverzeichnis laeuft (Sperre). `ohneKonfiguration`: `konfiguration.json` bleibt
    /// (anderer Rechner, andere Pfade).
    static func wiederherstellen(von ordner: String, daten: String, ohneKonfiguration: Bool = false, probe: Bool = false,
                                 jetzt: Int64 = Posix.jetzt) throws -> Wiederherstellung {
        let stand = try pruefen(ordner)
        // Aeltere Staende hebt der Server beim Start an; mit einem neueren kaeme er nicht zurecht
        guard stand.schema <= Katalog.schemaVersion else { throw Fehler.neuer(stand.schema) }
        let namen = stand.dateien.map(\.name).filter { $0 != exportDatei && !(ohneKonfiguration && $0 == "konfiguration.json") }
        guard !probe else { return Wiederherstellung(stand: stand, beiseite: nil, dateien: namen) }
        // Neue Karte: das Datenverzeichnis samt Eltern gibt es vielleicht noch nicht (wie beim ersten Start)
        try FileManager.default.createDirectory(atPath: daten, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let sperre = sperren(daten) else { throw Fehler.laeuft(daten) }
        defer { close(sperre) }
        // Was ersetzt wird: die Dateien der Sicherung samt -wal/-shm der Datenbanken
        var alt: [String] = []
        for n in namen {
            for z in datenbanken.contains(n) ? [n, n + "-wal", n + "-shm"] : [n] where Posix.info(daten + "/" + z) != nil { alt.append(z) }
        }
        var beiseite: String?
        if !alt.isEmpty {
            let b = daten + "/vor-wiederherstellen-" + String(Zeitformat.iso(jetzt).filter { $0 != ":" })
            try ordnerAnlegen(b, rechte: 0o700)
            for z in alt {
                if z.contains("/") { try ordnerAnlegen(b + "/" + z.split(separator: "/").dropLast().joined(separator: "/"), rechte: 0o700) }
                try Posix.umbenennen(daten + "/" + z, b + "/" + z)
            }
            beiseite = b
        }
        for n in namen {
            if n.contains("/") { try ordnerAnlegen(daten + "/" + n.split(separator: "/").dropLast().joined(separator: "/"), rechte: 0o700) }
            try kopieren(ordner + "/" + n, daten + "/" + n)
        }
        let vermerk = SicherungWiederhergestellt(stand: stand.zeit, am: Zeitformat.iso(jetzt), version: stand.version)
        try schreiben(Array(try Protokoll.encoder.encode(vermerk)), daten + "/" + vermerkDatei)
        return Wiederherstellung(stand: stand, beiseite: beiseite, dateien: namen)
    }

    /// Vermerk der letzten Wiederherstellung, falls es eine gab.
    static func vermerk(daten: String) -> SicherungWiederhergestellt? {
        Posix.lesen(daten + "/" + vermerkDatei, hoechstens: 1 << 16).flatMap { try? Protokoll.decoder.decode(SicherungWiederhergestellt.self, from: Data($0)) }
    }

    // MARK: Sperre des Datenverzeichnisses

    static let sperrdatei = "server.sperre"

    /// Exklusive Sperre auf `<daten>/server.sperre` (flock); nil, wenn ein anderer Prozess sie haelt.
    /// Der Server haelt sie, solange er laeuft; `wiederherstellen` prueft sie.
    static func sperren(_ daten: String) -> CInt? {
        let fd = open(daten + "/" + sperrdatei, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }

    // MARK: Hilfen

    static func vacuumInto(_ quelle: String, _ ziel: String) throws {
        var h: OpaquePointer?
        guard sqlite3_open_v2(quelle, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let h else {
            let m = h.map { String(cString: sqlite3_errmsg($0)) } ?? "oeffnen"
            if let h { sqlite3_close(h) }
            throw Fehler.sqlite("\(quelle): \(m)")
        }
        defer { sqlite3_close(h) }
        sqlite3_busy_timeout(h, 10_000)
        let sql = "VACUUM INTO '" + ziel.split(separator: "'", omittingEmptySubsequences: false).joined(separator: "''") + "'"
        var meldung: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(h, sql, nil, nil, &meldung) == SQLITE_OK else {
            let m = meldung.map { String(cString: $0) } ?? "?"
            sqlite3_free(meldung)
            throw Fehler.sqlite("\(quelle) -> \(ziel): \(m)")
        }
        chmod(ziel, 0o600)
    }

    /// Relative Namen aller Dateien in `ordner` (eine Ebene Unterordner, wie `tls/`), sortiert.
    static func inhalt(_ ordner: String) -> [String] {
        var r: [String] = []
        for n in Posix.eintraege(ordner).sorted() where n != standDatei {
            if Posix.info(ordner + "/" + n)?.istVerzeichnis == true {
                for m in Posix.eintraege(ordner + "/" + n).sorted() where Posix.info(ordner + "/" + n + "/" + m)?.istVerzeichnis == false { r.append(n + "/" + m) }
            } else { r.append(n) }
        }
        return r
    }

    static func summe(_ pfad: String) throws -> String {
        let fd = open(pfad, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw PosixFehler.datei(pfad, errno) }
        defer { close(fd) }
        var s = SHA256()
        var puffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = puffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, 1 << 20) }
            if n < 0 { throw PosixFehler.datei(pfad, errno) }
            if n == 0 { break }
            puffer.withUnsafeBufferPointer { s.update(UnsafeBufferPointer(rebasing: $0[0..<n])) }
        }
        return s.finalize().map { let h = String($0, radix: 16); return h.count == 1 ? "0" + h : h }.joined()
    }

    /// Kopie mit Rechten 0600 (Schluessel, Einstellungen), Inhalt in Stuecken.
    static func kopieren(_ von: String, _ nach: String) throws {
        let ein = open(von, O_RDONLY | O_CLOEXEC)
        guard ein >= 0 else { throw PosixFehler.datei(von, errno) }
        defer { close(ein) }
        let aus = open(nach, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard aus >= 0 else { throw PosixFehler.datei(nach, errno) }
        defer { close(aus) }
        var puffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = puffer.withUnsafeMutableBytes { read(ein, $0.baseAddress, 1 << 20) }
            if n < 0 { throw PosixFehler.datei(von, errno) }
            if n == 0 { break }
            var ab = 0
            while ab < n {
                let w = puffer.withUnsafeBytes { write(aus, $0.baseAddress! + ab, n - ab) }
                if w < 0 { if errno == EINTR { continue }; throw PosixFehler.datei(nach, errno) }
                ab += w
            }
        }
        guard fsync(aus) == 0 else { throw PosixFehler.datei(nach, errno) }
    }

    static func schreiben(_ b: [UInt8], _ pfad: String) throws {
        let fd = open(pfad, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PosixFehler.datei(pfad, errno) }
        defer { close(fd) }
        guard b.withUnsafeBytes({ write(fd, $0.baseAddress, b.count) }) == b.count else { throw PosixFehler.datei(pfad, errno) }
    }

    static func ordnerAnlegen(_ pfad: String, rechte: mode_t) throws {
        if Posix.info(pfad)?.istVerzeichnis == true { return }
        guard mkdir(pfad, rechte) == 0 || errno == EEXIST else { throw PosixFehler.datei(pfad, errno) }
    }

    static func loeschenRekursiv(_ pfad: String) throws {
        guard let i = Posix.info(pfad, folgeLinks: false) else { return }
        if i.istVerzeichnis {
            for n in Posix.eintraege(pfad) { try loeschenRekursiv(pfad + "/" + n) }
            guard rmdir(pfad) == 0 else { throw PosixFehler.datei(pfad, errno) }
        } else {
            try Posix.loeschenPruefen(pfad)
        }
    }
}
