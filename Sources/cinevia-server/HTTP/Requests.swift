import CineviaCore
import CineviaMCP
import CineviaProtocol
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix

/// What every connection needs.
struct Services: Sendable {
    /// Failed attempts when switching profiles with a PIN (Requests+Profile.swift).
    var pinLock = PinLock()
    /// Kids area: tokens unlocked with the parent PIN (Requests+Kids.swift).
    let kidsUnlocks = KidsUnlocks()
    let catalog: Catalog
    let access: AccessGrant
    let pairings: Pairings
    let pool: NIOThreadPool
    let logger: Logger
    let blockSize: Int
    let readAhead: Int
    /// Display name for `/server`.
    let name: String
    /// SHA-256 of the certificate, hex with colons; nil without TLS.
    let fingerprint: String?
    /// SHA-256 of the public key (SPKI), Base64; this is what clients pin (docs/offen.md 8).
    let keyFingerprint: String?
    let pairingOpen: Bool
    let events: Events
    /// Long polling of `POST /jobs/claim` in seconds (spec: up to 30).
    var claimWait: Int = 30
    /// Heartbeat in the event stream (spec: every 20 seconds).
    var heartbeatSeconds: Int64 = 20
    let bufferLevel = BufferLevel()
    let control = Control()
    /// Indexes for the HLS remux (cues, codec details); the most recently used are kept first.
    let hls = HLS.Store()
    /// Audio tracks of the companion audio files for the HLS remux (server task 70).
    let companionStore = HLS.CompanionStore()
    /// What running HLS segment requests hold (per connection at most `readAhead` plus the read window).
    let hlsSegments = HLSSegmentStatus()
    /// Warmup per HLS stream: priority and read-ahead for the first segments (HLS/HLS+Warmup.swift, server session 46).
    let warmup = Warmup()
    /// Most recently read subtitle tracks for `/subtitles/{track}`.
    var subtitles = Subtitle.Store()
    /// Most recently delivered subtitle images (PNG) for `/subtitles/{track}/images/{number}`.
    let subtitleImages = BitmapSubtitle.Images()
    /// Subtitle files read next to the movie for the HLS remux (`s<n>.m3u8`, server session 39).
    let subtitleFiles = SubtitleFiles.Store()
    /// `/mcp`; nil = off.
    var mcp: StreamableHTTPTransport?
    /// Cache for lookup and posters; nil = lookup off.
    var store: Store?
    /// Lookup (for the first check for a logo at TMDB, server session 73); nil without lookup.
    var lookup: Lookup?
    /// Folder of the browser client for `/web/`; nil = none.
    var webFolder: String?
    var cors = Cors()
    /// Key of the command line on the server (`<data>/place.key`); nil = none (tests, file not writable).
    var placeKey: String?
    /// Opened disc images for `/content` (read the file system once, not per range request).
    let discImages = DiscImageStore()
    /// Limits per client and idle time (configuration `connectionsPerClient`, `idleSeconds`).
    var connections = Connections()
    /// Failed attempts and requests per source address during pairing.
    var attemptLimit = AttemptLimit()
    /// Invitations for devices away from home (Requests+Invitations.swift).
    var invitations = Invitations()
    /// Access from the internet, switched at runtime (AwayAccess.swift).
    let away = AwayAccess()
    /// Addresses for invitations; nil = away port off.
    var awayPlace: AwayPlace? { get { away.place } nonmutating set { away.place = newValue } }
    /// Check from outside whether the router lets the away port through (Requests+Away.swift).
    var awayCheck: AwayChecker { get { away.checker } nonmutating set { away.checker = newValue } }
    /// Limit for the away port; nil = none, always nil at home.
    var uploadLimit: UploadLimit?
    /// Connections per token, for revocation.
    let openChannels = OpenChannels()
    let strangerLog = StrangerLog()
    /// Audit log (file `audit.jsonl` in the data directory, `GET /audit`).
    var audit = Audit()
    /// Lifetime of new tokens after pairing and renewal (seconds); nil = no expiry.
    var tokenRuntime: Int64?
    /// Request limit per token and per connection for catalog routes; nil = off (tests).
    var requestLimit: RequestLimit?
    /// Loadavg, iowait, duration of the last catalog query and media requests (`GET /server`, `last`).
    let last = LoadStatus()
    /// High load on the machine (Background.swift); nil on macOS and in tests.
    var loadPressure: LoadPressure?
    /// `GET/PATCH /settings`; nil = route answers 404.
    var settings: SettingsStore?
    /// Sources at runtime (`POST /sources`, `DELETE /sources/{id}`); nil = only those from the configuration.
    var sourceManagement: SourceManagement?
    /// Additional folders for `GET /setup/drives` (configuration `setupSearchPlaces`).
    var setupSearchPlaces: [String] = []
    /// Space in the data folder and at the backups (self-protection); nil in tests without it.
    var spaceWatch: SpaceWatch?
    /// Self-update (Update/Updater.swift); nil: channel off.
    var updater: Updater?
    /// The previous run ended without a clean shutdown (crash marker): `GET /health` reports it for one hour.
    var crashBefore = false
    /// Counters for `GET /metrics` and uptime for `GET /health`.
    let measuredValues = MeasuredValues()
    /// Performance check (Performance/PerformanceService.swift).
    var performance = PerformanceService()

    /// Is a stream running right now (media request or delivered block in the last 20 s)?
    func streamRunning() -> Bool {
        last.streamRunning() || RequestLimit.clock() - bufferLevel.last < LoadStatus.streamTail
    }

    /// Is someone watching right now? Like `streamRunning`, but without what converters fetch.
    func playbackRunning() -> Bool {
        last.playbackRunning() || RequestLimit.clock() - bufferLevel.playback < LoadStatus.streamTail
    }

    /// What `streamRunning` currently points to, for the log: the last media request, otherwise a running delivery.
    func streamWho() -> String? {
        last.streamWho() ?? (RequestLimit.clock() - bufferLevel.last < LoadStatus.streamTail ? "running delivery, \(bufferLevel.current) bytes in the buffer" : nil)
    }
}

/// Paths of the API under `/api/v2` and who may call them.
enum ApprovalReference { case title(Int64), file(Int64), series(String), job(Int64) }

enum Target: Equatable {
    case server
    /// `GET /health` (without token) and `GET /metrics` (permission `measure`; server session 24)
    case health
    case metrics
    case pairing
    case pairingProcess(String)
    case pairingConfirm(String)
    case pairingApprove(String)
    /// `GET`/`POST /invitations`, `DELETE /invitations/{id}`, `POST /invitations/challenge` and `/redeem`
    case invitations
    case invitation(String)
    case invitationApprove(String)
    case invitationChallenge
    case invitationRedeem
    /// `GET`, `PATCH /away`, `POST /away/check`
    case away
    case awayCheck
    /// `/performance…` (Requests+Performance.swift)
    case performanceMachine
    case performanceRuns
    case performanceRun(String)
    case performanceDisks(String)
    case performanceMemory(String)
    case performanceFilm(String)
    case performanceReports
    case tokens
    case token(String)
    case titleList
    case genres
    case series
    case seriesEpisodes(String)
    /// `/series/{id}/images/{kind}`
    case seriesImage(String, String)
    case title(String)
    case identity(String)
    case variants(String)
    case image(String, String)
    /// `/titles/{id}/candidates/{candidate}/image` (server session 54)
    case candidateImage(String, String)
    case checkReports(String)
    case file(String)
    case stream(String)
    /// File or folder in the disc image; the inner path decoded, folders end in `/` (or empty).
    case content(String, String)
    /// `/files/{id}/title-stream`: clips of the playlist or cells of the DVD title as one file
    case titleStream(String)
    case chapters(String)
    /// `/files/{id}/offset` (audio and subtitle offset)
    case offset(String)
    case subtitles(String)
    /// `/files/{id}/subtitles/{track}`
    case subtitleTrack(String, String)
    /// `/files/{id}/subtitles/{track}/images/{number}`
    case subtitleImage(String, String, String)
    case hls(String, String)
    case events
    case jobs
    case job(String)
    case claim
    /// `POST /jobs/batch`: one job per title of a list or season (server session 16)
    case batch
    /// `POST /jobs/{id}/retry`: create a finished job (error, canceled) again
    case jobRetry(String)
    /// `POST /jobs/enqueue`: convert_video for all DVD titles with conversion `possible` (server session 18)
    case enqueue
    case progress(String)
    /// Outside the spec: upload the result of the converter (docs/offen.md 20).
    case result(String)
    case devices
    case device(String)
    case devicePlayback(String)
    case deviceCommands(String)
    case deviceState(String)
    /// `/progress` and `/progress/{title_id}` (playback position; not the `progress` of jobs)
    case continueWatching
    case titleProgress(String)
    /// `/lists/{list}` and `/lists/{list}/{title_id}` (lists per account, `Lists`)
    case list(String)
    case listItem(String, String)
    case check
    /// `POST /review/duplicates`
    case duplicates
    /// `GET /me`
    case me
    /// `POST /me/renew`
    case meRenew
    /// `POST /me/away`
    case meAway
    /// `GET`/`POST /profiles`
    case profiles
    /// `GET`/`PATCH`/`DELETE /profiles/{id}`
    case profile(String)
    /// `GET`/`PATCH /kids`
    case kids
    /// `POST`/`DELETE /kids/unlock`
    case kidsUnlock
    /// `GET /kids/unrated`
    case kidsUnrated
    /// `POST /kids/profiles`
    case childProfiles
    /// `PATCH`/`DELETE /kids/profiles/{id}`
    case childProfile(String)
    /// `GET /kids/today`
    case kidsToday
    /// `GET`/`PATCH /kids/profiles/{id}/today`
    case childToday(String)
    /// `GET /kids/profiles/{id}/releases`
    case childReleases(String)
    /// `GET`/`PUT /kids/releases/titles/{id}`
    case titleRelease(String)
    /// `GET`/`PUT /kids/releases/series/{id}`
    case seriesRelease(String)
    /// `GET /audit`
    case audit
    case negotiate
    /// `GET /export`: catalog state for backup and migration (Catalog+Export.swift)
    case export
    /// `GET /sources` and `GET /sources/{id}` (server session 16)
    case sources
    case source(String)
    /// `POST /sources/{id}/cleanup` (server session 20)
    case sourceCleanUp(String)
    /// `POST /sources/{id}/scan` and `GET /sources/{id}/content` (server session 26)
    case sourceScan(String)
    case sourceContent(String)
    /// `GET /sources/{id}/findings` (server session 34)
    case getSourceFindings(String)
    /// `GET/PATCH /settings` and `GET /jobs/overview` (server session 19)
    case settings
    case jobsOverview
    /// `POST /setup` and `GET /setup/drives` (server session 31)
    case setup
    case setupDrives
    /// `GET /update`, `POST /update/check` and `/install` (server session 32)
    case update
    case checkForUpdate
    case installUpdate
    /// `GET /update/channel/certificate`, `PUT`/`DELETE /update/channel/trust` (server session 53)
    case updateChannelCertificate
    case updateChannelTrust
    /// Approval of the stills (server session 73, task 68): `GET /stills`, `GET /stills/{id}/image`,
    /// `POST /stills/{id}/approve`, `POST /stills/{id}/discard`
    case stills
    case stillImage(String)
    case stillApprove(String)
    case stillDiscard(String)

