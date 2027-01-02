import CineviaMCP
import CineviaProtocol
import Logging
import NIOPosix

/// Who is calling a tool right now. Set by the integration (`MCPIntegration`) for the duration of an
/// MCP request, so that the tools can check the token's permissions like REST.
enum MCPCaller {
    @TaskLocal static var token: AccessGrant.Token?
    /// Accept-Language of the HTTP request (language of status, prompts and help, task 87).
    @TaskLocal static var acceptLanguage: String?
    /// Host header: the address under which the assistant reaches this server (links of prepare_action).
    @TaskLocal static var host: String?
}

/// The tools from protocol/mcp.md against the real catalog. Schemas as in the sample catalog
/// (CineviaMCP), inputs and outputs are the types from `ToolData`. `create_job` knows the server's kinds
/// (`smooth`, `convert_audio`). Devices and playback: MCPPlayback.swift.
struct MCPTools: Sendable {
    typealias W = ToolData

    let catalog: Catalog
    let pool: NIOThreadPool
    /// For the token's active profile; without access (tests) the default profile applies.
    var access: AccessGrant? = nil
    /// `get_settings`/`set_settings`; nil = tool error.
    var settings: SettingsStore? = nil
    /// Settings changes go to the audit and the log (like PATCH /settings).
    var audit: Audit? = nil
    var logger: Logger? = nil
    /// `check_update` and `install_update`; nil = channel off.
    var updater: Updater? = nil
    /// `diagnose` and `create_report` (task 77): situation of the running server; nil = tool error.
    var diagnosisSituation: (@Sendable () async -> Diagnosis.Situation)? = nil
    /// `pending_pairings` (path A): nil = off (default, configuration.json `mcpPairing`).
    var pairings: Pairings? = nil
    var fingerprint: String? = nil
    /// Event streams and last states of the devices (`list_devices`, `start_playback`, `control_playback`); nil = tool error.
    var events: Events? = nil
    var control: Control? = nil
    /// `read_performance`: state of the machine; nil = tool error.
    var machine: (@Sendable () -> MachineStatus)? = nil

    /// Like `GET /pairing`; every read is recorded in the audit (the code is enough to pair a device).
    func pairingsWaiting(from t: AccessGrant.Token) throws -> Listing<PairingWaiting> {
        guard let k = pairings else {
            throw ToolError("Pairings via MCP are off on this server. To switch them on, set \"mcpPairing\": true in configuration.json and restart the server. Otherwise sudo \(Product.identifier)-server pairing shows the code on the server.")
        }
        let l = k.waiting(now: Posix.now).map { v in
            PairingWaiting(id: v.id, validUntil: TimeFormat.iso(v.validUntil), deviceName: v.deviceName,
                           deviceKind: DeviceKind(rawValue: v.deviceKind), platform: v.platform, code: v.code,
                           fingerprint: fingerprint, identifier: v.identifier, approved: v.approved ? true : nil)
        }
        audit?.writeFile("pairings_read_mcp", from: t.id, "\(l.count) waiting" + (l.isEmpty ? "" : ": " + l.map { "\($0.deviceName ?? "-") (\($0.identifier ?? "-"))" }.joined(separator: ", ")))
        if !l.isEmpty { logger?.notice("MCP: \(t.name) (\(t.id)) reads \(l.count) pending pairing(s) with code") }
        return Listing(l)
    }

    func diagnosis() async throws -> Diagnosis.Outcome {
        guard let l = diagnosisSituation else { throw ToolError("Diagnosis is not set up in this server.") }
        let situation = await l()
        return try await inPool { Diagnosis.raise(situation) }
    }

    func checkForUpdate(_ now: Bool) async throws -> Update {
        guard let a = updater else { return RequestHandler.withoutUpdater }
        return now ? await a.check() : a.snapshot
    }

    /// Like `POST /update/install`.
    func installUpdate(_ version: String?, from: String, despiteStream: Bool = false) throws -> Update {
        guard let a = updater else { throw ToolError(Message("update_channel_off").text) }
        do { return try a.install(version: version, from: "mcp:" + from, despiteStream: despiteStream).0 } catch {
            switch error {
            case .streamRunning: throw ToolError(Message("stream_running", ["minutes": .whole(Int(max(1, a.environment.waitAtMost / 60)))]).text)
            case .running: throw ToolError(Message("update_running", ["step": .text(a.snapshot.step ?? "running")]).text)
            case .channelFrom: throw ToolError(Message("update_channel_off").text)
            case .none: throw ToolError(Message("no_update", ["version": .text(version ?? a.snapshot.available?.version ?? "-")]).text)
            }
        }
    }

    /// Active profile of the calling token (watchlist, offset, progress).
    func profile(_ t: AccessGrant.Token?) async throws -> ProfileLine {
        let k = catalog, z = access
        return try await inPool { try k.effectiveProfile(try t.flatMap { try z?.profileNumber($0) }) }
    }

    func settingsRead() throws -> ServerSettings {
        guard let e = settings else { throw ToolError("This server has no runtime settings.") }
        return e.readFile()
    }

