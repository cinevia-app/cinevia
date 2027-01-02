/// Inputs (`arguments`) and outputs (`structuredContent`) of the MCP tools from protocol/mcp.md,
/// plus the contents of the resources. Outputs use the REST types where they exist.
public enum ToolData {
    /// Names of the tools (product-neutral).
    public enum Name {
        public static let titleSearch = "search_titles"
        public static let titleCheck = "check_title"
        public static let matchSet = "set_match"
        public static let matchConfirm = "confirm_match"
        public static let sourceScan = "scan_source"
        public static let playbackStart = "start_playback"
        public static let playbackControl = "control_playback"
        public static let openMatches = "open_matches"
        public static let jobCreate = "create_job"
        /// Batch for episode DVDs (`POST /jobs/batch`).
        public static let jobsCreate = "create_jobs"
        public static let checkReportRead = "get_check_reports"
        public static let genresList = "list_genres"
        public static let seriesList = "list_series"
        public static let seriesEpisodes = "list_episodes"
        public static let getOffset = "get_offset"
        public static let offsetSet = "set_offset"
        public static let duplicatesDecide = "decide_duplicates"
        public static let watchlistRead = "get_watchlist"
        public static let watchlistSet = "set_watchlist"
        public static let profileList = "list_profiles"
        /// Enqueue all DVD titles with `conversion: possible` (`POST /jobs/enqueue`).
        public static let enqueueDVDs = "enqueue_dvds"
        /// `GET/PATCH /settings` (server session 19).
        public static let settingsRead = "get_settings"
        public static let settingsSet = "set_settings"
        /// Clean up orphaned sidecars of a source (`POST /sources/{id}/cleanup`, server session 20).
        public static let sourceCleanUp = "clean_up_source"
        /// Converter queue (`GET /jobs/overview`), canceling and retrying a
        /// job (`DELETE /jobs/{id}`, `POST /jobs/{id}/retry`); server session 25.
        public static let jobsOverview = "jobs_overview"
        public static let jobCancel = "cancel_job"
        public static let jobRetry = "retry_job"
        /// Files of a source as they are on the storage medium (`GET /sources/{id}/content`, server session 26).
        public static let sourceContent = "list_source_content"
        /// Findings of a source: orphaned sidecars with candidate and suggestion (`GET /sources/{id}/findings`, server session 34).
        public static let getSourceFindings = "get_source_findings"
        /// Self-update (`GET /update`, `POST /update/check`, `/install`; server session 32).
        public static let checkForUpdate = "check_update"
        public static let installUpdate = "install_update"
        /// Approval of stills (`GET /stills`, `POST /stills/{id}/approve`, `/discard`; server session 73).
        public static let stillsOpen = "open_stills"
        public static let stillApprove = "approve_still"
        public static let stillDiscard = "discard_still"

        /// Help for operation (task 77): only on the real server, not in the example catalog (not in `all`).
        public static let diagnosis = "diagnose"
        public static let reportCreate = "create_report"
        /// Pending pairings with code (`GET /pairing`, option A, owner approval Nov 26, server session 86); off by default on the server.
        public static let pairingsWaiting = "pending_pairings"
        /// Starting point (task 87): version, setup, sources, title count, pending pairings, open hints; permission read.
        public static let state = "status"
        /// Help texts, paired devices and jobs as tools: many clients show the model tools only, not resources.
        public static let help = "help"
        public static let devicesList = "list_devices"
        public static let jobsList = "list_jobs"
        /// Everyday questions: started titles, recent log lines, changes the user confirms in the browser.
        public static let continueWatching = "continue_watching"
        public static let logRead = "read_log"
        public static let prepareAction = "prepare_action"
        /// Performance check: state of the machine, stored checks and stalls (`GET /performance/machine`, `/reports`).
        public static let performanceRead = "read_performance"
        public static let onlyServer = [diagnosis, reportCreate, pairingsWaiting, state, help, devicesList, jobsList, continueWatching, logRead, prepareAction, performanceRead]

