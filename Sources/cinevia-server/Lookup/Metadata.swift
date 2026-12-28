#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// Metadata per title from the lookup, stored in both text languages (de, en). Wikidata via
/// SPARQL (genres P136, director P57, cast P161, runtime P2047, release P577, original title
/// P1476, IMDb P345, FSK P1981, original language P364/P219, descriptions), TMDB only with a key
/// (plot, rating, episode title and description).
struct MetadataRecord: Codable, Sendable, Equatable {
    struct Genre: Codable, Sendable, Equatable {
        var id: String
        /// "de", "en"
        var name: [String: String]
    }

    var description: [String: String] = [:]
    var content: [String: String] = [:]
    var genres: [Genre] = []
    var runtime: Double?
    var releaseDate: String?
    var director: [String] = []
    var cast: [String] = []
    var originalTitle: String?
    /// Name of the movie or series per language (`textLanguages`), for the search: the title in the identity is only one of them.
    var names: [String: String] = [:]
    var imdbId: String?
    var fsk: Int?
    var rating: Double?
    /// ISO 639-2/B
    var language: String?
    var episodeTitle: [String: String] = [:]
    var episodeDescription: [String: String] = [:]
    var sources: [String] = []

    static let textLanguages = ["de", "en"]

    init(sources: [String] = []) { self.sources = sources }

    /// Missing fields are empty (`{}` is stored for "nothing found"; new fields later).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        description = try c.decodeIfPresent([String: String].self, forKey: .description) ?? [:]
        content = try c.decodeIfPresent([String: String].self, forKey: .content) ?? [:]
        genres = try c.decodeIfPresent([Genre].self, forKey: .genres) ?? []
        runtime = try c.decodeIfPresent(Double.self, forKey: .runtime)
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate)
        director = try c.decodeIfPresent([String].self, forKey: .director) ?? []
        cast = try c.decodeIfPresent([String].self, forKey: .cast) ?? []
        originalTitle = try c.decodeIfPresent(String.self, forKey: .originalTitle)
        names = try c.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        imdbId = try c.decodeIfPresent(String.self, forKey: .imdbId)
        fsk = try c.decodeIfPresent(Int.self, forKey: .fsk)
        rating = try c.decodeIfPresent(Double.self, forKey: .rating)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        episodeTitle = try c.decodeIfPresent([String: String].self, forKey: .episodeTitle) ?? [:]
        episodeDescription = try c.decodeIfPresent([String: String].self, forKey: .episodeDescription) ?? [:]
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
    }

    /// Text in `language`, otherwise in the other text language.
    static func text(_ t: [String: String], _ language: String) -> String? {
        t[language] ?? textLanguages.lazy.compactMap { t[$0] }.first
    }

    /// For the response in one language.
    func forValue(language: String, fetched: Int64?) -> Title.Metadata {
        let s = Self.textLanguages.contains(language) ? language : "de"
        func list<T>(_ a: [T]) -> [T]? { a.isEmpty ? nil : a }
        var m = Title.Metadata(
            director: list(director), genres: list(genres.compactMap { Self.text($0.name, s) }), content: Self.text(content, s),
            language: language_, textLanguage: LanguageCode.normalize(s), description: Self.text(description, s),
            genreIds: list(genres.map(\.id)), runtime: runtime, releaseDate: releaseDate,
            cast: list(cast), originalTitle: originalTitle, imdbId: imdbId, fsk: fsk, rating: rating,
            episodeTitle: Self.text(episodeTitle, s), episodeDescription: Self.text(episodeDescription, s),
            sources: list(sources), fetchedAt: fetched.map(TimeFormat.iso))
        m.families = list(families.families.compactMap { GenreFamilies.family($0).map { GenreFamilyShort(id: $0.id, name: $0.name(s)) } })
        return m
    }

    /// Genre families and genres without a family (IDs), see `GenreFamilies`.
    var families: (families: [String], other: [String]) {
        var memory: [String: [String]] = [:]
        return Self.families(genres, memory: &memory)
    }

    static func families(_ genres: [Genre], memory: inout [String: [String]]) -> (families: [String], other: [String]) {
        GenreFamilies.sort(genres.map { g in (g.id, textLanguages.compactMap { g.name[$0] }) }, memory: &memory)
    }

    private var language_: String? { language }

    /// Words for search: descriptions, plot, cast, director (all languages).
    var searchTexts: [String] {
        Array(description.values) + Array(content.values) + cast + director + Array(episodeTitle.values)
    }

    var empty: Bool { self == MetadataRecord() }
}

