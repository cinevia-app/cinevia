@testable import Beispielkatalog
import FilmhortMCP
@testable import FilmhortProtokoll
import Foundation
import Testing

/// Werkzeuge und Ressourcen gegen die Typen aus FilmhortProtokoll: Schemas und CodingKeys nennen
/// dieselben Felder, und jede Ausgabe laesst sich in ihren Typ lesen und unveraendert wieder schreiben.
@Suite("Werkzeuge und FilmhortProtokoll")
struct WerkzeugdatenTests {
    typealias W = Werkzeugdaten

    struct Typen {
        let eingabe: [String]
        let ausgabe: [String]
        let rundlauf: @Sendable (JSONWert) throws -> JSONWert
    }

    static func felder<K: CodingKey & CaseIterable>(_: K.Type) -> [String] { K.allCases.map(\.stringValue) }

    static func rundlauf<T: Codable>(_: T.Type) -> @Sendable (JSONWert) throws -> JSONWert {
        { try JSONWert.aus($0.als(T.self)) }
    }

    static let typen: [String: Typen] = [
        W.Name.titelSuchen: .init(eingabe: felder(W.TitelSuchenEingabe.CodingKeys.self), ausgabe: felder(Suchergebnis.CodingKeys.self),
                                  rundlauf: rundlauf(W.TitelSuchenAusgabe.self)),
        W.Name.titelPruefen: .init(eingabe: felder(W.TitelPruefenEingabe.CodingKeys.self), ausgabe: felder(W.TitelPruefenAusgabe.CodingKeys.self),
                                   rundlauf: rundlauf(W.TitelPruefenAusgabe.self)),
        W.Name.zuordnungSetzen: .init(eingabe: felder(W.ZuordnungSetzenEingabe.CodingKeys.self), ausgabe: felder(W.ZuordnungAusgabe.CodingKeys.self),
                                      rundlauf: rundlauf(W.ZuordnungAusgabe.self)),
        W.Name.zuordnungBestaetigen: .init(eingabe: felder(W.ZuordnungBestaetigenEingabe.CodingKeys.self), ausgabe: felder(W.ZuordnungAusgabe.CodingKeys.self),
                                           rundlauf: rundlauf(W.ZuordnungAusgabe.self)),
        W.Name.quelleScannen: .init(eingabe: felder(W.QuelleScannenEingabe.CodingKeys.self), ausgabe: felder(W.AuftragAusgabe.CodingKeys.self),
                                    rundlauf: rundlauf(W.AuftragAusgabe.self)),
        W.Name.wiedergabeStarten: .init(eingabe: felder(W.WiedergabeStartenEingabe.CodingKeys.self), ausgabe: felder(W.WiedergabeStartenAusgabe.CodingKeys.self),
                                        rundlauf: rundlauf(W.WiedergabeStartenAusgabe.self)),
        W.Name.wiedergabeSteuern: .init(eingabe: felder(W.WiedergabeSteuernEingabe.CodingKeys.self), ausgabe: felder(W.WiedergabeSteuernAusgabe.CodingKeys.self),
                                        rundlauf: rundlauf(W.WiedergabeSteuernAusgabe.self)),
        W.Name.offeneZuordnungen: .init(eingabe: felder(W.OffeneZuordnungenEingabe.CodingKeys.self), ausgabe: felder(Pruefliste.CodingKeys.self),
                                        rundlauf: rundlauf(W.OffeneZuordnungenAusgabe.self)),
        W.Name.auftragAnlegen: .init(eingabe: felder(W.AuftragAnlegenEingabe.CodingKeys.self), ausgabe: felder(W.AuftragAusgabe.CodingKeys.self),
                                     rundlauf: rundlauf(W.AuftragAusgabe.self)),
        W.Name.auftraegeAnlegen: .init(eingabe: felder(AuftragsStapel.CodingKeys.self), ausgabe: felder(StapelErgebnis.CodingKeys.self),
                                       rundlauf: rundlauf(StapelErgebnis.self)),
        W.Name.einstellungenLesen: .init(eingabe: [], ausgabe: felder(Einstellungen.CodingKeys.self), rundlauf: rundlauf(Einstellungen.self)),
        // tmdb_schluessel nicht ueber MCP (Server-Sitzung 65): das Werkzeug lehnt ihn ab, das Schema nennt ihn nicht
        W.Name.einstellungenSetzen: .init(eingabe: felder(EinstellungenAenderung.CodingKeys.self).filter { $0 != "tmdb_schluessel" }, ausgabe: felder(Einstellungen.CodingKeys.self),
                                          rundlauf: rundlauf(Einstellungen.self)),
        W.Name.dvdsEinreihen: .init(eingabe: felder(Einreihen.CodingKeys.self), ausgabe: felder(Einreihung.CodingKeys.self),
                                    rundlauf: rundlauf(Einreihung.self)),
        W.Name.quelleAufraeumen: .init(eingabe: felder(QuelleAufraeumenEingabe.CodingKeys.self), ausgabe: felder(Aufraeumen.CodingKeys.self),
                                       rundlauf: rundlauf(Aufraeumen.self)),
        W.Name.auftraegeUebersicht: .init(eingabe: [], ausgabe: felder(Auftragsuebersicht.CodingKeys.self), rundlauf: rundlauf(Auftragsuebersicht.self)),
        W.Name.auftragAbbrechen: .init(eingabe: felder(W.AuftragIdEingabe.CodingKeys.self), ausgabe: felder(W.AuftragAusgabe.CodingKeys.self),
                                       rundlauf: rundlauf(W.AuftragAusgabe.self)),
        W.Name.auftragWiederholen: .init(eingabe: felder(W.AuftragIdEingabe.CodingKeys.self), ausgabe: felder(W.AuftragWiederholenAusgabe.CodingKeys.self),
                                         rundlauf: rundlauf(W.AuftragWiederholenAusgabe.self)),
        W.Name.aktualisierungPruefen: .init(eingabe: felder(W.AktualisierungPruefenEingabe.CodingKeys.self), ausgabe: felder(Aktualisierung.CodingKeys.self),
                                            rundlauf: rundlauf(Aktualisierung.self)),
        W.Name.aktualisierungEinspielen: .init(eingabe: felder(AktualisierungEinspielen.CodingKeys.self), ausgabe: felder(Aktualisierung.CodingKeys.self),
                                               rundlauf: rundlauf(Aktualisierung.self)),
        W.Name.quelleInhalt: .init(eingabe: felder(W.QuelleInhaltEingabe.CodingKeys.self), ausgabe: felder(Quelleninhalt.CodingKeys.self),
                                   rundlauf: rundlauf(Quelleninhalt.self)),
        W.Name.quelleBefunde: .init(eingabe: felder(QuelleBefundeEingabe.CodingKeys.self), ausgabe: felder(Quellenbefunde.CodingKeys.self),
                                    rundlauf: rundlauf(Quellenbefunde.self)),
        W.Name.standbilderOffen: .init(eingabe: felder(StandbilderOffenEingabe.CodingKeys.self), ausgabe: felder(StandbildListe.CodingKeys.self),
                                       rundlauf: rundlauf(StandbildListe.self)),
        W.Name.standbildFreigeben: .init(eingabe: felder(StandbildEingabe.CodingKeys.self), ausgabe: felder(Standbild.CodingKeys.self),
                                         rundlauf: rundlauf(Standbild.self)),
        W.Name.standbildVerwerfen: .init(eingabe: felder(StandbildEingabe.CodingKeys.self), ausgabe: felder(StandbildVerworfen.CodingKeys.self),
                                         rundlauf: rundlauf(StandbildVerworfen.self)),
        W.Name.pruefberichtLesen: .init(eingabe: felder(W.PruefberichtLesenEingabe.CodingKeys.self), ausgabe: felder(W.PruefberichtLesenAusgabe.CodingKeys.self),
                                        rundlauf: rundlauf(W.PruefberichtLesenAusgabe.self)),
        W.Name.genresAuflisten: .init(eingabe: felder(W.GenresEingabe.CodingKeys.self), ausgabe: felder(GenreListe.CodingKeys.self),
                                      rundlauf: rundlauf(W.GenresAusgabe.self)),
        W.Name.serienAuflisten: .init(eingabe: felder(W.SerienEingabe.CodingKeys.self), ausgabe: felder(Serienliste.CodingKeys.self),
                                      rundlauf: rundlauf(W.SerienAusgabe.self)),
        W.Name.serieFolgen: .init(eingabe: felder(W.SerieFolgenEingabe.CodingKeys.self), ausgabe: felder(Suchergebnis.CodingKeys.self),
                                  rundlauf: rundlauf(W.SerieFolgenAusgabe.self)),
        W.Name.versatzLesen: .init(eingabe: felder(W.VersatzLesenEingabe.CodingKeys.self), ausgabe: felder(Versatz.CodingKeys.self),
                                   rundlauf: rundlauf(W.VersatzAusgabe.self)),
        W.Name.versatzSetzen: .init(eingabe: felder(W.VersatzSetzenEingabe.CodingKeys.self), ausgabe: felder(Versatz.CodingKeys.self),
                                    rundlauf: rundlauf(W.VersatzAusgabe.self)),
        W.Name.gleicheFilmeEntscheiden: .init(eingabe: felder(W.GleicheFilmeEingabe.CodingKeys.self), ausgabe: felder(GleicheFilmeErgebnis.CodingKeys.self),
                                              rundlauf: rundlauf(W.GleicheFilmeAusgabe.self)),
        W.Name.merklisteLesen: .init(eingabe: felder(W.MerklisteLesenEingabe.CodingKeys.self), ausgabe: felder(Liste<ListenEintrag>.CodingKeys.self),
                                     rundlauf: rundlauf(W.MerklisteLesenAusgabe.self)),
        W.Name.merklisteSetzen: .init(eingabe: felder(W.MerklisteSetzenEingabe.CodingKeys.self), ausgabe: felder(W.MerklisteSetzenAusgabe.CodingKeys.self),
                                      rundlauf: rundlauf(W.MerklisteSetzenAusgabe.self)),
        W.Name.profileAuflisten: .init(eingabe: [], ausgabe: felder(W.ProfileAuflistenAusgabe.CodingKeys.self),
                                       rundlauf: rundlauf(W.ProfileAuflistenAusgabe.self)),
    ]

