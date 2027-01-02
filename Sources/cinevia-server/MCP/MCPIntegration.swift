import CineviaMCP
import CineviaProtocol
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// MCP on the server: `/mcp` (Streamable HTTP, revision 2026-07-28 and the old ones with a session) via
/// CineviaMCP, against the real catalog. Sign-in as with REST; every tool checks the permission
/// from protocol/mcp.md, section 2.
enum MCPIntegration {
    static let path = "/mcp"

    static func isPath(_ uri: String) -> Bool {
        let p = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return p == path
    }

    static let instructions = """
        Media library: catalog of all films and series episodes across all sources of this server. Matches are never \
        guessed silently: every title has the status confirmed, suggestion or open and visible evidence. Workflow \
        for maintenance: open_matches or search_titles -> check_title -> set_match (results in suggestion) -> \
        review the evidence -> confirm_match. Confirm only when the user wants it. The server never transcodes; \
        for smoother motion (60 frames/s) or audio that devices cannot play (DTS, TrueHD), create_job with \
        kind smooth or convert_audio; a converter on this or another machine does that. Playback: list_devices, then start_playback and \
        control_playback; the Cinevia app must be open on the device. Start of every conversation: status \
        (version, setup, sources, next steps). For every how-to question (installing, apps, pairing, watching away \
        from home, backing up DVD, Blu-ray, 4K UHD and HD DVD discs, moving, updating, playback, sound, privacy, errors) call help with \
        question first, and say only what its texts say. Guided: prompts cinevia_introduction and cinevia_troubleshooting. Answer in the \
        user's language. Adding a folder, creating a profile, renaming or removing a device, inviting and \
        opening the remote access: prepare_action gives a link, the user confirms in the browser. Approving a pairing, tokens and \
        PINs stay with the user; help says where they do it.
        """

    static func transport(catalog: Catalog, access: AccessGrant? = nil, pool: NIOThreadPool, events: Events, logger: Logger,
                          allowedOrigins: [String]? = nil, settings: SettingsStore? = nil, audit: Audit? = nil,
                          updater: Updater? = nil,
                          diagnosisSituation: (@Sendable () async -> Diagnosis.Situation)? = nil, pairings: Pairings? = nil,
                          fingerprint: String? = nil, control: Control? = nil,
                          machine: (@Sendable () -> MachineStatus)? = nil) -> StreamableHTTPTransport {
        let w = MCPTools(catalog: catalog, pool: pool, access: access, settings: settings, audit: audit, logger: logger,
                             updater: updater, diagnosisSituation: diagnosisSituation, pairings: pairings, fingerprint: fingerprint,
                             events: events, control: control, machine: machine)
        let server = MCPServer(
            info: ServerInfo(name: Product.identifier, title: Product.name, version: Product.version),
            instructions: instructions, tools: tools(w), resources: MCPResources(w), prompts: MCPPrompts(w),
            aliases: LegacyV1.mcpAliases,
            proto: { logger.debug("MCP \($0)") })
        // Catalog changes as notifications/resources/updated.
        events.observe { type, data in
            var uris: [String] = []
            let title = data["title_id"]?.text
            switch type {
            case EventType.titleNew.rawValue, EventType.titleRemoved.rawValue:
                uris = ["cinevia://catalog", "cinevia://review_list", "cinevia://sources"]
            case EventType.titleChanged.rawValue, EventType.matchingChanged.rawValue:
                uris = ["cinevia://catalog", "cinevia://review_list"]
            case EventType.jobChanged.rawValue:
                uris = ["cinevia://jobs"]
            case EventType.deviceConnected.rawValue, EventType.deviceDisconnected.rawValue, EventType.playbackState.rawValue:
                uris = ["cinevia://devices"]
            default: break
            }
            if let title, type != EventType.playbackState.rawValue { uris.append("cinevia://titles/\(title)") }
            for u in uris { server.resourceChanged(u) }
        }
        return StreamableHTTPTransport(server: server, path: path, token: nil, allowedOrigins: allowedOrigins)
    }

    // MARK: Tools

    static let titleID: JSONValue = ["type": "string", "description": "Title ID from search_titles, e.g. tit-12"]
    static let statusEnum: JSONValue = ["type": "string", "enum": ["confirmed", "suggestion", "open"]]
    static let identitySchema: JSONValue = [
        "type": "object",
        "description": "Identity as in openapi.yaml (schema Identity)",
        "properties": [
            "tmdb_id": ["type": "integer"], "wikidata_id": ["type": "string"], "title": ["type": "string"],
            "original_title": ["type": "string"], "year": ["type": "integer"], "runtime_expected": ["type": "number"],
            "status": statusEnum, "locked": ["type": "boolean"], "locked_at": ["type": "string"],
            "locked_by": ["type": "string"], "origin": ["type": "string"],
            "series": ["type": "object"], "evidence": ["type": "array", "items": ["type": "object"]],
        ],
        "required": ["title", "status", "evidence", "locked"],
    ]
    static let titleSummarySchema = ToolData.Schema.titleSummary
    static let jobSchema = ToolData.Schema.job

