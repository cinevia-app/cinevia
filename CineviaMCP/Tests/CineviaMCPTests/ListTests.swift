@testable import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import Testing

/// Watchlist in the example server as on the server (`/lists/watchlist`, `watchlisted` in `GET /titles`).
@Suite("Watchlist")
struct ListTests {
    let r = ExampleRest(catalog: Catalog(), token: "secret")

    func call(_ method: String, _ path: String) async -> HTTPResponse {
        await r.process(HTTPRequest(method: method, path: path, header: ["Authorization": "Bearer secret"]))
    }

    @Test func addReadRemove() async throws {
        let path = "/api/v2/lists/watchlist/tit-0002"
        #expect(await call("GET", path).status == 404)
        let a = await call("PUT", path)
        #expect(a.status == 201)
        let e = try JSONValue.readInto(a.body ?? Data()).asValue(ListItem.self)
        #expect(e.titleId == "tit-0002" && e.list == "watchlist")
        #expect(await call("PUT", path).status == 200)
        let title = try JSONValue.readInto(await call("GET", "/api/v2/titles?limit=50").body ?? Data()).asValue(SearchResult.self).items
        #expect(title.filter { $0.watchlisted == true }.map(\.id) == ["tit-0002"] && title.allSatisfy { $0.watchlisted != nil })
        let list = try JSONValue.readInto(await call("GET", "/api/v2/lists/watchlist").body ?? Data()).asValue(Listing<ListItem>.self)
        #expect(list.items.map(\.titleId) == ["tit-0002"] && list.items.first?.title?.watchlisted == true)
        let unknown = await call("GET", "/api/v2/lists/favorites")
        #expect(unknown.status == 404 && (try? JSONValue.readInto(unknown.body ?? Data()).asValue(Problem.self))?.detailCode == "list_unknown")
        #expect(await call("PUT", "/api/v2/lists/watchlist/tit-9999").status == 404)
        #expect(await call("DELETE", path).status == 204)
        #expect(await call("GET", path).status == 404)
    }

    /// App session: the detail view carries `watchlisted` (with token), the ETag `.g`; If-Match with it is valid.
    @Test func bookmarkedInTheDetailView() async throws {
        func detail() async throws -> (Title, String) {
            let a = await call("GET", "/api/v2/titles/tit-0003")
            let etag = a.header.first { $0.0.lowercased() == "etag" }?.1 ?? ""
            return (try JSONValue.readInto(a.body ?? Data()).asValue(Title.self), etag)
        }
        let (before, e1) = try await detail()
        #expect(before.watchlisted == false && !e1.hasSuffix(".g\""))
        #expect(await call("PUT", "/api/v2/lists/watchlist/tit-0003").status == 201)
        let (after, e2) = try await detail()
        #expect(after.watchlisted == true && e2.hasSuffix(".g\"") && e2 != e1)
        #expect(ExampleRest.withoutBookmarked(e2) == e1)
        // without a demo folder the example server names no images
        #expect(after.images == nil)
    }
}
