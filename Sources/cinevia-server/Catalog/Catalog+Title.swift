import CineviaProtocol

/// Short form of a title in memory, for list and search (target < 50 ms).
struct TitleLine: Sendable {
    var id: Int64
    var kind: TitleKind
    var identity: Identity
    var sort: String
    /// Normal form for search (title search, server session 30).
    var target: TitleSearch.SearchForm
    /// Folders of the sources that hold variants (for `available`).
    var sources: Set<String>
    /// A poster is known (lookup, thumbnail or image of the match candidate).
    var poster: Bool = false
    /// `poster_origin` of the title list (server session 60).
    var posterOrigin: String? = nil
    /// Episode without its own poster: ID of the series whose poster it inherits.
    var seriesPoster: String? = nil
    /// `backdrop_origin` of the title list (server session 73): `lookup`, `series`, `still`; nil without a backdrop.
    var backdropOrigin: String? = nil
    /// A logo is known (table `logo`, server session 73).
    var logo = false
    /// Creation time (sort `added`).
    var created: Int64 = 0
    /// From the metadata: genres, runtime (else `runtime_expected`), FSK, year (else from the date).
    var genres: [MetadataRecord.Genre] = []
    /// Genre families (with `miscellaneous` if a genre has none) and the IDs of the genres without a family.
    var families: [String] = []
    var other: [String] = []
    var runtime: Double?
    var fsk: Int?
    var year: Int?
    /// Original variant in a DVD disc image with MPEG-2 (conversion `convert_video` possible).
    var dvd = false
    /// Variant `converted` with H.264 (result of `convert_video`).
    var converted = false
    /// All variants are on files that are missing (only the sidecar is still there; server session 20).
    var discImageMissing = false
    /// A variant is on a file that was still growing at the last scan (copy in progress; server session 21).
    var beingCopied = false
    /// Formats, best resolution and HDR of the reachable variants (server session 73, job 68).
    var format = FormatFeature()
    /// A variant has places the disc could not be read (Catalog+Integrity.swift).
    var damaged = false
}

/// Formats of a title's variants for `TitleSummary.formats`, `resolution`, `hdr` (server session 73, job 68).
/// By resolution, not by origin: a 1080p MKV is `bluray`, a converted DVD is `dvd`; only `hddvd` comes from the file name (HDDVDName). The width
/// counts too, because variants without letterbox bars are flatter (1920x800 is 1080p).
struct FormatFeature: Sendable, Equatable {
    /// 3 uhd, 2 bluray, 1 dvd
    var levels = Set<Int>()
    var hddvd = false
    var width = 0, height = 0
    var hdr = Set<String>()
    /// Languages of the audio tracks (ISO 639-2/B) over all variants
    var audio = Set<String>()

    static func level(width: Int, height: Int) -> Int? {
        guard width > 0, height > 0 else { return nil }
        if width >= 3000 || height > 1100 { return 3 }
        if width >= 1200 || height > 600 { return 2 }
        return 1
    }

    mutating func take(width b: Int?, height h: Int?, hdrJSON: String?, path: String) {
        guard let b, let h, let st = Self.level(width: b, height: h) else { return }
        if HDDVDName.isHDDVD(path: path, width: b, height: h) { hddvd = true } else { levels.insert(st) }
        if (Self.level(width: width, height: height) ?? 0, width) < (st, b) { width = b; height = h }
        if let j = hdrJSON, let a = try? Catalog.fromJSON([String].self, j) {
            hdr.formUnion(a.filter { $0 != HDR.sdr.rawValue })
        }
    }

    var formats: [String]? {
        let r = [(levels.contains(3), "uhd"), (levels.contains(2), "bluray"), (hddvd, "hddvd"), (levels.contains(1), "dvd")].filter(\.0).map(\.1)
        return r.isEmpty ? nil : r
    }

    var resolution: String? {
        switch Self.level(width: width, height: height) {
        case 3: return "2160p"
        case 2: return width >= 1800 || height > 800 ? "1080p" : "720p"
        case 1: return height > 500 ? "576p" : "480p"
        default: return nil
        }
    }

    /// In the order of the known kinds, unknown ones after.
    var hdrList: [HDR]? {
        guard !hdr.isEmpty else { return nil }
        let known = HDR.known.map(\.rawValue)
        return hdr.sorted { (known.firstIndex(of: $0) ?? 99, $0) < (known.firstIndex(of: $1) ?? 99, $1) }.map(HDR.init(rawValue:))
    }
}

/// From one variant: does it count as a DVD original or as a converted variant? (title list, `conversion`)
struct VariantFeature: Sendable {
    var dvd = false, converted = false
    mutating func take(kind: String, role: String, videoCodec: String?, label: String?) {
        if role == FileRole.original.rawValue, kind == FileKind.iso.rawValue || kind == FileKind.img.rawValue, videoCodec == VideoCodec.mpeg2.rawValue { dvd = true }
        if role == FileRole.conversion.rawValue, videoCodec == VideoCodec.h264.rawValue, label == "converted" { converted = true }
    }
}

