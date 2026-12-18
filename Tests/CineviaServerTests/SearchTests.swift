import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Tolerant and ranked search over HTTP (server session 30): order by quality, `match_reason`,
/// umlauts, articles, year as a filter, cast. Empty files are enough (as in the load test).
@Suite("Search over HTTP", .serialized, .timeLimit(.minutes(3)))
struct SearchTests {
    static let movies = ["Mann (2000)", "Mannheim Story (2001)", "Der Mann im Mond (2002)", "Herr Lehmann (2003)",  // language-check: german-data
                        "The Running Man (1987)", "The Running Man (2025)", "Main Street (2004)", "Der Herr der Ringe (2005)",  // language-check: german-data
                        "Hängebrücke (2006)", "Blade Runner (1982)", "Blade Runner 2049 (2017)"]  // language-check: german-data

    static func source(_ q: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: q + "/search", withIntermediateDirectories: true)
        for (n, f) in movies.enumerated() {
            let path = q + "/search/\(f).mkv"
            fm.createFile(atPath: path, contents: nil)
            _ = truncate(path, off_t(5000 + n))   // distinct size per file (move detection)
        }
    }

    /// Cast for "The Running Man" (1987).
    static func cast(_ d: inout Services, _: String) throws {
        let k = d.catalog
        try k.db.withLock {
            let s = try k.db.instruction("SELECT id FROM title WHERE identity LIKE '%Running Man%' AND identity LIKE '%1987%'")
            guard try s.line() else { Issue.record("Running Man 1987 missing"); return }
            var m = MetadataRecord()
            m.cast = ["Arnold Schwarzenegger", "Thomas Mann"]
            m.director = ["Paul Michael Glaser"]
            let w = try k.db.instruction("INSERT OR REPLACE INTO metadata (title, snapshot, data, fetched) VALUES (?, ?, ?, ?)")
            w.bindTo(1, s.number(0)); w.bindTo(2, "test"); w.bindTo(3, try Catalog.json(m)); w.bindTo(4, Posix.now)
            try w.done()
        }
        k.forget()
    }

    static func search(_ u: HTTPTests.Environment, _ text: String) async throws -> [TitleSummary] {
        let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
        let a = try await H.curl(u, "/api/v2/titles?search=\(q)&limit=50")
        #expect(a.status == 200, "\(text)")
        return try WireProtocol.decoder.decode(SearchResult.self, from: Data(a.body)).items
    }

    @Test func orderAndReason() async throws {
        try await H.withServer(source: Self.source, adjust: Self.cast) { u in
            let man = try await Self.search(u, "mann")
            let actual = man.map { "\($0.title) \($0.year ?? 0): \($0.matchReason?.rawValue ?? "-")" }
            #expect(actual == [
                "Mann 2000: title",
                "Mannheim Story 2001: title_start",       // as good as the next one (2002), but shorter
                "Der Mann im Mond 2002: title_start",     // the article does not count  // language-check: german-data
                "Herr Lehmann 2003: title_partial",
                "The Running Man 1987: cast",
                "Main Street 2004: typo",
                "The Running Man 2025: typo",
            ], "\(actual)")
            #expect(zip(man, man.dropFirst()).allSatisfy { ($0.relevance ?? 0) >= ($1.relevance ?? 0) })

            // articles and punctuation
            #expect(try await Self.search(u, "Herr der Ringe!").first.map { "\($0.title): \($0.matchReason!.rawValue)" } == "Der Herr der Ringe: title")  // language-check: german-data
            // umlaut folding: a-umlaut = ae = a
            for s in ["hängebrücke", "haengebruecke", "hangebrucke", "HAENGEBRÜCKE"] {  // language-check: german-data
                #expect(try await Self.search(u, s).map(\.matchReason) == [.title], "\(s)")
            }
            #expect(try await Self.search(u, "brucke").map(\.matchReason) == [.titlePartial])
            // year as a filter
            #expect(try await Self.search(u, "Running Man 1987").map { "\($0.year ?? 0) \($0.matchReason!.rawValue)" } == ["1987 title"])
            #expect(try await Self.search(u, "running 2025").map(\.year) == [2025])
            #expect(try await Self.search(u, "2003").map(\.title) == ["Herr Lehmann"])
            // cast and director, also with a typo
            #expect(try await Self.search(u, "schwarzenegger").map(\.matchReason) == [.cast])
            #expect(try await Self.search(u, "schwarzeneger").map(\.matchReason) == [.cast])
            #expect(try await Self.search(u, "glaser").map(\.matchReason) == [.director])
            #expect(try await Self.search(u, "running schwarzenegger").map(\.year) == [1987])
            // written as one word and with numbers (list 32/33)
            #expect(try await Self.search(u, "bladerunner").map { "\($0.year ?? 0) \($0.matchReason!.rawValue)" } == ["1982 title", "2017 title_start"])
            #expect(try await Self.search(u, "bladerunner2049").map { "\($0.year ?? 0) \($0.matchReason!.rawValue)" } == ["2017 title"])
            #expect(try await Self.search(u, "BladeRunner 1982").map(\.year) == [1982])
            #expect(try await Self.search(u, "runningman").map(\.matchReason) == [.title, .title])
            // without a search no reason
            let all = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?limit=50").body)).items
            #expect(all.allSatisfy { $0.matchReason == nil && $0.relevance == nil })
        }
    }
}
