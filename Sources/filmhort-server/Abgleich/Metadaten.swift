#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// Metadaten je Titel aus dem Abgleich, in beiden Textsprachen (de, en) gespeichert. Wikidata per
/// SPARQL (Genres P136, Regie P57, Besetzung P161, Laufzeit P2047, Erscheinen P577, Originaltitel
/// P1476, IMDb P345, FSK P1981, Originalsprache P364/P219, Beschreibungen), TMDB nur mit Schluessel
/// (Handlung, Bewertung, Folgentitel und -beschreibung).
struct Metadatensatz: Codable, Sendable, Equatable {
    struct Genre: Codable, Sendable, Equatable {
        var id: String
        /// "de", "en"
        var name: [String: String]
    }

    var beschreibung: [String: String] = [:]
    var inhalt: [String: String] = [:]
    var genres: [Genre] = []
    var laufzeit: Double?
    var erscheinungsdatum: String?
    var regie: [String] = []
    var besetzung: [String] = []
    var originaltitel: String?
    var imdbId: String?
    var fsk: Int?
    var bewertung: Double?
    /// ISO 639-2/B
    var sprache: String?
    var folgentitel: [String: String] = [:]
    var folgenbeschreibung: [String: String] = [:]
    var quellen: [String] = []

    static let textsprachen = ["de", "en"]

    init(quellen: [String] = []) { self.quellen = quellen }

    /// Fehlende Felder sind leer (gespeichert wird `{}` fuer "nichts gefunden"; neue Felder spaeter).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        beschreibung = try c.decodeIfPresent([String: String].self, forKey: .beschreibung) ?? [:]
        inhalt = try c.decodeIfPresent([String: String].self, forKey: .inhalt) ?? [:]
        genres = try c.decodeIfPresent([Genre].self, forKey: .genres) ?? []
        laufzeit = try c.decodeIfPresent(Double.self, forKey: .laufzeit)
        erscheinungsdatum = try c.decodeIfPresent(String.self, forKey: .erscheinungsdatum)
        regie = try c.decodeIfPresent([String].self, forKey: .regie) ?? []
        besetzung = try c.decodeIfPresent([String].self, forKey: .besetzung) ?? []
        originaltitel = try c.decodeIfPresent(String.self, forKey: .originaltitel)
        imdbId = try c.decodeIfPresent(String.self, forKey: .imdbId)
        fsk = try c.decodeIfPresent(Int.self, forKey: .fsk)
        bewertung = try c.decodeIfPresent(Double.self, forKey: .bewertung)
        sprache = try c.decodeIfPresent(String.self, forKey: .sprache)
        folgentitel = try c.decodeIfPresent([String: String].self, forKey: .folgentitel) ?? [:]
        folgenbeschreibung = try c.decodeIfPresent([String: String].self, forKey: .folgenbeschreibung) ?? [:]
        quellen = try c.decodeIfPresent([String].self, forKey: .quellen) ?? []
    }

    /// Text in `sprache`, sonst in der anderen Textsprache.
    static func text(_ t: [String: String], _ sprache: String) -> String? {
        t[sprache] ?? textsprachen.lazy.compactMap { t[$0] }.first
    }

    /// Fuer die Antwort in einer Sprache.
    func fuer(sprache: String, geholt: Int64?) -> Titel.Metadaten {
        let s = Self.textsprachen.contains(sprache) ? sprache : "de"
        func liste<T>(_ a: [T]) -> [T]? { a.isEmpty ? nil : a }
        var m = Titel.Metadaten(
            regie: liste(regie), genres: liste(genres.compactMap { Self.text($0.name, s) }), inhalt: Self.text(inhalt, s),
            sprache: sprache_, textsprache: Sprachcode.normalisiere(s), beschreibung: Self.text(beschreibung, s),
            genreIds: liste(genres.map(\.id)), laufzeit: laufzeit, erscheinungsdatum: erscheinungsdatum,
            besetzung: liste(besetzung), originaltitel: originaltitel, imdbId: imdbId, fsk: fsk, bewertung: bewertung,
            folgentitel: Self.text(folgentitel, s), folgenbeschreibung: Self.text(folgenbeschreibung, s),
            quellen: liste(quellen), abgerufenAm: geholt.map(Zeitformat.iso))
        m.familien = liste(familien.familien.compactMap { GenreFamilien.familie($0).map { GenreFamilieKurz(id: $0.id, name: $0.name(s)) } })
        return m
    }

    /// Genre-Familien und Genres ohne Familie (IDs), siehe `GenreFamilien`.
    var familien: (familien: [String], sonstige: [String]) {
        var speicher: [String: [String]] = [:]
        return Self.familien(genres, speicher: &speicher)
    }

    static func familien(_ genres: [Genre], speicher: inout [String: [String]]) -> (familien: [String], sonstige: [String]) {
        GenreFamilien.ordne(genres.map { g in (g.id, textsprachen.compactMap { g.name[$0] }) }, speicher: &speicher)
    }

    private var sprache_: String? { sprache }

    /// Woerter fuer die Suche: Beschreibungen, Handlung, Besetzung, Regie (alle Sprachen).
    var suchtexte: [String] {
        Array(beschreibung.values) + Array(inhalt.values) + besetzung + regie + Array(folgentitel.values)
    }

    var leer: Bool { self == Metadatensatz() }
}