/// Filter and order for `GET /titles` (besides status, kind, series, search).
struct TitleFilter: Sendable, Equatable {
    enum Sort: String, Sendable, CaseIterable { case name, year, added, runtime }
    /// Family (ID or name de/en), Q-ID or name of a genre from Wikidata (case-insensitive)
    var genre: String?
    var yearFrom: Int?
    var yearTo: Int?
    /// Only titles with a known FSK <= value
    var fsk: Int?
    var sort: Sort?
    var descending = false
    /// "de" or "en" (genre names of the summary)
    var language = "de"
    /// Only titles with this DVD conversion status (repeated: any one of them).
    var conversion: [ConversionStatus] = []
    /// Only available (true) or unavailable (false) titles (`?available=`, server session 21).
    var available: Bool?
    /// Only titles with a variant in one of these formats (`?format=uhd`, repeated: any one of them; server session 73).
    var format: [String] = []
    /// Only titles with (true) or without (false) an HDR variant (`?hdr=`, server session 73).
    var hdr: Bool?
    /// Only titles with (true) or without (false) a damaged variant (`?damaged=`).
    var damaged: Bool?
    /// Only titles with an audio track in this language, only titles without one (ISO 639-2/B; MCP search_titles).
    var audio: String?
    var withoutAudio: String?

    var empty: Bool { genre == nil && yearFrom == nil && yearTo == nil && fsk == nil }
}

/// Result of `PUT /titles/{id}/identity`.
enum IdentityResult {
    case notFound
    case stale(etag: String)
    case locked(Identity)
    case invalid(field: String, message: Message)
    case changed(Identity, etag: String)
}

extension Catalog {
    /// Per source folder: is it present right now? Once per request.
    func reachability() -> [String: Bool] {
        Dictionary(sources.map { ($0.path, Posix.info($0.path)?.isDirectory == true && !sourceAway($0.path)) }, uniquingKeysWith: { a, _ in a })
    }

    static func etag(_ title: Int64, _ version: Int64) -> String { "\"\(titleId(title))-v\(version)\"" }

    /// Without the lock (the caller holds it).
    func titleRaw(_ n: Int64) throws -> (Identity, TitleKind, version: Int64)? {
        let s = try db.instruction("SELECT identity, kind, version FROM title WHERE id = ?")
        s.bindTo(1, n)
        guard try s.line() else { return nil }
        return (try Self.fromJSON(Identity.self, s.text(0)), TitleKind(rawValue: s.text(1)), s.number(2))
    }

    /// Without the lock (the caller holds it).
    func lines() throws -> [TitleLine] {
        if let z = titleMemory { return z }
        var sources: [Int64: Set<String>] = [:]
        var features: [Int64: VariantFeature] = [:]
        var formats: [Int64: FormatFeature] = [:]
        var missing = Set<Int64>(), copied = Set<Int64>()
        let q = try db.instruction("SELECT f.title, d.source, f.kind, f.role, json_extract(f.tech, '$.video.codec'), f.label, d.missing, d.id, d.path, json_extract(f.tech, '$.video.width'), json_extract(f.tech, '$.video.height'), json_extract(f.tech, '$.video.hdr'), (SELECT group_concat(json_extract(value, '$.language')) FROM json_each(f.tech, '$.audio')) FROM variant f JOIN file d ON d.id = f.place")
        while try q.line() {
            // Variant on a missing file: neither available nor convertible
            if q.numberOrNil(6) != nil { missing.insert(q.number(0)); continue }
            // File is still being copied: unavailable until the scan sees it complete
            if beingCopied.contains(q.number(7)) { copied.insert(q.number(0)); continue }
            // Behind a link whose target is missing (disk not mounted): `source_unreachable`
            if behindLinkWithoutTarget(source: q.text(1), path: q.text(8)) { continue }
            sources[q.number(0), default: []].insert(q.text(1))
            features[q.number(0), default: VariantFeature()].take(kind: q.text(2), role: q.text(3), videoCodec: q.textOrNil(4), label: q.textOrNil(5))
            formats[q.number(0), default: FormatFeature()].take(width: q.numberOrNil(9).map(Int.init), height: q.numberOrNil(10).map(Int.init), hdrJSON: q.textOrNil(11), path: q.text(8))
            for l in (q.textOrNil(12) ?? "").split(separator: ",") { formats[q.number(0), default: FormatFeature()].audio.insert(LanguageCode.normalize(String(l)) ?? String(l)) }
        }
        // Poster from the lookup, else a thumbnail (server session 22), else the candidate's image (session 60)
        var origin: [Int64: String] = [:]
        for k in try titleWithCandidatePoster() { origin[k] = "candidate" }
        let v = try db.instruction("SELECT title FROM thumbnail")
        while try v.line() { origin[v.number(0)] = "thumbnail" }
        let p = try db.instruction("SELECT title FROM lookup WHERE poster IS NOT NULL")
        while try p.line() { origin[p.number(0)] = "lookup" }
        let posters = try seriesPoster()
        let meta = try allMetadata()
        // Backdrop (server session 73): lookup of the title, else of the series, else a still; logos per TMDB entry
        var backdrop: [Int64: String] = [:]
        for t in try visibleStills() { backdrop[t] = "still" }
        for t in try db.instruction("SELECT title FROM lookup WHERE backdrop IS NOT NULL").allNumbers() { backdrop[t] = "lookup" }
        let seriesHg = try seriesBackgrounds(), logos = try logoKnown(), damaged = try integrityDamaged()
        let s = try db.instruction("SELECT id, kind, identity, created FROM title")
        var r: [TitleLine] = []
        var familiesPerGenre: [String: [String]] = [:]
        while try s.line() {
            let id = s.number(0)
            let i = try Self.fromJSON(Identity.self, s.text(2))
            r.append(Self.line(id: id, kind: TitleKind(rawValue: s.text(1)), identity: i, created: s.number(3), sources: sources[id] ?? [],
                                posterOrigin: origin[id], seriesPoster: i.series.map(Self.seriesId).flatMap { posters[$0] } != nil,
                                metadata: meta[id], families: &familiesPerGenre))
            if let m = features[id] { r[r.count - 1].dvd = m.dvd; r[r.count - 1].converted = m.converted }
            if let f = formats[id] { r[r.count - 1].format = f }
            Self.imagesSet(&r[r.count - 1], own: backdrop[id], seriesBackgrounds: seriesHg, logos: logos)
            r[r.count - 1].discImageMissing = missing.contains(id) && (sources[id] ?? []).isEmpty
            r[r.count - 1].beingCopied = copied.contains(id)
            r[r.count - 1].damaged = damaged.contains(id)
        }
        r.sort(by: Self.before)
        titleMemory = r
        return r
    }

