import CineviaProtocol

/// `GET /series` and `/series/{id}/episodes`: series from `identity.series` of the episodes, as in the server
/// (TMDB ID, otherwise Wikidata ID, otherwise name; docs/offen.md addendum b).
extension Catalog {
    static func seriesId(_ s: SeriesReference) -> String {
        if let t = s.tmdbId { return "ser-\(t)" }
        if let w = s.wikidataId { return "ser-\(w)" }
        return "ser-n-" + s.title.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
    }

    /// Episodes per series, by season and episode.
    func seriesGroups() -> [(id: String, episodes: [Entry])] {
        var g: [String: [Entry]] = [:]
        for t in allTitle { if let s = t.identity.series { g[Self.seriesId(s), default: []].append(t) } }
        return g.map { k, f in
            (k, f.sorted { ($0.identity.series!.season, $0.identity.series!.episode, $0.id) < ($1.identity.series!.season, $1.identity.series!.episode, $1.id) })
        }.sorted { ($0.episodes[0].identity.series!.title, $0.id) < ($1.episodes[0].identity.series!.title, $1.id) }
    }

    public func series() -> [Series] {
        seriesGroups().map { id, f in
            var seasons: [Int: Int] = [:]
            for t in f { seasons[t.identity.series!.season, default: 0] += 1 }
            let snapshot = f.map { progressUpdates[$0.id] }
            let last = snapshot.indices.filter { snapshot[$0] != nil }.max { snapshot[$0]!.changedAt < snapshot[$1]!.changedAt }
            let next: Entry? = last.map { i in snapshot[i]!.watched ? f[(i + 1)...].first { progressUpdates[$0.id]?.watched != true } : f[i] } ?? f.first
            let s = f[0].identity.series!
            // as on the server: poster of the first episode that has one (check point S51 found 404 without a demo folder)
            return Series(id: id, title: s.title, tmdbId: s.tmdbId, wikidataId: s.wikidataId,
                         seasons: seasons.sorted { $0.key < $1.key }.map { .init(number: $0.key, episodes: $0.value) },
                         episodes: f.count, watched: snapshot.filter { $0?.watched == true }.count, firstEpisode: short(f[0]),
                         nextEpisode: next.map { short($0) }, poster: f.lazy.compactMap { self.images($0.id)?.poster }.first,
                         available: f.contains { available($0) })
        }
    }

    public func seriesEpisodes(_ id: String) -> [TitleSummary]? {
        seriesGroups().first { $0.id == id }.map { $0.episodes.map { short($0) } }
    }
}