    init?(_ t: [String]) {
        switch (t.count, t.first) {
        case (1, "server"): self = .server
        case (1, "health"): self = .health
        case (1, "metrics"): self = .metrics
        case (1, "setup"): self = .setup
        case (2, "setup") where t[1] == "drives": self = .setupDrives
        case (1, "update"): self = .update
        case (2, "update") where t[1] == "check": self = .checkForUpdate
        case (2, "update") where t[1] == "install": self = .installUpdate
        case (3, "update") where t[1] == "channel" && t[2] == "certificate": self = .updateChannelCertificate
        case (3, "update") where t[1] == "channel" && t[2] == "trust": self = .updateChannelTrust
        case (1, "stills"): self = .stills
        case (3, "stills") where t[2] == "image": self = .stillImage(t[1])
        case (3, "stills") where t[2] == "approve": self = .stillApprove(t[1])
        case (3, "stills") where t[2] == "discard": self = .stillDiscard(t[1])
        case (1, "pairing"): self = .pairing
        case (2, "pairing"): self = .pairingProcess(t[1])
        case (3, "pairing") where t[2] == "confirm": self = .pairingConfirm(t[1])
        case (3, "pairing") where t[2] == "approve": self = .pairingApprove(t[1])
        case (1, "away"): self = .away
        case (2, "away") where t[1] == "check": self = .awayCheck
        case (2, "performance") where t[1] == "machine": self = .performanceMachine
        case (2, "performance") where t[1] == "runs": self = .performanceRuns
        case (2, "performance") where t[1] == "reports": self = .performanceReports
        case (3, "performance") where t[1] == "runs": self = .performanceRun(t[2])
        case (4, "performance") where t[1] == "runs" && t[3] == "disks": self = .performanceDisks(t[2])
        case (4, "performance") where t[1] == "runs" && t[3] == "memory": self = .performanceMemory(t[2])
        case (4, "performance") where t[1] == "runs" && t[3] == "film": self = .performanceFilm(t[2])
        case (1, "invitations"): self = .invitations
        case (2, "invitations") where t[1] == "challenge": self = .invitationChallenge
        case (2, "invitations") where t[1] == "redeem": self = .invitationRedeem
        case (2, "invitations"): self = .invitation(t[1])
        case (3, "invitations") where t[2] == "approve": self = .invitationApprove(t[1])
        case (1, "tokens"): self = .tokens
        case (2, "tokens"): self = .token(t[1])
        case (1, "titles"): self = .titleList
        case (1, "genres"): self = .genres
        case (1, "export"): self = .export
        case (1, "sources"): self = .sources
        case (1, "settings"): self = .settings
        case (2, "sources"): self = .source(t[1])
        case (3, "sources") where t[2] == "cleanup": self = .sourceCleanUp(t[1])
        case (3, "sources") where t[2] == "scan": self = .sourceScan(t[1])
        case (3, "sources") where t[2] == "content": self = .sourceContent(t[1])
        case (3, "sources") where t[2] == "findings": self = .getSourceFindings(t[1])
        case (1, "series"): self = .series
        case (3, "series") where t[2] == "episodes": self = .seriesEpisodes(t[1])
        case (4, "series") where t[2] == "images": self = .seriesImage(t[1], t[3])
        case (2, "titles"): self = .title(t[1])
        case (3, "titles") where t[2] == "identity": self = .identity(t[1])
        case (3, "titles") where t[2] == "variants": self = .variants(t[1])
        case (4, "titles") where t[2] == "images": self = .image(t[1], t[3])
        case (5, "titles") where t[2] == "candidates" && t[4] == "image": self = .candidateImage(t[1], t[3])
        case (3, "titles") where t[2] == "check-reports": self = .checkReports(t[1])
        case (2, "files"): self = .file(t[1])
        case (3, "files") where t[2] == "stream": self = .stream(t[1])
        case (3, "files") where t[2] == "chapters": self = .chapters(t[1])
        case (3, "files") where t[2] == "offset": self = .offset(t[1])
        case (3, "files") where t[2] == "title-stream": self = .titleStream(t[1])
        case (3, "files") where t[2] == "subtitles": self = .subtitles(t[1])
        case (4, "files") where t[2] == "subtitles": self = .subtitleTrack(t[1], t[3])
        case (6, "files") where t[2] == "subtitles" && t[4] == "images": self = .subtitleImage(t[1], t[3], t[5])
        case (4, "files") where t[2] == "hls": self = .hls(t[1], t[3])
        case (1, "events"): self = .events
        case (1, "jobs"): self = .jobs
        case (2, "jobs") where t[1] == "claim": self = .claim
        case (2, "jobs") where t[1] == "batch": self = .batch
        case (2, "jobs") where t[1] == "enqueue": self = .enqueue
        case (2, "jobs") where t[1] == "overview": self = .jobsOverview
        case (2, "jobs"): self = .job(t[1])
        case (3, "jobs") where t[2] == "progress": self = .progress(t[1])
        case (3, "jobs") where t[2] == "result": self = .result(t[1])
        case (3, "jobs") where t[2] == "retry": self = .jobRetry(t[1])
        case (1, "devices"): self = .devices
        case (2, "devices"): self = .device(t[1])
        case (3, "devices") where t[2] == "playback": self = .devicePlayback(t[1])
        case (3, "devices") where t[2] == "commands": self = .deviceCommands(t[1])
        case (3, "devices") where t[2] == "state": self = .deviceState(t[1])
        case (1, "progress"): self = .continueWatching
        case (2, "progress"): self = .titleProgress(t[1])
        case (2, "lists"): self = .list(t[1])
        case (3, "lists"): self = .listItem(t[1], t[2])
        case (1, "review"): self = .check
        case (2, "review") where t[1] == "duplicates": self = .duplicates
        case (1, "me"): self = .me
        case (2, "me") where t[1] == "renew": self = .meRenew
        case (2, "me") where t[1] == "away": self = .meAway
        case (1, "profiles"): self = .profiles
        case (2, "profiles"): self = .profile(t[1])
        case (1, "kids"): self = .kids
        case (2, "kids") where t[1] == "unlock": self = .kidsUnlock
        case (2, "kids") where t[1] == "unrated": self = .kidsUnrated
        case (2, "kids") where t[1] == "profiles": self = .childProfiles
        case (3, "kids") where t[1] == "profiles": self = .childProfile(t[2])
        case (2, "kids") where t[1] == "today": self = .kidsToday
        case (4, "kids") where t[1] == "profiles" && t[3] == "today": self = .childToday(t[2])
        case (4, "kids") where t[1] == "profiles" && t[3] == "releases": self = .childReleases(t[2])
        case (4, "kids") where t[1] == "releases" && t[2] == "titles": self = .titleRelease(t[3])
        case (4, "kids") where t[1] == "releases" && t[2] == "series": self = .seriesRelease(t[3])
        case (1, "audit"): self = .audit
        case (2, "playback") where t[1] == "negotiate": self = .negotiate
        default: return nil
        }
    }

    /// Target from the URI (`/api/v2/...?...`).
    init?(uri: String) {
        let path = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let raw = path.split(separator: "/").map(String.init)
        // Each segment decoded on its own (RFC 3986 6.2.2.2: `dat%2D25` is `dat-25`); a `%2F` in it
        // does not split segments
        let parts = raw.map { Self.pathDecoded(Substring($0)) }
        guard parts.count >= 2, parts[0] == "api", parts[1] == Product.apiVersion else { return nil }
        // `/files/{id}/content/{inner_path}`: one segment with `%2F` or several segments
        if parts.count >= 5, parts[2] == "files", parts[4] == "content" {
            let header = "/" + raw[0..<5].joined(separator: "/")
            guard path.hasPrefix(header), path.count == header.count || path.dropFirst(header.count).hasPrefix("/") else { return nil }
            let rest = path.dropFirst(header.count + 1)
            self = .content(parts[3], Self.pathDecoded(rest))
            return
        }
        self.init(Array(parts.dropFirst(2)))
    }

    /// Percent-decoding of a path (`+` stays `+`).
    static func pathDecoded(_ s: Substring) -> String {
        Query.decode(Substring(s.split(separator: "+", omittingEmptySubsequences: false).joined(separator: "%2B")))
    }

