/// Schemas and descriptions of the MCP tools that the server (`Sources/cinevia-server/MCP`) and the
/// example catalog (`CineviaMCP/Sources/ExampleCatalog`) offer identically. One source, so the two
/// cannot drift apart; protocol/mcp.md shows them (from the tool listing mode of `mcp-example-server`).
/// The older tools still keep their schemas per implementation (kept identical by tests).
extension ToolData {
    /// Name, text, schemas and kind of a tool; `Tool(_:action:)` in CineviaMCP turns it into one.
    public struct Description: Sendable {
        public var name: String
        public var title: String
        public var text: String
        public var input: JSONValue
        public var output: JSONValue
        public var readOnly: Bool
        public var idempotent: Bool
        /// Permission from protocol/mcp.md, section 2 (checked by the server).
        public var permission: Permission
    }

    public enum Schema {
        public static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
            ["type": "object", "properties": .object(properties), "required": .list(required.map { .text($0) }), "additionalProperties": false]
        }

        public static func output(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
            ["type": "object", "properties": .object(properties), "required": .list(required.map { .text($0) })]
        }

        public static let statusEnum: JSONValue = ["type": "string", "enum": ["confirmed", "suggestion", "open"]]
        public static let language: JSONValue = ["type": "string", "enum": ["de", "en"], "default": "de",
                                               "description": "Language of the texts (genres, description)"]
        /// Language of `status` and `help`.
        public static let answerLanguage: JSONValue = ["type": "string", "enum": ["de", "en"],
                                               "description": "Language of the answer: the one the user writes in. Default: Accept-Language of the client, otherwise en"]
        public static let deviceField: JSONValue = ["type": "string", "description": "Device ID or name, e.g. \"Living Room\" (list: list_devices or resource cinevia://devices)"]
        /// `PlaybackState` (openapi.yaml).
        public static let playbackState: JSONValue = [
            "type": "object",
            "properties": [
                "status": ["type": "string", "enum": ["empty", "loading", "playing", "paused", "finished", "error"]],
                "title_id": ["type": "string"], "file_id": ["type": "string"], "position": ["type": "number"],
                "duration": ["type": "number"], "audio_track": ["type": "integer"], "subtitle_track": ["type": "integer"],
                "message": ["type": "string"], "volume": ["type": "number"], "time": ["type": "string"],
            ],
            "required": ["status", "time"],
        ]
        public static let limit: JSONValue = ["type": "integer", "minimum": 1, "maximum": 100, "default": 20]
        /// Deprecated since 1.0.0-rc.1, removed with 1.0.0 (`after` wins if both are sent).
        public static let fromPoint: JSONValue = ["type": "integer", "minimum": 0, "default": 0, "deprecated": true,
                                          "description": "Deprecated, removed with protocol 1.0.0: index of the first item. New: after"]
        public static let after: JSONValue = ["type": "string", "description": "Next page: the value of next from the previous response (like after in REST)"]
        public static let fileID: JSONValue = ["type": "string", "description": "Variant ID from check_title (title.variants[].id), e.g. dat-3"]

        /// `ConversionStatus` (openapi.yaml): only for titles with a DVD variant.
        public static let conversionStatus: JSONValue = ["type": "string", "enum": ["possible", "waiting", "running", "done"],
                                                        "description": "DVD variant (MPEG-2): possible (nothing created yet), waiting/running (job convert_video), done (variant converted to H.264)"]

        /// `Job` (openapi.yaml), short form for tool output.
        public static let job: JSONValue = [
            "type": "object",
            "properties": [
                "id": ["type": "string"], "kind": ["type": "string"],
                "status": ["type": "string", "enum": ["waiting", "running", "done", "error", "canceled"]],
                "progress": ["type": "number"], "message": ["type": "string"], "title_id": ["type": "string"],
                "file_id": ["type": "string"], "source_id": ["type": "string"], "target": ["type": "object"],
                "parameter": ["type": "object"], "created_at": ["type": "string"], "editor": ["type": "string"],
                "result_file_id": ["type": "string"],
            ],
            "required": ["id", "kind", "status", "created_at"],
        ]

        /// `TitleSummary` (openapi.yaml), short form in lists.
        public static let titleSummary: JSONValue = [
            "type": "object",
            "properties": [
                "id": ["type": "string"], "kind": ["type": "string", "enum": ["movie", "episode", "extra"]],
                "title": ["type": "string"], "original_title": ["type": "string"], "year": ["type": "integer"],
                "status": statusEnum, "available": ["type": "boolean"], "runtime_expected": ["type": "number"],
                "available_reason": ["type": "string", "enum": ["disc_image_missing", "source_unreachable", "being_copied"],
                                     "description": "Only when available is false: disc_image_missing (file moved or deleted, sidecar still present), source_unreachable (mount gone), being_copied (file still growing)"],
                "tmdb_id": ["type": "integer"], "series": ["type": "object"], "poster": ["type": "string"],
                "formats": ["type": "array", "items": ["type": "string", "enum": ["uhd", "bluray", "hddvd", "dvd"]],
                            "description": "Formats of the reachable variants by resolution, best first"],
                "resolution": ["type": "string", "description": "Highest resolution: 2160p, 1080p, 720p, 576p, 480p"],
                "hdr": ["type": "array", "items": ["type": "string"], "description": "HDR types of the variants without sdr (hdr10, hdr10plus, hlg, dv5, dv7, dv8)"],
                "damaged": ["type": "boolean", "description": "true: a file has places the disc could not be read (File.integrity names them); missing otherwise"],
                "backdrop": ["type": "string", "description": "Landscape image (path), for landscape cards"],
                "logo": ["type": "string", "description": "Title logo (path, PNG with transparent background)"],
                "relevance": ["type": "number"],
                "match_reason": ["type": "string", "enum": .list(MatchReason.known.map { .text($0.rawValue) }),
                                  "description": "Only in searches: what the title was matched on; the list is ordered by it (title before title_start before title_words before title_partial before cast)"],
                "genres": ["type": "array", "items": ["type": "string"]],
                "runtime": ["type": "number", "description": "Seconds, from the metadata"],
                "watchlisted": ["type": "boolean", "description": "On the account's watchlist"],
                "conversion": conversionStatus,
            ],
            "required": ["id", "kind", "title", "status", "available"],
        ]

        public static let searchResult: JSONValue = output([
            "items": ["type": "array", "items": titleSummary], "total": ["type": "integer"],
            "next": ["type": "string"],
        ], required: ["items", "total"])

