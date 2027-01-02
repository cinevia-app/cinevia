#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// Lookup of titles in Wikidata/TMDB (table `lookup`: per title snapshot, candidates, poster).
/// A title runs again when search text, year, kind or IDs change. The identity changes
/// only for untouched titles (not locked, not confirmed, no ID set by hand) and only
/// if the best candidate is unique; otherwise the candidates remain for `GET /review`.
extension Catalog {
    static func posterPath(_ n: Int64) -> String { "/api/\(Product.apiVersion)/titles/\(titleId(n))/images/poster" }

    /// Snapshot 10 (server session 56): original title by the original language, outdated disc runtimes removed; the server
    /// then looks up every title once more (as with 8 and 9). Snapshot 11 (server session 59): all runtimes from
    /// Wikidata, the closest counts; up to 8 % longer with a second source, a hint instead of `matches: false`. The responses from
    /// Wikidata are in the cache (`fetch`), so the run hardly queries anew. Snapshot 12 (server session 60): the
    /// matched candidate gets the attribution of its image (Commons: license and author, one query per image).
    /// Snapshot 13 (server session 64): an image from Wikidata P18 is rated on the matched candidate
    /// (`Lookup.imageVerdict`); a photo or unrelated image is no longer a poster, the title names `poster_reason`.
    /// Snapshot 14 (server session 65): parts of a variant (disc 1/2) together against the runtime (the sum is in the snapshot;
    /// if a part is added, the server looks up again), variant word in the name up to 25 % longer.
    static func lookupStatus(_ a: Lookup.Request, tmdb: Bool) -> String {
        "14|\(Match.normal(a.title))|\(a.year.map(String.init) ?? "")|\(a.series ? "s" : "f")|\(a.wikidataId ?? "")|\(a.tmdbId.map(String.init) ?? "")|\(tmdb ? "t" : "")" + (a.parts.map { "|teile\($0.count):\(Int(saturating: $0.sum.rounded()))" } ?? "")   // language-check: german-data
    }

    /// Parts of a variant (server session 65): movies whose file names differ only in the part spec ("disc1",
    /// "disc2"), with the same title and year. Per part the first file counts (MKV and disc image of the same part only once);
    /// only from two different parts on. Returns per title the parts of its group.
    static func partGroups(_ movies: [(title: Int64, name: String, duration: Double, i: Identity)]) -> [Int64: Lookup.Parts] {
        var groups: [String: [(title: Int64, part: String, duration: Double)]] = [:]
        for f in movies {
            guard let a = Lookup.partSpec(f.name) else { continue }
            let stem = a.stem, part = a.part
            let key = "\(stem)|\(Match.normal(f.i.title))|\(f.i.year.map(String.init) ?? "")"
            groups[key, default: []].append((f.title, part, f.duration))
        }
        var r: [Int64: Lookup.Parts] = [:]
        for (_, g) in groups {
            var perPart: [String: Double] = [:]
            for x in g where perPart[x.part] == nil { perPart[x.part] = x.duration }
            guard perPart.count > 1 else { continue }
            let t = Lookup.Parts(count: perPart.count, sum: (perPart.values.reduce(0, +) * 10).rounded() / 10)
            for x in g { r[x.title] = t }
        }
        return r
    }

    /// Without lock. An episode without its own poster inherits that of its series.
    func posterSource(_ n: Int64) throws -> String? {
        let s = try db.instruction("SELECT poster FROM lookup WHERE title = ?")
        s.bindTo(1, n)
        if try s.line(), let p = s.textOrNil(0) { return p }
        guard let (i, _, _) = try titleRaw(n), let b = i.series else { return nil }
        return try seriesPoster()[Self.seriesId(b)]
    }

    func posterAddress(_ n: Int64) throws -> String? { try db.withLock { try posterSource(n) } }