    /// Catalog order, except that episodes of the same series are ordered by season and episode (search).
    static func episodesBefore(_ a: TitleLine, _ b: TitleLine) -> Bool {
        (a.sort, a.identity.series?.title ?? "", a.identity.series?.season ?? 0, a.identity.series?.episode ?? 0, a.identity.year ?? 0, a.id)
            < (b.sort, b.identity.series?.title ?? "", b.identity.series?.season ?? 0, b.identity.series?.episode ?? 0, b.identity.year ?? 0, b.id)
    }

    /// Catalog order of the title list: sort name, year, number.
    static func before(_ a: TitleLine, _ b: TitleLine) -> Bool {
        (a.sort, a.identity.year ?? 0, a.id) < (b.sort, b.identity.year ?? 0, b.id)
    }

    /// One line of the title list from the parts that `lines()` reads for all titles and `linesRenew` per title.
    /// `posterOrigin`: own image (`lookup`, `thumbnail`, `candidate`); the series poster takes precedence over the candidate
    /// and is what `GET /titles/{id}/images/poster` returns before the thumbnail.
    static func line(id: Int64, kind: TitleKind, identity i: Identity, created: Int64, sources: Set<String>, posterOrigin: String?,
                      seriesPoster: Bool, metadata m: MetadataRecord?, families memory: inout [String: [String]]) -> TitleLine {
        let own = posterOrigin == "candidate" && seriesPoster ? nil : posterOrigin
        let poster = own != nil
        let episodeTitle = ([i.series?.episodeTitle] + (m.map { Array($0.episodeTitle.values).sorted() } ?? [])).compactMap { $0 }
        let target = TitleSearch.SearchForm(title: i.title, originalTitle: i.originalTitle, series: i.series?.title,
                                       episodeTitle: episodeTitle.isEmpty ? nil : episodeTitle.joined(separator: " "),
                                       season: i.series?.season, episode: i.series?.episode,
                                       year: i.year ?? m?.releaseDate.flatMap { Int($0.prefix(4)) },
                                       cast: m?.cast ?? [], director: m?.director ?? [],
                                       content: m.map { Array($0.description.values) + Array($0.content.values) } ?? [],
                                       otherNames: MetadataRecord.textLanguages.compactMap { m?.names[$0] })
        var z = TitleLine(id: id, kind: kind, identity: i, sort: Search.sort(i.title), target: target, sources: sources, poster: poster,
                           seriesPoster: !poster && seriesPoster ? i.series.map(seriesId) : nil,
                           created: created, genres: m?.genres ?? [], runtime: m?.runtime ?? i.runtimeExpected, fsk: m?.fsk,
                           year: i.year ?? m?.releaseDate.flatMap { Int($0.prefix(4)) })
        z.posterOrigin = seriesPoster && (own == nil || own == "thumbnail") ? "series" : own
        if let m, !m.genres.isEmpty { (z.families, z.other) = MetadataRecord.families(m.genres, memory: &memory) }
        return z
    }

    /// Without the lock. Replaces only the lines of these titles in the title list memory (read anew; a
    /// deleted title drops out, a new one goes to its place in the order), instead of clearing the
    /// whole memory (offen.md 56: 0.5 s per change with 10,000 titles). With many
    /// titles at once (scanning a whole folder), rebuilding is cheaper.
    func linesRenew<S: Sequence>(_ title: S) throws where S.Element == Int64 {
        guard var z = titleMemory else { return }
        let ids = Set(title)
        guard !ids.isEmpty else { return }
        guard ids.count <= Self.linesSingleAtMost else { titleMemory = nil; return }
        titleMemory = nil
        z.removeAll { ids.contains($0.id) }
        var familiesPerGenre: [String: [String]] = [:]
        let t = try db.instruction("SELECT kind, identity, created FROM title WHERE id = ?")
        let q = try db.instruction("SELECT d.source, f.kind, f.role, json_extract(f.tech, '$.video.codec'), f.label, d.missing, d.id, d.path, json_extract(f.tech, '$.video.width'), json_extract(f.tech, '$.video.height'), json_extract(f.tech, '$.video.hdr') FROM variant f JOIN file d ON d.id = f.place WHERE f.title = ?")
        let p = try db.instruction("SELECT poster IS NOT NULL FROM lookup WHERE title = ?")
        let v = try db.instruction("SELECT 1 FROM thumbnail WHERE title = ?")
        let m = try db.instruction("SELECT data FROM metadata WHERE title = ?")
        let sp = try db.instruction("SELECT 1 FROM series_lookup WHERE series = ? AND poster IS NOT NULL")
        let hg = try db.instruction("SELECT backdrop IS NOT NULL FROM lookup WHERE title = ?")
        let sb = try db.instruction("SELECT approval FROM backdrop_image WHERE title = ?")
        let seriesHg = try seriesBackgrounds(), logos = try logoKnown()
        for id in ids.sorted() {
            t.reset(); t.bindTo(1, id)
            guard try t.line() else { continue }
            let i = try Self.fromJSON(Identity.self, t.text(1))
            let kind = TitleKind(rawValue: t.text(0)), created = t.number(2)
            q.reset(); q.bindTo(1, id)
            var sources = Set<String>()
            var feature = VariantFeature()
            var format = FormatFeature()
            var missing = false, copied = false
            while try q.line() {
                if q.numberOrNil(5) != nil { missing = true; continue }
                if beingCopied.contains(q.number(6)) { copied = true; continue }
                if behindLinkWithoutTarget(source: q.text(0), path: q.text(7)) { continue }
                sources.insert(q.text(0))
                feature.take(kind: q.text(1), role: q.text(2), videoCodec: q.textOrNil(3), label: q.textOrNil(4))
                format.take(width: q.numberOrNil(8).map(Int.init), height: q.numberOrNil(9).map(Int.init), hdrJSON: q.textOrNil(10), path: q.text(7))
            }
            p.reset(); p.bindTo(1, id)
            v.reset(); v.bindTo(1, id)
            let origin: String? = try p.line() && p.number(0) == 1 ? "lookup" : v.line() ? "thumbnail"
                : candidatePoster(id) != nil ? "candidate" : nil
            m.reset(); m.bindTo(1, id)
            let meta = try m.line() ? (try? Self.fromJSON(MetadataRecord.self, m.text(0))).flatMap { $0.empty ? nil : $0 } : nil
            var poster = false
            if let k = i.series.map(Self.seriesId) { sp.reset(); sp.bindTo(1, k); poster = try sp.line() }
            var new = Self.line(id: id, kind: kind, identity: i, created: created, sources: sources, posterOrigin: origin,
                                 seriesPoster: poster, metadata: meta, families: &familiesPerGenre)
            new.dvd = feature.dvd; new.converted = feature.converted
            new.format = format
            hg.reset(); hg.bindTo(1, id)
            sb.reset(); sb.bindTo(1, id)
            Self.imagesSet(&new, own: try hg.line() && hg.number(0) == 1 ? "lookup" : try sb.line() && stillVisible(sb.text(0)) ? "still" : nil,
                              seriesBackgrounds: seriesHg, logos: logos)
            new.discImageMissing = missing && sources.isEmpty
            new.beingCopied = copied
            new.damaged = try !integrityDamaged(title: id).isEmpty
            z.insert(new, at: Self.insertionPoint(z, new))
        }
        titleMemory = z
    }

