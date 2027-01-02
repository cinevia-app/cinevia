import CineviaProtocol

/// Series from the episodes in the catalog (`GET /series`, `GET /series/{id}/episodes`). A series is
/// what the episodes carry in `identity.series`: grouped by the TMDB ID, without it by
/// the Wikidata ID, otherwise by the name (docs/offen.md, addendum b).
extension Catalog {
    /// Group key and identifier of an episode (the rule is at `SeriesReference.id`).
    static func seriesId(_ s: SeriesReference) -> String { s.id }

    static func namePart(_ s: String) -> String { SeriesReference.namePart(s) }

    /// Episodes per series in play order (season, episode, title number). Without lock.
    /// Episodes the profile does not see are missing; series without a visible episode too.
    private func seriesEpisodes(_ profile: ProfileLine?) throws -> [(identifier: String, episodes: [TitleLine])] {
        var groups: [String: [TitleLine]] = [:]
        for z in try lines() {
            guard let s = z.identity.series else { continue }
            if let profile, !profile.sees(z) { continue }
            groups[Self.seriesId(s), default: []].append(z)
        }
        return groups.map { k, f in
            (k, f.sorted { a, b in
                let x = a.identity.series!, y = b.identity.series!
                return (x.season, x.episode, a.id) < (y.season, y.episode, b.id)
            })
        }.sorted { a, b in
            (Search.sort(a.episodes[0].identity.series!.title), a.identifier) < (Search.sort(b.episodes[0].identity.series!.title), b.identifier)
        }
    }

    /// Progress of the titles: watched and change time. Without lock.
    private func progressStatus(profile: Int64) throws -> [Int64: (watched: Bool, changed: Int64)] {
        var r: [Int64: (Bool, Int64)] = [:]
        let s = try db.instruction("SELECT title, watched, changed FROM progress WHERE profile = ?")
        s.bindTo(1, profile)
        while try s.line() { r[s.number(0)] = (s.number(1) != 0, s.number(2)) }
        return r
    }

    /// Where to continue (see `Series.nextEpisode`).
    static func next(_ episodes: [TitleLine], _ snapshot: [Int64: (watched: Bool, changed: Int64)]) -> TitleLine? {
        let last = episodes.indices.filter { snapshot[episodes[$0].id] != nil }
            .max { (snapshot[episodes[$0].id]!.changed, $0) < (snapshot[episodes[$1].id]!.changed, $1) }
        guard let i = last else { return episodes.first }
        if snapshot[episodes[i].id]!.watched == false { return episodes[i] }
        return episodes[(i + 1)...].first { snapshot[$0.id]?.watched != true }
    }

    /// The most common value (on a tie, the smallest in the text).
    static func mostCommon<T: Hashable>(_ w: [T]) -> T? {
        Dictionary(w.map { ($0, 1) }, uniquingKeysWith: +).max { ($0.value, "\($1.key)") < ($1.value, "\($0.key)") }?.key
    }

    static func seriesPosterPath(_ identifier: String) -> String { "/api/\(Product.apiVersion)/series/\(identifier)/images/poster" }

    /// Without lock: poster addresses of the looked-up series.
    func seriesPoster() throws -> [String: String] {
        var r: [String: String] = [:]
        let s = try db.instruction("SELECT series, poster FROM series_lookup WHERE poster IS NOT NULL")
        while try s.line() { r[s.text(0)] = s.text(1) }
        return r
    }

    func seriesPosterAddress(_ identifier: String) throws -> String? { try db.withLock { try seriesPoster()[identifier] } }

    /// Without lock. Landscape image of the series from its lookup.
    func seriesBackground(_ identifier: String) throws -> String? {
        let s = try db.instruction("SELECT backdrop FROM series_lookup WHERE series = ?")
        s.bindTo(1, identifier)
        return try s.line() ? s.textOrNil(0) : nil
    }