        /// Input of `search_titles` (filters like `GET /titles`).
        public static let titleSearchInput: JSONValue = object([
            "search": ["type": "string", "description": "Search text, e.g. \"divide\" or \"thrones 2011\"; also matches cast, director and description"],
            "status": ["type": "array", "items": statusEnum, "description": "Only titles with this match status"],
            "kind": ["type": "string", "enum": ["movie", "episode", "extra"]],
            "genre": ["type": "string", "description": "Genre family from list_genres (id or name, e.g. science-fiction or Comedy) or a genre within it (Q-ID, e.g. Q471839)"],
            "year_from": ["type": "integer"], "year_to": ["type": "integer"],
            "fsk": ["type": "integer", "enum": [0, 6, 12, 16, 18], "description": "Only titles with a known FSK rating up to and including"],
            "sort": ["type": "string", "enum": ["name", "year", "added", "runtime"], "description": "Omitted: by relevance with search, otherwise by name"],
            "descending": ["type": "boolean", "default": false],
            "language": language,
            "limit": limit,
            "from": fromPoint,
            "after": after,
            "conversion": ["type": "array", "items": conversionStatus,
                           "description": "Only DVD titles in this state; possible finds those for which create_job with convert_video is worthwhile"],
            "available": ["type": "boolean", "description": "true: only playable titles; false: only the others, with available_reason"],
            "format": ["type": "array", "items": ["type": "string", "enum": ["uhd", "bluray", "hddvd", "dvd"]],
                       "description": "Only titles with a variant in one of these formats (by resolution: uhd 4K, bluray HD, hddvd HD DVD, dvd SD)"],
            "hdr": ["type": "boolean", "description": "true: only titles with an HDR variant; false: only those without"],
            "damaged": ["type": "boolean", "description": "true: only titles with a file that has places the disc could not be read (read the disc again); false: only the others"],
            "audio_language": ["type": "string", "description": "Only titles with an audio track in this language, e.g. de, ger or eng"],
            "without_audio_language": ["type": "string", "description": "Only titles without an audio track in this language, e.g. de for films that have no German sound (titles with unknown languages are left out)"],
        ])

        /// `duplicates` of the review list: possibly the same movie (for decide_duplicates).
        public static let duplicates: JSONValue = ["type": "array", "items": output([
            "title": ["type": "array", "items": titleSummary], "tmdb_id": ["type": "integer"], "wikidata_id": ["type": "string"],
            "reason": ["type": "string"], "reason_code": ["type": "string"], "reason_values": ["type": "object"],
        ], required: ["title", "reason"])]