    /// Path template as in openapi.yaml (label `route` in `GET /metrics`, bounded number of values).
    var template: String {
        switch self {
        case .server: "/server"
        case .health: "/health"
        case .metrics: "/metrics"
        case .setup: "/setup"
        case .setupDrives: "/setup/drives"
        case .update: "/update"
        case .checkForUpdate: "/update/check"
        case .installUpdate: "/update/install"
        case .updateChannelCertificate: "/update/channel/certificate"
        case .updateChannelTrust: "/update/channel/trust"
        case .pairing: "/pairing"
        case .pairingProcess: "/pairing/{pairing_id}"
        case .pairingConfirm: "/pairing/{pairing_id}/confirm"
        case .pairingApprove: "/pairing/{pairing_id}/approve"
        case .away: "/away"
        case .awayCheck: "/away/check"
        case .performanceMachine: "/performance/machine"
        case .performanceRuns: "/performance/runs"
        case .performanceRun: "/performance/runs/{run_id}"
        case .performanceDisks: "/performance/runs/{run_id}/disks"
        case .performanceMemory: "/performance/runs/{run_id}/memory"
        case .performanceFilm: "/performance/runs/{run_id}/film"
        case .performanceReports: "/performance/reports"
        case .invitations: "/invitations"
        case .invitation: "/invitations/{invitation_id}"
        case .invitationApprove: "/invitations/{invitation_id}/approve"
        case .invitationChallenge: "/invitations/challenge"
        case .invitationRedeem: "/invitations/redeem"
        case .tokens: "/tokens"
        case .token: "/tokens/{token_id}"
        case .titleList: "/titles"
        case .genres: "/genres"
        case .series: "/series"
        case .seriesEpisodes: "/series/{series_id}/episodes"
        case .seriesImage: "/series/{series_id}/images/{image_kind}"
        case .title: "/titles/{title_id}"
        case .identity: "/titles/{title_id}/identity"
        case .variants: "/titles/{title_id}/variants"
        case .image: "/titles/{title_id}/images/{image_kind}"
        case .candidateImage: "/titles/{title_id}/candidates/{candidate}/image"
        case .checkReports: "/titles/{title_id}/check-reports"
        case .file: "/files/{file_id}"
        case .stream: "/files/{file_id}/stream"
        case .content: "/files/{file_id}/content/{inner_path}"
        case .titleStream: "/files/{file_id}/title-stream"
        case .chapters: "/files/{file_id}/chapters"
        case .offset: "/files/{file_id}/offset"
        case .subtitles: "/files/{file_id}/subtitles"
        case .subtitleTrack: "/files/{file_id}/subtitles/{track}"
        case .subtitleImage: "/files/{file_id}/subtitles/{track}/images/{number}"
        case .hls: "/files/{file_id}/hls/{hls_path}"
        case .events: "/events"
        case .jobs: "/jobs"
        case .job: "/jobs/{job_id}"
        case .claim: "/jobs/claim"
        case .batch: "/jobs/batch"
        case .jobRetry: "/jobs/{job_id}/retry"
        case .enqueue: "/jobs/enqueue"
        case .progress: "/jobs/{job_id}/progress"
        case .result: "/jobs/{job_id}/result"
        case .devices: "/devices"
        case .device: "/devices/{device_id}"
        case .devicePlayback: "/devices/{device_id}/playback"
        case .deviceCommands: "/devices/{device_id}/commands"
        case .deviceState: "/devices/{device_id}/state"
        case .continueWatching: "/progress"
        case .titleProgress: "/progress/{title_id}"
        case .list: "/lists/{list}"
        case .listItem: "/lists/{list}/{title_id}"
        case .check: "/review"
        case .duplicates: "/review/duplicates"
        case .me: "/me"
        case .meRenew: "/me/renew"
        case .meAway: "/me/away"
        case .profiles: "/profiles"
        case .profile: "/profiles/{profile_id}"
        case .kids: "/kids"
        case .kidsUnlock: "/kids/unlock"
        case .kidsUnrated: "/kids/unrated"
        case .childProfiles: "/kids/profiles"
        case .childProfile: "/kids/profiles/{profile_id}"
        case .childReleases: "/kids/profiles/{profile_id}/releases"
        case .kidsToday: "/kids/today"
        case .childToday: "/kids/profiles/{profile_id}/today"
        case .titleRelease: "/kids/releases/titles/{title_id}"
        case .seriesRelease: "/kids/releases/series/{series_id}"
        case .audit: "/audit"
        case .negotiate: "/playback/negotiate"
        case .export: "/export"
        case .sources: "/sources"
        case .source: "/sources/{source_id}"
        case .sourceCleanUp: "/sources/{source_id}/cleanup"
        case .sourceScan: "/sources/{source_id}/scan"
        case .sourceContent: "/sources/{source_id}/content"
        case .getSourceFindings: "/sources/{source_id}/findings"
        case .stills: "/stills"
        case .stillImage: "/stills/{title_id}/image"
        case .stillApprove: "/stills/{title_id}/approve"
        case .stillDiscard: "/stills/{title_id}/discard"
        case .settings: "/settings"
        case .jobsOverview: "/jobs/overview"
        }
    }

    /// File of a media path (`/files/{id}/stream`), for `?access=`.
    var mediaFile: Int64? {
        switch self {
        case let .stream(id), let .hls(id, _), let .content(id, _), let .titleStream(id), let .subtitles(id), let .chapters(id), let .subtitleTrack(id, _),
             let .subtitleImage(id, _, _):
            AccessGrant.number(id, prefix: "dat-")
        default: nil
        }
    }

    /// File whose picture and sound are requested; the time rules of a child apply to these paths only.
    var stream: Int64? {
        switch self {
        case .stream, .hls, .content, .titleStream: mediaFile
        default: nil
        }
    }

    /// Reference for the profile's age rating (title or file), otherwise nil.
    /// Identity and check reports: reading only; writing needs `maintain`, which no child has.
    func approvalReference(_ method: HTTPMethod) -> ApprovalReference? {
        switch self {
        case let .identity(id) where method == .GET || method == .HEAD, let .checkReports(id) where method == .GET || method == .HEAD:
            AccessGrant.number(id, prefix: "tit-").map(ApprovalReference.title)
        case let .variants(id), let .image(id, _), let .candidateImage(id, _): AccessGrant.number(id, prefix: "tit-").map(ApprovalReference.title)
        case let .file(id): AccessGrant.number(id, prefix: "dat-").map(ApprovalReference.file)
        case let .job(id) where method == .GET || method == .HEAD: Catalog.jobNumber(id).map(ApprovalReference.job)
        case let .seriesImage(id, _), let .seriesEpisodes(id): .series(id)
        default: mediaFile.map(ApprovalReference.file)
        }
    }

    /// Does not count toward the request limit: media (a player fetches many ranges and HLS segments),
    /// images (cached, a grid loads many at once), the event stream and the
    /// routes of the converter (long polling, progress, upload).
    var withoutRequestLimit: Bool {
        switch self {
        case .events, .claim, .progress, .result, .image, .candidateImage, .seriesImage, .stillImage: true
        // A check holds the only place; its requests come in quick succession on purpose
        case .performanceRun, .performanceDisks, .performanceMemory, .performanceFilm: true
        default: mediaFile != nil
        }
    }

    var methods: [HTTPMethod] {
        switch self {
        case .server, .pairingProcess, .titleList, .genres, .series, .seriesEpisodes, .seriesImage, .title, .variants, .image, .candidateImage, .file, .stream, .hls, .devices: [.GET, .HEAD]
        case .content, .titleStream, .chapters, .subtitles, .subtitleTrack, .subtitleImage: [.GET, .HEAD]
        case .pairingConfirm, .pairingApprove, .claim, .batch, .enqueue, .sourceCleanUp, .sourceScan, .jobRetry, .devicePlayback, .deviceCommands, .negotiate, .duplicates, .meRenew, .meAway, .setup, .checkForUpdate, .installUpdate: [.POST]
        case .pairing, .sources: [.GET, .HEAD, .POST]
        case .source: [.GET, .HEAD, .DELETE]
        case .device: [.GET, .HEAD, .PATCH, .DELETE]
        case .deviceState: [.PUT]
        case .updateChannelCertificate: [.GET, .HEAD]
        case .updateChannelTrust: [.PUT, .DELETE]
        case .continueWatching, .check, .export, .audit, .sourceContent, .getSourceFindings, .jobsOverview, .health, .metrics, .setupDrives, .update: [.GET, .HEAD]
        case .stills, .stillImage: [.GET, .HEAD]
        case .stillApprove, .stillDiscard: [.POST]
        case .settings: [.GET, .HEAD, .PATCH]
        case .me: [.GET, .HEAD, .PATCH]
        case .profiles: [.GET, .HEAD, .POST]
        case .profile: [.GET, .HEAD, .PATCH, .DELETE]
        case .kids: [.GET, .HEAD, .PATCH]
        case .kidsUnlock: [.POST, .DELETE]
        case .kidsUnrated, .childReleases, .kidsToday: [.GET, .HEAD]
        case .childToday: [.GET, .HEAD, .PATCH]
        case .childProfiles: [.POST]
        case .childProfile: [.PATCH, .DELETE]
        case .titleRelease, .seriesRelease: [.GET, .HEAD, .PUT]
        case .titleProgress, .listItem: [.GET, .HEAD, .PUT, .DELETE]
        case .list: [.GET, .HEAD]
        case .offset: [.GET, .HEAD, .PUT]
        case .invitationChallenge, .invitationRedeem, .invitationApprove, .awayCheck: [.POST]
        case .invitation: [.DELETE]
        case .tokens, .jobs, .invitations: [.GET, .HEAD, .POST]
        case .away: [.GET, .HEAD, .PATCH]
        case .performanceMachine, .performanceMemory, .performanceFilm: [.GET, .HEAD]
        case .performanceRuns, .performanceDisks: [.POST]
        case .performanceRun: [.GET, .HEAD, .DELETE]
        case .performanceReports: [.GET, .HEAD, .POST, .DELETE]
        case .token: [.DELETE]
        case .identity, .checkReports: [.GET, .HEAD, .PUT]
        case .events: [.GET]
        case .job: [.GET, .HEAD, .DELETE]
        case .progress, .result: [.PUT]
        }
    }

    enum Login: Equatable {
        /// Without token (self-description, pairing).
        case none
        /// Valid token, the endpoint checks the permission itself.
        case token
        case permission(Permission)
        /// One of the two is enough; the first one, the narrow one, only counts for a device paired at home.
        case either(Permission, Permission)
    }

    func registration(_ m: HTTPMethod) -> Login {
        switch self {
        case .server, .health, .pairingProcess, .pairingConfirm, .setup, .invitationChallenge, .invitationRedeem: .none
        case .invitations, .invitation: .either(.invite, .manage)
        case .invitationApprove, .away, .awayCheck: .permission(.manage)
        case .meAway: .permission(.play)
        case .performanceMachine: .permission(.read)
        case .performanceRuns, .performanceRun, .performanceDisks, .performanceMemory, .performanceFilm: .permission(.play)
        case .performanceReports: m == .GET || m == .HEAD ? .permission(.read) : .permission(.play)
        case .pairing: m == .POST ? .none : .permission(.manage)
        case .pairingApprove: .permission(.manage)
        case .setupDrives, .update, .checkForUpdate, .installUpdate, .updateChannelCertificate,
             .updateChannelTrust: .permission(.manage)
        case .metrics: .permission(.measure)
        case .tokens, .export, .audit, .settings, .sourceContent, .getSourceFindings: .permission(.manage)
        case .stills, .stillImage, .stillApprove, .stillDiscard: .permission(.manage)
        case .jobsOverview: .permission(.read)
        case .token: .token
        case .titleList, .genres, .series, .seriesEpisodes, .seriesImage, .title, .variants, .image, .candidateImage, .file, .events: .permission(.read)
        case .identity, .checkReports: m == .PUT ? .permission(.maintain) : .permission(.read)
        case .stream, .hls, .negotiate, .content, .titleStream, .chapters, .subtitles, .subtitleTrack, .subtitleImage: .permission(.play)
        case .jobs, .job: m == .GET || m == .HEAD ? .permission(.read) : .permission(.maintain)
        case .batch, .enqueue, .sourceCleanUp, .sourceScan, .jobRetry: .permission(.maintain)
        case .claim, .progress, .result: .permission(.convert)
        // PATCH and DELETE: own device or `manage`, checked by the endpoint
        case .devices, .device: .permission(.read)
        case .devicePlayback, .deviceCommands: .permission(.control)
        // only the device itself, checked by the endpoint
        case .deviceState, .meRenew: .token
        case .me: m == .PATCH ? .permission(.control) : .token
        case .profiles, .profile: m == .GET || m == .HEAD ? .permission(.read) : .permission(.maintain)
        case .kids: m == .PATCH ? .permission(.control) : .permission(.read)
        case .kidsToday: .permission(.read)
        // plus the unlock with the parent PIN, checked by the endpoint
        case .childToday, .kidsUnlock, .kidsUnrated, .childProfiles, .childProfile, .childReleases, .titleRelease, .seriesRelease: .permission(.control)
        case .continueWatching, .check: .permission(.read)
        case .sources, .source: m == .GET || m == .HEAD ? .permission(.read) : .permission(.manage)
        case .duplicates: .permission(.maintain)
        case .titleProgress, .offset, .listItem: m == .GET || m == .HEAD ? .permission(.read) : .permission(.play)
        case .list: .permission(.read)
        }
    }
}