        public static let all = [titleSearch, titleCheck, matchSet, matchConfirm, sourceScan,
                                  playbackStart, playbackControl, openMatches, jobCreate,
                                  jobsCreate, checkReportRead, genresList, seriesList, seriesEpisodes, getOffset,
                                  offsetSet, duplicatesDecide, watchlistRead, watchlistSet, profileList, enqueueDVDs,
                                  settingsRead, settingsSet, sourceCleanUp, jobsOverview, jobCancel,
                                  jobRetry, sourceContent, getSourceFindings, checkForUpdate, installUpdate,
                                  stillsOpen, stillApprove, stillDiscard]
    }

    /// `check_update`: without `now` the current state, with `now: true` read the release list first.
    public struct UpdateCheckInput: Codable, Sendable, Equatable {
        public var now: Bool?
        public init(now: Bool? = nil) { self.now = now }
        enum CodingKeys: String, CodingKey, CaseIterable { case now }
    }

    // MARK: search_titles

    /// Like `GET /titles` (filters `genre`, `year_from`, `year_to`, `fsk`, `sort`, `language`).
    public struct TitleSearchInput: Codable, Sendable, Equatable, Paged {
        public var search: String?
        public var status: [MatchStatus]?
        public var kind: TitleKind?
        /// Q-ID or name from `list_genres`.
        public var genre: String?
        public var yearFrom: Int?
        public var yearTo: Int?
        /// Only titles with a known FSK rating up to and including.
        public var fsk: Int?
        /// `name`, `year`, `added`, `runtime`; omitted: by relevance with search, otherwise by name.
        public var sort: String?
        public var descending: Bool?
        /// `de` or `en` for genre names.
        public var language: String?
        /// 1...100, default 20.
        public var limit: Int?
        /// Deprecated since 1.0.0-rc.1 (removed with 1.0.0): index of the first hit. New: `after`.
        public var fromPoint: Int?
        /// Cursor `next` of the previous page (like `after` in `GET /titles`).
        public var after: String?
        /// Only DVD titles in this conversion state (`possible`, `waiting`, `running`, `done`).
        public var conversion: [ConversionStatus]?
        /// `true`: only playable titles, `false`: only the others (with `available_reason`), like `GET /titles?available=`.
        public var available: Bool?
        /// Only titles with a variant in one of these formats (`uhd`, `bluray`, `hddvd`, `dvd`), like `GET /titles?format=`.
        public var format: [String]?
        /// `true`: only titles with an HDR variant, `false`: only those without, like `GET /titles?hdr=`.
        public var hdr: Bool?
        /// `true`: only titles with a damaged file (read the disc again), like `GET /titles?damaged=`.
        public var damaged: Bool?
        /// Only titles with an audio track in this language (any form: de, ger, deu).
        public var audioLanguage: String?
        /// Only titles whose audio tracks have known languages, but not this one.
        public var withoutAudioLanguage: String?

        public init(search: String? = nil, status: [MatchStatus]? = nil, kind: TitleKind? = nil, genre: String? = nil,
                    yearFrom: Int? = nil, yearTo: Int? = nil, fsk: Int? = nil, sort: String? = nil, descending: Bool? = nil,
                    language: String? = nil, limit: Int? = nil, fromPoint: Int? = nil, conversion: [ConversionStatus]? = nil,
                    after: String? = nil, available: Bool? = nil) {
            self.conversion = conversion
            self.after = after
            self.available = available
            self.search = search
            self.status = status
            self.kind = kind
            self.genre = genre
            self.yearFrom = yearFrom
            self.yearTo = yearTo
            self.fsk = fsk
            self.sort = sort
            self.descending = descending
            self.language = language
            self.limit = limit
            self.fromPoint = fromPoint
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case search, status, kind, genre, yearFrom = "year_from", yearTo = "year_to", fsk, sort, descending, language, limit, fromPoint = "from", after, conversion, available, format, hdr, damaged
            case audioLanguage = "audio_language", withoutAudioLanguage = "without_audio_language"
        }
    }

    /// Like `GET /titles`.
    public typealias TitleSearchOutput = SearchResult

    // MARK: check_title

    public struct TitleCheckInput: Codable, Sendable, Equatable {
        public var titleId: String
        /// `de` or `en` for the metadata texts (default de).
        public var language: String?

        public init(titleId: String, language: String? = nil) {
            self.titleId = titleId
            self.language = language
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", language }
    }