extension Abgleich {
    /// Was je Titel zu holen ist.
    struct MetadatenAnfrage: Sendable, Equatable {
        var wikidataId: String?
        var tmdbId: Int?
        var serie: Bool
        /// Bei Folgen: Serie (Wikidata, TMDB), Staffel, Folge.
        var serieWikidata: String?
        var serieTmdb: Int?
        var staffel: Int?
        var folge: Int?
    }

    static func metadatenAnfrage(_ i: Identitaet, art: TitelArt) -> MetadatenAnfrage? {
        if art == .folge || i.serie != nil {
            guard let s = i.serie, s.wikidataId != nil || s.tmdbId != nil else { return nil }
            return MetadatenAnfrage(wikidataId: i.wikidataId, tmdbId: nil, serie: true, serieWikidata: s.wikidataId,
                                    serieTmdb: s.tmdbId, staffel: s.staffel, folge: s.folge)
        }
        guard i.wikidataId != nil || i.tmdbId != nil else { return nil }
        return MetadatenAnfrage(wikidataId: i.wikidataId, tmdbId: i.tmdbId, serie: false)
    }

    static func gueltigeQ(_ q: String?) -> String? {
        guard let q, q.first == "Q", q.count > 1, q.dropFirst().allSatisfy(\.isNumber) else { return nil }
        return q
    }

    // MARK: Wikidata

    /// Eine Abfrage fuer viele Objekte (VALUES), Zeilen je Eigenschaft (`?p`). Labels nur fuer
    /// IRIs (sonst laeuft die Abfrage ueber Literale in das Zeitlimit).
    static func metadatenSparql(_ objekte: [String]) -> String {
        """
        SELECT ?item ?p ?wert ?de ?en ?sprache ?ord ?links ?rolle WHERE {
          VALUES ?item { \(objekte.map { "wd:" + $0 }.joined(separator: " ")) }
          {
            { ?item wdt:P136 ?wert . BIND("genre" AS ?p) }
            UNION { ?item wdt:P57 ?wert . BIND("regie" AS ?p) }
            UNION { ?item p:P161 ?st . ?st ps:P161 ?wert . OPTIONAL { ?st pq:P1545 ?ord } OPTIONAL { ?st pq:P453 ?rolle } OPTIONAL { ?wert wikibase:sitelinks ?links } BIND("besetzung" AS ?p) }
            UNION { ?item p:P2047/psv:P2047 [ wikibase:quantityAmount ?wert; wikibase:quantityUnit wd:Q7727 ] . BIND("laufzeit" AS ?p) }
            UNION { ?item p:P577/psv:P577 [ wikibase:timeValue ?wert; wikibase:timePrecision ?ord ] . BIND("datum" AS ?p) }
            UNION { ?item wdt:P1476 ?wert . BIND("originaltitel" AS ?p) BIND(LANG(?wert) AS ?sprache) }
            UNION { ?item wdt:P345 ?wert . BIND("imdb" AS ?p) }
            UNION { ?item wdt:P1981 ?wert . BIND("fsk" AS ?p) }
            UNION { ?item wdt:P364 ?w . ?w wdt:P219 ?wert . BIND("sprache" AS ?p) }
            UNION { ?item schema:description ?wert . FILTER(LANG(?wert) = "de" || LANG(?wert) = "en") BIND(LANG(?wert) AS ?sprache) BIND("beschreibung" AS ?p) }
          }
          OPTIONAL { FILTER(isIRI(?wert)) ?wert rdfs:label ?de FILTER(LANG(?de) = "de") }
          OPTIONAL { FILTER(isIRI(?wert)) ?wert rdfs:label ?en FILTER(LANG(?en) = "en") }
        }
        """
    }