    static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        ["type": "object", "properties": .object(properties), "required": .list(required.map { .text($0) }), "additionalProperties": false]
    }

    static func output(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        ["type": "object", "properties": .object(properties), "required": .list(required.map { .text($0) })]
    }

    typealias W = ToolData
    static let metadataSchema: JSONValue = ["type": "object", "description": "Metadata as in openapi.yaml (schema Metadata): description, genres, runtime, director, cast, fsk, sources ..."]

    /// Shared tools (descriptions from `ToolData`) with permission check.
    static func shared(_ b: ToolData.Description, _ action: @escaping @Sendable (JSONValue, AccessGrant.Token) async throws -> ToolResult) -> Tool {
        Tool(b) { a, _ in try await action(a, try MCPTools.permission(b.permission, forValue: b.name)) }
    }

    static func tools(_ k: MCPTools) -> [Tool] {
        [
            Tool(
                name: "search_titles", title: "Search titles",
                description: ToolTexts.titleSearch,
                input: W.Schema.titleSearchInput,
                output: W.Schema.searchResult,
                hints: .reading
            ) { a, _ in
                let t = try MCPTools.permission(.read, forValue: "search_titles")
                let e = try await k.search(try MCPTools.readInto(a, W.TitleSearchInput.self), profile: try await k.profile(t))
                let n = e.total ?? e.items.count
                let names = e.items.prefix(5).map { t in "\(t.title)\(t.year.map { " (\($0))" } ?? "") [\(t.id), \(t.status)]" }
                return try MCPTools.result(e, n == 0 ? "No hits." : "\(n) hits: " + names.joined(separator: "; "))
            },

            Tool(
                name: "check_title", title: "Check title",
                description: ToolTexts.titleCheck,
                input: object(["title_id": titleID, "language": W.Schema.language], required: ["title_id"]),
                output: output([
                    "title": ["type": "object", "properties": ["id": ["type": "string"], "kind": ["type": "string"], "identity": identitySchema, "variants": ["type": "array", "items": ["type": "object"]], "metadata": metadataSchema], "required": ["id", "kind", "identity", "variants"]],
                    "progress": ["type": "object", "description": "Saved playback progress (openapi.yaml, schema PlaybackProgress)", "properties": [
                        "title_id": ["type": "string"], "position": ["type": "number"], "duration": ["type": "number"], "watched": ["type": "boolean"],
                        "changed_at": ["type": "string"], "device_id": ["type": "string"], "file_id": ["type": "string"],
                    ], "required": ["title_id", "position", "watched", "changed_at"]],
                    "rating": ["type": "object", "properties": [
                        "status": statusEnum, "matching_evidence_items": ["type": "integer"], "mismatched_evidence": ["type": "integer"],
                        "evidence_items_without_comparison": ["type": "integer"], "hints": ["type": "array", "items": ["type": "string"]],
                    ], "required": ["status", "hints"]],
                ], required: ["title", "rating"]),
                hints: .reading
            ) { a, _ in
                let t = try MCPTools.permission(.read, forValue: "check_title")
                let e = try await k.check(try MCPTools.readInto(a, W.TitleCheckInput.self), profile: try await k.profile(t))
                let i = e.title.identity
                return try MCPTools.result(e, "\(i.title) (\(i.status), \(e.title.variants.count) variants): \(e.rating.hints.joined(separator: " "))")
            },

            Tool(
                name: "open_matches", title: "Open matches",
                description: "List of the titles still to review (status open and/or suggestion), open first, within that mismatched evidence first. With a reason per title. Plus duplicates: titles that may be the same film (same ID, different file name), for decide_duplicates.",
                input: object([
                    "status": ["type": "array", "items": ["type": "string", "enum": ["open", "suggestion"]], "default": ["open", "suggestion"]],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200, "default": 50],
                ]),
                output: output([
                    "items": ["type": "array", "items": ["type": "object", "properties": [
                        "title": titleSummarySchema, "reason": ["type": "string"], "mismatched_evidence": ["type": "integer"],
                    ], "required": ["title", "reason"]]],
                    "total": ["type": "integer"],
                    "per_status": ["type": "object", "properties": ["open": ["type": "integer"], "suggestion": ["type": "integer"]]],
                    "duplicates": W.Schema.duplicates,
                ], required: ["items", "total", "per_status"]),
                hints: .reading
            ) { a, _ in
                let t = try MCPTools.permission(.read, forValue: "open_matches")
                let e = try await k.open(try MCPTools.readInto(a, W.OpenMatchesInput.self), profile: try await k.profile(t))
                let lines = e.items.map { x in "\(x.title.title)\(x.title.year.map { " (\($0))" } ?? "") [\(x.title.id), \(x.title.status)]: \(x.reason)" }
                return try MCPTools.result(e, "\(e.total) to review.\n" + lines.joined(separator: "\n"))
            },

            Tool(
                name: "set_match", title: "Set match",
                description: "Sets the identity of a title (TMDB ID, Wikidata ID, title, year, for episodes series with season/episode) and writes the sidecar file next to the files. The result is always status suggestion, never confirmed: afterwards check the evidence and call confirm_match. Locked titles only with unlock: true. The server does not fetch any data for the TMDB ID yet.",
                input: object([
                    "title_id": titleID,
                    "tmdb_id": ["type": "integer", "minimum": 1, "description": "TMDB ID of the film or series"],
                    "wikidata_id": ["type": "string", "description": "e.g. Q12345"],
                    "title": ["type": "string"],
                    "original_title": ["type": "string"],
                    "year": ["type": "integer", "minimum": 1880, "maximum": 2100],
                    "series": ["type": "object", "description": "Only for series episodes", "properties": [
                        "title": ["type": "string"], "season": ["type": "integer", "minimum": 0], "episode": ["type": "integer", "minimum": 0],
                        "episode_title": ["type": "string"], "tmdb_id": ["type": "integer"],
                    ], "required": ["title", "season", "episode"]],
                    "unlock": ["type": "boolean", "default": false, "description": "Required when the title is confirmed and locked"],
                    "note": ["type": "string", "description": "Justification, appears as evidence"],
                ], required: ["title_id"]),
                output: output(["title_id": ["type": "string"], "identity": identitySchema, "hint": ["type": "string"]], required: ["title_id", "identity"]),
                hints: ToolHints(idempotent: true)
            ) { a, ktx in
                let t = try MCPTools.permission(.maintain, forValue: "set_match")
                let e = try await k.set(try MCPTools.readInto(a, W.MatchSetInput.self), from: MCPTools.from(ktx, t))
                let i = e.identity
                return try MCPTools.result(e, "\(i.title)\(i.year.map { " (\($0))" } ?? "") is now a suggestion\(i.tmdbId.map { ", TMDB \($0)" } ?? ""). Confirm with confirm_match.")
            },

            Tool(
                name: "confirm_match", title: "Confirm match",
                description: "Confirms the suggested identity of a title and locks it (default) so that scans no longer change it. Refuses when the status is open or evidence does not match (then despite_conflict: true, only after asking the user).",
                input: object([
                    "title_id": titleID,
                    "lock": ["type": "boolean", "default": true],
                    "despite_conflict": ["type": "boolean", "default": false, "description": "Confirm even if evidence does not match"],
                ], required: ["title_id"]),
                output: output(["title_id": ["type": "string"], "identity": identitySchema, "hint": ["type": "string"]], required: ["title_id", "identity"]),
                hints: ToolHints(idempotent: true)
            ) { a, ktx in
                let t = try MCPTools.permission(.maintain, forValue: "confirm_match")
                let e = try await k.confirm(try MCPTools.readInto(a, W.MatchConfirmInput.self), from: MCPTools.from(ktx, t))
                return try MCPTools.result(e, "\(e.identity.title) is confirmed\(e.identity.locked ? " and locked" : "").")
            },

            Tool(
                name: "scan_source", title: "Scan source",
                description: "Rescans a source right away (new, changed, removed files, technical data, titles), as a job of kind scan like POST /sources/{id}/scan, and waits for the end; if a scan is already running for the source, that is an error with its ID. Reports progress (notifications/progress) when the client sends a progressToken. Sources: resource cinevia://sources.",
                input: object([
                    "source_id": ["type": "string", "description": "e.g. qu-films (resource cinevia://sources)"],
                    "path": ["type": "string", "description": "Only this subfolder, relative to the source; files outside stay untouched"],
                    "checksums": ["type": "boolean", "default": false, "description": "Afterwards compute SHA-256 for files without a checksum (hours; in the night window, cancelable). The tool returns after the ingest; cinevia://jobs shows the status"],
                ], required: ["source_id"]),
                output: output(["job": jobSchema], required: ["job"]),
                hints: ToolHints(idempotent: true)
            ) { a, ktx in
                _ = try MCPTools.permission(.maintain, forValue: "scan_source")
                let job = try await k.scan(try MCPTools.readInto(a, W.SourceScanInput.self), report: ktx.progress)
                return try MCPTools.result(W.JobOutput(job: job), "Scan \(job.sourceId ?? "?"): \(job.message ?? "done").")
            },

            Tool(
                name: "create_job", title: "Create job",
                description: "Creates a job for the converter (a program on another machine; the server itself never converts). smooth: smooth motion to parameter.frame_rate (default 60 frames/s), the result is a second variant labeled \"60 fps\". convert_audio: DTS, DTS-HD and TrueHD to target.audio (e.g. eac3), video and remaining tracks stay; parameter.tracks selects tracks from tech.audio. convert_video: DVD title (MPEG-2, main film or episode) to H.264 in MKV for devices without MPEG-2 (Apple TV), audio copied, subtitles and chapters from the DVD, variant \"converted\"; assigned in the server's night window, started titles first. recognize_subtitles: an image track (PGS, VobSub) of a file via OCR (tesseract on the converter) as a WebVTT file next to the file, then a text track from 10001; file_id and parameter.track required. An identical open job is not created twice.",
                input: object([
                    "kind": ["type": "string", "enum": ["smooth", "convert_audio", "convert_video", "recognize_subtitles"]],
                    "title_id": titleID,
                    "file_id": ["type": "string", "description": "Variant (dat-...), otherwise the original variant of the title"],
                    "target": ["type": "object", "properties": [
                        "container": ["type": "string", "enum": ["mkv", "mp4"]],
                        "video": ["type": "string", "enum": ["hevc", "h264"], "description": "Only smooth"],
                        "audio": ["type": "string", "enum": ["eac3", "ac3", "aac", "flac", "pcm"], "description": "Required for convert_audio"],
                    ], "additionalProperties": false],
                    "parameter": ["type": "object", "description": "smooth: frame_rate (24 to 120). convert_audio: tracks (list of track numbers), channels (1 to 8), companion_audio (true: only an E-AC-3 audio file next to the untouched original instead of a second film; what discs with DTS or TrueHD need, see help, topic companion_audio). convert_video (DVD title to H.264): crf (10 to 30, default 18), preset (libx264), only_seconds (probe). recognize_subtitles: track (number in tech.subtitles), language (ISO 639-2/B, otherwise that of the track)"],
                ], required: ["kind"]),
                output: output(["job": jobSchema], required: ["job"]),
                hints: ToolHints(idempotent: true)
            ) { a, _ in
                _ = try MCPTools.permission(.maintain, forValue: "create_job")
                let (job, new) = try await k.jobCreate(try MCPTools.readInto(a, W.JobCreateInput.self))
                return try MCPTools.result(W.JobOutput(job: job),
                                                 "Job \(job.id) (\(job.kind.rawValue)) \(new ? "created" : "already existed"): \(job.message ?? job.status.rawValue).")
            },

            shared(W.devicesList) { _, t in
                let l = try await k.deviceEntries(for: try await k.profile(t))
                return try MCPTools.result(["items": l], l.isEmpty ? "No device is paired yet (help, topic pairing)." : l.map(MCPTools.text).joined(separator: "\n"))
            },

            shared(W.playbackStart) { a, t in
                do {
                    let e = try await k.playbackStart(try MCPTools.readInto(a, W.PlaybackStartInput.self), from: t)
                    let limits = (e.offer.limitations ?? []).map(\.text)
                    return try MCPTools.result(e, "\(e.title ?? "?") is \(e.state.status.rawValue) on \(e.deviceId) at \(MCPTools.clock(e.state.position)) (\(e.state.fileId ?? e.offer.fileId))."
                        + (limits.isEmpty ? "" : " Limitations: " + limits.joined(separator: "; ")))
                } catch let f as ToolError {
                    return ToolResult(structure: nil, text: f.message + (f.data.map { "\nNegotiation: " + $0.jsonText() } ?? ""), isError: true)
                }
            },

            shared(W.playbackControl) { a, t in
                let e = try await k.playbackControl(try MCPTools.readInto(a, W.PlaybackControlInput.self), from: t)
                return try MCPTools.result(e, "\(e.deviceId): \(e.state.status.rawValue) at \(MCPTools.clock(e.state.position)).")
            },

            shared(W.help(topics: Help.topics.map(\.name), sections: Knowledge.shared.sections.map(\.id))) { a, _ in
                let (e, text) = try MCPTools.help(try MCPTools.readInto(a, HelpInput.self))
                return try MCPTools.result(e, text)
            },

            shared(W.continueWatching) { a, t in
                let r = try await k.continueWatching(try MCPTools.readInto(a, MCPTools.ContinueInput.self), profile: try await k.profile(t))
                let lines = r.items.map { x in "\(x.title.series.map { "\($0.title) S\($0.season)E\($0.episode), " } ?? "")\(x.title.title) [\(x.title.id)]: at \(MCPTools.clock(x.position))\(x.minutesLeft.map { ", \($0) minutes left" } ?? ""), \(x.changedAt)" }
                return try MCPTools.result(r, lines.isEmpty ? "Nothing started and unfinished in this profile." : lines.joined(separator: "\n"))
            },

            shared(W.logRead) { a, _ in
                let r = try k.recentLog(try MCPTools.readInto(a, MCPTools.LogInput.self))
                return try MCPTools.result(r, r.lines.isEmpty ? "No such lines since \(r.since ?? "the start")." : r.lines.joined(separator: "\n"))
            },

            shared(W.performanceRead) { a, t in
                guard let machine = k.machine else { throw ToolError("The state of the machine is not available on this server.") }
                let (r, text) = try await k.performance(try MCPTools.readInto(a, MCPTools.PerformanceInput.self), from: t, machine: machine)
                return try MCPTools.result(r, text)
            },

            shared(W.prepareAction) { a, _ in
                let r = try await k.prepare(try MCPTools.readInto(a, MCPTools.PrepareInput.self))
                return try MCPTools.result(r, r.text)
            },

            shared(W.jobsList) { a, t in
                let l = try await k.jobsList(try MCPTools.readInto(a, W.JobsListInput.self), profile: try await k.profile(t))
                let lines = l.items.map { "\($0.id) \($0.kind.rawValue) \($0.titleId ?? $0.sourceId ?? ""): \($0.status.rawValue)\($0.message.map { ", \($0)" } ?? "")" }
                return try MCPTools.result(l, lines.isEmpty ? "No jobs." : lines.joined(separator: "\n") + (l.next.map { "\nMore with after \($0)." } ?? ""))
            },

            shared(W.jobsCreate) { a, _ in
                let r = try await k.batchCreate(try MCPTools.readInto(a, JobBatch.self))
                return try MCPTools.result(r, ToolTexts.batch(r))
            },

            shared(W.enqueueDVDs) { a, _ in
                let r = try await k.enqueue(try MCPTools.readInto(a, Enqueue.self))
                return try MCPTools.result(r, ToolTexts.enqueueing(r))
            },

            shared(W.sourceContent) { a, _ in
                let r = try await k.sourceContent(try MCPTools.readInto(a, W.SourceContentInput.self))
                return try MCPTools.result(r, "\(r.items.count) files\(r.next.map { ", more with after \($0)" } ?? "").")
            },

            shared(W.stillsOpen) { a, _ in
                let r = try await k.stillsOpen(try MCPTools.readInto(a, StillsOpenInput.self))
                let list = r.items.prefix(10).map { "\($0.titleId) \($0.title) (\($0.approval))" }.joined(separator: ", ")
                return try MCPTools.result(r, "\(r.items.count) stills\(r.approvalNeeded ? "" : " (approval switched off: the server shows them right away)")\(list.isEmpty ? "" : ": " + list).")
            },

            shared(W.stillApprove) { a, t in
                let s = try await k.stillApprove(try MCPTools.readInto(a, StillInput.self), from: t)
                return try MCPTools.result(s, "Still of \(s.title) (\(s.titleId)) is approved and shown as the backdrop.")
            },

            shared(W.stillDiscard) { a, t in
                let r = try await k.stillDiscard(try MCPTools.readInto(a, StillInput.self), from: t)
                return try MCPTools.result(r, "Still of \(r.titleId) discarded; " + (r.job.map { "new job \($0.id) avoids \(r.discardedSeconds.count) discarded positions." } ?? "no new job: \(r.reason ?? "?")."))
            },

            shared(W.getSourceFindings) { a, _ in
                let r = try await k.getSourceFindings(try MCPTools.readInto(a, SourceFindingsInput.self))
                let v = r.suggestions.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
                return try MCPTools.result(r, "\(r.findings.count) findings (\(r.discImageMissing) disc_image_missing, \(r.sidecarOrphaned) sidecar_orphaned), \(r.titlesInCatalog) titles in the catalog, \(r.withCandidate) with a candidate\(v.isEmpty ? "" : "; suggestions: " + v).")
            },

            shared(W.sourceCleanUp) { a, _ in
                let r = try await k.cleanup(try MCPTools.readInto(a, SourceCleanUpInput.self))
                return try MCPTools.result(r, ToolTexts.cleanup(r))
            },

            shared(W.jobsOverview) { _, _ in
                let u = try await k.overview()
                return try MCPTools.result(u, ToolTexts.overview(u))
            },

            shared(W.jobCancel) { a, _ in
                let x = try await k.cancel(try MCPTools.readInto(a, W.JobIdInput.self).jobId)
                return try MCPTools.result(W.JobOutput(job: x), ToolTexts.job(x, "canceled"))
            },

            shared(W.jobRetry) { a, t in
                let (x, new) = try await k.retry(try MCPTools.readInto(a, W.JobIdInput.self).jobId, from: t)
                return try MCPTools.result(W.JobRetryOutput(job: x, new: new),
                                                 ToolTexts.job(x, new ? "newly created" : "is already open"))
            },

            shared(W.settingsRead) { _, _ in
                let e = try k.settingsRead()
                return try MCPTools.result(e, ToolTexts.settings(e))
            },

            shared(W.settingsSet) { a, t in
                let (e, changed) = try k.settingsSet(try MCPTools.readInto(a, SettingsChange.self), from: t)
                return try MCPTools.result(e, ToolTexts.settings(e, changed: changed))
            },

            Tool(
                name: "get_check_reports", title: "Get check reports",
                description: "Check reports of a title, newest first: how a variant played on a device model with an app version (result passed|deviations|not_checked, deviations with feature, nominal, actual). Disc menus are never checked (menus always not_checked). Optionally filter by model or file_id.",
                input: object([
                    "title_id": titleID,
                    "model": ["type": "string", "description": "Only this device model, e.g. \"Apple TV 4K (3rd generation)\""],
                    "file_id": ["type": "string", "description": "Only this variant"],
                ], required: ["title_id"]),
                output: output([
                    "title_id": ["type": "string"],
                    "reports": ["type": "array", "items": ["type": "object", "description": "openapi.yaml, schema CheckReport"]],
                    "last_check": ["type": ["object", "null"], "properties": [
                        "report_id": ["type": "string"], "file_id": ["type": "string"], "checked_at": ["type": "string"],
                        "model": ["type": "string"], "result": ["type": "string", "enum": ["passed", "deviations", "not_checked"]],
                    ]],
                ], required: ["title_id", "reports"]),
                hints: .reading
            ) { a, _ in
                let t = try MCPTools.permission(.read, forValue: "get_check_reports")
                let e = try await k.checkReportsRead(try MCPTools.readInto(a, W.CheckReportReadInput.self), profile: try await k.profile(t))
                let lines = e.reports.map { b in
                    "\(b.device.model), \(b.software.name) \(b.software.version), \(b.fileId): \(b.result.rawValue)"
                        + (b.deviations.isEmpty ? "" : " (" + b.deviations.map(\.feature).joined(separator: ", ") + ")")
                }
                return try MCPTools.result(e, "\(e.reports.count) check report(s) for \(e.titleId).\n" + lines.joined(separator: "\n"))
            },

            shared(W.genresList) { a, _ in
                let g = try await k.genres(try MCPTools.readInto(a, W.GenresInput.self))
                return try MCPTools.result(g, ToolTexts.genres(g))
            },
            shared(W.seriesList) { a, t in
                let l = try await k.series(try MCPTools.readInto(a, W.SeriesInput.self), profile: try await k.profile(t))
                return try MCPTools.result(l, ToolTexts.series(l))
            },
            shared(W.seriesEpisodes) { a, t in
                let l = try await k.episodes(try MCPTools.readInto(a, W.SeriesEpisodesInput.self), profile: try await k.profile(t))
                return try MCPTools.result(l, ToolTexts.episodes(l))
            },
            shared(W.getOffset) { a, t in
                let v = try await k.getOffset(try MCPTools.readInto(a, W.OffsetReadInput.self), profile: try await k.profile(t))
                return try MCPTools.result(v, ToolTexts.offset(v))
            },
            shared(W.offsetSet) { a, t in
                let v = try await k.offsetSet(try MCPTools.readInto(a, W.OffsetSetInput.self), device: t.device, profile: try await k.profile(t))
                return try MCPTools.result(v, "Set: " + ToolTexts.offset(v))
            },
            shared(W.duplicatesDecide) { a, _ in
                let r = try await k.sameDecide(try MCPTools.readInto(a, W.DuplicatesInput.self))
                return try MCPTools.result(r, ToolTexts.same(r))
            },
            shared(W.diagnosis) { _, _ in
                let e = try await k.diagnosis()
                return try MCPTools.result(e, Diagnosis.short(e) + "\n\n" + Diagnosis.blackOut(Diagnosis.text(e)))
            },
            shared(W.reportCreate) { a, _ in
                let b = try MCPTools.readInto(a, ReportInput.self)
                let e = try await k.diagnosis()
                let first = e.points.first { $0.state == .problem } ?? e.points.first { $0.state == .hint }
                let title = Diagnosis.blackOut("\(Product.name) \(e.version): " + (first.map { "\($0.name): \($0.text)" } ?? "Problem during operation"))
                let text = Diagnosis.report(e, description: b.description)
                return try MCPTools.result(Report(title: String(title.prefix(120)), text: text), text)
            },
            shared(W.pairingsWaiting) { _, t in
                let l = try k.pairingsWaiting(from: t)
                let now = Posix.now
                let lines = l.items.map { e in
                    "\(PairingCommand.device(e)): code \(e.code), identifier \(e.identifier ?? "-"), \(PairingCommand.remainingTime(max(0, (TimeFormat.fromISO(e.validUntil) ?? now) - now))) left"
                }
                return try MCPTools.result(l, l.items.isEmpty ? "No device is waiting to pair."
                    : "\(l.items.count) device(s) waiting to pair. Enter the code on the device, compare the identifier first.\n" + lines.joined(separator: "\n"))
            },
            shared(W.state) { a, _ in
                let language = MCPLanguage.choose(a["language"]?.text)
                let z = try await k.state(language: language)
                return try MCPTools.result(z, z.text(language))
            },
            shared(W.checkForUpdate) { a, _ in
                let s = try await k.checkForUpdate(try MCPTools.readInto(a, W.UpdateCheckInput.self).now ?? false)
                return try MCPTools.result(s, ToolTexts.update(s))
            },

            shared(W.installUpdate) { a, t in
                let e = try MCPTools.readInto(a, UpdateInstall.self)
                let s = try k.installUpdate(e.version, from: t.id, despiteStream: e.despiteStream ?? false)
                return try MCPTools.result(s, ToolTexts.update(s))
            },

            shared(W.watchlistRead) { a, t in
                let l = try await k.watchlistRead(try MCPTools.readInto(a, W.WatchlistReadInput.self), profile: try await k.profile(t))
                return try MCPTools.result(l, ToolTexts.watchlist(l))
            },
            shared(W.watchlistSet) { a, t in
                let e = try await k.watchlistSet(try MCPTools.readInto(a, W.WatchlistSetInput.self), account: try await k.profile(t).account)
                return try MCPTools.result(e, ToolTexts.watchlist(e))
            },
            shared(W.profileList) { _, t in
                let p = try await k.profile(t), kat = k.catalog
                let r = W.ProfileListOutput(items: try await k.inPool { try kat.profiles().map(\.proto) }, active: p.id)
                return try MCPTools.result(r, ToolTexts.profiles(r))
            },
        ]
    }
}

