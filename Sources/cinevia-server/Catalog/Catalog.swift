#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol
import Logging
import NIOConcurrencyHelpers

/// Catalog in SQLite (docs/analyse.md 4.1, docs/server.md "Catalog"):
///
/// - `file`: every file of the sources, one row per path (a `Location` in the protocol, `ort-<n>`).
/// - `title`: movie or episode with `Identity` (JSON), `tit-<n>`.
/// - `variant`: playable variant of a title at a location, for disc images with a playlist
///   (a `File` in the protocol, `dat-<n>`), with `Tech` (JSON) from the file header.
/// - `job`: conversions (Catalog+Jobs.swift).
final class Catalog: @unchecked Sendable {
    struct Source: Sendable, Equatable {
        /// Short name for the API (last path component, with a number on a tie).
        var name: String
        var path: String
        var id: String { "qu-" + name }
    }

    /// A file on disk.
    struct Place: Sendable, Equatable {
        var id: Int64
        var source: String
        var path: String
        var size: UInt64
        var changed: Int64
        var fullPath: String
        /// Folder of the source; if it is missing, the source is unreachable (mount gone), not the file.
        var sourcePath: String
        var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    }

    struct Ingest: Sendable, Equatable {
        var new = 0, changed = 0, removed = 0, total = 0
        var titleNew = 0, titleRemoved = 0
        /// Files whose tech data this run read (new, changed, or to be re-read once)
        var techRead = 0
        /// Files that became a double of another one in this run (hardlink, symlink).
        var double = 0
        /// Titles that were absorbed into another one (same movie, Catalog+Merge).
        var merged = 0
        /// Files that were still growing during the ingest (copy in progress); their tech data comes with the next run.
        var stillWritten = 0
        /// Files this run newly misses but whose sidecar is still there (they stay with `missing`),
        /// and missing ones that are back (server session 20).
        var missing = 0, againPresent = 0
        /// Files that moved to another path or into another source (server session 21)
        var moved = 0
        /// Files from which foreign variants went back to their missing file (Catalog+Double, repair)
        var doubleRepaired = 0
        /// Files whose tech read the read throttle held back (a stream was running).
        var throttled = 0

        /// Add up runs over several sources (`total` is then: files of these sources). Before, the log
        /// reported only the numbers of the last source after "change in mediathek, archiv"
        /// (nineteenth run on the Pi).
        static func + (a: Ingest, b: Ingest) -> Ingest {
            var r = a
            r.new += b.new; r.changed += b.changed; r.removed += b.removed; r.total += b.total
            r.titleNew += b.titleNew; r.titleRemoved += b.titleRemoved; r.techRead += b.techRead
            r.double += b.double; r.merged += b.merged; r.stillWritten += b.stillWritten
            r.missing += b.missing; r.againPresent += b.againPresent; r.moved += b.moved; r.throttled += b.throttled
            r.doubleRepaired += b.doubleRepaired
            return r
        }
    }

    static let schemaVersion = 4
    /// Schema number of the database when a newer server wrote it (rollback to this version), otherwise nil.
    let newerSchema: Int?
    let db: Database
    private(set) var sources: [Source] = []
    var lastRun: Int64 = 0
    var logger = Logger(label: "catalog")
    /// For SSE; without it the catalog runs just the same (commands, tests).
    var events: Events?
    /// Audit for changes without a caller (move during ingest); without it the catalog runs just the same.
    var audit: Audit?
    /// Last pickup per converter token, in memory only (`JobOverview.converter`, `/health`).
    let converterMessages = ConverterMessages()
    /// Receipt confirmation of dispatched jobs (server session 52).
    let receipt = ReceiptConfirmation()
    /// Short forms of all titles for list and search; nil after every change.
    var titleMemory: [TitleLine]? { didSet { fskMemory = nil } }
    /// FSK rating and series per title from `titleMemory` for the media lock (per request, for HLS per segment); dropped with
    /// every change of the memory (list 15 item 3).
    var fskMemory: [Int64: TitleAccess]?
    /// Profiles (few), nil after every change (Catalog+Profile.swift).
    var profileMemory: [ProfileLine]?
    /// Hash of the parent PIN, nil inside: kids area off; nil outside: not read yet (Catalog+Kids.swift).
    var kidsPinMemory: String??
    /// Configuration `conversionNightWindow` and `conversionOrder` (Catalog+VideoJob.swift).
    var conversionNightWindow: NightWindow?
    var conversionOrder = "continue_watching"
    /// At most this many `convert_video` jobs run concurrently or start per day (server session 19,
    /// `GET/PATCH /settings`); nil = no limit.
    var conversionConcurrent: Int?
    var conversionsPerDay: Int?
    /// Recognize subtitles automatically at night (server session 59, Catalog+SubtitlePlan.swift): on/off, jobs per night
    /// (nil = no limit) and the languages (ISO 639-2/B) of the eligible tracks.
    var subtitleAutomatic = true
    var subtitlePerDay: Int? = Catalog.subtitlePerDayStandard
    var subtitleLanguages = Catalog.subtitleLanguagesStandard
    /// Show stills only after approval (setting `still_approval`, server session 73, task 68).
    var stillApproval = true
    /// Companion audio (server task 70, Catalog+CompanionAudioPlan.swift): automatic queue on/off (default off), why
    /// it is paused, variants whose preparation failed (since startup), and whether a stream is running right now (self-created
    /// jobs do not start then).
    var companionAudioAutomatic = false
    var companionAudioPaused: String?
    var companionAudioImpossible = Set<Int64>()
    var playbackRunning: (@Sendable () -> Bool)?
    /// Like `playbackRunning`, but without what converters fetch.
    var someoneWatching: (@Sendable () -> Bool)?
    /// Check files for places the disc could not be read (Catalog+Integrity.swift; configuration `integrityCheck`).
    var integrityOn = true
    let integrityRun = NIOLockedValueBox(IntegrityRun())
    /// Per source path: files (relative) of which only the sidecar is present (last ingest). For
    /// `skipped` when enqueuing: DVD images that were moved or deleted.
    var orphanedSidecars: [String: [String]] = [:]
    /// Import onto a second server: variants from the export per full path and the titles already created
    /// per title number of the export (Catalog+Export.swift, `defaultsSet`).
    var defaults: [String: [Default]] = [:]
    /// Files (`file.id`) that were still growing during the last ingest: their titles are `being_copied`.
    var beingCopied = Set<Int64>()
    /// Files whose header was unreadable on the last attempt, with the state (`size-changed`) of that
    /// attempt. Same state: no new attempt until the next startup (soak server session 37: otherwise
    /// every ingest, even the observer's for a single new file, re-read all broken files of all sources,
    /// during a stream with the read throttle's seek cost per file).
    var techFailedAttempt: [Int64: String] = [:]
    var defaultTitle: [Int64: Int64] = [:]
    /// `existing.csv` for suggestions (configuration `inventoryList`), otherwise nil.
    var existing: Match.Inventory?
    /// Write sidecars next to the files (configuration `sidecars`); off for read-only sources
    /// or a second instance on the same sources.
    var sidecarsOn = true
    /// One-time repair of wrong doubles during ingest (configuration `doubleRepair`, Catalog+Double); default off
    var doubleRepairOn = false
    /// Dry run of the repair: once per startup, log only (configuration `doubleRepairProbe`)
    var doubleRepairProbe = false
    /// Follow links out of the sources (configuration `linksAfterOutside`, LinkRule.swift); default on
    var linksAfterOutside = true
    /// Folders without links, into which no link may ever lead: the data directory (set at startup)
    var linkLocked: [String] = []
    /// Per source path the links of the last ingest (Catalog+Links.swift); also in `meta` (`linked`), so that the targets
    /// are served after a restart even before the first ingest.
    var linked: [String: [Linked]] = [:]
    /// Per source path what the last scan found out about mounted and kept folders (Catalog+Kept.swift); also in `meta`.
    var sourceState: [String: SourceState] = [:]
    /// Titles whose sidecar could not be written last time (Catalog+CatchUp.swift); also in `meta`
    /// (`sidecar_open`), so that a restart does not forget them. nil = not yet read from `meta`.
    var sidecarOpen: Set<Int64>?
    /// Per source path the existing files the server may not read (permissions), from the last full ingest.
    var unreadable: [String: [String]] = [:]
    /// Folders per source that the observer cannot watch (usually permissions), from the last reconciliation
    /// (server session 71); `unreadable_folder` in `GET /sources`.
    var notObservable: [String: [String]] = [:]
    /// Second look before reading the header: look again at a file changed less than 60 s ago after this
    /// many seconds; if its size or time changed, it is still being
    /// written and stays without tech data until the next run. 0 = immediately (tests); the server: 2.
    var secondLookSeconds: Double = 0
    /// Throttles tech reads, header checksums and checksums while a stream is running (ReadThrottle.swift). nil = never.
    var readThrottle: ReadThrottle?
    /// Observer: if an ingest is pending for the source (path) after a change to the file (full path), in
    /// how many seconds (Catalog+Motion.swift). nil = no observer.
    var pending: (@Sendable (_ source: String, _ file: String) -> Int64?)?
    /// How long after a lookup whose images Commons did not deliver the title is asked again.
    var imageRetrySeconds: Int64 = 3600
    /// Reason not to ingest because the data folder is short of space (`SpaceWatch`); nil = no limit.
    var spaceLow: (@Sendable () -> Message?)?
    /// Sources (paths) whose ingest the observer triggered, with the time (monotonic clock).
    let triggeredStatus = NIOLockedValueBox<[String: Double]>([:])
    /// Runs of `ingest` since startup, for `GET /metrics` (server session 36).
    struct IngestState: Sendable, Equatable {
        var runs: UInt64 = 0
        var secondsTotal: Double = 0
        var techTotal: UInt64 = 0
        /// Last finished run: duration, files with tech data read, of these throttled.
        var lastSeconds: Double?
        var lastTech = 0
        var lastThrottled = 0
        /// If a run is in progress, since when (monotonic clock).
        var runningSince: Double?
        /// The same as wall clock (seconds since 1970) for `ingest` in `GET /settings` (server session 45).
        var runningSinceWall: Int64?
        /// Step of the current run: `files`, `tech`, `completion`.
        var step: String?
        /// Step `tech`: read and open in this run.
        var runTechDone = 0
        var runTechOpen = 0
        /// End of the last finished run (wall clock).
        var lastEnd: Int64?
    }
    let ingestState = NIOLockedValueBox(IngestState())

