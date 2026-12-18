import CineviaProtocol
import Foundation

/// `POST /jobs/enqueue` and MCP `enqueue_dvds` (server session 18): `convert_video` for all
/// DVD titles with `conversion: possible` in one go, so that an operator can enqueue the whole collection (199
/// titles on the Pi) without naming every title or every season.
///
/// Order: films first, started ones (progress not watched, in any profile, most recently
/// watched first), then by year (newer first, without a year last), then by title; then series,
/// started ones first, otherwise by year of the earliest episode and name, per series season by season in playing order. A season
/// is not split at the limit (unless it alone is larger than the limit).
extension Catalog {
    struct EnqueuePlan {
        var movies: [TitleLine]
        var seasons: [[TitleLine]]
        var possible: Int { movies.count + seasons.reduce(0) { $0 + $1.count } }

        /// The first titles up to `limit`, whole seasons.
        func selection(_ limit: Int) -> [TitleLine] {
            var r = Array(movies.prefix(limit))
            for block in seasons {
                let freeSpace = limit - r.count
                guard freeSpace > 0 else { break }
                if block.count <= freeSpace { r += block } else {
                    if r.isEmpty { r += block.prefix(freeSpace) }
                    break
                }
            }
            return r
        }
    }

    /// Candidates in enqueue order. Takes the lock.
    func enqueuePlan() throws -> EnqueuePlan {
        try db.withLock {
            let all = try lines()
            let open = try openVideoJobs()
            func series(_ z: TitleLine) -> String? { z.identity.series.map(Self.seriesId) }
            var watched: [Int64: Int64] = [:], started = Set<Int64>()
            let f = try db.instruction("SELECT title, max(changed), min(watched) FROM progress GROUP BY title", withoutPrework: true)
            while try f.line() {
                watched[f.number(0)] = f.number(1)
                if f.number(2) == 0 { started.insert(f.number(0)) }
            }
            // A series counts as started if any episode has progress (like the queue)
            var seriesWatched: [String: Int64] = [:]
            for z in all {
                if let k = series(z), let g = watched[z.id] { seriesWatched[k] = max(seriesWatched[k] ?? 0, g) }
            }
            let possible = all.filter { Self.conversion($0, job: open[$0.id]) == .possible }
            let movies = possible.filter { $0.identity.series == nil }.sorted { a, b in
                let ga = started.contains(a.id) ? watched[a.id] : nil, gb = started.contains(b.id) ? watched[b.id] : nil
                if (ga != nil) != (gb != nil) { return ga != nil }
                if let ga, let gb, ga != gb { return ga > gb }
                if (a.year ?? Int.min) != (b.year ?? Int.min) { return (a.year ?? Int.min) > (b.year ?? Int.min) }
                if a.sort != b.sort { return a.sort < b.sort }
                return a.id < b.id
            }
            var perSeries: [String: [TitleLine]] = [:], name: [String: String] = [:], year: [String: Int] = [:]
            for z in possible {
                guard let k = series(z), let s = z.identity.series else { continue }
                perSeries[k, default: []].append(z)
                name[k] = s.title.lowercased()
                if let j = z.year { year[k] = min(year[k] ?? j, j) }
            }
            // like the queue: started ones, then by year of the earliest episode, then by name
            let series = perSeries.keys.sorted { a, b in
                let ga = seriesWatched[a], gb = seriesWatched[b]
                if (ga != nil) != (gb != nil) { return ga != nil }
                if let ga, let gb, ga != gb { return ga > gb }
                if (year[a] ?? Int.min) != (year[b] ?? Int.min) { return (year[a] ?? Int.min) > (year[b] ?? Int.min) }
                if name[a] != name[b] { return (name[a] ?? "") < (name[b] ?? "") }
                return a < b
            }
            var seasons: [[TitleLine]] = []
            for k in series {
                let episodes = perSeries[k]!.sorted {
                    let a = $0.identity.series!, b = $1.identity.series!
                    return (a.season, a.episode, $0.id) < (b.season, b.episode, $1.id)
                }
                var block: [TitleLine] = []
                for z in episodes {
                    if let l = block.last, l.identity.series!.season != z.identity.series!.season { seasons.append(block); block = [] }
                    block.append(z)
                }
                if !block.isEmpty { seasons.append(block) }
            }
            return EnqueuePlan(movies: movies, seasons: seasons)
        }
    }

