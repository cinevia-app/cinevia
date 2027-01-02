// Open enumerations for the `enum` lists in protocol/openapi.yaml.
// The test `enumsComplete` compares `known` with the description.

/// Permission of a token (schema `Permission`).
public struct Permission: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let read: Self = "read"
    public static let play: Self = "play"
    public static let control: Self = "control"
    public static let maintain: Self = "maintain"
    public static let convert: Self = "convert"
    public static let manage: Self = "manage"
    /// Only `GET /metrics` (Prometheus; server session 24).
    public static let measure: Self = "measure"

    /// Invite someone to watch from away (`POST /invitations`), nothing else; granted per device by whoever has `manage`.
    public static let invite: Self = "invite"

    public static let known: [Self] = [.read, .play, .control, .maintain, .convert, .manage, .measure, .invite]
}

/// Optional part of the protocol (`ServerInfo.extensions`).
public struct Extension: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let hlsRemux: Self = "hls_remux"
    public static let discImageContent: Self = "disc_image_content"
    public static let subtitleImages: Self = "subtitle_images"
    public static let subtitleWebvttOcr: Self = "subtitle_webvtt_ocr"
    public static let federation: Self = "federation"
    public static let converter: Self = "converter"
    public static let mcp: Self = "mcp"
    public static let dlna: Self = "dlna"

    // Operations and fields added since 0.2.0 (server session 38, 1.0.0 checklist section 4): if the name is listed
    // here, the server supports them; a client does not have to guess from a `404`.
    /// `GET /sources/{id}/findings`.
    public static let findings: Self = "findings"
    /// `GET /update`, `POST /update/check`, `POST /update/install`.
    public static let update: Self = "update"
    /// `POST /sources`, `DELETE /sources/{id}` without a restart.
    public static let sourcesRuntime: Self = "sources_runtime"
    /// `POST /setup`, `GET /setup/drives`, field `setup` in `/server` and `/health`.
    public static let setup: Self = "setup"
    /// Field `tech.playlist.angle` (camera angles of Blu-ray and DVD).
    public static let angle: Self = "angle"
    /// Field `match_reason` in the search.
    public static let matchReason: Self = "match_reason"
    /// `GET /health` without a token.
    public static let health: Self = "health"
    /// `GET /metrics` (permission `measure`).
    public static let metrics: Self = "metrics"
    /// `GET /pairing` (waiting pairings with code, permission `manage`).
    public static let pairingWaiting: Self = "pairing_waiting"
    /// Event `server.restart_announced`, `despite_stream` and step `wait` during install (server session 42).
    public static let restartAnnouncement: Self = "restart_announcement"
    /// HLS remux for Blu-ray and UHD disc images too, alongside `disc_image_content`: negotiation also offers `kind: remux`
    /// for a variant in `.iso`/`.img` when the client supports HLS (server task 69).
    public static let hlsDiscImage: Self = "hls_disc_image"
    /// Companion audio (server task 70): audio tracks from an audio file of the converter (`tech.audio[].file_id`,
    /// `Offer.audio[].file_id`/`url`, HLS renditions `a2000n`), `capabilities.audio_limited`.
    public static let companionAudio: Self = "companion_audio"
    /// Approval on the server (`POST /pairing/{id}/approve`, fields `identifier`, `approved`, `code` in `PairingProcess`;
    /// server session 86): a device polls `GET /pairing/{id}` and confirms by itself as soon as `code` is present.
    public static let pairingApproval: Self = "pairing_approval"
    /// Devices away from home can be invited (`/invitations`); only if the server has a port and an address for it.
    public static let invitations: Self = "invitations"
    /// Kids area (`/kids…`, `Profile.child`), off until a parent PIN is set.
    public static let kidsArea: Self = "kids_area"

    public static let known: [Self] = [.hlsRemux, .discImageContent, .subtitleImages, .subtitleWebvttOcr, .federation, .converter, .mcp, .dlna,
                                         .findings, .update, .sourcesRuntime, .setup, .angle, .matchReason,
                                         .health, .metrics, .pairingWaiting, .restartAnnouncement, .hlsDiscImage, .companionAudio, .pairingApproval,
                                         .invitations, .kidsArea]
    /// What `cinevia-server` reports from 0.3.0 on besides the base parts (added since 0.2.0).
    public static let since020: [Self] = [.findings, .update, .sourcesRuntime, .setup, .angle, .matchReason,
                                         .health, .metrics, .pairingWaiting, .restartAnnouncement, .hlsDiscImage, .companionAudio, .pairingApproval]
}