    /// Backdrop and logo of a line (server session 73): like `images(_:)` of the detail view, the title's backdrop
    /// from the lookup before the series' before the still; a movie's logo is its own, an episode's is its series'.
    static func imagesSet(_ z: inout TitleLine, own: String?, seriesBackgrounds: Set<String>, logos: Set<String>) {
        let series = z.identity.series.map(seriesId)
        if own == "lookup" { z.backdropOrigin = "lookup" }
        else if let series, seriesBackgrounds.contains(series) { z.backdropOrigin = "series" }
        else { z.backdropOrigin = own }
        if let s = z.identity.series { z.logo = s.tmdbId.map { logos.contains("tv:\($0)") } ?? false }
        else { z.logo = z.identity.tmdbId.map { logos.contains("movie:\($0)") } ?? false }
    }

    /// First position in the sorted list that does not come before `new` (binary search).
    static func insertionPoint(_ z: [TitleLine], _ new: TitleLine) -> Int {
        var u = 0, o = z.count
        while u < o {
            let m = (u + o) / 2
            if before(z[m], new) { u = m + 1 } else { o = m }
        }
        return u
    }

    /// Without the lock. The lines of all episodes of a series (series poster changed).
    func linesRenew(series identifier: String) throws {
        guard let z = titleMemory else { return }
        try linesRenew(z.lazy.filter { $0.identity.series.map(Self.seriesId) == identifier }.map(\.id))
    }

    /// From this many titles per change on, the server rebuilds the whole list (about the duration of the rebuild).
    static let linesSingleAtMost = 2000

    /// Conversion status of a DVD variant (`TitleSummary.conversion`); `job` is the title's open `convert_video`.
    static func conversion(_ z: TitleLine, job: JobStatus?) -> ConversionStatus? {
        if z.converted { return .done }
        if job == .running { return .running }
        if job == .waiting { return .waiting }
        return z.dvd ? .possible : nil
    }

    static func short(_ z: TitleLine, relevance: Double? = nil, reachable: [String: Bool], language: String = "de",
                     jobs: [Int64: JobStatus] = [:]) -> TitleSummary {
        let genres = GenreFamilies.names(families: z.families, other: z.other, language: language) { id in
            z.genres.first { $0.id == id }.flatMap { MetadataRecord.text($0.name, language) }
        }
        var k = TitleSummary(id: titleId(z.id), kind: z.kind, title: z.identity.title, originalTitle: z.identity.originalTitle,
                          year: z.year, status: z.identity.status, series: z.identity.series,
                          runtimeExpected: z.identity.runtimeExpected, poster: z.poster ? posterPath(z.id) : z.seriesPoster.map(seriesPosterPath), tmdbId: z.identity.tmdbId,
                          relevance: relevance, available: z.sources.contains { reachable[$0] == true },
                          genres: genres.isEmpty ? nil : genres, runtime: z.runtime)
        if !k.available { k.availableReason = z.discImageMissing ? "disc_image_missing" : z.beingCopied ? "being_copied" : "source_unreachable" }
        k.conversion = conversion(z, job: jobs[z.id])
        if k.poster != nil { k.posterOrigin = z.posterOrigin }
        if let h = z.backdropOrigin { k.backdrop = backgroundPath(z.id); k.backdropOrigin = h }
        if z.logo { k.logo = logoPath(z.id) }
        k.formats = z.format.formats
        k.resolution = z.format.resolution
        k.hdr = z.format.hdrList
        if z.damaged { k.damaged = true }
        return k
    }

