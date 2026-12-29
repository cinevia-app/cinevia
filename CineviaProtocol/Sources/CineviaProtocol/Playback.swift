// Capability matching, devices, control and progress (tag `playback`).

/// What a client can play. Missing lists mean "none of these".
public struct Capabilities: Codable, Sendable, Equatable {
    public var container: [Container]
    public var video: [VideoCodec]
    public var hdr: [HDR]?
    public var audio: [AudioCodec]
    /// Codecs the client passes to a receiver as bitstream.
    public var audioPassThrough: [AudioCodec]?
    public var subtitles: [SubtitleFormat]?
    /// Measured, bit/s.
    public var maxBitrate: Int?
    public var maxResolution: Resolution?
    /// Frame rates the display can output.
    public var frameRates: [Double]?
    /// Highest frame rate the device outputs.
    public var frameRateMax: Double?
    /// How the client wants motion smoothing; missing = `none`.
    public var frameRateSmoothing: Smoothing?
    /// Dependencies between the lists; evaluated with `effective(forValue:)`.
    public var rules: [CapabilityRule]?
    /// Codecs from `audio` that the client decodes only with limitations (extension `companion_audio`, server task 70),
    /// e.g. `[dts, dtshd]` with its own DTS core decoder using an estimated predictor. Negotiation then prefers a
    /// companion audio track of the same language and otherwise names the track as a limitation (`audio_limited`).
    public var audioLimited: [AudioCodec]?

    public init(container: [Container], video: [VideoCodec], hdr: [HDR]? = nil, audio: [AudioCodec],
                audioPassThrough: [AudioCodec]? = nil, subtitles: [SubtitleFormat]? = nil, maxBitrate: Int? = nil,
                maxResolution: Resolution? = nil, frameRates: [Double]? = nil, frameRateMax: Double? = nil,
                frameRateSmoothing: Smoothing? = nil, rules: [CapabilityRule]? = nil, audioLimited: [AudioCodec]? = nil) {
        self.audioLimited = audioLimited
        self.container = container
        self.video = video
        self.hdr = hdr
        self.audio = audio
        self.audioPassThrough = audioPassThrough
        self.subtitles = subtitles
        self.maxBitrate = maxBitrate
        self.maxResolution = maxResolution
        self.frameRates = frameRates
        self.frameRateMax = frameRateMax
        self.frameRateSmoothing = frameRateSmoothing
        self.rules = rules
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case container, video, hdr, audio, audioPassThrough = "audio_pass_through", subtitles
        case maxBitrate = "max_bitrate", maxResolution = "max_resolution", frameRates = "frame_rates"
        case frameRateMax = "frame_rate_max", frameRateSmoothing = "frame_rate_smoothing", rules
        case audioLimited = "audio_limited"
    }
}

public struct Device: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var kind: DeviceKind
    public var platform: String
    /// `paired` with at least one valid token, otherwise `unpaired` (until `DELETE /devices/{id}`).
    public var status: DeviceStatus?
    /// Currently holds an event connection.
    public var connected: Bool
    public var lastConnected: Timestamp?
    /// Accepts playback commands.
    public var controllable: Bool?
    public var capabilities: Capabilities?
    public var state: PlaybackState?
    /// Active profile of the device (without a selection, the default profile).
    public var profileId: String?
    /// May create invitations for others (permission `invite`).
    public var mayInvite: Bool?
    /// May fetch an access for outside (`POST /me/away`).
    public var awayAllowed: Bool?
    /// Came with an invitation and has only that access.
    public var guest: Bool?

    public init(id: String, name: String, kind: DeviceKind, platform: String, status: DeviceStatus? = nil, connected: Bool,
                lastConnected: Timestamp? = nil, controllable: Bool? = nil, capabilities: Capabilities? = nil,
                state: PlaybackState? = nil, profileId: String? = nil, mayInvite: Bool? = nil, awayAllowed: Bool? = nil, guest: Bool? = nil) {
        self.mayInvite = mayInvite
        self.awayAllowed = awayAllowed
        self.guest = guest
        self.profileId = profileId
        self.id = id
        self.name = name
        self.kind = kind
        self.platform = platform
        self.status = status
        self.connected = connected
        self.lastConnected = lastConnected
        self.controllable = controllable
        self.capabilities = capabilities
        self.state = state
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, kind, platform, status, connected, lastConnected = "last_connected", controllable, capabilities, state
        case profileId = "profile_id", mayInvite = "may_invite", awayAllowed = "away_allowed", guest
    }
}

/// `PATCH /devices/{id}`.
public struct DeviceChange: Codable, Sendable, Equatable {
    public var name: String?
    public var capabilities: Capabilities?
    /// Select the active profile (permission `control`); with `pin` if the profile has one.
    public var profileId: String?
    public var pin: String?
    /// Only with `manage`: may this device invite others, may it have an access for outside.
    public var mayInvite: Bool?
    public var awayAllowed: Bool?

