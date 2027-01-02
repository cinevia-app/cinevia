import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Response of query.wikidata.org to `Lookup.metadataSparql` (Gattaca, shortened, fetched
/// 2026-11-09) and a set for Matrix with ordinals in the cast.
let metadataSparqlResponse = #"""
{"head":{"vars":[]},"results":{"bindings":[{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q125017"},"en":{"xml:lang":"en","type":"literal","value":"Uma Thurman"},"de":{"xml:lang":"de","type":"literal","value":"Uma Thurman"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"cast"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"103"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q130232"},"en":{"xml:lang":"en","type":"literal","value":"drama film"},"de":{"xml:lang":"de","type":"literal","value":"Filmdrama"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"genre"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q160432"},"en":{"xml:lang":"en","type":"literal","value":"Jude Law"},"de":{"xml:lang":"de","type":"literal","value":"Jude Law"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"cast"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"90"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q167821"},"en":{"xml:lang":"en","type":"literal","value":"Gore Vidal"},"de":{"xml:lang":"de","type":"literal","value":"Gore Vidal"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"cast"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"81"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q360737"},"en":{"xml:lang":"en","type":"literal","value":"Andrew Niccol"},"de":{"xml:lang":"de","type":"literal","value":"Andrew Niccol"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"director"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q484615"},"en":{"xml:lang":"en","type":"literal","value":"Ethan Hawke"},"de":{"xml:lang":"de","type":"literal","value":"Ethan Hawke"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"cast"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"81"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q471839"},"en":{"xml:lang":"en","type":"literal","value":"science fiction film"},"de":{"xml:lang":"de","type":"literal","value":"Science-Fiction-Film"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"genre"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q488723"},"en":{"xml:lang":"en","type":"literal","value":"Loren Dean"},"de":{"xml:lang":"de","type":"literal","value":"Loren Dean"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"cast"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"20"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q108084492"},"en":{"xml:lang":"en","type":"literal","value":"arthouse science fiction film"},"de":{"xml:lang":"de","type":"literal","value":"Arthaus-Science-Fiction-Film"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"genre"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q361610"},"de":{"xml:lang":"de","type":"literal","value":"Xander Berkeley"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"cast"},"links":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"35"}},{"value":{"datatype":"http://www.w3.org/2001/XMLSchema#decimal","type":"literal","value":"101"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"runtime"}},{"value":{"type":"literal","value":"eng"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"language"}},{"value":{"type":"literal","value":"tt0119177"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"imdb"}},{"value":{"xml:lang":"en","type":"literal","value":"Gattaca"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"original_title"},"language":{"type":"literal","value":"en"}},{"value":{"datatype":"http://www.w3.org/2001/XMLSchema#dateTime","type":"literal","value":"1997-01-01T00:00:00Z"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"date"},"ord":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"9"}},{"value":{"datatype":"http://www.w3.org/2001/XMLSchema#dateTime","type":"literal","value":"1997-09-07T00:00:00Z"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"date"},"ord":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"11"}},{"value":{"datatype":"http://www.w3.org/2001/XMLSchema#dateTime","type":"literal","value":"1997-10-24T00:00:00Z"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"date"},"ord":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"11"}},{"value":{"datatype":"http://www.w3.org/2001/XMLSchema#dateTime","type":"literal","value":"1998-07-09T00:00:00Z"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"date"},"ord":{"datatype":"http://www.w3.org/2001/XMLSchema#integer","type":"literal","value":"11"}},{"value":{"xml:lang":"de","type":"literal","value":"Film von Andrew Niccol (1997)"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"description"},"language":{"type":"literal","value":"de"}},{"value":{"xml:lang":"en","type":"literal","value":"1997 science fiction film directed by Andrew Niccol"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"description"},"language":{"type":"literal","value":"en"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q20443008"},"en":{"xml:lang":"en","type":"literal","value":"dystopian film"},"de":{"xml:lang":"de","type":"literal","value":"Dystopiefilm"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"genre"}},{"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q20644796"},"en":{"xml:lang":"en","type":"literal","value":"FSK 12"},"de":{"xml:lang":"de","type":"literal","value":"FSK 12"},"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q491800"},"p":{"type":"literal","value":"fsk"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"cast"},"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q43416"},"de":{"type":"literal","value":"Keanu Reeves"},"ord":{"type":"literal","value":"1"},"links":{"type":"literal","value":"120"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"cast"},"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q4016"},"de":{"type":"literal","value":"Laurence Fishburne"},"ord":{"type":"literal","value":"2"},"links":{"type":"literal","value":"130"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"genre"},"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q471839"},"de":{"type":"literal","value":"Science-Fiction-Film"},"en":{"type":"literal","value":"science fiction film"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"fsk"},"value":{"type":"uri","value":"http://www.wikidata.org/entity/Q20644797"},"de":{"type":"literal","value":"FSK 16"},"en":{"type":"literal","value":"FSK 16"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"date"},"value":{"type":"literal","value":"1999-01-01T00:00:00Z"},"ord":{"type":"literal","value":"9"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"date"},"value":{"type":"literal","value":"2000-03-31T00:00:00Z"},"ord":{"type":"literal","value":"11"}},
{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q83495"},"p":{"type":"literal","value":"runtime"},"value":{"type":"literal","value":"136"}}]}}
"""#

let emptySparqlResponse = #"{"results":{"bindings":[]}}"#

@Suite("Metadata per title", .timeLimit(.minutes(3)))
struct MetadataTests {
    @Test func sparqlEvaluate() throws {
        let r = try Lookup.metadata(sparql: metadataSparqlResponse)
        let g = try #require(r["Q491800"])
        #expect(g.director == ["Andrew Niccol"])
        #expect(g.runtime == 6060 && g.releaseDate == "1997-09-07" && g.imdbId == "tt0119177")
        #expect(g.originalTitle == "Gattaca" && g.language == "eng" && g.fsk == 12)
        #expect(g.description["de"] == "Film von Andrew Niccol (1997)" && g.description["en"]?.contains("Andrew Niccol") == true)
        #expect(g.genres.map(\.id).contains("Q471839") && g.genres.first { $0.id == "Q130232" }?.name == ["de": "Filmdrama", "en": "drama film"])
        // without an ordinal by popularity (sitelinks), on a tie by name
        #expect(g.cast.prefix(4) == ["Uma Thurman", "Jude Law", "Ethan Hawke", "Gore Vidal"])
        #expect(g.cast.contains("Xander Berkeley"))   // German label only
        let m = try #require(r["Q83495"])
        #expect(m.cast == ["Keanu Reeves", "Laurence Fishburne"])   // ordinal before sitelinks
        #expect(m.fsk == 16 && m.runtime == 8160 && m.releaseDate == "1999")   // day not in the earliest year
    }

    /// A movie filed under its English name is found by its German one, an episode by the German name of its series.
    @Test func searchByNameInOtherLanguage() async throws {
        try await withTempDirectory { v in
            let q = v + "/movies"
            try writeFile(q + "/Space Battle (1977).mkv", [1, 2, 3])
            let k = try Catalog(path: v + "/k.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            func ids(_ s: String) throws -> [String] {
                try k.titleSearch(search: s, status: [], kind: nil, series: nil, limit: 5, fromPoint: 0, reachable: [:]).items.map(\.id)
            }
            let id = try #require(try ids("space battle").first)
            _ = try k.identityChange(try #require(AccessGrant.number(id, prefix: "tit-")), IdentityChange(wikidataId: .set("Q901")), ifEqual: nil, from: "test", now: 1)
            #expect(try ids("sternenschlacht").isEmpty) // language-check: german-data
            func name(_ language: String, _ text: String) -> String {
                #"{"item":{"value":"http://www.wikidata.org/entity/Q901"},"p":{"value":"name"},"value":{"value":"\#(text)"},"language":{"value":"\#(language)"}}"#
            }
            let answer = #"{"results":{"bindings":["# + [name("de", "Die Sternenschlacht"), name("en", "Space Battle")].joined(separator: ",") + "]}}" // language-check: german-data
            let store = try Store(directory: v)
            store.fetcher = NetworkFallback([("query.wikidata.org", .init(status: 200, body: Array(answer.utf8)))]).fetcher()
            #expect(await k.metadataFetch(Lookup(store: store, tmdbKey: nil)).withData == 1)
            #expect(try ids("sternenschlacht") == [id] && ids("die sternenschlacht") == [id] && ids("space battle") == [id]) // language-check: german-data
        }
        let e = Catalog.episodeFromSeries(own: nil, series: MetadataRecord(names: "Akte X")) // language-check: german-data
        #expect(e?.names["de"] == "Akte X") // language-check: german-data
    }

    /// Series: main characters (role P453) before well-known guests, an ordinal above 10 does not count.
    @Test func castOneSeries() throws {
        func z(_ n: String, links: Int, ord: Int? = nil, role: Bool = false) -> String {
            #"{"item":{"value":"http://www.wikidata.org/entity/Q2744"},"p":{"value":"cast"},"value":{"value":"http://www.wikidata.org/entity/\#(n.replacingOccurrences(of: " ", with: "_"))"},"de":{"value":"\#(n)"},"links":{"value":"\#(links)"}\#(ord.map { #","ord":{"value":"\#($0)"}"# } ?? "")\#(role ? #","role":{"value":"http://www.wikidata.org/entity/Q1"}"# : "")}"#
        }
        let json = #"{"results":{"bindings":["# + [z("Jack Black", links: 90, ord: 52), z("David Duchovny", links: 60, role: true),
                                                     z("Gillian Anderson", links: 70, role: true), z("Lucy Liu", links: 80)].joined(separator: ",") + "]}}"
        #expect(try Lookup.metadata(sparql: json)["Q2744"]?.cast == ["Gillian Anderson", "David Duchovny", "Jack Black", "Lucy Liu"])
    }

    @Test func fskFromLabel() {
        #expect(Lookup.fsk("FSK 12") == 12 && Lookup.fsk("FSK ab 16") == 16 && Lookup.fsk("FSK 18") == 18)
        #expect(Lookup.fsk("ohne Altersbeschränkung") == 0 && Lookup.fsk("FSK 0") == 0) // language-check: german-data
        #expect(Lookup.fsk("PG-13") == nil && Lookup.fsk(nil) == nil)
    }

    @Test func outputPerLanguage() throws {
        let g = try #require(try Lookup.metadata(sparql: metadataSparqlResponse)["Q491800"])
        let de = g.forValue(language: "de", fetched: 0), en = g.forValue(language: "en", fetched: 0)
        #expect(de.textLanguage == "ger" && en.textLanguage == "eng" && de.language == "eng")
        #expect(de.genres?.contains("Filmdrama") == true && en.genres?.contains("drama film") == true)
        #expect(de.genreIds == en.genreIds && de.fetchedAt == "1970-01-01T00:00:00Z")
        // if the text is missing in one language, it comes from the other
        var onlyEn = g
        onlyEn.description = ["en": "only english"]
        #expect(onlyEn.forValue(language: "de", fetched: nil).description == "only english")
    }

    @Test func textLanguageChoose() {
        #expect(Catalog.textLanguage(parameter: "eng", acceptLanguage: nil) == "en")
        #expect(Catalog.textLanguage(parameter: "de-DE", acceptLanguage: "en") == "de")
        #expect(Catalog.textLanguage(parameter: nil, acceptLanguage: "fr-FR,en;q=0.8,de;q=0.5") == "en")
        #expect(Catalog.textLanguage(parameter: nil, acceptLanguage: "fr") == "de")
        #expect(Catalog.textLanguage(parameter: nil, acceptLanguage: nil) == "de")
    }

    @Test func etagWithMetadata() {
        let e = Catalog.etag(3, 2, metadata: 1700)
        #expect(e == "\"tit-3-v2.m1700\"" && Catalog.withoutMetadataAddition(e) == Catalog.etag(3, 2))
        #expect(Catalog.withoutMetadataAddition("\"tit-3-v2.m1700-en\"") == "\"tit-3-v2\"")
        #expect(Catalog.withoutMetadataAddition(Catalog.etag(3, 2)) == Catalog.etag(3, 2))
        // remembered (account) appends .g, also after metadata and language
        #expect(Catalog.withoutMetadataAddition("\"tit-3-v2.m1700-en.g\"") == "\"tit-3-v2\"")
        #expect(Catalog.withoutMetadataAddition("\"tit-3-v2.g\"") == "\"tit-3-v2\"")
    }

    @Test func episodeInheritsFromSeries() throws {
        var s = MetadataRecord(sources: ["wikidata"])
        s.genres = [.init(id: "Q1", name: ["de": "Krimi"])]
        s.imdbId = "tt1"; s.releaseDate = "1993"; s.fsk = 16; s.description = ["de": "Serie"]
        let f = try #require(Catalog.episodeFromSeries(own: nil, series: s))
        #expect(f.genres == s.genres && f.fsk == 16 && f.imdbId == nil && f.releaseDate == nil && f.description == ["de": "Serie"])
        var e = MetadataRecord(sources: ["wikidata"]); e.releaseDate = "1993-09-10"; e.description = ["de": "Folge"]
        let f2 = try #require(Catalog.episodeFromSeries(own: e, series: s))
        #expect(f2.releaseDate == "1993-09-10" && f2.description == ["de": "Folge"] && f2.genres == s.genres)
    }

    @Test func episodeSparql() throws {
        let t = #"{"results":{"bindings":[{"p":{"value":"title"},"value":{"value":"Pilot"},"language":{"value":"en"}},{"p":{"value":"title"},"value":{"value":"Gezeichnet"},"language":{"value":"de"}},{"p":{"value":"description"},"value":{"value":"Folge von Akte X"},"language":{"value":"de"}}]}}"#
        let (title, description) = try Lookup.episode(sparql: t)
        #expect(title == ["en": "Pilot", "de": "Gezeichnet"] && description == ["de": "Folge von Akte X"])
        #expect(Lookup.episodeSparql(series: "Q2744", season: 1, episode: 2).contains(#"pq:P1545 "2""#))
    }

    /// Full run: the lookup matches, then metadata (once), search by cast,
    /// filter, sorting, genres, detail per language.
    @Test func catalogRunFilterAndSearch() async throws {
        try await withTempDirectory { v in
            let q = v + "/movies"
            try writeFile(q + "/Mad Max Fury Road (2015).mkv", [1, 2, 3])
            try writeFile(q + "/Gattaca (1997).mkv", [4, 5])
            let k = try Catalog(path: v + "/k.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            // Gattaca gets the Q-ID by hand (as after the lookup)
            let gattaca = try #require(try k.titleSearch(search: "gattaca", status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
            let n = try #require(AccessGrant.number(gattaca.id, prefix: "tit-"))
            _ = try k.identityChange(n, IdentityChange(wikidataId: .set("Q491800")), ifEqual: nil, from: "test", now: 1)
            let store = try Store(directory: v)
            let network = NetworkFallback([("Q491800", .init(status: 200, body: Array(metadataSparqlResponse.utf8))),
                                   ("query.wikidata.org", .init(status: 200, body: Array(emptySparqlResponse.utf8)))])
            store.fetcher = network.fetcher()
            let a = Lookup(store: store, tmdbKey: nil)
            let r = await k.metadataFetch(a)
            #expect(r.fetched == 1 && r.withData == 1 && r.failure == nil)
            #expect(await k.metadataFetch(a).fetched == 0)   // up to date: nothing to do
            // Search by cast and description
            #expect(try k.titleSearch(search: "thurman", status: [], kind: nil, series: nil, limit: 5, fromPoint: 0, reachable: [:]).items.map(\.id) == [gattaca.id])
            #expect(try k.titleSearch(search: "niccol", status: [], kind: nil, series: nil, limit: 5, fromPoint: 0, reachable: [:]).total == 1)
            // Filter
            func ids(_ f: TitleFilter) throws -> [String] {
                try k.titleSearch(search: nil, status: [], kind: nil, series: nil, filter: f, limit: 50, fromPoint: 0, reachable: [:]).items.map(\.id)
            }
            #expect(try ids(TitleFilter(genre: "Q471839")) == [gattaca.id])
            #expect(try ids(TitleFilter(genre: "filmdrama")) == [gattaca.id])
            // Families: ID and name in de or en
            #expect(try ids(TitleFilter(genre: "drama")) == [gattaca.id] && (try ids(TitleFilter(genre: "Science Fiction"))) == [gattaca.id])
            #expect(try ids(TitleFilter(genre: "horror")).isEmpty && (try ids(TitleFilter(genre: "Komödie"))).isEmpty) // language-check: german-data
            #expect(try ids(TitleFilter(fsk: 12)) == [gattaca.id] && (try ids(TitleFilter(fsk: 6))).isEmpty)
            #expect(try ids(TitleFilter(yearFrom: 1990, yearTo: 2000)) == [gattaca.id])
            var afterYear = TitleFilter(sort: .year)
            #expect(try ids(afterYear).first == gattaca.id)
            afterYear.descending = true
            #expect(try ids(afterYear).last == gattaca.id)
            // Summary: genres, runtime
            let short = try #require(try k.titleSearch(search: "gattaca", status: [], kind: nil, series: nil, filter: TitleFilter(language: "en"),
                                                     limit: 1, fromPoint: 0, reachable: [:]).items.first)
            #expect(short.runtime == 6060 && short.genres == ["Drama", "Science Fiction"])
            // Genre families with counts, containing the genres from Wikidata
            let g = try k.genres(language: "de")
            #expect(g.language == "ger" && g.items.map(\.id) == ["drama", "science-fiction"])
            #expect(g.items.first == Genre(id: "drama", name: "Drama", count: 1, genres: [Genre(id: "Q130232", name: "Filmdrama", count: 1)]))
            #expect(try k.genres(language: "en").items.map(\.name) == ["Drama", "Science Fiction"])
            // Detail per language, the ETag changes with the language
            let (de, e1) = try #require(try k.title(n, reachable: [:], language: "de"))
            let (en, e2) = try #require(try k.title(n, reachable: [:], language: "en"))
            #expect(de.metadata?.description == "Film von Andrew Niccol (1997)" && en.metadata?.textLanguage == "eng" && e1 != e2)
            #expect(de.metadata?.cast?.count == 6 && de.metadata?.director == ["Andrew Niccol"])
            #expect(de.metadata?.families == [GenreFamilyShort(id: "drama", name: "Drama"), GenreFamilyShort(id: "science-fiction", name: "Science-Fiction")])
            #expect(en.metadata?.families?.last?.name == "Science Fiction")
            // If-Match with the ETag of the detail page applies to the identity
            let x = try k.identityChange(n, IdentityChange(year: .set(1997)), ifEqual: e2, from: "test", now: 2)
            guard case .changed = x else { Issue.record("If-Match with metadata ETag rejected: \(x)"); return }
            // Title without IDs: metadata gone
            _ = try k.identityChange(n, IdentityChange(wikidataId: .delete), ifEqual: nil, from: "test", now: 3)
            _ = await k.metadataFetch(a)
            #expect(try k.title(n, reachable: [:])?.0.metadata == nil)
        }
    }

    /// TMDB fails for one title: it stays open, the next run fetches description and cast. What the run got is shown meanwhile.
    @Test func failedRequestStaysOpen() async throws {
        try await withTempDirectory { v in
            try writeFile(v + "/movies/Gattaca (1997).mkv", [4, 5])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [v + "/movies"]))
            let n = try ExportTests.number(k, "gattaca")
            _ = try k.identityChange(n, IdentityChange(tmdbId: .set(782), wikidataId: .set("Q491800")), ifEqual: nil, from: "test", now: 1)
            let network = NetworkFallback([("Q491800", .init(status: 200, body: Array(metadataSparqlResponse.utf8))),
                                   ("api.themoviedb.org", .init(status: 200, body: Array(#"{"overview": "Plot from TMDB"}"#.utf8)))])
            let normal = network.fetcher()
            let store = try Store(directory: v)
            store.pauseWithoutSpec = 0
            store.fetcher = { u, h, z in
                if u.contains("themoviedb") { throw Fetch.Problem.time }
                return try await normal(u, h, z)
            }
            let a = Lookup(store: store, tmdbKey: "key")
            #expect(await k.metadataFetch(a).failure != nil)
            #expect(try k.title(n, reachable: [:], language: "de")?.0.metadata?.director == ["Andrew Niccol"])   // from Wikidata

            store.fetcher = normal
            let r = await k.metadataFetch(a)
            #expect(r.fetched == 1 && r.failure == nil, "\(r)")
            #expect(try k.title(n, reachable: [:], language: "de")?.0.metadata?.content == "Plot from TMDB")
            #expect(await k.metadataFetch(a).fetched == 0)
        }
    }

    /// The same for the query of a single episode at Wikidata; a series without an answer of its own does not matter.
    @Test func failedEpisodeQueryStaysOpen() async throws {
        try await withTempDirectory { v in
            try writeFile(v + "/movies/Part one.mkv", [2, 3])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [v + "/movies"]))
            let n = try ExportTests.number(k, "part one")
            _ = try k.identityChange(n, IdentityChange(kind: .episode, series: .set(SeriesReference(wikidataId: "Q903", title: "Series", season: 1, episode: 1))),
                                     ifEqual: nil, from: "test", now: 1)
            let title = #"{"results":{"bindings":[{"episode":{"value":"http://www.wikidata.org/entity/Q904"},"p":{"value":"title"},"value":{"value":"Pilot"},"language":{"value":"en"}}]}}"#
            let network = NetworkFallback([("P4908", .init(status: 200, body: Array(title.utf8))),
                                           ("query.wikidata.org", .init(status: 200, body: Array(emptySparqlResponse.utf8)))])
            let normal = network.fetcher()
            let store = try Store(directory: v)
            store.pauseWithoutSpec = 0
            store.fetcher = { u, h, z in
                if u.contains("P4908") { return .init(status: 503, body: []) }
                return try await normal(u, h, z)
            }
            let a = Lookup(store: store, tmdbKey: nil)
            var r = await k.metadataFetch(a)
            #expect(r.failure != nil && r.fetched == 0, "\(r)")
            store.fetcher = normal
            r = await k.metadataFetch(a)
            #expect(r.failure == nil && r.fetched == 1 && r.withData == 1, "\(r)")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CINEVIA_NETWORK"] == "1"))

    func realWikidata() async throws {
        try await withTempDirectory { v in
            let a = Lookup(store: try Store(directory: v), tmdbKey: nil)
            let m = try await a.wikidataMetadata(["Q491800", "Q83495"])
            #expect(m["Q491800"]?.director == ["Andrew Niccol"] && m["Q491800"]?.fsk == 12 && m["Q83495"]?.cast.contains("Keanu Reeves") == true)
            let text = try #require(try await a.wikidataText(Lookup.episodeSparql(series: "Q2744", season: 1, episode: 1)))
            #expect(try Lookup.episode(sparql: text).title["de"] == "Gezeichnet")
        }
    }
}

private extension MetadataRecord {
    init(names de: String) {
        self.init(sources: ["wikidata"])
        names = ["de": de]
    }
}
