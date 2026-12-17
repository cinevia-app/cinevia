import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import filmhort_server

/// TMDB als optionale Einstellung (Server-Sitzung 65, Owner 16.11.2026): eigener Schluessel des Kunden ueber
/// `PATCH /einstellungen`, nie in Antworten, Log oder Audit; die TMDB-Laufzeit als zweite Quelle; Nennung im Nachweis.
@Suite("TMDB als Einstellung", .timeLimit(.minutes(2)))
struct TmdbEinstellungTests {
    static let schluessel = String(repeating: "ab12", count: 8)

    @Test func aenderungUndPruefung() throws {
        let a = try JSONDecoder().decode(EinstellungenAenderung.self, from: Data(#"{"tmdb_schluessel": null}"#.utf8))
        #expect(a.tmdbSchluessel == .loeschen && !a.leer)
        #expect(EinstellungenAenderung.bekannt.contains("tmdb_schluessel"))
        #expect(Einstellungen.aenderbar.contains("tmdb_schluessel"))
        for falsch in ["kurz", "0123456789abcdef 0123456789abcdef", String(repeating: "x", count: 1025), "0123456789abcdefä"] {
            #expect(Einstellungen.fehler(EinstellungenAenderung(tmdbSchluessel: .setzen(falsch)))?.feld == "tmdb_schluessel", "\(falsch)")
        }
        #expect(Einstellungen.fehler(EinstellungenAenderung(tmdbSchluessel: .setzen(Self.schluessel))) == nil)
        #expect(Einstellungen.fehler(EinstellungenAenderung(tmdbSchluessel: .setzen("eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.abc_DEF-123"))) == nil)
    }

    @Test func schluesselSetzenOhneIhnZuZeigen() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let pfad = v + "/einstellungen.json"
            let e = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: pfad, katalog: k)
            let bekommen = NIOLockedValueBox<[String?]>([])
            e.beiTmdb.withLockedValue { $0 = { s in bekommen.withLockedValue { $0.append(s) } } }
            var gelesen = e.lesen()
            #expect(gelesen.tmdbSchluesselGesetzt == false && gelesen.herkunft["tmdb_schluessel"] == "standard" && e.tmdbSchluessel == nil)

            #expect(try e.aendern(EinstellungenAenderung(tmdbSchluessel: .setzen(Self.schluessel))) == ["tmdb_schluessel"])
            gelesen = e.lesen()
            #expect(gelesen.tmdbSchluesselGesetzt == true && gelesen.herkunft["tmdb_schluessel"] == "api" && e.tmdbSchluessel == Self.schluessel)
            #expect(bekommen.withLockedValue { $0 } == [Self.schluessel])
            // Die Antwort und der Text fuer Log und Audit nennen den Schluessel nicht
            let json = String(decoding: try Protokoll.encoder.encode(gelesen), as: UTF8.self)
            #expect(!json.contains(Self.schluessel) && json.contains("\"tmdb_schluessel_gesetzt\":true"))
            #expect(AnfrageHandler.einstellungenText(gelesen, ["tmdb_schluessel"]) == "tmdb_schluessel=gesetzt")
            // einstellungen.json haelt ihn (0600) ueber einen Neustart
            #expect(try String(contentsOfFile: pfad, encoding: .utf8).contains(Self.schluessel))
            #expect((try FileManager.default.attributesOfItem(atPath: pfad)[.posixPermissions] as? Int) == 0o600)
            let k2 = try Katalog(pfad: v + "/katalog2.sqlite")
            #expect(Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: pfad, katalog: k2).tmdbSchluessel == Self.schluessel)
            // Gleich noch einmal: nichts geaendert
            #expect(try e.aendern(EinstellungenAenderung(tmdbSchluessel: .setzen(Self.schluessel))).isEmpty)
            // null: aus
            #expect(try e.aendern(EinstellungenAenderung(tmdbSchluessel: .loeschen)) == ["tmdb_schluessel"])
            #expect(e.lesen().tmdbSchluesselGesetzt == false && bekommen.withLockedValue { $0 }.last == .some(nil))
            #expect(AnfrageHandler.einstellungenText(e.lesen(), ["tmdb_schluessel"]) == "tmdb_schluessel=aus")
        }
    }

    @Test func schluesselAusKonfigurationAusschalten() async throws {
        try await mitTempVerzeichnis { v in
            var konf = Konfiguration()
            konf.tmdbSchluessel = Self.schluessel
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let e = Einstellungsablage(konfiguration: konf, ausDatei: ["tmdbSchluessel"], pfad: nil, katalog: k)
            #expect(e.lesen().tmdbSchluesselGesetzt == true && e.lesen().herkunft["tmdb_schluessel"] == "konfiguration")
            try e.aendern(EinstellungenAenderung(tmdbSchluessel: .loeschen))
            #expect(e.tmdbSchluessel == nil && e.lesen().herkunft["tmdb_schluessel"] == "api")
            // zuruecksetzen: wieder der aus konfiguration.json
            try e.aendern(EinstellungenAenderung(zuruecksetzen: true))
            #expect(e.tmdbSchluessel == Self.schluessel)
        }
    }

    @Test func abgleichNimmtDenNeuenSchluessel() async throws {
        try await mitTempVerzeichnis { v in
            let a = Abgleich(ablage: try Ablage(verzeichnis: v), tmdbSchluessel: nil)
            #expect(a.tmdbSchluessel == nil)
            a.tmdbSetzen("  " + Self.schluessel + " ")
            #expect(a.tmdbSchluessel == Self.schluessel)
            a.tmdbSetzen("   ")
            #expect(a.tmdbSchluessel == nil)
            // Der Stand nennt TMDB: mit Schluessel gleicht der naechste Lauf neu ab
            let anfrage = Abgleich.Anfrage(titel: "X", jahr: 2001, serie: false, dauer: 6000)
            #expect(Katalog.abgleichStand(anfrage, tmdb: true) != Katalog.abgleichStand(anfrage, tmdb: false))
        }
    }

    /// Wikidata nennt 100 min, TMDB 110 min, die Datei laeuft 110: passt gegen TMDB, der Beleg sagt woher.
    @Test func zweiteLaufzeitVonTmdb() throws {
        var k = AbgleichLaufzeitTests.kandidat([100])
        k.tmdbDauer = 6600
        let i = Abgleich.anwenden(k, auf: AbgleichLaufzeitTests.identitaet(.keiner, ist: 6610), art: .film, dauer: 6610, dauern: [6610])
        let l = try #require(i.belege.first { $0.feld == .laufzeit })
        #expect(l.passt == true && l.vergleichQuelle == .tmdb && l.vergleichWert == .zahl(6600))
        // passt die aus Wikidata, bleibt sie die Quelle
        let w = Abgleich.anwenden(k, auf: AbgleichLaufzeitTests.identitaet(.keiner, ist: 6010), art: .film, dauer: 6010, dauern: [6010])
        #expect(w.belege.first { $0.feld == .laufzeit }?.vergleichQuelle == .wikidata)
        // ohne TMDB wie bisher unpassend
        let ohne = Abgleich.anwenden(AbgleichLaufzeitTests.kandidat([100]), auf: AbgleichLaufzeitTests.identitaet(.keiner, ist: 6610), art: .film,
                                     dauer: 6610, dauern: [6610])
        #expect(ohne.belege.first { $0.feld == .laufzeit }?.passt == false)
    }

    @Test func nennungImNachweis() throws {
        let json = String(decoding: try Protokoll.encoder.encode(BildNachweis.tmdb), as: UTF8.self)
        #expect(json.contains("\"nennung\":\"This product uses the TMDB API but is not endorsed or certified by TMDB.\""))
        #expect(json.contains("\"quelle\":\"tmdb\""))
    }
}