extension Lookup {
    /// What to fetch per title.
    struct MetadataRequest: Sendable, Equatable {
        var wikidataId: String?
        var tmdbId: Int?
        var series: Bool
        /// For episodes: series (Wikidata, TMDB), season, episode.
        var seriesWikidata: String?
        var seriesTmdb: Int?
        var season: Int?
        var episode: Int?
    }

    static func metadataRequest(_ i: Identity, kind: TitleKind) -> MetadataRequest? {
        if kind == .episode || i.series != nil {
            guard let s = i.series, s.wikidataId != nil || s.tmdbId != nil else { return nil }
            return MetadataRequest(wikidataId: i.wikidataId, tmdbId: nil, series: true, seriesWikidata: s.wikidataId,
                                    seriesTmdb: s.tmdbId, season: s.season, episode: s.episode)
        }
        guard i.wikidataId != nil || i.tmdbId != nil else { return nil }
        return MetadataRequest(wikidataId: i.wikidataId, tmdbId: i.tmdbId, series: false)
    }

    static func validQ(_ q: String?) -> String? {
        guard let q, q.first == "Q", q.count > 1, q.dropFirst().allSatisfy(\.isNumber) else { return nil }
        return q
    }

    // MARK: Wikidata

    /// One query for many objects (VALUES), rows per property (`?p`). Labels only for
    /// IRIs (otherwise the query over literals runs into the timeout).
    static func metadataSparql(_ objects: [String]) -> String {
        """
        SELECT ?item ?p ?value ?de ?en ?language ?ord ?links ?role WHERE {
          VALUES ?item { \(objects.map { "wd:" + $0 }.joined(separator: " ")) }
          {
            { ?item wdt:P136 ?value . BIND("genre" AS ?p) }
            UNION { ?item wdt:P57 ?value . BIND("director" AS ?p) }
            UNION { ?item p:P161 ?st . ?st ps:P161 ?value . OPTIONAL { ?st pq:P1545 ?ord } OPTIONAL { ?st pq:P453 ?role } OPTIONAL { ?value wikibase:sitelinks ?links } BIND("cast" AS ?p) }
            UNION { ?item p:P2047/psv:P2047 [ wikibase:quantityAmount ?value; wikibase:quantityUnit wd:Q7727 ] . BIND("runtime" AS ?p) }
            UNION { ?item p:P577/psv:P577 [ wikibase:timeValue ?value; wikibase:timePrecision ?ord ] . BIND("date" AS ?p) }
            UNION { ?item wdt:P1476 ?value . BIND("original_title" AS ?p) BIND(LANG(?value) AS ?language) }
            UNION { ?item wdt:P345 ?value . BIND("imdb" AS ?p) }
            UNION { ?item wdt:P1981 ?value . BIND("fsk" AS ?p) }
            UNION { ?item wdt:P364 ?w . ?w wdt:P219 ?value . BIND("language" AS ?p) }
            UNION { ?item schema:description ?value . FILTER(LANG(?value) = "de" || LANG(?value) = "en") BIND(LANG(?value) AS ?language) BIND("description" AS ?p) }
            UNION { ?item rdfs:label ?value . FILTER(LANG(?value) = "de" || LANG(?value) = "en") BIND(LANG(?value) AS ?language) BIND("name" AS ?p) }
          }
          OPTIONAL { FILTER(isIRI(?value)) ?value rdfs:label ?de FILTER(LANG(?de) = "de") }
          OPTIONAL { FILTER(isIRI(?value)) ?value rdfs:label ?en FILTER(LANG(?en) = "en") }
        }
        """
    }