    /// Without lock. Landscape image of the title; an episode without its own inherits that of its series.
    func backgroundSource(_ n: Int64) throws -> String? {
        let s = try db.instruction("SELECT backdrop FROM lookup WHERE title = ?")
        s.bindTo(1, n)
        if try s.line(), let h = s.textOrNil(0) { return h }
        guard let (i, _, _) = try titleRaw(n), let b = i.series else { return nil }
        return try seriesBackground(Self.seriesId(b))
    }

    /// Condition on a candidate `k` (from `json_each(a.candidates)`) of the title `t`: it is the matched one
    /// (same Wikidata ID, without one the same TMDB ID of a movie), the title is `suggestion` or `confirmed`, and
    /// the candidate has an image (poster or logo, like `candidateImageSource`). One condition for the list and the
    /// single title, so that both say the same.
    static let candidatePosterCondition = """
        json_extract(t.identity, '$.status') IN ('suggestion', 'confirmed') \
        AND (json_extract(k.value, '$.poster') IS NOT NULL OR json_extract(k.value, '$.logo') IS NOT NULL) \
        AND (json_extract(k.value, '$.wikidataId') = json_extract(t.identity, '$.wikidata_id') \
        OR (json_extract(t.identity, '$.wikidata_id') IS NULL AND json_extract(k.value, '$.series') = 0 \
        AND json_extract(k.value, '$.tmdbId') = json_extract(t.identity, '$.tmdb_id')))
        """

    /// Without lock. Image of the matched candidate as poster fallback (server session 60, job 54 item 2): after
    /// the poster from the lookup and the thumbnail. Address like `candidateImageSource`, plus its attribution.
    func candidatePoster(_ n: Int64) throws -> (address: String, attribution: ImageAttribution?)? {
        let s = try db.instruction("""
            SELECT coalesce(json_extract(k.value, '$.poster'), json_extract(k.value, '$.logo')), json_extract(k.value, '$.imageAttribution') \
            FROM lookup a JOIN title t ON t.id = a.title, json_each(a.candidates) k WHERE a.title = ? AND \(Self.candidatePosterCondition) LIMIT 1
            """)
        s.bindTo(1, n)
        guard try s.line() else { return nil }
        return (s.text(0), try s.textOrNil(1).map { try Self.fromJSON(ImageAttribution.self, $0) })
    }

    func candidatePosterAddress(_ n: Int64) throws -> String? { try db.withLock { try candidatePoster(n)?.address } }

    /// Without lock. Titles whose poster is only the image of the matched candidate (title list).
    func titleWithCandidatePoster() throws -> Set<Int64> {
        let s = try db.instruction("""
            SELECT DISTINCT a.title FROM lookup a JOIN title t ON t.id = a.title, json_each(a.candidates) k \
            WHERE a.poster IS NULL AND \(Self.candidatePosterCondition)
            """)
        var r = Set<Int64>()
        while try s.line() { r.insert(s.number(0)) }
        return r
    }

    /// Without lock. Attribution of the poster from the lookup: that of the candidate whose image it is.
    func lookupPosterAttribution(_ n: Int64, _ address: String) throws -> ImageAttribution? {
        try lookupCandidatesRaw(n)?.first { Self.candidateImageSource($0) == address }?.imageAttribution
    }