/// `PairingProcess.status`.
public struct PairingStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let waiting: Self = "waiting"
    public static let paired: Self = "paired"
    public static let expired: Self = "expired"
    public static let discarded: Self = "discarded"

    public static let known: [Self] = [.waiting, .paired, .expired, .discarded]
}

/// Status of a title's identity.
public struct MatchStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let confirmed: Self = "confirmed"
    public static let suggestion: Self = "suggestion"
    public static let open: Self = "open"

    public static let known: [Self] = [.confirmed, .suggestion, .open]
}

/// Movie, series episode or extra.
public struct TitleKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let movie: Self = "movie"
    public static let episode: Self = "episode"
    public static let extra: Self = "extra"

    public static let known: [Self] = [.movie, .episode, .extra]
}

/// Stage an identity or a piece of evidence comes from (`Identity.origin`, `Evidence.source`).
public struct Origin: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let existing: Self = "existing"
    public static let sidecar: Self = "sidecar"
    public static let disc: Self = "disc"
    public static let tmdb: Self = "tmdb"
    public static let wikidata: Self = "wikidata"
    public static let nfo: Self = "nfo"
    public static let filename: Self = "filename"
    public static let user: Self = "user"

    public static let known: [Self] = [.existing, .sidecar, .disc, .tmdb, .wikidata, .nfo, .filename, .user]
}

/// What a piece of evidence compares (`Evidence.field`).
public struct EvidenceField: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let title: Self = "title"
    public static let year: Self = "year"
    public static let runtime: Self = "runtime"
    public static let director: Self = "director"
    public static let poster: Self = "poster"
    public static let discTitle: Self = "disc_title"
    public static let discId: Self = "disc_id"
    public static let episode: Self = "episode"
    /// Note from `PUT /titles/{id}/identity` (source `user`).
    public static let note: Self = "note"

    public static let known: [Self] = [.title, .year, .runtime, .director, .poster, .discTitle, .discId, .episode, .note]
}

/// Kind of a file.
public struct FileKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let mkv: Self = "mkv"
    public static let iso: Self = "iso"
    public static let img: Self = "img"
    public static let bdmvFolder: Self = "bdmv_folder"
    public static let videoTsFolder: Self = "video_ts_folder"
    public static let mp4: Self = "mp4"
    public static let m2ts: Self = "m2ts"

    public static let mka: Self = "mka"

    public static let known: [Self] = [.mkv, .iso, .img, .bdmvFolder, .videoTsFolder, .mp4, .m2ts, .mka]
}

/// Rough kind of a file by its suffix (`GET /sources/{id}/content`); `FileKind` is the container kind of a variant.
public struct MediaKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let video: Self = "video"
    public static let discImage: Self = "disc_image"
    public static let audio: Self = "audio"
    public static let subtitles: Self = "subtitles"
    public static let other: Self = "other"

    public static let known: [Self] = [.video, .discImage, .audio, .subtitles, .other]
}

/// `File.role`.
public struct FileRole: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let original: Self = "original"
    public static let conversion: Self = "conversion"
    /// Audio file of the companion audio (server task 70): audio only, belongs to `derived_from`, never appears as a
    /// variant of its own in `/titles/{id}/variants`, only via `tech.audio[].file_id` of the variant.
    public static let companionAudio: Self = "companion_audio"

    public static let known: [Self] = [.original, .conversion, .companionAudio]
}

