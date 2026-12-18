// Jobs and events (tags `jobs` and `events`).

/// Target of a conversion, smoothing (`frame_rate`) or audio conversion (`audio`, `tracks`).
public struct ConversionTarget: Codable, Sendable, Equatable {
    public var container: Container?
    public var video: VideoCodec?
    /// Audio codec of the result; required for `convert_audio`.
    public var audio: AudioCodec?
    /// Required for `smooth`: target frame rate in frames/s.
    public var frameRate: Double?
    /// For `convert_audio`: source tracks (`track` from `tech.audio`).
    public var tracks: [Int]?
    public var maxBitrate: Int?
    public var maxResolution: Resolution?

    public init(container: Container? = nil, video: VideoCodec? = nil, audio: AudioCodec? = nil, frameRate: Double? = nil,
                tracks: [Int]? = nil, maxBitrate: Int? = nil, maxResolution: Resolution? = nil) {
        self.container = container
        self.video = video
        self.audio = audio
        self.frameRate = frameRate
        self.tracks = tracks
        self.maxBitrate = maxBitrate
        self.maxResolution = maxResolution
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case container, video, audio, frameRate = "frame_rate", tracks, maxBitrate = "max_bitrate", maxResolution = "max_resolution"
    }
}

/// `POST /jobs`.
public struct JobCreation: Codable, Sendable, Equatable {
    public var kind: JobKind
    public var titleId: String?
    public var fileId: String?
    public var sourceId: String?
    /// For `conversion`.
    public var target: ConversionTarget?
    /// Kind-specific, e.g. for `import` `format` (bestand_csv, nfo, jellyfin) and `path`.
    public var parameter: [String: JSONValue]?

    public init(kind: JobKind, titleId: String? = nil, fileId: String? = nil, sourceId: String? = nil,
                target: ConversionTarget? = nil, parameter: [String: JSONValue]? = nil) {
        self.kind = kind
        self.titleId = titleId
        self.fileId = fileId
        self.sourceId = sourceId
        self.target = target
        self.parameter = parameter
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, titleId = "title_id", fileId = "file_id", sourceId = "source_id", target, parameter
    }
}

/// `POST /jobs/batch` (server session 16): one job per title, for a list of titles
/// (`title_ids`) or the episodes of a series, optionally of one season (`series_id`, `season`).
public struct JobBatch: Codable, Sendable, Equatable {
    public var kind: JobKind
    public var titleIds: [String]?
    /// `id` from `GET /series` (`ser-1408`).
    public var seriesId: String?
    public var season: Int?
    public var target: ConversionTarget?
    public var parameter: [String: JSONValue]?

    public init(kind: JobKind, titleIds: [String]? = nil, seriesId: String? = nil, season: Int? = nil,
                target: ConversionTarget? = nil, parameter: [String: JSONValue]? = nil) {
        self.kind = kind
        self.titleIds = titleIds
        self.seriesId = seriesId
        self.season = season
        self.target = target
        self.parameter = parameter
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, titleIds = "title_ids", seriesId = "series_id", season, target, parameter
    }
}

/// Response to `POST /jobs/batch`: the jobs in the order of the titles (newly created or
/// already open), how many of them are new, and the titles for which there is none, with a reason.
public struct BatchResult: Codable, Sendable, Equatable {
    public var items: [Job]
    public var new: Int
    public var rejected: [Rejection]

    public struct Rejection: Codable, Sendable, Equatable {
        public var titleId: String
        public var reason: String
        public var reasonCode: String?
        public var reasonValues: [String: JSONValue]?

        public init(titleId: String, reason: String, reasonCode: String? = nil, reasonValues: [String: JSONValue]? = nil) {
            self.titleId = titleId
            self.reason = reason
            self.reasonCode = reasonCode
            self.reasonValues = reasonValues
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titleId = "title_id", reason, reasonCode = "reason_code", reasonValues = "reason_values"
        }
    }

    public init(items: [Job], new: Int, rejected: [Rejection]) {
        self.items = items
        self.new = new
        self.rejected = rejected
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case items, new, rejected
    }
}

/// `POST /jobs/enqueue` and MCP `enqueue_dvds` (server session 18): `convert_video` for all
/// titles with `conversion: possible`, at most `cap` per call. `probe`: only count and show the order,
/// create nothing (REST: `?probe=1`).
public struct Enqueue: Codable, Sendable, Equatable {
    public var limit: Int?
    public var parameter: [String: JSONValue]?
    public var probe: Bool?
    /// Additionally `thumbnail` for all DVD titles without a poster and without a thumbnail (regardless of
    /// `cap` and the night window; server session 22).
    public var thumbnails: Bool?

    public init(limit: Int? = nil, parameter: [String: JSONValue]? = nil, probe: Bool? = nil, thumbnails: Bool? = nil) {
        self.limit = limit
        self.parameter = parameter
        self.probe = probe
        self.thumbnails = thumbnails
    }