    /// Without lock. `images` of the detail view: only image kinds whose source is known. `poster_origin` and
    /// `poster_attribution` in the order in which `GET /titles/{id}/images/poster` searches.
    func images(_ n: Int64) throws -> Title.Images? {
        let h = try backgroundSource(n)
        var b = Title.Images(backdrop: h == nil ? nil : Self.backgroundPath(n))
        if let h {
            b.backdropAttribution = try backdropAttribution(n, h)
            b.backdropOrigin = try ownBackground(n) != nil ? "lookup" : "series"
        } else if try hasBackdrop(n) {
            // Still from our own variant (server session 73)
            b.backdrop = Self.backgroundPath(n); b.backdropOrigin = "still"; b.backdropAttribution = ImageAttribution(source: "converter")
        }
        if let k = try logoKey(n), (try logoItem(k.kind, k.id) ?? nil) != nil {
            b.logo = Self.logoPath(n); b.logoAttribution = .tmdb
        }
        if let a = try ownPoster(n) {
            b.poster = Self.posterPath(n); b.posterOrigin = "lookup"; b.posterAttribution = try lookupPosterAttribution(n, a)
        } else if try posterSource(n) != nil {
            b.poster = Self.posterPath(n); b.posterOrigin = "series"
        } else if try hasThumbnail(n) {
            b.poster = Self.posterPath(n); b.posterOrigin = "thumbnail"; b.posterAttribution = ImageAttribution(source: "converter")
        } else if let k = try candidatePoster(n) {
            b.poster = Self.posterPath(n); b.posterOrigin = "candidate"
            b.posterAttribution = k.attribution ?? (Lookup.commonsFile(k.address) != nil ? ImageAttribution(source: "commons")
                                              : k.address.hasPrefix("https://image.tmdb.org/") ? .tmdb : nil)
        } else if let g = try candidateImageReason(n) {
            b.posterReason = "image_" + g
        }
        // TMDB requires attribution for every image; attributions from older runs do not carry it yet (server session 65)
        if b.posterAttribution?.source == "tmdb" { b.posterAttribution = .tmdb }
        return b.poster == nil && b.backdrop == nil && b.posterReason == nil && b.logo == nil ? nil : b
    }

    /// Without lock. Attribution of the landscape image (server session 66): TMDB with credit; from Commons the attribution of a
    /// candidate of the title for the same file (license, author), otherwise only source and file page (which states the
    /// license). No fetch: the attribution is created during lookup with the candidate's image.
    func backdropAttribution(_ n: Int64, _ address: String) throws -> ImageAttribution? {
        if address.hasPrefix("https://image.tmdb.org/") { return .tmdb }
        guard let name = Lookup.commonsFile(address) else { return nil }
        let page = "https://commons.wikimedia.org/wiki/File:" + name
        if let k = try lookupCandidatesRaw(n)?.first(where: { $0.imageAttribution?.page == page }), let b = k.imageAttribution { return b }
        return ImageAttribution(source: "commons", page: page)
    }

    /// Without lock. Why the image of the matched candidate did not become a poster (`Lookup.Candidate.imageReason`), if
    /// it has none otherwise; condition on title and candidate like `candidatePosterCondition`.
    func candidateImageReason(_ n: Int64) throws -> String? {
        let s = try db.instruction("""
            SELECT json_extract(k.value, '$.imageReason') FROM lookup a JOIN title t ON t.id = a.title, json_each(a.candidates) k \
            WHERE a.title = ? AND json_extract(t.identity, '$.status') IN ('suggestion', 'confirmed') \
            AND json_extract(k.value, '$.imageReason') IS NOT NULL \
            AND (json_extract(k.value, '$.wikidataId') = json_extract(t.identity, '$.wikidata_id') \
            OR (json_extract(t.identity, '$.wikidata_id') IS NULL AND json_extract(k.value, '$.series') = 0 \
            AND json_extract(k.value, '$.tmdbId') = json_extract(t.identity, '$.tmdb_id'))) LIMIT 1
            """)
        s.bindTo(1, n)
        return try s.line() ? s.textOrNil(0) : nil
    }

    /// Without lock. Poster from the lookup of the title itself (not that of the series).
    func ownPoster(_ n: Int64) throws -> String? {
        let s = try db.instruction("SELECT poster FROM lookup WHERE title = ?")
        s.bindTo(1, n)
        return try s.line() ? s.textOrNil(0) : nil
    }

    func backgroundAddress(_ n: Int64) throws -> String? { try db.withLock { try backgroundSource(n) } }

    /// Without lock. Landscape image from the lookup of the title itself (not that of the series).
    func ownBackground(_ n: Int64) throws -> String? {
        let s = try db.instruction("SELECT backdrop FROM lookup WHERE title = ?")
        s.bindTo(1, n)
        return try s.line() ? s.textOrNil(0) : nil
    }