        public static let genre: JSONValue = output([
            "id": ["type": "string"], "name": ["type": "string"], "count": ["type": "integer"],
            "genres": ["type": "array", "items": output(["id": ["type": "string"], "name": ["type": "string"], "count": ["type": "integer"]],
                                                       required: ["id", "name", "count"])],
        ], required: ["id", "name", "count"])
        public static let series: JSONValue = output([
            "id": ["type": "string"], "title": ["type": "string"], "tmdb_id": ["type": "integer"], "wikidata_id": ["type": "string"],
            "seasons": ["type": "array", "items": output(["number": ["type": "integer"], "episodes": ["type": "integer"]], required: ["number", "episodes"])],
            "episodes": ["type": "integer"], "watched": ["type": "integer"], "first_episode": titleSummary,
            "next_episode": titleSummary, "poster": ["type": "string"], "backdrop": ["type": "string"], "logo": ["type": "string"], "available": ["type": "boolean"],
        ], required: ["id", "title", "seasons", "episodes"])
        public static let offset: JSONValue = output([
            "file_id": ["type": "string"], "audio_ms": ["type": "integer"], "subtitle_ms": ["type": "integer"],
            "changed_at": ["type": "string"], "device_id": ["type": "string"],
        ], required: ["file_id", "audio_ms", "subtitle_ms"])
    }

    public static let genresList = Description(
        name: Name.genresList, title: "List genres",
        text: "Genre families in the catalog (drama, science fiction, crime ..., from the genres in the metadata, Wikidata P136) with the number of their titles, most frequent first, other last; per family the Wikidata genres it contains. The id or name of a family or the Q-ID of a genre works for search_titles with genre. Empty as long as no metadata has been fetched.",
        input: Schema.object(["language": Schema.language]),
        output: Schema.output(["items": ["type": "array", "items": Schema.genre], "language": ["type": "string"]], required: ["items", "language"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let seriesList = Description(
        name: Name.seriesList, title: "List series",
        text: "Series from the episodes in the catalog, with seasons, number of episodes, watched episodes and the next episode to continue watching.",
        input: Schema.object(["limit": Schema.limit, "from": Schema.fromPoint, "after": Schema.after]),
        output: Schema.output(["items": ["type": "array", "items": Schema.series], "total": ["type": "integer"], "next": ["type": "string"]],
                                required: ["items"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let seriesEpisodes = Description(
        name: Name.seriesEpisodes, title: "Episodes of a series",
        text: "Episodes of a series in order (season, episode), optionally only one season. The IDs work for check_title and start_playback.",
        input: Schema.object([
            "series_id": ["type": "string", "description": "Series ID from list_series, e.g. ser-1399"],
            "season": ["type": "integer", "minimum": 0], "limit": Schema.limit, "from": Schema.fromPoint, "after": Schema.after,
        ], required: ["series_id"]),
        output: Schema.searchResult,
        readOnly: true, idempotent: true, permission: .read)

    public static let getOffset = Description(
        name: Name.getOffset, title: "Get offset",
        text: "Audio and subtitle offset of a variant in milliseconds (positive: later). Never set: both 0.",
        input: Schema.object(["file_id": Schema.fileID], required: ["file_id"]),
        output: Schema.offset,
        readOnly: true, idempotent: true, permission: .read)

    public static let offsetSet = Description(
        name: Name.offsetSet, title: "Set offset",
        text: "Sets the audio and/or subtitle offset of a variant (milliseconds, -5000 to 5000, positive: later). Applies to all devices; values not given stay unchanged.",
        input: Schema.object([
            "file_id": Schema.fileID,
            "audio_ms": ["type": "integer", "minimum": -5000, "maximum": 5000],
            "subtitle_ms": ["type": "integer", "minimum": -5000, "maximum": 5000],
        ], required: ["file_id"]),
        output: Schema.offset,
        readOnly: false, idempotent: true, permission: .play)

    public static let duplicatesDecide = Description(
        name: Name.duplicatesDecide, title: "Decide duplicate movies",
        text: "Decides on titles that may be the same movie (open_matches, duplicates): consolidate makes one title with all variants, separated marks them as different movies. Only after asking the user.",
        input: Schema.object([
            "title_ids": ["type": "array", "items": ["type": "string"], "minItems": 2, "description": "Title IDs of the group"],
            "decision": ["type": "string", "enum": ["consolidate", "separated"]],
        ], required: ["title_ids", "decision"]),
        output: Schema.output([
            "decision": ["type": "string", "enum": ["consolidate", "separated"]], "remains": ["type": "string"],
            "removed": ["type": "array", "items": ["type": "string"]],
        ], required: ["decision"]),
        readOnly: false, idempotent: false, permission: .maintain)

    public static let watchlistRead = Description(
        name: Name.watchlistRead, title: "Get watchlist",
        text: "Titles on the watchlist of the active profile (the profile of the device or token the model is connected with), most recently added first, with short form. Each profile has its own watchlist.",
        input: Schema.object(["limit": Schema.limit, "from": Schema.fromPoint, "after": Schema.after, "language": Schema.language]),
        output: Schema.output([
            "items": ["type": "array", "items": Schema.output([
                "title_id": ["type": "string"], "list": ["type": "string"], "added_at": ["type": "string"], "title": Schema.titleSummary,
            ], required: ["title_id", "list", "added_at"])],
            "next": ["type": "string"],
        ], required: ["items"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let watchlistSet = Description(
        name: Name.watchlistSet, title: "Set watchlist",
        text: "Puts a title on the watchlist of the active profile (watchlisted true) or takes it off (false). Idempotent.",
        input: Schema.object([
            "title_id": ["type": "string", "description": "Title ID from search_titles, e.g. tit-12"],
            "watchlisted": ["type": "boolean"],
        ], required: ["title_id", "watchlisted"]),
        output: Schema.output([
            "title_id": ["type": "string"], "watchlisted": ["type": "boolean"], "added_at": ["type": "string"],
        ], required: ["title_id", "watchlisted"]),
        readOnly: false, idempotent: true, permission: .play)

    public static let profileList = Description(
        name: Name.profileList, title: "List profiles",
        text: "Profiles of the server (name, color, symbol, age rating, whether a PIN is set) and the active profile of this connection. Watchlist, progress and offset apply per profile; titles above the age rating of the active profile are missing from the lists. Only the human can switch, in the app (PIN).",
        input: Schema.object([:]),
        output: Schema.output([
            "items": ["type": "array", "items": Schema.output([
                "id": ["type": "string"], "name": ["type": "string"], "color": ["type": "string"], "symbol": ["type": "string"],
                "fsk": ["type": "integer"], "show_without_fsk": ["type": "boolean"], "pin_set": ["type": "boolean"],
                "standard": ["type": "boolean"], "created_at": ["type": "string"], "changed_at": ["type": "string"],
            ], required: ["id", "name", "pin_set", "standard", "created_at"])],
            "active": ["type": "string", "description": "Profile ID of this connection"],
        ], required: ["items", "active"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let jobsCreate = Description(
        name: Name.jobsCreate, title: "Create jobs for several titles",
        text: "Like create_job, but one job per title of a list (title_ids) or per episode of a series (series_id: series.id of an episode from search_titles or id from GET /series, optionally only season), in play order. For DVD series: kind convert_video with series_id and season converts each episode (per DVD title) separately; episodes with conversion done or without a DVD variant are listed in rejected with a reason. Identical open jobs are not created twice. At most 500 titles.",
        input: Schema.object([
            "kind": ["type": "string", "enum": ["smooth", "convert_audio", "convert_video"]],
            "title_ids": ["type": "array", "items": ["type": "string", "description": "Title ID from search_titles, e.g. tit-12"], "maxItems": 500],
            "series_id": ["type": "string", "description": "id of the series (series.id of an episode), e.g. ser-1408; instead of title_ids"],
            "season": ["type": "integer", "minimum": 0, "description": "Only this season (with series_id)"],
            "target": ["type": "object", "description": "like create_job"],
            "parameter": ["type": "object", "description": "like create_job, the same for every title"],
        ], required: ["kind"]),
        output: Schema.output([
            "items": ["type": "array", "items": Schema.job], "new": ["type": "integer"],
            "rejected": ["type": "array", "items": Schema.output(["title_id": ["type": "string"], "reason": ["type": "string"],
                                                                     "reason_code": ["type": "string"], "reason_values": ["type": "object"]],
                                                                    required: ["title_id", "reason"])],
        ], required: ["items", "new", "rejected"]),
        readOnly: false, idempotent: true, permission: .maintain)

    public static let enqueueDVDs = Description(
        name: Name.enqueueDVDs, title: "Enqueue all DVDs for conversion",
        text: "Creates convert_video for all DVD titles with conversion possible (like POST /jobs/enqueue): movies first (started ones, then by year, newer first), then series season by season in play order; at most cap titles per call (default 100, at most 500), a season is never split. With probe true it only counts and shows the order. The converter picks up the jobs only in the night window (night_window in the response). remaining says how many DVD titles are still left afterwards (next call). With thumbnails true it also creates a thumbnail job for each DVD title without a poster (one frame at 10 % of the runtime as poster fallback; no cap and no night window, takes seconds).",
        input: Schema.object([
            "cap": ["type": "integer", "minimum": 1, "maximum": 500, "description": "At most this many titles (default 100)"],
            "probe": ["type": "boolean", "description": "Only count and show the order, create nothing"],
            "parameter": ["type": "object", "description": "like create_job for convert_video (crf, preset), the same for every title"],
            "thumbnails": ["type": "boolean", "description": "Also thumbnail for all DVD titles without a poster"],
        ], required: []),
        output: Schema.output([
            "probe": ["type": "boolean"], "possible": ["type": "integer"], "new": ["type": "integer"], "remaining": ["type": "integer"],
            "movies": ["type": "integer"], "episodes": ["type": "integer"], "duration": ["type": "number", "description": "Sum of the runtimes in seconds"],
            "title": ["type": "array", "items": Schema.output([
                "title_id": ["type": "string"], "title": ["type": "string"], "year": ["type": "integer"], "series_id": ["type": "string"],
                "season": ["type": "integer"], "episode": ["type": "integer"], "duration": ["type": "number"], "job_id": ["type": "string"],
                "space": ["type": "integer"],
            ], required: ["title_id", "title"])],
            "rejected": ["type": "array", "items": Schema.output(["title_id": ["type": "string"], "reason": ["type": "string"],
                                                                     "reason_code": ["type": "string"], "reason_values": ["type": "object"]],
                                                                    required: ["title_id", "reason"])],
            "skipped": ["type": "array", "description": "Why DVD images are not included (already_converted, skipped_disc_image_missing, skipped_same_file ...)",
                              "items": Schema.output(["title_id": ["type": "string"], "source_id": ["type": "string"], "path": ["type": "string"],
                                                       "episodes": ["type": "integer"], "reason": ["type": "string"], "reason_code": ["type": "string"],
                                                       "reason_values": ["type": "object"]], required: ["reason"])],
            "night_window": ["type": "string"], "night_window_open": ["type": "boolean"],
            "thumbnails": ["type": "integer", "description": "With thumbnails: newly created thumbnail jobs (with probe: possible ones)"],
            "message": ["type": "string"], "message_code": ["type": "string"], "message_values": ["type": "object"],
        ], required: ["probe", "possible", "new", "remaining", "movies", "episodes", "duration", "title", "rejected", "message"]),
        readOnly: false, idempotent: true, permission: .maintain)

    /// The shared new tools in the order of tools/list.
    static let settingsOutput = Schema.output([
        "conversion_night_window": ["type": "string", "description": "e.g. 23:00-06:30 (server local time); missing = any time"],
        "conversion_order": ["type": "string", "enum": ["continue_watching", "created"]],
        "conversion_concurrent": ["type": "integer", "description": "at most this many convert_video at the same time; missing = no limit"],
        "conversion_per_day": ["type": "integer", "description": "at most this many convert_video start per day (with night window: per night); missing = no limit"],
        "conversions_per_day": ["type": "integer", "deprecated": true, "description": "Deprecated, removed with protocol 1.0.0: old name of conversion_per_day"],
        "backup_daily": ["type": "string", "description": "HH:MM: back up the data folder daily at this time (backup_keep snapshots); missing = off"],
        "last_backup": ["type": "string", "description": "Time and folder of the last daily backup since startup"],
        "next_backup": ["type": "string", "description": "Start of the next daily backup (ISO 8601); missing when off"],
        "backup_restored": ["type": "object", "description": "Read-only: from which snapshot (snapshot, at, version; ISO 8601) the data folder was last restored; missing if never"],
        "backup_checked": ["type": "object", "description": "Read-only: dry run restoring the newest snapshot (snapshot, at, result ok or error, finding, finding_code); missing until one has run"],
        "ingest": ["type": "object", "description": "Read-only: ingest status (running_since, step files/tech/completion, tech_done, tech_total, throttle stream/load/stream_and_load, last, last_seconds, last_tech)"],
        "origin": ["type": "object", "description": "per field standard, configuration or api"],
        "night_window_open": ["type": "boolean"],
        "subtitle_automatic": ["type": "boolean", "description": "Recognize subtitles automatically at night: in the night window the server creates recognize_subtitles for image-based tracks on its own (watch history, watchlist, then everything); missing on older servers"],
        "still_approval": ["type": "boolean", "description": "Show stills from own files as backdrop only after approval (open_stills, approve_still); missing on older servers"],
        "companion_audio_automatic": ["type": "boolean", "description": "Companion audio queue: for each variant with only DTS/TrueHD in a language the server creates one E-AC-3 audio file after another (default off); missing on older servers"],
        "subtitle_per_day": ["type": "integer", "description": "at most this many self-created recognize_subtitles per night; missing = no limit"],
        "backup_folder": ["type": "string", "description": "Folder of the backups (configuration.json or API); missing on older servers"],
        "backup_keep": ["type": "integer", "description": "this many snapshots are kept (default 7); missing on older servers"],
        "tmdb_key_set": ["type": "boolean", "description": "whether an own TMDB key is set (posters and second runtime from TMDB); set only in the web client or with PATCH /settings, not via MCP; missing on older servers"],
    ], required: ["conversion_order", "origin"])

    public static let settingsRead = Description(
        name: Name.settingsRead, title: "Get converter settings",
        text: "When and how much the converter computes (like GET /settings): night window, queue order, how many convert_video at the same time and how many per day, plus the daily backup of the data folder; origin says per field whether the value comes from configuration.json, from the API or is the default. Requires the manage permission.",
        input: Schema.object([:]),
        output: settingsOutput,
        readOnly: true, idempotent: true, permission: .manage)

    public static let settingsSet = Description(
        name: Name.settingsSet, title: "Change settings",
        text: "Changes the converter settings immediately and permanently (like PATCH /settings): missing fields stay, null switches off (no night window, no limit); reset true discards all values set via the API (then configuration.json applies). Running conversions finish. The own TMDB key (posters) cannot be set here, because it would end up in the conversation: the user enters it in the browser, https://<host>.local:8443/web/, Settings. Only change when the user wants it. Requires the manage permission.",
        input: Schema.object([
            "conversion_night_window": ["type": ["string", "null"], "description": "HH:MM-HH:MM, e.g. 23:00-06:30; null = any time"],
            "conversion_order": ["type": "string", "enum": ["continue_watching", "created"]],
            "conversion_concurrent": ["type": ["integer", "null"], "minimum": 1, "maximum": 16, "description": "null = no limit"],
            "conversion_per_day": ["type": ["integer", "null"], "minimum": 1, "maximum": 1000, "description": "null = no limit"],
            "conversions_per_day": ["type": ["integer", "null"], "minimum": 1, "maximum": 1000, "deprecated": true,
                                    "description": "Deprecated, removed with protocol 1.0.0: old name of conversion_per_day"],
            "backup_daily": ["type": ["string", "null"], "description": "HH:MM (local time), e.g. 03:30; null = no daily backup"],
            "reset": ["type": "boolean", "description": "Discard values from the API, before the other fields"],
            "subtitle_automatic": ["type": "boolean", "description": "Recognize subtitles automatically at night on or off"],
            "still_approval": ["type": "boolean", "description": "Show stills only after approval on or off (default on); when off, the server shows them right away"],
            "companion_audio_automatic": ["type": "boolean", "description": "Companion audio queue on or off (default off); only switch on when the user explicitly asks (computes for days, needs 200 GB free)"],
            "subtitle_per_day": ["type": ["integer", "null"], "minimum": 1, "maximum": 1000, "description": "null = no limit per night"],
            "backup_folder": ["type": ["string", "null"], "description": "absolute path on a drive under /srv, /mnt, /media, /run/media or in the data folder; the server creates the last component and checks that it may write; null = folder from configuration.json"],
            "backup_keep": ["type": ["integer", "null"], "minimum": 3, "maximum": 90, "description": "this many snapshots are kept; null = number from configuration.json"],
        ], required: []),
        output: settingsOutput,
        readOnly: false, idempotent: true, permission: .manage)

    public static let sourceCleanUp = Description(
        name: Name.sourceCleanUp, title: "Clean up orphaned sidecars of a source",
        text: "Sidecars whose file was moved or deleted (like POST /sources/{id}/cleanup): moves them to the source's .orphaned folder (nothing is deleted) and removes their titles from the catalog. Titles with progress or a watchlist entry attached stay with their sidecar (remains). If the file comes back later, the server restores the sidecar from .orphaned. First show with probe true what would happen; without probe only when the user wants it. GET /sources/{id} (orphaned_sidecars) shows which sidecars are orphaned. With kept true it also gives up the files of folders that are empty or whose disk is not mounted (kept_folders of the source), including progress and watchlist: only when the user confirms that these films were really deleted and no disk is missing.",
        input: Schema.object([
            "source_id": ["type": "string", "description": "Source, e.g. qu-media (GET /sources)"],
            "probe": ["type": "boolean", "description": "Only count, move nothing"],
            "kept": ["type": "boolean", "description": "Also remove the titles of empty or not mounted folders (kept_folders); default false"],
        ], required: ["source_id"]),
        output: Schema.output([
            "probe": ["type": "boolean"], "source_id": ["type": "string"], "target": ["type": "string"],
            "moved": ["type": "array", "items": ["type": "string"], "description": "Paths of the missing files"],
            "title_removed": ["type": "array", "items": ["type": "string"]],
            "remains": ["type": "array", "items": Schema.output([
                "path": ["type": "string"], "title_ids": ["type": "array", "items": ["type": "string"]], "reason": ["type": "string"],
                "reason_code": ["type": "string"], "reason_values": ["type": "object"],
            ], required: ["path", "title_ids", "reason"])],
            "error": ["type": "array", "items": ["type": "string"]],
            "message": ["type": "string"], "message_code": ["type": "string"], "message_values": ["type": "object"],
        ], required: ["probe", "source_id", "target", "moved", "title_removed", "remains", "message"]),
        readOnly: false, idempotent: true, permission: .maintain)

    static let jobID: JSONValue = ["type": "string", "description": "Job, e.g. job-12 (resource cinevia://jobs)"]

    public static let jobsOverview = Description(
        name: Name.jobsOverview, title: "Converter queue",
        text: "How far along the converter's jobs are (like GET /jobs/overview): count per status, when the next convert_video starts (next_start) and why not right away (waiting_on: night_window, concurrent, daily_limit), since when one has been running (running_since) and when it will be done (next_done), remaining time and expected end of the queue (eta), used and free space, which converters report in (converter, with missing: [ffmpeg] if one lacks the tool) and how many variants have companion audio (companion_audio: with of affected, queue on/off, paused). For questions like 'how much longer will the Pi compute' or 'why is nothing being converted'. Individual jobs: resource cinevia://jobs.",
        input: Schema.object([:]),
        output: Schema.output([
            "count": ["type": "object", "description": "per status, all kinds"], "video": ["type": "object", "description": "only convert_video, per status"],
            "night_window": ["type": "string"], "night_window_open": ["type": "boolean"],
            "next_start": ["type": "string"], "running_since": ["type": "string"], "next_done": ["type": "string"],
            "waiting_on": ["type": "string", "enum": ["night_window", "concurrent", "daily_limit"]],
            "started_today": ["type": "integer"], "per_day": ["type": "integer"], "concurrent": ["type": "integer"],
            "movie_seconds": ["type": "number"], "speed": ["type": "number", "description": "Seconds of movie per second of compute time"],
            "measured": ["type": "integer"], "remaining_time": ["type": "number", "description": "Compute time of the queue in seconds"],
            "eta": ["type": "string"], "used": ["type": "integer"], "used_video": ["type": "integer"],
            "space_estimated": ["type": "integer"],
            "free": ["type": "array", "items": Schema.output(["source_id": ["type": "string"], "free": ["type": "integer"]], required: ["source_id", "free"])],
            "message": ["type": "string"], "message_code": ["type": "string"], "message_values": ["type": "object"],
            "converter": ["type": "array", "description": "Converters of the last 15 minutes; missing[] names missing tools (ffmpeg)",
                          "items": Schema.output(["name": ["type": "string"], "converter": ["type": "object"], "last": ["type": "string"],
                                                   "kinds": ["type": "array", "items": ["type": "string"]],
                                                   "missing": ["type": "array", "items": ["type": "string"]]], required: ["name", "last", "kinds"])],
            "companion_audio": Schema.output([
                "with": ["type": "integer", "description": "Variants with a valid audio file"],
                "affected": ["type": "integer", "description": "Variants that need companion audio (including with)"],
                "invalid": ["type": "integer"], "waiting": ["type": "integer"], "running": ["type": "integer"], "error": ["type": "integer"],
                "automatic": ["type": "boolean"],
                "paused": ["type": "string", "enum": ["off", "space", "playback"]],
            ], required: ["with", "affected", "invalid", "waiting", "running", "error", "automatic"]),
        ], required: ["count", "video", "started_today", "movie_seconds", "measured", "used", "used_video", "free", "message"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let jobCancel = Description(
        name: Name.jobCancel, title: "Cancel job",
        text: "Cancels a waiting or running job (like DELETE /jobs/{id}); a running converter stops at its next report, its intermediate state is discarded. Canceling a finished job is an error. Only at the user's request; retry afterwards with retry_job.",
        input: Schema.object(["job_id": jobID], required: ["job_id"]),
        output: Schema.output(["job": Schema.job], required: ["job"]),
        readOnly: false, idempotent: false, permission: .maintain)

    public static let jobRetry = Description(
        name: Name.jobRetry, title: "Retry job",
        text: "Recreates a job with error or canceled (like POST /jobs/{id}/retry), with the same kind, file, target and parameters; convert_video reads the DVD title again. If an identical job is already open, that one is returned (new false). Waiting or done jobs cannot be retried.",
        input: Schema.object(["job_id": jobID], required: ["job_id"]),
        output: Schema.output(["job": Schema.job, "new": ["type": "boolean"]], required: ["job", "new"]),
        readOnly: false, idempotent: true, permission: .maintain)

    public static let sourceContent = Description(
        name: Name.sourceContent, title: "Files of a source",
        text: "Files of a source as they are on the storage medium (like GET /sources/{id}/content), sorted by path: size, media kind, assigned variants (file_ids), sidecar state (sidecar: present, missing, orphaned for a sidecar without its file) and available_reason. For setup and troubleshooting ('why is this file missing from the catalog', 'which sidecars are orphaned'). Filters path (subfolder), media_kind, sidecar; pages with after. Permission manage.",
        input: Schema.object([
            "source_id": ["type": "string", "description": "Source, e.g. qu-media (GET /sources)"],
            "path": ["type": "string", "description": "Only this subfolder, relative to the source"],
            "media_kind": ["type": "array", "items": ["type": "string", "enum": ["video", "disc_image", "audio", "subtitles", "other"]]],
            "sidecar": ["type": "string", "enum": ["present", "missing", "orphaned"]],
            "limit": Schema.limit, "after": Schema.after,
        ], required: ["source_id"]),
        output: Schema.output([
            "items": ["type": "array", "items": Schema.output([
                "path": ["type": "string"], "size": ["type": "integer"], "changed_at": ["type": "string"],
                "media_kind": ["type": "string"], "file_ids": ["type": "array", "items": ["type": "string"]],
                "sidecar": ["type": "string", "enum": ["present", "missing", "orphaned"]],
                "available_reason": ["type": "string", "enum": ["disc_image_missing", "source_unreachable", "being_copied"]],
            ], required: ["path", "size", "changed_at", "media_kind"])],
            "next": ["type": "string"],
        ], required: ["items"]),
        readOnly: true, idempotent: true, permission: .manage)

    public static let getSourceFindings = Description(
        name: Name.getSourceFindings, title: "Findings of a source",
        text: "Orphaned sidecars of a source as findings (like GET /sources/{id}/findings): per case the expected path of the missing file, reason (disc_image_missing: titles are still in the catalog; sidecar_orphaned: only the sidecar), the titles, a candidate (file with the same name or same size in one of the sources, matches: name_and_size, name, size) and a suggestion (move, recompute, keep, sidecar_orphan) with suggestion_text. Information only, changes nothing; cleaning up is done with clean_up_source. Permission manage.",
        input: Schema.object([
            "source_id": ["type": "string", "description": "Source, e.g. qu-media (GET /sources)"],
        ], required: ["source_id"]),
        output: Schema.output([
            "source_id": ["type": "string"], "read_at": ["type": "string"],
            "disc_image_missing": ["type": "integer"], "sidecar_orphaned": ["type": "integer"],
            "titles_in_catalog": ["type": "integer"], "with_candidate": ["type": "integer"],
            "suggestions": ["type": "object", "additionalProperties": ["type": "integer"]],
            "findings": ["type": "array", "items": Schema.output([
                "path": ["type": "string"], "reason": ["type": "string", "enum": ["disc_image_missing", "sidecar_orphaned"]],
                "kind": ["type": "string"], "size": ["type": "integer"], "missing_since": ["type": "string"],
                "title": ["type": "array", "items": Schema.output([
                    "id": ["type": "string"], "title": ["type": "string"], "year": ["type": "integer"], "series": ["type": "object"],
                    "in_catalog": ["type": "boolean"], "attached": ["type": "array", "items": ["type": "string"]],
                ], required: ["id", "title", "in_catalog"])],
                "candidate": Schema.output([
                    "source_id": ["type": "string"], "path": ["type": "string"], "size": ["type": "integer"],
                    "matches": ["type": "string", "enum": ["name_and_size", "name", "size"]],
                    "file_ids": ["type": "array", "items": ["type": "string"]],
                ], required: ["source_id", "path", "size", "matches"]),
                "candidates": ["type": "integer"],
                "suggestion": ["type": "string", "enum": ["move", "recompute", "keep", "sidecar_orphan"]],
                "suggestion_text": ["type": "string"], "suggestion_code": ["type": "string"], "suggestion_values": ["type": "object"],
            ], required: ["path", "reason", "title", "candidates", "suggestion", "suggestion_text"])],
        ], required: ["source_id", "read_at", "disc_image_missing", "sidecar_orphaned", "titles_in_catalog", "with_candidate", "suggestions", "findings"]),
        readOnly: true, idempotent: true, permission: .manage)

    /// Output of the update tools: `Update` (openapi.yaml).
    public static let updateOutput = Schema.output([
        "version": ["type": "string", "description": "running version"],
        "channel": ["type": ["string", "null"], "description": "Address of the release list; null = off"],
        "last_checked": ["type": ["string", "null"]],
        "available": ["type": ["object", "null"], "description": "newer version: version, date, hint"],
        "state": ["type": "string", "enum": ["none", "available", "running", "done", "failed"]],
        "step": ["type": "string"], "percent": ["type": "integer"],
        "reason": ["type": "string", "description": "why it failed (channel_unreachable, checksum_wrong, signature_wrong ...)"],
        "detail": ["type": "string"],
        "mode": ["type": "string", "enum": ["automatic", "self", "manual"]],
        "restart_needed": ["type": "boolean"], "hint": ["type": "string"],
        "waiting_until": ["type": "string", "description": "Step wait: the server waits at most this long for the streams to end"],
        "restart_at": ["type": "string", "description": "Step announcement: from then on the server installs and restarts"],
    ], required: ["version", "state", "mode"])

    static let diagnosisPoint: JSONValue = Schema.object([
        "area": ["type": "string", "enum": ["system", "service", "folder", "network", "bonjour", "memory", "log"]],
        "name": ["type": "string"], "state": ["type": "string", "enum": ["ok", "hint", "problem"]],
        "text": ["type": "string"], "next_step": ["type": "string", "description": "what to do (missing for ok)"],
    ], required: ["area", "name", "state", "text"])

    public static let diagnosis = Description(
        name: Name.diagnosis, title: "Check server (diagnosis)",
        text: "Checks system, service, folders and permissions (data, sources, backup), network, Bonjour, storage and the last warnings in the log; per point snapshot ok, hint or problem and, where needed, next_step. Contains no secrets (no tokens, keys, pairing codes). First step when a user describes a problem with installation or operation; address problems first, hints afterwards. Changes nothing. Requires the manage permission.",
        input: Schema.object([:]),
        output: Schema.object([
            "version": ["type": "string"], "system": ["type": "string"], "time": ["type": "string"],
            "problems": ["type": "integer"], "hints": ["type": "integer"],
            "points": ["type": "array", "items": diagnosisPoint],
            "warnings": ["type": "array", "items": ["type": "string"], "description": "last warnings and errors from the log, redacted"],
        ], required: ["version", "system", "time", "problems", "hints", "points", "warnings"]),
        readOnly: true, idempotent: true, permission: .manage)

    public static let reportCreate = Description(
        name: Name.reportCreate, title: "Create bug report for GitHub",
        text: "Creates a ready bug report (Markdown) for a GitHub issue: description, environment, diagnosis as a table, last warnings. Tokens, pairing codes, key values, user names in paths, host name and IP addresses are removed. Show the text to the user and let them submit it themselves (https://github.com/cinevia-app/cinevia/issues); send nothing without their yes. Changes nothing. Requires the manage permission.",
        input: Schema.object(["description": ["type": "string", "description": "what the user did, expected and experienced, in their own words"]]),
        output: Schema.object(["title": ["type": "string", "description": "Suggested title of the issue"],
                                "text": ["type": "string", "description": "Content of the issue (Markdown)"]], required: ["title", "text"]),
        readOnly: true, idempotent: true, permission: .manage)

    // MARK: Playback on a device (example catalog and server)

    public static let playbackStart = Description(
        name: Name.playbackStart, title: "Start playback",
        text: "Starts a title on a device (e.g. \"Living Room\"); whatever plays there is replaced, so ask first if something else is running (list_devices). The Cinevia app must be open on the device and paired with this server. The server compares the variants with the device capabilities (original first, never transcoding) and sends the command; the app then plays the variant that suits it best, state.file_id names it. Error if the device is not connected or no variant fits; the result then says why and whether a conversion would help.",
        input: Schema.object([
            "title_id": ["type": "string", "description": "Title ID from search_titles, e.g. tit-12"],
            "device": Schema.deviceField,
            "position": ["type": ["number", "null"], "minimum": 0, "description": "Seconds; omitted = saved position, 0 = from the start"],
            "file_id": ["type": "string", "description": "Force a specific variant (check_title lists them), e.g. the Blu-ray instead of the 4K disc"],
            "audio_language": ["type": "string", "description": "Any form: de, ger, deu or de-DE; responses use ISO 639-2/B (ger)"],
            "subtitle_language": ["type": "string", "description": "Like audio_language"],
        ], required: ["title_id", "device"]),
        output: Schema.output([
            "command_id": ["type": "string"], "device_id": ["type": "string"], "title": ["type": "string"],
            "offer": ["type": "object", "description": "Best offer from capability matching (openapi.yaml, schema Offer)"],
            "state": Schema.playbackState,
        ], required: ["command_id", "device_id", "offer", "state"]),
        readOnly: false, idempotent: false, permission: .control)

    public static let playbackControl = Description(
        name: Name.playbackControl, title: "Control playback",
        text: "Controls the current playback on a device: pause, next (= play on after a pause; NOT the next episode: for that, list_episodes and start_playback), stop, jump (position in s), relative (seconds, negative = back), chapters (number), audio_track (track), subtitles (track, null = off), volume (value 0..1). Track numbers: check_title, tech.audio and tech.subtitles of the variant that is playing (state.file_id).",
        input: Schema.object([
            "device": Schema.deviceField,
            "command": ["type": "string", "enum": ["pause", "next", "stop", "jump", "relative", "chapters", "audio_track", "subtitles", "volume"]],
            "position": ["type": "number", "minimum": 0],
            "seconds": ["type": "number"],
            "chapters": ["type": "integer", "minimum": 1],
            "track": ["type": ["integer", "null"], "minimum": 0],
            "value": ["type": "number", "minimum": 0, "maximum": 1],
        ], required: ["device", "command"]),
        output: Schema.output(["command_id": ["type": "string"], "device_id": ["type": "string"], "state": Schema.playbackState],
                              required: ["command_id", "device_id", "state"]),
        readOnly: false, idempotent: false, permission: .control)

    // MARK: Only on the server

    public static let devicesList = Description(
        name: Name.devicesList, title: "Paired devices and what they are playing",
        text: "All devices of this server (like GET /devices, without the long capabilities): id, name, kind, connected (the Cinevia app is open there right now and can be controlled), last_connected, playing (name of the film or episode) and state (title ID, position, tracks). Use it before start_playback and control_playback and for questions like \"what is playing in the living room\". Changes nothing. Requires the read permission.",
        input: Schema.object([:]),
        output: Schema.output(["items": ["type": "array", "items": Schema.output([
            "id": ["type": "string"], "name": ["type": "string"], "kind": ["type": "string"], "platform": ["type": "string"],
            "status": ["type": "string", "enum": ["paired", "unpaired"]], "connected": ["type": "boolean"],
            "last_connected": ["type": "string"], "controllable": ["type": "boolean"], "playing": ["type": "string"],
            "state": Schema.playbackState,
            "profile_id": ["type": "string"],
        ], required: ["id", "name", "kind", "platform", "connected"])]], required: ["items"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let jobsList = Description(
        name: Name.jobsList, title: "List jobs",
        text: "Jobs one by one, newest first (like GET /jobs), with id, kind, status, progress and message: for \"what is the converter doing\" and \"why did it fail\" (status error), and for the IDs that cancel_job and retry_job need. Totals and the expected end: jobs_overview. Changes nothing. Requires the read permission.",
        input: Schema.object([
            "status": ["type": "array", "items": ["type": "string", "enum": ["waiting", "running", "done", "error", "canceled"]], "description": "Default: all"],
            "kind": ["type": "string", "description": "e.g. convert_audio, convert_video, smooth, recognize_subtitles, scan"],
            "limit": Schema.limit,
            "after": ["type": "string", "description": "next of the previous page"],
        ]),
        output: Schema.output(["items": ["type": "array", "items": Schema.job], "next": ["type": ["string", "null"]]], required: ["items"]),
        readOnly: true, idempotent: true, permission: .read)

    /// Topics written for the server version and the sections of the shared help: the server passes its own lists.
    public static func help(topics: [String], sections: [String]) -> Description {
        Description(
            name: Name.help, title: "Help: how something is done with Cinevia",
            text: "Answers questions about Cinevia from texts that need no internet: installation, apps, pairing, watching away from home, reading discs (DVD, Blu-ray, 4K UHD, HD DVD), files and names, library, playback, sound, subtitles, profiles, converter, backup, moving, updating, privacy, error messages. question searches (best in the user's own words); topic returns one topic; without both it lists topics and sections. Look here before answering a question about Cinevia instead of answering from memory. Topics for exactly this server version: \(topics.joined(separator: ", ")) (also as resources cinevia://help/{topic}). Sections: \(sections.joined(separator: ", ")). Changes nothing. Requires the read permission.",
            input: Schema.object([
                "question": ["type": "string", "maxLength": 500, "description": "The question, in English or German"],
                "topic": ["type": "string", "description": "A topic or section, also one named in an earlier answer"],
                "language": Schema.answerLanguage,
            ]),
            output: Schema.output([
                "topic": ["type": "string"], "language": ["type": "string"], "text": ["type": "string", "description": "Markdown"],
                "topics": ["type": "array", "items": Schema.output(["topic": ["type": "string"], "title": ["type": "string"], "short": ["type": "string"]],
                                                                   required: ["topic", "title", "short"])],
            ], required: ["language"]),
            readOnly: true, idempotent: true, permission: .read)
    }

    public static let continueWatching = Description(
        name: Name.continueWatching, title: "Continue watching",
        text: "Films and episodes that were started but not finished, most recent first, in the active profile of this access: with position and minutes left. For \"what did I start last\" and \"continue where we stopped\" (then start_playback without position). Changes nothing. Requires the read permission.",
        input: Schema.object(["limit": ["type": "integer", "minimum": 1, "maximum": 50, "default": 10], "language": Schema.language]),
        output: Schema.output([
            "items": ["type": "array", "items": Schema.output([
                "title": Schema.titleSummary, "position": ["type": "number", "description": "Seconds"], "duration": ["type": "number"],
                "minutes_left": ["type": "integer"], "changed_at": ["type": "string"],
            ], required: ["title", "position", "changed_at"])],
            "total": ["type": "integer"],
        ], required: ["items", "total"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let logRead = Description(
        name: Name.logRead, title: "Read the recent log",
        text: "The last log lines of the server since its start (at most 500 in memory), oldest first, with tokens, codes, user names, host name and addresses redacted; film titles and folders may be in it. For \"why did the film stop at nine\"; the checked state with next steps is in diagnose. Changes nothing. Requires the manage permission.",
        input: Schema.object([
            "lines": ["type": "integer", "minimum": 1, "maximum": 200, "default": 50],
            "level": ["type": "string", "enum": ["info", "notice", "warning", "error"], "default": "info", "description": "This level and above"],
        ]),
        output: Schema.output(["lines": ["type": "array", "items": ["type": "string"]], "since": ["type": "string"]], required: ["lines"]),
        readOnly: true, idempotent: true, permission: .manage)

    public static let performanceRead = Description(
        name: Name.performanceRead, title: "Read the performance check",
        text: "Why a film stutters, stalls or starts slowly, and what to improve: the state of the server's machine right now (processor, memory, temperature, network port, disks, RAID, background work) and the stored results of the last 30 days, newest first. kind check: complete checks started in the app's settings, with the one bottleneck, further findings and whether DVD, Blu-ray and 4K play. kind playback: summaries of films watched, with every stall and its cause. This tool measures nothing itself: a check has to be started on the device where the film stutters. State only what the findings say. Without the permission manage only the reports of this access are included.",
        input: Schema.object([
            "kind": ["type": "string", "enum": ["check", "playback"], "description": "Default: both"],
            "limit": ["type": "integer", "minimum": 1, "maximum": 50, "default": 10],
        ]),
        output: Schema.output(["machine": ["type": "object"], "reports": ["type": "array", "items": ["type": "object"]]], required: ["machine", "reports"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let preparedActions = ["add_source", "create_profile", "rename_device", "remove_device", "invite", "remote_access", "pair_device"]

    public static let prepareAction = Description(
        name: Name.prepareAction, title: "Prepare a change for the user to confirm",
        text: "Prepares a change that only the user may make and returns a link: the user opens it in the browser that is signed in to the server, reads what will happen and confirms. Nothing is changed by this tool. add_source (path: folder on the server), create_profile (name, fsk as age limit), rename_device (device, name), remove_device (device; it loses its access), invite (name, days 1, 7 or 30: watching away from home), remote_access (enabled: access from the internet), pair_device (the page with the code of the waiting device, where the user approves it). Give the user the link and say what it does; afterwards check with status, list_devices or list_profiles whether it was confirmed. Requires the read permission.",
        input: Schema.object([
            "action": ["type": "string", "enum": .list(preparedActions.map { .text($0) })],
            "path": ["type": "string", "description": "add_source: absolute path on the server, e.g. /srv/films"],
            "name": ["type": "string", "maxLength": 64, "description": "create_profile, rename_device: new name; invite: person or device"],
            "fsk": ["type": "integer", "enum": [0, 6, 12, 16, 18], "description": "create_profile: highest age rating shown"],
            "device": Schema.deviceField,
            "days": ["type": "integer", "enum": [1, 7, 30], "default": 7],
            "enabled": ["type": "boolean"],
        ], required: ["action"]),
        output: Schema.output(["link": ["type": "string"], "text": ["type": "string"]], required: ["link", "text"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let state = Description(
        name: Name.state, title: "Server state (starting point)",
        text: "Short overview as the first step in every conversation about Cinevia: version, whether the server is set up, sources (reachable, files), number of titles, how many titles still need review, how many devices are waiting for pairing (without code), companion audio (on/off, how many variants have it) and open hints from the diagnosis (without log). next_steps names what makes sense next (set up, choose a source, pair a device, companion audio, review matches). Explanations: tool help (or resources cinevia://help/{topic}), prompt cinevia_introduction. Contains no secrets. Changes nothing. Requires the read permission.",
        input: Schema.object(["language": Schema.answerLanguage]),
        output: Schema.output([
            "version": ["type": "string"],
            "setup": ["type": "string", "enum": ["done", "open"], "description": "done as soon as there is an access with the manage permission"],
            "sources": ["type": "array", "items": Schema.output([
                "id": ["type": "string"], "name": ["type": "string"], "reachable": ["type": "boolean"], "files": ["type": "integer"],
            ], required: ["id", "name", "reachable"])],
            "title": ["type": "integer", "description": "Titles in the catalog (movies, episodes, extras)"],
            "to_check": ["type": "integer", "description": "Titles with status open or suggestion"],
            "pending_pairings": ["type": "integer", "description": "Devices currently waiting for pairing (code: pending_pairings or at the server)"],
            "companion_audio": Schema.output([
                "automatic": ["type": "boolean"], "with": ["type": "integer"], "affected": ["type": "integer"],
            ], required: ["automatic", "with", "affected"]),
            "hints": ["type": "array", "items": diagnosisPoint, "description": "Diagnosis points with snapshot problem or hint, problems first"],
            "next_steps": ["type": "array", "items": ["type": "string"]],
        ], required: ["version", "setup", "sources", "title", "pending_pairings", "hints", "next_steps"]),
        readOnly: true, idempotent: true, permission: .read)

    public static let pairingsWaiting = Description(
        name: Name.pairingsWaiting, title: "Show pending pairings",
        text: "Devices currently trying to pair, with their six-digit code (like GET /pairing): device_name, device_kind, platform, code, identifier, valid_until. Tell the user the code and identifier; they compare the identifier with the one on the device and type the code in there. This tool cannot pair or approve by itself. Unknown device: do nothing, the request expires after 5 minutes. Off by default on the server (configuration.json mcpPairing). Requires the manage permission.",
        input: Schema.object([:]),
        output: Schema.object([
            "items": ["type": "array", "items": Schema.object([
                "id": ["type": "string"], "device_name": ["type": "string"], "device_kind": ["type": "string"],
                "platform": ["type": "string"], "code": ["type": "string"], "identifier": ["type": "string"],
                "valid_until": ["type": "string"], "approved": ["type": "boolean"],
            ], required: ["id", "code", "valid_until"])],
        ], required: ["items"]),
        readOnly: true, idempotent: true, permission: .manage)

    public static let checkForUpdate = Description(
        name: Name.checkForUpdate, title: "Check for server update",
        text: "State of the self-update (like GET /update): running version, channel, whether a newer version is available, and how the last run ended (state, reason). With now true the server reads the release list immediately (otherwise daily in the night window). Nothing is installed. Requires the manage permission.",
        input: Schema.object(["now": ["type": "boolean", "description": "Read the release list now"]]),
        output: updateOutput,
        readOnly: true, idempotent: true, permission: .manage)

    public static let installUpdate = Description(
        name: Name.installUpdate, title: "Install new server version",
        text: "Downloads the available version, checks SHA-256 and signature and installs it (like POST /update/install); the server restarts in the process. If a stream is running, it waits up to ten minutes for it to end (step wait, waiting_until) and otherwise does not install (reason stream_running); only with despite_stream is playback briefly interrupted, and the restart is announced to the viewers beforehand. Responds immediately with state running; check_update shows the outcome. Only when the user explicitly wants it, and name the version with check_update first. Requires the manage permission.",
        input: Schema.object([
            "version": ["type": "string", "description": "expected version from check_update (available.version)"],
            "despite_stream": ["type": "boolean", "description": "do not wait for running streams to end; the restart is announced to the viewers 30 seconds beforehand. Only when the user explicitly wants that"],
        ]),
        output: updateOutput,
        readOnly: false, idempotent: false, permission: .manage)

    static let stillSchema: JSONValue = Schema.output([
        "title_id": ["type": "string"], "title": ["type": "string"], "year": ["type": "integer"],
        "image": ["type": "string", "description": "Path to the image (permission manage), also before approval"],
        "width": ["type": "integer"], "height": ["type": "integer"], "second": ["type": "number"],
        "approval": ["type": "string", "enum": ["unchecked", "approved"]], "created_at": ["type": "string"],
        "checked_at": ["type": "string"], "job_id": ["type": "string"], "discarded": ["type": "integer"],
    ], required: ["title_id", "title", "image", "approval", "created_at", "discarded"])

    public static let stillsOpen = Description(
        name: Name.stillsOpen, title: "Open stills",
        text: "Stills from own files that nobody has looked at yet (like GET /stills): per title the image address (image, fetchable with the token), dimensions and the position in the runtime. As long as a still is unchecked, the server does not show it as a backdrop (setting still_approval, default on; approval_needed). With all, the approved ones too. Approve with approve_still, discard with discard_still; both only after the user has viewed it. Permission manage.",
        input: Schema.object([
            "all": ["type": "boolean", "description": "also approved stills (default only unchecked ones)"],
        ]),
        output: Schema.output([
            "items": ["type": "array", "items": stillSchema], "approval_needed": ["type": "boolean"],
        ], required: ["items", "approval_needed"]),
        readOnly: true, idempotent: true, permission: .manage)

    public static let stillApprove = Description(
        name: Name.stillApprove, title: "Approve still",
        text: "Approves the still of a title (like POST /stills/{title_id}/approve): afterwards the server shows it as a backdrop. Only when the user has seen the image and wants it; the image can show any scene of the movie. Permission manage.",
        input: Schema.object(["title_id": ["type": "string", "description": "Title, e.g. tit-12 (open_stills)"]], required: ["title_id"]),
        output: stillSchema,
        readOnly: false, idempotent: true, permission: .manage)

    public static let stillDiscard = Description(
        name: Name.stillDiscard, title: "Discard still",
        text: "Discards the still of a title (like POST /stills/{title_id}/discard): the image is deleted, the position remembered, and a new backdrop_image job avoids all discarded positions (job). If no other position is left, job is missing and reason says why. Only at the user's request. Permission manage.",
        input: Schema.object(["title_id": ["type": "string", "description": "Title, e.g. tit-12 (open_stills)"]], required: ["title_id"]),
        output: Schema.output([
            "title_id": ["type": "string"], "discarded_seconds": ["type": "array", "items": ["type": "number"]],
            "job": Schema.job, "reason": ["type": "string"],
        ], required: ["title_id", "discarded_seconds"]),
        readOnly: false, idempotent: false, permission: .manage)

    public static let shared = [playbackStart, playbackControl, genresList, seriesList, seriesEpisodes, getOffset, offsetSet, duplicatesDecide,
                                   watchlistRead, watchlistSet, profileList, jobsCreate, enqueueDVDs,
                                   settingsRead, settingsSet, sourceCleanUp, jobsOverview, jobCancel,
                                   jobRetry, sourceContent, getSourceFindings, checkForUpdate, installUpdate,
                                   stillsOpen, stillApprove, stillDiscard]
}