    /// Without `cap` this many, at most this many.
    public static let limitStandard = 100
    public static let limitAtMost = 500

    enum CodingKeys: String, CodingKey, CaseIterable {
        case limit = "cap", parameter, probe, thumbnails
    }
}

/// Response to `POST /jobs/enqueue`: the titles of this call in the order of enqueueing
/// (movies first, started ones before the others, then by year; then series season by season), how many
/// are new and how many remain possible afterwards.
public struct EnqueueResult: Codable, Sendable, Equatable {
    public var probe: Bool
    /// DVD titles with `conversion: possible` before the call.
    public var possible: Int
    /// Newly created jobs (with `probe`: this many would be created).
    public var new: Int
    /// Still `possible` afterwards (above the cap; next call).
    public var remaining: Int
    public var movies: Int
    public var episodes: Int
    /// Sum of the runtimes of the titles of this call in seconds (for an estimate of the compute time).
    public var duration: Double
    public var title: [Entry]
    public var rejected: [BatchResult.Rejection]
    /// `conversionNightWindow` of the server ("01:00-06:00"); jobs are claimed only within it.
    public var nightWindow: String?
    public var nightWindowOpen: Bool?
    /// DVD titles and DVD images that are not `possible`, with a reason (server session 19): already
    /// converted, job open, MPEG-2 outside a disc image, same file as another one, disc image
    /// not read, disc image missing (only the sidecar is there). Explains why `possible` is smaller than
    /// the number of DVDs on the shelf.
    public var skipped: [Skipped]?
    /// With `thumbnails: true`: this many `thumbnail` jobs newly created (with `probe`: possible).
    public var thumbnails: Int?
    public var message: String
    public var messageCode: String?
    public var messageValues: [String: JSONValue]?

    public struct Skipped: Codable, Sendable, Equatable {
        /// For titles in the catalog.
        public var titleId: String?
        /// For files without a title of their own (same file, not read, missing): source and path within it.
        public var sourceId: String?
        public var path: String?
        /// Episodes on this disc image (from the sidecar), if known.
        public var episodes: Int?
        public var reason: String
        public var reasonCode: String?
        public var reasonValues: [String: JSONValue]?

        public init(titleId: String? = nil, sourceId: String? = nil, path: String? = nil, episodes: Int? = nil, reason: Message) {
            self.titleId = titleId
            self.sourceId = sourceId
            self.path = path
            self.episodes = episodes
            self.reason = reason.text
            self.reasonCode = reason.code
            self.reasonValues = reason.valuesOrNil
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titleId = "title_id", sourceId = "source_id", path, episodes, reason, reasonCode = "reason_code", reasonValues = "reason_values"
        }
    }

    public struct Entry: Codable, Sendable, Equatable {
        public var titleId: String
        public var title: String
        public var year: Int?
        public var seriesId: String?
        public var season: Int?
        public var episode: Int?
        public var duration: Double?
        /// Not with `probe`.
        public var jobId: String?
        public var space: Int?

        public init(titleId: String, title: String, year: Int? = nil, seriesId: String? = nil, season: Int? = nil, episode: Int? = nil,
                    duration: Double? = nil, jobId: String? = nil, space: Int? = nil) {
            self.titleId = titleId
            self.title = title
            self.year = year
            self.seriesId = seriesId
            self.season = season
            self.episode = episode
            self.duration = duration
            self.jobId = jobId
            self.space = space
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titleId = "title_id", title, year, seriesId = "series_id", season, episode, duration, jobId = "job_id", space
        }
    }

    public init(probe: Bool, possible: Int, new: Int, remaining: Int, movies: Int, episodes: Int, duration: Double, title: [Entry],
                rejected: [BatchResult.Rejection], nightWindow: String? = nil, nightWindowOpen: Bool? = nil,
                skipped: [Skipped]? = nil, thumbnails: Int? = nil, message: Message) {
        self.skipped = skipped
        self.thumbnails = thumbnails
        self.probe = probe
        self.possible = possible
        self.new = new
        self.remaining = remaining
        self.movies = movies
        self.episodes = episodes
        self.duration = duration
        self.title = title
        self.rejected = rejected
        self.nightWindow = nightWindow
        self.nightWindowOpen = nightWindowOpen
        self.message = message.text
        self.messageCode = message.code
        self.messageValues = message.valuesOrNil
    }

