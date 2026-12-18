@testable import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import Testing

/// Demo metadata, filters, sorting and `GET /genres` in the example server (as in protocol/openapi.yaml).
@Suite("Metadata and filters")
struct MetadataTests {
    let r = ExampleRest(catalog: Catalog(), token: "secret")

    func fetch(_ path: String, header: [String: String] = [:]) async -> HTTPResponse {
        await r.process(HTTPRequest(method: "GET", path: path, header: header.merging(["Authorization": "Bearer secret"]) { a, _ in a }))
    }

    func ids(_ query: String) async throws -> [String] {
        let a = await fetch("/api/v2/titles?" + query)
        #expect(a.status == 200, "\(query)")
        return try JSONValue.readInto(a.body ?? Data()).asValue(SearchResult.self).items.map(\.id)
    }

    @Test func detailPerLanguage() async throws {
        let de = try JSONValue.readInto(await fetch("/api/v2/titles/tit-0001").body ?? Data()).asValue(Title.self)
        #expect(de.metadata?.textLanguage == "ger" && de.metadata?.genres?.contains("Horrorfilm") == true && de.metadata?.fsk == 18)
        let en = await fetch("/api/v2/titles/tit-0001", header: ["Accept-Language": "en-US,en;q=0.9"])
        #expect(en.headerLine("Vary") == "Accept-Language")
        let t = try JSONValue.readInto(en.body ?? Data()).asValue(Title.self)
        #expect(t.metadata?.textLanguage == "eng" && t.metadata?.genres?.contains("horror film") == true)
        #expect(try JSONValue.readInto(await fetch("/api/v2/titles/tit-0002?language=eng").body ?? Data()).asValue(Title.self).metadata?.episodeDescription?.contains("demo") == true)
        #expect(await fetch("/api/v2/titles/tit-0001?language=fr").status == 400)
    }

    @Test func filterAndSort() async throws {
        #expect(try await ids("genre=Q200092") == ["tit-0001"])
        #expect(try await ids("genre=filmdrama") == ["tit-0002", "tit-0003"])
        #expect(try await ids("genre=drama") == ["tit-0002", "tit-0003"])
        #expect(try await ids("genre=Science%20Fiction") == ["tit-0001"])
        #expect(try await ids("fsk=16") == ["tit-0002", "tit-0003"])
        #expect(try await ids("year_from=2011&year_to=2011").count == 3)
        #expect(try await ids("sort=-runtime").prefix(3) == ["tit-0001", "tit-0002", "tit-0003"])
        #expect(try await ids("search=dinklage") == ["tit-0002", "tit-0003"])   // cast, episodes by season and episode
        let reason = try JSONValue.readInto(await fetch("/api/v2/titles?search=dinklage").body ?? Data()).asValue(SearchResult.self).items.map(\.matchReason)
        #expect(reason == [.cast, .cast])
        for wrong in ["fsk=7", "year_from=11", "sort=rating", "year_from=2012&year_to=2011"] {
            #expect(await fetch("/api/v2/titles?" + wrong).status == 400, "\(wrong)")
        }
        let short = try JSONValue.readInto(await fetch("/api/v2/titles?search=divide").body ?? Data()).asValue(SearchResult.self).items.first
        #expect(short?.genres == ["Horror", "Science-Fiction"] && short?.runtime == 6720)
    }

    @Test func genresWithCounters() async throws {
        let g = try JSONValue.readInto(await fetch("/api/v2/genres?language=en").body ?? Data()).asValue(GenreList.self)
        #expect(g.language == "eng" && g.items.map(\.id) == ["drama", "fantasy", "horror", "science-fiction"])
        #expect(g.items.first { $0.id == "horror" } == Genre(id: "horror", name: "Horror", count: 1, genres: [Genre(id: "Q200092", name: "horror film", count: 1)]))
        let de = try JSONValue.readInto(await fetch("/api/v2/genres").body ?? Data()).asValue(GenreList.self)
        #expect(de.items.last?.name == "Science-Fiction" && de.items.first?.genres?.first?.name == "Filmdrama")
    }
}

/// `?available=` and `available_reason` in the example server (server session 21, like the server).
@Suite("Availability in the example server")
struct AvailableExampleTests {
    @Test func filterAndReason() async throws {
        let k = Catalog()
        let r = ExampleRest(catalog: k, token: "secret")
        func list(_ q: String) async throws -> (Int, [TitleSummary]) {
            let a = await r.process(HTTPRequest(method: "GET", path: "/api/v2/titles?" + q, header: ["Authorization": "Bearer secret"]))
            guard a.status == 200 else { return (a.status, []) }
            return (a.status, try JSONValue.readInto(a.body ?? Data()).asValue(SearchResult.self).items)
        }
        let all = try await list("limit=100").1
        let n0 = try await list("available=false").1, j0 = try await list("available=true").1
        #expect(n0.isEmpty && j0.count == all.count)
        let wrong = try await list("available=maybe").0
        #expect(wrong == 400)

        await k.notAvailable(source: "qu-lakeside", copied: ["tit-0001"])
        let no = try await list("available=false").1
        #expect(no.contains { $0.id == "tit-0001" && $0.availableReason == "being_copied" })
        #expect(no.filter { $0.id != "tit-0001" }.allSatisfy { $0.availableReason == "source_unreachable" } && no.count > 1,
                "\(no.map { ($0.id, $0.availableReason ?? "-") })")
        let yes = try await list("available=true").1
        #expect(yes.allSatisfy { $0.available && $0.availableReason == nil } && yes.count + no.count == all.count)
    }
}

extension Catalog {
    func notAvailable(source: String, copied: Set<String>) {
        if let i = sources.firstIndex(where: { $0.id == source }) { sources[i].reachable = false }
        beingCopied = copied
    }
}
