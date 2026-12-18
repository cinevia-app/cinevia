import CineviaProtocol
import Foundation

/// S47: metadata per title in `GET /titles/{id}` (language via `language` and `Accept-Language`).
/// S48: filters and sorting in `GET /titles` and `GET /genres` with counts.
/// Both SHOULD; skipped without metadata in the catalog (no reconciliation, no IDs).
extension Check {
    /// First title of the sample with metadata (summary with `genres`), otherwise nil. The sample puts the first
    /// title with genres in the whole catalog first (up to run 64: only among the first 100).
    func titleWithMetadata() async throws -> TitleSummary? {
        try await sample().first { ($0.genres ?? []).isEmpty == false }
    }

    func s47() async throws {
        let t = try token()
        guard let short = try await titleWithMetadata() else { throw Skip(reason: "no title with metadata (genres) in the catalog") }
        let path = "/titles/\(short.id)"
        let a = try await client.request("GET", path + "?language=de", token: t)
        guard check(a.status == 200, "GET \(path)?language=de: status \(a.status)") else { return }
        let de = try decode(Title.self, a, "GET /titles/{id}?language=de")
        guard let m = de.metadata else { check(false, "\(short.id): genres in the summary, but no metadata in the title"); return }
        check(m.textLanguage == "ger", "language=de: text_language \(m.textLanguage ?? "-") instead of ger")
        if let f = m.families {
            // summary: families in the text language, then genres without a family
            let names = f.filter { $0.id != GenreFamilies.miscellaneous }.map(\.name)
            check(Array((short.genres ?? []).prefix(names.count)) == names, "genres of the summary \(short.genres ?? []) do not start with the families \(names)")
            for x in f { if let expected = GenreFamilies.family(x.id)?.de { check(x.name == expected, "family \(x.id): name \(x.name) instead of \(expected)") } }
        } else {
            check(m.genres == short.genres, "genres in the title \(m.genres ?? []) and in the summary \(short.genres ?? []) differ")
        }
        if let ids = m.genreIds { check(ids.count == (m.genres ?? []).count, "genre_ids (\(ids.count)) and genres (\(m.genres?.count ?? 0)) differ in length") }
        if let b = m.cast { check(b.count <= 10, "cast with \(b.count) instead of at most 10") }
        if let f = m.fsk { check([0, 6, 12, 16, 18].contains(f), "fsk \(f) is not an FSK level") }
        if let d = m.releaseDate {
            check(d.range(of: #"^\d{4}(-\d{2}-\d{2})?$"#, options: .regularExpression) != nil, "release_date \(d) not YYYY or YYYY-MM-DD")
        }
        if let i = m.imdbId { check(i.hasPrefix("tt") && i.dropFirst(2).allSatisfy(\.isNumber), "imdb_id \(i) not tt<digits>") }
        if let l = m.runtime { check(l > 0, "runtime \(l) not positive") }
        if let s = m.language { check(LanguageCode.normalize(s) == s && s.count == 3, "language \(s) not ISO 639-2/B") }
        // English via the parameter and via Accept-Language
        let b = try await client.request("GET", path + "?language=eng", token: t)
        let en = try? WireProtocol.decoder.decode(Title.self, from: b.data)
        check(b.status == 200 && en?.metadata?.textLanguage == "eng", "language=eng: status \(b.status), text_language \(en?.metadata?.textLanguage ?? "-") instead of eng")
        for x in en?.metadata?.families ?? [] {
            if let expected = GenreFamilies.family(x.id)?.en { check(x.name == expected, "language=eng: family \(x.id) is named \(x.name) instead of \(expected)") }
        }
        let c = try await client.request("GET", path, header: ["Accept-Language": "en-US,en;q=0.9,de;q=0.5"], token: t)
        let al = try? WireProtocol.decoder.decode(Title.self, from: c.data)
        check(al?.metadata?.textLanguage == "eng", "Accept-Language en-US: text_language \(al?.metadata?.textLanguage ?? "-") instead of eng")
        let d = try await client.request("GET", path + "?language=xx", token: t)
        problem(d, 400, "invalid_request", "language=xx")
        k.hints.append("S47: \(short.id) with \(m.genres?.count ?? 0) genres, sources \((m.sources ?? []).joined(separator: ", "))")
    }

    func s48() async throws {
        let t = try token()
        let g = try await client.request("GET", "/genres", token: t)
        if g.status == 404, (try? WireProtocol.decoder.decode(Problem.self, from: g.data))?.detailCode == "path_unknown" {
            throw Skip(reason: "server does not know /genres")
        }
        guard check(g.status == 200, "GET /genres: status \(g.status)") else { return }
        json(g, "GET /genres")
        let list = try decode(GenreList.self, g, "GET /genres")
        check(list.items.allSatisfy { $0.count >= 1 }, "genre with count < 1")
        // with families, `other` always comes last (Pi 2026-11-09: 81 after documentary 1)
        let sorted = list.items.filter { $0.id != GenreFamilies.miscellaneous }
        check(zip(sorted, sorted.dropFirst()).allSatisfy { $0.count >= $1.count }, "genres not sorted by count descending")
        guard let first = list.items.first else { throw Skip(reason: "no genres in the catalog") }
        // genre=<id>: exactly count titles, all with the name in genres
        let a = try await client.request("GET", "/titles?limit=500&language=de&genre=" + first.id, token: t)
        let e = try decode(SearchResult.self, a, "GET /titles?genre=")
        check(e.total == first.count, "genre=\(first.id): \(e.total ?? -1) titles instead of count \(first.count)")
        check(e.items.allSatisfy { ($0.genres ?? []).contains(first.name) }, "genre=\(first.id): title without \(first.name) in genres")
        if list.items.contains(where: { $0.genres != nil }) { try await families(list, t) }
        // year_from/year_to and sorting
        let j = try await client.request("GET", "/titles?limit=500&year_from=1900&year_to=2100&sort=-year", token: t)
        let years = (try decode(SearchResult.self, j, "GET /titles?year_from&sort=-year")).items.map { $0.year ?? -1 }
        check(!years.contains(-1), "year_from/year_to: title without year in the response")
        check(zip(years, years.dropFirst()).allSatisfy { $0 >= $1 }, "sort=-year not descending: \(years.prefix(8))")
        let l = try await client.request("GET", "/titles?limit=500&sort=runtime", token: t)
        let runtimes = (try decode(SearchResult.self, l, "GET /titles?sort=runtime")).items.compactMap(\.runtime)
        check(zip(runtimes, runtimes.dropFirst()).allSatisfy { $0 <= $1 }, "sort=runtime not ascending")
        // fsk=18 excludes titles without FSK; invalid values give 400
        for (q, was) in [("fsk=7", "fsk=7"), ("sort=rating", "sort=rating"), ("year_from=2010&year_to=2000", "year_from after year_to"), ("year_from=99", "year_from=99")] {
            problem(try await client.request("GET", "/titles?" + q, token: t), 400, "invalid_request", was)
        }
        k.hints.append("S48: \(list.items.count) genres, most frequent \(first.name) (\(first.count))")
    }

    /// Genre families (`genres` per entry): `other` last, names per language, filter by name and Q-ID.
    func families(_ list: GenreList, _ t: String) async throws {
        let e = list.items
        if let i = e.firstIndex(where: { $0.id == GenreFamilies.miscellaneous }) { check(i == e.count - 1, "other is not last") }
        for f in e {
            if let expected = GenreFamilies.family(f.id)?.de { check(f.name == expected, "family \(f.id): name \(f.name) instead of \(expected)") }
            for g in f.genres ?? [] { check(g.count >= 1 && g.count <= f.count, "\(f.id)/\(g.id): count \(g.count) outside 1...\(f.count)") }
        }
        let en = try decode(GenreList.self, try await client.request("GET", "/genres?language=en", token: t), "GET /genres?language=en")
        check(en.language == "eng" && en.items.map(\.id) == e.map(\.id), "language=en: other families or language \(en.language)")
        for f in en.items { if let expected = GenreFamilies.family(f.id)?.en { check(f.name == expected, "language=en: \(f.id) is named \(f.name) instead of \(expected)") } }
        guard let first = e.first(where: { $0.id != GenreFamilies.miscellaneous }), let family = GenreFamilies.family(first.id) else { return }
        // filter by the English name of the family and by the Q-ID of a genre in it
        let byName = try decode(SearchResult.self, try await client.request("GET", "/titles?limit=1&genre=" + (family.en.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? family.en), token: t), "GET /titles?genre=<name en>")
        check(byName.total == first.count, "genre=\(family.en): \(byName.total ?? -1) titles instead of \(first.count)")
        if let g = first.genres?.first {
            let byId = try decode(SearchResult.self, try await client.request("GET", "/titles?limit=1&genre=" + g.id, token: t), "GET /titles?genre=<Q-ID>")
            check(byId.total == g.count, "genre=\(g.id): \(byId.total ?? -1) titles instead of \(g.count)")
        }
    }
}
