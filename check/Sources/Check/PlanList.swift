import CineviaProtocol
import Foundation

/// S49: Watchlist per account (`/lists/watchlist`, `watchlisted` in `GET /titles`). Restores the state at the end:
/// a title that was not on the list before is not on it afterwards either.
extension Check {
    func s49() async throws {
        let t = try token()
        let l = try await client.request("GET", "/lists/watchlist", token: t)
        if l.status == 404, (try? WireProtocol.decoder.decode(Problem.self, from: l.data))?.detailCode == "path_unknown" {
            throw Skip(reason: "server does not know /lists/watchlist")
        }
        guard check(l.status == 200, "GET /lists/watchlist: status \(l.status)") else { return }
        json(l, "GET /lists/watchlist")
        let before = try decode(Listing<ListItem>.self, l, "GET /lists/watchlist")
        let watchlisted = Set(before.items.map(\.titleId))
        guard let title = try await allTitle().first(where: { !watchlisted.contains($0.id) }) else {
            throw Skip(reason: "no title that is not already on the watchlist")
        }
        let path = "/lists/watchlist/\(title.id)"
        let a = try await client.request("PUT", path, token: t)
        if a.status == 403 { throw Skip(reason: "token without permission play") }
        guard check(a.status == 201, "PUT \(path): status \(a.status) instead of 201") else { return }
        let e = try decode(ListItem.self, a, "PUT \(path)")
        check(e.titleId == title.id && e.list == "watchlist", "PUT: entry \(e.titleId)/\(e.list)")
        // second PUT: 200, the timestamp stays
        let b = try await client.request("PUT", path, token: t)
        let e2 = try? WireProtocol.decoder.decode(ListItem.self, from: b.data)
        check(b.status == 200 && e2?.addedAt == e.addedAt, "second PUT: status \(b.status), timestamp \(e2?.addedAt ?? "-") instead of \(e.addedAt)")
        check(try await client.request("GET", path, token: t).status == 200, "GET \(path) after PUT not 200")
        let list = try decode(Listing<ListItem>.self, try await client.request("GET", "/lists/watchlist", token: t), "GET /lists/watchlist")
        check(list.items.first?.titleId == title.id, "GET /lists/watchlist: newest entry \(list.items.first?.titleId ?? "-") instead of \(title.id)")
        check(list.items.first?.title?.id == title.id, "GET /lists/watchlist: entry without the title summary")
        let search = try decode(SearchResult.self, try await client.request("GET", "/titles?limit=500", token: t), "GET /titles")
        if let k = search.items.first(where: { $0.id == title.id }) {
            check(k.watchlisted == true, "GET /titles: \(title.id) with watchlisted \(k.watchlisted.map(String.init) ?? "-") instead of true")
        }
        problem(try await client.request("GET", "/lists/check-unknown", token: t), 404, "not_found", "unknown list")
        // remove, a second time also 204
        check(try await client.request("DELETE", path, token: t).status == 204, "DELETE \(path) not 204")
        check(try await client.request("GET", path, token: t).status == 404, "GET \(path) after DELETE not 404")
        check(try await client.request("DELETE", path, token: t).status == 204, "second DELETE \(path) not 204")
        k.hints.append("S49: \(title.id) added and removed again, watchlist had \(watchlisted.count) entries before")
    }
}
