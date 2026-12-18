import CineviaMCP
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// The tools from protocol/mcp.md against the in-memory catalog.
/// The schemas here are the source; mcp.md shows the same ones (generated with `mcp-example-server --tools`).
public enum Tools {
    // MARK: Schema building blocks

    static let titleID: JSONValue = ["type": "string", "description": "Title ID from search_titles, e.g. tit-0001"]
    static let deviceField: JSONValue = ["type": "string", "description": "Device ID or name, e.g. \"Living Room\" (list: resource cinevia://devices)"]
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
    static let titleSummarySchema = W.Schema.titleSummary
    static let jobSchema = W.Schema.job
    static let resultEnum: JSONValue = ["type": "string", "enum": ["passed", "deviations", "not_checked"]]
    static let checkReportSchema: JSONValue = [
        "type": "object",
        "properties": [
            "id": ["type": "string"], "title_id": ["type": "string"], "file_id": ["type": "string"],
            "playlists": ["type": "array", "items": ["type": "string"]], "checked_at": ["type": "string"],
            "check_plan": ["type": ["string", "null"]],
            "device": ["type": "object", "properties": [
                "device_id": ["type": ["string", "null"]], "model": ["type": "string"], "kind": ["type": "string"],
                "output": ["type": ["string", "null"]],
            ], "required": ["model"]],
            "software": ["type": "object", "properties": [
                "name": ["type": "string"], "version": ["type": "string"], "system": ["type": ["string", "null"]],
                "engine": ["type": ["string", "null"]],
            ], "required": ["name", "version"]],
            "levels": ["type": "array", "items": ["type": "string", "enum": ["inner", "reference_comparison", "reference_disc", "outer"]]],
            "result": resultEnum,
            "deviations": ["type": "array", "items": ["type": "object", "properties": [
                "feature": ["type": "string"], "nominal": [:], "actual": [:], "severity": ["type": "string", "enum": ["must", "should"]],
                "playlist": ["type": ["string", "null"]], "time": ["type": ["number", "null"]],
                "track": ["type": ["integer", "null"]], "message": ["type": ["string", "null"]],
            ], "required": ["feature", "nominal", "actual"]]],
            "not_checked": ["type": "array", "items": ["type": "object", "properties": [
                "feature": ["type": "string"], "reason": ["type": "string"],
            ], "required": ["feature", "reason"]]],
            "menus": ["type": "string", "enum": ["not_checked"]],
        ],
        "required": ["file_id", "checked_at", "device", "software", "levels", "result", "deviations", "menus"],
    ]
    static let stateSchema: JSONValue = [
        "type": "object",
        "properties": [
            "status": ["type": "string", "enum": ["empty", "loading", "playing", "paused", "finished", "error"]],
            "title_id": ["type": "string"], "file_id": ["type": "string"], "position": ["type": "number"],
            "duration": ["type": "number"], "audio_track": ["type": "integer"], "subtitle_track": ["type": "integer"],
            "volume": ["type": "number"], "time": ["type": "string"],
        ],
        "required": ["status", "time"],
    ]

