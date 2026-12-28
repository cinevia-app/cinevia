import CineviaProtocol

/// Descriptions, response texts and checks of the tools that the server and the example catalog share
/// (schemas: `ToolData.Schema` in CineviaProtocol).
public enum ToolTexts {
    public static let titleSearch = "Searches movies and series episodes across all sources, tolerantly (case, umlauts and accents, punctuation and articles don't matter; word starts, partial words, one typo from four characters on, also written together like \"bladerunner2049\"). Searches title, original title, series, episode title, cast, director and description; a year in search filters (\"Running Man 1987\"), s01e02 filters episodes. Hits ordered by quality, match_reason per item (title, title_start, title_words, title_partial, original_title, series, cast, director, typo, content). Without search: all titles. Filters genre (from list_genres), year_from, year_to, fsk, sort, conversion and available as in GET /titles; further pages with after (the value next of the response). Returns a short form with id, match status, availability, genres and runtime."

    public static let titleCheck = "Shows a title in full: identity with status and evidence (e.g. year in the library vs. TMDB, playlist runtime vs. TMDB), metadata (description, genres, director, cast, FSK) in language, all variants with storage locations and technical details, playback progress. Plus an assessment with hints on what to do."

    public static func watchlist(_ l: Listing<ListItem>) -> String {
        l.items.isEmpty ? "Watchlist empty."
            : "\(l.items.count) on the watchlist: " + l.items.prefix(20).map { "\($0.title?.title ?? $0.titleId) (\($0.titleId))" }.joined(separator: "; ")
            + (l.next.map { "; more with after: \($0)" } ?? "")
    }

    public static func profiles(_ p: ToolData.ProfileListOutput) -> String {
        "\(p.items.count) profile(s): " + p.items.map { x in
            x.name + " (\(x.id)" + (x.standard ? ", default" : "") + (x.fsk.map { ", up to FSK \($0)" } ?? "") + (x.pinSet ? ", PIN" : "")
                + (x.id == p.active ? ", active" : "") + ")"
        }.joined(separator: "; ")
    }

    public static func watchlist(_ e: ToolData.WatchlistSetOutput) -> String {
        e.watchlisted ? "\(e.titleId) is on the watchlist." : "\(e.titleId) is not (or no longer) on the watchlist."
    }

    public static func genres(_ g: GenreList) -> String {
        g.items.isEmpty ? "No genres (no metadata fetched yet)."
            : "\(g.items.count) genre families: " + g.items.prefix(12).map { "\($0.name) (\($0.count), \($0.id))" }.joined(separator: "; ")
    }

    public static func series(_ l: SeriesList) -> String {
        l.items.isEmpty ? "No series in the catalog."
            : "\(l.total ?? l.items.count) series: " + l.items.map { s in
                "\(s.title) [\(s.id)]: \(s.episodes) episodes in \(s.seasons.count) season(s)" + (s.nextEpisode.map { ", continue with \($0)" } ?? "")
            }.joined(separator: "; ")
    }

    public static func episodes(_ l: SearchResult) -> String {
        l.items.isEmpty ? "No episodes."
            : "\(l.total ?? l.items.count) episodes: " + l.items.prefix(12).map { t in
                let nr = t.series.map { "S\($0.season ?? 0)E\($0.episode ?? 0) " } ?? ""
                return "\(nr)\(t.title) [\(t.id)]"
            }.joined(separator: "; ")
    }

    public static func batch(_ r: BatchResult) -> String {
        "\(r.new) jobs created, \(r.items.count - r.new) already existed, \(r.rejected.count) rejected"
            + (r.rejected.isEmpty ? "." : ": " + r.rejected.prefix(5).map { "\($0.titleId) \($0.reason)" }.joined(separator: "; "))
    }

    /// "Night window 23:00-06:30 (closed), order continue_watching, concurrent 1, per day no limit; via the API: ..."
    public static func settings(_ e: ServerSettings, changed: [String]? = nil) -> String {
        var z = "Night window " + (e.conversionNightWindow.map { "\($0) (\(e.nightWindowOpen == true ? "open" : "closed"))" } ?? "none (any time)")
        z += ", order \(e.conversionOrder), concurrent \(e.conversionConcurrent.map(String.init) ?? "no limit")"
        z += ", per day \(e.conversionsPerDay.map(String.init) ?? "no limit")."
        let api = e.origin.filter { $0.value == "api" }.keys.sorted()
        if !api.isEmpty { z += " Set via the API: \(api.joined(separator: ", "))." }
        if let changed { z = (changed.isEmpty ? "Nothing changed. " : "Changed: \(changed.joined(separator: ", ")). ") + z }
        return z
    }