    public init(name: String? = nil, capabilities: Capabilities? = nil, profileId: String? = nil, pin: String? = nil,
                mayInvite: Bool? = nil, awayAllowed: Bool? = nil) {
        self.mayInvite = mayInvite
        self.awayAllowed = awayAllowed
        self.name = name
        self.capabilities = capabilities
        self.profileId = profileId
        self.pin = pin
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, capabilities, profileId = "profile_id", pin, mayInvite = "may_invite", awayAllowed = "away_allowed" }
}

public struct PlaybackState: Codable, Sendable, Equatable {
    public var status: PlaybackStatus
    public var titleId: String?
    public var fileId: String?
    public var position: Double?
    public var duration: Double?
    public var audioTrack: Int?
    public var subtitleTrack: Int?
    /// With status `error`.
    public var message: String?
    /// 0...1
    public var volume: Double?
    public var time: Timestamp

    public init(status: PlaybackStatus, titleId: String? = nil, fileId: String? = nil, position: Double? = nil,
                duration: Double? = nil, audioTrack: Int? = nil, subtitleTrack: Int? = nil, message: String? = nil,
                volume: Double? = nil, time: Timestamp) {
        self.status = status
        self.titleId = titleId
        self.fileId = fileId
        self.position = position
        self.duration = duration
        self.audioTrack = audioTrack
        self.subtitleTrack = subtitleTrack
        self.message = message
        self.volume = volume
        self.time = time
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case status, titleId = "title_id", fileId = "file_id", position, duration, audioTrack = "audio_track"
        case subtitleTrack = "subtitle_track", message, volume, time
    }
}

/// `POST /devices/{id}/playback`.
public struct PlaybackStart: Codable, Sendable, Equatable {
    public var titleId: String
    /// A specific variant; otherwise the device negotiates by itself.
    public var fileId: String?
    /// Seconds; `nil` = stored progress, `0` = from the start.
    public var position: Double?
    public var audioTrack: Int?
    public var audioLanguage: String?
    public var subtitleTrack: Int?
    public var subtitleLanguage: String?

    public init(titleId: String, fileId: String? = nil, position: Double? = nil, audioTrack: Int? = nil,
                audioLanguage: String? = nil, subtitleTrack: Int? = nil, subtitleLanguage: String? = nil) {
        self.titleId = titleId
        self.fileId = fileId
        self.position = position
        self.audioTrack = audioTrack
        self.audioLanguage = audioLanguage
        self.subtitleTrack = subtitleTrack
        self.subtitleLanguage = subtitleLanguage
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titleId = "title_id", fileId = "file_id", position, audioTrack = "audio_track", audioLanguage = "audio_language"
        case subtitleTrack = "subtitle_track", subtitleLanguage = "subtitle_language"
    }
}

/// `POST /devices/{id}/commands`.
public struct ControlCommand: Codable, Sendable, Equatable {
    public var command: DeviceCommand
    /// With `jump`: target in seconds.
    public var position: Double?
    /// With `relative`: forward (+) or back (-).
    public var seconds: Double?
    /// With `chapters`: number.
    public var chapters: Int?
    /// With `audio_track` and `subtitles`; with `subtitles` without a track: off.
    public var track: Int?
    /// With `volume`: 0...1.
    public var value: Double?

    public init(command: DeviceCommand, position: Double? = nil, seconds: Double? = nil, chapters: Int? = nil, track: Int? = nil,
                value: Double? = nil) {
        self.command = command
        self.position = position
        self.seconds = seconds
        self.chapters = chapters
        self.track = track
        self.value = value
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case command, position, seconds, chapters, track, value }
}

public struct CommandAck: Codable, Sendable, Equatable {
    public var commandId: String
    public var deviceId: String
    public var deliveredAt: Timestamp

    public init(commandId: String, deviceId: String, deliveredAt: Timestamp) {
        self.commandId = commandId
        self.deviceId = deviceId
        self.deliveredAt = deliveredAt
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case commandId = "command_id", deviceId = "device_id", deliveredAt = "delivered_at" }
}

/// Playback position of a title per profile, across devices.
public struct PlaybackProgress: Codable, Sendable, Equatable {
    public var titleId: String
    public var fileId: String?
    public var position: Double
    public var duration: Double?
    public var watched: Bool
    public var changedAt: Timestamp
    public var deviceId: String?
    /// Profile the position belongs to (in the event `progress.changed`, for filtering).
    public var profileId: String?

