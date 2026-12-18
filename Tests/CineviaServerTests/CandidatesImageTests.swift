import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Candidates of the review list with image, year, source and reasons (server session 54, brief 48 item 2).
@Suite("Candidates with image and year", .timeLimit(.minutes(3)))
struct CandidatesImageTests {
    static func line(_ q: String, _ label: String, type: String = "Q11424", extra: String = "") -> String {
        #"{"item":{"value":"http://www.wikidata.org/entity/\#(q)"},"itemLabel":{"value":"\#(label)"},"type":{"value":"http://www.wikidata.org/entity/\#(type)"}\#(extra)}"#
    }

    static func sparql(_ lines: [String]) -> String { #"{"results":{"bindings":["# + lines.joined(separator: ",") + "]}}" }

    /// Series rarely carry P577, mostly only the start P580: that gives the year, P577 takes precedence.
    @Test func yearFromStart() throws {
        let k = try Lookup.candidates(sparql: Self.sparql([
            Self.line("Q1", "Misfits", type: "Q5398426", extra: #","start":{"value":"2009-11-12T00:00:00Z"}"#),
            Self.line("Q2", "Both", extra: #","date":{"value":"2001-01-01T00:00:00Z"},"start":{"value":"1999-01-01T00:00:00Z"}"#),
            Self.line("Q3", "Neither"),
        ]))
        #expect(k.map(\.year) == [2009, 2001, nil])
        #expect(k[0].series)
        #expect(Lookup.sparql(search: "x").contains("wdt:P580 ?start"))
    }

    /// The reasons follow the points: title, year, runtime, TMDB ID, kind.
    @Test func reasons() {
        let a = Lookup.Request(title: "Running Man", year: 1987, series: false, duration: 101 * 60)
        func codes(_ k: Lookup.Candidate, _ a: Lookup.Request = a) -> [String] { Lookup.reasons(k, a).map(\.code) }
        let good = Lookup.Candidate(source: .tmdb, tmdbId: 865, title: "Running Man", year: 1987, duration: 101 * 60, series: false)
        #expect(codes(good) == ["candidate_title_equal", "candidate_year_equal", "candidate_runtime_matches", "candidate_tmdb_id"])
        let new = Lookup.Candidate(source: .wikidata, wikidataId: "Q9", title: "Running Man", year: 2025, duration: 133 * 60, series: false)
        let g = Lookup.reasons(new, a)
        #expect(g.map(\.code) == ["candidate_title_equal", "candidate_year_different", "candidate_runtime_different"])
        #expect(g[1].text == "Year 2025 instead of 1987" && g[2].text == "Runtime 133 min, the file has 101 min")
        let near = Lookup.Candidate(source: .wikidata, wikidataId: "Q8", title: "Running Man", year: 1988, series: true)
        #expect(codes(near) == ["candidate_title_equal", "candidate_year_near", "candidate_is_series"])
        // via a known ID; series searched, movie found; later search text
        var b = a
        b.wikidataId = "Q9"
        #expect(codes(new, b).first == "candidate_via_id")
        let different = Lookup.Candidate(source: .wikidata, wikidataId: "Q5", title: "Running Man Extended", year: 1987, series: false)
        #expect(codes(different).first == "candidate_title_similar")
        let s = Lookup.Request(title: "The X-Files", year: nil, series: true, duration: nil)
        #expect(codes(Lookup.Candidate(source: .wikidata, wikidataId: "Q7", title: "The X-Files", year: 1998, series: false), s)
                == ["candidate_title_equal", "candidate_is_movie"])
        var short = Lookup.Candidate(source: .wikidata, wikidataId: "Q6", title: "A New Hope", year: 1977, series: false)
        short.searchText = "A New Hope"
        let sw = Lookup.Request(title: "Star Wars – A New Hope", year: 1977, series: false, duration: nil)
        #expect(codes(short, sw) == ["candidate_title_equal", "candidate_search_text", "candidate_year_equal"])
    }

    /// Whole path: lookup with two candidates (one with a poster, one without an image), review list over HTTP with
    /// image, year, source and reasons, the image via the server (fetched once), unknown candidate 404.
    @Test func overHTTP() async throws {
        let png = BackgroundTests.png(500, 750)
        let response = Self.sparql([
            Self.line("Q501", "klein", extra: #","date":{"value":"2001-01-01T00:00:00Z"},"poster":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Klein.png"}"#),
            Self.line("Q502", "klein", type: "Q5398426", extra: #","start":{"value":"2010-01-01T00:00:00Z"}"#),
        ])
        let network = NetworkFallback([("FilePath/Klein.png", .init(status: 200, type: "image/png", body: png)),
                               ("query.wikidata.org", .init(status: 200, type: "application/sparql-results+json", body: Array(response.utf8)))])
        try await H.withServer(adjust: { d, v in
            let store = try Store(directory: v)
            store.fetcher = network.fetcher()
            d.store = store
        }) { u in
            let k = u.services.catalog
            let t = try #require(try k.titleSearch(search: "klein", status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
            _ = await k.lookUp(Lookup(store: try #require(u.services.store), tmdbKey: nil))
            let a = try await H.curl(u, "/api/v2/review?title=\(t.id)")
            #expect(a.status == 200)
            let list = try WireProtocol.decoder.decode(ReviewList.self, from: Data(a.body))
            let kand = try #require(list.items.first { $0.title.id == t.id }?.candidates)
            #expect(kand.count == 2)
            let movie = try #require(kand.first { $0.wikidataId == "Q501" }), series = try #require(kand.first { $0.wikidataId == "Q502" })
            #expect(movie.year == 2001 && movie.source == .wikidata && movie.image == "/api/v2/titles/\(t.id)/candidates/Q501/image")
            #expect(movie.reasons?.first?.textCode == "candidate_title_equal" && movie.reasons?.first?.text == "Title matches")
            #expect(series.year == 2010 && series.image == nil && series.reasons?.contains { $0.textCode == "candidate_is_series" } == true)

            let b1 = try await H.curl(u, "/api/v2/titles/\(t.id)/candidates/Q501/image")
            #expect(b1.status == 200 && b1.body == png)
            let b2 = try await H.curl(u, "/api/v2/titles/\(t.id)/candidates/Q501/image")
            #expect(b2.status == 200 && network.addresses.filter { $0.contains("Klein.png") }.count == 1)
            let without = try await H.curl(u, "/api/v2/titles/\(t.id)/candidates/Q502/image")
            #expect(without.status == 404 && String(decoding: without.body, as: UTF8.self).contains("no_poster"))
            let foreign = try await H.curl(u, "/api/v2/titles/\(t.id)/candidates/Q999/image")
            #expect(foreign.status == 404 && String(decoding: foreign.body, as: UTF8.self).contains("candidate_unknown"))
            #expect(try await H.curl(u, "/api/v2/titles/\(t.id)/candidates/Q501/image", register: false).status == 401)
        }
    }
}
