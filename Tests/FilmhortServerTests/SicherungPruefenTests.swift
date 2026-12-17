import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Sicherung pruefen ohne Handarbeit (Server-Sitzung 44, Auftrag 38 Punkt 3): Trockenlauf der Wiederherstellung in ein
/// Wegwerf-Verzeichnis, Befund `sicherung_geprueft`, Grund `sicherung_nicht_wiederherstellbar`.
@Suite("Sicherung pruefen", .serialized, .timeLimit(.minutes(3)))
struct SicherungPruefenTests {
    /// Datenverzeichnis mit einem Token, Einstellungen und einer Quelle; gesichert nach `<v>/sicherungen`.
    private func gesichert(_ v: String) throws -> (daten: String, ordner: String, stand: Sicherung.Stand) {
        let daten = v + "/daten"
        try FileManager.default.createDirectory(atPath: daten + "/tls", withIntermediateDirectories: true)
        _ = try Katalog(pfad: daten + "/katalog.sqlite")
        let zugang = try Zugang(pfad: daten + "/zugang.sqlite")
        _ = try zugang.anlegen(name: "Telefon", rechte: [.lesen], jetzt: 1_700_000_000)
        _ = try zugang.anlegen(name: "Fernseher", rechte: [.lesen, .abspielen], jetzt: 1_700_000_000)
        try Data(#"{"sicherung_taeglich": "03:30"}"#.utf8).write(to: URL(fileURLWithPath: daten + "/einstellungen.json"))
        try Quellenverwaltung.schreiben(daten + "/" + Quellenverwaltung.dateiname, [v + "/Filme", v + "/Serien"])
        try Data("-----BEGIN PRIVATE KEY-----\nabc\n".utf8).write(to: URL(fileURLWithPath: daten + "/tls/schluessel.pem"))
        let (ordner, stand) = try Sicherung.sichern(daten: daten, nach: v + "/sicherungen", jetzt: 1_762_745_400)
        return (daten, ordner, stand)
    }

    @Test func sichernZaehltDenInhalt() async throws {
        try await mitTempVerzeichnis { v in
            let (_, ordner, stand) = try gesichert(v)
            let i = try #require(stand.inhalt)
            #expect(i.tokens == 2 && i.kopplungen == 0 && i.titel == 0 && i.wiedergabestaende == 0 && i.listeneintraege == 0)
            #expect(i.einstellungen == 1 && i.quellen == 2)
            #expect(i.text == "2 Tokens, 0 Kopplungen, 0 Titel, 0 Wiedergabestaende, 0 Listeneintraege, 1 Einstellungen, 2 Quellen")
            // Zaehlen schreibt nichts in den Stand (immutable): Pruefsummen gleich, kein -wal/-shm
            #expect(try Sicherung.pruefen(ordner) == stand)
            #expect(!FileManager.default.fileExists(atPath: ordner + "/katalog.sqlite-wal"))
            #expect(!FileManager.default.fileExists(atPath: ordner + "/zugang.sqlite-shm"))
        }
    }

    @Test func trockenlaufOk() async throws {
        try await mitTempVerzeichnis { v in
            let (daten, ordner, stand) = try gesichert(v)
            let vorher = try FileManager.default.contentsOfDirectory(atPath: daten).sorted()
            let (g, inhalt) = Sicherung.trockenlauf(ordner, jetzt: 1_762_745_460)
            #expect(g.ergebnis == SicherungGeprueft.ok && g.befundCode == nil)
            #expect(g.stand == stand.zeit && g.am == Zeitformat.iso(1_762_745_460))
            #expect(g.befund?.contains("Inhalt vollstaendig") == true)
            #expect(inhalt == stand.inhalt)
            // Wegwerf-Verzeichnis wieder weg, Datenverzeichnis und Stand unberuehrt
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/sicherungen") == [Posix.dateiname(ordner)])
            #expect(try FileManager.default.contentsOfDirectory(atPath: daten).sorted() == vorher)
            #expect(try Sicherung.pruefen(ordner) == stand)
        }
    }

    @Test func beschaedigteDateiIstNichtWiederherstellbar() async throws {
        try await mitTempVerzeichnis { v in
            let (_, ordner, _) = try gesichert(v)
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: ordner + "/zugang.sqlite"))
            try h.seek(toOffset: 200)
            h.write(Data([0xFF, 0x00, 0xFF]))
            try h.close()
            let (g, inhalt) = Sicherung.trockenlauf(ordner)
            #expect(g.ergebnis == SicherungGeprueft.fehler && g.befundCode == "pruefsumme" && inhalt == nil)
            #expect(g.befund?.contains("zugang.sqlite") == true)
            #expect(g.befund?.contains(v) == false)                    // keine Pfade (ohne Token lesbar)
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/sicherungen") == [Posix.dateiname(ordner)])
        }
    }

    @Test func fehlendesIstUnvollstaendig() async throws {
        try await mitTempVerzeichnis { v in
            let (_, ordner, stand) = try gesichert(v)
            // stand.json behauptet mehr, als zurueckkommt (wie ein Token, das beim Kopieren verloren ging)
            var anders = stand
            anders.inhalt?.tokens = 3
            try Data(try Protokoll.encoder.encode(anders)).write(to: URL(fileURLWithPath: ordner + "/stand.json"))
            let (g, _) = Sicherung.trockenlauf(ordner)
            #expect(g.ergebnis == SicherungGeprueft.fehler && g.befundCode == "unvollstaendig")
            #expect(g.befund?.contains("gesichert 3 Tokens") == true && g.befund?.contains("zurueck 2 Tokens") == true)
        }
    }

    @Test func aeltererStandOhneZaehlung() async throws {
        try await mitTempVerzeichnis { v in
            let (_, ordner, stand) = try gesichert(v)
            var alt = stand
            alt.inhalt = nil
            try Data(try Protokoll.encoder.encode(alt)).write(to: URL(fileURLWithPath: ordner + "/stand.json"))
            let (g, inhalt) = Sicherung.trockenlauf(ordner)
            #expect(g.ergebnis == SicherungGeprueft.ok && g.befund?.contains("ohne Zaehlung") == true)
            #expect(inhalt?.tokens == 2)
        }
    }

    @Test func keineSicherungUndNeuereFassung() async throws {
        try await mitTempVerzeichnis { v in
            let (g, _) = Sicherung.trockenlauf(v + "/gibt-es-nicht")
            #expect(g.ergebnis == SicherungGeprueft.fehler && g.befundCode == "keine_sicherung")
            let (_, ordner, stand) = try gesichert(v)
            var neuer = stand
            neuer.schema = Katalog.schemaVersion + 1
            try Data(try Protokoll.encoder.encode(neuer)).write(to: URL(fileURLWithPath: ordner + "/stand.json"))
            #expect(Sicherung.trockenlauf(ordner).0.befundCode == "schema_neuer")
        }
    }

    @Test func befundUeberlebtNeustartUndStehtInDenEinstellungen() async throws {
        try await mitTempVerzeichnis { v in
            let (daten, ordner, _) = try gesichert(v)
            #expect(Sicherung.geprueftLesen(daten: daten) == nil)
            let (g, _) = Sicherung.trockenlauf(ordner)
            try Sicherung.geprueftSchreiben(g, daten: daten)
            #expect(Sicherung.geprueftLesen(daten: daten) == g)
            // nicht Teil der Sicherung (sonst pruefte jeder Stand den vorigen Befund mit)
            #expect(!Sicherung.erlaubt(Sicherung.geprueftDatei))
            let k = try Katalog(pfad: daten + "/katalog.sqlite")
            let e = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: daten + "/einstellungen.json", katalog: k)
            e.sicherungGeprueft.withLockedValue { $0 = Sicherung.geprueftLesen(daten: daten) }
            let json = String(decoding: try Protokoll.encoder.encode(e.lesen()), as: UTF8.self)
            #expect(json.contains(#""sicherung_geprueft""#) && json.contains(#""ergebnis":"ok""#))
        }
    }

    @Test func gesundheitUndServerKodieren() throws {
        let g = SicherungGeprueft(stand: "2026-11-11T02:30:04Z", am: "2026-11-11T02:30:09Z", ergebnis: "fehler",
                                  befund: "Pruefsumme von zugang.sqlite stimmt nicht; die Sicherung ist beschaedigt", befundCode: "pruefsumme")
        let h = Gesundheit(status: "eingeschraenkt", version: "0.3.0", laufzeitSekunden: 5, katalogBereit: true,
                           gruende: [.sicherungNichtWiederherstellbar], sicherungGeprueft: g)
        let text = String(decoding: try Protokoll.encoder.encode(h), as: UTF8.self)
        #expect(text.contains(#""sicherung_nicht_wiederherstellbar""#) && text.contains(#""befund_code":"pruefsumme""#))
        #expect(try Protokoll.decoder.decode(Gesundheit.self, from: Data(text.utf8)) == h)
        let s = ServerAuskunft(name: "n", serverId: "srv-1", sicherungGeprueft: g)
        #expect(try Protokoll.decoder.decode(ServerAuskunft.self, from: try Protokoll.encoder.encode(s)).sicherungGeprueft == g)
    }
}