/// Container of a stream.
public struct Container: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let mkv: Self = "mkv"
    public static let m2ts: Self = "m2ts"
    public static let mpegPs: Self = "mpeg_ps"
    public static let iso: Self = "iso"
    public static let img: Self = "img"
    public static let mp4: Self = "mp4"
    public static let hls: Self = "hls"
    /// Audio-only file (Matroska without video): companion audio, server task 70.
    public static let mka: Self = "mka"

    public static let known: [Self] = [.mkv, .m2ts, .mpegPs, .iso, .img, .mp4, .hls, .mka]
}

/// Video codec.
public struct VideoCodec: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let hevc: Self = "hevc"
    public static let h264: Self = "h264"
    public static let mpeg2: Self = "mpeg2"
    public static let vc1: Self = "vc1"
    public static let av1: Self = "av1"

    public static let known: [Self] = [.hevc, .h264, .mpeg2, .vc1, .av1]
}

/// HDR format.
public struct HDR: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let sdr: Self = "sdr"
    public static let hdr10: Self = "hdr10"
    public static let hdr10plus: Self = "hdr10plus"
    public static let hlg: Self = "hlg"
    public static let dv5: Self = "dv5"
    public static let dv7: Self = "dv7"
    public static let dv8: Self = "dv8"

    public static let known: [Self] = [.sdr, .hdr10, .hdr10plus, .hlg, .dv5, .dv7, .dv8]
}

/// Audio codec.
public struct AudioCodec: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let ac3: Self = "ac3"
    public static let eac3: Self = "eac3"
    public static let dts: Self = "dts"
    public static let dtshd: Self = "dtshd"
    public static let truehd: Self = "truehd"
    public static let pcm: Self = "pcm"
    public static let aac: Self = "aac"
    public static let mp2: Self = "mp2"
    public static let flac: Self = "flac"
    public static let alac: Self = "alac"
    public static let opus: Self = "opus"

    public static let known: [Self] = [.ac3, .eac3, .dts, .dtshd, .truehd, .pcm, .aac, .mp2, .flac, .alac, .opus]
}

/// Format of a subtitle track.
public struct SubtitleFormat: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let pgs: Self = "pgs"
    public static let vobsub: Self = "vobsub"
    public static let webvtt: Self = "webvtt"
    public static let srt: Self = "srt"
    public static let ass: Self = "ass"
    public static let tx3g: Self = "tx3g"

    public static let known: [Self] = [.pgs, .vobsub, .webvtt, .srt, .ass, .tx3g]
}

/// What `/subtitles/{track}` returns for a track (`SubtitleTrack.offered`).
public struct SubtitleOutput: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let webvtt: Self = "webvtt"
    public static let images: Self = "images"
    public static let raw: Self = "raw"

    public static let known: [Self] = [.webvtt, .images, .raw]
}

/// `Source.kind`.
public struct SourcesKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let local: Self = "local"
    public static let nfsMount: Self = "nfs_mount"
    public static let smbMount: Self = "smb_mount"
    public static let serverFederation: Self = "server_federation"

    public static let known: [Self] = [.local, .nfsMount, .smbMount, .serverFederation]
}

/// What a link in a source points to (`SourceLink.kind`).
public struct SourceLinkKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let folder: Self = "folder"
    public static let file: Self = "file"

    public static let known: [Self] = [.folder, .file]
}

/// Why the files of a folder stay although a scan did not find them (`KeptFiles.reason`).
public struct KeptFilesReason: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// A disk was mounted here and is missing now.
    public static let notMounted: Self = "not_mounted"
    /// The folder had files and is completely empty: disk missing, or everything deleted.
    public static let empty: Self = "empty"
    /// The server cannot read the folder (permissions, read error).
    public static let unreadable: Self = "unreadable"

    public static let known: [Self] = [.notMounted, .empty, .unreadable]
}

/// Why the server does not follow a link in a source (`SourceLink.reason`).
public struct SourceLinkReason: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Target outside all sources, and links to the outside are turned off.
    public static let outside: Self = "outside"
    /// Target is the server's data directory or a system folder.
    public static let locked: Self = "locked"
    /// The link is owned neither by root nor by the server's user nor by the owner of the source folder.
    public static let foreignOwner: Self = "foreign_owner"
    /// Target is the folder itself or one above it.
    public static let loop: Self = "loop"
    /// The target is currently missing; the files behind it stay in the catalog.
    public static let targetMissing: Self = "target_missing"

    public static let known: [Self] = [.outside, .locked, .foreignOwner, .loop, .targetMissing]
}

