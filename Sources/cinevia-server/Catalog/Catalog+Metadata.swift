#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// Metadata per title (table `metadata`: snapshot, record as JSON, time of the fetch). A title is
/// fetched if its snapshot is missing or its IDs have changed; on the first start with this
/// table that means all existing titles (a one-time catch-up). Fetches go through the store
/// (cache 30 days, retry with backoff on 429/5xx) and the rate limit per host.
extension Catalog {
    func metadataTable() throws {
        try db.run("""
            CREATE TABLE IF NOT EXISTS metadata (
                title INTEGER PRIMARY KEY,
                snapshot TEXT NOT NULL,
                data TEXT NOT NULL,
                fetched INTEGER NOT NULL
            )
            """)
    }

    static func metadataStatus(_ a: Lookup.MetadataRequest, tmdb: Bool) -> String {
        func t<T>(_ x: T?) -> String { x.map { "\($0)" } ?? "" }
        // Raised when a fetch brings a new field (3: `names`), so existing titles are fetched once more
        return "3|\(t(a.wikidataId))|\(t(a.tmdbId))|\(t(a.seriesWikidata))|\(t(a.seriesTmdb))|\(t(a.season))|\(t(a.episode))|\(tmdb ? "t" : "")"
    }

    /// Before the snapshot of a title for which a request failed: shown as far as it goes, and still open.
    static let metadataOpenMark = "open|"

    /// Without the lock.
    func metadataRaw(_ n: Int64) throws -> (MetadataRecord, fetched: Int64)? {
        let s = try db.instruction("SELECT data, fetched FROM metadata WHERE title = ?")
        s.bindTo(1, n)
        guard try s.line() else { return nil }
        return (try Self.fromJSON(MetadataRecord.self, s.text(0)), s.number(1))
    }

    /// Without the lock. All non-empty records (for list, search, filter).
    func allMetadata() throws -> [Int64: MetadataRecord] {
        var r: [Int64: MetadataRecord] = [:]
        let s = try db.instruction("SELECT title, data FROM metadata WHERE data <> '{}'")
        while try s.line() {
            if let m = try? Self.fromJSON(MetadataRecord.self, s.text(1)), !m.empty { r[s.number(0)] = m }
        }
        return r
    }

    /// ETag of `GET /titles/{id}`: version of the identity and time of the metadata. `If-Match` when
    /// changing the identity accepts both forms (the suffix `.m<time>[-<language>]` does not count there).
    static func etag(_ title: Int64, _ version: Int64, metadata: Int64?) -> String {
        guard let m = metadata else { return etag(title, version) }
        return "\"\(titleId(title))-v\(version).m\(m)\""
    }

    static func withoutMetadataAddition(_ etag: String) -> String {
        // strip `.g` (remembered, per account) first
        let etag = etag.hasSuffix(".g\"") ? String(etag.dropLast(3)) + "\"" : etag
        // without Foundation (Linux: FoundationEssentials has no range(of:options:))
        let z = Array(etag)
        guard z.count > 3, z.last == "\"" else { return etag }
        var i = z.count - 2
        while i > 0, z[i].isNumber || z[i].isLetter || z[i] == "-" { i -= 1 }
        // z[i] is the first character before the suffix: "." followed by "m" and at least one digit
        guard i > 0, z[i] == ".", i + 2 < z.count - 1, z[i + 1] == "m", z[i + 2].isNumber else { return etag }
        return String(z[..<i]) + "\""
    }

    struct MetadataResult: Sendable, Equatable {
        var fetched = 0, withData = 0
        var failure: String?
    }