/// Values from the query part of the URI, percent-decoded, `+` as space.
struct Query {
    var values: [(String, String)] = []

    init(_ uri: String) {
        guard let q = uri.firstIndex(of: "?") else { return }
        for part in uri[uri.index(after: q)...].split(separator: "&") where !part.isEmpty {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            values.append((Self.decode(kv[0]), kv.count > 1 ? Self.decode(kv[1]) : ""))
        }
    }

    func earliest(_ k: String) -> String? { values.first { $0.0 == k }?.1 }
    /// Repeated (`status=a&status=b`) and comma-separated (`types=a,b`).
    func all(_ k: String) -> [String] {
        values.filter { $0.0 == k }.flatMap { $0.1.split(separator: ",").map(String.init) }.filter { !$0.isEmpty }
    }

    static func decode(_ s: Substring) -> String {
        var b: [UInt8] = []
        var i = s.utf8.startIndex
        let u = s.utf8
        while i < u.endIndex {
            let c = u[i]
            if c == UInt8(ascii: "+") { b.append(0x20) } else if c == UInt8(ascii: "%"), let j = u.index(i, offsetBy: 2, limitedBy: u.endIndex),
                      j < u.endIndex, let h = UInt8(String(decoding: u[u.index(after: i)...j], as: UTF8.self), radix: 16) {
                b.append(h); i = j
            } else { b.append(c) }
            i = u.index(after: i)
        }
        return String(decoding: b, as: UTF8.self)
    }
}