    /// Episode of a series following the WikiProject Television pattern: the season belongs to the series
    /// (P179 with ordinal P1545), the episode to the season (P4908 with P1545).
    static func episodeSparql(series: String, season: Int, episode: Int) -> String {
        """
        SELECT ?episode ?p ?value ?language WHERE {
          ?season p:P179 [ ps:P179 wd:\(series); pq:P1545 "\(season)" ] .
          ?episode p:P4908 [ ps:P4908 ?season; pq:P1545 "\(episode)" ] .
          { ?episode rdfs:label ?value . BIND("title" AS ?p) }
          UNION { ?episode schema:description ?value . BIND("description" AS ?p) }
          FILTER(LANG(?value) = "de" || LANG(?value) = "en")
          BIND(LANG(?value) AS ?language)
        } LIMIT 20
        """
    }

    /// FSK from the object's label ("FSK 12", "FSK ab 16", "ohne Altersbeschraenkung").   // language-check: german-data
    static func fsk(_ name: String?) -> Int? {
        guard let name else { return nil }
        let n = name.lowercased()
        if n.contains("ohne") || n.contains("no age") { return 0 }   // German Wikidata label "ohne Altersbeschraenkung"   // language-check: german-data
        let digits = n.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return digits.first { [0, 6, 12, 16, 18].contains($0) }
    }

    static func lastId(_ iri: String) -> String { iri.split(separator: "/").last.map(String.init) ?? iri }

    /// Merges the query rows per object. Cast, at most 10: ordinal up to 10
    /// first, then with a role as object (P453, for series the main characters; guests usually only have
    /// a role name P4633), then the rest; within each by prominence (sitelinks). Date: the earliest day-precise one, otherwise the earliest year.
    static func metadata(sparql json: String) throws -> [String: MetadataRecord] {
        let a = try JSONDecoder().decode(SparqlResponse.self, from: Data(json.utf8))
        var r: [String: MetadataRecord] = [:]
        var cast: [String: [(name: String, level: Int, ord: Int, links: Int, iri: String)]] = [:]
        var data: [String: (day: String?, year: String?)] = [:]
        var director: [String: [String: String]] = [:]
        // title (P1476) per language: Wikidata often lists it in many languages (Q42051: eight); chosen by P364
        var title: [String: [(value: String, language: String?)]] = [:]
        for b in a.results.bindings {
            guard let item = b["item"]?.value, let p = b["p"]?.value, let value = b["value"]?.value else { continue }
            let q = lastId(item)
            var m = r[q] ?? MetadataRecord(sources: ["wikidata"])
            let name = b["de"]?.value ?? b["en"]?.value
            switch p {
            case "genre":
                let id = lastId(value)
                var names: [String: String] = [:]
                if let d = b["de"]?.value { names["de"] = d }
                if let e = b["en"]?.value { names["en"] = e }
                if !names.isEmpty, !m.genres.contains(where: { $0.id == id }) { m.genres.append(.init(id: id, name: names)) }
            case "director":
                if let name { director[q, default: [:]][value] = name }
            case "cast":
                if let name, !(cast[q] ?? []).contains(where: { $0.iri == value }) {
                    let ord = b["ord"].flatMap { Int($0.value) }.flatMap { $0 <= 10 ? $0 : nil }
                    cast[q, default: []].append((name, ord != nil ? 0 : b["role"] != nil ? 1 : 2, ord ?? .max,
                                                      b["links"].flatMap { Int($0.value) } ?? 0, value))
                }
            case "runtime":
                if m.runtime == nil, let min = Double(value), min > 0 { m.runtime = min * 60 }
            case "date":
                // "1997-09-07T00:00:00Z", precision 11 = day, 9 = year
                let exact = b["ord"].flatMap { Int($0.value) } ?? 9
                let day = String(value.prefix(10)), year = String(value.prefix(4))
                guard value.count >= 10, year.allSatisfy(\.isNumber) else { break }
                var d = data[q] ?? (nil, nil)
                if exact >= 11 { d.day = min(d.day ?? day, day) }
                d.year = min(d.year ?? year, year)
                data[q] = d
            case "original_title":
                title[q, default: []].append((value, b["language"]?.value))
            case "imdb":
                if m.imdbId == nil, value.hasPrefix("tt") { m.imdbId = value }
            case "fsk":
                if let f = fsk(b["de"]?.value ?? b["en"]?.value) { m.fsk = max(m.fsk ?? f, f) }
            case "language":
                if m.language == nil, value.count == 3 { m.language = LanguageCode.normalize(value) }
            case "description":
                if let s = b["language"]?.value, MetadataRecord.textLanguages.contains(s) { m.description[s] = value }
            case "name":
                if let s = b["language"]?.value, MetadataRecord.textLanguages.contains(s) { m.names[s] = value }
            default: break
            }
            r[q] = m
        }
        for (q, t) in title {
            let language = r[q]?.language
            r[q]?.originalTitle = originalTitle(t, language: language)
        }
        for (q, b) in cast {
            r[q]?.cast = b.sorted { ($0.level, $0.ord, -$0.links, $0.name) < ($1.level, $1.ord, -$1.links, $1.name) }.prefix(10).map(\.name)
        }
        for (q, d) in data {
            // a day-precise date counts if it falls in the earliest year (otherwise only the year)
            if let t = d.day, let j = d.year, t.hasPrefix(j) { r[q]?.releaseDate = t } else { r[q]?.releaseDate = d.year }
        }
        for (q, n) in director { r[q]?.director = n.values.sorted() }
        for q in r.keys { r[q]?.genres.sort { (MetadataRecord.text($0.name, "de") ?? $0.id) < (MetadataRecord.text($1.name, "de") ?? $1.id) } }
        return r
    }