    /// Without lock. Series with a backdrop.
    func seriesBackgrounds() throws -> Set<String> {
        var r = Set<String>()
        let s = try db.instruction("SELECT series FROM series_lookup WHERE backdrop IS NOT NULL")
        while try s.line() { r.insert(s.text(0)) }
        return r
    }

    func seriesBackgroundAddress(_ identifier: String) throws -> String? { try db.withLock { try seriesBackground(identifier) } }

    static func seriesBackgroundPath(_ identifier: String) -> String { "/api/\(Product.apiVersion)/series/\(identifier)/images/backdrop" }

    /// With a profile: its age rating and progress; without one, the default profile without a filter.
    func series(limit: Int, fromPoint: Int, reachable: [String: Bool], profile: ProfileLine? = nil) throws -> SeriesList {
        let (groups, snapshot, posters, backgrounds, logos) = try db.withLock {
            (try seriesEpisodes(profile), try progressStatus(profile: try profile?.number ?? standardNumberRaw() ?? 0), try seriesPoster(), try seriesBackgrounds(),
             try logoKnown())
        }
        let page = groups.dropFirst(fromPoint).prefix(limit)
        let items = page.map { k, f -> Series in
            // Name and IDs: the most common value of the episodes
            func mostCommon<T: Hashable>(_ w: [T]) -> T? { Self.mostCommon(w) }
            let references = f.compactMap(\.identity.series)
            var seasons: [Int: Int] = [:]
            for b in references { seasons[b.season, default: 0] += 1 }
            var s = Series(id: k, title: mostCommon(references.map(\.title)) ?? "", tmdbId: mostCommon(references.compactMap(\.tmdbId)),
                         wikidataId: mostCommon(references.compactMap(\.wikidataId)),
                         seasons: seasons.sorted { $0.key < $1.key }.map { Series.Season(number: $0.key, episodes: $0.value) },
                         episodes: f.count, watched: f.filter { snapshot[$0.id]?.watched == true }.count,
                         firstEpisode: Self.short(f[0], reachable: reachable),
                         nextEpisode: Self.next(f, snapshot).map { Self.short($0, reachable: reachable) },
                         poster: posters[k] != nil ? Self.seriesPosterPath(k) : f.first(where: \.poster).map { Self.posterPath($0.id) },
                         backdrop: backgrounds.contains(k) ? Self.seriesBackgroundPath(k) : nil,
                         available: f.contains { $0.sources.contains { reachable[$0] == true } })
            if let t = s.tmdbId, logos.contains("tv:\(t)") { s.logo = Self.seriesLogoPath(k) }
            return s
        }
        let n = fromPoint + items.count
        return SeriesList(items: items, next: n < groups.count ? "s\(n)" : nil, total: groups.count)
    }

    /// Episodes of a series in play order, optionally only one season; nil if the series does not exist.
    func seriesEpisodes(_ identifier: String, season: Int?, limit: Int, fromPoint: Int, reachable: [String: Bool], profile: ProfileLine? = nil) throws -> SearchResult? {
        let (groups, jobs) = try db.withLock { (try seriesEpisodes(profile), try openVideoJobs()) }
        guard let f = groups.first(where: { $0.identifier == identifier })?.episodes else { return nil }
        let selection = season.map { s in f.filter { $0.identity.series?.season == s } } ?? f
        let page = selection.dropFirst(fromPoint).prefix(limit).map { Self.short($0, reachable: reachable, jobs: jobs) }
        let n = fromPoint + page.count
        return SearchResult(items: Array(page), next: n < selection.count ? "s\(n)" : nil, total: selection.count)
    }

    // MARK: Lookup of the series itself (poster)

    /// Status of a series lookup: if IDs or the TMDB key change, the series runs again.
    static func seriesStatus(wikidataId: String?, tmdbId: Int?, tmdb: Bool) -> String {
        "4|\(wikidataId ?? "")|\(tmdbId.map(String.init) ?? "")|\(tmdb ? "t" : "")"
    }

