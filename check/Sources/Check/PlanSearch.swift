import CineviaProtocol
import Foundation

extension Check {
    /// S63 (server session 30): tolerant and ordered search. Takes a movie from `GET /titles` (a word of at least
    /// five letters, with a year) and searches for it in full, upper case with punctuation, as a prefix, with a
    /// typo and with a wrong year; plus umlauts (ae for a-umlaut, and without the dots) if a title has any,
    /// and a name from the cast if the metadata names one. Checks `match_reason`, the order (relevance falls,
    /// whole title before prefix before words before partial word before typo before content) and that
    /// without `search` no reason is given. Read-only.
    func s63() async throws {
        let t = try token()
        let a = try await client.request("GET", "/titles?limit=200", token: t)
        guard check(a.status == 200, "GET /titles: \(a.status)") else { return }
        let all = try decode(SearchResult.self, a, "GET /titles").items
        check(all.allSatisfy { $0.matchReason == nil }, "match_reason without search")

        func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        func ascii(_ w: String) -> Bool { w.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.letters.contains($0) } }
        guard let movie = all.first(where: { e in e.kind == .movie && e.year != nil && words(e.title).contains { $0.count >= 5 && ascii($0) } }),
              let year = movie.year else {
            throw Skip(reason: "no movie with a year and a word of at least five letters among \(all.count) titles")
        }
        let word = words(movie.title).filter { $0.count >= 5 && ascii($0) }.max { $0.count < $1.count }!

        let order: [MatchReason] = [.title, .titleStart, .titleWords, .titlePartial, .typo, .content]
        func search(_ text: String) async throws -> [TitleSummary] {
            let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
            let a = try await client.request("GET", "/titles?search=\(q)&limit=200", token: t)
            guard check(a.status == 200, "search=\(text): \(a.status)") else { return [] }
            let e = try decode(SearchResult.self, a, "GET /titles?search").items
            check(e.allSatisfy { $0.matchReason != nil && $0.relevance != nil }, "search=\(text): entry without match_reason or relevance")
            check(zip(e, e.dropFirst()).allSatisfy { ($0.relevance ?? 0) >= ($1.relevance ?? 0) }, "search=\(text): relevance rises")
            let levels = e.compactMap { x in x.matchReason.flatMap { order.firstIndex(of: $0) } }
            check(levels == levels.sorted(), "search=\(text): order \(e.compactMap(\.matchReason?.rawValue))")
            return e
        }
        func reason(_ e: [TitleSummary]) -> String { e.first { $0.id == movie.id }?.matchReason?.rawValue ?? "missing" }

        var note: [String] = []
        // Whole title, also upper case and with punctuation
        let whole = try await search(movie.title)
        check(reason(whole) == "title" && whole.first?.matchReason == .title, "search=\(movie.title): \(reason(whole)), first \(whole.first?.matchReason?.rawValue ?? "-")")
        let loud = try await search(movie.title.uppercased() + "!")
        check(reason(loud) == "title", "search=\(movie.title.uppercased())!: \(reason(loud))")
        // Prefix with year
        let start = String(word.prefix(4)) + " \(year)"
        let a2 = try await search(start)
        check([MatchReason.title, .titleStart, .titleWords].map(\.rawValue).contains(reason(a2)), "search=\(start): \(reason(a2))")
        // Typo: two neighbors in the middle swapped
        var z = Array(word.lowercased())
        var i = z.count / 2 - 1
        while i + 1 < z.count, z[i] == z[i + 1] { i += 1 }
        if i + 1 < z.count {
            z.swapAt(i, i + 1)
            let typoQuery = String(z) + " \(year)"
            let a3 = try await search(typoQuery)
            check(reason(a3) == "typo", "search=\(typoQuery): \(reason(a3))")
            note.append("typo \(String(z))")
        }
        // Year as a filter: not included with a different year, included with the right one
        let wrong = year == 2100 ? year - 1 : year + 1
        if !movie.title.contains(String(wrong)) {
            let a4 = try await search("\(movie.title) \(wrong)")
            check(!a4.contains { $0.id == movie.id }, "search=\(movie.title) \(wrong): movie from \(year) despite a different year")
            let a5 = try await search("\(movie.title) \(year)")
            check(reason(a5) == "title", "search=\(movie.title) \(year): \(reason(a5))")
        }
        // Umlauts: a-umlaut = ae = a
        if let u = all.first(where: { $0.title.contains { "äöüÄÖÜ".contains($0) } }) { // language-check: german-data
            let ae = u.title.replacing("ä", with: "ae").replacing("ö", with: "oe").replacing("ü", with: "ue") // language-check: german-data
                .replacing("Ä", with: "Ae").replacing("Ö", with: "Oe").replacing("Ü", with: "Ue") // language-check: german-data
            let without = u.title.replacing("ä", with: "a").replacing("ö", with: "o").replacing("ü", with: "u") // language-check: german-data
                .replacing("Ä", with: "A").replacing("Ö", with: "O").replacing("Ü", with: "U") // language-check: german-data
            for s in [ae, without] {
                let e = try await search(s)
                check(e.first { $0.id == u.id }?.matchReason == .title, "search=\(s): \(e.first { $0.id == u.id }?.matchReason?.rawValue ?? "missing") instead of title")
            }
            note.append("umlauts on \(u.id)")
        }
        // Cast, if the metadata names one
        for candidate in all.prefix(30) {
            let d = try await client.request("GET", "/titles/\(candidate.id)", token: t)
            guard d.status == 200, let title = try? WireProtocol.decoder.decode(Title.self, from: d.data),
                  let name = title.metadata?.cast?.first, let lastName = words(name).last, lastName.count >= 4,
                  !words(candidate.title).contains(where: { $0.lowercased() == lastName.lowercased() }) else { continue }
            let e = try await search(lastName)
            let g = e.first { $0.id == candidate.id }?.matchReason
            check(g != nil, "search=\(lastName): \(candidate.id) with cast member \(name) missing")
            note.append("cast \(lastName): \(g?.rawValue ?? "missing")")
            break
        }
        k.hints.append("S63: \(movie.id) \"\(movie.title)\" (\(year)), \(whole.count) hits for the title; " + note.joined(separator: ", "))
    }
}