/// Kind of a device.
public struct DeviceKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let tv: Self = "tv"
    public static let phone: Self = "phone"
    public static let tablet: Self = "tablet"
    public static let computer: Self = "computer"
    public static let web: Self = "web"
    public static let script: Self = "script"

    public static let known: [Self] = [.tv, .phone, .tablet, .computer, .web, .script]
}

/// `Device.status`.
public struct DeviceStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let paired: Self = "paired"
    public static let unpaired: Self = "unpaired"

    public static let known: [Self] = [.paired, .unpaired]
}

/// `PlaybackState.status`.
public struct PlaybackStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let empty: Self = "empty"
    public static let loading: Self = "loading"
    public static let playing: Self = "playing"
    public static let paused: Self = "paused"
    public static let finished: Self = "finished"
    public static let failure: Self = "error"

    public static let known: [Self] = [.empty, .loading, .playing, .paused, .finished, .failure]
}

/// `ControlCommand.command`.
public struct DeviceCommand: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let pause: Self = "pause"
    public static let next: Self = "next"
    public static let stop: Self = "stop"
    public static let jump: Self = "jump"
    public static let relative: Self = "relative"
    public static let chapters: Self = "chapters"
    public static let audioTrack: Self = "audio_track"
    public static let subtitles: Self = "subtitles"
    public static let volume: Self = "volume"

    public static let known: [Self] = [.pause, .next, .stop, .jump, .relative, .chapters, .audioTrack, .subtitles, .volume]
}

/// `NegotiateResponse.suggestion.action`.
public struct SuggestionAction: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let requestConversion: Self = "request_conversion"
    public static let checkSource: Self = "check_source"

    public static let requestSmoothing: Self = "request_smoothing"

    public static let known: [Self] = [.requestConversion, .requestSmoothing, .checkSource]
}

/// `Offer.kind`.
public struct OfferKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let original: Self = "original"
    public static let discImageContent: Self = "disc_image_content"
    public static let remux: Self = "remux"
    public static let conversion: Self = "conversion"

    public static let known: [Self] = [.original, .discImageContent, .remux, .conversion]
}

/// `Offer.protocol`: range requests on the file, or HLS.
public struct PlaybackMethod: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let range: Self = "range"
    public static let hls: Self = "hls"

    public static let known: [Self] = [.range, .hls]
}

/// How a subtitle reaches the client (`Offer.subtitles[].route`).
public struct SubtitleGone: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let embedded: Self = "embedded"
    public static let webvtt: Self = "webvtt"
    public static let images: Self = "images"
    /// Original subtitle file via `/subtitles/{track}?format=raw` (SRT, ASS/SSA), since server session 40.
    public static let file: Self = "file"

    public static let known: [Self] = [.embedded, .webvtt, .images, .file]
}

/// `Offer.suitability`.
public struct Suitability: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let full: Self = "full"
    public static let limited: Self = "limited"

    public static let known: [Self] = [.full, .limited]
}

/// Kind of a job.
public struct JobKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let scan: Self = "scan"
    public static let `import`: Self = "import"
    public static let enrichment: Self = "enrichment"
    public static let conversion: Self = "conversion"
    public static let checksum: Self = "checksum"

    public static let smooth: Self = "smooth"
    public static let convertAudio: Self = "convert_audio"
    /// Convert the video of a DVD (MPEG-2) to H.264 (server session 15, docs/converter.md 9).
    public static let convertVideo: Self = "convert_video"
    /// A frame at 10 % of a DVD title's runtime (600 px wide, JPEG) as a fallback poster when
    /// Wikidata/TMDB have none (server session 22, docs/converter.md 10).
    public static let thumbnail: Self = "thumbnail"
    /// Image subtitle track (PGS, VobSub) via OCR as a WebVTT draft (server session 34, docs/converter.md 11). Only
    /// described: the server does not accept the kind yet, the converter does not know it yet.
    public static let recognizeSubtitles: Self = "recognize_subtitles"
    /// Still from the title's own variant as backdrop (landscape, at most 1920 wide, JPEG) when the lookup has
    /// none (server session 73, docs/converter.md 12). The server creates it by itself at night.
    public static let backdrop: Self = "backdrop_image"

    public static let known: [Self] = [.scan, .`import`, .enrichment, .conversion, .smooth, .convertAudio, .convertVideo, .thumbnail, .checksum,
                                         .recognizeSubtitles, .backdrop]
}