    static func matches(_ z: TitleLine, _ f: TitleFilter) -> Bool {
        if let g = f.genre {
            if let family = GenreFamilies.find(g) {
                guard z.families.contains(family.id) else { return false }
            } else {
                let k = g.lowercased()
                guard z.genres.contains(where: { $0.id.lowercased() == k || $0.name.values.contains { $0.lowercased() == k } }) else { return false }
            }
        }
        if f.yearFrom != nil || f.yearTo != nil {
            guard let j = z.year, j >= (f.yearFrom ?? .min), j <= (f.yearTo ?? .max) else { return false }
        }
        if let limit = f.fsk {
            guard let x = z.fsk, x <= limit else { return false }
        }
        return true
    }

    /// Order by `sort`; titles without a value always come last, ties keep the catalog order.
    static func sort(_ t: inout [(TitleLine, TitleSearch.Hit?)], _ f: TitleFilter) {
        guard let s = f.sort else { return }
        let fromPoint = f.descending
        // Compute keys once and sort indices: TitleLine is large, swapping is costly
        // (load test offen.md 56: 10,000 titles by year from 107 ms to a few ms in the debug build).
        var episode = Array(t.indices)
        if s == .name {
            let names = t.map(\.0.sort)
            episode.sort { a, b in names[a] == names[b] ? a < b : (fromPoint ? names[a] > names[b] : names[a] < names[b]) }
        } else {
            let values: [Double?] = t.map { z in
                switch s {
                case .year: z.0.year.map(Double.init)
                case .added: Double(z.0.created)
                case .runtime: z.0.runtime
                case .name: nil
                }
            }
            episode.sort { a, b in
                switch (values[a], values[b]) {
                case let (x?, y?): x == y ? a < b : (fromPoint ? x > y : x < y)
                case (.some, nil): true
                case (nil, .some): false
                default: a < b
                }
            }
        }
        t = episode.map { t[$0] }
    }

    /// `GET /genres`: per genre family the number of titles, most frequent first (ties in the
    /// order of `GenreFamilies.all`), `miscellaneous` last; within each family the genres from
    /// Wikidata with their count. A title counts once per family.
    func genres(language: String) throws -> GenreList {
        let all = try db.withLock { try lines() }
        let s = GenreFamilies.isEnglish(language) ? "en" : "de"
        var perFamily: [String: Int] = [:]
        var perGenre: [String: [String: (MetadataRecord.Genre, Int)]] = [:]
        var memory: [String: [String]] = [:]
        for z in all {
            for f in z.families { perFamily[f, default: 0] += 1 }
            for g in z.genres {
                var families = MetadataRecord.families([g], memory: &memory).families
                if families.isEmpty { families = [GenreFamilies.miscellaneous] }
                for f in families { perGenre[f, default: [:]][g.id, default: (g, 0)].1 += 1 }
            }
        }
        func sort(_ a: Genre, _ b: Genre) -> Bool { (b.count, a.name.lowercased()) < (a.count, b.name.lowercased()) }
        let e = perFamily.compactMap { id, n -> Genre? in
            guard let f = GenreFamilies.family(id) else { return nil }
            let parts = (perGenre[id] ?? [:]).values.compactMap { g, n in
                MetadataRecord.text(g.name, s).map { Genre(id: g.id, name: $0, count: n) }
            }.sorted(by: sort)
            return Genre(id: id, name: f.name(s), count: n, genres: parts)
        }.sorted { a, b in
            let sa = a.id == GenreFamilies.miscellaneous, sb = b.id == GenreFamilies.miscellaneous
            if sa != sb { return sb }
            return a.count != b.count ? a.count > b.count : GenreFamilies.position(a.id) < GenreFamilies.position(b.id)
        }
        return GenreList(items: e, language: LanguageCode.normalize(s) ?? "ger")
    }

    /// Short forms of single titles by their ID (`tit-3`), for lists that only know numbers.
    func summaries(_ numbers: [Int64], language: String) throws -> [String: TitleSummary] {
        let wanted = Set(numbers), (all, jobs) = try db.withLock { (try lines(), try openVideoJobs()) }, reachable = reachability()
        return Dictionary(all.filter { wanted.contains($0.id) }.map { (Self.titleId($0.id), Self.short($0, reachable: reachable, language: language, jobs: jobs)) },
                          uniquingKeysWith: { a, _ in a })
    }