    /// One run over titles without a current snapshot, at most `atMost` per run (the rest in the
    /// next one). Wikidata batched (25 objects per query), episodes and TMDB per title.
    @discardableResult
    func metadataFetch(_ a: Lookup, atMost: Int = 200) async -> MetadataResult {
        var r = MetadataResult()
        struct Open { var n: Int64; var request: Lookup.MetadataRequest; var snapshot: String }
        let open: [Open]
        do {
            open = try db.withLock {
                var statuses: [Int64: String] = [:]
                let s = try db.instruction("SELECT title, snapshot FROM metadata")
                while try s.line() { statuses[s.number(0)] = s.text(1) }
                var o: [Open] = [], without: [Int64] = []
                let t = try db.instruction("SELECT id, kind, identity FROM title ORDER BY id")
                while try t.line() {
                    let n = t.number(0)
                    guard let i = try? Self.fromJSON(Identity.self, t.text(2)),
                          let request = Lookup.metadataRequest(i, kind: TitleKind(rawValue: t.text(1))) else {
                        if statuses[n] != nil { without.append(n) }
                        continue
                    }
                    let snapshot = Self.metadataStatus(request, tmdb: a.tmdbKey != nil)
                    if statuses[n] != snapshot { o.append(Open(n: n, request: request, snapshot: snapshot)) }
                }
                // Titles without IDs (match removed): drop old metadata
                for n in without {
                    let d = try db.instruction("DELETE FROM metadata WHERE title = ?")
                    d.bindTo(1, n); try d.done()
                }
                forgetWithoutLock(title: without)
                // Those that already failed come last, otherwise a few that always fail would block all others
                let failed = o.filter { statuses[$0.n] == Self.metadataOpenMark + $0.snapshot }
                return Array((o.filter { statuses[$0.n] != Self.metadataOpenMark + $0.snapshot } + failed).prefix(atMost))
            }
        } catch {
            r.failure = "\(error)"
            return r
        }
        guard !open.isEmpty else { return r }

        // Wikidata: films, episodes (own ID) and their series in one go
        var objects: [String] = []
        for o in open {
            if let q = o.request.wikidataId { objects.append(q) }
            if let q = o.request.seriesWikidata { objects.append(q) }
        }
        let wd: [String: MetadataRecord]
        do { wd = try await a.wikidataMetadata(objects) } catch {
            r.failure = "\(error)"
            logger.warning("Metadata: Wikidata unreachable (\(error)), the next run continues")
            return r
        }

        var inEpisode = 0
        var done: [(Int64, String, MetadataRecord)] = [], partial: [(Int64, String, MetadataRecord)] = []
        for o in open {
            var w: MetadataRecord?
            var failed = false
            if o.request.series {
                w = Self.episodeFromSeries(own: o.request.wikidataId.flatMap { wd[$0] }, series: o.request.seriesWikidata.flatMap { wd[$0] })
                if let s = Lookup.validQ(o.request.seriesWikidata), let st = o.request.season, let f = o.request.episode {
                    do {
                        if let text = try await a.wikidataText(Lookup.episodeSparql(series: s, season: st, episode: f)) {
                            let (title, description) = try Lookup.episode(sparql: text)
                            if !title.isEmpty || !description.isEmpty {
                                var m = w ?? MetadataRecord(sources: ["wikidata"])
                                m.episodeTitle.merge(title) { a, _ in a }
                                m.episodeDescription.merge(description) { a, _ in a }
                                w = m
                            }
                        }
                        inEpisode = 0
                    } catch {
                        failed = true
                        inEpisode += 1
                        r.failure = "\(error)"
                    }
                }
            } else {
                w = o.request.wikidataId.flatMap { wd[$0] }
            }
            var t: MetadataRecord?
            do { t = try await a.tmdbMetadata(o.request); if !failed { inEpisode = 0 } } catch {
                failed = true
                inEpisode += 1
                r.failure = "\(error)"
            }
            if inEpisode >= 3 {
                logger.warning("Metadata: three errors in a row (\(r.failure ?? "")), run interrupted")
                break
            }
            let m = Lookup.combine(w, t) ?? MetadataRecord()
            if failed { partial.append((o.n, o.snapshot, m)) } else { done.append((o.n, o.snapshot, m)) }
        }

        do {
            try db.withLock {
                try db.transaction {
                    let s = try db.instruction("INSERT OR REPLACE INTO metadata (title, snapshot, data, fetched) VALUES (?, ?, ?, ?)")
                    let now = Posix.now
                    for (n, snapshot, m) in done {
                        guard try titleRaw(n) != nil else { continue }
                        s.reset()
                        s.bindTo(1, n); s.bindTo(2, snapshot); s.bindTo(3, m.empty ? "{}" : try Self.json(m)); s.bindTo(4, now)
                        try s.done()
                        r.fetched += 1
                        if !m.empty { r.withData += 1 }
                    }
                    // Data already there for the same IDs is at least as complete; nothing is written twice (SD card)
                    let old = try db.instruction("SELECT snapshot FROM metadata WHERE title = ?")
                    for (n, snapshot, m) in partial {
                        guard try titleRaw(n) != nil else { continue }
                        old.reset(); old.bindTo(1, n)
                        func ids(_ s: String) -> Substring { s.drop { $0 != "|" } }
                        let before = try old.line() ? old.text(0) : nil
                        if let before, before == Self.metadataOpenMark + snapshot || ids(before) == ids(snapshot) { continue }
                        s.reset()
                        s.bindTo(1, n); s.bindTo(2, Self.metadataOpenMark + snapshot); s.bindTo(3, m.empty ? "{}" : try Self.json(m)); s.bindTo(4, now)
                        try s.done()
                    }
                }
            }
            if !done.isEmpty || !partial.isEmpty { forget(title: (done + partial).map(\.0)) }
        } catch {
            r.failure = "\(error)"
            logger.error("Saving metadata: \(error)")
        }
        if r.fetched > 0 {
            logger.info("Metadata: \(r.fetched) titles fetched, \(r.withData) with data\(r.failure.map { ", error: \($0)" } ?? "")")
        }
        return r
    }

