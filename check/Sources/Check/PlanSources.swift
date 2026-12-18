import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Check {
    /// S54 (server session 16): the continuation is called `after` (`next` as a parameter gives 400 instead of
    /// silently the first page), `GET /sources` with the IDs from `Location.source_id`, filter
    /// `conversion` of the title list (every hit carries the state). Read-only.
    func s54() async throws {
        let t = try token()
        // Continuation
        let first = try await client.request("GET", "/titles?limit=1", token: t)
        let page = try decode(SearchResult.self, first, "GET /titles?limit=1")
        if let w = page.next {
            let wrong = try await client.request("GET", "/titles?limit=1&next=\(w)", token: t)
            if wrong.status == 200, let s = try? WireProtocol.decoder.decode(SearchResult.self, from: wrong.data), s.items.first?.id == page.items.first?.id {
                messages.append("GET /titles?next=\(w): 200 with the first page; the parameter is called after, so a client does not notice the mistake (400 expected)")
            } else {
                check(wrong.status == 400, "GET /titles?next=\(w): status \(wrong.status) instead of 400")
            }
            let second = try decode(SearchResult.self, try await client.request("GET", "/titles?limit=1&after=\(w)", token: t), "GET /titles?after=\(w)")
            check(second.items.first?.id != page.items.first?.id, "GET /titles?after=\(w): the first page again")
        } else {
            k.hints.append("S54: only one title, continuation not checkable")
        }

        // Sources
        let q = try await client.request("GET", "/sources", token: t)
        if q.status == 404 {
            messages.append("GET /sources: 404 (described in openapi.yaml)")
        } else if check(q.status == 200, "GET /sources: status \(q.status) instead of 200") {
            json(q, "GET /sources")
            let sources = try decode(Listing<Source>.self, q, "GET /sources").items
            check(!sources.isEmpty, "GET /sources: empty")
            let ids = Set(sources.map(\.id))
            if let earliest = page.items.first {
                let v = try decode(Title.self, try await client.request("GET", "/titles/\(earliest.id)", token: t), "GET /titles/\(earliest.id)")
                for o in v.variants.flatMap(\.locations) where !ids.contains(o.sourceId) {
                    messages.append("\(earliest.id): location \(o.id) with source_id \(o.sourceId) that GET /sources does not name")
                }
            }
            if let one = sources.first {
                let e = try await client.request("GET", "/sources/\(one.id)", token: t)
                if check(e.status == 200, "GET /sources/\(one.id): status \(e.status) instead of 200") {
                    check(try decode(Source.self, e, "GET /sources/\(one.id)").id == one.id, "GET /sources/\(one.id): different id")
                }
            }
            problem(try await client.request("GET", "/sources/qu-nonexistent-check", token: t), 404, "not_found", "GET /sources/qu-nonexistent-check")
            k.hints.append("S54: \(sources.count) sources (\(sources.map { "\($0.id) \($0.reachable ? "reachable" : "not reachable"), \($0.files ?? 0) files" }.joined(separator: "; ")))")
        }

        // Filter conversion
        let u = try await client.request("GET", "/titles?conversion=possible&limit=500", token: t)
        if u.status == 400 {
            messages.append("GET /titles?conversion=possible: 400 (filter unknown)")
            return
        }
        guard check(u.status == 200, "GET /titles?conversion=possible: status \(u.status) instead of 200") else { return }
        let possible = try decode(SearchResult.self, u, "GET /titles?conversion=possible")
        let wrong = possible.items.filter { $0.conversion != .possible }
        check(wrong.isEmpty, "GET /titles?conversion=possible: \(wrong.count) hits with a different state (\(wrong.prefix(3).map { "\($0.id) \($0.conversion?.rawValue ?? "without")" }.joined(separator: ", ")))")
        problem(try await client.request("GET", "/titles?conversion=soon", token: t), 400, "invalid_request", "GET /titles?conversion=soon")
        var numbers: [String] = ["\(possible.total ?? possible.items.count) possible"]
        for s in [ConversionStatus.waiting, .running, .done] {
            let a = try await client.request("GET", "/titles?conversion=\(s.rawValue)&limit=500", token: t)
            guard a.status == 200, let l = try? WireProtocol.decoder.decode(SearchResult.self, from: a.data) else { continue }
            check(l.items.allSatisfy { $0.conversion == s }, "GET /titles?conversion=\(s.rawValue): hits with a different state")
            numbers.append("\(l.total ?? l.items.count) \(s.rawValue)")
        }
        k.hints.append("S54: DVD titles by conversion: \(numbers.joined(separator: ", "))")
    }
}

extension Check {
    /// S59 (server session 21): title list with `?available=true|false`. Every hit carries the requested
    /// state, the unavailable ones a known `available_reason`, the available ones none; both parts together
    /// make up the whole list. Other values `400`. Read-only.
    func s59() async throws {
        let t = try token()
        let yes = try await client.request("GET", "/titles?available=true&limit=500", token: t)
        if yes.status == 400 { throw Skip(reason: "server does not know the filter available (400)") }
        guard check(yes.status == 200, "GET /titles?available=true: status \(yes.status) instead of 200") else { return }
        let no = try await client.request("GET", "/titles?available=false&limit=500", token: t)
        guard check(no.status == 200, "GET /titles?available=false: status \(no.status) instead of 200") else { return }
        json(no, "GET /titles?available=false")
        let l = try decode(SearchResult.self, yes, "GET /titles?available=true")
        let n = try decode(SearchResult.self, no, "GET /titles?available=false")
        let all = try decode(SearchResult.self, try await client.request("GET", "/titles?limit=1", token: t), "GET /titles?limit=1")

        let yesWrong = l.items.filter { !$0.available || $0.availableReason != nil }
        check(yesWrong.isEmpty, "GET /titles?available=true: \(yesWrong.count) hits not available or with a reason (\(yesWrong.prefix(3).map(\.id).joined(separator: ", ")))")
        let noWrong = n.items.filter { $0.available }
        check(noWrong.isEmpty, "GET /titles?available=false: \(noWrong.count) hits available (\(noWrong.prefix(3).map(\.id).joined(separator: ", ")))")
        let withoutReason = n.items.filter { !TitleSummary.availableReasons.contains($0.availableReason ?? "") }
        check(withoutReason.isEmpty, "GET /titles?available=false: \(withoutReason.count) hits without a known available_reason (\(withoutReason.prefix(3).map { "\($0.id) \($0.availableReason ?? "without")" }.joined(separator: ", ")))")
        check(Set(l.items.map(\.id)).isDisjoint(with: n.items.map(\.id)), "GET /titles?available=: title in both parts")
        if let a = all.total, let x = l.total, let y = n.total {
            check(x + y == a, "GET /titles?available=: \(x) + \(y) titles, the list has \(a)")
        }
        problem(try await client.request("GET", "/titles?available=maybe", token: t), 400, "invalid_request", "GET /titles?available=maybe")
        var reasons: [String: Int] = [:]
        for e in n.items { reasons[e.availableReason ?? "without", default: 0] += 1 }
        k.hints.append("S59: \(l.total ?? l.items.count) available, \(n.total ?? n.items.count) not" +
                          (reasons.isEmpty ? "" : " (\(reasons.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")))"))
    }
}