    /// Summary: `enqueue_result` or `enqueue_dry_run` with `new`, `movies`, `episodes`, `remaining`, `hours`.
    public static func summary(probe: Bool, new: Int, movies: Int, episodes: Int, remaining: Int, duration: Double) -> Message {
        Message(probe ? "enqueue_dry_run" : "enqueue_result", ["new": .whole(new), "movies": .whole(movies), "episodes": .whole(episodes),
                                                           "remaining": .whole(remaining), "hours": .number((duration / 360).rounded() / 10)])
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case probe, possible, new, remaining, movies, episodes, duration, title, rejected, nightWindow = "night_window", nightWindowOpen = "night_window_open"
        case skipped, thumbnails, message, messageCode = "message_code", messageValues = "message_values"
    }
}

/// Scan, import, enrichment, conversion or checksum.
public struct Job: Codable, Sendable, Equatable {
    public var id: String
    public var kind: JobKind
    public var status: JobStatus
    public var titleId: String?
    public var fileId: String?
    public var sourceId: String?
    public var target: ConversionTarget?
    public var parameter: [String: JSONValue]?
    /// 0...1
    public var progress: Double?
    public var message: String?
    /// Code and values for `message` if the server wrote it (Message.swift).
    public var messageCode: String?
    public var messageValues: [String: JSONValue]?
    public var createdAt: Timestamp
    public var startedAt: Timestamp?
    public var endedAt: Timestamp?
    /// e.g. name of the converter.
    public var editor: String?
    public var resultFileId: String?
    /// Estimated remaining time in seconds, as the converter reports it (only while `running`).
    public var remainingTime: Int?
    /// Position in the queue (from 1, only while `waiting`): the server assigns in this order.
    public var space: Int?
    /// What the server did with the result (server session 71, additive): for `recognize_subtitles` after
    /// completion, whether it stored the file as forced. Missing for older jobs and other kinds.
    public var result: Outcome?

    /// `result` of a job.
    public struct Outcome: Codable, Sendable, Equatable {
        /// `recognize_subtitles`: fewer than 4 entries per two minutes of runtime, stored as
        /// `<movie>.<language>.forced.ocr.vtt` (only inserts, not a full track).
        public var forced: Bool?
        /// `recognize_subtitles`: number of entries (cues) of the stored file.
        public var items: Int?
        /// `convert_audio` with `parameter.companion_audio` (server task 70): summary of the converter's self-check
        /// per track (offset in samples, error distance below 2 kHz and level in dB, peak, duration); the
        /// individual values per position are in `<audio file>.check.json` next to the audio file.
        public var check: [String: JSONValue]?

        public init(forced: Bool? = nil, items: Int? = nil, check: [String: JSONValue]? = nil) {
            self.forced = forced
            self.items = items
            self.check = check
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case forced, items, check
        }
    }

    public init(id: String, kind: JobKind, status: JobStatus, titleId: String? = nil, fileId: String? = nil,
                sourceId: String? = nil, target: ConversionTarget? = nil, parameter: [String: JSONValue]? = nil,
                progress: Double? = nil, message: String? = nil, createdAt: Timestamp, startedAt: Timestamp? = nil,
                endedAt: Timestamp? = nil, editor: String? = nil, resultFileId: String? = nil) {
        self.id = id
        self.kind = kind
        self.status = status
        self.titleId = titleId
        self.fileId = fileId
        self.sourceId = sourceId
        self.target = target
        self.parameter = parameter
        self.progress = progress
        self.message = message
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.editor = editor
        self.resultFileId = resultFileId
    }

    /// The creation fields of this job.
    public var creation: JobCreation {
        JobCreation(kind: kind, titleId: titleId, fileId: fileId, sourceId: sourceId, target: target, parameter: parameter)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, kind, status, titleId = "title_id", fileId = "file_id", sourceId = "source_id", target, parameter
        case progress, message, messageCode = "message_code", messageValues = "message_values"
        case createdAt = "created_at", startedAt = "started_at", endedAt = "ended_at"
        case editor, resultFileId = "result_file_id", remainingTime = "remaining_time", space, result
    }
}

/// `POST /jobs/claim`: the converter asks for work.
public struct JobClaim: Codable, Sendable, Equatable {
    /// What the converter can produce.
    public struct Can: Codable, Sendable, Equatable {
        /// Job kinds; missing = all except `smooth`, `convert_audio`, `convert_video`, `thumbnail`,
        /// `recognize_subtitles` and `backdrop_image`.
        public var kinds: [JobKind]?
        public var video: [VideoCodec]?
        public var audio: [AudioCodec]?
        public var frameRateMax: Double?
        public var resolutionMax: Resolution?

        public init(kinds: [JobKind]? = nil, video: [VideoCodec]? = nil, audio: [AudioCodec]? = nil,
                    frameRateMax: Double? = nil, resolutionMax: Resolution? = nil) {
            self.kinds = kinds
            self.video = video
            self.audio = audio
            self.frameRateMax = frameRateMax
            self.resolutionMax = resolutionMax
        }