    /// Episode: its own details where there are any; otherwise genres, cast, director, FSK, language and
    /// description from the series. Date, IMDb ID, running time and original title of the series
    /// do not apply to the episode.
    static func episodeFromSeries(own: MetadataRecord?, series: MetadataRecord?) -> MetadataRecord? {
        guard let s = series else { return own }
        var m = own ?? MetadataRecord(sources: ["wikidata"])
        if m.genres.isEmpty { m.genres = s.genres }
        if m.cast.isEmpty { m.cast = s.cast }
        if m.director.isEmpty { m.director = s.director }
        if m.fsk == nil { m.fsk = s.fsk }
        if m.language == nil { m.language = s.language }
        // The names of the series: those of the episode are in `episodeTitle`
        m.names = s.names
        if own == nil {
            // Description of the series; episode titles come separately
            m.description = s.description
        } else if m.description.isEmpty {
            m.description = s.description
        }
        return m.empty ? nil : m
    }

    /// Language of the response: `language=` (de, en, ger, eng, deu, de-DE ...), otherwise the first
    /// matching one from Accept-Language, otherwise de.
    static func textLanguage(parameter: String?, acceptLanguage: String?) -> String {
        func short(_ s: String) -> String? {
            switch LanguageCode.normalize(s.withoutBorder(" ")) {
            case "ger": return "de"
            case "eng": return "en"
            default: return nil
            }
        }
        if let p = parameter, let k = short(p) { return k }
        if let a = acceptLanguage {
            let parts = a.split(separator: ",").map { t -> (String, Double) in
                let x = t.split(separator: ";")
                let q = x.dropFirst().first { $0.withoutBorder(" ").hasPrefix("q=") }.flatMap { Double($0.withoutBorder(" ").dropFirst(2)) } ?? 1
                return (String(x.first ?? ""), q)
            }
            for (s, _) in parts.sorted(by: { $0.1 > $1.1 }) { if let k = short(s) { return k } }
        }
        return "de"
    }
}