/// Resources per protocol/mcp.md, section 3, as far as the server has them.
struct MCPResources: ResourcesSource {
    let w: MCPTools
    init(_ w: MCPTools) { self.w = w }

    func resources() async -> [Resource] {
        [
            Resource(uri: "cinevia://catalog", name: "catalog", title: "Catalog", description: "All titles in short form with status and availability"),
            Resource(uri: "cinevia://review_list", name: "review_list", title: "Review list", description: "Titles with status open or suggestion"),
            Resource(uri: "cinevia://sources", name: "sources", title: "Sources", description: "Sources with reachability and number of files"),
            Resource(uri: "cinevia://devices", name: "devices", title: "Devices", description: "Paired devices with connection, capabilities and playback state"),
            Resource(uri: "cinevia://jobs", name: "jobs", title: "Jobs", description: "Jobs for the converter, newest first"),
        ] + Help.topics.map { t in
            let language = MCPLanguage.choose(nil)
            return Resource(uri: Help.uri(t.name), name: "help_\(t.name)", title: t.title(language), description: t.short(language), mimeType: "text/markdown")
        }
    }

    func templates() async -> [ResourcesTemplate] {
        [ResourcesTemplate(uriTemplate: "cinevia://titles/{title_id}", name: "title", title: "Title", description: "Title with identity, evidence, variants and technical data"),
         ResourcesTemplate(uriTemplate: Help.prefix + "{topic}", name: "help", title: "Help",
                           description: "Help on Cinevia as Markdown; topic: " + Help.topics.map(\.name).joined(separator: ", ")
                               + ". Language from Accept-Language or ?language=en", mimeType: "text/markdown")]
    }