    public struct Rating: Codable, Sendable, Equatable {
        public var status: MatchStatus
        public var matchingEvidenceItems: Int?
        public var mismatchedEvidence: Int?
        public var evidenceItemsWithoutComparison: Int?
        /// What to do, for humans and models.
        public var hints: [String]

        public init(status: MatchStatus, matchingEvidenceItems: Int? = nil, mismatchedEvidence: Int? = nil,
                    evidenceItemsWithoutComparison: Int? = nil, hints: [String]) {
            self.status = status
            self.matchingEvidenceItems = matchingEvidenceItems
            self.mismatchedEvidence = mismatchedEvidence
            self.evidenceItemsWithoutComparison = evidenceItemsWithoutComparison
            self.hints = hints
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case status, matchingEvidenceItems = "matching_evidence_items", mismatchedEvidence = "mismatched_evidence"
            case evidenceItemsWithoutComparison = "evidence_items_without_comparison", hints
        }
    }

    public struct TitleCheckOutput: Codable, Sendable, Equatable {
        public var title: Title
        public var progress: PlaybackProgress?
        public var rating: Rating

        public init(title: Title, progress: PlaybackProgress? = nil, rating: Rating) {
            self.title = title
            self.progress = progress
            self.rating = rating
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case title, progress, rating }
    }

    // MARK: set_match, confirm_match

    public struct MatchSetInput: Codable, Sendable, Equatable {
        public var titleId: String
        public var tmdbId: Int?
        public var wikidataId: String?
        public var title: String?
        public var originalTitle: String?
        public var year: Int?
        /// Only for series episodes.
        public var series: SeriesReference?
        /// Needed when the title is confirmed and locked.
        public var unlock: Bool?
        /// Justification, appears as evidence.
        public var note: String?

        public init(titleId: String, tmdbId: Int? = nil, wikidataId: String? = nil, title: String? = nil,
                    originalTitle: String? = nil, year: Int? = nil, series: SeriesReference? = nil, unlock: Bool? = nil,
                    note: String? = nil) {
            self.titleId = titleId
            self.tmdbId = tmdbId
            self.wikidataId = wikidataId
            self.title = title
            self.originalTitle = originalTitle
            self.year = year
            self.series = series
            self.unlock = unlock
            self.note = note
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titleId = "title_id", tmdbId = "tmdb_id", wikidataId = "wikidata_id", title, originalTitle = "original_title", year, series
            case unlock, note
        }
    }

    public struct MatchConfirmInput: Codable, Sendable, Equatable {
        public var titleId: String
        /// Default `true`.
        public var lock: Bool?
        /// Confirm even when evidence does not match (only after asking the user).
        public var despiteConflict: Bool?

        public init(titleId: String, lock: Bool? = nil, despiteConflict: Bool? = nil) {
            self.titleId = titleId
            self.lock = lock
            self.despiteConflict = despiteConflict
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", lock, despiteConflict = "despite_conflict" }
    }

    /// Output of `set_match` and `confirm_match`.
    public struct MatchOutput: Codable, Sendable, Equatable {
        public var titleId: String
        public var identity: Identity
        public var hint: String?

        public init(titleId: String, identity: Identity, hint: String? = nil) {
            self.titleId = titleId
            self.identity = identity
            self.hint = hint
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", identity, hint }
    }

    // MARK: scan_source, create_job

    public struct SourceScanInput: Codable, Sendable, Equatable {
        public var sourceId: String
        public var path: String?
        public var checksums: Bool?

        public init(sourceId: String, path: String? = nil, checksums: Bool? = nil) {
            self.sourceId = sourceId
            self.path = path
            self.checksums = checksums
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case sourceId = "source_id", path, checksums }
    }

    /// `list_source_content`: like `GET /sources/{id}/content` (filters `path`, `media_kind`, `sidecar`; pages with `after`).
    public struct SourceContentInput: Codable, Sendable, Equatable {
        public var sourceId: String
        public var path: String?
        public var mediaKind: [MediaKind]?
        public var sidecar: String?
        public var limit: Int?
        public var after: String?