    func enqueue(_ e: Enqueue, now: Int64) async throws -> EnqueueResult {
        let limit = min(max(e.limit ?? Enqueue.limitStandard, 1), Enqueue.limitAtMost)
        let plan = try enqueuePlan()
        let selection = plan.selection(limit)
        let probe = e.probe == true
        var items = selection.map { z in
            EnqueueResult.Entry(titleId: Self.titleId(z.id), title: z.identity.title, year: z.year,
                               seriesId: z.identity.series.map(Self.seriesId), season: z.identity.series?.season,
                               episode: z.identity.series?.episode, duration: z.runtime)
        }
        // Without a running time from the metadata (episodes mostly have none): the duration of the original variant. Before,
        // only the films counted; the preview on the Pi said 30.6 h for 11 films and 133 episodes (nineteenth run).
        try techDurationBackfill(&items, title: selection.map(\.id))
        var new = selection.count, rejected: [BatchResult.Rejection] = []
        if !probe, !selection.isEmpty {
            let ids = items.map(\.titleId)
            let r = try await batchCreate(JobBatch(kind: .convertVideo, titleIds: ids, parameter: e.parameter), title: ids, now: now)
            let perTitle = Dictionary(r.items.compactMap { a in a.titleId.map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
            for i in items.indices {
                items[i].jobId = perTitle[items[i].titleId]?.id
                items[i].space = perTitle[items[i].titleId]?.space
            }
            new = r.new
            rejected = r.rejected
            let method = Set(rejected.map(\.titleId))
            items.removeAll { method.contains($0.titleId) }
        }
        // Addition (server session 22): thumbnails for DVD titles without a poster, independent of the limit
        var preview: Int?
        if e.thumbnails == true {
            let candidates = try thumbnailCandidates()
            if probe { preview = candidates.count } else {
                var n = 0
                for t in candidates {
                    do {
                        let a = try await jobPrepare(JobCreation(kind: .thumbnail, titleId: Self.titleId(t)))
                        if try jobCreate(a, now: now).new { n += 1 }
                    } catch let f as JobError {
                        if case let .invalid(_, m) = f { rejected.append(.init(titleId: Self.titleId(t), reason: m.text, reasonCode: m.code, reasonValues: m.valuesOrNil)) }
                    }
                }
                preview = n
            }
        }
        let movies = items.filter { $0.seriesId == nil }.count
        let duration = items.compactMap(\.duration).reduce(0, +)
        let remaining = plan.possible - new
        var window: String?, open: Bool?
        if let f = conversionNightWindow {
            window = Self.time(f.from) + "-" + Self.time(f.to)
            open = f.contains(NightWindow.minute(now))
        }
        return EnqueueResult(probe: probe, possible: plan.possible, new: new, remaining: remaining, movies: movies, episodes: items.count - movies,
                          duration: duration, title: items, rejected: rejected, nightWindow: window, nightWindowOpen: open,
                          skipped: try enqueueSkipped(), thumbnails: preview,
                          message: EnqueueResult.summary(probe: probe, new: new, movies: movies, episodes: items.count - movies,
                                                              remaining: remaining, duration: duration))
    }
}

// MARK: Skipped (server session 19)

extension Catalog {
    /// DVD titles and DVD disc images that are not `possible` when enqueuing, with a reason. Reads the
    /// sidecars of orphaned disc images (a few KiB each) outside the lock.
    func enqueueSkipped() throws -> [EnqueueResult.Skipped] {
        typealias U = EnqueueResult.Skipped
        let (r, orphaned) = try db.withLock { () throws -> ([U], [(Source, String)]) in
            var r: [U] = []
            let all = try lines()
            let perId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var open: [Int64: (Int64, String)] = [:]
            let a = try db.instruction("SELECT id, title, status FROM job WHERE kind = 'convert_video' AND status IN ('waiting', 'running') ORDER BY id")
            while try a.line() { if open[a.number(1)] == nil { open[a.number(1)] = (a.number(0), a.text(2)) } }
            for z in all.sorted(by: { $0.id < $1.id }) where z.dvd {
                let id = Self.titleId(z.id)
                if z.converted {
                    r.append(U(titleId: id, reason: Message("already_converted", ["title_id": .text(id)])))
                } else if let (n, st) = open[z.id] {
                    r.append(U(titleId: id, reason: Message("skipped_job_open", ["job_id": .text(Self.jobId(n)), "status": .text(st)])))
                }
            }
            // Originals with MPEG-2 outside a disc image and disc images without read video
            let f = try db.instruction("""
                SELECT f.title, f.kind, json_extract(f.tech, '$.video.codec'), d.missing IS NOT NULL FROM variant f JOIN file d ON d.id = f.place
                WHERE f.role = 'original' AND (f.kind IN ('iso', 'img') OR json_extract(f.tech, '$.video.codec') = 'mpeg2') ORDER BY f.title
                """)
            var watched = Set<Int64>()
            while try f.line() {
                let t = f.number(0)
                guard perId[t]?.dvd != true, !watched.contains(t) else { continue }
                let discImage = ["iso", "img"].contains(f.text(1)), codec = f.textOrNil(2)
                if f.number(3) == 1, perId[t]?.discImageMissing == true {
                    // File missing, sidecar still there: title is in the catalog with `available: false` (server session 20)
                    watched.insert(t); r.append(U(titleId: Self.titleId(t), reason: Message("skipped_disc_image_missing")))
                } else if !discImage, codec == VideoCodec.mpeg2.rawValue {
                    watched.insert(t); r.append(U(titleId: Self.titleId(t), reason: Message("convert_video_only_dvd")))
                } else if discImage, codec == nil {
                    watched.insert(t); r.append(U(titleId: Self.titleId(t), reason: Message("skipped_tech_missing")))
                }
            }
            // Disc images without their own variant: same file as a counted one, or not read
            let names = Dictionary(sources.map { ($0.path, $0.id) }, uniquingKeysWith: { a, _ in a })
            let d = try db.instruction("""
                SELECT d.source, d.path, d.double_from, z.path,
                       (SELECT f.title FROM variant f WHERE f.place = d.double_from AND f.role = 'original' ORDER BY f.id LIMIT 1),
                       (SELECT json_extract(f.tech, '$.video.codec') FROM variant f WHERE f.place = d.double_from ORDER BY f.id LIMIT 1)
                FROM file d LEFT JOIN file z ON z.id = d.double_from
                WHERE (lower(d.path) LIKE '%.iso' OR lower(d.path) LIKE '%.img') AND NOT EXISTS (SELECT 1 FROM variant f WHERE f.place = d.id)
                ORDER BY d.source, d.path
                """)
            while try d.line() {
                let q = names[d.text(0)] ?? "qu-?" // language-check: german-data
                if d.numberOrNil(2) != nil {
                    // only if the counted file is a DVD (Blu-ray disc images do not matter here)
                    guard d.textOrNil(5) == VideoCodec.mpeg2.rawValue || d.textOrNil(5) == nil, let t = d.numberOrNil(4) else { continue }
                    r.append(U(sourceId: q, path: d.text(1), reason: Message("skipped_same_file",
                                                                            ["path": .text(d.textOrNil(3) ?? "?"), "title_id": .text(Self.titleId(t))])))
                } else {
                    r.append(U(sourceId: q, path: d.text(1), reason: Message("skipped_not_read")))
                }
            }
            var v: [(Source, String)] = []
            // Sidecars whose file the catalog still holds are already listed above per title
            let fixed = try db.instruction("SELECT 1 FROM file WHERE source = ? AND path = ? AND missing IS NOT NULL")
            for q in sources {
                for p in orphanedSidecars[q.path] ?? [] where [".iso", ".img"].contains(where: p.lowercased().hasSuffix) {
                    fixed.reset(); fixed.bindTo(1, q.path); fixed.bindTo(2, p)
                    if try !fixed.line() { v.append((q, p)) }
                }
            }
            return (r, v)
        }
        // Orphaned sidecars: only DVDs (MPEG-2 or a disc image with several titles without technical data)
        var missing: [U] = []
        for (q, p) in orphaned {
            guard let s = try? SidecarPerFile.readFile(for: q.path + "/" + p) else { continue }
            let codec = s.file.tech?.video?.codec
            guard codec == nil || codec == .mpeg2 else { continue }
            missing.append(U(sourceId: q.id, path: p, episodes: s.title.count > 1 ? s.title.count : nil, reason: Message("skipped_disc_image_missing")))
        }
        return r + missing
    }

    /// For items without `duration`: duration from the technical data of the title's first original variant.
    func techDurationBackfill(_ items: inout [EnqueueResult.Entry], title: [Int64]) throws {
        guard items.contains(where: { $0.duration == nil }) else { return }
        try db.withLock {
            let s = try db.instruction("SELECT tech FROM variant WHERE title = ? AND role = 'original' ORDER BY id LIMIT 1")
            for i in items.indices where items[i].duration == nil {
                s.reset()
                s.bindTo(1, title[i])
                if try s.line(), let t = try? Self.fromJSON(Tech.self, s.text(0)), let d = t.duration, d > 0 { items[i].duration = d.rounded() }
            }
        }
    }
}