    func readInto(uri: String) async throws -> [ResourcesContent] {
        guard MCPCaller.token?.may(.read) == true else { throw RPCError.resourceMissing(uri) }
        if let current = LegacyV1.resourceURI(uri) {
            return try await readInto(uri: current).map { LegacyV1.resourceContent($0, uri: uri) }
        }
        if let (topic, language) = Help.parse(uri) {
            return [ResourcesContent(uri: uri, mimeType: "text/markdown", text: topic.text(language ?? MCPLanguage.choose(nil)))]
        }
        let value: JSONValue?
        do {
            // Age rating like the tools and REST
            let profile = try await w.profile(MCPCaller.token)
            switch uri {
            case "cinevia://catalog":
                let k = w.catalog
                let title = try await w.inPool { try k.titleSearch(search: nil, status: [], kind: nil, series: nil, profile: profile, limit: Int.max, fromPoint: 0, reachable: k.reachability()).items }
                value = try JSONValue.off(ToolData.Catalog(snapshot: TimeFormat.iso(Posix.now), title: title))
            case "cinevia://review_list": value = try JSONValue.off(await w.open(.init(limit: 500), profile: profile))
            case "cinevia://sources": value = try JSONValue.off(Listing(await w.sources(profile: profile)))
            case "cinevia://devices": value = try JSONValue.off(Listing(await w.devices(for: profile)))
            case "cinevia://jobs": value = try JSONValue.off(await w.jobs(profile: profile))
            default:
                let prefix = "cinevia://titles/"
                guard uri.hasPrefix(prefix), !uri.dropFirst(prefix.count).contains("/") else { throw RPCError.resourceMissing(uri) }
                let id = String(uri.dropFirst(prefix.count))
                try await w.unlocked(try MCPTools.titleNumber(id), for: profile)
                value = try await w.title(id).map(JSONValue.off)
            }
        } catch is ToolError {
            throw RPCError.resourceMissing(uri)
        }
        guard let value else { throw RPCError.resourceMissing(uri) }
        return [ResourcesContent(uri: uri, text: value.jsonText(pretty: true))]
    }
}