    public init(titleId: String, fileId: String? = nil, position: Double, duration: Double? = nil, watched: Bool,
                changedAt: Timestamp, deviceId: String? = nil, profileId: String? = nil) {
        self.profileId = profileId
        self.titleId = titleId
        self.fileId = fileId
        self.position = position
        self.duration = duration
        self.watched = watched
        self.changedAt = changedAt
        self.deviceId = deviceId
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titleId = "title_id", fileId = "file_id", position, duration, watched, changedAt = "changed_at"
        case deviceId = "device_id", profileId = "profile_id"
    }
}

/// `PUT /progress/{title_id}`.
public struct ProgressMessage: Codable, Sendable, Equatable {
    public var position: Double
    public var duration: Double?
    public var fileId: String?
    public var watched: Bool?
    /// Point in time on the client.
    public var changedAt: Timestamp

    public init(position: Double, duration: Double? = nil, fileId: String? = nil, watched: Bool? = nil, changedAt: Timestamp) {
        self.position = position
        self.duration = duration
        self.fileId = fileId
        self.watched = watched
        self.changedAt = changedAt
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case position, duration, fileId = "file_id", watched, changedAt = "changed_at" }
}

/// Audio and subtitle offset of a variant (`GET`/`PUT /files/{file_id}/offset`), per profile like
/// the progress. Positive: audio or subtitles later, negative: earlier.
/// Never set: both 0, without `changed_at`.
public struct Offset: Codable, Sendable, Equatable {
    /// Limit for `audio_ms` and `subtitle_ms` (plus/minus).
    public static let limitMs = 5000

    public var fileId: String
    public var audioMs: Int
    public var subtitleMs: Int
    /// Time of the last change (server); `nil` if never set.
    public var changedAt: Timestamp?
    /// Device that set it last (device token), otherwise `nil`.
    public var deviceId: String?
    /// Profile the value belongs to.
    public var profileId: String?

    public init(fileId: String, audioMs: Int = 0, subtitleMs: Int = 0, changedAt: Timestamp? = nil, deviceId: String? = nil, profileId: String? = nil) {
        self.profileId = profileId
        self.fileId = fileId
        self.audioMs = audioMs
        self.subtitleMs = subtitleMs
        self.changedAt = changedAt
        self.deviceId = deviceId
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case fileId = "file_id", audioMs = "audio_ms", subtitleMs = "subtitle_ms", changedAt = "changed_at", deviceId = "device_id"
        case profileId = "profile_id"
    }
}

/// `PUT /files/{file_id}/offset`. A missing field keeps the stored value.
public struct OffsetMessage: Codable, Sendable, Equatable {
    public var audioMs: Int?
    public var subtitleMs: Int?

    public init(audioMs: Int? = nil, subtitleMs: Int? = nil) {
        self.audioMs = audioMs
        self.subtitleMs = subtitleMs
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case audioMs = "audio_ms", subtitleMs = "subtitle_ms" }
}

/// `POST /playback/negotiate`.
public struct NegotiateRequest: Codable, Sendable, Equatable {
    public var titleId: String
    public var deviceId: String?
    public var capabilities: Capabilities
    /// Preferred audio languages, most important first.
    public var languages: [String]?
    /// e.g. `home`, `away`.
    public var site: String?
    /// Desired frame rate; if missing, `frame_rate_max` applies with `frame_rate_smoothing: upfront`.
    public var frameRate: Double?

    public init(titleId: String, deviceId: String? = nil, capabilities: Capabilities, languages: [String]? = nil,
                site: String? = nil, frameRate: Double? = nil) {
        self.titleId = titleId
        self.deviceId = deviceId
        self.capabilities = capabilities
        self.languages = languages
        self.site = site
        self.frameRate = frameRate
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titleId = "title_id", deviceId = "device_id", capabilities, languages, site, frameRate = "frame_rate"
    }
}

public struct NegotiateResponse: Codable, Sendable, Equatable {
    public struct Rejection: Codable, Sendable, Equatable {
        public var fileId: String
        public var reasons: [Reason]

        public init(fileId: String, reasons: [Reason]) {
            self.fileId = fileId
            self.reasons = reasons
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case fileId = "file_id", reasons }
    }

    /// When nothing or only limited offers fit.
    public struct Suggestion: Codable, Sendable, Equatable {
        public var action: SuggestionAction
        public var text: String
        public var textCode: String?
        public var textValues: [String: JSONValue]?
        public var job: JobCreation?

        public init(action: SuggestionAction, text: String, job: JobCreation? = nil, textCode: String? = nil,
                    textValues: [String: JSONValue]? = nil) {
            self.action = action
            self.text = text
            self.job = job
            self.textCode = textCode
            self.textValues = textValues
        }

        public init(action: SuggestionAction, _ m: Message, job: JobCreation? = nil) {
            self.init(action: action, text: m.text, job: job, textCode: m.code, textValues: m.valuesOrNil)
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case action, text, textCode = "text_code", textValues = "text_values", job }
    }