        public init(sourceId: String, path: String? = nil, mediaKind: [MediaKind]? = nil, sidecar: String? = nil,
                    limit: Int? = nil, after: String? = nil) {
            self.sourceId = sourceId
            self.path = path
            self.mediaKind = mediaKind
            self.sidecar = sidecar
            self.limit = limit
            self.after = after
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case sourceId = "source_id", path, mediaKind = "media_kind", sidecar, limit, after }
    }

    public struct JobCreateInput: Codable, Sendable, Equatable {
        public var kind: JobKind
        public var titleId: String?
        public var fileId: String?
        public var target: ConversionTarget?
        public var parameter: [String: JSONValue]?

        public init(kind: JobKind, titleId: String? = nil, fileId: String? = nil, target: ConversionTarget? = nil,
                    parameter: [String: JSONValue]? = nil) {
            self.kind = kind
            self.titleId = titleId
            self.fileId = fileId
            self.target = target
            self.parameter = parameter
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case kind, titleId = "title_id", fileId = "file_id", target, parameter }
    }

    /// Output of `scan_source` and `create_job`.
    public struct JobOutput: Codable, Sendable, Equatable {
        public var job: Job

        public init(job: Job) { self.job = job }

        enum CodingKeys: String, CodingKey, CaseIterable { case job }
    }

    /// `cancel_job`, `retry_job`.
    public struct JobIdInput: Codable, Sendable, Equatable {
        public var jobId: String
        public init(jobId: String) { self.jobId = jobId }
        enum CodingKeys: String, CodingKey, CaseIterable { case jobId = "job_id" }
    }

    /// `retry_job`: the new job or the identical one already open (`new: false`).
    public struct JobRetryOutput: Codable, Sendable, Equatable {
        public var job: Job
        public var new: Bool
        public init(job: Job, new: Bool) {
            self.job = job
            self.new = new
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case job, new }
    }

    // MARK: start_playback, control_playback

    public struct PlaybackStartInput: Codable, Sendable, Equatable {
        public var titleId: String
        /// Device ID or name, e.g. "Living Room".
        public var device: String
        /// Seconds; missing = saved position, 0 = from the start.
        public var position: Double?
        public var fileId: String?
        public var audioLanguage: String?
        public var subtitleLanguage: String?

        public init(titleId: String, device: String, position: Double? = nil, fileId: String? = nil,
                    audioLanguage: String? = nil, subtitleLanguage: String? = nil) {
            self.titleId = titleId
            self.device = device
            self.position = position
            self.fileId = fileId
            self.audioLanguage = audioLanguage
            self.subtitleLanguage = subtitleLanguage
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titleId = "title_id", device, position, fileId = "file_id", audioLanguage = "audio_language"
            case subtitleLanguage = "subtitle_language"
        }
    }

    public struct PlaybackStartOutput: Codable, Sendable, Equatable {
        public var commandId: String
        public var deviceId: String
        /// Title in plain text.
        public var title: String?
        public var offer: Offer
        public var state: PlaybackState

        public init(commandId: String, deviceId: String, title: String? = nil, offer: Offer, state: PlaybackState) {
            self.commandId = commandId
            self.deviceId = deviceId
            self.title = title
            self.offer = offer
            self.state = state
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case commandId = "command_id", deviceId = "device_id", title, offer, state }
    }

    public struct PlaybackControlInput: Codable, Sendable, Equatable {
        public var device: String
        public var command: DeviceCommand
        public var position: Double?
        public var seconds: Double?
        public var chapters: Int?
        /// For `subtitles` without a track: off.
        public var track: Int?
        public var value: Double?

        public init(device: String, command: DeviceCommand, position: Double? = nil, seconds: Double? = nil, chapters: Int? = nil,
                    track: Int? = nil, value: Double? = nil) {
            self.device = device
            self.command = command
            self.position = position
            self.seconds = seconds
            self.chapters = chapters
            self.track = track
            self.value = value
        }

        /// The command without the device, as in `POST /devices/{id}/commands`.
        public var controlCommand: ControlCommand {
            ControlCommand(command: command, position: position, seconds: seconds, chapters: chapters, track: track, value: value)
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case device, command, position, seconds, chapters, track, value }
    }

    public struct PlaybackControlOutput: Codable, Sendable, Equatable {
        public var commandId: String
        public var deviceId: String
        public var state: PlaybackState

