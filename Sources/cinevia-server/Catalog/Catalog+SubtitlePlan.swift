import CineviaProtocol

/// Recognize subtitles automatically at night (server session 59, owner 2026-11-13): in the night window the server
/// creates `recognize_subtitles` for image tracks (PGS, VobSub) by itself, without any user action; the converter recognizes them with
/// tesseract (never the server). Can be turned off with `subtitle_automatic` in the settings (default on), at most
/// `subtitle_per_day` per night (default 30, 10 until server session 64).
///
/// - Window: `conversion_night_window`, without one 01:00 to 06:00. Only inside it does the server create jobs, and only inside it
///   does it assign the self-created ones (`parameter.automatic: true`); manually created ones run at any time as before.
/// - Only if a converter that can do `recognize_subtitles` has reported in the last 15 minutes (otherwise
///   the jobs would sit there and still count against the limit).
/// - Which tracks: for each variant that is a file of its own (not inside a disc image), and for each language from
///   `subtitleLanguages` (configuration, default ger, eng), the first image track that is neither forced nor a
///   track for the hearing impaired; not if there already is a text track in that language (embedded or as a file
///   beside it, including a recognized one; forced ones do not count), and never twice (any job for this variant and
///   track, whatever its outcome: a canceled or failed one does not come back by itself).
/// - Forced subtitles (server session 71, owner 2026-11-26): if the server stored the result of the first track as forced
///   (`result.forced`, fewer than 4 entries per two minutes), the language is not covered and the
///   second image track of the language is next; at most this one more per language and variant.
/// - Order: first the watch history (titles with progress in any profile, most recently watched first; episodes
///   of a started series in play order), then the watchlist (most recently added first), then everything (newer
///   titles first, then by creation).
extension Catalog {
    static let subtitleWindowStandard = "01:00-06:00"
    static let subtitlePerDayStandard = 30
    static let subtitleLanguagesStandard = ["ger", "eng"]

    /// Window in which the server creates and assigns. Without lock.
    var subtitleWindow: NightWindow { conversionNightWindow ?? NightWindow(Self.subtitleWindowStandard)! }

    struct SubtitleSuggestion: Sendable, Equatable {
        var title: Int64
        var variant: Int64
        var track: Int
        var language: String
        var path: String
    }

    /// Was this job created by the server itself (assigned only inside the window)?
    static func automatic(_ parameter: [String: JSONValue]?) -> Bool { parameter?["automatic"] == .bool(true) }

    /// The eligible image track of a variant, per language. `assign`: tracks of this variant with a job,
    /// `forced`: of those, the finished ones whose result was stored as forced. Embedded text tracks cover
    /// a language, forced ones do not.
    static func detectableTracks(_ tech: Tech, languages: [String], assign: Set<Int>, forced: Set<Int> = []) -> [(track: Int, language: String)] {
        guard ![.iso, .img].contains(tech.container) else { return [] }
        let image: Set<SubtitleFormat> = [.pgs, .vobsub]
        let text = Set(tech.subtitles.filter { !image.contains($0.format) && $0.forced != true }.compactMap(\.language))
        var r: [(Int, String)] = []
        for language in languages where !text.contains(language) {
            let candidates = tech.subtitles.filter { image.contains($0.format) && $0.language == language && $0.forced != true && $0.sdh != true }
            guard let first = candidates.first else { continue }
            if !assign.contains(first.track) {
                r.append((first.track, language))
            } else if forced.contains(first.track), candidates.count > 1, !assign.contains(candidates[1].track) {
                // the first was only on-screen inserts: the second (usually the full track); never a third
                r.append((candidates[1].track, language))
            }
            // otherwise no further one in this language (the second is usually commentary or SDH)
        }
        return r
    }

    /// Without lock. Titles in recognition order: watch history, watchlist, rest.
    func subtitleOrder() throws -> [Int64] {
        let lines = try lines()
        func series(_ z: TitleLine) -> String? { z.identity.series.map(Self.seriesId) }
        var watched: [Int64: Int64] = [:], seriesWatched: [String: Int64] = [:], watchlisted: [Int64: Int64] = [:]
        let afterId = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let f = try db.instruction("SELECT title, max(changed) FROM progress GROUP BY title", withoutPrework: true)
        while try f.line() {
            watched[f.number(0)] = f.number(1)
            if let z = afterId[f.number(0)], let k = series(z) { seriesWatched[k] = max(seriesWatched[k] ?? 0, f.number(1)) }
        }
        let m = try db.instruction("SELECT title, max(added) FROM list_item WHERE list = ? GROUP BY title")
        m.bindTo(1, Lists.watchlist)
        while try m.line() { watchlisted[m.number(0)] = m.number(1) }
        typealias LookupKey = (group: Int, time: Int64, series: String, season: Int, episode: Int, year: Int, id: Int64)
        func key(_ z: TitleLine) -> LookupKey {
            let s = z.identity.series, k = series(z)
            if let k, let g = seriesWatched[k] { return (0, g, k, s?.season ?? 0, s?.episode ?? 0, 0, z.id) }
            if let g = watched[z.id] { return (0, g, "", 0, 0, 0, z.id) }
            if let g = watchlisted[z.id] { return (1, g, k ?? "", s?.season ?? 0, s?.episode ?? 0, 0, z.id) }
            return (2, 0, k ?? "", s?.season ?? 0, s?.episode ?? 0, z.identity.year ?? Int.min, z.id)
        }
        let schl = Dictionary(lines.map { ($0.id, key($0)) }, uniquingKeysWith: { a, _ in a })
        return lines.map(\.id).sorted { x, y in
            let a = schl[x]!, b = schl[y]!
            if a.group != b.group { return a.group < b.group }
            if a.time != b.time { return a.time > b.time }
            if a.year != b.year { return a.year > b.year }
            return (a.series, a.season, a.episode, a.id) < (b.series, b.season, b.episode, b.id)
        }
    }