    public var titleId: String
    /// Best offer first.
    public var offers: [Offer]
    public var rejected: [Rejection]
    public var suggestion: Suggestion?

    public init(titleId: String, offers: [Offer], rejected: [Rejection] = [], suggestion: Suggestion? = nil) {
        self.titleId = titleId
        self.offers = offers
        self.rejected = rejected
        self.suggestion = suggestion
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", offers, rejected, suggestion }
}

/// A playable variant for exactly this client.
public struct Offer: Codable, Sendable, Equatable {
    /// Playable audio track (track number, as the client decodes it).
    public struct Audio: Codable, Sendable, Equatable {
        public var track: Int
        public var codec: AudioCodec
        public var language: String?
        /// Only the contained core is playable.
        public var viaCore: Bool?
        /// Track from another file (original or audio file), same time base.
        public var fileId: String?
        /// Playback URL of this other file.
        public var url: String?

        public init(track: Int, codec: AudioCodec, language: String? = nil, viaCore: Bool? = nil, fileId: String? = nil,
                    url: String? = nil) {
            self.track = track
            self.codec = codec
            self.language = language
            self.viaCore = viaCore
            self.fileId = fileId
            self.url = url
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case track, codec, language, viaCore = "via_core", fileId = "file_id", url
        }
    }

    public struct Subtitle: Codable, Sendable, Equatable {
        public var track: Int
        public var language: String?
        public var method: SubtitleGone
        public var forced: Bool?
        public var sdh: Bool?
        /// Subtitle file next to the movie (name), like `SubtitleTrack.file`; track number from 10001.
        public var file: String?

        public init(track: Int, language: String? = nil, method: SubtitleGone, forced: Bool? = nil, sdh: Bool? = nil, file: String? = nil) {
            self.track = track
            self.language = language
            self.method = method
            self.forced = forced
            self.sdh = sdh
            self.file = file
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case track, language, method = "mode", forced, sdh, file }
    }

    public var rank: Int
    public var kind: OfferKind
    public var fileId: String
    public var locationId: String?
    /// Playback URL including `access`.
    public var url: String
    public var proto: PlaybackMethod
    public var container: Container?
    public var videoCodec: VideoCodec?
    public var hdrEffective: HDR?
    public var audio: [Audio]?
    public var subtitles: [Subtitle]?
    public var bitrate: Int?
    /// Frame rate of the variant.
    public var frameRate: Double?
    public var suitability: Suitability
    public var limitations: [Reason]?
    public var playlist: Int?

    public init(rank: Int, kind: OfferKind, fileId: String, locationId: String? = nil, url: String,
                proto: PlaybackMethod, container: Container? = nil, videoCodec: VideoCodec? = nil, hdrEffective: HDR? = nil,
                audio: [Audio]? = nil, subtitles: [Subtitle]? = nil, bitrate: Int? = nil, frameRate: Double? = nil,
                suitability: Suitability, limitations: [Reason]? = nil, playlist: Int? = nil) {
        self.rank = rank
        self.kind = kind
        self.fileId = fileId
        self.locationId = locationId
        self.url = url
        self.proto = proto
        self.container = container
        self.videoCodec = videoCodec
        self.hdrEffective = hdrEffective
        self.audio = audio
        self.subtitles = subtitles
        self.bitrate = bitrate
        self.frameRate = frameRate
        self.suitability = suitability
        self.limitations = limitations
        self.playlist = playlist
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case rank, kind, fileId = "file_id", locationId = "location_id", url, proto = "protocol", container
        case videoCodec = "video_codec", hdrEffective = "hdr_effective", audio, subtitles, bitrate, frameRate = "frame_rate", suitability
        case limitations, playlist
    }
}

/// Reason for a rejection or limitation.
public struct Reason: Codable, Sendable, Equatable {
    public var code: ReasonCode
    public var text: String
    /// Message code for `text` (finer than `code`) and its values (Message.swift). A `hint` of the
    /// rule appears only in `text`, not in the values.
    public var textCode: String?
    public var textValues: [String: JSONValue]?
    /// Index in `capabilities.rules` if the reason arises only from this rule.
    public var rule: Int?

    public init(code: ReasonCode, text: String, rule: Int? = nil, textCode: String? = nil, textValues: [String: JSONValue]? = nil) {
        self.code = code
        self.text = text
        self.rule = rule
        self.textCode = textCode
        self.textValues = textValues
    }

    public init(code: ReasonCode, _ m: Message, rule: Int? = nil) {
        self.init(code: code, text: m.text, rule: rule, textCode: m.code, textValues: m.valuesOrNil)
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case code, text, textCode = "text_code", textValues = "text_values", rule }
}