    /// Folge einer Serie nach dem Muster von WikiProject Television: die Staffel gehoert zur Serie
    /// (P179 mit Ordnungszahl P1545), die Folge zur Staffel (P4908 mit P1545).
    static func folgeSparql(serie: String, staffel: Int, folge: Int) -> String {
        """
        SELECT ?folge ?p ?wert ?sprache WHERE {
          ?staffel p:P179 [ ps:P179 wd:\(serie); pq:P1545 "\(staffel)" ] .
          ?folge p:P4908 [ ps:P4908 ?staffel; pq:P1545 "\(folge)" ] .
          { ?folge rdfs:label ?wert . BIND("titel" AS ?p) }
          UNION { ?folge schema:description ?wert . BIND("beschreibung" AS ?p) }
          FILTER(LANG(?wert) = "de" || LANG(?wert) = "en")
          BIND(LANG(?wert) AS ?sprache)
        } LIMIT 20
        """
    }

    /// FSK aus der Bezeichnung des Objekts ("FSK 12", "FSK ab 16", "ohne Altersbeschraenkung").
    static func fsk(_ name: String?) -> Int? {
        guard let name else { return nil }
        let n = name.lowercased()
        if n.contains("ohne") || n.contains("no age") { return 0 }
        let ziffern = n.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return ziffern.first { [0, 6, 12, 16, 18].contains($0) }
    }

    static func letzteKennung(_ iri: String) -> String { iri.split(separator: "/").last.map(String.init) ?? iri }

    /// Zeilen der Abfrage je Objekt zusammenfassen. Besetzung, hoechstens 10: Ordnungszahl bis 10
    /// zuerst, dann mit Rolle als Objekt (P453, bei Serien die Hauptfiguren; Gaeste haben meist nur
    /// einen Rollennamen P4633), dann der Rest; innerhalb nach Bekanntheit (Sitelinks). Datum: das frueheste taggenaue, sonst das frueheste Jahr.
    static func metadaten(sparql json: String) throws -> [String: Metadatensatz] {
        let a = try JSONDecoder().decode(SparqlAntwort.self, from: Data(json.utf8))
        var r: [String: Metadatensatz] = [:]
        var besetzung: [String: [(name: String, stufe: Int, ord: Int, links: Int, iri: String)]] = [:]
        var daten: [String: (tag: String?, jahr: String?)] = [:]
        var regie: [String: [String: String]] = [:]
        // Titel (P1476) je Sprache: Wikidata fuehrt ihn oft in vielen Sprachen (Q42051: acht), gewaehlt wird nach P364
        var titel: [String: [(wert: String, sprache: String?)]] = [:]
        for b in a.results.bindings {
            guard let item = b["item"]?.value, let p = b["p"]?.value, let wert = b["wert"]?.value else { continue }
            let q = letzteKennung(item)
            var m = r[q] ?? Metadatensatz(quellen: ["wikidata"])
            let name = b["de"]?.value ?? b["en"]?.value
            switch p {
            case "genre":
                let id = letzteKennung(wert)
                var namen: [String: String] = [:]
                if let d = b["de"]?.value { namen["de"] = d }
                if let e = b["en"]?.value { namen["en"] = e }
                if !namen.isEmpty, !m.genres.contains(where: { $0.id == id }) { m.genres.append(.init(id: id, name: namen)) }
            case "regie":
                if let name { regie[q, default: [:]][wert] = name }
            case "besetzung":
                if let name, !(besetzung[q] ?? []).contains(where: { $0.iri == wert }) {
                    let ord = b["ord"].flatMap { Int($0.value) }.flatMap { $0 <= 10 ? $0 : nil }
                    besetzung[q, default: []].append((name, ord != nil ? 0 : b["rolle"] != nil ? 1 : 2, ord ?? .max,
                                                      b["links"].flatMap { Int($0.value) } ?? 0, wert))
                }
            case "laufzeit":
                if m.laufzeit == nil, let min = Double(wert), min > 0 { m.laufzeit = min * 60 }
            case "datum":
                // "1997-09-07T00:00:00Z", Genauigkeit 11 = Tag, 9 = Jahr
                let genau = b["ord"].flatMap { Int($0.value) } ?? 9
                let tag = String(wert.prefix(10)), jahr = String(wert.prefix(4))
                guard wert.count >= 10, jahr.allSatisfy(\.isNumber) else { break }
                var d = daten[q] ?? (nil, nil)
                if genau >= 11 { d.tag = min(d.tag ?? tag, tag) }
                d.jahr = min(d.jahr ?? jahr, jahr)
                daten[q] = d
            case "originaltitel":
                titel[q, default: []].append((wert, b["sprache"]?.value))
            case "imdb":
                if m.imdbId == nil, wert.hasPrefix("tt") { m.imdbId = wert }
            case "fsk":
                if let f = fsk(b["de"]?.value ?? b["en"]?.value) { m.fsk = max(m.fsk ?? f, f) }
            case "sprache":
                if m.sprache == nil, wert.count == 3 { m.sprache = Sprachcode.normalisiere(wert) }
            case "beschreibung":
                if let s = b["sprache"]?.value, Metadatensatz.textsprachen.contains(s) { m.beschreibung[s] = wert }
            default: break
            }
            r[q] = m
        }
        for (q, t) in titel {
            let sprache = r[q]?.sprache
            r[q]?.originaltitel = originaltitel(t, sprache: sprache)
        }
        for (q, b) in besetzung {
            r[q]?.besetzung = b.sorted { ($0.stufe, $0.ord, -$0.links, $0.name) < ($1.stufe, $1.ord, -$1.links, $1.name) }.prefix(10).map(\.name)
        }
        for (q, d) in daten {
            // Ein taggenaues Datum zaehlt, wenn es im fruehesten Jahr liegt (sonst nur das Jahr)
            if let t = d.tag, let j = d.jahr, t.hasPrefix(j) { r[q]?.erscheinungsdatum = t } else { r[q]?.erscheinungsdatum = d.jahr }
        }
        for (q, n) in regie { r[q]?.regie = n.values.sorted() }
        for q in r.keys { r[q]?.genres.sort { (Metadatensatz.text($0.name, "de") ?? $0.id) < (Metadatensatz.text($1.name, "de") ?? $1.id) } }
        return r
    }