    func werkzeuge() -> [Werkzeug] { Werkzeuge.alle(Katalog(scanSchritt: .zero)) }

    @Test func jedesWerkzeugHatTypen() {
        #expect(Set(werkzeuge().map(\.name)) == Set(W.Name.alle))
        #expect(Set(Self.typen.keys) == Set(W.Name.alle))
    }

    /// Eingabeschema und Eingabetyp kennen genau dieselben Felder (sonst ginge ein Argument verloren).
    @Test(arguments: W.Name.alle) func eingabeschemaGleichCodingKeys(_ name: String) throws {
        let w = try #require(werkzeuge().first { $0.name == name })
        let schema = Set(w.eingabeSchema["properties"]?.objekt?.keys.map { $0 } ?? [])
        #expect(schema == Set(try #require(Self.typen[name]).eingabe), "\(name)")
    }

    /// Jedes Feld des Ausgabeschemas gibt es im Ausgabetyp (der Typ darf mehr haben, z. B. `weiter`).
    @Test(arguments: W.Name.alle) func ausgabeschemaInCodingKeys(_ name: String) throws {
        let w = try #require(werkzeuge().first { $0.name == name })
        let schema = Set(w.ausgabeSchema?["properties"]?.objekt?.keys.map { $0 } ?? [])
        #expect(!schema.isEmpty)
        #expect(schema.subtracting(try #require(Self.typen[name]).ausgabe).isEmpty, "\(name)")
    }