        /// Kinds when `kinds` is not given (without those a converter must name explicitly).
        public static let standardKinds: [JobKind] = JobKind.known.filter {
            ![.smooth, .convertAudio, .convertVideo, .thumbnail, .recognizeSubtitles, .backdrop].contains($0)
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case kinds, video, audio, frameRateMax = "frame_rate_max", resolutionMax = "resolution_max"
        }
    }

    public var supports: Can
    /// Name and version of the converter.
    public var converter: Program?
    /// Seconds, default 300.
    public var deadline: Int?
    /// Tools the converter lacks (`ffmpeg`), server session 33. A converter without a tool checks in
    /// with `supports.kinds: []` and `missing`; the server responds `204` right away and shows it in
    /// `GET /jobs/overview` (`converter`) and as reason `converter_without_tool` in `GET /health`.
    public var missing: [String]?
    /// The converter confirms receipt of an assigned job with its first report to
    /// `PUT /jobs/{id}/progress` within 5 s (server session 52). If it does not come, the server sets the
    /// job back to `waiting` right away; later reports from this converter yield `409 job_reassigned`.
    /// If the field is missing (older converters), the server keeps the job until the deadline as before.
    public var confirmReceipt: Bool?

    public init(supports: Can, converter: Program? = nil, deadline: Int? = nil, missing: [String]? = nil, confirmReceipt: Bool? = nil) {
        self.supports = supports
        self.converter = converter
        self.deadline = deadline
        self.missing = missing
        self.confirmReceipt = confirmReceipt
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case supports, converter, deadline, missing, confirmReceipt = "confirm_receipt" }
}

/// A converter that last checked in with `POST /jobs/claim` (`JobOverview.converter`,
/// server session 33). The server remembers the last claim per token in memory, for 15 minutes.
public struct ConverterStatus: Codable, Sendable, Equatable {
    /// Name of the token the converter claims with.
    public var name: String
    public var converter: Program?
    /// Last claim (ISO 8601).
    public var last: Timestamp
    /// What it supports (`supports.kinds`); empty if it lacks a tool.
    public var kinds: [JobKind]
    /// Missing tools (`ffmpeg`); absent if nothing is missing.
    public var missing: [String]?

    public init(name: String, converter: Program? = nil, last: Timestamp, kinds: [JobKind], missing: [String]? = nil) {
        self.name = name
        self.converter = converter
        self.last = last
        self.kinds = kinds
        self.missing = missing
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, converter, last, kinds, missing }
}

/// `PUT /jobs/{id}/result` with `application/json`: the result is already in the source as `<path>.part`
/// (converter with the source mounted).
public struct ResultReference: Codable, Sendable, Equatable {
    /// Relative to the source of the original.
    public var path: String
    public init(path: String) { self.path = path }

    enum CodingKeys: String, CodingKey, CaseIterable { case path }
}

/// `PUT /jobs/{id}/progress`: the converter reports.
public struct JobMessage: Codable, Sendable, Equatable {
    public var status: JobStatus
    public var progress: Double?
    public var message: String?
    /// With `done`: path of the result relative to the source of the original; the server ingests it.
    public var resultPath: String?
    public var resultFileId: String?
    /// Estimated remaining time in seconds (while `running`).
    public var remainingTime: Int?
    /// Code and values for `message` (Message.swift), e.g. `result_inconsistent` with `error`; the server
    /// returns them in the job as `message_code` and `message_values`.
    public var messageCode: String?
    public var messageValues: [String: JSONValue]?

    public init(status: JobStatus, progress: Double? = nil, message: String? = nil, resultPath: String? = nil,
                resultFileId: String? = nil, remainingTime: Int? = nil, messageCode: String? = nil, messageValues: [String: JSONValue]? = nil) {
        self.remainingTime = remainingTime
        self.messageCode = messageCode
        self.messageValues = messageValues
        self.status = status
        self.progress = progress
        self.message = message
        self.resultPath = resultPath
        self.resultFileId = resultFileId
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case status, progress, message, resultPath = "result_path", resultFileId = "result_file_id", remainingTime = "remaining_time"
        case messageCode = "message_code", messageValues = "message_values"
    }
}

/// An event from `GET /events` (SSE, one event per `data`).
public struct Event: Codable, Sendable, Equatable {
    public var id: String
    public var type: EventType
    public var time: Timestamp
    /// Differs per type, see openapi.yaml. Convert into a type with `data(asValue:)`.
    public var data: [String: JSONValue]

    public init(id: String, type: EventType, time: Timestamp, data: [String: JSONValue]) {
        self.id = id
        self.type = type
        self.time = time
        self.data = data
    }

    /// `data` as a type, e.g. `PlaybackProgress` for `progress.changed`.
    public func data<T: Decodable>(asValue type: T.Type) throws -> T { try JSONValue.object(data).asValue(type) }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, type, time, data }
}