    /// The TMDB key is a customer secret and must not pass through a conversation with a model
    /// (server session 65): via MCP only whether one is set is readable.
    static let tmdbOnlyWithoutMCP = "tmdb_key not via MCP, so that the key does not end up in a conversation: the user enters it in the browser, https://<host>.local:8443/web/, Settings"

    /// `set_settings`: like `PATCH /settings` (without `tmdb_key`).
    func settingsSet(_ a: SettingsChange, from: AccessGrant.Token) throws -> (ServerSettings, [String]) {
        guard let e = settings else { throw ToolError("This server has no runtime settings.") }
        if a.tmdbKey != .remains { throw ToolError(MCPTools.tmdbOnlyWithoutMCP) }
        do {
            let changed = try e.applyChange(a)
            let new = e.readFile()
            if !changed.isEmpty {
                let text = RequestHandler.settingsText(new, changed)
                logger?.notice("Settings (MCP): \(text)")
                audit?.writeFile("settings", from: from.id, text)
            }
            return (new, changed)
        } catch let SettingsStore.Problem.invalid(field, m) {
            throw ToolError("\(field): \(m.text)")
        }
    }

    // MARK: Helpers

    /// Work on SQLite and the file system in the thread pool, not on the cooperative pool.
    func inPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await pool.runIfActive(work)
    }

    /// Token with the permission, otherwise a tool error the model can read.
    static func permission(_ r: Permission, forValue tool: String) throws -> AccessGrant.Token {
        guard let t = MCPCaller.token else { throw ToolError("Not signed in.") }
        guard t.may(r) else {
            throw ToolError("\(tool) needs the permission '\(r.rawValue)'; the token \(t.name) has \(t.permissions.map(\.rawValue).joined(separator: ", ")).")
        }
        return t
    }

    static func titleNumber(_ id: String) throws -> Int64 {
        guard let n = AccessGrant.number(id, prefix: "tit-") else { throw ToolError("Title \(id) does not exist (IDs like tit-12 from search_titles).") }
        return n
    }

    static func readInto<T: Decodable>(_ a: JSONValue, _ type: T.Type) throws -> T {
        do { return try a.asValue(T.self) } catch {
            throw ToolError("Arguments do not match: \(JSON.message(error))")
        }
    }

    static func result<T: Encodable>(_ value: T, _ text: String) throws -> ToolResult {
        ToolResult(structure: try JSONValue.off(value), text: text)
    }

    /// Who goes into `locked_by` (mcp.md 2): `MCP (<clientInfo.name>)`, otherwise the token name.
    static func from(_ ktx: CallContext, _ t: AccessGrant.Token) -> String {
        "MCP (\(ktx.clientName ?? t.name))"
    }

    static func mismatched(_ i: Identity) -> [Evidence] { i.evidence.filter { $0.matches == false } }

    // MARK: Reading

    func search(_ e: W.TitleSearchInput, profile p: ProfileLine? = nil) async throws -> W.TitleSearchOutput {
        let k = catalog
        let f = try Self.filter(e)
        return try await inPool {
            try k.titleSearch(search: e.search.flatMap { $0.withoutBorder(" ").isEmpty ? nil : $0 }, status: e.status ?? [], kind: e.kind,
                              series: nil, filter: f, profile: p, limit: min(max(e.limit ?? 20, 1), 100), fromPoint: try e.earliest(), reachable: k.reachability())
        }
    }

    /// Filters like `GET /titles`; invalid values as tool errors.
    static func filter(_ e: W.TitleSearchInput) throws -> TitleFilter {
        var f = TitleFilter()
        f.genre = e.genre.flatMap { $0.withoutBorder(" ").isEmpty ? nil : $0.withoutBorder(" ") }
        f.yearFrom = e.yearFrom
        f.yearTo = e.yearTo
        if let v = e.yearFrom, let b = e.yearTo, v > b { throw ToolError("year_from (\(v)) is after year_to (\(b)).") }
        if let n = e.fsk {
            guard [0, 6, 12, 16, 18].contains(n) else { throw ToolError("fsk: 0, 6, 12, 16 or 18, not \(n).") }
            f.fsk = n
        }
        if let w = e.sort {
            guard let o = TitleFilter.Sort(rawValue: w) else {
                throw ToolError("sort: \(TitleFilter.Sort.allCases.map(\.rawValue).joined(separator: ", ")), not \(w).")
            }
            f.sort = o
        }
        f.descending = e.descending ?? false
        f.conversion = e.conversion ?? []
        for u in f.conversion where !ConversionStatus.known.contains(u) {
            throw ToolError("conversion: \(ConversionStatus.known.map(\.rawValue).joined(separator: ", ")), not \(u.rawValue).")
        }
        f.language = try language(e.language)
        f.available = e.available
        f.format = e.format ?? []
        for w in f.format where !TitleSummary.formatValues.contains(w) {
            throw ToolError("format: \(TitleSummary.formatValues.joined(separator: ", ")), not \(w).")
        }
        f.hdr = e.hdr
        f.damaged = e.damaged
        for (value, field) in [(e.audioLanguage, "audio_language"), (e.withoutAudioLanguage, "without_audio_language")] {
            guard let value else { continue }
            guard let l = LanguageCode.normalize(value), l.count == 3 else { throw ToolError("\(field): a language code such as de, ger or eng, not \(value).") }
            if field == "audio_language" { f.audio = l } else { f.withoutAudio = l }
        }
        return f
    }

    /// `de` or `en` (also ger, eng, de-DE ...).
    static func language(_ s: String?) throws -> String {
        guard let s else { return "de" }
        let k = Catalog.textLanguage(parameter: s, acceptLanguage: nil)
        guard LanguageCode.normalize(s.withoutBorder(" ")) == (k == "de" ? "ger" : "eng") else { throw ToolError("language: de or en, not \(s).") }
        return k
    }

    func genres(_ e: W.GenresInput) async throws -> W.GenresOutput {
        let language = try Self.language(e.language), k = catalog
        return try await inPool { try k.genres(language: language) }
    }

    func series(_ e: W.SeriesInput, profile p: ProfileLine? = nil) async throws -> W.SeriesOutput {
        let k = catalog
        return try await inPool { try k.series(limit: min(max(e.limit ?? 20, 1), 100), fromPoint: try e.earliest(), reachable: k.reachability(), profile: p) }
    }

    func episodes(_ e: W.SeriesEpisodesInput, profile p: ProfileLine? = nil) async throws -> W.SeriesEpisodesOutput {
        if let s = e.season, s < 0 { throw ToolError("season: 0 or greater.") }
        let k = catalog
        guard let r = try await inPool({
            try k.seriesEpisodes(e.seriesId, season: e.season, limit: min(max(e.limit ?? 20, 1), 100), fromPoint: try e.earliest(), reachable: k.reachability(), profile: p)
        }) else { throw ToolError("Series \(e.seriesId) does not exist (IDs from list_series).") }
        return r
    }

    func watchlistRead(_ e: W.WatchlistReadInput, profile p: ProfileLine) async throws -> W.WatchlistReadOutput {
        let language = try Self.language(e.language), k = catalog
        let limit = min(max(e.limit ?? 20, 1), 100), fromPoint = try e.earliest()
        let (l, total) = try await inPool { try k.listItems(Lists.watchlist, account: p.account, without: try k.lockedTitle(p), limit: limit, fromPoint: fromPoint, reachable: k.reachability(), language: language) }
        return Listing(l, next: fromPoint + limit < total ? "s\(fromPoint + limit)" : nil)
    }

    func watchlistSet(_ e: W.WatchlistSetInput, account: String) async throws -> W.WatchlistSetOutput {
        let n = try Self.titleNumber(e.titleId), k = catalog
        guard e.watchlisted else {
            _ = try await inPool { try k.listRemove(Lists.watchlist, account: account, title: n) }
            return .init(titleId: e.titleId, watchlisted: false)
        }
        switch try await inPool({ try k.listAdd(Lists.watchlist, account: account, title: n, now: Posix.now) }) {
        case .titleMissing: throw ToolError("Title \(e.titleId) does not exist (IDs from search_titles).")
        case let .saved(x, _): return .init(titleId: e.titleId, watchlisted: true, addedAt: x.addedAt)
        }
    }

    static func variantNumber(_ id: String) throws -> Int64 {
        guard let n = AccessGrant.number(id, prefix: "dat-") else { throw ToolError("Variant \(id) does not exist (IDs like dat-3 from check_title).") }
        return n
    }

    func getOffset(_ e: W.OffsetReadInput, profile: ProfileLine) async throws -> W.OffsetOutput {
        let n = try Self.variantNumber(e.fileId), k = catalog
        guard let v = try await inPool({ try k.offset(variant: n, profile: profile.number) }) else { throw ToolError("Variant \(e.fileId) does not exist (IDs from check_title).") }
        return v
    }

    func offsetSet(_ e: W.OffsetSetInput, device: Int64?, profile: ProfileLine) async throws -> W.OffsetOutput {
        try ToolTexts.checkOffset(e)
        let n = try Self.variantNumber(e.fileId), k = catalog
        let m = OffsetMessage(audioMs: e.audioMs, subtitleMs: e.subtitleMs)
        guard let v = try await inPool({ try k.offsetSet(variant: n, profile: profile.number, m, now: Posix.now, device: device) }) else {
            throw ToolError("Variant \(e.fileId) does not exist (IDs from check_title).")
        }
        return v
    }

    func sameDecide(_ e: W.DuplicatesInput) async throws -> W.DuplicatesOutput {
        guard e.decision == .consolidate || e.decision == .separated else {
            throw ToolError("decision: consolidate or separated, not \(e.decision.rawValue).")
        }
        var numbers: [Int64] = []
        for id in e.titleIds {
            let n = try Self.titleNumber(id)
            if !numbers.contains(n) { numbers.append(n) }
        }
        guard numbers.count >= 2 else { throw ToolError("title_ids needs at least two different titles.") }
        let k = catalog, title = numbers, together = e.decision == .consolidate
        switch try await inPool({ try k.duplicatesDecide(title, consolidate: together) }) {
        case let .notFound(n): throw ToolError("Title \(Catalog.titleId(n)) does not exist.")
        case let .notCompatible(m): throw ToolError(m.text)
        case .separated: return DuplicatesResult(decision: .separated)
        case let .consolidated(remains, method):
            return DuplicatesResult(decision: .consolidate, remains: Catalog.titleId(remains), removed: method.map(Catalog.titleId))
        }
    }

    /// Throws if the age rating locks the title for the profile; names the ID only, like `403 age_rating` of REST.
    func unlocked(_ n: Int64, for profile: ProfileLine) async throws {
        let k = catalog
        guard try await inPool({ try k.sees(profile, title: n) }) else {
            throw ToolError("Title \(Catalog.titleId(n)) is locked for the profile \(profile.name) (age rating).")
        }
    }

    func checkReportsRead(_ e: W.CheckReportReadInput, profile: ProfileLine) async throws -> W.CheckReportReadOutput {
        let n = try Self.titleNumber(e.titleId)
        try await unlocked(n, for: profile)
        let k = catalog
        guard let b = try await inPool({ try k.checkReports(n, model: e.model, fileId: e.fileId) }) else {
            throw ToolError("Title \(e.titleId) does not exist. Find the ID with search_titles.")
        }
        let last = try await inPool { try k.checkReports(n)?.first?.short }
        return W.CheckReportReadOutput(titleId: e.titleId, reports: b, lastCheck: last)
    }

    func title(_ id: String, language: String = "de") async throws -> Title? {
        let n = try Self.titleNumber(id)
        let k = catalog
        return try await inPool { try k.title(n, reachable: k.reachability(), language: language)?.0 }
    }

    func check(_ e: W.TitleCheckInput, profile: ProfileLine) async throws -> W.TitleCheckOutput {
        guard var t = try await title(e.titleId, language: try Self.language(e.language)) else { throw ToolError("Title \(e.titleId) does not exist.") }
        let n = try Self.titleNumber(e.titleId), k = catalog
        try await unlocked(n, for: profile)
        // Like GET /files/{id}/subtitles: subtitle files next to the variant as tracks from 10001 (with `file`)
        let variants = t.variants
        t.variants = try await inPool {
            try variants.map { d in
                guard d.locations.contains(where: \.reachable), let nr = AccessGrant.number(d.id, prefix: "dat-"),
                      let place = try k.place(variant: nr) else { return d }
                var d = d
                d.tech.subtitles += SubtitleFiles.tracks(SubtitleFiles.find(video: place.fullPath))
                return d
            }
        }
        let f = try await inPool { try k.progress(title: n, profile: profile.number) }
        return W.TitleCheckOutput(title: t, progress: f, rating: Self.rating(t))
    }

    static func rating(_ t: Title) -> W.Rating {
        let i = t.identity
        let matching = i.evidence.filter { $0.matches == true }.count
        let mismatched = mismatched(i)
        let without = i.evidence.filter { $0.matches == nil }.count
        var hints: [String] = []
        switch i.status {
        case .confirmed:
            hints.append(i.locked ? "Confirmed and locked (\(i.lockedBy ?? "?"), \(i.lockedAt ?? "?")). Scans no longer change anything." : "Confirmed, but not locked.")
        case .suggestion:
            hints.append(mismatched.isEmpty ? "Suggestion without conflicting evidence: after asking the user, accept it with confirm_match." : "Suggestion with \(mismatched.count) mismatched evidence items: check first.")
        default:
            hints.append(i.origin == .filename
                ? "Only the file name is known. Create a suggestion with set_match (tmdb_id, or title and year)."
                : "No reliable identity. Create a suggestion with set_match.")
        }
        for b in mismatched {
            hints.append("Evidence \(b.field) does not match: \(b.source) \(b.value.jsonText()) vs. \(b.comparisonSource?.rawValue ?? "?") \(b.comparisonValue?.jsonText() ?? "?")")
        }
        if i.status != .confirmed {
            hints.append("Trust \(Int((Match.trust(i) * 100).rounded())) % from the evidence (suggestion from 50 %).")
        }
        if i.tmdbId != nil || i.wikidataId != nil, i.status != .confirmed, !i.evidence.contains(where: { $0.source == .wikidata || $0.source == .tmdb }) {
            hints.append("Lookup with Wikidata/TMDB for this identifier is still pending (runs after every ingest).")
        }
        let original = t.variants.first { $0.role == .original } ?? t.variants.first
        if let expected = i.runtimeExpected, let actual = original?.tech.duration, abs(expected - actual) > 180 {
            hints.append("Runtime differs by \(Int(saturating: abs(expected - actual) / 60)) min (file \(Int(saturating: actual / 60)) min, expected \(Int(saturating: expected / 60)) min).")
        }
        for d in t.variants {
            if let p = d.tech.playlist, let further = p.further, further > 0, t.kind == .movie {
                hints.append("\(d.id): \(further) more playlists over 20 min; check main playlist \(p.name).")
            }
            if let n = d.tech.playlist?.angle, n > 1 {
                hints.append("\(d.id): \(n) angles; without a choice the first one plays (angle on title stream, chapters, subtitles and HLS).")
            }
        }
        if t.variants.isEmpty {
            hints.append("No variant.")
        } else if !t.variants.contains(where: { $0.locations.contains { $0.reachable } }) {
            hints.append("No variant reachable right now (source not mounted).")
        }
        return W.Rating(status: i.status, matchingEvidenceItems: matching, mismatchedEvidence: mismatched.count,
                           evidenceItemsWithoutComparison: without, hints: hints)
    }

    func open(_ e: W.OpenMatchesInput, profile: ProfileLine) async throws -> W.OpenMatchesOutput {
        let status = (e.status ?? [.open, .suggestion]).filter { $0 != .confirmed }
        let limit = min(max(e.limit ?? 50, 1), 500)
        let k = catalog
        let (list, open, suggestion) = try await inPool { () throws -> ([TitleSummary], Int, Int) in
            let reachable = k.reachability()
            let all = try k.titleSearch(search: nil, status: [.open, .suggestion], kind: nil, series: nil, profile: profile, limit: Int.max, fromPoint: 0, reachable: reachable).items
            return (all.filter { status.contains($0.status) }, all.filter { $0.status == .open }.count, all.filter { $0.status == .suggestion }.count)
        }
        // Reason and mismatched evidence need the identity; only for the page.
        let sorted = list.sorted { ($0.status == .open ? 0 : 1) < ($1.status == .open ? 0 : 1) }
        var items: [CheckItem] = []
        for t in sorted.prefix(limit) {
            let n = try Self.titleNumber(t.id)
            let i = try await inPool { try k.identity(n)?.0 }
            let u = i.map { Self.mismatched($0).count } ?? 0
            let candidates = try await inPool { try k.checkCandidates(n) }
            items.append(Self.checkItem(t, i, mismatched: u, candidates: candidates))
        }
        items.sort { a, b in
            let ra = a.title.status == .open ? 0 : 1, rb = b.title.status == .open ? 0 : 1
            return ra != rb ? ra < rb : (a.mismatchedEvidence ?? 0) > (b.mismatchedEvidence ?? 0)
        }
        let same = try await inPool { try k.duplicatesList(profile: profile) }
        return ReviewList(items: items, total: list.count, perStatus: .init(open: open, suggestion: suggestion),
                          duplicates: same.isEmpty ? nil : same)
    }

    static func reason(_ i: Identity) -> String {
        let (m, trust) = reasonMessage(i)
        return m.text + (trust.map { ", trust \($0) %" } ?? "")
    }

    /// Reason in the review list as a message; the trust (percent) is also in the values.
    static func reasonMessage(_ i: Identity) -> (Message, Int?) {
        let trust = i.status == .confirmed ? nil : Int((Match.trust(i) * 100).rounded())
        var m: Message
        switch i.status {
        case .open:
            m = Message(i.origin == .filename ? (i.year == nil ? "only_filename_without_year" : "only_filename") : "no_identity")
        case .suggestion:
            let u = mismatched(i).count
            m = u > 0 ? Message("suggestion_mismatched", ["count": .whole(u)])
                : Message("suggestion_unconfirmed", ["origin": .text(i.origin?.rawValue ?? "?")])
        default:
            m = Message(i.status.rawValue)
        }
        if let trust { m.values["trust"] = .whole(trust) }
        return (m, trust)
    }

    /// `CheckItem` with reason, code and values.
    static func checkItem(_ t: TitleSummary, _ i: Identity?, mismatched: Int?, candidates: [CheckItem.Candidate]?) -> CheckItem {
        guard let i else { return CheckItem(title: t, reason: t.status.rawValue, mismatchedEvidence: mismatched, candidates: candidates, reasonCode: t.status.rawValue) }
        let (m, _) = reasonMessage(i)
        return CheckItem(title: t, reason: reason(i), mismatchedEvidence: mismatched, candidates: candidates, reasonCode: m.code, reasonValues: m.valuesOrNil)
    }

    // MARK: Matching

    /// `set_match`: like `PUT /titles/{id}/identity`, but always with status `suggestion`.
    func set(_ a: W.MatchSetInput, from: String) async throws -> W.MatchOutput {
        let n = try Self.titleNumber(a.titleId)
        guard a.tmdbId != nil || a.wikidataId != nil || a.title != nil || a.originalTitle != nil || a.year != nil || a.series != nil else {
            throw ToolError("Nothing to set: give tmdb_id, wikidata_id, title, original_title, year or series.")
        }
        var change = IdentityChange(status: .suggestion)
        if let t = a.tmdbId { change.tmdbId = .set(t) }
        if let w = a.wikidataId { change.wikidataId = .set(w) }
        change.title = a.title
        if let o = a.originalTitle { change.originalTitle = .set(o) }
        if let j = a.year { change.year = .set(j) }
        if let s = a.series { change.series = .set(s); change.kind = .episode }
        if a.unlock == true { change.locked = false }
        change.note = a.note
        let i = try await applyChange(n, change, from: from)
        return W.MatchOutput(titleId: a.titleId, identity: i,
                                  hint: "Status is suggestion. Check the evidence (check_title), then, after asking the user, confirm_match.")
    }

    /// `confirm_match`: sets `confirmed`, locks by default; rejects `open` and
    /// conflicting evidence (unless `despite_conflict`).
    func confirm(_ e: W.MatchConfirmInput, from: String) async throws -> W.MatchOutput {
        let n = try Self.titleNumber(e.titleId)
        let lock = e.lock ?? true
        let k = catalog
        guard let (i, _) = try await inPool({ try k.identity(n) }) else { throw ToolError("Title \(e.titleId) does not exist.") }
        if i.status == .open {
            throw ToolError("Title \(e.titleId) (\(i.title)) has no identity to confirm (status open). Use set_match first.")
        }
        if i.status == .confirmed, i.locked == lock {
            return W.MatchOutput(titleId: e.titleId, identity: i, hint: "Was already confirmed\(lock ? " and locked" : "").")
        }
        let u = Self.mismatched(i)
        if !u.isEmpty, e.despiteConflict != true {
            let list = u.map { "\($0.field): \($0.value.jsonText()) vs. \($0.comparisonValue?.jsonText() ?? "?")" }.joined(separator: "; ")
            throw ToolError("\(u.count) evidence items do not match (\(list)). Confirm only with despite_conflict: true, after asking the user.")
        }
        // status confirmed locks (rule of PUT /identity); lock=false sends locked=false
        // and so also unlocks a title that is already locked.
        let j = try await applyChange(n, IdentityChange(status: .confirmed, locked: lock ? nil : false), from: from)
        return W.MatchOutput(titleId: e.titleId, identity: j)
    }

    private func applyChange(_ n: Int64, _ a: IdentityChange, from: String) async throws -> Identity {
        let k = catalog
        let r = try await inPool { () throws -> IdentityResult in
            let r = try k.identityChange(n, a, ifEqual: nil, from: from, now: Posix.now)
            if case .changed = r { k.sidecarsWrite(title: n) }
            return r
        }
        switch r {
        case .notFound: throw ToolError("Title \(Catalog.titleId(n)) does not exist.")
        case let .locked(i):
            throw ToolError("Title \(Catalog.titleId(n)) (\(i.title)) is confirmed and locked (\(i.lockedBy ?? "?"), \(i.lockedAt ?? "?")). To change it, send unlock: true, after asking the user.")
        case let .invalid(field, message): throw ToolError("\(field): \(message)")
        case .stale: throw ToolError("Title was changed at the same time; try again.")
        case let .changed(i, _): return i
        }
    }

    // MARK: Sources and jobs

    func sources(profile: ProfileLine? = nil) async throws -> [Source] {
        let k = catalog
        return try await inPool { try k.sourcesInfo(profile: profile) }
    }

    /// `scan_source`: creates a scan like `POST /sources/{id}/scan` and waits for its end
    /// (server session 26: a real job, `GET /jobs/{id}` knows it).
    func scan(_ e: W.SourceScanInput, report: ProgressReporter?) async throws -> Job {
        guard let q = catalog.sources.first(where: { $0.id == e.sourceId || $0.name == e.sourceId }) else {
            throw ToolError("Source \(e.sourceId) does not exist. Available: \(catalog.sources.map(\.id).joined(separator: ", ")).")
        }
        guard Posix.info(q.path)?.isDirectory == true else { throw ToolError("Source \(q.id) is not reachable (\(q.path) is missing).") }
        let u: String?
        do { u = try Catalog.subfolder(q, e.path, followed: catalog.followedFolder) } catch ScanError.folderMissing(let p) {
            throw ToolError(Message("folder_unknown", ["path": .text(p), "source_id": .text(q.id)]).text)
        } catch { throw ToolError("path: " + Message("subfolder").text) }
        let k = catalog
        let a: Job
        do { a = try await inPool { try k.scanCreate(q, subfolder: u, checksums: e.checksums == true, now: Posix.now) } } catch ScanError.alreadyRunning(let x) {
            throw ToolError(Message("scan_already_running", ["source_id": .text(q.id), "job_id": .text(x.id)]).text + " Status: resource cinevia://jobs.")
        } catch ScanError.spaceLow(let m) { throw ToolError(m.text) }
        await report?(0, 1, "Reading \(q.id)\(u.map { "/" + $0 } ?? "")")
        let r: Job
        if e.checksums == true, let n = Catalog.jobNumber(a.id) {
            // SHA-256 takes hours: only wait until the ingest ends, the checksums keep running
            Task.detached { await k.scanRun(a, q) }
            var x = a
            while true {
                try await Task.sleep(for: .milliseconds(200))
                guard let y = try await inPool({ try k.job(n) }) else { break }
                x = y
                if ![.waiting, .running].contains(y.status) || y.messageCode?.hasPrefix("scan_checksums") == true { break }
            }
            r = x
        } else {
            r = await k.scanRun(a, q)
        }
        await report?(1, 1, r.message ?? "done")
        if r.status == .failure { throw ToolError("Scan \(r.id) of \(q.id) failed: \(r.message ?? "?")") }
        return r
    }

    /// `list_source_content` like `GET /sources/{id}/content` (permission `manage`).
    func sourceContent(_ e: W.SourceContentInput) async throws -> SourceContent {
        guard let q = catalog.source(e.sourceId) else {
            throw ToolError("Source \(e.sourceId) does not exist. Available: \(catalog.sources.map(\.id).joined(separator: ", ")).")
        }
        guard Posix.info(q.path)?.isDirectory == true else { throw ToolError("Source \(q.id) is not reachable (\(q.path) is missing).") }
        let u: String?
        do { u = try Catalog.subfolder(q, e.path, followed: catalog.followedFolder) } catch ScanError.folderMissing(let p) {
            throw ToolError(Message("folder_unknown", ["path": .text(p), "source_id": .text(q.id)]).text)
        } catch { throw ToolError("path: " + Message("subfolder").text) }
        if let s = e.sidecar, !SourceItem.sidecarValues.contains(s) { throw ToolError("sidecar: present, missing or orphaned.") }
        let limit = min(max(e.limit ?? 50, 1), 500)
        var fromPoint = 0
        if let c = e.after, !c.isEmpty {
            guard c.first == "s", let n = Int(c.dropFirst()), (0...RequestHandler.atMostCursor).contains(n) else { throw ToolError("after: the value next of the previous response.") }
            fromPoint = n
        }
        let k = catalog
        let kinds = Set((e.mediaKind ?? []).map(\.rawValue)), start = fromPoint
        return try await inPool { try k.sourceContent(q, subfolder: u, mediaKinds: kinds, sidecar: e.sidecar, limit: limit, fromPoint: start) }
    }

    /// `open_stills` like `GET /stills` (permission `manage`, server session 73).
    func stillsOpen(_ e: StillsOpenInput) async throws -> StillList {
        let k = catalog, all = e.all ?? false
        return try await inPool { try k.stills(all: all) }
    }

    /// `approve_still` like `POST /stills/{id}/approve`.
    func stillApprove(_ e: StillInput, from: AccessGrant.Token) async throws -> Still {
        let n = try Self.titleNumber(e.titleId), k = catalog, now = Posix.now
        guard let (s, changed) = try await inPool({ try k.stillApprove(n, now: now) }) else {
            throw ToolError("There is no still for \(e.titleId) (open_stills).")
        }
        if changed {
            logger?.notice("Still \(e.titleId) approved (MCP)")
            audit?.writeFile("still_approved", from: from.id, "\(e.titleId) (\(s.title))")
        }
        return s
    }

    /// `discard_still` like `POST /stills/{id}/discard`.
    func stillDiscard(_ e: StillInput, from: AccessGrant.Token) async throws -> StillDiscarded {
        let n = try Self.titleNumber(e.titleId)
        guard let r = try await catalog.stillDiscard(n, now: Posix.now) else {
            throw ToolError("There is no still for \(e.titleId) (open_stills).")
        }
        let next = r.job.map { "new job \($0.id)" } ?? "no new job: \(r.reason ?? "?")"
        logger?.notice("Still \(e.titleId) discarded (MCP), \(next)")
        audit?.writeFile("still_discarded", from: from.id, "\(e.titleId): \(next)")
        return r
    }

    /// `get_source_findings` like `GET /sources/{id}/findings` (permission `manage`, read-only).
    func getSourceFindings(_ e: SourceFindingsInput) async throws -> SourceFindings {
        guard let q = catalog.source(e.sourceId) else {
            throw ToolError("Source \(e.sourceId) does not exist. Available: \(catalog.sources.map(\.id).joined(separator: ", ")).")
        }
        guard Posix.info(q.path)?.isDirectory == true else { throw ToolError("Source \(q.id) is not reachable (\(q.path) is missing).") }
        let k = catalog
        return try await inPool { try k.findings(q) }
    }

    func jobCreate(_ e: W.JobCreateInput) async throws -> (Job, new: Bool) {
        guard JobKind.forConverter.contains(e.kind) else {
            throw ToolError("The server does not accept kind \(e.kind.rawValue); possible are smooth, convert_audio, convert_video and recognize_subtitles. Scans via scan_source.")
        }
        guard e.titleId != nil || e.fileId != nil else { throw ToolError("Give title_id or file_id.") }
        let creation = JobCreation(kind: e.kind, titleId: e.titleId, fileId: e.fileId, target: e.target, parameter: e.parameter)
        let k = catalog
        do {
            let v = try await k.jobPrepare(creation)
            return try await inPool { try k.jobCreate(v, now: Posix.now) }
        } catch let f as JobError {
            switch f {
            case .notFound: throw ToolError("Title or variant does not exist.")
            case let .invalid(field, message): throw ToolError("\(field): \(message.text)")
            case let .notAssigned(m): throw ToolError(m.text)
            case let .alreadyFinished(a): throw ToolError("Job \(a.id) is already \(a.status.rawValue).")
            case let .notRetryable(a): throw ToolError("Job \(a.id) is \(a.status.rawValue).")
            }
        }
    }

    /// `enqueue_dvds`: like `POST /jobs/enqueue`.
    func enqueue(_ e: Enqueue) async throws -> EnqueueResult {
        if let g = e.limit, !(1...Enqueue.limitAtMost).contains(g) {
            throw ToolError("cap must be between 1 and \(Enqueue.limitAtMost).")
        }
        return try await catalog.enqueue(e, now: Posix.now)
    }

    /// `clean_up_source`: like `POST /sources/{id}/cleanup`.
    func cleanup(_ e: SourceCleanUpInput) async throws -> Cleanup {
        let k = catalog
        guard let q = k.source(e.sourceId) else { throw ToolError("Source \(e.sourceId) does not exist (GET /sources).") }
        let r = try await inPool { try k.cleanup(q, probe: e.probe ?? false, kept: e.kept ?? false) }
        if !r.probe { k.logger.notice("Cleanup \(q.name) (MCP): \(r.message)") }
        return r
    }

    /// `create_jobs`: like `POST /jobs/batch`.
    func batchCreate(_ s: JobBatch) async throws -> BatchResult {
        guard JobKind.forConverter.contains(s.kind) else {
            throw ToolError("The server does not accept kind \(s.kind.rawValue); possible are smooth, convert_audio and convert_video.")
        }
        let list = s.titleIds ?? []
        guard list.isEmpty != (s.seriesId == nil) else { throw ToolError("Give title_ids or series_id, not both.") }
        if s.season != nil, s.seriesId == nil { throw ToolError("season only with series_id.") }
        guard list.count <= Catalog.batchAtMost else { throw ToolError("At most \(Catalog.batchAtMost) titles.") }
        let k = catalog
        var title = list
        if let series = s.seriesId {
            guard let f = try await inPool({ try k.seriesEpisodes(series, season: s.season, limit: Catalog.batchAtMost, fromPoint: 0, reachable: k.reachability()) }) else {
                throw ToolError("Series \(series) does not exist (series.id of an episode from search_titles).")
            }
            title = f.items.map(\.id)
        }
        return try await k.batchCreate(s, title: title, now: Posix.now)
    }

    // MARK: jobs_overview, cancel_job, retry_job (like REST, server session 25)

    func overview() async throws -> JobOverview {
        let k = catalog
        return try await inPool { try k.jobOverview(now: Posix.now) }
    }

    static func jobNumber(_ id: String) throws -> Int64 {
        guard let n = Catalog.jobNumber(id) else { throw ToolError("Job \(id) does not exist (IDs like job-12, resource cinevia://jobs).") }
        return n
    }

    /// Catalog errors as text for the model (REST: 404/409).
    static func jobError(_ f: Error, _ id: String) -> Error {
        switch f as? JobError {
        case .notFound?: ToolError("Job \(id) does not exist (IDs from list_jobs).")
        case let .alreadyFinished(a)?: ToolError("Job \(a.id) is already \(a.status.rawValue); canceling only works while waiting or running.")
        case let .notRetryable(a)?: ToolError("Job \(a.id) is \(a.status.rawValue); retrying only works after error or canceled.")
        case let .invalid(field, m)?: ToolError("\(field): \(m.text)")
        case let .notAssigned(m)?: ToolError(m.text)
        case nil: f
        }
    }

    func cancel(_ id: String) async throws -> Job {
        let n = try Self.jobNumber(id), k = catalog
        do {
            let a = try await inPool { try k.jobCancel(n, now: Posix.now) }
            logger?.notice("Job \(a.id) canceled (MCP)")
            return a
        } catch { throw Self.jobError(error, id) }
    }

    func retry(_ id: String, from t: AccessGrant.Token) async throws -> (Job, Bool) {
        let n = try Self.jobNumber(id), k = catalog
        do {
            let old = try await inPool { try k.jobToRetry(n) }
            let v = try await k.jobPrepare(old.creation)
            let (a, new) = try await inPool { try k.jobCreate(v, now: Posix.now) }
            if new { logger?.notice("Job \(id) retried as \(a.id) (MCP)") }
            audit?.writeFile("job_retried", from: t.id, target: id, new ? "new as \(a.id)" : "already open as \(a.id)")
            return (a, new)
        } catch { throw Self.jobError(error, id) }
    }

    func jobs(profile: ProfileLine) async throws -> Listing<Job> {
        let k = catalog
        return try await inPool { try k.jobs(status: [], kind: nil, limit: 200, fromPoint: 0, now: Posix.now, profile: profile) }
    }
}