    /// Ablauf ueber die Werkzeuge; jedes structuredContent wird gelesen und wieder geschrieben.
    @Test func ausgabenLaufenDurchDieTypen() async throws {
        var u = await Umgebung.neu()
        _ = try await u.initialisiere()
        let aufrufe: [(String, JSONWert)] = [
            ("titel_suchen", ["suche": "divide"]),
            ("titel_suchen", [:]),
            ("titel_pruefen", ["titel_id": "tit-0001"]),
            ("titel_pruefen", ["titel_id": "tit-0005"]),
            ("offene_zuordnungen", [:]),
            ("zuordnung_setzen", ["titel_id": "tit-0004", "tmdb_id": 38541, "notiz": "Test"]),
            ("zuordnung_setzen", ["titel_id": "tit-0003", "tmdb_id": 1399, "serie": ["titel": "Game of Thrones", "staffel": 1, "folge": 2]]),
            ("zuordnung_bestaetigen", ["titel_id": "tit-0004", "trotz_widerspruch": true]),
            ("quelle_scannen", ["quelle_id": "qu-raid-zuhause"]),
            ("wiedergabe_starten", ["titel_id": "tit-0001", "geraet": "Wohnzimmer"]),
            ("wiedergabe_steuern", ["geraet": "Wohnzimmer", "befehl": "relativ", "sekunden": -30]),
            ("wiedergabe_steuern", ["geraet": "Wohnzimmer", "befehl": "stopp"]),
            ("auftrag_anlegen", ["art": "umwandlung", "titel_id": "tit-0004"]),
            ("auftraege_anlegen", ["art": "video_umwandeln", "titel_ids": ["tit-0004", "tit-0001"]]),
            ("pruefbericht_lesen", ["titel_id": "tit-0001"]),
            ("pruefbericht_lesen", ["titel_id": "tit-0004"]),
            ("titel_suchen", ["sortierung": "jahr", "absteigend": true, "limit": 2, "ab": 1]),
            ("titel_suchen", ["genre": "Q471839", "sprache": "en"]),
            ("titel_pruefen", ["titel_id": "tit-0001", "sprache": "en"]),
            ("genres_auflisten", [:]),
            ("genres_auflisten", ["sprache": "en"]),
            ("serien_auflisten", [:]),
            ("versatz_lesen", ["datei_id": "dat-0003"]),
            ("versatz_setzen", ["datei_id": "dat-0003", "ton_ms": -120]),
            ("merkliste_setzen", ["titel_id": "tit-0001", "gemerkt": true]),
            ("merkliste_lesen", [:]),
            ("versatz_lesen", ["datei_id": "dat-0003"]),
        ]
        let schemas = Dictionary(uniqueKeysWithValues: werkzeuge().map { ($0.name, $0.ausgabeSchema) })
        for (name, argumente) in aufrufe {
            let r = try await u.werkzeug(name, argumente)
            #expect(r["isError"]?.bool == false, "\(name): \(r["content"]?.jsonText() ?? "")")
            let inhalt = try #require(r["structuredContent"], "\(name)")
            let zurueck = try #require(Self.typen[name]).rundlauf(inhalt)
            #expect(inhalt.abweichung(zu: zurueck) == nil, "\(name): \(inhalt.abweichung(zu: zurueck) ?? "")")
            if let s = schemas[name] ?? nil { #expect(SchemaPruefer.pruefe(inhalt, gegen: s).isEmpty, "\(name)") }
        }
    }

    /// Serien, Folgen, Filter und Fehler der neuen Werkzeuge.
    @Test func neueWerkzeuge() async throws {
        var u = await Umgebung.neu()
        _ = try await u.initialisiere()
        let serien = try await u.werkzeug("serien_auflisten", [:])
        let sid = try #require(serien["structuredContent"]?["eintraege"]?.liste?.first?["id"]?.text)
        let folgen = try await u.werkzeug("serie_folgen", ["serie_id": .text(sid), "staffel": 1])
        #expect(folgen["isError"]?.bool == false)
        let f = try #require(folgen["structuredContent"])
        #expect(f.abweichung(zu: try Self.typen["serie_folgen"]!.rundlauf(f)) == nil)
        #expect(f["eintraege"]?.liste?.allSatisfy { $0["serie"]?["staffel"]?.ganz == 1 } == true)
        for (name, argumente, teil) in [
            ("serie_folgen", ["serie_id": "ser-gibtsnicht"] as JSONWert, "gibt es nicht"),
            ("versatz_setzen", ["datei_id": "dat-0003"], "ton_ms oder untertitel_ms"),
            ("versatz_setzen", ["datei_id": "dat-0003", "ton_ms": 9000], "ton_ms"),
            ("versatz_lesen", ["datei_id": "dat-9999"], "gibt es nicht"),
            ("titel_suchen", ["sortierung": "beliebt"], "sortierung"),
            ("titel_suchen", ["jahr_von": 2010, "jahr_bis": 2000], "jahr_von"),
            ("titel_suchen", ["sprache": "fr"], "sprache"),
            ("gleiche_filme_entscheiden", ["titel_ids": ["tit-0001", "tit-0002"], "entscheidung": "getrennt"], "tit-000"),
        ] as [(String, JSONWert, String)] {
            let r = try await u.werkzeug(name, argumente)
            #expect(r["isError"]?.bool == true, "\(name) \(argumente.jsonText())")
            #expect(r["content"]?.jsonText().contains(teil) == true, "\(name): \(r["content"]?.jsonText() ?? "")")
        }
    }

    /// Fehlerhafte Argumente, die das Schema durchlaesst, meldet das Lesen in den Typ mit Feldpfad.
    @Test func lesefehlerNenntFeld() throws {
        #expect(throws: WerkzeugFehler.self) { try Werkzeuge.lies(["befehl": "pause"], W.WiedergabeSteuernEingabe.self) }
        do {
            _ = try Werkzeuge.lies(["geraet": "x", "befehl": "pause", "spur": "zwei"], W.WiedergabeSteuernEingabe.self)
            Issue.record("haette werfen sollen")
        } catch let f as WerkzeugFehler {
            #expect(f.meldung.contains("spur"))
        }
    }

    @Test func ressourcenLaufenDurchDieTypen() async throws {
        let k = Katalog(scanSchritt: .zero)
        let r = KatalogRessourcen(k)
        let faelle: [(String, @Sendable (JSONWert) throws -> JSONWert)] = [
            ("mediathek://katalog", Self.rundlauf(W.Katalog.self)),
            ("mediathek://pruefliste", Self.rundlauf(Pruefliste.self)),
            ("mediathek://geraete", Self.rundlauf(Liste<Geraet>.self)),
            ("mediathek://quellen", Self.rundlauf(Liste<Quelle>.self)),
            ("mediathek://auftraege", Self.rundlauf(Liste<Auftrag>.self)),
            ("mediathek://titel/tit-0002", Self.rundlauf(Titel.self)),
            ("mediathek://dateien/dat-0003/sidecar", Self.rundlauf(Sidecar.self)),
        ]
        for (uri, rundlauf) in faelle {
            let text = try #require(try await r.lies(uri: uri).first?.text)
            let w = try JSONWert.lies(Data(text.utf8))
            let zurueck = try rundlauf(w)
            #expect(w.abweichung(zu: zurueck) == nil, "\(uri): \(w.abweichung(zu: zurueck) ?? "")")
        }
    }
}