    /// `GET /titles`. `fromPoint` is the position from the cursor.
    func titleSearch(search: String?, status: [MatchStatus], kind: TitleKind?, series: Int?, seriesId: String? = nil,
                     filter: TitleFilter = TitleFilter(), profile: ProfileLine? = nil, limit: Int, fromPoint: Int, reachable: [String: Bool]) throws -> SearchResult {
        let (all, jobs) = try db.withLock { (try lines(), try openVideoJobs()) }
        let request = TitleSearch.Request(search ?? "")
        var hit: [(TitleLine, TitleSearch.Hit?)] = []
        for z in all {
            if !status.isEmpty, !status.contains(z.identity.status) { continue }
            if let kind, z.kind != kind { continue }
            if let series, z.identity.series?.tmdbId != series { continue }
            if let seriesId, z.identity.series.map(Self.seriesId) != seriesId { continue }
            if !filter.empty, !Self.matches(z, filter) { continue }
            if let v = filter.available, z.sources.contains(where: { reachable[$0] == true }) != v { continue }
            if !filter.format.isEmpty, !(z.format.formats ?? []).contains(where: filter.format.contains) { continue }
            if let h = filter.hdr, z.format.hdr.isEmpty == h { continue }
            if let b = filter.damaged, z.damaged != b { continue }
            if let l = filter.audio, !z.format.audio.contains(l) { continue }
            // Without any known language nothing can be said about it
            if let l = filter.withoutAudio, z.format.audio.isEmpty || z.format.audio.contains(l) { continue }
            if !filter.conversion.isEmpty {
                guard let u = Self.conversion(z, job: jobs[z.id]), filter.conversion.contains(u) else { continue }
            }
            // Age rating of the profile (server session 14): like a filter, before paging
            if let p = profile, !p.seesEverything, !p.sees(z) { continue }
            if request.empty { hit.append((z, nil)); continue }
            if let r = TitleSearch.hit(request, z.target) { hit.append((z, r)) }
        }
        if filter.sort != nil { Self.sort(&hit, filter) } else if !request.empty {
            // Quality, then catalog order; episodes of a series by season and episode
            // Integer keys (rank, coverage, catalog order) instead of comparing lines: otherwise sorting 10,000
            // hits takes longer than the search itself (load test)
            let key = hit.map { $0.1!.rank * 10_000 + Int(((1 - $0.1!.coverage) * 9999).rounded()) }
            var episode = Array(hit.indices)
            episode.sort { a, b in key[a] != key[b] ? key[a] < key[b] : a < b }
            // Episodes of the same series sit together in the catalog: there, by season and episode
            var i = 0
            while i < episode.count {
                var j = i + 1
                if let series = hit[episode[i]].0.identity.series?.title {
                    while j < episode.count, key[episode[j]] == key[episode[i]], hit[episode[j]].0.identity.series?.title == series { j += 1 }
                    if j - i > 1 { episode[i..<j].sort { Self.episodesBefore(hit[$0].0, hit[$1].0) } }
                }
                i = j
            }
            hit = episode.map { hit[$0] }
        }
        let page = hit.dropFirst(fromPoint).prefix(limit)
        let items = page.map { z, r in
            var k = Self.short(z, relevance: r?.relevance, reachable: reachable, language: filter.language, jobs: jobs)
            k.matchReason = r?.reason
            return k
        }
        let next = fromPoint + items.count
        return SearchResult(items: items, next: next < hit.count ? "s\(next)" : nil, total: hit.count)
    }

    /// Variants as `File`; `title` or `variant` selects.
    private func files(title: Int64? = nil, variant: Int64? = nil, reachable: [String: Bool]) throws -> [File] {
        let s = try db.instruction("""
            SELECT f.id, f.title, f.kind, f.role, f.derived_from, f.label, f.tech,
                   d.id, d.source, d.path, d.size, d.watched, d.missing, d.sha256, d.changed
            FROM variant f JOIN file d ON d.id = f.place
            WHERE \(title != nil ? "f.title" : "f.id") = ? ORDER BY f.role <> 'original',
                  coalesce(json_extract(f.tech, '$.encrypted'), 0), f.id
            """)
        s.bindTo(1, title ?? variant ?? 0)
        let names = Dictionary(sources.map { ($0.path, $0.id) }, uniquingKeysWith: { a, _ in a })
        let double = try db.instruction("SELECT id, source, path, size, watched FROM file WHERE double_from = ? ORDER BY id")
        var r: [File] = []
        while try s.line() {
            let sourcePath = s.text(8)
            let size = s.number(10)
            // If the file is missing (only the sidecar is there), `last_seen` names the scan that missed it
            let missing = s.numberOrNil(12)
            let sha256 = s.textOrNil(13)
            let place = Location(id: Self.placeId(s.number(7)), sourceId: names[sourcePath] ?? "qu-?", path: s.text(9),
                                  size: size, sha256: sha256, lastSeen: TimeFormat.iso(missing ?? max(s.number(11), lastLook[sourcePath] ?? 0)),
                                  reachable: missing == nil && reachable[sourcePath] == true && !behindLinkWithoutTarget(source: sourcePath, path: s.text(9)))
            // Hard links and links to the same file (Catalog+Double)
            var places = [place]
            double.reset(); double.bindTo(1, s.number(7))
            while try double.line() {
                places.append(Location(id: Self.placeId(double.number(0)), sourceId: names[double.text(1)] ?? "qu-?", path: double.text(2),
                                        size: double.number(3), sha256: sha256, lastSeen: TimeFormat.iso(max(double.number(4), lastLook[double.text(1)] ?? 0)),
                                        reachable: reachable[double.text(1)] == true && !inKeptFolder(source: double.text(1), path: double.text(2))))
            }
            r.append(File(id: Self.fileId(s.number(0)), titleId: Self.titleId(s.number(1)), kind: FileKind(rawValue: s.text(2)),
                           role: FileRole(rawValue: s.text(3)), derivedFrom: s.numberOrNil(4).map(Self.fileId),
                           origin: s.text(3) == FileRole.conversion.rawValue ? .converter : .original, label: s.textOrNil(5), size: size, sha256: sha256, locations: places,
                           tech: try Self.fromJSON(Tech.self, s.text(6)), integrity: try integrityResult(s.number(0), size: size, changed: s.number(14))))
        }
        // Companion audio: tracks of the valid audio file after the own ones (server job 70)
        for k in r.indices {
            if r[k].tech.discFormat == nil, let v = r[k].tech.video,
               HDDVDName.isHDDVD(path: r[k].locations[0].path, width: v.width, height: v.height) { r[k].tech.discFormat = .hddvd }
            guard let n = AccessGrant.number(r[k].id, prefix: "dat-") else { continue }
            r[k].tech.audio += try companionAudioTracks(n)
        }
        return r
    }