    /// Look up series with a Wikidata or TMDB ID: the object of the series itself, poster from TMDB
    /// (with a key), P3383, P18, otherwise the logo P154. Not series without an ID: the name search is
    /// the same as for their episodes and found nothing unambiguous there. Returns the number of
    /// checked series; like `lookUp`, aborts after three errors in a row.
    @discardableResult
    func seriesLookUp(_ a: Lookup) async -> Int {
        struct Open { var identifier: String; var title: String; var wikidataId: String?; var tmdbId: Int?; var snapshot: String; var onlyImages: Bool }
        let open: [Open]
        do {
            open = try db.withLock {
                var statuses: [String: (snapshot: String, checked: Int64)] = [:]
                let s = try db.instruction("SELECT series, snapshot, checked FROM series_lookup")
                while try s.line() { statuses[s.text(0)] = (s.text(1), s.number(2)) }
                return try seriesEpisodes(nil).compactMap { k, f -> Open? in
                    let b = f.compactMap(\.identity.series)
                    let w = Self.mostCommon(b.compactMap(\.wikidataId)), t = Self.mostCommon(b.compactMap(\.tmdbId))
                    guard w != nil || t != nil else { return nil }
                    let snapshot = Self.seriesStatus(wikidataId: w, tmdbId: t, tmdb: a.tmdbKey != nil)
                    let d = lookupDue(snapshot, stored: statuses[k]?.snapshot, checked: statuses[k]?.checked ?? 0, now: Posix.now)
                    guard d.due else { return nil }
                    return Open(identifier: k, title: Self.mostCommon(b.map(\.title)) ?? "", wikidataId: w, tmdbId: t, snapshot: snapshot, onlyImages: d.onlyImages)
                }
            }
        } catch {
            logger.error("Series lookup: \(error)")
            return 0
        }
        var checked = 0, inEpisode = 0, withPoster = 0, imagesMissing = 0
        for o in open {
            if o.onlyImages, imagesMissing >= 3 { continue }
            let k: [Lookup.Candidate]
            do {
                k = try await a.candidates(Lookup.Request(title: o.title, year: nil, series: true, duration: nil, wikidataId: o.wikidataId,
                                                            tmdbId: o.wikidataId == nil ? o.tmdbId : nil))
            } catch {
                inEpisode += 1
                logger.warning("Series lookup \(o.identifier) (\(o.title)): \(error)\(inEpisode >= 3 ? ", run interrupted" : "")")
                if inEpisode >= 3 { break }
                continue
            }
            inEpisode = 0
            checked += 1
            var best = k.first { ($0.wikidataId != nil && $0.wikidataId == o.wikidataId) || ($0.tmdbSeries != nil && $0.tmdbSeries == o.tmdbId) } ?? k.first
            // Status 4 (server session 64): an image from P18 only if it is a poster or a logotype (as for the titles)
            let unrated = best?.poster
            if let b = best { best = await a.rated(b).candidate }
            var poster = await a.poster(best?.poster)
            if poster == nil { poster = await a.poster(best?.logo) }
            if poster != nil { withPoster += 1 }
            let backdrop = await a.backdrop(best)
            let imagesOpen = a.imagesOpen(best, poster: unrated)
            imagesMissing = imagesOpen ? imagesMissing + 1 : 0
            do {
                try db.withLock {
                    let s = try db.instruction("INSERT OR REPLACE INTO series_lookup (series, snapshot, candidate, poster, checked, backdrop) VALUES (?, ?, ?, ?, ?, ?)")
                    s.bindTo(1, o.identifier); s.bindTo(2, o.snapshot + (imagesOpen ? Self.imagesOpenMark : "")); s.bindTo(3, try best.map { try Self.json($0) }); s.bindTo(4, poster)
                    s.bindTo(5, Posix.now); s.bindTo(6, backdrop)
                    try s.done()
                    do { try linesRenew(series: o.identifier) } catch { titleMemory = nil }
                }
            } catch { logger.error("Series lookup \(o.identifier): \(error)") }
        }
        if checked > 0 { logger.info("Series lookup: \(checked) series checked, \(withPoster) with a poster") }
        return checked
    }
}