/// Router and responses for one HTTP/1.1 connection. With pipelining support from NIO:
/// the next request only comes once the response to the previous one is completed with `.end`.
final class RequestHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    /// Largest accepted request body (JSON of pairing and token creation).
    static let atMostBody = 64 * 1024
    /// Summary of a playback with 20 stalls and the seconds before each of them.
    static let atMostReport = 128 * 1024
    /// For a thumbnail (`PUT /jobs/{id}/result` with `image/jpeg`).
    static let atMostImage = 2 << 20

    let services: Services
    private var header: HTTPRequestHead?
    private var body: ByteBuffer?
    private var tooLarge = false
    private var limit = RequestHandler.atMostBody
    var delivery: (any DeliverySource)?
    /// Running upload of a result (PUT /jobs/{id}/result).
    var upload: Upload?
    /// Open event stream of this connection.
    var subscription: UInt64?
    var heartbeat: RepeatedTask?

    /// Weight of the running request for the request limit; nil = does not count (media, events).
    private var weight: Double?
    /// The current request comes from a converter: its media requests are not playback.
    private var fromConverter = false
    /// Path template of the running request for `GET /metrics` (`Target.template`, otherwise mcp, web, unknown).
    var route = "unknown"
    /// The running request came in as `/api/v1` (LegacyV1): JSON answers are written back in v1 names.
    var legacyV1 = false

    let entrance: Entrance

    init(services: Services, entrance: Entrance = .home) { self.services = services; self.entrance = entrance }

    static func connectionKey(_ h: RequestHandler) -> String { "connection:\(UInt(bitPattern: ObjectIdentifier(h).hashValue))" }

    /// Request limit (RequestLimit.swift): when exceeded `429` with `Retry-After`, log and audit
    /// once per excess. true = refused, the response is written.
    func limited(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ key: String, weight: Double,
                  token: AccessGrant.Token? = nil) -> Bool {
        guard let limit = services.requestLimit,
              case let .refused(waitFor, report, previously) = limit.check(key, weight: weight) else { return false }
        services.measuredValues.refused()
        let stranger = entrance == .away && token == nil
        if report, let left = stranger ? services.strangerLog.due() : 0 {
            let who = token.map { "\($0.id) (\($0.name))" } ?? "connection from \(Self.source(context))"
            // A stranger's path stays out of the log, it can be anything
            let path = stranger ? route : String((k.uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? k.uri).prefix(200))
            let previously = previously + left
            services.logger.warning("Request limit: \(who) over \(Int(limit.perSecond)) per second (\(k.method.rawValue) \(path))\(previously > 0 ? ", \(previously) refused before" : "")")
            services.audit.writeFile("request_limit", from: token.map { "token:" + $0.id } ?? "address:" + Self.source(context),
                                    "\(k.method.rawValue) \(path): over \(Int(limit.perSecond)) requests per second\(previously > 0 ? ", \(previously) refused before" : "")")
        }
        var h = HTTPHeaders()
        h.add(name: "retry-after", value: String(waitFor))
        failure(context, k, .tooManyRequests, "too_many_requests",
               Message("request_limit", ["per_second": .whole(Int(limit.perSecond)), "seconds": .whole(waitFor)]), header: h)
        return true
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        // On an event stream all that still counts is whether the client closes the connection.
        guard subscription == nil else { return }
        switch unwrapInboundIn(data) {
        case let .head(h):
            header = h; body = nil; tooLarge = false; limit = Self.atMostBody
            // Result as a stream, except as a JSON reference to a file the converter wrote into the source
            // itself, or as a thumbnail (JPEG, in memory up to 2 MiB)
            if entrance == .home, h.method == .POST, Target(uri: h.uri) == .performanceReports { limit = Self.atMostReport }
            if entrance == .home, h.method == .PUT, case let .result(id)? = Target(uri: h.uri) {
                if Self.isJPEG(h.headers) { limit = Self.atMostImage }
                else if Self.isWebVTT(h.headers) { limit = Catalog.detectedAtMost }
                else if !Self.isJSON(h.headers) {
                    // The upload answers, also when it refuses at once: the end of the request must not lead to a second response
                    header = nil
                    beginUpload(context, h, id)
                }
            }
        case var .body(b):
            if let hl = upload { return hl.data(b) }
            guard !tooLarge else { return }
            if (body?.readableBytes ?? 0) + b.readableBytes > limit {
                tooLarge = true; body = nil
            } else if body == nil {
                body = b
            } else {
                body!.writeBuffer(&b)
            }
        case .end:
            if let hl = upload { header = nil; return hl.end() }
            guard let k = header else { return }
            let content = body
            header = nil; body = nil
            if tooLarge {
                return failure(context, k, .payloadTooLarge, "invalid_request", Message("request_too_large", ["bytes": .whole(limit)]))
            }
            process(context, k, content.map { Array($0.readableBytesView) } ?? [])
        }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        delivery?.next()
        context.fireChannelWritabilityChanged()
    }

    func channelInactive(context: ChannelHandlerContext) {
        services.requestLimit?.forget(Self.connectionKey(self))
        services.openChannels.forget(context.channel)
        delivery?.cancel()
        delivery = nil
        upload?.cancel()
        upload = nil
        if let subscription, let g = services.events.unsubscribe(subscription) { deviceConnection(g, connected: false) }
        subscription = nil
        heartbeat?.cancel()
        heartbeat = nil
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        services.logger.debug("Connection: \(error)")
        context.close(promise: nil)
    }

    // MARK: Router

    private func process(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) {
        weight = nil
        fromConverter = false
        route = "unknown"
        if entrance == .away, LegacyV1.isV1(k.uri) || Target(uri: k.uri)?.reachableAway(k.method) != true {
            route = "away_refused"
            if limited(context, k, Self.connectionKey(self), weight: 1) { return }
            return failure(context, k, .notFound, "not_found", Message("path_unknown", ["path": .text(k.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "")]))
        }
        legacyV1 = LegacyV1.isV1(k.uri)
        var k = k, content = content
        if legacyV1 {
            k.uri = LegacyV1.requestURI(k.uri)
            content = LegacyV1.requestBody(content)
        }
        if k.method == .OPTIONS { route = "upfront"; return preflightRequest(context, k) }
        if MCPIntegration.isPath(k.uri) {
            route = MCPIntegration.path
            if limited(context, k, Self.connectionKey(self), weight: 1) { return }
            return mcp(context, k, content)
        }
        if let rest = Web.rest(k.uri) { route = "/web"; return web(context, k, rest) }
        guard let target = Target(uri: k.uri) else {
            let path = k.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return failure(context, k, .notFound, "not_found", Message("path_unknown", ["path": .text(path)]))
        }
        route = target.template
        guard target.methods.contains(k.method) else {
            var h = HTTPHeaders()
            h.add(name: "allow", value: target.methods.map(\.rawValue).joined(separator: ", "))
            return failure(context, k, .methodNotAllowed, "method_not_allowed",
                          Message("method_not_allowed", ["method": .text(k.method.rawValue)]), header: h)
        }
        if target.withoutRequestLimit {
            if let file = target.mediaFile {
                services.last.media(who: "\(k.method.rawValue) \(target.template) dat-\(file) from \(context.remoteAddress?.ipAddress ?? "unknown")")
            }
        } else {
            weight = RequestLimit.weight(limit: Query(k.uri).earliest("limit").flatMap { Int($0) })
            if limited(context, k, Self.connectionKey(self), weight: weight!) { return }
        }
        // On the away port nothing answers without a token, not even the self-description
        if entrance == .home || target.isInvitation, target.registration(k.method) == .none { return runFrom(context, k, target, content, token: nil) }

        guard let secret = Self.bearer(k.headers) else {
            if let z = Query(k.uri).earliest("access"), let file = target.mediaFile {
                return mediaRegister(context, k, target, z, file: file) { token in
                    self.approved(context, k, .file(file), token, target) { self.runFrom(context, k, target, content, token: token) }
                }
            }
            return notRegistered(context, k, Message("token_missing"))
        }
        if entrance == .home, secret.hasPrefix(PlaceKey.prefix) { return placeRegister(context, k, target, secret, content) }
        register(context, k, target, secret) { token in
            guard let reference = target.approvalReference(k.method) else { return self.runFrom(context, k, target, content, token: token) }
            self.approved(context, k, reference, token, target) { self.runFrom(context, k, target, content, token: token) }
        }
    }

    /// If the token's active profile does not see the title or the file (age rating): `403 age_rating`.
    /// Unknown IDs pass through (the handler answers 404).
    func approved(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ reference: ApprovalReference, _ t: AccessGrant.Token, _ target: Target,
                  _ next: @escaping () -> Void) {
        let catalog = services.catalog, d = services, stream = target.stream, now = Posix.now
        inPool(context, k, { () throws -> (ProfileLine, Catalog.KidsRefusal?)? in
            let p = try Self.profile(t, d)
            guard !p.seesEverything || p.child else { return nil }
            let sees = switch reference {
            case let .title(n): try catalog.sees(p, title: n)
            case let .file(n): try catalog.sees(p, variant: n)
            case let .series(id): try catalog.sees(p, series: id)
            case let .job(n): try t.isConverter || catalog.sees(p, job: n)
            }
            guard sees else { return (p, nil) }
            guard let stream, let r = try catalog.kidsRefuses(p, .stream(variant: stream), now: now) else { return nil }
            return (p, r)
        }) { locked in
            guard let (p, time) = locked else { return next() }
            if let time { return self.kidsTimeOver(context, k, p, time) }
            self.failure(context, k, .forbidden, "age_rating", Message("age_rating", ["profile": .text(p.name)]))
        }
    }

    /// Check the token (in the pool), permission for target and method; on error the response is written.
    func register(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ target: Target, _ secret: String,
                  _ next: @escaping (AccessGrant.Token) -> Void) {
        let access = services.access, d = services
        inPool(context, k, { try access.check(secret, now: Posix.now)?.inKidsArea(d) }) { token in
            guard let token = token?.at(self.entrance) else { return self.notRegistered(context, k, Message("token_invalid")) }
            // Before anything else: neither a place among the known connections nor an answer about the library
            guard !token.waiting else { return self.failure(context, k, .forbidden, "approval_pending", Message("approval_pending")) }
            if case let .permission(r) = target.registration(k.method), !token.may(r) {
                return self.failure(context, k, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text(r.rawValue)]))
            }
            if case let .either(a, b) = target.registration(k.method), !token.may(b), !token.may(a) || token.device == nil || token.away {
                return self.failure(context, k, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text(a.rawValue)]))
            }
            self.services.connections.known(context.channel)
            self.services.openChannels.note(context.channel, token)
            if let g = self.weight, self.limited(context, k, token.id, weight: g, token: token) { return }
            next(token)
        }
    }

    /// Key of the command line on the server (PlaceKey.swift): only from the same machine, without a proxy in front, only for
    /// the allowed endpoints. Everything else is treated like an invalid token.
    private func placeRegister(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ target: Target, _ secret: String, _ content: [UInt8]) {
        guard let s = services.placeKey, Pairings.equal(s, secret),
              PlaceKey.fromSameMachine(peer: context.remoteAddress?.ipAddress, own: context.localAddress?.ipAddress),
              !k.headers.contains(name: "forwarded"), !k.headers.contains(name: "x-forwarded-for"),
              PlaceKey.allowed(target, k.method.rawValue) else {
            return notRegistered(context, k, Message("token_invalid"))
        }
        runFrom(context, k, target, content, token: PlaceKey.token)
    }

    /// Login via `?access=` (only media paths of a file): if the access applies to this file,
    /// the request runs with the issuing token, as long as it is valid and has `play`.
    func mediaRegister(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ target: Target, _ z: String, file: Int64,
                        _ next: @escaping (AccessGrant.Token) -> Void) {
        let access = services.access
        guard let number = access.media.check(z, file: file, now: Posix.now) else {
            return notRegistered(context, k, Message("access_invalid"))
        }
        inPool(context, k, { try access.token(number: number) }) { token in
            guard let token = token?.at(self.entrance), !token.waiting, token.validUntil.map({ $0 > Posix.now }) ?? true, token.may(.play) else {
                return self.notRegistered(context, k, Message("access_revoked"))
            }
            self.services.connections.known(context.channel)
            self.services.openChannels.note(context.channel, token)
            next(token)
        }
    }

    private func runFrom(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ target: Target, _ content: [UInt8], token: AccessGrant.Token?) {
        fromConverter = token?.isConverter == true
        if target.mediaFile != nil, !fromConverter { services.last.playback() }
        switch (target, k.method) {
        case (.server, _): server(context, k)
        case (.health, _): health(context, k)
        case (.metrics, _): metrics(context, k)
        case (.pairing, .POST): pairingRequests(context, k, content)
        case (.pairing, _): pairingWaiting(context, k)
        case (.setup, _): setUp(context, k, content)
        case (.setupDrives, _): drivesSuggest(context, k)
        case (.update, _): updateRead(context, k)
        case (.checkForUpdate, _): checkForUpdate(context, k)
        case (.installUpdate, _): installUpdate(context, k, content, token!)
        case (.updateChannelCertificate, _): updateChannelCertificate(context, k)
        case (.updateChannelTrust, .PUT): updateChannelTrustSet(context, k, content, token!)
        case (.updateChannelTrust, _): updateChannelTrustRemove(context, k, token!)
        case let (.pairingProcess(id), _): pairingStatus(context, k, id)
        case let (.pairingConfirm(id), _): pairingConfirm(context, k, id, content)
        case let (.pairingApprove(id), _): pairingApprove(context, k, id, token!)
        case (.away, .PATCH): awayChange(context, k, content, token!)
        case (.away, _): awayInfo(context, k)
        case (.awayCheck, _): awayCheck(context, k, token!)
        case (.performanceMachine, _): performanceMachine(context, k)
        case (.performanceRuns, _): performanceBegin(context, k, token!)
        case let (.performanceRun(id), .DELETE): performanceEnd(context, k, id, token!)
        case let (.performanceRun(id), _): performancePing(context, k, id, token!)
        case let (.performanceDisks(id), _): performanceDisks(context, k, id, token!)
        case let (.performanceMemory(id), _): performanceMemory(context, k, id, token!)
        case let (.performanceFilm(id), _): performanceFilm(context, k, id, token!)
        case (.performanceReports, .POST): performanceReportAdd(context, k, content, token!)
        case (.performanceReports, .DELETE): performanceReportsRemove(context, k, token!)
        case (.performanceReports, _): performanceReports(context, k, token!)
        case (.invitations, .POST): invitationCreate(context, k, content, token!)
        case (.invitations, _): invitationsList(context, k, token!)
        case let (.invitationApprove(id), _): invitationApprove(context, k, id, token!)
        case (.meAway, _): ownAccess(context, k, token!)
        case let (.invitation(id), _): invitationRemove(context, k, id, token!)
        case (.invitationChallenge, _): invitationChallenge(context, k)
        case (.invitationRedeem, _): invitationRedeem(context, k, content)
        case (.tokens, .POST): tokenCreate(context, k, content, token!)
        case (.tokens, _): tokensList(context, k)
        case let (.token(id), _): tokenRevoke(context, k, id, token!)
        case (.titleList, _): titleList(context, k, token!)
        case (.genres, _): genreList(context, k)
        case (.sources, .POST): sourceCreate(context, k, content, token!)
        case (.sources, _): sourcesList(context, k, token!, only: nil)
        case let (.source(id), .DELETE): sourceRemove(context, k, id, token!)
        case let (.source(id), _): sourcesList(context, k, token!, only: id)
        case let (.sourceCleanUp(id), _): sourceCleanUp(context, k, id, token!)
        case let (.sourceScan(id), _): sourceScan(context, k, id, content, token!)
        case let (.sourceContent(id), _): sourceContent(context, k, id)
        case let (.getSourceFindings(id), _): getSourceFindings(context, k, id)
        case (.stills, _): stillsList(context, k)
        case let (.stillImage(id), _): stillImage(context, k, id)
        case let (.stillApprove(id), _): stillApprove(context, k, id, token!)
        case let (.stillDiscard(id), _): stillDiscard(context, k, id, token!)
        case (.series, _): seriesList(context, k, token!)
        case let (.seriesEpisodes(id), _): seriesEpisodes(context, k, id, token!)
        case let (.title(id), _): titleRead(context, k, id, token)
        case let (.identity(id), .PUT): identitySet(context, k, id, content, token!)
        case let (.identity(id), _): identityRead(context, k, id)
        case let (.variants(id), _): variantsRead(context, k, id)
        case let (.file(id), _): fileRead(context, k, id)
        case let (.stream(id), _):
            guard let n = AccessGrant.number(id, prefix: "dat-") else {
                return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
            }
            stream(context, k, id: n)
        case let (.hls(id, name), _): hls(context, k, id, name, token: token)
        case let (.content(id, inner), _):
            guard let n = AccessGrant.number(id, prefix: "dat-") else {
                return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
            }
            discImageContent(context, k, id: n, inner: inner)
        case let (.titleStream(id), _):
            guard let n = AccessGrant.number(id, prefix: "dat-") else {
                return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
            }
            titleStream(context, k, id: n)
        case let (.chapters(id), _): chapters(context, k, id)
        case let (.subtitles(id), _): subtitles(context, k, id)
        case let (.subtitleTrack(id, track), _): subtitleRead(context, k, id, track)
        case let (.subtitleImage(id, track, number), _): subtitleRead(context, k, id, track, image: number)
        case (.events, _): events(context, k, token!)
        case (.jobs, .POST): jobCreate(context, k, content)
        case (.jobs, _): jobsList(context, k, token!)
        case let (.job(id), .DELETE): jobCancel(context, k, id)
        case let (.job(id), _): jobRead(context, k, id, token!)
        case (.claim, _): jobClaim(context, k, content, token!)
        case (.batch, _): jobBatch(context, k, content)
        case let (.jobRetry(id), _): jobRetry(context, k, id, token!)
        case (.enqueue, _): enqueue(context, k, content)
        case let (.progress(id), _): jobReport(context, k, id, content, token!)
        case let (.result(id), .PUT) where Self.isJPEG(k.headers): thumbnailAccept(context, k, id, content, token!)
        case let (.result(id), .PUT) where Self.isWebVTT(k.headers): subtitleAccept(context, k, id, content, token!)
        case let (.result(id), .PUT): resultReference(context, k, id, content, token!)
        case (.devices, _): devicesList(context, k, token!)
        case let (.device(id), .PATCH): deviceChange(context, k, id, content, token!)
        case let (.device(id), .DELETE): deviceUnpair(context, k, id, token!)
        case let (.device(id), _): deviceRead(context, k, id, token!)
        case let (.devicePlayback(id), _): playbackStart(context, k, id, content, token!)
        case let (.deviceCommands(id), _): commandSend(context, k, id, content)
        case let (.deviceState(id), _): stateReport(context, k, id, content, token!)
        case (.continueWatching, _): progressList(context, k, token!)
        case let (.titleProgress(id), .PUT): progressSet(context, k, id, content, token!)
        case let (.titleProgress(id), .DELETE): progressDelete(context, k, id, token!)
        case let (.titleProgress(id), _): progressRead(context, k, id, token!)
        case let (.list(name), _): listRead(context, k, name, token!)
        case let (.listItem(name, id), .PUT): listAdd(context, k, name, id, token!)
        case let (.listItem(name, id), .DELETE): listRemove(context, k, name, id, token!)
        case let (.listItem(name, id), _): listItemRead(context, k, name, id, token!)
        case let (.offset(id), .PUT): offsetSet(context, k, id, content, token!)
        case let (.offset(id), _): getOffset(context, k, id, token!)
        case (.check, _): reviewList(context, k, token!)
        case (.duplicates, _): duplicatesDecide(context, k, content, token!)
        case (.export, _): exportDeliver(context, k, token!)
        case (.settings, .PATCH): settingsChange(context, k, content, token!)
        case (.settings, _): settingsRead(context, k)
        case (.jobsOverview, _): jobOverview(context, k)
        case (.meRenew, _): tokenRenew(context, k, token!)
        case (.audit, _): auditRead(context, k)
        case (.me, .PATCH): meChange(context, k, content, token!)
        case (.me, _): meRead(context, k, token!)
        case (.profiles, .POST): profileCreate(context, k, content, token!)
        case (.profiles, _): profileList(context, k)
        case let (.profile(id), .PATCH): profileChange(context, k, id, content, token!)
        case let (.profile(id), .DELETE): profileDelete(context, k, id, token!)
        case let (.profile(id), _): profileRead(context, k, id)
        case (.kids, .PATCH): kidsChange(context, k, content, token!)
        case (.kids, _): kidsRead(context, k, token!)
        case (.kidsUnlock, .DELETE): kidsLock(context, k, token!)
        case (.kidsUnlock, _): kidsUnlock(context, k, content, token!)
        case (.kidsUnrated, _): kidsUnrated(context, k, token!)
        case (.childProfiles, _): childCreate(context, k, content, token!)
        case let (.childProfile(id), .DELETE): childDelete(context, k, id, token!)
        case let (.childProfile(id), _): childChange(context, k, id, content, token!)
        case (.kidsToday, _): kidsToday(context, k, token!)
        case let (.childToday(id), .PATCH): childTodayChange(context, k, id, content, token!)
        case let (.childToday(id), _): childTodayRead(context, k, id, token!)
        case let (.childReleases(id), _): childReleases(context, k, id, token!)
        case let (.titleRelease(id), .PUT): releaseChange(context, k, id, series: false, content, token!)
        case let (.titleRelease(id), _): releaseRead(context, k, id, series: false, token!)
        case let (.seriesRelease(id), .PUT): releaseChange(context, k, id, series: true, content, token!)
        case let (.seriesRelease(id), _): releaseRead(context, k, id, series: true, token!)
        case let (.image(id, kind), _): image(context, k, id, kind)
        case let (.candidateImage(id, candidate), _): candidateImage(context, k, id, candidate)
        case let (.seriesImage(id, kind), _): seriesImage(context, k, id, kind)
        case let (.checkReports(id), .PUT): checkReportReport(context, k, id, content)
        case let (.checkReports(id), _): checkReportsRead(context, k, id)
        case (.negotiate, _): negotiate(context, k, content, token!)
        case (.result, _):
            // The stream is handled in channelRead; here only if the head was not recognized as PUT.
            failure(context, k, .methodNotAllowed, "method_not_allowed", Message("only_method", ["method": .text("PUT")]))
        }
    }

    /// `Authorization: Bearer <token>` (scheme case-insensitive).
    static func isJSON(_ h: HTTPHeaders) -> Bool {
        h.first(name: "content-type")?.lowercased().hasPrefix("application/json") == true
    }

    /// Result of `recognize_subtitles` (server session 46).
    static func isWebVTT(_ h: HTTPHeaders) -> Bool {
        h.first(name: "content-type")?.lowercased().hasPrefix("text/vtt") == true
    }

    static func isJPEG(_ h: HTTPHeaders) -> Bool {
        h.first(name: "content-type")?.lowercased().hasPrefix("image/jpeg") == true
    }

    static func bearer(_ h: HTTPHeaders) -> String? {
        guard let value = h.first(name: "authorization") else { return nil }
        let t = value.withoutBorder(" \t")
        guard t.count > 7, t.prefix(7).lowercased() == "bearer " else { return nil }
        let g = t.dropFirst(7).withoutBorder(" \t")
        return g.isEmpty ? nil : g
    }

    /// Work in the thread pool (SQLite, file system), result back on the event loop.
    func inPool<T: Sendable>(_ context: ChannelHandlerContext, _ k: HTTPRequestHead,
                                     _ work: @escaping @Sendable () throws -> T, _ next: @escaping (T) -> Void) {
        services.pool.runIfActive(eventLoop: context.eventLoop, work).assumeIsolated().whenComplete { result in
            switch result {
            case let .success(value): next(value)
            case let .failure(f):
                self.services.logger.error("\(k.method.rawValue) \(k.uri): \(f)")
                self.failure(context, k, .internalServerError, "internal", Message("internal"))
            }
        }
    }

    /// Like `inPool`, measures the duration for `last.catalog_ms` (catalog lists).
    func catalogInPool<T: Sendable>(_ context: ChannelHandlerContext, _ k: HTTPRequestHead,
                                    _ work: @escaping @Sendable () throws -> T, _ next: @escaping (T) -> Void) {
        let last = services.last
        inPool(context, k, { () throws -> T in
            let start = RequestLimit.clock()
            defer { last.catalogQuery(seconds: RequestLimit.clock() - start) }
            return try work()
        }, next)
    }

    // MARK: Self-description

    private func server(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        // Highest version per major version served: /api/v1 (LegacyV1) and /api/v2
        var a = ServerDetails(name: services.name, serverId: services.access.serverId,
                               protocolVersions: [LegacyV1.protocolVersion, WireProtocol.version],
                               software: Program(name: "\(Product.identifier)-server", version: Product.version),
                               fingerprint: services.fingerprint, extensions: [.hlsRemux, .discImageContent, .subtitleImages] + Extension.since020 + [.kidsArea]
                                   + (services.awayPlace?.addresses.isEmpty == false ? [.invitations] : []),
                               mcpPath: services.mcp == nil ? nil : MCPIntegration.path, pairingOpen: services.pairingOpen,
                               last: lastInfo(), setup: setupStatus(),
                               updateAvailable: services.updater?.available,
                               backupChecked: services.settings?.backupChecked.withLockedValue { $0 })
        // Away only what a client needs to play, nothing about the machine and its maintenance
        if entrance == .away { a.mcpPath = nil; a.last = nil; a.updateAvailable = nil; a.backupChecked = nil }
        json(context, k, .ok, JSON.encode(withKey(a)))
    }

    /// `GET /health`: without token, without catalog access.
    private func health(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let m = services.measuredValues
        let runtime = m.runtime()
        var reasons = services.spaceWatch?.reasons ?? []
        if services.crashBefore, runtime < 3600 { reasons.append(.restartAfterCrash) }
        if services.catalog.converterMessages.withoutTool(now: Posix.now) { reasons.append(.converterWithoutTool) }
        let checked = services.settings?.backupChecked.withLockedValue { $0 }
        if let checked, checked.result != BackupChecked.ok { reasons.append(.backupNotRestorable) }
        json(context, k, .ok, JSON.encode(Health(status: reasons.isEmpty ? "ok" : "limited", version: Product.version,
                                                       runtimeSeconds: runtime, catalogReady: m.catalogReady,
                                                       setup: setupStatus(), reasons: reasons.isEmpty ? nil : reasons,
                                                       updateAvailable: services.updater?.available, backupChecked: checked)))
    }

    /// `GET /metrics`: Prometheus text format; catalog counts in the pool.
    private func metrics(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let catalog = services.catalog, m = services.measuredValues, l = services.last.info()
        let d = services, stream = d.subtitles.stream, el = context.eventLoop
        let p = el.makePromise(of: MeasuredValues.Fetch.self)
        p.completeWithTask {
            let (metrics, store) = try await d.pool.runIfActive(eventLoop: el) { () throws -> (Metrics, UInt64) in
                (try catalog.metrics(reachable: catalog.reachability()), stream.used())
            }.get()
            var a = MeasuredValues.Fetch(version: Product.version, runtime: m.runtime(), metrics: metrics, loadavg: l.loadavg,
                                    iowait: l.iowait, catalogMs: l.catalogMs, rss: MeasuredValues.rss())
            // The catalog always holds the short forms of all titles (list, search); they grow with the catalog
            a.memory = [SavedState(name: "title", items: metrics.title)] + (await d.savedStates())
            a.process = Memory.process()
            a.subtitleStore = (store, stream.limit)
            a.ingest = catalog.ingestState.withLockedValue { $0 }
            a.backdrop = catalog.readThrottle?.currentSnapshot()
            a.warmup = d.warmup.currentSnapshot()
            a.loadPressure = d.loadPressure?.currentSnapshot()
            a.backgroundThreads = catalog.readThrottle?.backdrop.map { ($0.threads, $0.priority) }
            // What the server writes: counted files and log lines, plus the pages of the three databases
            var writeFile = WriteCounter.shared.currentSnapshot()
            for (target, db) in [(WriteCounter.Target.catalog, catalog.db), (.access, d.access.db)] + (d.store.map { [(.lookup, $0.db)] } ?? []) {
                let g = db.written()
                writeFile[target] = .init(bytes: g.bytes, flows: g.pages)
            }
            a.writeFile = writeFile
            a.writeProcess = WriteCounter.processBytes()
            let au = d.audit.allocation
            a.audit = (au.items, au.bytes, au.sections, d.audit.limits.bytes, d.audit.limits.days)
            a.progress = catalog.progressStatus
            a.reassigned = catalog.receipt.reassignedStatus
            return a
        }
        p.futureResult.assumeIsolated().whenComplete { result in
            guard case let .success(a) = result else {
                if case let .failure(f) = result { self.services.logger.error("\(k.method.rawValue) \(k.uri): \(f)") }
                return self.failure(context, k, .internalServerError, "internal", Message("internal"))
            }
            var h = HTTPHeaders()
            h.add(name: "content-type", value: MeasuredValues.contentType)
            h.add(name: "cache-control", value: "no-store")
            self.respond(context, k, .ok, h, body: Array(MeasuredValues.text(m.currentSnapshot(), a).utf8))
        }
    }

    func lastInfo() -> Last {
        let l = services.last.info()
        return Last(loadavg: l.loadavg, cores: NIOCore.System.coreCount, iowaitPercent: l.iowait, catalogMs: l.catalogMs,
                    streamRunning: services.streamRunning())
    }

    // MARK: Pairing

    private func pairingRequests(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) {
        guard services.pairingOpen else {
            return failure(context, k, .forbidden, "permission_missing", Message("pairing_off"))
        }
        let source = Self.source(context)
        if locked(context, k, source) { return }
        guard let a = readInto(PairingRequest.self, context, k, content) else { return }
        if services.attemptLimit.request(source, now: Posix.now) { return lock(context, k, source, "too many pairing requests") }
        let name = a.deviceName.withoutBorder(" ")
        guard !name.isEmpty, name.count <= 64 else { return invalid(context, k, "device_name", Message("length", ["from": .whole(1), "to": .whole(64)])) }
        guard a.deviceKind.isKnown else {
            return invalid(context, k, "device_kind", Message("one_of", ["values": .list(PairingRequest.deviceKinds.sorted().map { .text($0) })]))
        }
        guard !a.platform.isEmpty, a.platform.count <= 32 else { return invalid(context, k, "platform", Message("length", ["from": .whole(1), "to": .whole(32)])) }
        let client = [a.client?.name, a.client?.version].compactMap { $0 }.joined(separator: " ")
        let v: Pairings.Flow?
        do {
            v = try services.pairings.requests(deviceName: name, deviceKind: a.deviceKind.rawValue, platform: a.platform,
                                                client: String(client.prefix(64)),
                                                capabilities: a.capabilities.map { String(decoding: JSON.encode($0), as: UTF8.self) },
                                                source: source, now: Posix.now)
        } catch {
            return failure(context, k, .internalServerError, "internal", Message("no_random_source"))
        }
        guard let v else {
            var h = HTTPHeaders()
            h.add(name: "retry-after", value: "60")
            return failure(context, k, .tooManyRequests, "too_many_requests",
                          "\(services.pairings.atMostWaiting) pairings are already waiting.", header: h)
        }
        // The code appears only here; whoever has access to the log enters it on the device.
        services.logger.notice("Pairing \(v.id): device \"\(v.deviceName)\" (\(v.deviceKind), \(v.platform)\(client.isEmpty ? "" : ", " + client)) is checking in. Code \(v.code), identifier \(v.identifier), valid until \(TimeFormat.iso(v.validUntil)); show and approve: sudo \(Product.identifier)-server pairing")
        var h = HTTPHeaders()
        h.add(name: "location", value: "/api/\(Product.apiVersion)/pairing/\(v.id)")
        json(context, k, .created, JSON.encode(flow(v)), header: h)
    }

    /// Source address for the attempt limit and audit.
    static func source(_ context: ChannelHandlerContext) -> String {
        context.remoteAddress?.ipAddress ?? "unknown"
    }

    /// 429 with Retry-After as long as the source is locked.
    func locked(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ source: String) -> Bool {
        guard let rest = services.attemptLimit.locked(source, now: Posix.now) else { return false }
        var h = HTTPHeaders()
        h.add(name: "retry-after", value: String(rest))
        failure(context, k, .tooManyRequests, "too_many_requests", "Pairing from \(source) locked, \(rest) s remaining.", header: h)
        return true
    }

    /// Lock just set: log line, audit, 429.
    func lock(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ source: String, _ reason: String) {
        let g = services.attemptLimit
        services.logger.warning("Pairing: \(source) locked for \(g.lock) s (\(reason))")
        services.audit.writeFile("pairing_locked", from: "address:" + source, "\(reason), locked for \(g.lock) s")
        _ = locked(context, k, source)
    }

    private func flow(_ v: Pairings.Flow) -> WithAddition<PairingProcess> {
        // The code only after approval on the server and only while the pairing is waiting (only the device knows the ID)
        let freeSpace = v.approved && v.status == .waiting
        return withKey(PairingProcess(id: v.id, status: PairingStatus(rawValue: v.status.rawValue), codeLength: 6,
                                            validUntil: TimeFormat.iso(v.validUntil), fingerprint: services.fingerprint,
                                            deviceName: v.deviceName, identifier: v.identifier, approved: freeSpace ? true : nil,
                                            code: freeSpace ? v.code : nil))
    }

    /// `key_fingerprint` as an additional field (docs/offen.md 8).
    func withKey<T: Encodable>(_ value: T) -> WithAddition<T> {
        WithAddition(value: value, addition: ["key_fingerprint": services.keyFingerprint])
    }

    private func pairingStatus(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let v = services.pairings.flow(id, now: Posix.now) else {
            return failure(context, k, .notFound, "not_found", Message("pairing_unknown", ["pairing_id": .text(id)]))
        }
        json(context, k, .ok, JSON.encode(flow(v)))
    }

    private func pairingConfirm(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8]) {
        let source = Self.source(context)
        if locked(context, k, source) { return }
        guard let b = readInto(PairingConfirmation.self, context, k, content) else { return }
        guard b.code.utf8.count == 6, b.code.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
            return invalid(context, k, "code", Message("six_digits"))
        }
        let result = services.pairings.confirm(id, code: b.code, now: Posix.now)
        // Guessing across many pairings: every wrong code and every unknown ID counts per source
        switch result {
        case .unknown, .wrong, .finished(.discarded):
            services.audit.writeFile("pairing_code_wrong", from: "address:" + source, target: id, "wrong code or unknown pairing")
            if services.attemptLimit.failure(source, now: Posix.now) { return lock(context, k, source, "too many wrong codes") }
        default: break
        }
        switch result {
        case .unknown:
            failure(context, k, .notFound, "not_found", Message("pairing_unknown", ["pairing_id": .text(id)]))
        case let .finished(status):
            let code = switch status {
            case .paired: "pairing_completed"
            case .discarded: "pairing_discarded"
            default: "pairing_timed_out"
            }
            let m = Message(code, ["pairing_id": .text(id)])
            services.logger.info("\(m.text)")
            failure(context, k, .gone, "pairing_expired", m)
        case let .wrong(remaining):
            services.logger.warning("Pairing \(id): wrong code, \(remaining) attempts left")
            failure(context, k, .badRequest, "code_wrong", Message("code_wrong", ["attempts": .whole(remaining)]))
        case let .correct(v):
            let access = services.access, catalog = services.catalog
            let runtime = services.tokenRuntime
            inPool(context, k, { () throws -> (AccessGrant.Device, AccessGrant.Token, String, Bool) in
                let now = Posix.now
                let g = try access.deviceCreate(name: v.deviceName, kind: v.deviceKind, platform: v.platform,
                                                  client: v.client, capabilities: v.capabilities, now: now)
                let (t, secret, first) = try access.createAfterPairing(name: v.deviceName, device: g.number, validUntil: runtime.map { now + $0 }, now: now)
                // With the kids area on, a new device starts as the strictest child until a parent says whose it is
                if try catalog.kidsPin() != nil, let c = try catalog.strictestChild() { try access.profileChoose(device: g.number, c.number) }
                return (g, t, secret, first)
            }) { (g, t, secret, first) in
                self.services.logger.notice("Pairing \(v.id): \(g.id) \"\(g.name)\" paired, \(t.id) with \(t.permissions.map(\.rawValue).joined(separator: ","))\(first ? " (first pairing: manage)" : "")")
                self.services.audit.writeFile("pairing", from: "address:" + source, target: g.id,
                                             "\"\(g.name)\" paired, \(t.id) with \(t.permissions.map(\.rawValue).joined(separator: ","))")
                let e = PairingResult(deviceId: g.id, token: secret, tokenId: t.id, permissions: t.permissions,
                                        fingerprint: self.services.fingerprint)
                self.json(context, k, .ok, JSON.encode(self.withKey(e)))
            }
        }
    }

    // MARK: Tokens

    private func tokensList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let access = services.access
        inPool(context, k, { try access.tokens() }) { list in
            self.json(context, k, .ok, JSON.encode(Listing(list.map { Token($0) })))
        }
    }

    private func tokenCreate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ from: AccessGrant.Token) {
        guard let a = readInto(TokenCreation.self, context, k, content) else { return }
        let name = a.name.withoutBorder(" ")
        guard !name.isEmpty, name.count <= 64 else { return invalid(context, k, "name", Message("length", ["from": .whole(1), "to": .whole(64)])) }
        guard !a.permissions.isEmpty else { return invalid(context, k, "permissions", Message("at_least_one_permission")) }
        if let x = a.permissions.first(where: { !$0.isKnown }) { return invalid(context, k, "permissions", Message("permission_unknown", ["permission": .text(x.rawValue)])) }
        var to: Int64?
        if let text = a.validUntil {
            guard let z = TimeFormat.fromISO(text) else { return invalid(context, k, "valid_until", Message("timestamp")) }
            guard z > Posix.now else { return invalid(context, k, "valid_until", Message("in_past")) }
            to = z
        }
        let access = services.access
        let validUntil = to
        inPool(context, k, { try access.create(name: name, permissions: a.permissions, validUntil: validUntil, now: Posix.now) }) { (t, secret) in
            self.services.logger.notice("Token \(t.id) \"\(t.name)\" created with \(t.permissions.map(\.rawValue).joined(separator: ","))")
            self.services.audit.writeFile("token_created", from: from.id, target: t.id, "\"\(t.name)\" with \(t.permissions.map(\.rawValue).joined(separator: ","))")
            self.json(context, k, .created, JSON.encode(NewToken(Token(t), token: secret)))
        }
    }

    private func tokenRevoke(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ own: AccessGrant.Token) {
        guard let n = AccessGrant.number(id, prefix: "tok-") else {
            return failure(context, k, .notFound, "not_found", Message("token_unknown", ["token_id": .text(id)]))
        }
        guard n == own.number || own.may(.manage) else {
            return failure(context, k, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text("manage")]))
        }
        let access = services.access
        inPool(context, k, { try access.revokeChain(number: n) }) { gone in
            guard !gone.isEmpty else { return self.failure(context, k, .notFound, "not_found", Message("token_unknown", ["token_id": .text(id)])) }
            self.services.logger.notice("Token \(id) revoked (by \(own.id))")
            self.services.audit.writeFile("token_revoked", from: own.id, target: id, "revoke")
            for g in gone {
                self.services.events.closeNow(token: g)
                self.services.openChannels.closeNow(token: g, except: context.channel)
            }
            self.respond(context, k, .noContent, HTTPHeaders(), body: [])
        }
    }

    /// `POST /me/renew`: new token for the same purpose, the old one expires after 10 minutes.
    private func tokenRenew(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ old: AccessGrant.Token) {
        let access = services.access
        let runtime = services.tokenRuntime
        inPool(context, k, { () throws -> (AccessGrant.Token, String)? in
            let now = Posix.now
            // without a configured lifetime the new token takes over the old one's (90 days, if it had one)
            let to = runtime.map { now + $0 } ?? old.validUntil.map { _ in now + 90 * 86400 }
            return try access.renew(old, validUntil: to, now: now)
        }) { result in
            guard let (t, secret) = result else {
                self.services.logger.warning("Token \(old.id) was already renewed and is trying again")
                self.services.audit.writeFile("token_renewed_rejected", from: old.id, target: old.id, "already renewed")
                return self.failure(context, k, .conflict, "token_renewed", Message("token_renewed"))
            }
            self.services.logger.notice("Token \(old.id) renewed as \(t.id)")
            self.services.audit.writeFile("token_renewed", from: old.id, target: t.id, "\(old.id) expires in 10 minutes")
            self.json(context, k, .created, JSON.encode(NewToken(Token(t), token: secret)))
        }
    }

    /// `GET /audit?limit=&after=`: newest items first; `next` (`a<n>`) fetches the older ones.
    private func auditRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let q = Query(k.uri)
        let limit = q.earliest("limit").flatMap(Int.init) ?? 100
        guard (1...1000).contains(limit) else { return invalid(context, k, "limit", Message("range_between", ["from": .whole(1), "to": .whole(1000)])) }
        if q.earliest("after") == nil, q.earliest("next") != nil { return invalid(context, k, "next", Message("cursor_param_is_after")) }
        var before: Int?
        if let c = q.earliest("after"), !c.isEmpty {
            guard c.first == "a", let n = Int(c.dropFirst()), n >= 0 else { return invalid(context, k, "after", Message("cursor")) }
            before = n
        }
        // in the pool: the audit log reads older pages from its sections on disk (server session 42)
        let audit = services.audit, pageEnd = before
        inPool(context, k, { audit.page(limit: limit, before: pageEnd) }) { s in
            self.json(context, k, .ok, JSON.encode(Listing(s.items, next: s.next.map { "a\($0)" })))
        }
    }

    // MARK: Stream with range

    struct Opened: Sendable {
        var fd: CInt
        var info: Posix.FileInfo
        var name: String
        /// File in the disc image: where its bytes lie in `fd`; nil = whole file.
        var map: [Segment]? = nil
        /// Part of the ETag for files in the disc image (same disc image file, different inner file).
        var identifier = ""
    }

    private func stream(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, id: Int64) {
        let catalog = services.catalog
        let location = Query(k.uri).earliest("location")
        services.pool.runIfActive(eventLoop: context.eventLoop) { () throws -> Opened? in
            guard let d = try catalog.place(variant: id, location: location) else { return nil }
            let (fd, e) = Posix.openWithin(d.fullPath, catalog.allowedRoots)
            guard fd >= 0 else {
                if !catalog.sourceReachable(d) { throw DeliveryError.sourceMissing(d.source) }
                if e == ENOENT { throw catalog.missingError(d) }
                throw DeliveryError.readFile(e)
            }
            var st = stat()
            guard fstat(fd, &st) == 0 else { let e = errno; close(fd); throw DeliveryError.readFile(e) }
            return Opened(fd: fd, info: Posix.info(st), name: d.path)
        }.assumeIsolated().whenComplete { result in
            switch result {
            case .success(nil):
                self.failure(context, k, .notFound, "not_found",
                            location.map { "File dat-\(id) has no location \($0)." } ?? "File dat-\(id) does not exist.")
            case let .success(g?):
                guard context.channel.isActive else { close(g.fd); return }
                self.deliver(context, k, g)
            case let .failure(DeliveryError.sourceMissing(q)):
                self.services.logger.warning("File dat-\(id): source \(q) not reachable")
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "60")
                self.failure(context, k, .serviceUnavailable, "source_unreachable", Message("source_unreachable", ["source_id": .text(q)]), header: h)
            case let .failure(DeliveryError.moving(s)):
                self.moving(context, k, "dat-\(id)", seconds: s)
            case .failure(DeliveryError.fileMissing):
                self.failure(context, k, .notFound, "not_found", Message("file_missing", ["file_id": .text("dat-\(id)")]))
            case let .failure(f):
                self.services.logger.warning("File dat-\(id) not readable: \(f)")
                self.failure(context, k, .internalServerError, "file_unreadable", Message("file_unreadable", ["file_id": .text("dat-\(id)")]))
            }
        }
    }

    func deliver(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ g: Opened) {
        let size = g.info.size
        let etag = "\"\(String(size, radix: 16))-\(String(g.info.changed, radix: 16))\(g.identifier)\""
        let changed = TimeFormat.http(g.info.changed)
        var h = HTTPHeaders()
        h.add(name: "accept-ranges", value: "bytes")
        h.add(name: "etag", value: etag)
        h.add(name: "last-modified", value: changed)
        h.add(name: "content-type", value: MediaKind.contentType(g.name))

        var range = k.headers.first(name: "range")
        if range != nil, let ifRange = k.headers.first(name: "if-range"), !Self.ifRangeMatches(ifRange, etag: etag, changed: changed) {
            range = nil   // file has changed: whole file instead of part
        }
        let status: HTTPResponseStatus
        let byteRange: Range<UInt64>
        switch RangeRequest.evaluate(range, size: size) {
        case .whole:
            status = .ok
            byteRange = 0..<size
        case let .part(r):
            status = .partialContent
            byteRange = r.lowerBound..<(r.upperBound + 1)
            h.add(name: "content-range", value: "bytes \(r.lowerBound)-\(r.upperBound)/\(size)")
        case .unsatisfiable:
            close(g.fd)
            h.add(name: "content-range", value: "bytes */\(size)")
            h.replaceOrAdd(name: "content-type", value: "application/problem+json")
            let p = Problem(status: 416, code: .rangeUnsatisfiable, detail: "Range outside of \(size) bytes")
            return respond(context, k, .rangeNotSatisfiable, h, body: JSON.encode(p))
        }
        h.add(name: "content-length", value: String(byteRange.count))
        writeHeader(context, k, status, h)
        if k.method == .HEAD || byteRange.isEmpty {
            close(g.fd)
            return stop(context, k, status: status, bytes: 0)
        }
        let a = Delivery(context: context, fd: g.fd, range: byteRange, map: g.map, pool: services.pool,
                             blockSize: services.blockSize, readAhead: services.readAhead,
                             snapshot: services.bufferLevel, playback: !fromConverter, measuredValues: services.measuredValues) { result in
            self.delivery = nil
            switch result {
            case let .success(n):
                self.stop(context, k, status: status, bytes: n)
            case let .failure(f):
                // Header with Content-Length is already out: only closing the connection shows the error.
                self.services.logger.warning("Delivery \(k.uri) aborted: \(f)")
                context.close(promise: nil)
            }
        }
        delivery = a
        a.start()
    }

    /// If-Range (RFC 9110 13.1.5): strong ETag comparison or exactly the same date.
    static func ifRangeMatches(_ value: String, etag: String, changed: String) -> Bool {
        let w = value.withoutBorder(" \t")
        if w.hasPrefix("W/") { return false }
        if w.hasPrefix("\"") { return w == etag }
        return w == changed
    }

    /// 503 `file_moving` with `Retry-After`: the file is missing at its path, ingest will soon settle whether
    /// it was only moved (Catalog+Motion.swift). After that the same identifier applies at the new path, or 404.
    func moving(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, seconds: Int) {
        var h = HTTPHeaders()
        h.add(name: "retry-after", value: String(max(1, seconds)))
        failure(context, k, .serviceUnavailable, "file_moving", Message("file_moving", ["file_id": .text(id), "seconds": .whole(max(1, seconds))]), header: h)
    }

    // MARK: Responses

    func json(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus, _ body: [UInt8],
                      header: HTTPHeaders = HTTPHeaders()) {
        var h = header
        h.add(name: "content-type", value: "application/json; charset=utf-8")
        h.add(name: "cache-control", value: "no-store")
        respond(context, k, status, h, body: body)
    }

    /// Error with free text: `detail_code` is then the coarse `code`.
    func failure(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                        _ code: String, _ detail: String, header: HTTPHeaders = HTTPHeaders()) {
        failure(context, k, status, code, detail, detailCode: code, values: nil, header: header)
    }

    /// Error with a message code (CineviaProtocol/Message.swift).
    func failure(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                        _ code: String, _ m: Message, header: HTTPHeaders = HTTPHeaders()) {
        failure(context, k, status, code, m.text, detailCode: m.code, values: m.valuesOrNil, header: header)
    }

    /// With `job_id` in the error (`409 scan_running`: the scan that is already running).
    func failure(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                _ code: String, _ m: Message, jobId: String) {
        failure(context, k, status, code, m.text, detailCode: m.code, values: m.valuesOrNil, header: HTTPHeaders(), jobId: jobId)
    }

    private func failure(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                        _ code: String, _ detail: String, detailCode: String, values: [String: JSONValue]?, header: HTTPHeaders,
                        jobId: String? = nil) {
        var h = header
        h.add(name: "content-type", value: "application/problem+json")
        h.add(name: "cache-control", value: "no-store")
        let p = Problem(status: Int(status.code), code: ErrorCode(rawValue: code), detail: detail, title: status.reasonPhrase,
                       jobId: jobId, detailCode: detailCode, detailValues: values)
        respond(context, k, status, h, body: JSON.encode(p))
    }

    func notRegistered(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ detail: Message) {
        var h = HTTPHeaders()
        h.add(name: "www-authenticate", value: "Bearer")
        failure(context, k, .unauthorized, "not_authenticated", detail, header: h)
    }

    /// `400` for a field; the reason is itself a message (`detail_values.message_code`, protocol/messages.md).
    func invalid(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ field: String, _ reason: Message) {
        failure(context, k, .badRequest, "invalid_request", Message("field_invalid", ["field": .text(field)]).withPart("message", reason))
    }

    /// Read a JSON body; on errors the response (400) is already written.
    func readInto<T: Decodable>(_ type: T.Type, _ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) -> T? {
        guard !content.isEmpty else {
            failure(context, k, .badRequest, "invalid_request", Message("json_missing"))
            return nil
        }
        do { return try JSON.decode(type, content) } catch {
            failure(context, k, .badRequest, "invalid_request", JSON.message(error))
            return nil
        }
    }

    func respond(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus,
                          _ headerLines: HTTPHeaders, body: [UInt8]) {
        var h = headerLines
        var body = body
        if legacyV1, LegacyV1.isJSON(h.first(name: "content-type")) { body = LegacyV1.responseBody(body) }
        if legacyV1, let l = h.first(name: "location") { h.replaceOrAdd(name: "location", value: LegacyV1.location(l)) }
        if status != .noContent { h.replaceOrAdd(name: "content-length", value: String(body.count)) }
        writeHeader(context, k, status, h)
        if k.method != .HEAD, !body.isEmpty {
            services.measuredValues.sent(body.count)
            context.write(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: body)))), promise: nil)
        }
        stop(context, k, status: status, bytes: UInt64(body.count))
    }

    func writeHeader(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ status: HTTPResponseStatus, _ headerLines: HTTPHeaders) {
        var h = headerLines
        h.add(name: "server", value: "\(Product.name)/\(Product.version)")
        h.add(name: "date", value: TimeFormat.http(Posix.now))
        // Never interpret images (including thumbnails from the converter) and JSON as anything else
        if !h.contains(name: "x-content-type-options") { h.add(name: "x-content-type-options", value: "nosniff") }
        if !k.isKeepAlive { h.add(name: "connection", value: "close") }
        corsHeader(k, &h)
        services.measuredValues.request(route: route, method: k.method.rawValue, status: status.code)
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: k.version, status: status, headers: h))), promise: nil)
    }

    func stop(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, status: HTTPResponseStatus, bytes: UInt64) {
        services.logger.debug("\(k.method) \(k.uri) \(status.code) \(bytes)")
        let done = context.writeAndFlush(wrapOutboundOut(.end(nil)))
        if !k.isKeepAlive {
            let channel = context.channel
            done.whenComplete { _ in channel.close(promise: nil) }
        }
    }
}