    public static func enqueueing(_ e: EnqueueResult) -> String {
        var z = [e.message + "."]
        if let f = e.nightWindow { z.append("Jobs are claimed only in the night window \(f)" + (e.nightWindowOpen == true ? " (open now)." : ".")) }
        if !e.rejected.isEmpty { z.append("Rejected: " + e.rejected.prefix(5).map { "\($0.titleId) \($0.reason)" }.joined(separator: "; ")) }
        if let u = e.skipped, !u.isEmpty {
            // Count per reason (disc images with episodes count their episodes), most frequent first
            var per: [String: Int] = [:]
            for x in u { per[x.reasonCode ?? x.reason, default: 0] += max(1, x.episodes ?? 1) }
            z.append("Not included: " + per.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + ".")
        }
        z += e.title.prefix(20).map { t in
            "\(t.titleId) \(t.title)" + (t.season.map { s in " S\(s)E\(t.episode ?? 0)" } ?? t.year.map { " (\($0))" } ?? "") + (t.jobId.map { " -> \($0)" } ?? "")
        }
        if e.title.count > 20 { z.append("... and \(e.title.count - 20) more") }
        return z.joined(separator: "\n")
    }

    /// `jobs_overview`: the overview message, plus the reason for waiting and the next start.
    public static func overview(_ u: JobOverview) -> String {
        var z = u.message
        if let w = u.waitingOn { z += "; waiting for \(w)" }
        if let s = u.nextStart { z += ", next start \(s)" }
        if let f = u.eta { z += ", done around \(f)" }
        return z + "."
    }

    /// `cancel_job`, `retry_job`.
    public static func job(_ a: Job, _ was: String) -> String {
        "Job \(a.id) (\(a.kind.rawValue)) \(was): \(a.status.rawValue)\(a.message.map { ", \($0)" } ?? "")."
    }

    public static func cleanup(_ a: Cleanup) -> String {
        var z = [a.message + "."]
        if !a.moved.isEmpty { z.append((a.probe ? "Would move to " : "Moved to ") + a.target + ": " + a.moved.prefix(20).joined(separator: "; ") + (a.moved.count > 20 ? " ..." : "")) }
        if !a.titleRemoved.isEmpty { z.append("Titles " + (a.probe ? "would be removed" : "removed") + ": " + a.titleRemoved.prefix(20).joined(separator: ", ")) }
        z += a.remains.prefix(10).map { "\($0.path): \($0.reason)" }
        if let f = a.failure, !f.isEmpty { z.append("Not moved (see log): " + f.joined(separator: "; ")) }
        return z.joined(separator: "\n")
    }

    public static func offset(_ v: Offset) -> String {
        "\(v.fileId): audio \(v.audioMs) ms, subtitles \(v.subtitleMs) ms" + (v.changedAt.map { " (changed \($0))" } ?? " (never set)")
    }

    public static func same(_ r: DuplicatesResult) -> String {
        r.decision == .consolidate
            ? "Consolidated: \(r.remains ?? "?") remains" + ((r.removed ?? []).isEmpty ? "." : ", removed \((r.removed ?? []).joined(separator: ", ")).")
            : "Recorded as different movies."
    }

    /// Range as in `PUT /files/{file_id}/offset`; at least one value.
    public static func checkOffset(_ e: ToolData.OffsetSetInput) throws {
        guard e.audioMs != nil || e.subtitleMs != nil else { throw ToolError("Specify audio_ms or subtitle_ms.") }
        let g = Offset.limitMs
        for (field, w) in [("audio_ms", e.audioMs), ("subtitle_ms", e.subtitleMs)] {
            if let w, !(-g...g).contains(w) { throw ToolError("\(field): \(-g) to \(g) milliseconds, not \(w).") }
        }
    }
}

extension Paged {
    /// First item of the page from `after` (cursor `next`) or the deprecated `from`; an invalid
    /// `after` is a tool error that the model can read. So is a huge one: `cursor + limit` must not overflow.
    public func earliest() throws -> Int {
        guard let n = start, n <= 1_000_000_000 else { throw ToolError("after: the value next of the previous response (e.g. s20), not \(after ?? "").") }
        return n
    }
}

extension ToolTexts {
    /// `check_update` and `install_update`: state in one sentence.
    public static func update(_ s: Update) -> String {
        var t = "Running version \(s.version)"
        if s.channel == nil { return t + "; no update channel configured." }
        if let v = s.available { t += ", available \(v.version)\(v.hint.map { " (\($0))" } ?? "")" }
        switch s.state {
        case .running: t += "; update running (\(s.step ?? "-")\(s.percent.map { ", \($0) %" } ?? ""))"
        case .done: t += s.restartNeeded == true ? "; new version installed, restart needed" : "; last update done"
        case .failed: t += "; last update failed: \(s.reason?.rawValue ?? "-")\(s.detail.map { " (\($0))" } ?? "")"
        case .none: t += "; nothing newer"
        default: break
        }
        t += ", method \(s.method.rawValue)."
        if let h = s.hint { t += " " + h }
        return t
    }
}
