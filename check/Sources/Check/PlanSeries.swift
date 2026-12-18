import CineviaProtocol
import Foundation

/// S43: series from the episodes (`GET /series`, `GET /series/{id}/episodes`), docs/offen.md addendum b.
extension Check {
    /// How many series S43 compares with their episodes.
    static let seriesProbe = 5

    func s43() async throws {
        let t = try token()
        let a = try await client.request("GET", "/series?limit=500", token: t)
        if a.status == 404 { throw Skip(reason: "server does not offer GET /series") }
        guard check(a.status == 200, "GET /series: status \(a.status) instead of 200") else { return }
        json(a, "GET /series")
        let l = try decode(SeriesList.self, a, "series list")
        check(l.total == nil || l.total == l.items.count || l.next != nil, "total \(l.total ?? 0) with \(l.items.count) entries without next")
        check(Set(l.items.map(\.id)).count == l.items.count, "duplicate series IDs")
        for s in l.items {
            let location = "series \(s.id) (\(s.title))"
            check(s.seasons.map(\.episodes).reduce(0, +) == s.episodes, "\(location): seasons count \(s.seasons.map(\.episodes).reduce(0, +)) episodes instead of \(s.episodes)")
            check(s.seasons.map(\.number) == s.seasons.map(\.number).sorted(), "\(location): seasons not ascending")
            check(s.watched <= s.episodes, "\(location): \(s.watched) watched with \(s.episodes) episodes")
            check(s.firstEpisode.series != nil, "\(location): first_episode without series")
        }
        for s in l.items.prefix(Self.seriesProbe) {
            let location = "series \(s.id)"
            let id = s.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s.id
            let f = try await client.request("GET", "/series/\(id)/episodes?limit=500", token: t)
            guard check(f.status == 200, "GET /series/\(s.id)/episodes: status \(f.status) instead of 200") else { continue }
            let e = try decode(SearchResult.self, f, "search result (episodes)")
            if s.episodes <= 500 { check(e.items.count == s.episodes, "\(location): \(e.items.count) episodes instead of \(s.episodes)") }
            let episode = e.items.compactMap { $0.series.map { ($0.season, $0.episode) } }
            check(episode.count == e.items.count, "\(location): episode without series")
            check(zip(episode, episode.dropFirst()).allSatisfy { $0 <= $1 }, "\(location): episodes not sorted by season and episode")
            check(e.items.first?.id == s.firstEpisode.id, "\(location): first episode \(e.items.first?.id ?? "-") instead of first_episode \(s.firstEpisode.id)")
            if let n = s.nextEpisode, s.episodes <= 500 { check(e.items.contains { $0.id == n.id }, "\(location): next_episode \(n.id) not among the episodes") }
            if let st = s.seasons.last {
                let g = try await client.request("GET", "/series/\(id)/episodes?season=\(st.number)&limit=500", token: t)
                if check(g.status == 200, "GET /series/\(s.id)/episodes?season=\(st.number): status \(g.status)") {
                    let x = try decode(SearchResult.self, g, "search result (season)")
                    check(x.items.count == st.episodes && x.items.allSatisfy { $0.series?.season == st.number },
                           "\(location) season \(st.number): \(x.items.count) episodes instead of \(st.episodes)")
                }
            }
        }
        let u = try await client.request("GET", "/series/ser-does-not-exist-4711/episodes", token: t)
        check(u.status == 404, "unknown series: status \(u.status) instead of 404")
    }
}
