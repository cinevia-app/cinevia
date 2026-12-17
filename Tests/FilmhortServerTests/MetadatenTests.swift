import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Antwort von query.wikidata.org auf `Abgleich.metadatenSparql` (Gattaca, gekuerzt, abgerufen
/// 2026-11-09) und ein Satz fuer Matrix mit Ordnungszahlen in der Besetzung.
let metadatenSparqlAntwort = #"""
{"head":{"vars":[]},"results":{"bindings":[{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q125017"},"en":{"xml:lang":"en","type":"literal","value":"Uma Thurman"},"de":{"xml:lang":"de","type":"literal","value":"Uma Thurman"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"besetzung"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"103"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q130232"},"en":{"xml:lang":"en","type":"literal","value":"drama film"},"de":{"xml:lang":"de","type":"literal","value":"Filmdrama"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"genre"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q160432"},"en":{"xml:lang":"en","type":"literal","value":"Jude Law"},"de":{"xml:lang":"de","type":"literal","value":"Jude Law"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"besetzung"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"90"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q167821"},"en":{"xml:lang":"en","type":"literal","value":"Gore Vidal"},"de":{"xml:lang":"de","type":"literal","value":"Gore Vidal"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"besetzung"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"81"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q360737"},"en":{"xml:lang":"en","type":"literal","value":"Andrew Niccol"},"de":{"xml:lang":"de","type":"literal","value":"Andrew Niccol"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"regie"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q484615"},"en":{"xml:lang":"en","type":"literal","value":"Ethan Hawke"},"de":{"xml:lang":"de","type":"literal","value":"Ethan Hawke"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"besetzung"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"81"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q471839"},"en":{"xml:lang":"en","type":"literal","value":"science fiction film"},"de":{"xml:lang":"de","type":"literal","value":"Science-Fiction-Film"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"genre"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q488723"},"en":{"xml:lang":"en","type":"literal","value":"Loren Dean"},"de":{"xml:lang":"de","type":"literal","value":"Loren Dean"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"besetzung"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"20"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q108084492"},"en":{"xml:lang":"en","type":"literal","value":"arthouse science fiction film"},"de":{"xml:lang":"de","type":"literal","value":"Arthaus-Science-Fiction-Film"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"genre"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q361610"},"de":{"xml:lang":"de","type":"literal","value":"Xander Berkeley"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"besetzung"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"35"}},{"wert":{"datatype":"http://www.w3.org/2001/XMLSchema#decimal","type":"literal","value":"101"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"laufzeit"}},{"wert":{"type":"literal","value":"eng"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"sprache"}},{"wert":{"type":"literal","value":"tt0119177"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"imdb"}},{"wert":{"xml:lang":"en","type":"literal","value":"Gattaca"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"originaltitel"},"sprache":{"type":"literal","value":"en"}},{"wert":{"datatype":"http://www.w3.org/2001/XMLSchema#dateTime","type":"literal","value":"1997-01-01T00:00:00Z"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"datum"},"ord":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"9"}},{"wert":{"datatype":"http://www.w3.org/2001/XMLSchema#dateTime","type":"literal","value":"1997-09-07T00:00:00Z"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"datum"},"ord":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"11"}},{"wert":{"datatype":"http://www.w3.org/2001/XMLSchema#dateTime","type":"literal","value":"1997-10-24T00:00:00Z"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"datum"},"ord":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"11"}},{"wert":{"datatype":"http://www.w3.org/2001/XMLSchema#dateTime","type":"literal","value":"1998-07-09T00:00:00Z"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"datum"},"ord":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"11"}},{"wert":{"xml:lang":"de","type":"literal","value":"Film von Andrew Niccol (1997)"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"beschreibung"},"sprache":{"type":"literal","value":"de"}},{"wert":{"xml:lang":"en","type":"literal","value":"1997 science fiction film directed by Andrew Niccol"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"beschreibung"},"sprache":{"type":"literal","value":"en"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q20443008"},"en":{"xml:lang":"en","type":"literal","value":"dystopian film"},"de":{"xml:lang":"de","type":"literal","value":"Dystopiefilm"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"genre"}},{"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q20644796"},"en":{"xml:lang":"en","type":"literal","value":"FSK 12"},"de":{"xml:lang":"de","type":"literal","value":"FSK 12"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"fsk"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"besetzung"},"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q43416"},"de":{"type":"literal","value":"Keanu Reeves"},"ord":{"type":"literal","value":"1"},"links":{"type":"literal","value":"120"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"besetzung"},"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q4016"},"de":{"type":"literal","value":"Laurence Fishburne"},"ord":{"type":"literal","value":"2"},"links":{"type":"literal","value":"130"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"genre"},"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q471839"},"de":{"type":"literal","value":"Science-Fiction-Film"},"en":{"type":"literal","value":"science fiction film"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"fsk"},"wert":{"type":"uri","value":"http://www.wikidata.org/entity/Q20644797"},"de":{"type":"literal","value":"FSK 16"},"en":{"type":"literal","value":"FSK 16"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"datum"},"wert":{"type":"literal","value":"1999-01-01T00:00:00Z"},"ord":{"type":"literal","value":"9"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"datum"},"wert":{"type":"literal","value":"2000-03-31T00:00:00Z"},"ord":{"type":"literal","value":"11"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"laufzeit"},"wert":{"type":"literal","value":"136"}}]}}
"""#

let leereSparqlAntwort = #"{"results":{"bindings":[]}}"#

@Suite("Metadaten je Titel", .timeLimit(.minutes(3)))
struct MetadatenTests {
    @Test func sparqlAuswerten() throws {
        let r = try Abgleich.metadaten(sparql: metadatenSparqlAntwort)
        let g = try #require(r["Q491800"])
        #expect(g.regie == ["Andrew Niccol"])
        #expect(g.laufzeit == 6060 && g.erscheinungsdatum == "1997-09-07" && g.imdbId == "tt0119177")
        #expect(g.originaltitel == "Gattaca" && g.sprache == "eng" && g.fsk == 12)
        #expect(g.beschreibung["de"] == "Film von Andrew Niccol (1997)" && g.beschreibung["en"]?.contains("Andrew Niccol") == true)
        #expect(g.genres.map(\.id).contains("Q471839") && g.genres.first { $0.id == "Q130232" }?.name == ["de": "Filmdrama", "en": "drama film"])
        // ohne Ordnungszahl nach Bekanntheit (Sitelinks), bei Gleichstand nach Name
        #expect(g.besetzung.prefix(4) == ["Uma Thurman", "Jude Law", "Ethan Hawke", "Gore Vidal"])
        #expect(g.besetzung.contains("Xander Berkeley"))   // nur deutsches Label
        let m = try #require(r["Q83495"])
        #expect(m.besetzung == ["Keanu Reeves", "Laurence Fishburne"])   // Ordnungszahl vor Sitelinks
        #expect(m.fsk == 16 && m.laufzeit == 8160 && m.erscheinungsdatum == "1999")   // Tag nicht im fruehesten Jahr
    }

    /// Serie: Hauptfiguren (Rolle P453) vor bekannten Gaesten, eine Ordnungszahl ueber 10 zaehlt nicht.
    @Test func besetzungEinerSerie() throws {
        func z(_ n: String, links: Int, ord: Int? = nil, rolle: Bool = false) -> String {
            #"{"item":{"value":"http://www.wikidata.org/entity/Q2744"},"p":{"value":"besetzung"},"wert":{"value":"http://www.wikidata.org/entity/\#(n.replacingOccurrences(of: " ", with: "_"))"},"de":{"value":"\#(n)"},"links":{"value":"\#(links)"}\#(ord.map { #","ord":{"value":"\#($0)"}"# } ?? "")\#(rolle ? #","rolle":{"value":"http://www.wikidata.org/entity/Q1"}"# : "")}"#
        }
        let json = #"{"results":{"bindings":["# + [z("Jack Black", links: 90, ord: 52), z("David Duchovny", links: 60, rolle: true),
                                                     z("Gillian Anderson", links: 70, rolle: true), z("Lucy Liu", links: 80)].joined(separator: ",") + "]}}"
        #expect(try Abgleich.metadaten(sparql: json)["Q2744"]?.besetzung == ["Gillian Anderson", "David Duchovny", "Jack Black", "Lucy Liu"])
    }

    @Test func fskAusBezeichnung() {
        #expect(Abgleich.fsk("FSK 12") == 12 && Abgleich.fsk("FSK ab 16") == 16 && Abgleich.fsk("FSK 18") == 18)
        #expect(Abgleich.fsk("ohne Altersbeschränkung") == 0 && Abgleich.fsk("FSK 0") == 0)
        #expect(Abgleich.fsk("PG-13") == nil && Abgleich.fsk(nil) == nil)
    }

    @Test func ausgabeJeSprache() throws {
        let g = try #require(try Abgleich.metadaten(sparql: metadatenSparqlAntwort)["Q491800"])
        let de = g.fuer(sprache: "de", geholt: 0), en = g.fuer(sprache: "en", geholt: 0)
        #expect(de.textsprache == "ger" && en.textsprache == "eng" && de.sprache == "eng")
        #expect(de.genres?.contains("Filmdrama") == true && en.genres?.contains("drama film") == true)
        #expect(de.genreIds == en.genreIds && de.abgerufenAm == "1970-01-01T00:00:00Z")
        // fehlt der Text in einer Sprache, kommt er aus der anderen
        var nurEn = g
        nurEn.beschreibung = ["en": "only english"]
        #expect(nurEn.fuer(sprache: "de", geholt: nil).beschreibung == "only english")
    }

    @Test func textspracheWaehlen() {
        #expect(Katalog.textsprache(parameter: "eng", acceptLanguage: nil) == "en")
        #expect(Katalog.textsprache(parameter: "de-DE", acceptLanguage: "en") == "de")
        #expect(Katalog.textsprache(parameter: nil, acceptLanguage: "fr-FR,en;q=0.8,de;q=0.5") == "en")
        #expect(Katalog.textsprache(parameter: nil, acceptLanguage: "fr") == "de")
        #expect(Katalog.textsprache(parameter: nil, acceptLanguage: nil) == "de")
    }

    @Test func etagMitMetadaten() {
        let e = Katalog.etag(3, 2, metadaten: 1700)
        #expect(e == "\"tit-3-v2.m1700\"" && Katalog.ohneMetadatenZusatz(e) == Katalog.etag(3, 2))
        #expect(Katalog.ohneMetadatenZusatz("\"tit-3-v2.m1700-en\"") == "\"tit-3-v2\"")
        #expect(Katalog.ohneMetadatenZusatz(Katalog.etag(3, 2)) == Katalog.etag(3, 2))
        // gemerkt (Konto) haengt .g an, auch nach Metadaten und Sprache
        #expect(Katalog.ohneMetadatenZusatz("\"tit-3-v2.m1700-en.g\"") == "\"tit-3-v2\"")
        #expect(Katalog.ohneMetadatenZusatz("\"tit-3-v2.g\"") == "\"tit-3-v2\"")
    }

    @Test func folgeErbtVonSerie() throws {
        var s = Metadatensatz(quellen: ["wikidata"])
        s.genres = [.init(id: "Q1", name: ["de": "Krimi"])]
        s.imdbId = "tt1"; s.erscheinungsdatum = "1993"; s.fsk = 16; s.beschreibung = ["de": "Serie"]
        let f = try #require(Katalog.folgeAusSerie(eigen: nil, serie: s))
        #expect(f.genres == s.genres && f.fsk == 16 && f.imdbId == nil && f.erscheinungsdatum == nil && f.beschreibung == ["de": "Serie"])
        var e = Metadatensatz(quellen: ["wikidata"]); e.erscheinungsdatum = "1993-09-10"; e.beschreibung = ["de": "Folge"]
        let f2 = try #require(Katalog.folgeAusSerie(eigen: e, serie: s))
        #expect(f2.erscheinungsdatum == "1993-09-10" && f2.beschreibung == ["de": "Folge"] && f2.genres == s.genres)
    }

    @Test func folgeSparql() throws {
        let t = #"{"results":{"bindings":[{"p":{"value":"titel"},"wert":{"value":"Pilot"},"sprache":{"value":"en"}},{"p":{"value":"titel"},"wert":{"value":"Gezeichnet"},"sprache":{"value":"de"}},{"p":{"value":"beschreibung"},"wert":{"value":"Folge von Akte X"},"sprache":{"value":"de"}}]}}"#
        let (titel, beschreibung) = try Abgleich.folge(sparql: t)
        #expect(titel == ["en": "Pilot", "de": "Gezeichnet"] && beschreibung == ["de": "Folge von Akte X"])
        #expect(Abgleich.folgeSparql(serie: "Q2744", staffel: 1, folge: 2).contains(#"pq:P1545 "2""#))
    }

    /// Ganzer Lauf: Abgleich ordnet zu, danach Metadaten (einmal), Suche ueber Besetzung,
    /// Filter, Sortierung, Genres, Detail je Sprache.
    @Test func katalogLaufFilterUndSuche() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/filme"
            try schreibe(q + "/Mad Max Fury Road (2015).mkv", [1, 2, 3])
            try schreibe(q + "/Gattaca (1997).mkv", [4, 5])
            let k = try Katalog(pfad: v + "/k.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [q]))
            // Gattaca bekommt die Q-ID von Hand (wie nach dem Abgleich)
            let gattaca = try #require(try k.titelSuchen(suche: "gattaca", status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
            let n = try #require(Zugang.nummer(gattaca.id, praefix: "tit-"))
            _ = try k.identitaetAendern(n, IdentitaetAenderung(wikidataId: .setzen("Q491800")), wennGleich: nil, von: "test", jetzt: 1)
            let ablage = try Ablage(verzeichnis: v)
            let netz = Netzersatz([("Q491800", .init(status: 200, koerper: Array(metadatenSparqlAntwort.utf8))),
                                   ("query.wikidata.org", .init(status: 200, koerper: Array(leereSparqlAntwort.utf8)))])
            ablage.abrufer = netz.abrufer()
            let a = Abgleich(ablage: ablage, tmdbSchluessel: nil)
            let r = await k.metadatenHolen(a)
            #expect(r.geholt == 1 && r.mitDaten == 1 && r.fehler == nil)
            #expect(await k.metadatenHolen(a).geholt == 0)   // Stand aktuell: nichts zu tun
            // Suche ueber Besetzung und Beschreibung
            #expect(try k.titelSuchen(suche: "thurman", status: [], art: nil, serie: nil, limit: 5, ab: 0, erreichbar: [:]).eintraege.map(\.id) == [gattaca.id])
            #expect(try k.titelSuchen(suche: "niccol", status: [], art: nil, serie: nil, limit: 5, ab: 0, erreichbar: [:]).gesamt == 1)
            // Filter
            func ids(_ f: TitelFilter) throws -> [String] {
                try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, filter: f, limit: 50, ab: 0, erreichbar: [:]).eintraege.map(\.id)
            }
            #expect(try ids(TitelFilter(genre: "Q471839")) == [gattaca.id])
            #expect(try ids(TitelFilter(genre: "filmdrama")) == [gattaca.id])
            // Familien: ID und Name in de oder en
            #expect(try ids(TitelFilter(genre: "drama")) == [gattaca.id] && (try ids(TitelFilter(genre: "Science Fiction"))) == [gattaca.id])
            #expect(try ids(TitelFilter(genre: "horror")).isEmpty && (try ids(TitelFilter(genre: "Komödie"))).isEmpty)
            #expect(try ids(TitelFilter(fsk: 12)) == [gattaca.id] && (try ids(TitelFilter(fsk: 6))).isEmpty)
            #expect(try ids(TitelFilter(jahrVon: 1990, jahrBis: 2000)) == [gattaca.id])
            var nachJahr = TitelFilter(sortierung: .jahr)
            #expect(try ids(nachJahr).first == gattaca.id)
            nachJahr.absteigend = true
            #expect(try ids(nachJahr).last == gattaca.id)
            // Kurzfassung: genres, laufzeit
            let kurz = try #require(try k.titelSuchen(suche: "gattaca", status: [], art: nil, serie: nil, filter: TitelFilter(sprache: "en"),
                                                     limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
            #expect(kurz.laufzeit == 6060 && kurz.genres == ["Drama", "Science Fiction"])
            // Genre-Familien mit Zaehlern, darin die Genres aus Wikidata
            let g = try k.genres(sprache: "de")
            #expect(g.sprache == "ger" && g.eintraege.map(\.id) == ["drama", "science-fiction"])
            #expect(g.eintraege.first == Genre(id: "drama", name: "Drama", anzahl: 1, genres: [Genre(id: "Q130232", name: "Filmdrama", anzahl: 1)]))
            #expect(try k.genres(sprache: "en").eintraege.map(\.name) == ["Drama", "Science Fiction"])
            // Detail je Sprache, ETag aendert sich mit der Sprache
            let (de, e1) = try #require(try k.titel(n, erreichbar: [:], sprache: "de"))
            let (en, e2) = try #require(try k.titel(n, erreichbar: [:], sprache: "en"))
            #expect(de.metadaten?.beschreibung == "Film von Andrew Niccol (1997)" && en.metadaten?.textsprache == "eng" && e1 != e2)
            #expect(de.metadaten?.besetzung?.count == 6 && de.metadaten?.regie == ["Andrew Niccol"])
            #expect(de.metadaten?.familien == [GenreFamilieKurz(id: "drama", name: "Drama"), GenreFamilieKurz(id: "science-fiction", name: "Science-Fiction")])
            #expect(en.metadaten?.familien?.last?.name == "Science Fiction")
            // If-Match mit dem ETag der Detailseite gilt fuer die Identitaet
            let x = try k.identitaetAendern(n, IdentitaetAenderung(jahr: .setzen(1997)), wennGleich: e2, von: "test", jetzt: 2)
            guard case .geaendert = x else { Issue.record("If-Match mit Metadaten-ETag abgelehnt: \(x)"); return }
            // Titel ohne IDs: Metadaten weg
            _ = try k.identitaetAendern(n, IdentitaetAenderung(wikidataId: .loeschen), wennGleich: nil, von: "test", jetzt: 3)
            _ = await k.metadatenHolen(a)
            #expect(try k.titel(n, erreichbar: [:])?.0.metadaten == nil)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILMHORT_NETZ"] == "1"))
    func echtesWikidata() async throws {
        try await mitTempVerzeichnis { v in
            let a = Abgleich(ablage: try Ablage(verzeichnis: v), tmdbSchluessel: nil)
            let m = try await a.wikidataMetadaten(["Q491800", "Q83495"])
            #expect(m["Q491800"]?.regie == ["Andrew Niccol"] && m["Q491800"]?.fsk == 12 && m["Q83495"]?.besetzung.contains("Keanu Reeves") == true)
            let text = try #require(try await a.wikidataText(Abgleich.folgeSparql(serie: "Q2744", staffel: 1, folge: 1)))
            #expect(try Abgleich.folge(sparql: text).titel["de"] == "Gezeichnet")
        }
    }
}