    func title(_ n: Int64, reachable: [String: Bool], language: String = "de") throws -> (Title, etag: String)? {
        try db.withLock {
            let s = try db.instruction("SELECT kind, identity, version, created, changed FROM title WHERE id = ?")
            s.bindTo(1, n)
            guard try s.line() else { return nil }
            let meta = try metadataRaw(n)
            let t = Title(id: Self.titleId(n), kind: TitleKind(rawValue: s.text(0)),
                          identity: try Self.fromJSON(Identity.self, s.text(1)),
                          variants: try files(title: n, reachable: reachable),
                          images: try images(n),
                          metadata: meta.flatMap { $0.0.empty ? nil : $0.0.forValue(language: language, fetched: $0.fetched) },
                          createdAt: TimeFormat.iso(s.number(3)), changedAt: TimeFormat.iso(s.number(4)),
                          lastCheck: try checkReportsRaw(n).first?.short)
            // Language belongs in the ETag: the same version in en is a different representation
            var etag = Self.etag(n, s.number(2), metadata: meta?.fetched)
            if meta != nil, language != "de" { etag = String(etag.dropLast()) + "-\(language)\"" }
            return (t, etag)
        }
    }

    func identity(_ n: Int64) throws -> (Identity, etag: String)? {
        try db.withLock { try titleRaw(n).map { ($0.0, Self.etag(n, $0.version)) } }
    }

    /// nil if the title does not exist.
    func variants(title n: Int64, reachable: [String: Bool]) throws -> [File]? {
        try db.withLock {
            guard try titleRaw(n) != nil else { return nil }
            return try files(title: n, reachable: reachable)
        }
    }

    func file(_ variant: Int64, reachable: [String: Bool]) throws -> File? {
        if Self.isCompanionAudio(variant) { return try db.withLock { try companionAudioFile(variant, reachable: reachable) } }
        return try db.withLock { try files(variant: variant, reachable: reachable).first }
    }

    // MARK: Change identity

    /// Rules from the specification (`PUT /titles/{id}/identity`): `confirmed` locks, a locked
    /// title changes only with `locked: false` in the same call, `If-Match` guards against concurrent
    /// changes. A new `tmdb_id` or `wikidata_id` becomes `suggestion` (fetching data comes with
    /// enrichment). The caller updates the sidecar files afterwards (`sidecarsWrite`).
    func identityChange(_ n: Int64, _ a: IdentityChange, ifEqual: String?, from: String,
                           now: Int64) throws -> IdentityResult {
        let r = try db.withLock { () throws -> IdentityResult in
            try db.transaction {
                guard let (old, oldKind, version) = try titleRaw(n) else { return .notFound }
                let etag = Self.etag(n, version)
                if let w = ifEqual, w != "*", !w.split(separator: ",").contains(where: { Self.withoutMetadataAddition($0.withoutBorder(" ")) == etag }) {
                    return .stale(etag: etag)
                }
                if old.locked, a.locked != false { return .locked(old) }

                var i = old
                var kind = oldKind
                if let t = a.title {
                    let t = t.withoutBorder(" ")
                    guard !t.isEmpty, t.count <= 300 else { return .invalid(field: "title", message: Message("length", ["from": .whole(1), "to": .whole(300)])) }
                    i.title = t
                }
                switch a.originalTitle { case .unchanged: break; case .delete: i.originalTitle = nil; case let .set(o): i.originalTitle = o }
                switch a.year {
                case .unchanged: break
                case .delete: i.year = nil
                case let .set(j):
                    guard (1870...2100).contains(j) else { return .invalid(field: "year", message: Message("range_between", ["from": .whole(1870), "to": .whole(2100)])) }
                    i.year = j
                }
                var newId = false
                switch a.tmdbId {
                case .unchanged: break
                case .delete: i.tmdbId = nil
                case let .set(t):
                    guard t > 0 else { return .invalid(field: "tmdb_id", message: Message("positive_number")) }
                    newId = newId || t != old.tmdbId
                    i.tmdbId = t
                }
                switch a.wikidataId {
                case .unchanged: break
                case .delete: i.wikidataId = nil
                case let .set(w):
                    guard w.count >= 2, w.first == "Q", w.dropFirst().allSatisfy(\.isNumber) else {
                        return .invalid(field: "wikidata_id", message: Message("wikidata_id"))
                    }
                    newId = newId || w != old.wikidataId
                    i.wikidataId = w
                }
                switch a.series { case .unchanged: break; case .delete: i.series = nil; case let .set(s): i.series = s }
                if let new = a.kind {
                    guard new.isKnown else { return .invalid(field: "kind", message: Message("one_of", ["values": .list([.text("movie"), .text("episode"), .text("extra")])])) }
                    kind = new
                }
                if let s = a.status, !s.isKnown { return .invalid(field: "status", message: Message("one_of", ["values": .list([.text("confirmed"), .text("suggestion"), .text("open")])])) }
                if let note = a.note?.withoutBorder(" "), !note.isEmpty {
                    i.evidence.append(Evidence(field: "note", source: .user, value: .text(String(note.prefix(2000))), matches: nil))
                }

                if let s = a.status { i.status = s } else if newId { i.status = .suggestion }
                if a.locked == false {
                    i.locked = false; i.lockedAt = nil; i.lockedBy = nil
                }
                if i.status == .confirmed, a.status == .confirmed, a.locked != false {
                    i.locked = true; i.lockedAt = TimeFormat.iso(now); i.lockedBy = from
                } else if a.locked == true {
                    i.locked = true; i.lockedAt = TimeFormat.iso(now); i.lockedBy = from
                }
                i.origin = .user

                let s = try db.instruction("UPDATE title SET identity = ?, kind = ?, version = version + 1, changed = ? WHERE id = ?")
                s.bindTo(1, try Self.json(i)); s.bindTo(2, kind.rawValue); s.bindTo(3, now); s.bindTo(4, n)
                try s.done()
                return .changed(i, etag: Self.etag(n, version + 1))
            }
        }
        if case let .changed(i, _) = r {
            forget(title: [n])
            events?.sendMessage(.matchingChanged, ["title_id": .text(Self.titleId(n)), "status": .text(i.status.rawValue)])
        }
        return r
    }