/// Status of a job.
public struct JobStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let waiting: Self = "waiting"
    public static let running: Self = "running"
    public static let done: Self = "done"
    public static let failure: Self = "error"
    public static let canceled: Self = "canceled"

    public static let known: [Self] = [.waiting, .running, .done, .failure, .canceled]
}

/// `TitleSummary.conversion` and filter `conversion` of `GET /titles` (server session 16): status of the
/// conversion of a DVD variant to H.264 (`convert_video`). Without a value the title has no DVD variant.
public struct ConversionStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// DVD variant with MPEG-2, not converted yet and no open job.
    public static let possible: Self = "possible"
    /// A `convert_video` job is waiting.
    public static let waiting: Self = "waiting"
    /// A `convert_video` job is running.
    public static let running: Self = "running"
    /// A `conversion` variant (H.264) exists.
    public static let done: Self = "done"

    public static let known: [Self] = [.possible, .waiting, .running, .done]
}

/// `Event.type`.
public struct EventType: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let scanStarted: Self = "scan.started"
    public static let scanProgress: Self = "scan.progress"
    public static let scanFinished: Self = "scan.finished"
    public static let titleNew: Self = "title.new"
    public static let titleChanged: Self = "title.changed"
    public static let titleRemoved: Self = "title.removed"
    public static let matchingChanged: Self = "match.changed"
    public static let sourceReachable: Self = "source.reachable"
    public static let sourceUnreachable: Self = "source.unreachable"
    public static let deviceConnected: Self = "device.connected"
    public static let deviceDisconnected: Self = "device.disconnected"
    public static let deviceCommand: Self = "device.command"
    public static let playbackState: Self = "playback.state"
    public static let progressChanged: Self = "progress.changed"
    public static let offsetChanged: Self = "offset.changed"
    public static let listChanged: Self = "list.changed"
    public static let profileChanged: Self = "profile.changed"
    public static let jobChanged: Self = "job.changed"
    public static let streamGap: Self = "stream.gap"

    public static let jobDone: Self = "job.done"
    /// Self-update: new version, progress, end (server session 32); only to `manage`.
    public static let updateChanged: Self = "update.changed"
    /// The server restarts in `seconds` (`RestartAnnouncement`, server session 42); to all streams.
    public static let serverRestartAnnounced: Self = "server.restart_announced"
    /// The announced restart does not happen (the install failed): `{reason}`.
    public static let serverRestartCanceled: Self = "server.restart_canceled"

    public static let known: [Self] = [.scanStarted, .scanProgress, .scanFinished, .titleNew, .titleChanged, .titleRemoved, .matchingChanged, .sourceReachable, .sourceUnreachable, .deviceConnected, .deviceDisconnected, .deviceCommand, .playbackState, .progressChanged, .offsetChanged, .listChanged, .profileChanged, .jobChanged, .jobDone, .streamGap, .updateChanged, .serverRestartAnnounced, .serverRestartCanceled]
}