    /// Originaltitel aus den Werten von P1476 (Server-Sitzung 56): der in der Originalsprache (P364), sonst der einzige
    /// (auch derselbe Text in mehreren Sprachen); bei mehreren verschiedenen ohne passende Sprache keiner. Bis dahin galt
    /// der erste, den Wikidata lieferte (tit-222 am Pi: der koreanische, in den Metadaten der franzoesische).
    static func originaltitel(_ werte: [(wert: String, sprache: String?)], sprache: String?) -> String? {
        if let s = sprache, let w = werte.first(where: { $0.sprache.map { Sprachcode.gleich($0, s) } ?? false }) { return w.wert }
        let texte = Set(werte.map(\.wert))
        return texte.count == 1 ? texte.first : nil
    }

    /// Titel und Beschreibung einer Folge (de, en).
    static func folge(sparql json: String) throws -> (titel: [String: String], beschreibung: [String: String]) {
        let a = try JSONDecoder().decode(SparqlAntwort.self, from: Data(json.utf8))
        var t: [String: String] = [:], d: [String: String] = [:]
        for b in a.results.bindings {
            guard let p = b["p"]?.value, let w = b["wert"]?.value, let s = b["sprache"]?.value else { continue }
            if p == "titel" { t[s] = t[s] ?? w } else { d[s] = d[s] ?? w }
        }
        return (t, d)
    }

    func wikidataText(_ sparql: String) async throws -> String? {
        let url = "https://query.wikidata.org/sparql?format=json&query=" + Abruf.kodiert(sparql)
        let (status, text, anfang) = try await ablage.text(url, kopf: [("Accept", "application/sparql-results+json")], zeitlimit: 65,
                                                           gueltig: Self.istJSON)
        guard status == 200 else {
            if status == 400 || status == 404 { return nil }
            throw Fehler.dienst("Wikidata", status, anfang)
        }
        return text
    }

    /// Metadaten fuer viele Objekte auf einmal (je Abfrage hoechstens `gruppe`).
    /// Pi, Sitzung 10: 25 Objekte ergaben bis 1 MB (Serien mit 200 Darstellern); 8 halten eine Antwort
    /// meist unter 300 KB.
    func wikidataMetadaten(_ objekte: [String], gruppe: Int = 8) async throws -> [String: Metadatensatz] {
        var r: [String: Metadatensatz] = [:]
        let gueltig = Array(Set(objekte.compactMap(Self.gueltigeQ))).sorted()
        var i = 0
        while i < gueltig.count {
            let teil = Array(gueltig[i..<min(i + gruppe, gueltig.count)])
            if let text = try await wikidataText(Self.metadatenSparql(teil)) {
                r.merge(try Self.metadaten(sparql: text)) { $1 }
            }
            i += gruppe
        }
        return r
    }