    static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        ["type": "object", "properties": .object(properties), "required": .list(required.map { .text($0) }), "additionalProperties": false]
    }

    static func output(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        ["type": "object", "properties": .object(properties), "required": .list(required.map { .text($0) })]
    }

    /// Decodes the arguments into the input type from CineviaProtocol; errors become tool errors with the field path.
    static func readInto<T: Decodable>(_ a: JSONValue, _ type: T.Type) throws -> T {
        do { return try a.asValue(T.self) } catch let f as DecodingError {
            switch f {
            case .keyNotFound(let k, let c): throw ToolError("Argument \(path(c.codingPath + [k])) is missing.")
            case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
                throw ToolError("Argument \(path(c.codingPath)) does not match: \(c.debugDescription)")
            @unknown default: throw ToolError("Arguments do not match: \(f)")
            }
        }
    }

    static func path(_ p: [CodingKey]) -> String { p.isEmpty ? "(root)" : p.map(\.stringValue).joined(separator: ".") }

    static func result<T: Encodable>(_ value: T, _ text: String) throws -> ToolResult {
        ToolResult(structure: try JSONValue.off(value), text: text)
    }

    static func time(_ s: Int) -> String { "\(s / 3600):\(Catalog.digits(s / 60 % 60, 2)):\(Catalog.digits(s % 60, 2))" }

    // MARK: Tools

    public static func all(_ k: Catalog) -> [Tool] {
        [
            Tool(
                name: "search_titles", title: "Search titles",
                description: ToolTexts.titleSearch,
                input: W.Schema.titleSearchInput,
                output: W.Schema.searchResult,
                hints: .reading
            ) { a, _ in
                let e = try await k.search(try readInto(a, W.TitleSearchInput.self))
                let n = e.total ?? e.items.count
                let names = e.items.prefix(5).map { t in "\(t.title)\(t.year.map { " (\($0))" } ?? "") [\(t.id), \(t.status)]" }
                return try result(e, n == 0 ? "No matches." : "\(n) matches: " + names.joined(separator: "; "))
            },

            Tool(
                name: "check_title", title: "Check title",
                description: ToolTexts.titleCheck,
                input: object(["title_id": titleID, "language": W.Schema.language], required: ["title_id"]),
                output: output([
                    "title": ["type": "object", "properties": ["id": ["type": "string"], "kind": ["type": "string"], "identity": identitySchema, "variants": ["type": "array", "items": ["type": "object"]], "metadata": metadataSchema], "required": ["id", "kind", "identity", "variants"]],
                    "progress": ["type": "object", "description": "Saved playback position (openapi.yaml, schema PlaybackProgress)", "properties": [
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
                let e = try await k.check(try readInto(a, W.TitleCheckInput.self))
                let i = e.title.identity
                return try result(e, "\(i.title) (\(i.status)): \(e.rating.hints.joined(separator: " "))")
            },

            Tool(
                name: "set_match", title: "Set match",
                description: "Sets the identity of a title (TMDB ID, Wikidata ID, title, year, for episodes series with season/episode). The server fetches the data and renews the evidence. The result is always status suggestion, never confirmed: then check the evidence and call confirm_match. Locked titles only with unlock: true.",
                input: object([
                    "title_id": titleID,
                    "tmdb_id": ["type": "integer", "minimum": 1, "description": "TMDB ID of the movie or series"],
                    "wikidata_id": ["type": "string", "description": "e.g. Q12345"],
                    "title": ["type": "string"],
                    "original_title": ["type": "string"],
                    "year": ["type": "integer", "minimum": 1880, "maximum": 2100],
                    "series": ["type": "object", "description": "Only for series episodes", "properties": [
                        "title": ["type": "string"], "season": ["type": "integer", "minimum": 0], "episode": ["type": "integer", "minimum": 0],
                        "episode_title": ["type": "string"], "tmdb_id": ["type": "integer"],
                    ], "required": ["title", "season", "episode"]],
                    "unlock": ["type": "boolean", "default": false, "description": "Required if the title is confirmed and locked"],
                    "note": ["type": "string", "description": "Reason, appears as evidence"],
                ], required: ["title_id"]),
                output: output(["title_id": ["type": "string"], "identity": identitySchema, "hint": ["type": "string"]], required: ["title_id", "identity"]),
                hints: ToolHints(idempotent: true)
            ) { a, ktx in
                let e = try await k.setMatch(try readInto(a, W.MatchSetInput.self), from: "MCP (\(ktx.clientName ?? "unknown"))")
                let evidence = e.identity.evidence.map { b in "\(b.field) \(b.matches.map { $0 ? "matches" : "does NOT match" } ?? "without comparison")" }
                return try result(e, "\(e.identity.title) is now a suggestion. Evidence: \(evidence.joined(separator: ", ")).")
            },

            Tool(
                name: "confirm_match", title: "Confirm match",
                description: "Confirms the suggested identity of a title and locks it (default) so that scans and enrichment no longer change it. Refuses if the status is open or evidence does not match (then despite_conflict: true, only after asking the user).",
                input: object([
                    "title_id": titleID,
                    "lock": ["type": "boolean", "default": true],
                    "despite_conflict": ["type": "boolean", "default": false, "description": "Confirm even if evidence does not match"],
                ], required: ["title_id"]),
                output: output(["title_id": ["type": "string"], "identity": identitySchema], required: ["title_id", "identity"]),
                hints: ToolHints(idempotent: true)
            ) { a, ktx in
                let e = try await k.confirm(try readInto(a, W.MatchConfirmInput.self), from: "MCP (\(ktx.clientName ?? "unknown"))")
                return try result(e, "\(e.identity.title) is confirmed\(e.identity.locked ? " and locked" : "").")
            },

            Tool(
                name: "scan_source", title: "Scan source",
                description: "Re-reads a source (or a subfolder) and creates a scan job. Waits for the end and reports progress along the way (notifications/progress) if the client sends a progressToken. Sources: resource cinevia://sources.",
                input: object([
                    "source_id": ["type": "string", "description": "e.g. qu-raid-zuhause or qu-lakeside"],
                    "path": ["type": "string", "description": "Only this subfolder, relative to the source"],
                    "checksums": ["type": "boolean", "default": false, "description": "Recompute SHA-256 (slow)"],
                ], required: ["source_id"]),
                output: output(["job": jobSchema], required: ["job"]),
                hints: ToolHints(idempotent: true)
            ) { a, ktx in
                let job = try await k.createScanOn(try readInto(a, W.SourceScanInput.self))
                let done = await k.scan(job.id, report: ktx.progress) ?? job
                return try result(W.JobOutput(job: done), "Scan \(done.id): \(done.message ?? done.status.rawValue).")
            },

            Tool(
                name: "start_playback", title: "Start playback",
                description: "Starts a title on a device (e.g. \"Living Room\"). The server negotiates the matching variant with the device capabilities (original first, never transcoding) and sends the command. Error if the device is not connected or no variant fits; the result then says why and whether a conversion would help.",
                input: object([
                    "title_id": titleID,
                    "device": deviceField,
                    "position": ["type": ["number", "null"], "minimum": 0, "description": "Seconds; omitted = saved position, 0 = from the start"],
                    "file_id": ["type": "string", "description": "Force a specific variant"],
                    "audio_language": ["type": "string", "description": "Any form: de, ger, deu or de-DE; responses use ISO 639-2/B (ger)"],
                    "subtitle_language": ["type": "string", "description": "Like audio_language"],
                ], required: ["title_id", "device"]),
                output: output([
                    "command_id": ["type": "string"], "device_id": ["type": "string"], "title": ["type": "string"],
                    "offer": ["type": "object", "description": "Chosen offer from capability matching (openapi.yaml, schema Offer)"],
                    "state": stateSchema,
                ], required: ["command_id", "device_id", "offer", "state"]),
                hints: ToolHints()
            ) { a, _ in
                do {
                    let e = try await k.startPlayback(try readInto(a, W.PlaybackStartInput.self))
                    let on = e.offer
                    let einschr = (on.limitations ?? []).map(\.text)
                    let pos = Int(e.state.position ?? 0)
                    return try result(e, "\(e.title ?? "?") is playing on \(e.deviceId) from \(time(pos)) (\(on.kind), \(on.fileId))."
                        + (einschr.isEmpty ? "" : " Limitations: " + einschr.joined(separator: "; ")))
                } catch let f as ToolError {
                    return ToolResult(structure: nil, text: f.message + (f.data.map { "\nNegotiation: " + $0.jsonText() } ?? ""), isError: true)
                }
            },

            Tool(
                name: "control_playback", title: "Control playback",
                description: "Controls the current playback on a device: pause, next, stop, jump (position in s), relative (seconds, negative = back), chapters (number), audio_track (track), subtitles (track, null = off), volume (value 0..1).",
                input: object([
                    "device": deviceField,
                    "command": ["type": "string", "enum": ["pause", "next", "stop", "jump", "relative", "chapters", "audio_track", "subtitles", "volume"]],
                    "position": ["type": "number", "minimum": 0],
                    "seconds": ["type": "number"],
                    "chapters": ["type": "integer", "minimum": 1],
                    "track": ["type": ["integer", "null"], "minimum": 0],
                    "value": ["type": "number", "minimum": 0, "maximum": 1],
                ], required: ["device", "command"]),
                output: output(["command_id": ["type": "string"], "device_id": ["type": "string"], "state": stateSchema], required: ["command_id", "device_id", "state"]),
                hints: ToolHints()
            ) { a, _ in
                let e = try await k.control(try readInto(a, W.PlaybackControlInput.self))
                return try result(e, "\(e.deviceId): \(e.state.status) at \(Int(e.state.position ?? 0)) s.")
            },

            Tool(
                name: "open_matches", title: "Open matches",
                description: "List of titles still to be checked (status open and/or suggestion), open first, within that mismatched evidence first. With a reason per title. Plus duplicates: titles that may be the same movie (same ID, different file name), for decide_duplicates.",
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
                let e = await k.open(try readInto(a, W.OpenMatchesInput.self))
                let lines = e.items.map { x in "\(x.title.title) [\(x.title.id), \(x.title.status)]: \(x.reason)" }
                return try result(e, "\(e.total) to check.\n" + lines.joined(separator: "\n"))
            },

            Tool(
                name: "create_job", title: "Create job",
                description: "Creates a background job: conversion (for the optional converter, e.g. MPEG-2 or VC-1 to HEVC/H.264, or UHD for narrow links; target optional), smooth (interpolated frames to target.frame_rate, e.g. 59.94, yields a second MP4 variant next to the original; parameter.mode highQuality|lowLatency, parameter.renew recomputes an existing variant), convert_audio (audio tracks target.tracks to target.audio eac3|aac in a separate MKA file), convert_video (DVD image with MPEG-2 to H.264 in MKV; parameter.crf 10 to 30, parameter.only_seconds for a sample), import (parameter.format bestand_csv|nfo|jellyfin, parameter.path), enrichment (fetch metadata again), checksum (SHA-256). Without file_id, smooth, convert_audio, convert_video and conversion take the original of the title. Scans via scan_source.",
                input: object([
                    "kind": ["type": "string", "enum": ["conversion", "smooth", "convert_audio", "convert_video", "import", "enrichment", "checksum"]],
                    "title_id": titleID,
                    "file_id": ["type": "string"],
                    "target": ["type": "object", "description": "For conversion, smooth (frame_rate required) and convert_audio (audio required)", "properties": [
                        "container": ["type": "string", "enum": ["mp4", "mkv", "hls"]],
                        "video": ["type": "string", "enum": ["hevc", "h264", "av1"]],
                        "audio": ["type": "string", "enum": ["aac", "ac3", "eac3", "alac", "pcm"], "description": "Target audio codec; for convert_audio eac3 or aac"],
                        "frame_rate": ["type": "number", "minimum": 1, "maximum": 120, "description": "Target frame rate for smooth, e.g. 59.94 or 50"],
                        "tracks": ["type": "array", "items": ["type": "integer", "minimum": 1], "description": "Audio tracks for convert_audio; all if omitted"],
                        "max_bitrate": ["type": "integer", "minimum": 500000],
                    ], "additionalProperties": false],
                    "parameter": ["type": "object", "description": "Kind-specific"],
                ], required: ["kind"]),
                output: output(["job": jobSchema], required: ["job"]),
                hints: ToolHints()
            ) { a, _ in
                let job = try await k.createJobOn(try readInto(a, W.JobCreateInput.self))
                return try result(W.JobOutput(job: job), "Job \(job.id) (\(job.kind)) created: \(job.message ?? job.status.rawValue).")
            },

            Tool(W.jobsCreate) { a, _ in
                let r = try await k.batchCreate(try readInto(a, JobBatch.self))
                return try result(r, ToolTexts.batch(r))
            },

            Tool(W.settingsRead) { _, _ in
                let e = await k.settings()
                return try result(e, ToolTexts.settings(e))
            },
            Tool(W.settingsSet) { a, _ in
                let change = try readInto(a, SettingsChange.self)
                // as on the server: no TMDB key via MCP (server session 65)
                if change.tmdbKey != .remains {
                    throw ToolError("tmdb_key not via MCP: set your own TMDB key in the web client under Settings or with PATCH /settings")
                }
                let (e, changed) = try await k.settingsChange(change)
                return try result(e, ToolTexts.settings(e, changed: changed))
            },
            Tool(W.enqueueDVDs) { a, _ in
                let r = try await k.enqueue(try readInto(a, Enqueue.self))
                return try result(r, ToolTexts.enqueueing(r))
            },
            Tool(W.jobsOverview) { _, _ in
                let u = await k.jobOverview()
                return try result(u, ToolTexts.overview(u))
            },
            Tool(W.jobCancel) { a, _ in
                let x = try await k.breakFrom(try readInto(a, W.JobIdInput.self).jobId)
                return try result(W.JobOutput(job: x), ToolTexts.job(x, "canceled"))
            },
            Tool(W.jobRetry) { a, _ in
                let (x, new) = try await k.retry(try readInto(a, W.JobIdInput.self).jobId)
                return try result(W.JobRetryOutput(job: x, new: new), ToolTexts.job(x, new ? "newly created" : "is already open"))
            },
            Tool(W.sourceContent) { a, _ in
                let e = try readInto(a, W.SourceContentInput.self)
                guard let r = await k.sourceContent(e) else { throw ToolError("Source \(e.sourceId) does not exist.") }
                return try result(r, "\(r.items.count) files in \(e.sourceId)\(r.next == nil ? "" : ", more with after \(r.next!)").")
            },
            Tool(W.getSourceFindings) { a, _ in
                let e = try readInto(a, SourceFindingsInput.self)
                guard let r = await k.findings(e.sourceId) else { throw ToolError("Source \(e.sourceId) does not exist.") }
                return try result(r, "\(r.findings.count) findings in \(e.sourceId), \(r.withCandidate) with a candidate.")
            },
            // Approval of stills (server session 73): the example server has no converter, so no stills
            Tool(W.stillsOpen) { a, _ in
                _ = try readInto(a, StillsOpenInput.self)
                return try result(StillList(items: [], approvalNeeded: true), "No stills (the example server has no converter).")
            },
            Tool(W.stillApprove) { a, _ in
                let e = try readInto(a, StillInput.self)
                throw ToolError("There is no still for \(e.titleId) (open_stills).")
            },
            Tool(W.stillDiscard) { a, _ in
                let e = try readInto(a, StillInput.self)
                throw ToolError("There is no still for \(e.titleId) (open_stills).")
            },
            Tool(W.checkForUpdate) { _, _ in
                try result(ExampleServer.update, ToolTexts.update(ExampleServer.update))
            },
            Tool(W.installUpdate) { _, _ in
                throw ToolError("No update channel configured (the example server does not update itself).")
            },
            Tool(W.sourceCleanUp) { a, _ in
                let e = try readInto(a, SourceCleanUpInput.self)
                guard let r = await k.cleanup(e.sourceId, probe: e.probe ?? false) else { throw ToolError("Source \(e.sourceId) does not exist.") }
                return try result(r, ToolTexts.cleanup(r))
            },

            Tool(
                name: "get_check_reports", title: "Read check reports",
                description: "Check reports of a title, newest first: how a variant was played on a device model with an app version (result passed|deviations|not_checked, deviations with feature, nominal, actual). Disc menus are never checked (menus always not_checked). Optionally filter by model or file_id.",
                input: object([
                    "title_id": titleID,
                    "model": ["type": "string", "description": "Only this device model, e.g. \"Apple TV 4K (3rd generation)\""],
                    "file_id": ["type": "string", "description": "Only this variant"],
                ], required: ["title_id"]),
                output: output([
                    "title_id": ["type": "string"],
                    "reports": ["type": "array", "items": checkReportSchema],
                    "last_check": ["type": ["object", "null"], "properties": [
                        "report_id": ["type": "string"], "file_id": ["type": "string"], "checked_at": ["type": "string"],
                        "model": ["type": "string"], "result": resultEnum,
                    ]],
                ], required: ["title_id", "reports"]),
                hints: .reading
            ) { a, _ in
                let e = try await k.readCheckReports(try readInto(a, W.CheckReportReadInput.self))
                let lines = e.reports.map { b in
                    "\(b.device.model), \(b.software.name) \(b.software.version), \(b.fileId): \(b.result)"
                        + (b.deviations.isEmpty ? "" : " (" + b.deviations.map(\.feature).joined(separator: ", ") + ")")
                }
                return try result(e, "\(e.reports.count) check report(s) for \(e.titleId).\n" + lines.joined(separator: "\n"))
            },

            Tool(W.genresList) { a, _ in
                let e = try readInto(a, W.GenresInput.self)
                let g = await k.genres(language: try Catalog.language(e.language))
                return try result(g, ToolTexts.genres(g))
            },

            Tool(W.seriesList) { a, _ in
                let e = try readInto(a, W.SeriesInput.self)
                let all = await k.series()
                let fromPoint = try e.earliest(), limit = min(max(e.limit ?? 20, 1), 100)
                let l = SeriesList(items: Array(all.dropFirst(fromPoint).prefix(limit)), next: fromPoint + limit < all.count ? "o\(fromPoint + limit)" : nil, total: all.count)
                return try result(l, ToolTexts.series(l))
            },

            Tool(W.seriesEpisodes) { a, _ in
                let e = try readInto(a, W.SeriesEpisodesInput.self)
                guard var f = await k.seriesEpisodes(e.seriesId) else { throw ToolError("Series \(e.seriesId) does not exist (IDs from list_series).") }
                if let st = e.season { f = f.filter { $0.series?.season == st } }
                let fromPoint = try e.earliest(), limit = min(max(e.limit ?? 20, 1), 100)
                let l = SearchResult(items: Array(f.dropFirst(fromPoint).prefix(limit)), next: fromPoint + limit < f.count ? "o\(fromPoint + limit)" : nil, total: f.count)
                return try result(l, ToolTexts.episodes(l))
            },

            Tool(W.getOffset) { a, _ in
                let e = try readInto(a, W.OffsetReadInput.self)
                guard let v = await k.offset(e.fileId) else { throw ToolError("Variant \(e.fileId) does not exist (IDs from check_title).") }
                return try result(v, ToolTexts.offset(v))
            },

            Tool(W.offsetSet) { a, _ in
                let e = try readInto(a, W.OffsetSetInput.self)
                try ToolTexts.checkOffset(e)
                guard let v = await k.setOffset(e.fileId, OffsetMessage(audioMs: e.audioMs, subtitleMs: e.subtitleMs), device: nil) else {
                    throw ToolError("Variant \(e.fileId) does not exist (IDs from check_title).")
                }
                return try result(v, "Set: " + ToolTexts.offset(v))
            },

            Tool(W.duplicatesDecide) { a, _ in
                let e = try readInto(a, W.DuplicatesInput.self)
                let r = try await k.decideSame(DuplicatesDecision(title: e.titleIds, decision: e.decision))
                return try result(r, ToolTexts.same(r))
            },

            // Watchlist of the default profile (pro-1): MCP and REST with the fixed token share it as long as it selects no other profile
            Tool(W.watchlistRead) { a, _ in
                let e = try readInto(a, W.WatchlistReadInput.self)
                let all = await k.listItems(Lists.watchlist, account: ProfileInventory.demo.standard.id, language: try Catalog.language(e.language))
                let limit = min(max(e.limit ?? 20, 1), 100), fromPoint = try e.earliest()
                let l = Listing(Array(all.dropFirst(fromPoint).prefix(limit)), next: fromPoint + limit < all.count ? "o\(fromPoint + limit)" : nil)
                return try result(l, ToolTexts.watchlist(l))
            },

            Tool(W.watchlistSet) { a, _ in
                let e = try readInto(a, W.WatchlistSetInput.self)
                var r = W.WatchlistSetOutput(titleId: e.titleId, watchlisted: e.watchlisted)
                if e.watchlisted {
                    guard case let .saved(x, _) = await k.listAdd(Lists.watchlist, account: ProfileInventory.demo.standard.id, title: e.titleId) else {
                        throw ToolError("Title \(e.titleId) does not exist (IDs from search_titles).")
                    }
                    r.addedAt = x.addedAt
                } else {
                    await k.listRemove(Lists.watchlist, account: ProfileInventory.demo.standard.id, title: e.titleId)
                }
                return try result(r, ToolTexts.watchlist(r))
            },
            // The demo profiles of the REST part; the MCP part uses the default profile
            Tool(W.profileList) { _, _ in
                let p = ProfileInventory.demo
                let r = W.ProfileListOutput(items: p.profiles, active: p.standard.id)
                return try result(r, ToolTexts.profiles(r))
            },
        ]
    }
}

extension Tools {
    static let metadataSchema: JSONValue = ["type": "object", "description": "Metadata as in openapi.yaml (schema Metadata): description, genres, runtime, director, cast, fsk, sources ..."]
}


/// Resources of the example catalog.
public struct CatalogResources: ResourcesSource {
    let k: Catalog
    public init(_ k: Catalog) { self.k = k }

    public func resources() async -> [Resource] {
        var r = [
            Resource(uri: "cinevia://catalog", name: "catalog", title: "Catalog", description: "All titles in short form with status and availability"),
            Resource(uri: "cinevia://review_list", name: "review_list", title: "Review list", description: "Titles with status open or suggestion"),
            Resource(uri: "cinevia://devices", name: "devices", title: "Devices", description: "Paired devices, reachability, playback state"),
            Resource(uri: "cinevia://sources", name: "sources", title: "Sources", description: "Storage locations with reachability and bandwidth"),
            Resource(uri: "cinevia://jobs", name: "jobs", title: "Jobs", description: "Scans, imports, conversions"),
        ]
        for (id, path) in await k.sidecarFiles {
            let name = path.split(separator: "/").last.map(String.init) ?? path
            r.append(Resource(uri: "cinevia://files/\(id)/sidecar", name: "sidecar-\(id)", title: name + WireProtocol.sidecarSuffix,
                               description: "Portable match that sits next to the file (all titles of the file)"))
        }
        return r
    }

    public func templates() async -> [ResourcesTemplate] {
        [
            ResourcesTemplate(uriTemplate: "cinevia://titles/{title_id}", name: "title", title: "Title", description: "Title with identity, evidence, variants"),
            ResourcesTemplate(uriTemplate: "cinevia://files/{file_id}/sidecar", name: "sidecar", title: "Sidecar per file",
                              description: "Content of <file>.cinevia.json: the file that holds the variant, with all titles in it"),
        ]
    }

    public func readInto(uri: String) async throws -> [ResourcesContent] {
        let value: JSONValue?
        switch uri {
        case "cinevia://catalog": value = try JSONValue.off(await k.catalog())
        case "cinevia://review_list": value = try JSONValue.off(await k.open(.init(limit: 500)))
        case "cinevia://devices": value = try JSONValue.off(await k.devicesList())
        case "cinevia://sources": value = try JSONValue.off(await k.sourcesList())
        case "cinevia://jobs": value = try JSONValue.off(await k.jobList())
        default:
            let parts = uri.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            // cinevia: "" titles|files id [sidecar]
            switch (parts.count, parts.count > 2 ? parts[2] : "") {
            case (4, "titles") where uri.hasPrefix("cinevia://"): value = try await k.title(parts[3]).map(JSONValue.off)
            case (5, "files") where uri.hasPrefix("cinevia://") && parts[4] == "sidecar":
                value = try await k.sidecar(file: parts[3]).map(JSONValue.off)
            default: throw RPCError.resourceMissing(uri)
            }
        }
        guard let value else { throw RPCError.resourceMissing(uri) }
        return [ResourcesContent(uri: uri, text: value.jsonText(pretty: true))]
    }
}

public enum ExampleServer {
    /// Version of the example server, equal to the repo's (`Sources/cinevia-server/Version.swift`);
    /// appears in `GET /server`, `/health`, `/metrics` and in the MCP `serverInfo`.
    public static let version = "2.0.1"
    /// `GET /update`, MCP `check_update`: no channel, nothing available.
    public static var update: Update { Update(version: version, channel: nil, state: .none, method: .manual) }

    public static let instructions = """
        Library: catalog of all movies and series episodes across all sources. Matches are never guessed silently: \
        every title has the status confirmed, suggestion or open and visible evidence. Curation flow: search_titles -> \
        check_title -> set_match (yields suggestion) -> review evidence -> confirm_match. Confirm only \
        if the user wants it or all evidence matches. Playback: start_playback with the device name (resource \
        cinevia://devices), then control_playback. The server never transcodes; if no variant fits, offer create_job \
        with kind conversion; if negotiation suggests request_smoothing, create_job with kind smooth.
        """

    /// Builds server and transport around a catalog and connects changes to resource notifications.
    public static func build(catalog: Catalog, token: String? = nil, allowedOrigins: [String]? = nil,
                            proto: @escaping @Sendable (String) -> Void = { _ in }) async -> StreamableHTTPTransport {
        let server = MCPServer(
            info: ServerInfo(name: "cinevia", title: "Cinevia (example catalog)", version: version),
            instructions: instructions, tools: Tools.all(catalog), resources: CatalogResources(catalog), proto: proto)
        await catalog.observe { uris in
            for u in uris { server.resourceChanged(u) }
        }
        return StreamableHTTPTransport(server: server, token: token, allowedOrigins: allowedOrigins)
    }
}