    /// `ingest` in `GET /settings` (server session 45): the current run with step, tech and throttle, otherwise the last one.
    func ingestStatus() -> IngestStatus {
        let s = ingestState.withLockedValue { $0 }
        var e = IngestStatus(last: s.lastEnd.map(TimeFormat.iso), lastSeconds: s.lastSeconds.map { ($0 * 10).rounded() / 10 },
                              lastTech: s.lastEnd == nil ? nil : s.lastTech)
        guard let since = s.runningSinceWall else { return e }
        e.runningSince = TimeFormat.iso(since)
        e.step = s.step
        if s.step == "tech" { e.techDone = s.runTechDone; e.techTotal = s.runTechOpen }
        if let l = readThrottle?.situation() {
            e.throttle = l.stream ? (l.last ? "stream_and_load" : "stream") : (l.last ? "load" : nil)
        }
        return e
    }
    /// Playback states not yet in the database (Catalog+PlaybackProgress.swift); only under `db.withLock`.
    var progressOpen = ProgressOpen()
    /// For this many seconds the catalog collects playback states before writing them; 0 = each one immediately
    /// (configuration `progressSaveSeconds`; tests and commands without a server: immediately).
    var progressSaveSeconds: Double = 0
    /// Per source (path) the time of the last full ingest that found nothing to change and therefore wrote nothing
    /// (`ingestUnchanged`); `last_seen` then reports this time. Only under `db.withLock`, in memory only.
    var lastLook: [String: Int64] = [:]
    /// Ingest runs that wrote nothing, since startup.
    var ingestWithoutWrite = 0
    /// Checksums outside the night window: how often (seconds) the scan checks (shorter in tests).
    var checkWaitTick: Double = 5
    /// Runs of `ingest` one after another (schedule, MCP `scan_source`).
    private let row = Row()

