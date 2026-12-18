import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// The same movie as MKV and as a disc image: one title with two variants.
@Suite("Merging identical movies", .timeLimit(.minutes(3)))
struct MergeTests {
    @Test func stem() {
        #expect(Catalog.fileStem("Blade Runner 2049 (2017).mkv") == "bladerunner2049")
        #expect(Catalog.fileStem("blade-runner-2049/blade-runner-2049.img") == "bladerunner2049")
        #expect(Catalog.fileStem("Alien Covenant (2017).mkv") == Catalog.fileStem("alien-covenant/alien-covenant.img"))
        #expect(Catalog.fileStem("Deadpool 2 Super Duper Cut (2018).mkv") != Catalog.fileStem("deadpool-2/deadpool-2.img"))
        #expect(Catalog.fileStem("Film [Director's Cut] (1999).mkv") == "filmdirectorscut")
        #expect(Catalog.fileStem("1917.mkv") == "1917")
    }

    static func movie(_ id: Int64, _ title: String, year: Int? = nil, tmdb: Int? = nil, status: MatchStatus = .suggestion, stem: String,
                     progress: Int64? = nil) -> Catalog.MovieRow {
        Catalog.MovieRow(id: id, identity: Identity(tmdbId: tmdb, title: title, year: year, status: status), stems: [stem], progress: progress)
    }

    @Test func groups() {
        let g = Catalog.duplicates([
            Self.movie(30, "Blade Runner 2049", year: 2017, tmdb: 335984, status: .confirmed, stem: "bladerunner2049"),
            Self.movie(299, "Blade Runner 2049", year: 2017, tmdb: 335984, stem: "bladerunner2049"),
            // same ID, different stem, none confirmed: stay separate
            Self.movie(39, "Deadpool 2", tmdb: 383498, stem: "deadpool2"),
            Self.movie(40, "Deadpool 2 Super Duper Cut", tmdb: 383498, stem: "deadpool2superdupercut"),
            Self.movie(307, "Deadpool 2", tmdb: 383498, stem: "deadpool2", progress: 5),
            // same stem, different year: remake
            Self.movie(80, "Dune", year: 1984, stem: "dune"),
            Self.movie(81, "Dune", year: 2021, stem: "dune"),
            // confirmed with the same ID despite a different stem
            Self.movie(29, "Blade Runner", tmdb: 78, status: .confirmed, stem: "bladerunner"),
            Self.movie(300, "Blade Runner", tmdb: 78, stem: "bladerunnerfinalcut"),
        ])
        #expect(g.map { $0.map(\.id) } == [[29, 300], [30, 299], [307, 39]])
    }

    @Test func inCatalog() async throws {
        try await withTempDirectory { v in
            let m = v + "/library", a = v + "/archive"
            try writeFile(m + "/Blade Runner 2049 (2017).mkv", [1])
            try writeFile(a + "/blade-runner-2049/blade-runner-2049.img", [2, 3])
            try writeFile(m + "/Arrival (2016).mkv", [4])
            let k = try Catalog(path: v + "/k.sqlite")
            let e = try await k.ingest(Catalog.sources(off: [m, a]))
            #expect(e.merged == 1 && e.titleRemoved == 1)
            let t = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            #expect(t.count == 2, "\(t.map(\.title))")
            let b = try #require(t.first { $0.title.lowercased().contains("blade") })
            let n = try #require(AccessGrant.number(b.id, prefix: "tit-"))
            let f = try #require(try k.variants(title: n, reachable: [:]))
            #expect(f.count == 2)
            // a second run changes nothing
            #expect(try await k.ingest(Catalog.sources(off: [m, a])).merged == 0)
        }
    }

    @Test func possiblyEqual() {
        let movies = [
            Self.movie(29, "Blade Runner", tmdb: 78, stem: "bladerunner"),
            Self.movie(300, "Blade Runner", tmdb: 78, stem: "bladerunnerfinalcut"),
            Self.movie(39, "Deadpool 2", tmdb: 383498, stem: "deadpool2"),
            Self.movie(40, "Deadpool 2 Super Duper Cut", tmdb: 383498, stem: "deadpool2superdupercut"),
            // same ID, but the years contradict each other
            Self.movie(50, "Dune", year: 1984, tmdb: 841, stem: "dune"),
            Self.movie(51, "Dune", year: 2021, tmdb: 841, stem: "dune2021"),
            Self.movie(60, "Arrival", stem: "arrival"),
        ]
        #expect(Catalog.possibleDuplicates(movies, separated: []).map { $0.map(\.id) } == [[29, 300], [39, 40]])
        let separated: Set = [Catalog.Pair(300, 29)]
        #expect(Catalog.possibleDuplicates(movies, separated: separated).map { $0.map(\.id) } == [[39, 40]])
        // separated also holds against the confirmation
        let confirmed = [Self.movie(29, "Blade Runner", tmdb: 78, status: .confirmed, stem: "bladerunner"), movies[1]]
        #expect(Catalog.duplicates(confirmed).count == 1)
        #expect(Catalog.duplicates(confirmed, separated: separated).isEmpty)
    }