        public init(commandId: String, deviceId: String, state: PlaybackState) {
            self.commandId = commandId
            self.deviceId = deviceId
            self.state = state
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case commandId = "command_id", deviceId = "device_id", state }
    }

    // MARK: list_jobs

    public struct JobsListInput: Codable, Sendable, Equatable {
        /// Default: all.
        public var status: [JobStatus]?
        public var kind: JobKind?
        /// 1...100, default 20.
        public var limit: Int?
        /// `next` of the previous page.
        public var after: String?

        public init(status: [JobStatus]? = nil, kind: JobKind? = nil, limit: Int? = nil, after: String? = nil) {
            self.status = status
            self.kind = kind
            self.limit = limit
            self.after = after
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case status, kind, limit, after }
    }

    // MARK: open_matches

    public struct OpenMatchesInput: Codable, Sendable, Equatable {
        /// Default `[open, suggestion]`.
        public var status: [MatchStatus]?
        /// 1...200, default 50.
        public var limit: Int?

        public init(status: [MatchStatus]? = nil, limit: Int? = nil) {
            self.status = status
            self.limit = limit
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case status, limit }
    }

    /// Like `GET /review`.
    public typealias OpenMatchesOutput = ReviewList

    // MARK: get_check_reports

    public struct CheckReportReadInput: Codable, Sendable, Equatable {
        public var titleId: String
        /// Only reports from this device model.
        public var model: String?
        /// Only reports for this variant.
        public var fileId: String?

        public init(titleId: String, model: String? = nil, fileId: String? = nil) {
            self.titleId = titleId
            self.model = model
            self.fileId = fileId
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", model, fileId = "file_id" }
    }

    /// Reports like `GET /titles/{id}/check-reports`, plus the title's `last_check`.
    public struct CheckReportReadOutput: Codable, Sendable, Equatable {
        public var titleId: String
        /// Newest first.
        public var reports: [CheckReport]
        public var lastCheck: CheckSummary?

        public init(titleId: String, reports: [CheckReport], lastCheck: CheckSummary? = nil) {
            self.titleId = titleId
            self.reports = reports
            self.lastCheck = lastCheck
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titleId = "title_id", reports, lastCheck = "last_check"
        }
    }

    // MARK: Resources

    /// `cinevia://catalog`: all titles in short form.
    public struct Catalog: Codable, Sendable, Equatable {
        public var snapshot: Timestamp
        public var title: [TitleSummary]

        public init(snapshot: Timestamp, title: [TitleSummary]) {
            self.snapshot = snapshot
            self.title = title
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case snapshot, title }
    }

    // `cinevia://review_list` is `ReviewList`, `cinevia://devices` `Listing<Device>`,
    // `cinevia://sources` `Listing<Source>`, `cinevia://jobs` `Listing<Job>`,
    // `cinevia://titles/{id}` `Title`, `cinevia://files/{id}/sidecar` `Sidecar`.

    // MARK: list_genres, list_series, list_episodes

    public struct GenresInput: Codable, Sendable, Equatable {
        public var language: String?
        public init(language: String? = nil) { self.language = language }
        enum CodingKeys: String, CodingKey, CaseIterable { case language }
    }

    /// Like `GET /genres`.
    public typealias GenresOutput = GenreList

    public struct SeriesInput: Codable, Sendable, Equatable, Paged {
        public var limit: Int?
        public var fromPoint: Int?
        public var after: String?
        public init(limit: Int? = nil, fromPoint: Int? = nil, after: String? = nil) {
            self.limit = limit
            self.fromPoint = fromPoint
            self.after = after
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case limit, fromPoint = "from", after }
    }

    /// Like `GET /series`.
    public typealias SeriesOutput = SeriesList

    public struct SeriesEpisodesInput: Codable, Sendable, Equatable, Paged {
        public var seriesId: String
        public var season: Int?
        public var limit: Int?
        public var fromPoint: Int?
        public var after: String?
        public init(seriesId: String, season: Int? = nil, limit: Int? = nil, fromPoint: Int? = nil, after: String? = nil) {
            self.seriesId = seriesId
            self.season = season
            self.limit = limit
            self.fromPoint = fromPoint
            self.after = after
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case seriesId = "series_id", season, limit, fromPoint = "from", after }
    }