    // MARK: TMDB

    struct TMDBDetails: Decodable {
        var overview: String?
        var vote_average: Double?
        var vote_count: Int?
        var name: String?
        var imdb_id: String?
        /// `append_to_response=credits` (Server-Sitzung 73): Besetzung nach `order`, Regie aus der Crew.
        struct Person: Decodable { var name: String?; var order: Int?; var job: String? }
        struct Credits: Decodable { var cast: [Person]?; var crew: [Person]?; var guest_stars: [Person]? }
        var credits: Credits?
        var guest_stars: [Person]?
        var crew: [Person]?
    }

    /// Regie und hoechstens 10 Darsteller aus den TMDB-Credits (bei Folgen auch die Gaeste und die Crew der Folge).
    static func tmdbPersonen(_ d: TMDBDetails) -> (regie: [String], besetzung: [String]) {
        func namen(_ l: [TMDBDetails.Person]) -> [String] {
            var r: [String] = []
            for p in l { if let n = p.name?.ohneRand(" "), !n.isEmpty, !r.contains(n) { r.append(n) } }
            return r
        }
        let crew = (d.credits?.crew ?? []) + (d.crew ?? [])
        let cast = (d.credits?.cast ?? []).sorted { ($0.order ?? .max) < ($1.order ?? .max) }
            + (d.credits?.guest_stars ?? []) + (d.guest_stars ?? [])
        return (namen(crew.filter { $0.job == "Director" }), Array(namen(cast).prefix(10)))
    }

    /// Handlung und Bewertung eines Films oder einer Folge in de und en; nil ohne Schluessel.
    func tmdbMetadaten(_ a: MetadatenAnfrage) async throws -> Metadatensatz? {
        guard tmdbSchluessel != nil else { return nil }
        let pfad: String
        if a.serie {
            guard let s = a.serieTmdb, let st = a.staffel, let f = a.folge else { return nil }
            pfad = "/tv/\(s)/season/\(st)/episode/\(f)"
        } else {
            guard let t = a.tmdbId else { return nil }
            pfad = "/movie/\(t)"
        }
        var m = Metadatensatz()
        for (kurz, lang) in [("de", "de-DE"), ("en", "en-US")] {
            // die Credits einmal, mit dem deutschen Abruf (Server-Sitzung 73)
            let abfrage = kurz == "de" ? [("language", lang), ("append_to_response", "credits")] : [("language", lang)]
            guard let text = try await tmdb(pfad, abfrage) else { continue }
            let d = try JSONDecoder().decode(TMDBDetails.self, from: Data(text.utf8))
            if kurz == "de" { (m.regie, m.besetzung) = Self.tmdbPersonen(d) }
            if let o = d.overview?.ohneRand(" "), !o.isEmpty { if a.serie { m.folgenbeschreibung[kurz] = o } else { m.inhalt[kurz] = o } }
            if a.serie, let n = d.name?.ohneRand(" "), !n.isEmpty { m.folgentitel[kurz] = n }
            if let v = d.vote_average, (d.vote_count ?? 0) > 0, v > 0 { m.bewertung = (v * 10).rounded() / 10 }
            if m.imdbId == nil, let i = d.imdb_id, i.hasPrefix("tt") { m.imdbId = i }
        }
        if m.leer { return nil }
        m.quellen = ["tmdb"]
        return m
    }

    /// TMDB ergaenzt Wikidata: Handlung, Bewertung, Folgentexte; Wikidata geht bei allem anderen vor.
    static func vereinen(_ w: Metadatensatz?, _ t: Metadatensatz?) -> Metadatensatz? {
        guard var m = w ?? t else { return nil }
        if let w, let t {
            m.inhalt = t.inhalt
            m.bewertung = t.bewertung
            m.folgentitel.merge(t.folgentitel) { a, _ in a }
            m.folgenbeschreibung.merge(t.folgenbeschreibung) { a, _ in a }
            m.imdbId = w.imdbId ?? t.imdbId
            // Regie und Besetzung aus Wikidata (P57, P161), ohne sie aus den TMDB-Credits (Server-Sitzung 73)
            if m.regie.isEmpty { m.regie = t.regie }
            if m.besetzung.isEmpty { m.besetzung = t.besetzung }
            m.quellen = ["wikidata", "tmdb"]
        }
        return m
    }
}
