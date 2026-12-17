import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// `sichern` / `wiederherstellen` und die taegliche Sicherung (Server-Sitzung 22, docs/betrieb.md).
@Suite("Sicherung des Datenverzeichnisses", .serialized, .timeLimit(.minutes(3)))
struct SicherungTests {
    private func inhalt(_ p: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: p)) }

    /// Sichern, Katalog und Einstellungen loeschen und aendern, Wiederherstellen: alles wie vorher; das
    /// Geheimnis eines Tokens steht in keiner Datei der Sicherung; der bisherige Stand liegt beiseite.
    @Test func sichernLoeschenWiederherstellen() async throws {
        try await mitTempVerzeichnis { v in
            let daten = v + "/daten", nach = v + "/sicherungen"
            try FileManager.default.createDirectory(atPath: daten + "/tls", withIntermediateDirectories: true)
            let k = try Katalog(pfad: daten + "/katalog.sqlite")
            _ = try k.profilAnlegen(ProfilAnlage(name: "Kinder"), jetzt: 1_700_000_000)
            let profileVorher = try k.profile().map(\.name)
            let zugang = try Zugang(pfad: daten + "/zugang.sqlite")
            let (_, geheimnis) = try zugang.anlegen(name: "Telefon", rechte: [.lesen], jetzt: 1_700_000_000)
            try Data(#"{"sicherung_taeglich": "03:30"}"#.utf8).write(to: URL(fileURLWithPath: daten + "/einstellungen.json"))
            try Data(#"{"port": 8443}"#.utf8).write(to: URL(fileURLWithPath: daten + "/konfiguration.json"))
            try Data("-----BEGIN PRIVATE KEY-----\nabc\n".utf8).write(to: URL(fileURLWithPath: daten + "/tls/schluessel.pem"))
            try Data("{}\n".utf8).write(to: URL(fileURLWithPath: daten + "/audit.jsonl"))

            // Sichern, waehrend Katalog und Zugang offen sind (wie neben dem laufenden Server)
            let (ordner, stand) = try Sicherung.sichern(daten: daten, nach: nach, katalog: k, jetzt: 1_762_745_400)
            #expect(ordner == nach + "/sicherung-2025-11-10T033000Z")
            #expect(stand.dateien.map(\.name) == ["einstellungen.json", "export.json", "katalog.sqlite", "konfiguration.json",
                                                  "tls/schluessel.pem", "zugang.sqlite"])
            #expect(Sicherung.zeit("sicherung-2025-11-10T033000Z") == 1_762_745_400)
            #expect(Sicherung.staende(nach) == ["sicherung-2025-11-10T033000Z"])
            // Export Version 4 als Beilage, ohne Tokens
            let export = try Katalogexport.aus(String(decoding: try inhalt(ordner + "/export.json"), as: UTF8.self))
            #expect(export.version == Katalogexport.aktuelleVersion && export.version == 4 && export.zugang == nil)
            // Kein Geheimnis im Klartext, nirgends
            for e in stand.dateien {
                let d = try inhalt(ordner + "/" + e.name)
                #expect(d.range(of: Data(geheimnis.utf8)) == nil, "\(e.name) enthaelt das Token")
                let rechte = try FileManager.default.attributesOfItem(atPath: ordner + "/" + e.name)[.posixPermissions] as? Int
                #expect(rechte == 0o600, "\(e.name)")
            }
            #expect(!FileManager.default.fileExists(atPath: ordner + "/audit.jsonl"))
            #expect(try Sicherung.pruefen(ordner) == stand)

            // Laeuft ein Server (Sperre), verweigert wiederherstellen
            let sperre = try #require(Sicherung.sperren(daten))
            #expect(throws: Sicherung.Fehler.self) { try Sicherung.wiederherstellen(von: ordner, daten: daten) }
            close(sperre)

            // Loeschen und aendern
            try FileManager.default.removeItem(atPath: daten + "/katalog.sqlite")
            for z in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: daten + "/katalog.sqlite" + z) }
            try Data(#"{"sicherung_taeglich": null}"#.utf8).write(to: URL(fileURLWithPath: daten + "/einstellungen.json"))
            try Data(#"{"port": 9000}"#.utf8).write(to: URL(fileURLWithPath: daten + "/konfiguration.json"))

            let probe = try Sicherung.wiederherstellen(von: ordner, daten: daten, probe: true)
            #expect(probe.beiseite == nil && !probe.dateien.contains("export.json"))
            #expect(!FileManager.default.fileExists(atPath: daten + "/katalog.sqlite"))

            let w = try Sicherung.wiederherstellen(von: ordner, daten: daten, ohneKonfiguration: true, jetzt: 1_762_800_000)
            let beiseite = try #require(w.beiseite)
            #expect(try inhalt(beiseite + "/einstellungen.json") == Data(#"{"sicherung_taeglich": null}"#.utf8))
            #expect(try inhalt(daten + "/einstellungen.json") == Data(#"{"sicherung_taeglich": "03:30"}"#.utf8))
            // ohne Konfiguration: die bleibt, wie sie war
            #expect(try inhalt(daten + "/konfiguration.json") == Data(#"{"port": 9000}"#.utf8))
            #expect(try Katalog(pfad: daten + "/katalog.sqlite").profile().map(\.name) == profileVorher)
            let z2 = try Zugang(pfad: daten + "/zugang.sqlite")
            #expect(try z2.tokens().map(\.name) == ["Telefon"])
            #expect(try z2.pruefen(geheimnis, jetzt: 1_762_800_000)?.name == "Telefon")
            #expect(FileManager.default.fileExists(atPath: daten + "/tls/schluessel.pem"))

            // Beschaedigt: Pruefsumme stimmt nicht, nichts wird zurueckgespielt
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: ordner + "/katalog.sqlite"))
            try h.seek(toOffset: 200); try h.write(contentsOf: Data([0x55])); try h.close()
            #expect(throws: Sicherung.Fehler.self) { try Sicherung.pruefen(ordner) }
        }
    }

    /// Pi kaputt (Server-Sitzung 38): das ganze Datenverzeichnis ist weg, die Sicherung lag auf der Platte. Zurueck
    /// kommen auch die im Browser gewaehlten Quellen (`quellen.json`, fehlte vorher); der Vermerk nennt den Stand;
    /// ein Stand einer neueren Fassung wird abgewiesen, ohne etwas anzulegen.
    @Test func datenverzeichnisVerlorenQuellenUndVermerk() async throws {
        try await mitTempVerzeichnis { v in
            let daten = v + "/karte/filmhort", platte = v + "/platte/.filmhort-sicherung"
            try FileManager.default.createDirectory(atPath: daten, withIntermediateDirectories: true)
            // Ohne den Ordner auf der Platte (nicht eingehaengt): die taegliche Sicherung legt ihn nicht an
            #expect(Sicherung.ordnerFehlt(platte, daten: daten))
            #expect(!Sicherung.ordnerFehlt(daten + "/sicherungen", daten: daten))   // Standard entsteht von selbst
            try FileManager.default.createDirectory(atPath: platte, withIntermediateDirectories: true)   // wie installieren.sh
            #expect(!Sicherung.ordnerFehlt(platte, daten: daten))
            _ = try Katalog(pfad: daten + "/katalog.sqlite")
            let zugang = try Zugang(pfad: daten + "/zugang.sqlite")
            let (_, geheimnis) = try zugang.anlegen(name: "Fernseher", rechte: [.lesen, .abspielen], jetzt: 1_700_000_000)
            try Quellenverwaltung.schreiben(daten + "/" + Quellenverwaltung.dateiname, [v + "/platte/Filme"])
            let (ordner, stand) = try Sicherung.sichern(daten: daten, nach: platte, jetzt: 1_762_745_400)
            #expect(stand.dateien.map(\.name).contains("quellen.json"))
            #expect(Sicherung.erlaubt("quellen.json") && !Sicherung.erlaubt(Sicherung.vermerkDatei))

            // Karte weg: neues, leeres Datenverzeichnis; wiederherstellen ueber den Ordner mit den Staenden
            try FileManager.default.removeItem(atPath: v + "/karte")
            let w = try Sicherung.wiederherstellen(von: ordner, daten: daten, ohneKonfiguration: true, jetzt: 1_762_800_000)
            #expect(w.beiseite == nil)   // nichts zu verschieben
            #expect(Quellenverwaltung.lesen(daten + "/quellen.json") == [v + "/platte/Filme"])
            #expect(try Zugang(pfad: daten + "/zugang.sqlite").pruefen(geheimnis, jetzt: 1_762_800_000)?.name == "Fernseher")
            let vermerk = try #require(Sicherung.vermerk(daten: daten))
            #expect(vermerk == SicherungWiederhergestellt(stand: stand.zeit, am: Zeitformat.iso(1_762_800_000), version: Produkt.version))
            // und so steht er in GET /einstellungen
            let k = try Katalog(pfad: daten + "/katalog.sqlite")
            let e = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: daten + "/einstellungen.json", katalog: k)
            e.sicherungWiederhergestellt.withLockedValue { $0 = Sicherung.vermerk(daten: daten) }
            let json = String(decoding: try Protokoll.encoder.encode(e.lesen()), as: UTF8.self)
            #expect(json.contains(#""sicherung_wiederhergestellt""#) && json.contains(#""stand":"\#(stand.zeit)""#))

            // Stand einer neueren Fassung: abgewiesen, das Datenverzeichnis bleibt unberuehrt
            var neuer = stand
            neuer.schema = Katalog.schemaVersion + 1
            try Data(try Protokoll.encoder.encode(neuer)).write(to: URL(fileURLWithPath: ordner + "/stand.json"))
            let leer = v + "/karte2"
            #expect(throws: Sicherung.Fehler.self) { try Sicherung.wiederherstellen(von: ordner, daten: leer) }
            #expect(!FileManager.default.fileExists(atPath: leer))
        }
    }

    /// Das im Web-Client bestaetigte Kanalvertrauen kommt mit (Liste 54 Punkt 5); sonst nichts aus `aktualisierung/`
    /// (Downloads, Staende), auch nicht ueber einen Link auf den Ordner.
    @Test func kanalvertrauenGesichertUndWiederhergestellt() async throws {
        #expect(Sicherung.erlaubt("aktualisierung/kanal-vertrauen.json"))
        for n in ["aktualisierung/stand.json", "aktualisierung/", "aktualisierung/a/kanal-vertrauen.json"] { #expect(!Sicherung.erlaubt(n), "\(n)") }
        try await mitTempVerzeichnis { v in
            let daten = v + "/daten", nach = v + "/sicherungen"
            try FileManager.default.createDirectory(atPath: daten + "/aktualisierung", withIntermediateDirectories: true)
            _ = try Katalog(pfad: daten + "/katalog.sqlite")
            let vertrauen = Data(#"{"kanal":"https://gitlab.lan:43001","fingerabdruck":"XHtKbrTo0vCnsd/4sCh8BBrKFW0pKMVDyndLvLlaYvA="}"#.utf8)
            try vertrauen.write(to: URL(fileURLWithPath: daten + "/aktualisierung/kanal-vertrauen.json"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: daten + "/aktualisierung/filmhort-server.neu"))
            let (ordner, stand) = try Sicherung.sichern(daten: daten, nach: nach, jetzt: 1_762_745_400)
            #expect(stand.dateien.map(\.name).filter { $0.hasPrefix("aktualisierung/") } == ["aktualisierung/kanal-vertrauen.json"])
            try FileManager.default.removeItem(atPath: daten)
            let w = try Sicherung.wiederherstellen(von: ordner, daten: daten, jetzt: 1_762_800_000)
            #expect(w.dateien.contains("aktualisierung/kanal-vertrauen.json"))
            #expect(try inhalt(daten + "/aktualisierung/kanal-vertrauen.json") == vertrauen)
            // der Ordner als Link auf eine gleiche Datei ausserhalb: abgewiesen
            try FileManager.default.createDirectory(atPath: v + "/anderswo", withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: ordner + "/aktualisierung/kanal-vertrauen.json", toPath: v + "/anderswo/kanal-vertrauen.json")
            try FileManager.default.removeItem(atPath: ordner + "/aktualisierung")
            try FileManager.default.createSymbolicLink(atPath: ordner + "/aktualisierung", withDestinationPath: v + "/anderswo")
            #expect(throws: Sicherung.Fehler.self) { try Sicherung.pruefen(ordner) }
        }
    }

    /// Eine fremde Sicherung legt nichts ausserhalb der gesicherten Namen an und holt keine Datei ueber einen Link.
    @Test func fremdeSicherungAbgewiesen() async throws {
        #expect(Sicherung.erlaubt("katalog.sqlite") && Sicherung.erlaubt("tls/schluessel.pem") && Sicherung.erlaubt("export.json"))
        for n in ["web/index.html", "server.sperre", "tls/a/b", "tls/..", "tls/", "../katalog.sqlite", "/etc/passwd", "audit.jsonl"] {
            #expect(!Sicherung.erlaubt(n), "\(n)")
        }
        try await mitTempVerzeichnis { v in
            let daten = v + "/daten", nach = v + "/sicherungen", draussen = v + "/geheim.pem"
            try FileManager.default.createDirectory(atPath: daten + "/tls", withIntermediateDirectories: true)
            _ = try Katalog(pfad: daten + "/katalog.sqlite")
            try Data("geheim\n".utf8).write(to: URL(fileURLWithPath: daten + "/tls/schluessel.pem"))
            let (ordner, _) = try Sicherung.sichern(daten: daten, nach: nach, jetzt: 1_762_745_400)
            #expect(throws: Never.self) { try Sicherung.pruefen(ordner) }
            // Die Datei durch einen Link auf eine gleiche Datei ausserhalb ersetzen: Groesse und Summe stimmen, trotzdem nein
            try Data("geheim\n".utf8).write(to: URL(fileURLWithPath: draussen))
            try FileManager.default.removeItem(atPath: ordner + "/tls/schluessel.pem")
            try FileManager.default.createSymbolicLink(atPath: ordner + "/tls/schluessel.pem", withDestinationPath: draussen)
            #expect(throws: Sicherung.Fehler.self) { try Sicherung.pruefen(ordner) }
            // ebenso der Ordner tls als Link
            try FileManager.default.removeItem(atPath: ordner + "/tls")
            try FileManager.default.createDirectory(atPath: v + "/anderswo", withIntermediateDirectories: true)
            try Data("geheim\n".utf8).write(to: URL(fileURLWithPath: v + "/anderswo/schluessel.pem"))
            try FileManager.default.createSymbolicLink(atPath: ordner + "/tls", withDestinationPath: v + "/anderswo")
            #expect(throws: Sicherung.Fehler.self) { try Sicherung.pruefen(ordner) }
        }
    }

    @Test func aufraeumenBehaeltSieben() async throws {
        try await mitTempVerzeichnis { v in
            let daten = v + "/daten", nach = v + "/s"
            try FileManager.default.createDirectory(atPath: daten, withIntermediateDirectories: true)
            let k = try Katalog(pfad: daten + "/katalog.sqlite")
            for tag in 0..<9 { try Sicherung.sichern(daten: daten, nach: nach, katalog: k, jetzt: 1_762_745_400 + Int64(tag) * 86400) }
            // ein abgebrochener Lauf zaehlt nicht mit
            try FileManager.default.createDirectory(atPath: nach + "/sicherung-2030-01-01T000000Z.teil", withIntermediateDirectories: true)
            #expect(Sicherung.staende(nach).count == 9)
            let weg = try Sicherung.aufraeumen(nach, behalten: Sicherung.aufbewahrenStandard)
            #expect(weg == ["sicherung-2025-11-10T033000Z", "sicherung-2025-11-11T033000Z"])
            #expect(Sicherung.staende(nach).first == "sicherung-2025-11-12T033000Z" && Sicherung.staende(nach).count == 7)
            // gleiche Sekunde: kein Ueberschreiben
            #expect(throws: (any Error).self) { try Sicherung.sichern(daten: daten, nach: nach, katalog: k, jetzt: 1_762_745_400 + 8 * 86400) }
        }
    }

    /// Faellig ab der eingestellten Minute, einmal je Tag, bis 6 Stunden danach nachgeholt (wenn verpasst).
    @Test func faellig() {
        let jetzt = Posix.jetzt
        let m = Nachtfenster.minute(jetzt)
        #expect(!Sicherung.faellig(minute: nil, jetzt: jetzt, letzte: nil))
        #expect(Sicherung.faellig(minute: m, jetzt: jetzt, letzte: nil))
        #expect(Sicherung.faellig(minute: m, jetzt: jetzt, letzte: jetzt - 86400))
        #expect(!Sicherung.faellig(minute: m, jetzt: jetzt, letzte: jetzt - jetzt % 60))
        // vor 2 Stunden eingestellt, heute noch keine: nachholen; vor 7 Stunden: morgen
        #expect(Sicherung.faellig(minute: (m - 120 + 1440) % 1440, jetzt: jetzt, letzte: jetzt - 86400))
        #expect(!Sicherung.faellig(minute: (m - 420 + 1440) % 1440, jetzt: jetzt, letzte: jetzt - 86400))
        // in einer Minute: noch nicht
        #expect(!Sicherung.faellig(minute: (m + 1) % 1440, jetzt: jetzt, letzte: jetzt - 3600))
        #expect(Einstellungen.uhrzeitMinute("03:30") == 210 && Einstellungen.uhrzeitMinute("24:00") == nil
                && Einstellungen.uhrzeitMinute("3:30") == nil && Einstellungen.uhrzeitMinute("23:59") == 1439)
    }

    /// Befund der App-Sitzung (Server-Sitzung 25): `sicherung_taeglich` um 06:56 auf 03:30 gestellt sicherte sofort.
    /// Nachgeholt wird nur, was wirklich verpasst ist: Einstellung galt zur Uhrzeit schon, letzte Sicherung fehlt
    /// oder ist aelter als 24 Stunden. Puenktlich (bis 2 Minuten danach) wie bisher.
    @Test func nachholenNurWennVerpasst() {
        let jetzt = Posix.jetzt
        let m = Nachtfenster.minute(jetzt)
        let vor206 = (m - 206 + 1440) % 1440      // "03:30" bei jetzt "06:56"
        let termin = jetzt - 206 * 60 - jetzt % 60
        // gerade eingeschaltet, noch keine Sicherung: bis morgen warten
        #expect(!Sicherung.faellig(minute: vor206, jetzt: jetzt, letzte: nil, gesetzt: jetzt - 5))
        #expect(Sicherung.naechste(minute: vor206, jetzt: jetzt, letzte: nil, gesetzt: jetzt - 5) == termin + 86_400)
        // gestern schon so eingestellt (gesetzt vor der Uhrzeit), Server war um 03:30 aus: nachholen
        #expect(Sicherung.faellig(minute: vor206, jetzt: jetzt, letzte: termin - 86_400 + 20, gesetzt: termin - 3600))
        #expect(Sicherung.naechste(minute: vor206, jetzt: jetzt, letzte: nil, gesetzt: termin - 3600) == jetzt)
        // nach einem Neustart (gesetzt unbekannt): nur, wenn die letzte aelter als 24 Stunden ist oder fehlt
        #expect(Sicherung.faellig(minute: vor206, jetzt: jetzt, letzte: nil))
        #expect(Sicherung.faellig(minute: vor206, jetzt: jetzt, letzte: jetzt - 86_400))
        #expect(!Sicherung.faellig(minute: vor206, jetzt: jetzt, letzte: jetzt - 20 * 3600))
        // puenktlich zaehlt "gesetzt" nicht (eine Minute vorher eingestellt, die Schleife kommt 40 s nach der Uhrzeit)
        let p = jetzt - 40
        #expect(Sicherung.faellig(minute: Nachtfenster.minute(p - p % 60), jetzt: p - p % 60 + 40, letzte: nil, gesetzt: p - p % 60 - 60))
        // heute schon gesichert: morgen
        #expect(Sicherung.naechste(minute: vor206, jetzt: jetzt, letzte: termin + 10) == termin + 86_400)
        #expect(Sicherung.naechste(minute: nil, jetzt: jetzt, letzte: nil) == nil)
    }

    /// `naechste_sicherung` in `GET`/`PATCH /einstellungen`, sobald die taegliche Sicherung laeuft.
    @Test func naechsteSicherungInDenEinstellungen() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let a = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: nil, katalog: k)
            let jetzt = Posix.jetzt
            let m = (Nachtfenster.minute(jetzt) - 206 + 1440) % 1440
            let uhrzeit = (m / 60 < 10 ? "0" : "") + "\(m / 60):" + (m % 60 < 10 ? "0" : "") + "\(m % 60)"
            try a.aendern(EinstellungenAenderung(sicherungTaeglich: .setzen(uhrzeit)), zeit: jetzt)
            #expect(a.lesen(jetzt: jetzt).naechsteSicherung == nil, "ohne laufende Sicherung keine Angabe")
            try FileManager.default.createDirectory(atPath: v + "/sicherungen", withIntermediateDirectories: true)
            a.sicherungOrdner.withLockedValue { $0 = v + "/sicherungen" }
            let termin = jetzt - 206 * 60 - jetzt % 60
            let e = a.lesen(jetzt: jetzt)
            #expect(e.naechsteSicherung == Zeitformat.iso(termin + 86_400), "\(e.naechsteSicherung ?? "-")")
            let json = String(decoding: try Protokoll.encoder.encode(e), as: UTF8.self)
            #expect(json.contains("\"naechste_sicherung\""))
            try a.aendern(EinstellungenAenderung(sicherungTaeglich: .loeschen), zeit: jetzt)
            #expect(a.lesen(jetzt: jetzt).naechsteSicherung == nil)
        }
    }

    @Test func einstellungSetzen() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let a = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: v + "/einstellungen.json", katalog: k)
            #expect(a.lesen().sicherungTaeglich == nil && a.sicherungMinute == nil && a.lesen().herkunft["sicherung_taeglich"] == "standard")
            #expect(try a.aendern(EinstellungenAenderung(sicherungTaeglich: .setzen("03:30"))) == ["sicherung_taeglich"])
            #expect(a.sicherungMinute == 210 && a.lesen().herkunft["sicherung_taeglich"] == "api")
            #expect(throws: Einstellungsablage.Fehler.self) { try a.aendern(EinstellungenAenderung(sicherungTaeglich: .setzen("25:00"))) }
            // ueberlebt einen Neustart
            let b = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: v + "/einstellungen.json", katalog: k)
            #expect(b.lesen().sicherungTaeglich == "03:30")
            try b.aendern(EinstellungenAenderung(sicherungTaeglich: .loeschen))
            #expect(b.sicherungMinute == nil)
        }
    }
}
