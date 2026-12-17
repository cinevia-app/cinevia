import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

/// Kandidaten der Pruefliste mit Bild, Jahr, Quelle und Gruenden (Server-Sitzung 54, Auftrag 48 Punkt 2).
@Suite("Kandidaten mit Bild und Jahr", .timeLimit(.minutes(3)))
struct KandidatenBildTests {
    static func zeile(_ q: String, _ label: String, typ: String = "Q11424", extra: String = "") -> String {
        #"{"item":{"value":"http://www.wikidata.org/entity/\#(q)"},"itemLabel":{"value":"\#(label)"},"typ":{"value":"http://www.wikidata.org/entity/\#(typ)"}\#(extra)}"#
    }

    static func sparql(_ zeilen: [String]) -> String { #"{"results":{"bindings":["# + zeilen.joined(separator: ",") + "]}}" }

    /// Serien fuehren selten P577, meist nur den Beginn P580: der gibt das Jahr, P577 geht vor.
    @Test func jahrAusBeginn() throws {
        let k = try Abgleich.kandidaten(sparql: Self.sparql([
            Self.zeile("Q1", "Misfits", typ: "Q5398426", extra: #","beginn":{"value":"2009-11-12T00:00:00Z"}"#),
            Self.zeile("Q2", "Beides", extra: #","datum":{"value":"2001-01-01T00:00:00Z"},"beginn":{"value":"1999-01-01T00:00:00Z"}"#),
            Self.zeile("Q3", "Nichts"),
        ]))
        #expect(k.map(\.jahr) == [2009, 2001, nil])
        #expect(k[0].serie)
        #expect(Abgleich.sparql(suche: "x").contains("wdt:P580 ?beginn"))
    }

    /// Die Gruende folgen den Punkten: Titel, Jahr, Laufzeit, TMDB-Kennung, Art.
    @Test func gruende() {
        let a = Abgleich.Anfrage(titel: "Running Man", jahr: 1987, serie: false, dauer: 101 * 60)
        func codes(_ k: Abgleich.Kandidat, _ a: Abgleich.Anfrage = a) -> [String] { Abgleich.gruende(k, a).map(\.code) }
        let gut = Abgleich.Kandidat(quelle: .tmdb, tmdbId: 865, titel: "Running Man", jahr: 1987, dauer: 101 * 60, serie: false)
        #expect(codes(gut) == ["kandidat_titel_gleich", "kandidat_jahr_gleich", "kandidat_laufzeit_passt", "kandidat_tmdb_kennung"])
        let neu = Abgleich.Kandidat(quelle: .wikidata, wikidataId: "Q9", titel: "Running Man", jahr: 2025, dauer: 133 * 60, serie: false)
        let g = Abgleich.gruende(neu, a)
        #expect(g.map(\.code) == ["kandidat_titel_gleich", "kandidat_jahr_anders", "kandidat_laufzeit_anders"])
        #expect(g[1].text == "Jahr 2025 statt 1987" && g[2].text == "Laufzeit 133 min, die Datei hat 101 min")
        let nah = Abgleich.Kandidat(quelle: .wikidata, wikidataId: "Q8", titel: "Running Man", jahr: 1988, serie: true)
        #expect(codes(nah) == ["kandidat_titel_gleich", "kandidat_jahr_nah", "kandidat_ist_serie"])
        // Ueber eine bekannte Kennung; Serie gesucht, Film gefunden; spaeterer Suchtext
        var b = a
        b.wikidataId = "Q9"
        #expect(codes(neu, b).first == "kandidat_ueber_kennung")
        let anders = Abgleich.Kandidat(quelle: .wikidata, wikidataId: "Q5", titel: "Running Man Extended", jahr: 1987, serie: false)
        #expect(codes(anders).first == "kandidat_titel_aehnlich")
        let s = Abgleich.Anfrage(titel: "Akte X", jahr: nil, serie: true, dauer: nil)
        #expect(codes(Abgleich.Kandidat(quelle: .wikidata, wikidataId: "Q7", titel: "Akte X", jahr: 1998, serie: false), s)
                == ["kandidat_titel_gleich", "kandidat_ist_film"])
        var kurz = Abgleich.Kandidat(quelle: .wikidata, wikidataId: "Q6", titel: "A New Hope", jahr: 1977, serie: false)
        kurz.suchtext = "A New Hope"
        let sw = Abgleich.Anfrage(titel: "Star Wars – A New Hope", jahr: 1977, serie: false, dauer: nil)
        #expect(codes(kurz, sw) == ["kandidat_titel_gleich", "kandidat_suchtext", "kandidat_jahr_gleich"])
    }

    /// Ganzer Weg: Abgleich mit zwei Kandidaten (einer mit Plakat, einer ohne Bild), Pruefliste ueber HTTP mit
    /// Bild, Jahr, Quelle und Gruenden, das Bild ueber den Server (einmal geholt), unbekannter Kandidat 404.
    @Test func ueberHTTP() async throws {
        let png = HintergrundTests.png(500, 750)
        let antwort = Self.sparql([
            Self.zeile("Q501", "klein", extra: #","datum":{"value":"2001-01-01T00:00:00Z"},"plakat":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Klein.png"}"#),
            Self.zeile("Q502", "klein", typ: "Q5398426", extra: #","beginn":{"value":"2010-01-01T00:00:00Z"}"#),
        ])
        let netz = Netzersatz([("FilePath/Klein.png", .init(status: 200, typ: "image/png", koerper: png)),
                               ("query.wikidata.org", .init(status: 200, typ: "application/sparql-results+json", koerper: Array(antwort.utf8)))])
        try await H.mitServer(anpassen: { d, v in
            let ablage = try Ablage(verzeichnis: v)
            ablage.abrufer = netz.abrufer()
            d.ablage = ablage
        }) { u in
            let k = u.dienste.katalog
            let t = try #require(try k.titelSuchen(suche: "klein", status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
            _ = await k.abgleichen(Abgleich(ablage: try #require(u.dienste.ablage), tmdbSchluessel: nil))
            let a = try await H.curl(u, "/api/v1/pruefen?titel=\(t.id)")
            #expect(a.status == 200)
            let liste = try Protokoll.decoder.decode(Pruefliste.self, from: Data(a.koerper))
            let kand = try #require(liste.eintraege.first { $0.titel.id == t.id }?.kandidaten)
            #expect(kand.count == 2)
            let film = try #require(kand.first { $0.wikidataId == "Q501" }), serie = try #require(kand.first { $0.wikidataId == "Q502" })
            #expect(film.jahr == 2001 && film.quelle == .wikidata && film.bild == "/api/v1/titel/\(t.id)/kandidaten/Q501/bild")
            #expect(film.gruende?.first?.textCode == "kandidat_titel_gleich" && film.gruende?.first?.text == "Titel gleich")
            #expect(serie.jahr == 2010 && serie.bild == nil && serie.gruende?.contains { $0.textCode == "kandidat_ist_serie" } == true)

            let b1 = try await H.curl(u, "/api/v1/titel/\(t.id)/kandidaten/Q501/bild")
            #expect(b1.status == 200 && b1.koerper == png)
            let b2 = try await H.curl(u, "/api/v1/titel/\(t.id)/kandidaten/Q501/bild")
            #expect(b2.status == 200 && netz.adressen.filter { $0.contains("Klein.png") }.count == 1)
            let ohne = try await H.curl(u, "/api/v1/titel/\(t.id)/kandidaten/Q502/bild")
            #expect(ohne.status == 404 && String(decoding: ohne.koerper, as: UTF8.self).contains("kein_poster"))
            let fremd = try await H.curl(u, "/api/v1/titel/\(t.id)/kandidaten/Q999/bild")
            #expect(fremd.status == 404 && String(decoding: fremd.koerper, as: UTF8.self).contains("kandidat_unbekannt"))
            #expect(try await H.curl(u, "/api/v1/titel/\(t.id)/kandidaten/Q501/bild", anmelden: false).status == 401)
        }
    }
}