    static func logoPath(_ n: Int64) -> String { "/api/\(Product.apiVersion)/titles/\(titleId(n))/images/logo" }
    static func seriesLogoPath(_ identifier: String) -> String { "/api/\(Product.apiVersion)/series/\(identifier)/images/logo" }

    static func backgroundPath(_ n: Int64) -> String { "/api/\(Product.apiVersion)/titles/\(titleId(n))/images/backdrop" }

    func lookupCandidates(_ n: Int64) throws -> [Lookup.Candidate]? {
        try db.withLock { try lookupCandidatesRaw(n) }
    }

    /// Without lock.
    func lookupCandidatesRaw(_ n: Int64) throws -> [Lookup.Candidate]? {
        let s = try db.instruction("SELECT candidates FROM lookup WHERE title = ?")
        s.bindTo(1, n)
        return try s.line() ? try Self.fromJSON([Lookup.Candidate].self, s.text(0)) : nil
    }

    /// For the review list: candidates with points, best first, plus source, original title, image via the
    /// server and reasons (server session 54; reasons only after a lookup with snapshot 8).
    func checkCandidates(_ n: Int64) throws -> [CheckItem.Candidate]? {
        guard let k = try lookupCandidates(n), !k.isEmpty else { return nil }
        return k.prefix(5).map { x in
            CheckItem.Candidate(tmdbId: x.series ? x.tmdbSeries : x.tmdbId, wikidataId: x.wikidataId, title: x.title, year: x.year,
                                  points: x.points, source: x.source, originalTitle: x.originalTitle,
                                  image: Self.candidateImageSource(x) == nil ? nil : Self.candidateImagePath(n, x),
                                  reasons: x.reasons?.map { g in g.textCode.map { .init(Message($0, g.textValues ?? [:])) } ?? g })
        }
    }

    /// Identifier of a candidate in the path: the Wikidata ID, otherwise `tmdb-<id>` (movie) or `tmdb-serie-<id>` (series; wire value).   // language-check: german-data
    static func candidateId(_ k: Lookup.Candidate) -> String? {
        if let w = k.wikidataId { return w }
        if k.series { return k.tmdbSeries.map { "tmdb-serie-\($0)" } }   // language-check: german-data
        return k.tmdbId.map { "tmdb-\($0)" }
    }

    /// Poster, otherwise logo (series without poster). Whether it is portrait the server does not check here: a landscape
    /// image also serves to tell candidates apart.
    static func candidateImageSource(_ k: Lookup.Candidate) -> String? { k.poster ?? k.logo }

    static func candidateImagePath(_ n: Int64, _ k: Lookup.Candidate) -> String? {
        candidateId(k).map { "/api/\(Product.apiVersion)/titles/\(titleId(n))/candidates/\(Fetch.encoded($0))/image" }
    }

    /// Address of a candidate's image: `.unknown` if the title has no such candidate.
    enum CandidateImage: Equatable { case unknown, without, address(String) }

    func candidateImage(_ n: Int64, _ identifier: String) throws -> CandidateImage {
        guard let k = try lookupCandidates(n)?.first(where: { Self.candidateId($0) == identifier }) else { return .unknown }
        return Self.candidateImageSource(k).map(CandidateImage.address) ?? .without
    }

    /// Suffix of the snapshot while Commons owes an image (`Lookup.imagesOpen`): the title is due again after `imageRetrySeconds`.
    static let imagesOpenMark = "|images"

    /// Is a lookup with this snapshot due? `stored`: what the last one left behind.
    func lookupDue(_ snapshot: String, stored: String?, checked: Int64, now: Int64) -> (due: Bool, onlyImages: Bool) {
        if stored == snapshot { return (false, false) }
        guard stored == snapshot + Self.imagesOpenMark else { return (true, false) }
        return (now - checked >= imageRetrySeconds, true)
    }