// MARK: - HTTP

/// Writes parts of an SSE response from a task into the channel.
final class ChannelWriter: StreamWriter {
    let channel: Channel
    init(_ channel: Channel) { self.channel = channel }

    func writeFile(_ data: Data) -> Bool {
        guard channel.isActive else { return false }
        channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(channel.allocator.buffer(bytes: data))), promise: nil)
        return true
    }
}

extension RequestHandler {
    /// `/mcp`: check the token (permission `read`), then hand over to the transport. The tools check their
    /// permission themselves (`MCPCaller.token`).
    func mcp(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) {
        guard let transport = services.mcp else {
            return failure(context, k, .notFound, "not_found", Message("mcp_off"))
        }
        guard let secret = Self.bearer(k.headers) else {
            return notRegistered(context, k, Message("token_missing"))
        }
        let access = services.access, d = services
        inPool(context, k, { try access.check(secret, now: Posix.now)?.inKidsArea(d) }) { token in
            guard let token else { return self.notRegistered(context, k, Message("token_invalid")) }
            guard !token.waiting else { return self.failure(context, k, .forbidden, "approval_pending", Message("approval_pending")) }
            guard token.may(.read) else {
                return self.failure(context, k, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text("read")]))
            }
            var header: [String: String] = [:]
            for (n, v) in k.headers {
                let n = n.lowercased()
                header[n] = header[n].map { $0 + ", " + v } ?? v
            }
            // We check the bearer; the transport must not compare it with a fixed value.
            header["authorization"] = nil
            let request = HTTPRequest(method: k.method.rawValue, path: k.uri, header: header, body: Data(content))
            let p = context.eventLoop.makePromise(of: HTTPResponse.self)
            let language = k.headers.first(name: "accept-language"), host = k.headers.first(name: "host")
            p.completeWithTask {
                await MCPCaller.$token.withValue(token) {
                    await MCPCaller.$acceptLanguage.withValue(language) {
                        await MCPCaller.$host.withValue(host) { await transport.process(request) }
                    }
                }
            }
            p.futureResult.assumeIsolated().whenSuccess { a in self.mcpResponse(context, k, a, token) }
        }
    }

    private func mcpResponse(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ a: HTTPResponse, _ token: AccessGrant.Token) {
        var h = HTTPHeaders()
        for (n, v) in a.header { h.add(name: n, value: v) }
        let status = HTTPResponseStatus(statusCode: a.status)
        switch a.content {
        case let .data(d):
            respond(context, k, status, h, body: Array(d))
        case let .stream(generator):
            h.replaceOrAdd(name: "cache-control", value: "no-store")
            writeHeader(context, k, status, h)
            context.flush()
            let writer = ChannelWriter(context.channel)
            let loop = context.eventLoop
            let done = loop.makePromise(of: Void.self)
            done.completeWithTask { await MCPCaller.$token.withValue(token) { await generator(writer) } }
            done.futureResult.assumeIsolated().whenComplete { _ in
                guard context.channel.isActive else { return }
                self.stop(context, k, status: status, bytes: 0)
            }
        }
    }
}

/// Input and output of `create_report`.
struct ReportInput: Decodable { var description: String? }
struct Report: Codable { var title: String; var text: String }