    /// Original title from the values of P1476 (server session 56): the one in the original language (P364), otherwise the only one
    /// (also the same text in several languages); with several different ones and no matching language, none. Until then
    /// the first one Wikidata returned was used (tit-222 on the Pi: the Korean one, the French one in the metadata).
    static func originalTitle(_ values: [(value: String, language: String?)], language: String?) -> String? {
        if let s = language, let w = values.first(where: { $0.language.map { LanguageCode.equal($0, s) } ?? false }) { return w.value }
        let texts = Set(values.map(\.value))
        return texts.count == 1 ? texts.first : nil
    }

    /// Title and description of an episode (de, en).
    static func episode(sparql json: String) throws -> (title: [String: String], description: [String: String]) {
        let a = try JSONDecoder().decode(SparqlResponse.self, from: Data(json.utf8))
        var t: [String: String] = [:], d: [String: String] = [:]
        for b in a.results.bindings {
            guard let p = b["p"]?.value, let w = b["value"]?.value, let s = b["language"]?.value else { continue }
            if p == "title" { t[s] = t[s] ?? w } else { d[s] = d[s] ?? w }
        }
        return (t, d)
    }

    func wikidataText(_ sparql: String) async throws -> String? {
        let url = "https://query.wikidata.org/sparql?format=json&query=" + Fetch.encoded(sparql)
        let (status, text, start) = try await store.text(url, header: [("Accept", "application/sparql-results+json")], timeout: 65,
                                                           valid: Self.isJSON)
        guard status == 200 else {
            if status == 400 || status == 404 { return nil }
            throw Problem.service("Wikidata", status, start)
        }
        return text
    }

    /// Metadata for many objects at once (at most `group` per query).
    /// Pi, session 10: 25 objects yielded up to 1 MB (series with 200 cast members); 8 keep a response
    /// mostly under 300 KB.
    func wikidataMetadata(_ objects: [String], group: Int = 8) async throws -> [String: MetadataRecord] {
        var r: [String: MetadataRecord] = [:]
        let valid = Array(Set(objects.compactMap(Self.validQ))).sorted()
        var i = 0
        while i < valid.count {
            let part = Array(valid[i..<min(i + group, valid.count)])
            if let text = try await wikidataText(Self.metadataSparql(part)) {
                r.merge(try Self.metadata(sparql: text)) { $1 }
            }
            i += group
        }
        return r
    }

    // MARK: TMDB