    struct LookupResult: Sendable, Equatable {
        var checked = 0, matched = 0, fetches = 0
        var failure: String?
    }

    /// One run over all titles whose snapshot is missing or outdated. Stops at the first network error
    /// (the next run continues). `atMost` limits the titles per run.
    @discardableResult
    func lookUp(_ a: Lookup, atMost: Int = .max) async -> LookupResult {
        var r = LookupResult()
        let before = a.store.fetches
        struct Open { var n: Int64; var kind: TitleKind; var i: Identity; var request: Lookup.Request; var snapshot: String; var durations: [Double]?; var onlyImages = false }
        let open: [Open]
        do {
            open = try db.withLock {
                var statuses: [Int64: (snapshot: String, checked: Int64)] = [:]
                let s = try db.instruction("SELECT title, snapshot, checked FROM lookup")
                while try s.line() { statuses[s.number(0)] = (s.text(1), s.number(2)) }
                var duration: [Int64: Double] = [:], pal = Set<Int64>(), name: [Int64: String] = [:]
                // All durations per title; if an original variant has none, all disc sources remain (`withoutDuration`)
                var durations: [Int64: [Double]] = [:], withoutDuration = Set<Int64>()
                let f = try db.instruction("SELECT f.title, f.tech, d.path FROM variant f JOIN file d ON d.id = f.place WHERE f.role = 'original' ORDER BY f.id")
                while try f.line() {
                    let n = f.number(0)
                    let t = try? Self.fromJSON(Tech.self, f.text(1))
                    if let d = t?.duration { durations[n, default: []].append(d) } else { withoutDuration.insert(n) }
                    guard duration[n] == nil, let t, let d = t.duration else { continue }
                    duration[n] = d
                    name[n] = String(f.text(2).split(separator: "/").last ?? "")
                    if t.video?.frameRate == 25 { pal.insert(n) }
                }
                let t = try db.instruction("SELECT id, kind, identity FROM title ORDER BY id")
                var all: [(n: Int64, kind: TitleKind, i: Identity)] = []
                while try t.line() { all.append((t.number(0), TitleKind(rawValue: t.text(1)), try Self.fromJSON(Identity.self, t.text(2)))) }
                let parts = Self.partGroups(all.compactMap { x in
                    guard x.kind != .episode, x.i.series == nil, let d = duration[x.n], let nm = name[x.n] else { return nil }
                    return (x.n, nm, d, x.i)
                })
                var o: [Open] = []
                for (n, kind, i) in all {
                    let request = Lookup.request(i, kind: kind, duration: duration[n], pal: pal.contains(n), parts: parts[n])
                    let snapshot = Self.lookupStatus(request, tmdb: a.tmdbKey != nil)
                    let d = lookupDue(snapshot, stored: statuses[n]?.snapshot, checked: statuses[n]?.checked ?? 0, now: Posix.now)
                    if d.due { o.append(Open(n: n, kind: kind, i: i, request: request, snapshot: snapshot,
                                             durations: withoutDuration.contains(n) ? nil : durations[n], onlyImages: d.onlyImages)) }
                }
                return o
            }
        } catch {
            r.failure = "\(error)"
            return r
        }
        var inEpisode = 0, imagesMissing = 0
        for o in open.prefix(atMost) {
            if o.onlyImages, imagesMissing >= 3 { continue }   // Commons is gone: do not wait for it once per title
            let candidates: [Lookup.Candidate]
            do { candidates = try await a.candidates(o.request) } catch {
                // Skip single timeouts (heavy searches); three in a row: service gone, continue later.
                r.failure = "\(error)"
                inEpisode += 1
                logger.warning("Lookup of \(Self.titleId(o.n)) (\(o.request.title)): \(error)\(inEpisode >= 3 ? ", run interrupted" : "")")
                if inEpisode >= 3 { break }
                continue
            }
            inEpisode = 0
            r.checked += 1
            let may = !o.i.locked && o.i.status != .confirmed
            // Via a known ID the hit is the same thing; otherwise it must be unique.
            let best = o.request.wikidataId != nil || o.request.tmdbId != nil ? candidates.first : Lookup.unique(candidates, o.request)
            let withImages = may || o.request.wikidataId != nil || o.request.tmdbId != nil
            // before the lock: an image from Commons is fetched as well (landscape?)
            let backdrop = withImages ? await a.backdrop(best) : nil
            // On the matched candidate: rate an image from P18 (snapshot 13), then the attribution of the image that applies
            // (snapshot 12), for the poster and the fallback to its image
            var withAttribution = candidates
            var rated = best
            if withImages, let b = best, let i = candidates.firstIndex(where: { $0 == b }) {
                let (k, attribution) = await a.rated(b)
                withAttribution[i] = k
                withAttribution[i].imageAttribution = attribution
                rated = k
            }
            let poster = withImages ? await a.poster(rated?.poster) : nil
            let imagesOpen = withImages && a.imagesOpen(rated, poster: best?.poster)
            imagesMissing = imagesOpen ? imagesMissing + 1 : 0
            do {
                let changed: Identity? = try db.withLock {
                    try db.transaction {
                        guard let (current, _, _) = try titleRaw(o.n), current == o.i else { return nil }   // changed in the meantime
                        var new: Identity?
                        if may, let b = best {
                            let i = Lookup.apply(b, on: o.i, kind: o.kind, duration: o.request.duration, pal: o.request.pal, durations: o.durations,
                                                      parts: o.request.parts)
                            if i != o.i {
                                let s = try db.instruction("UPDATE title SET identity = ?, version = version + 1, changed = ? WHERE id = ?")
                                s.bindTo(1, try Self.json(i)); s.bindTo(2, Posix.now); s.bindTo(3, o.n)
                                try s.done()
                                new = i
                            }
                        }
                        // Snapshot for the (new) identity so the next run does not fetch the title again
                        let snapshot = new.map { Self.lookupStatus(Lookup.request($0, kind: o.kind, duration: o.request.duration, pal: o.request.pal,
                                                                                  parts: o.request.parts),
                                                                 tmdb: a.tmdbKey != nil) } ?? o.snapshot
                        let withImage = o.request.wikidataId != nil || o.request.tmdbId != nil || new != nil
                        let s = try db.instruction("INSERT OR REPLACE INTO lookup (title, snapshot, candidates, poster, checked, backdrop) VALUES (?, ?, ?, ?, ?, ?)")
                        s.bindTo(1, o.n); s.bindTo(2, snapshot + (withImage && imagesOpen ? Self.imagesOpenMark : "")); s.bindTo(3, try Self.json(withAttribution)); s.bindTo(4, withImage ? poster : nil); s.bindTo(5, Posix.now)
                        s.bindTo(6, withImage ? backdrop : nil)
                        try s.done()
                        return new
                    }
                }
                if let i = changed {
                    r.matched += 1
                    forget(title: [o.n])
                    sidecarsWrite(title: o.n)
                    events?.sendMessage(.matchingChanged, ["title_id": .text(Self.titleId(o.n)), "status": .text(i.status.rawValue)])
                } else {
                    forget(title: [o.n])
                }
            } catch {
                r.failure = "\(error)"
                logger.error("Lookup \(Self.titleId(o.n)): \(error)")
            }
        }
        // The series themselves (poster), only if the run did not fail on the network
        if r.failure == nil || r.checked > 0 { await seriesLookUp(a) }
        r.fetches = a.store.fetches - before
        // Metadata for the (new) IDs; on the first run with the table, for all existing titles
        if r.failure == nil || r.checked > 0 { await metadataFetch(a) }
        if r.checked > 0 {
            logger.info("Lookup: \(r.checked) titles checked, \(r.matched) matched, \(a.store.fetches - before) fetches\(r.failure.map { ", error: \($0)" } ?? "")")
        }
        return r
    }
}