/// Stable code in `Problem.code` (list of the examples in openapi.yaml; the server may send others).
public struct ErrorCode: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let invalidRequest: Self = "invalid_request"
    public static let notRegistered: Self = "not_authenticated"
    public static let originRejected: Self = "origin_rejected"
    public static let permissionMissing: Self = "permission_missing"
    public static let notFound: Self = "not_found"
    public static let titleLocked: Self = "title_locked"
    public static let etagStale: Self = "etag_stale"
    public static let deviceUnreachable: Self = "device_unreachable"
    public static let sourceUnreachable: Self = "source_unreachable"
    public static let scanRunning: Self = "scan_running"
    public static let progressStale: Self = "progress_stale"
    public static let pairingExpired: Self = "pairing_expired"
    public static let codeWrong: Self = "code_wrong"
    public static let notSupported: Self = "not_supported"
    public static let formatNotAvailable: Self = "format_not_available"
    /// Image subtitles from the stream (disc image, M2TS, MPEG-PS) are still being read (503, `Retry-After`).
    public static let subtitleBeingRead: Self = "subtitle_being_read"
    public static let methodNotAllowed: Self = "method_not_allowed"
    public static let rangeUnsatisfiable: Self = "range_unsatisfiable"
    public static let fileUnreadable: Self = "file_unreadable"
    /// File is missing at its path, ingest after a change in the folder is pending (503, `Retry-After`): maybe only moved.
    public static let fileMoving: Self = "file_moving"
    public static let tooManyRequests: Self = "too_many_requests"
    public static let internalValue: Self = "internal"

    public static let variantPresent: Self = "variant_present"
    /// Job is not (or no longer) assigned to this converter.
    public static let jobNotAssigned: Self = "job_not_assigned"
    /// Job was taken away from the converter because it did not confirm receipt in time (`confirm_receipt`,
    /// server session 52); it should stop working on it, the job is reassigned.
    public static let jobReassigned: Self = "job_reassigned"
    /// Job is `done`, `error` or `canceled`.
    public static let jobFinished: Self = "job_finished"
    /// `POST /jobs/{id}/retry` while `waiting`, `running` or `done` (409).
    public static let jobNotRetryable: Self = "job_not_retryable"
    /// `POST /setup` when a token with `manage` already exists (409, server session 31).
    public static let alreadySetUp: Self = "already_set_up"
    /// `POST /setup` from outside the local network (403).
    public static let onlyLocalNetwork: Self = "only_local_network"
    /// `POST /update/install`: this version is not offered (409, server session 32).
    public static let noUpdate: Self = "no_update"
    /// `POST /update/install` while a run is in progress (409).
    public static let updateRunning: Self = "update_running"
    /// `POST /update/install` without `despite_stream`: the server already waited in vain for the streams to end,
    /// and one is still running (409, server session 42).
    public static let streamRunning: Self = "stream_running"
    /// `GET /update/channel/certificate`, `PUT .../trust`: channel unreachable (502, server session 53).
    public static let channelUnreachable: Self = "channel_unreachable"
    /// Channel with `http://`: no certificate (409).
    public static let channelWithoutTls: Self = "channel_without_tls"
    /// Trust in the channel is set in the configuration (409).
    public static let channelTrustConfiguration: Self = "channel_trust_configuration"
    /// The channel now shows a different key than the confirmed one (409, nothing stored).
    public static let channelFingerprintMismatch: Self = "channel_fingerprint_mismatch"
    /// `POST /sources`: folder lies inside a source or contains one (409).
    public static let sourceOverlap: Self = "source_overlap"
    /// `DELETE /sources/{id}` for a source from the configuration (409).
    public static let sourceFixed: Self = "source_fixed"
    /// `POST /review/duplicates`: year, TMDB or Wikidata ID contradict each other, or not a movie.
    public static let notCompatible: Self = "not_compatible"
    /// `POST /me/renew` with a token that was already renewed (409).
    public static let tokenRenewed: Self = "token_renewed"
    /// Title or stream above the age rating of the active profile (403).
    public static let ageRating: Self = "age_rating"
    /// Profile switch with a wrong or missing PIN (403).
    public static let pinWrong: Self = "pin_wrong"
    /// The default profile cannot be deleted (409).
    public static let profileStandard: Self = "profile_default"
    /// The kids area is switched off (409).
    public static let kidsAreaOff: Self = "kids_area_off"
    /// Unlock with the parent PIN first (403).
    public static let parentPinNeeded: Self = "parent_pin_needed"
    /// The time rules of the child do not allow playing now (403).
    public static let kidsTimeOver: Self = "kids_time_over"
    /// Exceptions for today need time rules that are on (409).
    public static let kidsTimesOff: Self = "kids_times_off"

    public static let known: [Self] = [.invalidRequest, .notRegistered, .originRejected, .permissionMissing, .notFound, .titleLocked, .etagStale, .deviceUnreachable, .sourceUnreachable, .scanRunning, .progressStale, .pairingExpired, .codeWrong, .notSupported, .formatNotAvailable, .subtitleBeingRead, .methodNotAllowed, .rangeUnsatisfiable, .fileUnreadable, .fileMoving, .tooManyRequests, .variantPresent, .jobNotAssigned, .jobReassigned, .jobFinished, .jobNotRetryable, .alreadySetUp, .onlyLocalNetwork, .noUpdate, .updateRunning, .streamRunning, .channelUnreachable, .channelWithoutTls, .channelTrustConfiguration, .channelFingerprintMismatch, .sourceOverlap, .sourceFixed, .notCompatible, .tokenRenewed, .ageRating, .pinWrong, .profileStandard, .kidsAreaOff, .parentPinNeeded, .kidsTimeOver, .kidsTimesOff, .internalValue]
}