    struct TMDBDetails: Decodable {
        var overview: String?
        var vote_average: Double?
        var vote_count: Int?
        var name: String?
        /// Movies (`name` for episodes)
        var title: String?
        var imdb_id: String?
        /// `append_to_response=credits` (server session 73): cast by `order`, director from the crew.
        struct Person: Decodable { var name: String?; var order: Int?; var job: String? }
        struct Credits: Decodable { var cast: [Person]?; var crew: [Person]?; var guest_stars: [Person]? }
        var credits: Credits?
        var guest_stars: [Person]?
        var crew: [Person]?
    }

    /// Director and at most 10 cast members from the TMDB credits (for episodes also the guests and the episode's crew).
    static func tmdbPeople(_ d: TMDBDetails) -> (director: [String], cast: [String]) {
        func names(_ l: [TMDBDetails.Person]) -> [String] {
            var r: [String] = []
            for p in l { if let n = p.name?.withoutBorder(" "), !n.isEmpty, !r.contains(n) { r.append(n) } }
            return r
        }
        let crew = (d.credits?.crew ?? []) + (d.crew ?? [])
        let cast = (d.credits?.cast ?? []).sorted { ($0.order ?? .max) < ($1.order ?? .max) }
            + (d.credits?.guest_stars ?? []) + (d.guest_stars ?? [])
        return (names(crew.filter { $0.job == "Director" }), Array(names(cast).prefix(10)))
    }

    /// Plot and rating of a movie or episode in de and en; nil without a key.
    func tmdbMetadata(_ a: MetadataRequest) async throws -> MetadataRecord? {
        guard tmdbKey != nil else { return nil }
        let path: String
        if a.series {
            guard let s = a.seriesTmdb, let st = a.season, let f = a.episode else { return nil }
            path = "/tv/\(s)/season/\(st)/episode/\(f)"
        } else {
            guard let t = a.tmdbId else { return nil }
            path = "/movie/\(t)"
        }
        var m = MetadataRecord()
        for (short, lang) in [("de", "de-DE"), ("en", "en-US")] {
            // the credits once, with the German fetch (server session 73)
            let query = short == "de" ? [("language", lang), ("append_to_response", "credits")] : [("language", lang)]
            guard let text = try await tmdb(path, query) else { continue }
            let d = try JSONDecoder().decode(TMDBDetails.self, from: Data(text.utf8))
            if short == "de" { (m.director, m.cast) = Self.tmdbPeople(d) }
            if let o = d.overview?.withoutBorder(" "), !o.isEmpty { if a.series { m.episodeDescription[short] = o } else { m.content[short] = o } }
            if !a.series, let n = d.title?.withoutBorder(" "), !n.isEmpty { m.names[short] = n }
            if a.series, let n = d.name?.withoutBorder(" "), !n.isEmpty { m.episodeTitle[short] = n }
            if let v = d.vote_average, (d.vote_count ?? 0) > 0, v > 0 { m.rating = (v * 10).rounded() / 10 }
            if m.imdbId == nil, let i = d.imdb_id, i.hasPrefix("tt") { m.imdbId = i }
        }
        if m.empty { return nil }
        m.sources = ["tmdb"]
        return m
    }

    /// TMDB complements Wikidata: plot, rating, episode texts; Wikidata takes precedence for everything else.
    static func combine(_ w: MetadataRecord?, _ t: MetadataRecord?) -> MetadataRecord? {
        guard var m = w ?? t else { return nil }
        if let w, let t {
            m.content = t.content
            m.names.merge(t.names) { a, _ in a }
            m.rating = t.rating
            m.episodeTitle.merge(t.episodeTitle) { a, _ in a }
            m.episodeDescription.merge(t.episodeDescription) { a, _ in a }
            m.imdbId = w.imdbId ?? t.imdbId
            // director and cast from Wikidata (P57, P161); without them, from the TMDB credits (server session 73)
            if m.director.isEmpty { m.director = t.director }
            if m.cast.isEmpty { m.cast = t.cast }
            m.sources = ["wikidata", "tmdb"]
        }
        return m
    }
}