    init(path: String) throws {
        db = try Database(path: path)
        newerSchema = try db.texts("SELECT value FROM meta WHERE key = ?", "schema").first.flatMap { Int($0) }.flatMap { $0 > Self.schemaVersion ? $0 : nil }
        // Whoever reads or changes the playback state table first sees the pending ones in it
        db.prework = .init(pattern: ["FROM progress", "INTO progress", "JOIN progress", "UPDATE progress"]) { [unowned self] in
            try self.progressSaveInLock()
        }
        try db.withLock {
            try db.run("""
                CREATE TABLE IF NOT EXISTS file (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    source TEXT NOT NULL,
                    path TEXT NOT NULL,
                    size INTEGER NOT NULL,
                    changed INTEGER NOT NULL,
                    watched INTEGER NOT NULL,
                    UNIQUE (source, path)
                );
                CREATE TABLE IF NOT EXISTS title (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind TEXT NOT NULL,
                    identity TEXT NOT NULL,
                    version INTEGER NOT NULL DEFAULT 1,
                    created INTEGER NOT NULL,
                    changed INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS variant (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    title INTEGER NOT NULL,
                    place INTEGER NOT NULL,
                    playlist TEXT NOT NULL DEFAULT '',
                    role TEXT NOT NULL,
                    derived_from INTEGER,
                    label TEXT,
                    kind TEXT NOT NULL,
                    tech TEXT NOT NULL,
                    UNIQUE (place, playlist)
                );
                CREATE INDEX IF NOT EXISTS variant_title ON variant (title);
                CREATE TABLE IF NOT EXISTS job (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind TEXT NOT NULL,
                    status TEXT NOT NULL,
                    title INTEGER,
                    variant INTEGER,
                    creation TEXT NOT NULL,
                    progress REAL,
                    message TEXT,
                    created INTEGER NOT NULL,
                    started INTEGER,
                    finished INTEGER,
                    editor TEXT,
                    editor_token INTEGER,
                    deadline INTEGER,
                    deadline_to INTEGER,
                    result INTEGER
                );
                CREATE TABLE IF NOT EXISTS progress (
                    title INTEGER PRIMARY KEY,
                    variant INTEGER,
                    position REAL NOT NULL,
                    duration REAL,
                    watched INTEGER NOT NULL,
                    changed INTEGER NOT NULL,
                    device INTEGER
                );
                CREATE TABLE IF NOT EXISTS list_item (
                    list TEXT NOT NULL,
                    account TEXT NOT NULL,
                    title INTEGER NOT NULL,
                    added INTEGER NOT NULL,
                    PRIMARY KEY (list, account, title)
                );
                CREATE INDEX IF NOT EXISTS list_item_title ON list_item (title);
                CREATE INDEX IF NOT EXISTS list_item_account ON list_item (account);
                CREATE TABLE IF NOT EXISTS offset (
                    variant INTEGER PRIMARY KEY,
                    audio_ms INTEGER NOT NULL,
                    subtitle_ms INTEGER NOT NULL,
                    changed INTEGER NOT NULL,
                    device INTEGER
                );
                CREATE TABLE IF NOT EXISTS lookup (
                    title INTEGER PRIMARY KEY,
                    snapshot TEXT NOT NULL,
                    candidates TEXT NOT NULL,
                    poster TEXT,
                    checked INTEGER NOT NULL,
                    backdrop TEXT
                );
                CREATE TABLE IF NOT EXISTS series_lookup (
                    series TEXT PRIMARY KEY,
                    snapshot TEXT NOT NULL,
                    candidate TEXT,
                    poster TEXT,
                    checked INTEGER NOT NULL,
                    backdrop TEXT
                );
                CREATE TABLE IF NOT EXISTS separated (
                    a INTEGER NOT NULL,
                    b INTEGER NOT NULL,
                    PRIMARY KEY (a, b)
                );
                INSERT OR IGNORE INTO meta VALUES ('schema', '\(Self.schemaVersion)');
                """)
            try checkReportTable()
            try performanceReportTable()
            try integrityTable()
            try metadataTable()
            try profileTable()
            try kidsTable()
            try kidsTimesTable()
            try storeTables()
            try languageCodesRewrite()
            // Schema 1 -> 2: tech status per file
            if try !columnPresent("file", "tech_status") {
                try db.run("ALTER TABLE file ADD COLUMN tech_status TEXT")
            }
            // Hardlinks and symlinks to the same file: one file with several locations (addendum e)
            if try !columnPresent("file", "node") {
                try db.run("ALTER TABLE file ADD COLUMN node TEXT; ALTER TABLE file ADD COLUMN double_from INTEGER")
            }
            // File missing, its sidecar is still there (server session 20): since when, otherwise NULL
            if try !columnPresent("file", "missing") { try db.run("ALTER TABLE file ADD COLUMN missing INTEGER") }
            // Header checksum for moves (server session 21): SHA-256 over size, first and last MiB
            if try !columnPresent("file", "header") { try db.run("ALTER TABLE file ADD COLUMN header TEXT") }
            // SHA-256 of the whole file (server session 27): only from a scan with `checksums`
            if try !columnPresent("file", "sha256") { try db.run("ALTER TABLE file ADD COLUMN sha256 TEXT") }
            // Run in which the file was first seen (server session 80): a double must already have existed when the
            // vanished file was last seen. NULL for rows from before.
            if try !columnPresent("file", "first_time") { try db.run("ALTER TABLE file ADD COLUMN first_time INTEGER") }
            try db.run("CREATE INDEX IF NOT EXISTS file_size ON file (size)")
            // Thumbnail per title (server session 22, job `thumbnail`): poster fallback for DVD titles
            // without an image from Wikidata/TMDB. In the catalog so that backup and restore include it.
            try db.run("""
                CREATE TABLE IF NOT EXISTS thumbnail (
                    title INTEGER PRIMARY KEY,
                    image BLOB NOT NULL,
                    width INTEGER,
                    height INTEGER,
                    second REAL,
                    job INTEGER,
                    created INTEGER NOT NULL
                )
                """)
            // Still from the title's own variant (server session 73, job `backdrop`): backdrop fallback
            try db.run("""
                CREATE TABLE IF NOT EXISTS backdrop_image (
                    title INTEGER PRIMARY KEY,
                    image BLOB NOT NULL,
                    width INTEGER,
                    height INTEGER,
                    second REAL,
                    job INTEGER,
                    variant INTEGER,
                    created INTEGER NOT NULL
                )
                """)
            // Approval of stills (server session 73, task 68): `unchecked` until someone with `manage` approves;
            // discarded positions per title, so that the next job avoids them
            if try !columnPresent("backdrop_image", "approval") {
                try db.run("ALTER TABLE backdrop_image ADD COLUMN approval TEXT NOT NULL DEFAULT 'unchecked'; ALTER TABLE backdrop_image ADD COLUMN checked INTEGER")
            }
            try db.run("""
                CREATE TABLE IF NOT EXISTS background_discarded (
                    title INTEGER NOT NULL,
                    second REAL,
                    job INTEGER,
                    discarded INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS background_discarded_title ON background_discarded(title)
                """)
            // Logo per TMDB entry (server session 73, image kind `logo`): address or NULL (checked, none)
            try db.run("""
                CREATE TABLE IF NOT EXISTS logo (
                    kind TEXT NOT NULL,
                    tmdb INTEGER NOT NULL,
                    address TEXT,
                    language TEXT,
                    checked INTEGER NOT NULL,
                    PRIMARY KEY (kind, tmdb)
                )
                """)
            // Companion audio (server task 70): audio files per variant, own IDs (Catalog+CompanionAudio.swift)
            try companionAudioTable()
            for z in try companionAudioUnreadable() {
                logger.error("Companion audio \(z.source)/\(z.path) (\(Self.fileId(z.variant))): catalog entry unreadable, the audio file is not offered")
            }
            // Remaining time per job (server session 15, convert_video)
            if try !columnPresent("job", "remaining_time") { try db.run("ALTER TABLE job ADD COLUMN remaining_time INTEGER") }
            // Code and values of the converter's message (server session 18, self-check)
            if try !columnPresent("job", "message_code") {
                try db.run("ALTER TABLE job ADD COLUMN message_code TEXT; ALTER TABLE job ADD COLUMN message_values TEXT")
            }
            // Target of a result before renaming `.part` (server session 41): if the server fails between
            // renaming and recording, the next startup records the file as the result (Catalog+Restart.swift)
            if try !columnPresent("job", "result_target") { try db.run("ALTER TABLE job ADD COLUMN result_target TEXT") }
            // What the server did with the result (server session 71): `Job.result` as JSON, e.g.
            // `{"forced": true, "items": 7}` for `recognize_subtitles`
            if try !columnPresent("job", "result_info") { try db.run("ALTER TABLE job ADD COLUMN result_info TEXT") }
            // Backdrops (server session 12): address per title and series, snapshot 6 or 2 fetches them later
            for t in ["lookup", "series_lookup"] where try !columnPresent(t, "backdrop") {
                try db.run("ALTER TABLE \(t) ADD COLUMN backdrop TEXT")
            }
            // Load test (offen.md 56): locations of a file (every stream), doubles during ingest,
            // job for a converted variant. Partial indexes, the columns are mostly NULL.
            try db.run("""
                CREATE INDEX IF NOT EXISTS file_double ON file (double_from) WHERE double_from IS NOT NULL;
                CREATE INDEX IF NOT EXISTS file_node ON file (node) WHERE node IS NOT NULL;
                CREATE INDEX IF NOT EXISTS job_result ON job (result) WHERE result IS NOT NULL;
                CREATE INDEX IF NOT EXISTS variant_role ON variant (role);
                """)
            // Schema < 4: re-read disc images (DVD tech data from the IFO files)
            let old = try db.texts("SELECT value FROM meta WHERE key = ?", "schema").first.flatMap { Int($0) } ?? 0
            if old < 4 {
                try db.run("UPDATE file SET tech_status = NULL WHERE lower(path) LIKE '%.iso' OR lower(path) LIKE '%.img'")
            }
            try mainPlaylistNewChoose()
            // Channel count of Blu-ray audio tracks from the stream (offen.md 44): re-read Blu-ray images once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "bd_channels").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL
                    WHERE id IN (SELECT place FROM variant WHERE lower(playlist) LIKE '%.mpls');
                    INSERT OR REPLACE INTO meta VALUES ('bd_channels', '1')
                    """)
            }
            // AC-3 core in E-AC-3 on Blu-ray (offen.md 51): re-read variants with E-AC-3 in disc images and M2TS once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "eac3_core").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL WHERE id IN (SELECT place FROM variant WHERE tech LIKE '%"eac3"%')
                      AND (lower(path) LIKE '%.iso' OR lower(path) LIKE '%.img' OR lower(path) LIKE '%.m2ts' OR lower(path) LIKE '%.mts' OR lower(path) LIKE '%.ts');
                    INSERT OR REPLACE INTO meta VALUES ('eac3_core', '1')
                    """)
            }
            // Number of angles in tech.playlist (server session 29): re-read disc images once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "angle_count").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL WHERE lower(path) LIKE '%.iso' OR lower(path) LIKE '%.img';
                    INSERT OR REPLACE INTO meta VALUES ('angle_count', '1')
                    """)
            }
            // HD DVD images were unknown: re-read images without tech data once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "hddvd").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL WHERE (lower(path) LIKE '%.iso' OR lower(path) LIKE '%.img')
                      AND id IN (SELECT place FROM variant WHERE json_extract(tech, '$.video') IS NULL);
                    INSERT OR REPLACE INTO meta VALUES ('hddvd', '1')
                    """)
            }
            // Tech data of loose streams (offen.md 40): up to session 4 only the container, re-read once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "stream_tech").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL WHERE lower(path) LIKE '%.m2ts' OR lower(path) LIKE '%.mts'
                      OR lower(path) LIKE '%.ts' OR lower(path) LIKE '%.vob' OR lower(path) LIKE '%.mpg' OR lower(path) LIKE '%.mpeg';
                    INSERT OR REPLACE INTO meta VALUES ('stream_tech', '1')
                    """)
            }
            // Pulldown and interlacing from the stream (offen.md 44): re-read loose streams and DVD images once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "pulldown").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL WHERE lower(path) LIKE '%.vob' OR lower(path) LIKE '%.mpg'
                      OR lower(path) LIKE '%.mpeg' OR lower(path) LIKE '%.ts' OR lower(path) LIKE '%.m2ts' OR lower(path) LIKE '%.mts'
                      OR ((lower(path) LIKE '%.iso' OR lower(path) LIKE '%.img')
                          AND id NOT IN (SELECT place FROM variant WHERE lower(playlist) LIKE '%.mpls'));
                    INSERT OR REPLACE INTO meta VALUES ('pulldown', '1')
                    """)
            }
            // Display and aspect ratio (server session 16): re-read Matroska and DVD images once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "display").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL WHERE lower(path) LIKE '%.mkv' OR lower(path) LIKE '%.mka' OR lower(path) LIKE '%.webm'
                      OR ((lower(path) LIKE '%.iso' OR lower(path) LIKE '%.img')
                          AND id NOT IN (SELECT place FROM variant WHERE lower(playlist) LIKE '%.mpls'));
                    INSERT OR REPLACE INTO meta VALUES ('display', '1')
                    """)
            }
            // Display for transport streams and Blu-ray (server session 17): re-read loose streams and Blu-ray images once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "display_ts").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL WHERE lower(path) LIKE '%.ts' OR lower(path) LIKE '%.m2ts' OR lower(path) LIKE '%.mts'
                      OR lower(path) LIKE '%.mpg' OR lower(path) LIKE '%.mpeg'
                      OR id IN (SELECT place FROM variant WHERE lower(playlist) LIKE '%.mpls');
                    INSERT OR REPLACE INTO meta VALUES ('display_ts', '1')
                    """)
            }
            // Pulldown of NTSC program streams above about 6 Mbit/s went undetected, films counted as interlaced: re-read those once
            if try db.texts("SELECT value FROM meta WHERE key = ?", "pulldown_bitrate").first != "1" {
                try db.run("""
                    UPDATE file SET tech_status = NULL WHERE (lower(path) LIKE '%.vob' OR lower(path) LIKE '%.mpg' OR lower(path) LIKE '%.mpeg'
                        OR lower(path) LIKE '%.iso' OR lower(path) LIKE '%.img')
                      AND id IN (SELECT place FROM variant WHERE json_extract(tech, '$.video.codec') = 'mpeg2' AND json_extract(tech, '$.video.height') IN (240, 480)
                          AND json_extract(tech, '$.video.movie_frame_rate') IS NULL);
                    INSERT OR REPLACE INTO meta VALUES ('pulldown_bitrate', '1')
                    """)
            }
            // Schema 2 -> 3: do not reassign IDs after deletion
            try db.transaction { for t in ["file", "title", "variant", "job"] { try db.withAutoincrement(t) } }
            // Never lower the number of a newer server: it would take its data for old and convert it once more
            if newerSchema == nil { try db.run("UPDATE meta SET value = '\(Self.schemaVersion)' WHERE key = 'schema'") }
            let s = try db.instruction("SELECT coalesce(max(watched), 0) FROM file")
            if try s.line() { lastRun = s.number(0) }
        }
        linkedLoad()
        keptLoad()
    }

    func columnPresent(_ table: String, _ column: String) throws -> Bool {
        let s = try db.instruction("SELECT count(*) FROM pragma_table_info('\(table)') WHERE name = ?")
        s.bindTo(1, column)
        return try s.line() && s.number(0) > 0
    }

    /// `path` is `folder` or lies inside it (both relative to the source).
    static func liesUnder(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder + "/")
    }

    static func sources(off paths: [String]) -> [Source] {
        var watched: [String: Int] = [:]
        return paths.map { p in
            let base = p.split(separator: "/").last.map(String.init) ?? "source"
            let n = watched[base, default: 0]
            watched[base] = n + 1
            return Source(name: n == 0 ? base : "\(base)-\(n + 1)", path: p)
        }
    }

    func source(path: String) -> Source? { sources.first { $0.path == path } }

    /// Folders of the sources (for `is_source` in `GET /setup/drives`).
    func sourcesPaths() -> [String] { db.withLock { sources.map(\.path) } }

    /// Set sources without ingesting (startup: the server listens before the first ingest).
    func sourcesSet(_ q: [Source]) { db.withLock { sources = q } }

    /// Files in the catalog (startup: empty = ingest before listening).
    func filesCount() throws -> Int {
        try db.withLock {
            let s = try db.instruction("SELECT count(*) FROM file")
            return try s.line() ? Int(s.number(0)) : 0
        }
    }

    // MARK: Ingest

    /// Re-reads all sources, then tech data and titles for new and changed files. Files
    /// keep their ID as long as source and path stay the same. If the folder of a source
    /// is not there (mount gone), its files and titles stay.
    /// With `only` the run reads only this source; the others stay untouched. With `subfolder`
    /// (relative to `only`, `POST /sources/{id}/scan` with `path`) only this folder of the source: files
    /// outside count as seen and stay as they are.
    @discardableResult
    func ingest(_ sources: [Source], only: Source? = nil, subfolder: String? = nil, started: (@Sendable () -> Void)? = nil) async throws -> Ingest {
        await row.enter()
        started?()
        let start = RequestLimit.clock()
        ingestState.withLockedValue { s in
            s.runningSince = start; s.runningSinceWall = Posix.now; s.step = "files"; s.runTechDone = 0; s.runTechOpen = 0
        }
        func done(_ e: Ingest?) {
            let d = RequestLimit.clock() - start
            triggeredHandled(sources, only: only, start: start)
            ingestState.withLockedValue { s in
                s.runningSince = nil
                s.runningSinceWall = nil
                s.step = nil
                s.lastEnd = Posix.now
                s.runs &+= 1
                s.secondsTotal += d
                s.lastSeconds = d
                s.techTotal &+= UInt64(e?.techRead ?? 0)
                s.lastTech = e?.techRead ?? 0
                s.lastThrottled = e?.throttled ?? 0
            }
        }
        do {
            let e = try await ingestInner(sources, only: only, subfolder: only == nil ? nil : subfolder)
            done(e)
            await row.leave()
            return e
        } catch {
            done(nil)
            await row.leave()
            throw error
        }
    }

    private func ingestInner(_ sources: [Source], only: Source?, subfolder: String?) async throws -> Ingest {
        let (files, moves) = try ingestFiles(sources, only: only, subfolder: subfolder)
        var e = files
        let open = try db.withLock { try techOpen().filter { techFailedAttempt[$0.id] != Self.snapshot($0) } }
        ingestState.withLockedValue { $0.step = "tech"; $0.runTechOpen = open.count; $0.runTechDone = 0 }
        var written: [String] = []
        var copied = Set<Int64>()
        // During a stream, give the player priority (finding on the Pi: crackling audio during ingest under
        // iowait): tech reads go through the read throttle (`followUp`)
        let waitedBefore = readThrottle?.currentSnapshot().waited ?? 0
        var rateLimited = 0
        for o in open {
            if await isWritten(o) {
                written.append(o.path); copied.insert(o.id)
                ingestState.withLockedValue { $0.runTechDone += 1 }
                continue
            }
            let before = readThrottle?.currentSnapshot().waited ?? 0
            do { e.titleNew += try await followUp(o) } catch { logger.warning("Tech data \(o.fullPath): \(error)") }
            e.techRead += 1
            ingestState.withLockedValue { $0.runTechDone += 1 }
            if (readThrottle?.currentSnapshot().waited ?? 0) > before { rateLimited += 1 }
        }
        ingestState.withLockedValue { $0.step = "completion" }
        e.throttled = rateLimited
        e.stillWritten = written.count
        // All sources: `techOpen` sees every file with an outdated state, even with `only`
        db.withLock { if copied != beingCopied { beingCopied = copied; titleMemory = nil } }
        if !written.isEmpty {
            logger.info("\(written.count) files are still being written, tech data at the next ingest: \(written.prefix(5).joined(separator: ", "))\(written.count > 5 ? ", ..." : "")")
        }
        if rateLimited > 0 {
            let s = (readThrottle?.currentSnapshot().waited ?? 0) - waitedBefore
            logger.info("Ingest throttled (stream running): \(rateLimited) files with a pause, waited \(Int(s.rounded())) s")
        }
        _ = try await headerChecksumsBackfill()
        // Renamed files: suggest untouched titles anew from the new name (Catalog+Match)
        do { try await matchAfterMove(moves) } catch { logger.warning("Match after move: \(error)") }
        // Same movies (MKV and disc image) into one title (Catalog+Merge)
        let (method, remains) = try duplicatesMerge()
        e.titleRemoved += method.count
        e.merged = method.count
        for t in method { events?.sendMessage(.titleRemoved, ["title_id": .text(Self.titleId(t))]) }
        for t in remains { sidecarsWrite(title: t) }
        // New doubles (and once all existing ones): sidecar next to the links too, replace old ones there
        let doubleStatus = try db.meta("sidecar_double")
        if e.double > 0 || doubleStatus != "1" {
            let title = try db.withLock { () throws -> [Int64] in
                var r: [Int64] = []
                let s = try db.instruction("SELECT DISTINCT f.title FROM variant f WHERE f.place IN (SELECT double_from FROM file WHERE double_from IS NOT NULL) ORDER BY f.title")
                while try s.line() { r.append(s.number(0)) }
                return r
            }
            var n = 0
            for t in title { n += sidecarsWrite(title: t) }
            if sidecarsOn { try db.withLock { try db.run("INSERT OR REPLACE INTO meta VALUES ('sidecar_double', '1')") } }
            if !title.isEmpty { logger.info("Sidecars next to hardlinks and links: \(n) written (\(title.count) titles)") }
        }
        if only == nil {
            readabilityCheck(sources)
            sidecarsCatchUp()
        }
        return e
    }

    private func ingestFiles(_ sources: [Source], only: Source?, subfolder: String?) throws -> (Ingest, [Move]) {
        // Links to folders and files according to the link rule (LinkRule.swift, SECURITY.md "Files"): targets inside a source
        // always; targets outside only when switched on, never into the data directory or a system folder, and only
        // links owned by root, by the server's user or by the owner of the source folder.
        let rule = LinkRule(roots: sources.compactMap { Posix.realPath($0.path) }, locked: linkLocked, afterOutside: linksAfterOutside)
        let found = (only.map { [$0] } ?? sources).map { q -> (Source, Posix.Pass?) in
            guard Posix.info(q.path)?.isDirectory == true else { return (q, nil) }
            guard let u = subfolder else { return (q, Posix.pass(under: q.path, rule: rule, source: q.path)) }
            // Only the subfolder: paths relative to the source again
            var g = Posix.pass(under: q.path + "/" + u, rule: rule, source: q.path)
            func at(_ p: String) -> String { p.isEmpty ? u : u + "/" + p }
            g.files = g.files.map { (at($0.path), $0.info) }
            g.orphaned = g.orphaned.map(at)
            g.links = g.links.map { var l = $0; l.path = at(l.path); return l }
            g.unreadable = g.unreadable.map(at); g.mounts = g.mounts.map(at)
            // An ordinary subfolder that is empty is just that; only the target of a link may be a mount point
            g.empty = g.empty.filter { !$0.isEmpty || Posix.isLink(q.path + "/" + u) }.map(at)
            return (q, g)
        }
        let moves = try movesSearch(found.map { ($0.0, $0.1?.files) }, sources: sources)
        // Where the scan could not really look, the files stay (Catalog+Kept): a kept source counts as unreachable, in a
        // folder without its disk nothing is read
        var kept: [String: [String]] = [:], states: [(Source, SourceState)] = []
        let read = try found.map { q, g -> (Source, Posix.Pass?) in
            guard var g else { return (q, nil) }
            let s = try keptSearch(q, g, subfolder: subfolder, moves: moves)
            states.append((q, s))
            if s.kept.contains(where: { $0.path.isEmpty }) { return (q, nil) }
            kept[q.path] = s.kept.map(\.path)
            for k in s.kept where k.reason == .notMounted {
                g.files.removeAll { Self.liesUnder($0.path, k.path) }
                g.orphaned.removeAll { Self.liesUnder($0, k.path) }
                g.links.removeAll { $0.path != k.path && Self.liesUnder($0.path, k.path) }
            }
            return (q, g)
        }
        try keptRemember(states, all: only == nil ? sources : nil)
        // Linked folders whose target is missing (disk not mounted): their files stay in the catalog, as with a
        // source that is unreachable
        let withoutTarget = Dictionary(read.map { ($0.0.path, ($0.1?.links ?? []).filter { $0.reason == .targetMissing }.map(\.path)) }, uniquingKeysWith: { a, _ in a })
        try linksRemember(read.map { ($0.0, $0.1?.links) }, subfolder: subfolder, all: only == nil ? sources : nil)
        let discoveries = read.map { ($0.0, $0.1?.files) }
        // Once, only on a full run over reachable sources and only when switched on (Catalog+Double)
        var repairDue = doubleRepairOn && only == nil && read.allSatisfy { $0.1 != nil }
        if repairDue { repairDue = try db.meta(Self.doubleRepairMeta) != Self.doubleRepairStatus }
        let due = repairDue
        let repairs = due ? wrongDoublePrepare(try wrongDoubleSearch(read.map { ($0.0, $0.1?.orphaned ?? []) })) : []
        if !due, doubleRepairProbe, only == nil, read.allSatisfy({ $0.1 != nil }) {
            doubleRepairProbe = false
            wrongDoubleProbe(try wrongDoubleSearch(read.map { ($0.0, $0.1?.orphaned ?? []) }))
        }
        let (e, removed) = try db.withLock { () throws -> (Ingest, [Int64]) in
            self.sources = sources
            let orphanedBefore = orphanedSidecars
            for (q, g) in read {
                if let u = subfolder, let g {
                    orphanedSidecars[q.path] = (orphanedSidecars[q.path] ?? []).filter { !Self.liesUnder($0, u) } + g.orphaned
                } else { orphanedSidecars[q.path] = g?.orphaned }
                // Folder behind a link without a target: the known orphaned sidecars in it still count
                if let old = orphanedBefore[q.path], let method = withoutTarget[q.path], !method.isEmpty {
                    let remains = old.filter { v in method.contains { Self.liesUnder(v, $0) && v != $0 } }
                    orphanedSidecars[q.path] = Array(Set((orphanedSidecars[q.path] ?? []) + remains)).sorted()
                }
                if let old = orphanedBefore[q.path], let folders = kept[q.path], !folders.isEmpty {
                    let remains = old.filter { v in folders.contains { Self.liesUnder(v, $0) } }
                    orphanedSidecars[q.path] = Array(Set((orphanedSidecars[q.path] ?? []) + remains)).sorted()
                }
            }
            // Sparing the SD card (server session 42): otherwise the run marks on every file that it has seen it,
            // and thereby rewrites the whole table every ten minutes. If it changes nothing else, it writes nothing.
            if moves.isEmpty, repairs.isEmpty, let total = try ingestUnchanged(read.map { ($0.0, $0.1.map { ($0.files, $0.orphaned) }) }, only: only, subfolder: subfolder, withoutTarget: withoutTarget, kept: kept) {
                if due { try db.run("INSERT OR REPLACE INTO meta VALUES ('\(Self.doubleRepairMeta)', '\(Self.doubleRepairStatus)')") }
                let now = Posix.now
                for (q, g) in read {
                    if g == nil { logger.warning("Source \(q.name) (\(q.path)) unreachable, files stay in the catalog") }
                    else if subfolder == nil { lastLook[q.path] = now }
                }
                ingestWithoutWrite += 1
                var e = Ingest()
                e.total = total
                return (e, [])
            }
            var e = Ingest()
            // Strictly increasing, even with two runs in the same second.
            let run = max(Posix.now, lastRun + 1)
            lastRun = run
            let removed = try db.transaction { () throws -> [Int64] in
                let search = try db.instruction("SELECT id, size, changed, missing FROM file WHERE source = ? AND path = ?")
                let new = try db.instruction("INSERT INTO file (source, path, size, changed, watched, node, first_time) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?5)")
                let act = try db.instruction("""
                    UPDATE file SET header = CASE WHEN size = ?1 AND changed = ?2 THEN header END,
                        sha256 = CASE WHEN size = ?1 AND changed = ?2 THEN sha256 END,
                        size = ?1, changed = ?2, watched = ?3, node = ?4, missing = NULL WHERE id = ?5
                    """)
                let keep = try db.instruction("UPDATE file SET watched = ? WHERE source = ?")
                try movesApply(moves)
                e.moved = moves.filter { !$0.onlySidecar }.count
                for (q, files) in discoveries {
                    guard let files else {
                        keep.reset(); keep.bindTo(1, run); keep.bindTo(2, q.path)
                        try keep.done()
                        logger.warning("Source \(q.name) (\(q.path)) unreachable, files stay in the catalog")
                        continue
                    }
                    for d in files {
                        search.reset()
                        search.bindTo(1, q.path); search.bindTo(2, d.path)
                        if try search.line() {
                            let id = search.number(0)
                            if search.numberOrNil(3) != nil { e.againPresent += 1 }
                            if UInt64(clamping: search.number(1)) != d.info.size || search.number(2) != d.info.changed {
                                e.changed += 1
                            }
                            act.reset()
                            act.bindTo(1, Int64(d.info.size)); act.bindTo(2, d.info.changed)
                            act.bindTo(3, run); act.bindTo(4, d.info.node); act.bindTo(5, id)
                            try act.done()
                        } else {
                            new.reset()
                            new.bindTo(1, q.path); new.bindTo(2, d.path)
                            new.bindTo(3, Int64(d.info.size)); new.bindTo(4, d.info.changed); new.bindTo(5, run); new.bindTo(6, d.info.node)
                            try new.done()
                            e.new += 1
                        }
                        e.total += 1
                    }
                }
                // Whatever was not seen in this run or no longer belongs to any source is dropped,
                // with its variants; titles without a variant too.
                // Only a subfolder: everything outside counts as seen
                if let u = subfolder, let only {
                    let outer = try db.instruction("UPDATE file SET watched = ?1 WHERE source = ?2 AND watched <> ?1 AND path <> ?3 AND substr(path, 1, length(?3) + 1) <> ?3 || '/'")
                    outer.bindTo(1, run); outer.bindTo(2, only.path); outer.bindTo(3, u)
                    try outer.done()
                }
                // Files behind a link without a target count as seen (stay as they are)
                let behindLink = try db.instruction("UPDATE file SET watched = ?1 WHERE source = ?2 AND watched <> ?1 AND substr(path, 1, length(?3) + 1) = ?3 || '/'")
                for (q, paths) in withoutTarget {
                    for p in paths {
                        behindLink.reset(); behindLink.bindTo(1, run); behindLink.bindTo(2, q); behindLink.bindTo(3, p)
                        try behindLink.done()
                    }
                }
                let inKept = try db.instruction("UPDATE file SET watched = ?1 WHERE source = ?2 AND watched <> ?1 AND (path = ?3 OR substr(path, 1, length(?3) + 1) = ?3 || '/')")
                for (q, paths) in kept {
                    for p in paths {
                        inKept.reset(); inKept.bindTo(1, run); inKept.bindTo(2, q); inKept.bindTo(3, p)
                        try inKept.done()
                    }
                }
                e.doubleRepaired = try wrongDoubleApply(repairs, run: run)
                if due { try db.run("INSERT OR REPLACE INTO meta VALUES ('\(Self.doubleRepairMeta)', '\(Self.doubleRepairStatus)')") }
                // If a file disappears whose double remains, its variants move there
                try doubleMove(run: run, source: only?.path)
                e.missing = try missingRecord(read.map { ($0.0, $0.1?.orphaned) }, run: run)
                let method = try db.instruction(only == nil ? "DELETE FROM file WHERE watched <> ?" : "DELETE FROM file WHERE watched <> ? AND source = ?")
                method.bindTo(1, run)
                if let only { method.bindTo(2, only.path) }
                try method.done()
                e.removed = db.changedLines
                e.double = try doubleConsolidate()
                if e.missing > 0 || e.againPresent > 0 || e.moved > 0 || e.doubleRepaired > 0 { titleMemory = nil }
                guard e.removed > 0 || e.double > 0 else { return [] }
                return try afterFilesClear()
            }
            if e.removed > 0 || e.double > 0 { titleMemory = nil }
            return (e, removed)
        }
        var r = e
        r.titleRemoved = removed.count
        movesComplete(moves)
        if r.doubleRepaired > 0 { wrongDoubleComplete(repairs) }
        for t in removed { events?.sendMessage(.titleRemoved, ["title_id": .text(Self.titleId(t))]) }
        return (r, moves)
    }

    /// Without lock. Would a run with these findings change nothing in the `file` table except the mark
    /// `watched`? Then the number of files found, otherwise nil (when in doubt nil: then the ingest runs as
    /// usual). Nothing changes if every file found is already in the catalog with the same size, time and node
    /// and does not count as missing, if every row without a file already counts as missing and stays so (sidecar still
    /// there, own variant, no double), and if no row belongs to a source that no longer exists.
    func ingestUnchanged(_ read: [(Source, (files: [(path: String, info: Posix.FileInfo)], orphaned: [String])?)],
                              only: Source?, subfolder: String?, withoutTarget: [String: [String]] = [:], kept: [String: [String]] = [:]) throws -> Int? {
        struct Row { var size: Int64; var changed: Int64; var node: String; var missing: Bool; var remainsMissing: Bool }
        var lines: [String: [String: Row]] = [:]
        let s = try db.instruction("""
            SELECT source, path, size, changed, node, missing,
                   double_from IS NULL AND EXISTS (SELECT 1 FROM variant f WHERE f.place = file.id)
            FROM file
            """)
        while try s.line() {
            lines[s.text(0), default: [:]][s.text(1)] = Row(size: s.number(2), changed: s.number(3), node: s.textOrNil(4) ?? "",
                                                              missing: s.numberOrNil(5) != nil, remainsMissing: s.number(6) != 0)
        }
        // Full run: rows of a source that no longer exists would be dropped
        if only == nil, !Set(lines.keys).isSubset(of: Set(read.map(\.0.path))) { return nil }
        var total = 0
        for (q, g) in read {
            guard let g else { continue }   // unreachable: its rows stay as they are
            var known = lines[q.path] ?? [:]
            if let u = subfolder { known = known.filter { Self.liesUnder($0.key, u) } }
            guard g.files.count <= known.count else { return nil }
            var present = Set<String>()
            for d in g.files {
                guard let z = known[d.path], !z.missing, UInt64(clamping: z.size) == d.info.size, z.changed == d.info.changed,
                      z.node == d.info.node, present.insert(d.path).inserted else { return nil }
            }
            if present.count < known.count {
                let orphans = Set(g.orphaned)
                let behindLink = withoutTarget[q.path] ?? []
                for (p, z) in known where !present.contains(p) {
                    // behind a link without a target: stays as it is
                    if behindLink.contains(where: { p != $0 && Self.liesUnder(p, $0) }) { continue }
                    // in a folder the scan could not look into: likewise
                    if kept[q.path]?.contains(where: { Self.liesUnder(p, $0) }) == true { continue }
                    guard z.missing, z.remainsMissing, orphans.contains(p) else { return nil }
                }
            }
            total += g.files.count
        }
        return total
    }

    /// Without lock, in a transaction: after deleting files, their variants, then titles without a
    /// variant along with progress, lists, lookup and metadata. Returns the removed titles.
    func afterFilesClear() throws -> [Int64] {
        try db.run("DELETE FROM variant WHERE place NOT IN (SELECT id FROM file WHERE double_from IS NULL)")
        try db.run("DELETE FROM offset WHERE variant NOT IN (SELECT id FROM variant)")
        let empty = try db.instruction("SELECT id FROM title WHERE id NOT IN (SELECT title FROM variant)")
        var ids: [Int64] = []
        while try empty.line() { ids.append(empty.number(0)) }
        // ID, progress and watchlist into the store: if the file comes back with its sidecar, so does the title (Catalog+Store)
        if !ids.isEmpty { try titleStore() }
        try db.run("DELETE FROM title WHERE id NOT IN (SELECT title FROM variant)")
        try db.run("DELETE FROM progress WHERE title NOT IN (SELECT id FROM title)")
        try db.run("DELETE FROM list_item WHERE title NOT IN (SELECT id FROM title)")
        try db.run("DELETE FROM lookup WHERE title NOT IN (SELECT id FROM title)")
        try db.run("DELETE FROM metadata WHERE title NOT IN (SELECT id FROM title)")
        return ids
    }

    /// Without lock, in the ingest transaction (server session 20). A file this run
    /// has not seen but whose sidecar is still at the old place stays in the catalog with `missing`: with
    /// variants, titles, progress and watchlist, the titles `available: false`. So rearranging
    /// loses nothing; whoever no longer wants them uses `POST /sources/{id}/cleanup`. Only files
    /// with their own variants (a double has already handed its own to the other location).
    /// Returns the number of newly missing files.
    func missingRecord(_ discoveries: [(Source, [String]?)], run: Int64) throws -> Int {
        let s = try db.instruction("""
            SELECT id, missing FROM file WHERE source = ? AND path = ? AND watched <> ? AND double_from IS NULL
              AND EXISTS (SELECT 1 FROM variant f WHERE f.place = file.id)
            """)
        let u = try db.instruction("UPDATE file SET watched = ?, missing = coalesce(missing, ?) WHERE id = ?")
        var new = 0
        let now = Posix.now
        for (q, orphaned) in discoveries {
            for p in orphaned ?? [] {
                s.reset(); s.bindTo(1, q.path); s.bindTo(2, p); s.bindTo(3, run)
                guard try s.line() else { continue }
                if s.numberOrNil(1) == nil {
                    new += 1
                    logger.notice("\(q.name)/\(p) is missing, its sidecar is still there: titles stay, unavailable (clean up: POST /sources/\(q.id)/cleanup)")
                }
                u.reset(); u.bindTo(1, run); u.bindTo(2, now); u.bindTo(3, s.number(0))
                try u.done()
            }
        }
        return new
    }

    /// State of a file like `file.tech_status`.
    static func snapshot(_ o: Place) -> String { "\(o.size)-\(o.changed)" }

    /// Videos and disc images whose tech data is missing or older than the file.
    private func techOpen() throws -> [Place] {
        try places("""
            SELECT id, source, path, size, changed FROM file
            WHERE coalesce(tech_status, '') <> (size || '-' || changed) AND double_from IS NULL AND missing IS NULL ORDER BY source, path
            """, nil).filter { ["video", "disc_image"].contains(MediaKind.kind($0.path)) && !$0.path.hasSuffix(".part") }
    }

    /// Is the file still growing? Size or time differs from the listing, or changed less than 60 s ago
    /// and different on the second look (`secondLookSeconds`).
    func isWritten(_ o: Place) async -> Bool {
        guard let now = Posix.info(o.fullPath) else { return false }
        if now.size != o.size || now.changed != o.changed { return true }
        guard Posix.now - now.changed < 60 else { return false }
        if secondLookSeconds > 0 { try? await Task.sleep(for: .seconds(secondLookSeconds)) }
        guard let later = Posix.info(o.fullPath) else { return true }
        return later.size != now.size || later.changed != now.changed
    }

    /// Read tech data and create or renew variants. Returns the number of new titles.
    private func followUp(_ o: Place) async throws -> Int {
        if let newOnes = try fromDefault(o) {
            for t in newOnes { events?.sendMessage(.titleNew, ["title_id": .text(Self.titleId(t))]) }
            return newOnes.count
        }
        var sidecar: SidecarPerFile?
        sidecarRetrieve(o)   // file is back, its sidecar had been cleaned up (server session 20)
        do { sidecar = try SidecarPerFile.readFile(for: o.fullPath) } catch { logger.warning("\(error)") }
        // A sidecar of a different size describes a different file (server session 56: the sidecar of a deleted
        // DVD ISO had ended up on a Blu-ray image through a reassigned inode number); do not take over its titles.
        if let s = sidecar, s.file.size > 0, UInt64(s.file.size) != o.size {
            logger.notice("\(o.path): sidecar describes a file with \(s.file.size) bytes, this one has \(o.size); titles from it not taken over")
            sidecar = nil
        }
        // If the sidecar names titles attached to a missing file of a different size, it describes that file (server
        // session 58: after the repair of wrong doubles, a sidecar of the same size with the foreign title lay next to
        // the foreign file; if it stayed, the re-read picked the title up again). A copy has the same size.
        if let s = sidecar, case let foreign = try db.withLock({ try titleOnMissingFile(s.title.map(\.titleId), otherSizeAs: o.size) }),
           !foreign.isEmpty {
            logger.notice("\(o.path): sidecar names \(foreign.joined(separator: ", ")), which are attached to a missing file of a different size; titles from it not taken over")
            sidecar = nil
        }
        let present = try db.withLock { try variantsAtPlace(o.id) }
        var searched: [String?] = present.isEmpty ? (sidecar?.title.map(\.playlist) ?? [nil]) : present.map { $0.playlist.isEmpty ? nil : $0.playlist }
        if searched.isEmpty { searched = [nil] }
        var tech: [String?: TechnicalReader.Outcome] = [:]
        var complete = true
        for p in Set(searched.map { $0 ?? "" }) {
            let key: String? = p.isEmpty ? nil : p
            do {
                tech[key] = try await TechnicalReader.readInto(path: o.fullPath, size: o.size, playlist: key,
                                                                  openFile: techOpener)
            } catch {
                // Half copied or broken: create the variant with the container, read again on the next run.
                complete = false
                logger.info("Header of \(o.path) unreadable (\(error)), next attempt at the next ingest")
                let kind = TechnicalReader.fileKind(o.path)
                tech[key] = TechnicalReader.Outcome(tech: Tech(container: TechnicalReader.container(kind)), kind: kind,
                                                            playlist: key)
            }
        }
        // Replace the old choice of the main playlist (longest playing time, even with obfuscation playlists) with the new one
        var switched: [Int64] = []
        var newPlaylist: [Int64: String] = [:]
        if present.count == 1, let f = present.first, let erg = tech[f.playlist], let main = Self.oldMainChoice(f.playlist, erg.disc) {
            do {
                tech[main] = try await TechnicalReader.readInto(path: o.fullPath, size: o.size, playlist: main)
                newPlaylist[f.id] = main
                logger.notice("\(o.path): main playlist \(f.playlist) -> \(main) (obfuscation or bonus playlist)")
            } catch { logger.warning("\(o.path): \(main) unreadable (\(error)), playlist stays \(f.playlist)") }
        }
        let role: FileRole = Posix.isConversion(o.path) ? .conversion : .original
        var suggestion: Match.Suggestion?
        if present.isEmpty, sidecar?.title.isEmpty ?? true, let main = tech[nil] {
            let v = Match.suggestion(hints(o, main))
            if role == .original { await episodesTech(v, o, &tech) }
            suggestion = role == .original ? v : Match.Suggestion(kind: .movie, identity: Self.identity(fromFilename: o.name))
        }
        let now = Posix.now
        let (newOnes, changed) = try db.withLock { () throws -> ([Int64], [Int64]) in
            let r = try db.transaction { () throws -> ([Int64], [Int64]) in
                var newOnes: [Int64] = [], changed: [Int64] = []
                if present.isEmpty {
                    if let sc = sidecar, !sc.title.isEmpty {
                        for t in sc.title {
                            let erg = tech[t.playlist] ?? tech[nil]!
                            let (tid, new) = try titleFromSidecar(t, now: now)
                            if new { newOnes.append(tid) } else { changed.append(tid) }
                            try variantCreate(title: tid, place: o.id, playlist: erg.playlist ?? t.playlist ?? "", role: role,
                                               kind: erg.kind, tech: erg.tech)
                        }
                    } else {
                        let v = suggestion ?? Match.Suggestion(kind: .movie, identity: Self.identity(fromFilename: o.name))
                        newOnes += try titleFromSuggestion(v, place: o, tech: tech, role: role, now: now)
                    }
                } else {
                    let s = try db.instruction("UPDATE variant SET tech = ?, kind = ?, playlist = ? WHERE id = ?")
                    for f in present {
                        let playlist = newPlaylist[f.id] ?? f.playlist
                        guard let erg = tech[playlist.isEmpty ? nil : playlist] else { continue }
                        s.reset(); s.bindTo(1, try Self.json(erg.tech)); s.bindTo(2, erg.kind.rawValue)
                        s.bindTo(3, playlist); s.bindTo(4, f.id)
                        try s.done()
                        changed.append(f.title)
                        if newPlaylist[f.id] != nil { switched.append(f.title) }
                    }
                }
                if complete {
                    let s = try db.instruction("UPDATE file SET tech_status = (size || '-' || changed) WHERE id = ?")
                    s.bindTo(1, o.id)
                    try s.done()
                }
                return (newOnes, changed)
            }
            techFailedAttempt[o.id] = complete ? nil : Self.snapshot(o)
            forgetWithoutLock(title: r.0 + r.1)
            return r
        }
        for t in switched { sidecarsWrite(title: t) }
        for t in newOnes { events?.sendMessage(.titleNew, ["title_id": .text(Self.titleId(t))]) }
        for t in Set(changed) { events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(t))]) }
        return newOnes.count
    }

    struct VariantRaw { var id: Int64; var title: Int64; var playlist: String }

    private func variantsAtPlace(_ place: Int64) throws -> [VariantRaw] {
        let s = try db.instruction("SELECT id, title, playlist FROM variant WHERE place = ? ORDER BY id")
        s.bindTo(1, place)
        var r: [VariantRaw] = []
        while try s.line() { r.append(VariantRaw(id: s.number(0), title: s.number(1), playlist: s.text(2))) }
        return r
    }

    /// Title from the sidecar: the existing one if ID and name match (the same server); the one from the store with
    /// the same ID if it had disappeared along with its file; otherwise a new one with the identity from the sidecar
    /// (status stays, origin `sidecar`).
    private func titleFromSidecar(_ t: SidecarPerFile.TitlePart, now: Int64) throws -> (Int64, new: Bool) {
        if let n = AccessGrant.number(t.titleId, prefix: "tit-"), let (present, _, _) = try titleRaw(n),
           present.title == t.identity.title {
            return (n, false)
        }
        var i = t.identity
        if i.origin == nil { i.origin = .sidecar }
        // The title left the catalog with its file and comes back with it (another disk, another source):
        // the same ID, progress and watchlist from the store (Catalog+Store)
        if let n = AccessGrant.number(t.titleId, prefix: "tit-"), try titleRaw(n) == nil,
           try titleFromStore(n, name: t.identity.title, kind: t.kind, i, now: now) {
            return (n, true)
        }
        return (try titleCreate(kind: t.kind, i, now: now), true)
    }

    func titleCreate(kind: TitleKind, _ i: Identity, now: Int64) throws -> Int64 {
        let s = try db.instruction("INSERT INTO title (kind, identity, created, changed) VALUES (?, ?, ?, ?)")
        s.bindTo(1, kind.rawValue); s.bindTo(2, try Self.json(i)); s.bindTo(3, now); s.bindTo(4, now)
        try s.done()
        return db.lastLine
    }

    @discardableResult
    func variantCreate(title: Int64, place: Int64, playlist: String, role: FileRole, derivedFrom: Int64? = nil,
                        label: String? = nil, kind: FileKind, tech: Tech) throws -> Int64 {
        let s = try db.instruction("""
            INSERT INTO variant (title, place, playlist, role, derived_from, label, kind, tech)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """)
        s.bindTo(1, title); s.bindTo(2, place); s.bindTo(3, playlist); s.bindTo(4, role.rawValue); s.bindTo(5, derivedFrom)
        s.bindTo(6, label); s.bindTo(7, kind.rawValue); s.bindTo(8, try Self.json(tech))
        try s.done()
        return db.lastLine
    }

    /// "Dune (2021).mkv" -> title "Dune", year 2021, status `open`. The file name is evidence,
    /// not a match: without a lookup in a database nothing becomes a suggestion.
    static func identity(fromFilename name: String) -> Identity {
        var stem = name
        if let p = stem.lastIndex(of: "."), p != stem.startIndex { stem = String(stem[..<p]) }
        stem = HDDVDName.withoutMark(stem.withoutBorder(" "))
        var year: Int?
        let z = Array(stem)
        // "(2021)" or "[2021]" at the end
        if z.count >= 7, let last = z.last, last == ")" || last == "]",
           z[z.count - 6] == (last == ")" ? "(" : "["), let j = Int(String(z[(z.count - 5)..<(z.count - 1)])),
           (1870...2100).contains(j) {
            year = j
            stem = HDDVDName.withoutMark(String(z[0..<(z.count - 6)]).withoutBorder(" "))
        }
        if stem.isEmpty { stem = name }
        var evidence = [Evidence(field: .title, source: .filename, value: .text(stem), matches: nil)]
        if let year { evidence.append(Evidence(field: .year, source: .filename, value: .whole(year), matches: nil)) }
        return Identity(title: stem, year: year, status: .open, evidence: evidence, origin: .filename)
    }

    // MARK: Locations (files on disk)

    /// `GET /sources` and resource `cinevia://sources`: per source ID, name, folder, reachability,
    /// files (locations) and the last ingest run. `root` only with `withRoot` (permission `maintain`
    /// or `manage`; playback clients do not need the server's folder).
    /// `profile`: with an age rating without the links, their paths may name a locked film.
    func sourcesInfo(withRoot: Bool = true, profile: ProfileLine? = nil) throws -> [CineviaProtocol.Source] {
        let reachable = reachability()
        var count: [String: Int] = [:]
        try db.withLock {
            let s = try db.instruction("SELECT source, SUM(missing IS NULL) FROM file GROUP BY source")
            while try s.line() { count[s.text(0)] = Int(s.number(1)) }
        }
        let run = lastRun > 0 ? TimeFormat.iso(lastRun) : nil
        return try sources.map { q in
            var a = CineviaProtocol.Source(id: q.id, name: q.name, kind: .local, root: withRoot ? q.path : nil, reachable: reachable[q.path] == true,
                                             lastScanned: run, files: count[q.path] ?? 0)
            if profile?.seesEverything ?? true {   // links and kept folders carry names of files and folders
                a.links = linksInfo(q, withTarget: withRoot)
                a.keptFolders = try keptInfo(q)
            }
            if let n = unreadable[q.path]?.count, n > 0 { a.unreadable = n }
            if let n = notObservable[q.path]?.count, n > 0 { a.unreadableFolder = n }
            return a
        }
    }

    func places() throws -> [Place] {
        try db.withLock { try places("SELECT id, source, path, size, changed FROM file ORDER BY source, path", nil) }
    }

    func place(id: Int64) throws -> Place? {
        try db.withLock { try places("SELECT id, source, path, size, changed FROM file WHERE id = ?", id).first }.flatMap(within)
    }

    /// The sources without links (`realpath`) and the targets of the links the last ingest followed
    /// (LinkRule.swift), for `Posix.openWithin`: only what lies inside them is served.
    var allowedRoots: [String] {
        let (q, l) = db.withLock { (sources, linked) }
        return q.compactMap { Posix.realPath($0.path) } + l.values.flatMap { $0.filter { $0.reason == nil }.map(\.target) }
    }

    /// nil if the file now lies outside all sources through a link (swapped after the ingest).
    func within(_ o: Place) -> Place? {
        guard let real = Posix.realPath(o.fullPath) else { return o }  // missing: as before (404, 503)
        if Posix.liesWithin(real, allowedRoots) { return o }
        logger.warning("File \(o.source)/\(o.path) now points to \(real) outside the sources and the followed links, not served")
        return nil
    }

    /// The file behind a variant (for stream, HLS, content, chapters). `location` (`ort-<n>` from
    /// `File.locations`) picks exactly that one; without it the first whose source is present (hardlinks and
    /// links in other sources, Catalog+Double), otherwise the first. nil: variant or location unknown.
    func place(variant: Int64, location: String? = nil) throws -> Place? {
        if Self.isCompanionAudio(variant) { return try companionAudioPlace(variant) }
        let all = try db.withLock {
            try places("SELECT d.id, d.source, d.path, d.size, d.changed FROM file d JOIN variant f ON f.place = d.id WHERE f.id = ?", variant)
                + places("""
                    SELECT id, source, path, size, changed FROM file
                    WHERE double_from = (SELECT place FROM variant WHERE id = ?) ORDER BY id
                    """, variant)
        }
        if let location { return all.first { Self.placeId($0.id) == location }.flatMap(within) }
        return (all.first { sourceReachable($0) } ?? all.first).flatMap(within)
    }

    /// Path (relative to the source) -> `dat-<n>` of the first variant; for tests and tools.
    func variantIds() throws -> [String: String] {
        try db.withLock {
            let s = try db.instruction("SELECT d.path, min(f.id) FROM variant f JOIN file d ON d.id = f.place GROUP BY d.id")
            var r: [String: String] = [:]
            while try s.line() { r[s.text(0)] = Self.fileId(s.number(1)) }
            return r
        }
    }

    /// Paths of the sources the catalog has files of.
    func knownSources() throws -> [String] {
        try db.withLock {
            let s = try db.instruction("SELECT DISTINCT source FROM file ORDER BY source")
            var r: [String] = []
            while try s.line() { r.append(s.text(0)) }
            return r
        }
    }

    var count: Int {
        (try? db.withLock {
            let s = try db.instruction("SELECT count(*) FROM file")
            return try s.line() ? Int(s.number(0)) : 0
        }) ?? 0
    }

    /// The observer saw these files (full paths) grow or shrink in size between two looks:
    /// a copy is running. If the catalog knows them (and they are not missing), their titles are `being_copied`
    /// until the next ingest, even if the ingest only comes after the quiet period (server session
    /// 22, list 22 item 4). Returns the IDs of the newly marked files.
    @discardableResult
    func growingReported(_ paths: Set<String>) throws -> [Int64] {
        let new: [(Int64, String)] = try db.withLock {
            let s = try db.instruction("SELECT id, size FROM file WHERE source = ? AND path = ? AND missing IS NULL AND double_from IS NULL")
            var r: [(Int64, String)] = []
            for p in paths.sorted() {
                guard let q = sources.filter({ p.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else { continue }
                s.reset()
                s.bindTo(1, q.path); s.bindTo(2, String(p.dropFirst(q.path.count + 1)))
                guard try s.line(), !beingCopied.contains(s.number(0)) else { continue }
                // same size as in the catalog: nothing grew (e.g. only the time was touched)
                if let i = Posix.info(p), Int64(i.size) == s.number(1) { continue }
                r.append((s.number(0), q.name + "/" + String(p.dropFirst(q.path.count + 1))))
            }
            if !r.isEmpty { beingCopied.formUnion(r.map(\.0)); titleMemory = nil }
            return r
        }
        guard !new.isEmpty else { return [] }
        logger.info("\(new.count) files are changing their size (copy in progress), titles unavailable until the next ingest: \(new.prefix(5).map(\.1).joined(separator: ", "))\(new.count > 5 ? ", ..." : "")")
        for t in try titleTooFiles(new.map(\.0)) { events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(t))]) }
        return new.map(\.0)
    }

    /// Titles with a variant on these files.
    func titleTooFiles(_ files: [Int64]) throws -> [Int64] {
        try db.withLock {
            let s = try db.instruction("SELECT DISTINCT title FROM variant WHERE place = ?")
            var r = Set<Int64>()
            for d in files { s.reset(); s.bindTo(1, d); while try s.line() { r.insert(s.number(0)) } }
            return r.sorted()
        }
    }

    func places(_ sql: String, _ id: Int64?) throws -> [Place] {
        let s = try db.instruction(sql)
        if let id { s.bindTo(1, id) }
        let names = Dictionary(sources.map { ($0.path, $0.name) }, uniquingKeysWith: { a, _ in a })
        var r: [Place] = []
        while try s.line() {
            let q = s.text(1), p = s.text(2)
            r.append(Place(id: s.number(0), source: names[q] ?? q, path: p,
                         size: UInt64(clamping: s.number(3)), changed: s.number(4), fullPath: q + "/" + p, sourcePath: q))
        }
        return r
    }

    // MARK: IDs and JSON

    static func titleId(_ n: Int64) -> String { "tit-\(n)" }
    static func fileId(_ n: Int64) -> String { "dat-\(n)" }
    static func placeId(_ n: Int64) -> String { "ort-\(n)" }

    static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try WireProtocol.encoder.encode(value), as: UTF8.self)
    }

    static func fromJSON<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try WireProtocol.decoder.decode(type, from: Data(text.utf8))
    }

    func forget() { db.withLock { titleMemory = nil } }

    /// Re-read only these titles in the title list (takes the lock); on an error rebuild it completely.
    func forget<S: Sequence>(title: S) where S.Element == Int64 {
        db.withLock { forgetWithoutLock(title: title) }
    }

    /// Like `forget(title:)`, the caller holds the lock.
    func forgetWithoutLock<S: Sequence>(title: S) where S.Element == Int64 {
        do { try linesRenew(title) } catch { titleMemory = nil }
    }
}

enum CatalogError: Error, CustomStringConvertible {
    case sqlite(String)
    var description: String { switch self { case let .sqlite(m): "SQLite: \(m)" } }
}

/// Simple queue for async runs: one after another, in order of arrival.
actor Row {
    private var used = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        guard used else { used = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { used = false } else { waiting.removeFirst().resume() }
    }
}
