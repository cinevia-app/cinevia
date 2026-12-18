import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Title list in memory: after changes the catalog replaces only the affected rows
/// (`linesRenew`). The result must equal a rebuild from the database.
@Suite("Title list incremental", .timeLimit(.minutes(3)))
struct TitleMemoryTests {
    /// Comparable form of a row (sets sorted, the order of the list counts too).
    static func form(_ z: [TitleLine]) -> [String] {
        z.map { r in
            [String(r.id), r.kind.rawValue, r.sort, r.identity.title, r.identity.year.map(String.init) ?? "-",
             r.identity.status.rawValue, r.identity.series.map { "\($0.title) \($0.season ?? -1)/\($0.episode ?? -1)" } ?? "-",
             r.sources.sorted().joined(separator: ","), String(r.poster), r.seriesPoster ?? "-", String(r.created),
             r.genres.map(\.id).joined(separator: ","), r.families.joined(separator: ","), r.other.joined(separator: ","),
             r.runtime.map { String($0) } ?? "-", r.fsk.map(String.init) ?? "-", r.year.map(String.init) ?? "-",
             r.target.key].joined(separator: "|")
        }
    }

    /// Memory as it is against a rebuild.
    static func checkEqual(_ k: Catalog, _ location: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let (now, new) = try k.db.withLock { () throws -> ([TitleLine]?, [TitleLine]) in
            let now = k.titleMemory
            k.titleMemory = nil
            return (now, try k.lines())
        }
        let actual = try #require(now, "\(location): memory empty, so rebuilt instead of renewed", sourceLocation: sourceLocation)
        #expect(form(actual) == form(new), "\(location)", sourceLocation: sourceLocation)
    }

    static func number(_ k: Catalog, _ search: String) throws -> Int64 {
        let t = try #require(try k.titleSearch(search: search, status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
        return try #require(AccessGrant.number(t.id, prefix: "tit-"))
    }

    @Test func equalTheRebuild() async throws {
        try await withTempDirectory { v in
            let q = v + "/movies"
            try writeFile(q + "/Gattaca (1997).mkv", [1])
            try writeFile(q + "/Arrival (2016).mkv", [2])
            try writeFile(q + "/Blade Runner 2049 (2017).mkv", [3])
            try writeFile(q + "/Zodiac (2007).mkv", [4])
            let k = try Catalog(path: v + "/k.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            _ = try k.db.withLock { try k.lines() }

            // Identity: a new name moves the row in the order
            let gattaca = try Self.number(k, "gattaca")
            guard case .changed = try k.identityChange(gattaca, IdentityChange(wikidataId: .set("Q491800"), title: "Aaa Gattaca"),
                                                             ifEqual: nil, from: "test", now: 1) else { Issue.record("identity"); return }
            try Self.checkEqual(k, "identity")
            #expect(try k.db.withLock { try k.lines() }.first?.id == gattaca)

            // Metadata (as after a batch): genres, runtime, search words
            let arrival = try Self.number(k, "arrival")
            var m = MetadataRecord()
            m.genres = [.init(id: "Q471839", name: ["de": "Science-Fiction-Film", "en": "science fiction film"]),   // language-check: german-data
                        .init(id: "Q99999999", name: ["de": "Unbekanntes Genre"])]   // language-check: german-data
            m.runtime = 6960
            m.director = ["Denis Villeneuve"]
            try k.db.withLock {
                let s = try k.db.instruction("INSERT OR REPLACE INTO metadata (title, snapshot, data, fetched) VALUES (?, 'x', ?, 1)")
                s.bindTo(1, arrival); s.bindTo(2, try Catalog.json(m)); try s.done()
            }
            k.forget(title: [arrival])
            try Self.checkEqual(k, "metadata")
            #expect(try k.titleSearch(search: "villeneuve", status: [], kind: nil, series: nil, limit: 5, fromPoint: 0, reachable: [:]).total == 1)

            // Poster from the lookup
            try k.db.withLock {
                try k.db.run("INSERT OR REPLACE INTO lookup (title, snapshot, candidates, poster, checked) VALUES (\(arrival), 'x', '[]', 'https://example.org/p.jpg', 1)")
            }
            k.forget(title: [arrival])
            try Self.checkEqual(k, "poster")

            // New file: ingest creates a title, the row goes to its place
            try writeFile(q + "/Memento (2000).mkv", [5])
            try await k.ingest(Catalog.sources(off: [q]))
            try Self.checkEqual(k, "new title")

            // Deleted title drops out, unknown number changes nothing
            let zodiac = try Self.number(k, "zodiac")
            try k.db.withLock { try k.db.run("DELETE FROM title WHERE id = \(zodiac)") }
            k.forget(title: [zodiac, 999_999])
            try Self.checkEqual(k, "deleted")
            #expect(try k.db.withLock { try k.lines() }.contains { $0.id == zodiac } == false)
        }
    }

    @Test func insertionPoint() {
        func line(_ id: Int64, _ name: String) -> TitleLine {
            TitleLine(id: id, kind: .movie, identity: Identity(title: name, status: .suggestion), sort: Search.sort(name),
                       target: TitleSearch.SearchForm(title: name), sources: [])
        }
        let z = [line(1, "Alien"), line(5, "Brazil"), line(3, "Brazil"), line(2, "Casablanca")].sorted(by: Catalog.before)
        #expect(z.map(\.id) == [1, 3, 5, 2])
        #expect(Catalog.insertionPoint(z, line(4, "Brazil")) == 2)
        #expect(Catalog.insertionPoint(z, line(9, "Aaa")) == 0)
        #expect(Catalog.insertionPoint(z, line(9, "Zz")) == 4)
        #expect(Catalog.insertionPoint([], line(9, "Zz")) == 0)
    }
}
