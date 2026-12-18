import CineviaProtocol
import Foundation

/// S44: movies that may be the same (`ReviewList.duplicates`,
/// `POST /review/duplicates`). Decides nothing: only the shape of the groups and rejected requests,
/// so that a real catalog stays untouched.
extension Check {
    func s44() async throws {
        let t = try token()
        let a = try await client.request("GET", "/review", token: t)
        guard check(a.status == 200, "GET /review: status \(a.status) instead of 200") else { return }
        let l = try decode(ReviewList.self, a, "GET /review")
        guard let groups = l.duplicates else { throw Skip(reason: "review list without duplicates") }
        var watched = Set<String>()
        for g in groups {
            let location = "group \(g.title.map(\.id).joined(separator: "/"))"
            check(g.title.count >= 2, "\(location): fewer than two titles")
            check(!g.reason.isEmpty, "\(location): reason empty")
            check(g.title.allSatisfy { $0.kind == .movie && $0.series == nil }, "\(location): not only movies without series")
            for x in g.title {
                check(watched.insert(x.id).inserted, "\(x.id) in several groups")
            }
            if let tmdb = g.tmdbId {
                check(g.title.contains { $0.tmdbId == tmdb }, "\(location): no title with tmdb_id \(tmdb)")
                check(g.title.allSatisfy { $0.tmdbId == nil || $0.tmdbId == tmdb }, "\(location): title with a different tmdb_id")
            }
            let years = Set(g.title.compactMap(\.year))
            check(years.count <= 1, "\(location): different years \(years.sorted())")
        }
        // With title= only the groups of this title
        if let x = groups.first?.title.last {
            let b = try await client.request("GET", "/review?title=\(x.id)", token: t)
            if check(b.status == 200, "GET /review?title=\(x.id): status \(b.status)") {
                let lb = try decode(ReviewList.self, b, "GET /review?title=")
                check(lb.duplicates?.allSatisfy { $0.title.contains { $0.id == x.id } } ?? true, "?title=\(x.id) returns other groups")
                check(lb.duplicates?.isEmpty == false, "?title=\(x.id) without its own group")
            }
        }
        // Rejected decisions (change nothing)
        var title = groups.first?.title.first?.id ?? ""
        if title.isEmpty { title = try await firstTitle() }
        func post(_ text: String) async throws -> Response {
            try await client.request("POST", "/review/duplicates", json: Data(text.utf8), token: t)
        }
        let wrong = try await post(#"{"title": ["\#(title)", "\#(title)"], "decision": "maybe"}"#)
        if wrong.status == 404, Self.pathMissing(wrong) {
            check(false, "POST /review/duplicates missing (404), although the review list contains duplicates")
            return
        }
        check(wrong.status == 400, "decision maybe: status \(wrong.status) instead of 400")
        let one = try await post(#"{"title": ["\#(title)"], "decision": "separated"}"#)
        check(one.status == 400, "only one title: status \(one.status) instead of 400")
        let foreign = try await post(#"{"title": ["tit-999999999", "\#(title)"], "decision": "separated"}"#)
        check(foreign.status == 404, "unknown title: status \(foreign.status) instead of 404")
        let without = try await client.request("POST", "/review/duplicates", json: Data(#"{"title": [], "decision": "separated"}"#.utf8))
        check(without.status == 401, "without token: status \(without.status) instead of 401")
    }
}