    // MARK: Sidecar

    /// Writes `<file>.mediathek.json` next to every file with a variant of this title, each with
    /// all titles of that file, also next to every further location (hard link, link): otherwise an
    /// old sidecar stays there that a rebuilt catalog would adopt (The X-Files, docs/offen.md 38).
    /// Errors (source read-only) go to the log and abort nothing.
    @discardableResult
    func sidecarsWrite(title n: Int64, now: Int64 = Posix.now, quiet: Bool = false) -> Int {
        guard sidecarsOn else { return 0 }
        let targets: [(Place, [Place], [SidecarPerFile.TitlePart], FileKind, SidecarPerFile.Conversion?, Tech?, String?)]
        do {
            targets = try db.withLock {
                let o = try db.instruction("SELECT DISTINCT place FROM variant WHERE title = ?")
                o.bindTo(1, n)
                var placesIds: [Int64] = []
                while try o.line() { placesIds.append(o.number(0)) }
                var r: [(Place, [Place], [SidecarPerFile.TitlePart], FileKind, SidecarPerFile.Conversion?, Tech?, String?)] = []
                for id in placesIds {
                    guard let place = try places("SELECT id, source, path, size, changed FROM file WHERE id = ?", id).first else { continue }
                    let f = try db.instruction("SELECT f.title, f.playlist, f.tech, t.kind, t.identity, f.kind, f.id, f.role FROM variant f JOIN title t ON t.id = f.title WHERE f.place = ? ORDER BY f.id")
                    f.bindTo(1, id)
                    var parts: [SidecarPerFile.TitlePart] = []
                    var kind = TechnicalReader.fileKind(place.path)
                    var conversion: SidecarPerFile.Conversion?
                    var techniques: [Tech] = []
                    while try f.line() {
                        if f.text(7) == FileRole.conversion.rawValue, conversion == nil { conversion = try conversionForSidecar(variant: f.number(6), now: now) }
                        let tech = try Self.fromJSON(Tech.self, f.text(2))
                        techniques.append(tech)
                        parts.append(.init(titleId: Self.titleId(f.number(0)), kind: TitleKind(rawValue: f.text(3)),
                                           playlist: f.text(1).isEmpty ? nil : f.text(1), duration: tech.duration,
                                           identity: try Self.fromJSON(Identity.self, f.text(4))))
                        kind = FileKind(rawValue: f.text(5))
                    }
                    let further = try places("SELECT id, source, path, size, changed FROM file WHERE double_from = ? ORDER BY id", id)
                    // Tech only with exactly one variant and read video or audio (otherwise it is omitted)
                    let only = techniques.count == 1 && (techniques[0].video != nil || !techniques[0].audio.isEmpty) ? techniques[0] : nil
                    let h = try db.instruction("SELECT sha256 FROM file WHERE id = ?")
                    h.bindTo(1, id)
                    let sha256 = try h.line() ? h.textOrNil(0) : nil
                    r.append((place, further, parts, kind, conversion, only, sha256))
                }
                return r
            }
        } catch {
            logger.error("Sidecar for \(Self.titleId(n)): \(error)")
            return 0
        }
        var written = 0
        var failed = 0
        defer { sidecarResult(title: n, failed: failed > 0) }
        for (place, further, parts, kind, conversion, tech, sha256) in targets {
            let sc = SidecarPerFile(file: .init(kind: kind, size: Int64(place.size), sha256: sha256, paths: ([place] + further).map(\.path),
                                                 origin: conversion == nil ? nil : .converter, conversion: conversion, tech: tech), title: parts,
                                    writtenAt: TimeFormat.iso(now))
            for o in [place] + further {
                // Never into the empty mount point of a missing disk; caught up when it is back
                guard sourceReachable(o) else { failed += 1; continue }
                do {
                    try sc.writeFile(for: o.fullPath)
                    written += 1
                } catch {
                    failed += 1
                    if !quiet { logger.warning("Sidecar next to \(o.fullPath) not written: \(error)") }
                }
            }
        }
        return written
    }

    /// What the converter did for this variant (sidecar `file.conversion`, protocol round 3):
    /// from the finished job with this result, `source` = path of the original in the source.
    /// `converter` is the name of the token (the server does not know the version), `generated_at` the end
    /// of the job or the acceptance of the result. Without a job (e.g. entered by hand) nil.
    private func conversionForSidecar(variant: Int64, now: Int64) throws -> SidecarPerFile.Conversion? {
        let a = try db.instruction("""
            SELECT a.kind, a.creation, a.editor, a.finished, d.path FROM job a
            JOIN variant f ON f.id = ? JOIN variant o ON o.id = f.derived_from JOIN file d ON d.id = o.place
            WHERE a.result = ? ORDER BY a.id DESC LIMIT 1
            """)
        a.bindTo(1, variant); a.bindTo(2, variant)
        guard try a.line() else { return nil }
        let creation = try? Self.fromJSON(JobCreation.self, a.text(1))
        return SidecarPerFile.Conversion(kind: JobKind(rawValue: a.text(0)), source: a.text(4),
                                         target: creation?.target.flatMap { try? JSONValue.off($0) }, parameter: creation?.parameter,
                                         converter: a.textOrNil(2), generatedAt: TimeFormat.iso(a.numberOrNil(3) ?? now))
    }
}