/// Code of a reason during negotiation (`Reason.code`, list of the examples).
public struct ReasonCode: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let container: Self = "container"
    public static let videoCodec: Self = "video_codec"
    public static let hdr: Self = "hdr"
    public static let hdrFallback: Self = "hdr_fallback"
    public static let audioCodec: Self = "audio_codec"
    public static let audioOnlyCore: Self = "audio_only_core"
    public static let language: Self = "language"
    public static let bitrate: Self = "bitrate"
    public static let resolution: Self = "resolution"
    public static let sourceOffline: Self = "source_offline"
    public static let subtitles: Self = "subtitles"

    public static let frameRate: Self = "frame_rate"
    public static let known: [Self] = [.container, .videoCodec, .hdr, .hdrFallback, .audioCodec, .audioOnlyCore, .language, .bitrate, .resolution, .frameRate, .sourceOffline, .subtitles]
}

/// `Tech.disc_format`: disc format that `playlist` does not tell; for files from the name ("... HD DVD.mkv").
public struct DiscFormat: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let hddvd: Self = "hddvd"

    public static let known: [Self] = [.hddvd]
}

/// `File.origin`: produced by the converter, or original.
public struct FileOrigin: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let original: Self = "original"
    public static let converter: Self = "converter"

    public static let known: [Self] = [.original, .converter]
}

/// `Capabilities.frame_rate_smoothing`: how a client wants motion smoothing.
public struct Smoothing: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let live: Self = "live"
    public static let upfront: Self = "upfront"
    public static let none: Self = "none"

    public static let known: [Self] = [.live, .upfront, .none]
}

/// Setup status in `GET /server` and `GET /health` (server session 31): `open` as long as there is
/// no token with `manage` (`POST /setup` creates the first one), then `done`.
public struct Setup: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let open: Self = "open"
    public static let done: Self = "done"

    public static let known: [Self] = [.open, .done]
}

/// Why `GET /health` reports `limited` (server session 31).
public struct HealthReason: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let spaceLow: Self = "space_low"
    public static let backupSpaceLow: Self = "backup_space_low"
    public static let restartAfterCrash: Self = "restart_after_crash"
    /// A converter checks in that lacks a tool (`ffmpeg`), server session 33: playback works, converting audio,
    /// DVDs and thumbnails does not.
    public static let converterWithoutTool: Self = "converter_without_tool"
    /// The dry run restoring the newest backup failed (`backup_checked`, server session 44):
    /// the server is running, but this backup is not usable for a restore.
    public static let backupNotRestorable: Self = "backup_not_restorable"

    public static let known: [Self] = [.spaceLow, .backupSpaceLow, .restartAfterCrash, .converterWithoutTool, .backupNotRestorable]
}