    @Test func decideInCatalog() async throws {
        try await withTempDirectory { v in
            let m = v + "/library"
            try writeFile(m + "/Blade Runner (1982).mkv", [1])
            try writeFile(m + "/Blade Runner Final Cut (1982).mkv", [2])
            try writeFile(m + "/Arrival (2016).mkv", [3])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [m]))
            let t = try k.titleSearch(search: "blade", status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            let numbers = try t.map { try #require(AccessGrant.number($0.id, prefix: "tit-")) }.sorted()
            #expect(numbers.count == 2)
            for n in numbers {
                _ = try k.identityChange(n, IdentityChange(tmdbId: .set(78)), ifEqual: nil, from: "test", now: 1)
            }
            #expect(try k.duplicatesSuggestions().map(\.title.count) == [2])
            #expect(try k.duplicatesSuggestions().first?.tmdbId == 78)
            // separated: no more suggestion, still separate after confirmation and ingest
            guard case .separated = try k.duplicatesDecide(numbers, consolidate: false) else { Issue.record("not separated"); return }
            #expect(try k.duplicatesSuggestions().isEmpty)
            _ = try k.identityChange(numbers[0], IdentityChange(status: .confirmed), ifEqual: nil, from: "test", now: 2)
            #expect(try await k.ingest(Catalog.sources(off: [m])).merged == 0)
            // consolidate: the confirmed one remains, with both variants
            guard case let .consolidated(remains, method) = try k.duplicatesDecide(numbers, consolidate: true) else {
                Issue.record("not consolidated"); return
            }
            #expect(remains == numbers[0] && method == [numbers[1]])
            #expect(try k.variants(title: remains, reachable: [:])?.count == 2)
            #expect(try k.identity(numbers[1]) == nil)
            // Arrival with a different year: contradicts
            let arrival = try #require(try k.titleSearch(search: "arrival", status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
            let a = try #require(AccessGrant.number(arrival.id, prefix: "tit-"))
            guard case .notCompatible = try k.duplicatesDecide([remains, a], consolidate: true) else {
                Issue.record("years 1982 and 2016 consolidated"); return
            }
            guard case .notFound = try k.duplicatesDecide([remains, 9999], consolidate: true) else {
                Issue.record("9999 found"); return
            }
        }
    }

    @Test func overHTTP() async throws {
        try await HTTPTests.withServer(source: { q in
            try writeFile(q + "/Blade Runner (1982).mkv", [1])
            try writeFile(q + "/Blade Runner Final Cut (1982).mkv", [2])
        }) { u in
            let k = u.services.catalog
            let t = try k.titleSearch(search: "blade", status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            for n in try t.map({ try #require(AccessGrant.number($0.id, prefix: "tit-")) }) {
                _ = try k.identityChange(n, IdentityChange(tmdbId: .set(78)), ifEqual: nil, from: "test", now: 1)
            }
            func list(_ q: String = "") async throws -> ReviewList {
                try WireProtocol.decoder.decode(ReviewList.self, from: Data(try await HTTPTests.curl(u, "/api/v2/review" + q).body))
            }
            func post(_ text: String) async throws -> HTTPTests.Response {
                try await HTTPTests.curl(u, "/api/v2/review/duplicates", ["-X", "POST", "-H", "content-type: application/json", "--data-binary", text])
            }
            let g = try #require(try await list().duplicates?.first)
            #expect(g.tmdbId == 78 && g.title.count == 2 && g.reason.contains("78"))
            #expect(try await list("?title=\(g.title[1].id)").duplicates?.count == 1)
            #expect(try await list("?title=tit-999").duplicates?.isEmpty == true)
            let ids = g.title.map { "\"\($0.id)\"" }.joined(separator: ",")
            #expect(try await post(#"{"title": [\#(ids)], "decision": "maybe"}"#).status == 400)
            #expect(try await post(#"{"title": ["\#(g.title[0].id)"], "decision": "separated"}"#).status == 400)
            #expect(try await post(#"{"title": ["\#(g.title[0].id)", "tit-999"], "decision": "separated"}"#).status == 404)
            #expect(try await HTTPTests.curl(u, "/api/v2/review/duplicates").status == 405)
            #expect(try await post(#"{"title": [\#(ids)], "decision": "separated"}"#).status == 200)
            #expect(try await list().duplicates?.isEmpty == true)
            let z = try await post(#"{"title": [\#(ids)], "decision": "consolidate"}"#)
            #expect(z.status == 200)
            let e = try WireProtocol.decoder.decode(DuplicatesResult.self, from: Data(z.body))
            #expect(e.remains == g.title[0].id && e.removed == [g.title[1].id])
            #expect(try await HTTPTests.curl(u, "/api/v2/titles/\(g.title[1].id)").status == 404)
        }
    }
}