    /// Like `GET /series/{id}/episodes`.
    public typealias SeriesEpisodesOutput = SearchResult

    // MARK: get_offset, set_offset

    public struct OffsetReadInput: Codable, Sendable, Equatable {
        public var fileId: String
        public init(fileId: String) { self.fileId = fileId }
        enum CodingKeys: String, CodingKey, CaseIterable { case fileId = "file_id" }
    }

    public struct OffsetSetInput: Codable, Sendable, Equatable {
        public var fileId: String
        public var audioMs: Int?
        public var subtitleMs: Int?
        public init(fileId: String, audioMs: Int? = nil, subtitleMs: Int? = nil) {
            self.fileId = fileId
            self.audioMs = audioMs
            self.subtitleMs = subtitleMs
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case fileId = "file_id", audioMs = "audio_ms", subtitleMs = "subtitle_ms" }
    }

    /// Like `GET`/`PUT /files/{id}/offset`.
    public typealias OffsetOutput = Offset

    // MARK: get_watchlist, set_watchlist

    public struct WatchlistReadInput: Codable, Sendable, Equatable, Paged {
        public var limit: Int?
        public var fromPoint: Int?
        public var after: String?
        public var language: String?
        public init(limit: Int? = nil, fromPoint: Int? = nil, language: String? = nil, after: String? = nil) {
            self.limit = limit
            self.fromPoint = fromPoint
            self.after = after
            self.language = language
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case limit, fromPoint = "from", after, language }
    }

    /// Like `GET /lists/watchlist`.
    public typealias WatchlistReadOutput = Listing<ListItem>

    public struct WatchlistSetInput: Codable, Sendable, Equatable {
        public var titleId: String
        public var watchlisted: Bool
        public init(titleId: String, watchlisted: Bool) {
            self.titleId = titleId
            self.watchlisted = watchlisted
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", watchlisted }
    }

    public struct WatchlistSetOutput: Codable, Sendable, Equatable {
        public var titleId: String
        public var watchlisted: Bool
        /// Only when watchlisted.
        public var addedAt: Timestamp?
        public init(titleId: String, watchlisted: Bool, addedAt: Timestamp? = nil) {
            self.titleId = titleId
            self.watchlisted = watchlisted
            self.addedAt = addedAt
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", watchlisted, addedAt = "added_at" }
    }

    // MARK: list_profiles

    /// No input.
    public struct ProfileListInput: Codable, Sendable, Equatable {
        public init() {}
    }

    /// Like `GET /profiles`, plus the active profile of the connection (`profile_id` from `GET /me`).
    public struct ProfileListOutput: Codable, Sendable, Equatable {
        public var items: [Profile]
        public var active: String
        public init(items: [Profile], active: String) {
            self.items = items
            self.active = active
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case items, active }
    }

    // MARK: decide_duplicates

    public struct DuplicatesInput: Codable, Sendable, Equatable {
        public var titleIds: [String]
        public var decision: DuplicatesDecision.Choice
        public init(titleIds: [String], decision: DuplicatesDecision.Choice) {
            self.titleIds = titleIds
            self.decision = decision
        }
        enum CodingKeys: String, CodingKey, CaseIterable { case titleIds = "title_ids", decision }
    }

    /// Like `POST /review/duplicates`.
    public typealias DuplicatesOutput = DuplicatesResult
}

/// List tools (`search_titles`, `list_series`, `list_episodes`, `get_watchlist`): continuation with
/// `after` (the cursor `next` of the previous page, as in REST). `from` (number) is deprecated since 1.0.0-rc.1
/// and is removed with 1.0.0 (openapi.yaml, versioning rule).
public protocol Paged {
    var fromPoint: Int? { get }
    var after: String? { get }
}

extension Paged {
    /// First item of the page: from `after` (`s<n>` or `o<n>`), otherwise from `from`, otherwise 0; nil for an invalid `after`.
    /// If both are present, `after` wins.
    public var start: Int? {
        if let after, !after.isEmpty {
            // Cursors are opaque; both servers build them as a letter and a number (`s20`, `o20`)
            guard let b = after.first, b.isLetter, let n = Int(after.dropFirst()), n >= 0 else { return nil }
            return n
        }
        return max(fromPoint ?? 0, 0)
    }
}