    /// Up to `atMost` tracks the server would now have recognized, in this order. Reads the folders
    /// of the candidates (subtitle files beside them) outside the lock.
    func subtitleSuggestions(atMost: Int) throws -> [SubtitleSuggestion] {
        guard atMost > 0 else { return [] }
        let (row, variants, assign, forced, languages) = try db.withLock { () throws -> ([Int64], [Int64: [(Int64, Tech, String)]], [Int64: Set<Int>], [Int64: Set<Int>], [String]) in
            var variants: [Int64: [(Int64, Tech, String)]] = [:]
            let s = try db.instruction("""
                SELECT f.id, f.title, f.tech, d.source, d.path FROM variant f JOIN file d ON d.id = f.place
                WHERE d.missing IS NULL AND d.double_from IS NULL AND (f.tech LIKE '%"pgs"%' OR f.tech LIKE '%"vobsub"%') ORDER BY f.id
                """)
            while try s.line() {
                guard let t = try? Self.fromJSON(Tech.self, s.text(2)) else { continue }
                variants[s.number(1), default: []].append((s.number(0), t, s.text(3) + "/" + s.text(4)))
            }
            var assign: [Int64: Set<Int>] = [:], forced: [Int64: Set<Int>] = [:]
            let a = try db.instruction("""
                SELECT variant, json_extract(creation, '$.parameter.track'), status = 'done' AND json_extract(result_info, '$.forced') = 1
                FROM job WHERE kind = 'recognize_subtitles'
                """)
            while try a.line() {
                guard let n = a.numberOrNil(1) else { continue }
                assign[a.number(0), default: []].insert(Int(n))
                if a.numberOrNil(2) == 1 { forced[a.number(0), default: []].insert(Int(n)) }
            }
            return (variants.isEmpty ? [] : try subtitleOrder(), variants, assign, forced, subtitleLanguages)
        }
        var r: [SubtitleSuggestion] = [], folder: [String: [String]] = [:]
        for t in row {
            for (f, tech, path) in variants[t] ?? [] {
                let tracks = Self.detectableTracks(tech, languages: languages, assign: assign[f] ?? [], forced: forced[f] ?? [])
                guard !tracks.isEmpty else { continue }
                // text files beside it (including already recognized ones): this language is covered; forced ones do not count
                let o = Posix.parentFolder(path)
                if folder[o] == nil { folder[o] = Posix.items(o) }
                let beside = Set(SubtitleFiles.find(video: path, items: folder[o]).filter { !$0.forced }.compactMap(\.language))
                for s in tracks where !beside.contains(s.language) {
                    r.append(SubtitleSuggestion(title: t, variant: f, track: s.track, language: s.language, path: path))
                    if r.count >= atMost { return r }
                }
            }
        }
        return r
    }

    /// Self-created `recognize_subtitles` jobs since `since`.
    func subtitleAutomaticCreated(since: Int64) throws -> Int {
        let s = try db.instruction("SELECT count(*) FROM job WHERE kind = 'recognize_subtitles' AND created >= ? AND json_extract(creation, '$.parameter.automatic') = 1")
        s.bindTo(1, since)
        _ = try s.line()
        return Int(s.number(0))
    }

    /// One step of the planner (every few minutes): inside the window, with a converter, create jobs up to the night's limit. Returns
    /// the new jobs and one sentence per rejected track for the log; outside the window, turned off or without a converter, nothing.
    func subtitlePlan(now: Int64) throws -> (new: [Job], failure: [String]) {
        let (on, window, limit) = db.withLock { (subtitleAutomatic, subtitleWindow, subtitlePerDay) }
        guard on, window.contains(NightWindow.minute(now)) else { return ([], []) }
        guard converterMessages.current(now: now).contains(where: { $0.kinds.contains(.recognizeSubtitles) }) else { return ([], []) }
        let already = try db.withLock { try subtitleAutomaticCreated(since: NightWindow.startOfDay(now, window)) }
        let rest = limit.map { $0 - already } ?? Self.subtitlePerRunAtMost
        guard rest > 0 else { return ([], []) }
        var new: [Job] = [], failure: [String] = []
        for v in try subtitleSuggestions(atMost: min(rest, Self.subtitlePerRunAtMost)) {
            let creation = JobCreation(kind: .recognizeSubtitles, fileId: Self.fileId(v.variant), parameter: ["track": .whole(v.track)])
            do {
                let (a, isNew) = try jobCreate(creation, now: now, automatic: true)
                if isNew { new.append(a) }
            } catch {
                // a track that fails does not hold up the others (it comes back in the next step, so log only)
                failure.append("\(Self.fileId(v.variant)) track \(v.track): \(error)")
            }
        }
        return (new, failure)
    }

    /// At most this many per step, even without a per-night limit (the next step takes the next ones).
    static let subtitlePerRunAtMost = 50

    /// `GET/PATCH /settings` (SettingsStore) sets the values at runtime.
    func subtitleSet(automatic: Bool, perDay: Int?) {
        db.withLock {
            subtitleAutomatic = automatic
            subtitlePerDay = perDay
        }
    }
}
