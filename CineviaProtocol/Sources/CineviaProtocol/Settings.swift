// Runtime settings of the server and overview of the queue (server session 19).

/// `backup_restored` in `GET /settings`: the snapshot that `cinevia-server restore` last
/// restored.
public struct BackupRestored: Codable, Sendable, Equatable {
    /// Time of the snapshot (ISO 8601, UTC), like `time` in its `snapshot.json`.
    public var snapshot: String
    /// When it was restored (ISO 8601, UTC).
    public var at: String
    /// Version of the server that created the snapshot.
    public var version: String

    public enum CodingKeys: String, CodingKey, CaseIterable { case snapshot, at, version }

    public init(snapshot: String, at: String, version: String) {
        self.snapshot = snapshot
        self.at = at
        self.version = version
    }
}

/// `backup_checked` in `GET /server`, `GET /health` and `GET /settings` (server session 44): the server has
/// restored the newest snapshot of the daily backup (or of `cinevia-server backup`) into a throwaway directory as a trial
/// and checked it (checksums, databases readable, tokens, pairings, titles, playback positions, lists,
/// settings and sources complete). Names no paths and no numbers (readable even without a token).
public struct BackupChecked: Codable, Sendable, Equatable {
    /// Time of the checked snapshot (ISO 8601, UTC), like `time` in its `snapshot.json`.
    public var snapshot: String
    /// When it was checked (ISO 8601, UTC).
    public var at: String
    /// `ok` or `error` (open for later values).
    public var result: String
    /// What was checked or what is wrong, one sentence.
    public var finding: String?
    /// With `error`: `checksum`, `unreadable`, `incomplete`, `schema_new`, `no_backup` or `error`.
    public var findingCode: String?

    public static let ok = "ok"
    public static let failure = "error"

    public enum CodingKeys: String, CodingKey, CaseIterable { case snapshot, at, result, finding, findingCode = "finding_code" }

    public init(snapshot: String, at: String, result: String, finding: String? = nil, findingCode: String? = nil) {
        self.snapshot = snapshot
        self.at = at
        self.result = result
        self.finding = finding
        self.findingCode = findingCode
    }
}

/// `ingest` in `GET /settings` (server session 45): where ingest stands, so that clients can show ingest, tech, backup
/// and backup check in one line. Every ingest counts (startup, watcher, schedule, scan), not
/// only a scan job. Numbers only here (permission `manage`), not in `GET /server`.
public struct IngestStatus: Codable, Sendable, Equatable {
    /// Since when the current run has been reading (ISO 8601, UTC); missing when none is running.
    public var runningSince: String?
    /// During a run: `files` (walk the folders), `tech` (read the tech of new and changed files) or
    /// `completion` (header checksums, duplicates, sidecars). Open list.
    public var step: String?
    /// Step `tech`: this many files of this run have been read, out of `tech_total`.
    public var techDone: Int?
    public var techTotal: Int?
    /// During a run: why the read throttle currently applies, `stream` (8 MiB/s), `load` (other programs, 16 MiB/s)
    /// or `stream_and_load` (2 MiB/s); missing = unthrottled.
    public var throttle: String?
    /// End of the last finished run since startup (ISO 8601, UTC); missing if none has finished yet.
    public var last: String?
    /// Duration of the last run in seconds, and the files whose tech it read.
    public var lastSeconds: Double?
    public var lastTech: Int?

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case runningSince = "running_since", step, techDone = "tech_done", techTotal = "tech_total", throttle
        case last, lastSeconds = "last_seconds", lastTech = "last_tech"
    }

    public init(runningSince: String? = nil, step: String? = nil, techDone: Int? = nil, techTotal: Int? = nil, throttle: String? = nil,
                last: String? = nil, lastSeconds: Double? = nil, lastTech: Int? = nil) {
        self.runningSince = runningSince
        self.step = step
        self.techDone = techDone
        self.techTotal = techTotal
        self.throttle = throttle
        self.last = last
        self.lastSeconds = lastSeconds
        self.lastTech = lastTech
    }
}

/// `GET /settings` (permission `manage`): settings that can be changed without a restart.
/// Currently those of the converter: when (`conversion_night_window`), in which order, how many
/// at the same time and how many per day `convert_video` jobs are handed out. The names match those
/// in `configuration.json` (camelCase there).
public struct ServerSettings: Codable, Sendable, Equatable {
    /// "23:00-06:30" (server local time, also across midnight); missing = any time.
    public var conversionNightWindow: String?
    /// `continue_watching` (started ones first, then movies by year, then series) or `created`.
    public var conversionOrder: String
    /// At most this many `convert_video` run at the same time (across all converters); missing = no limit.
    public var conversionConcurrent: Int?
    /// At most this many `convert_video` start per day; with a night window the day counts from its
    /// start (per night), otherwise from midnight. Missing = no limit.
    public var conversionsPerDay: Int?
    /// "03:30" (server local time): back up the data folder daily at this time (like
    /// `cinevia-server backup`), `backup_keep` snapshots are kept. Missing = off (default).
    public var backupDaily: String?
    /// Folder of the backups (server session 59): from configuration.json (`backupFolder`, default `<data>/backups`)
    /// or via the API, there only on a drive under /srv, /mnt, /media, /run/media (macOS /Volumes) or in the
    /// data folder. Missing on servers without it.
    public var backupFolder: String?
    /// This many snapshots are kept (server session 59; default 7). Missing on servers without it.
    public var backupKeep: Int?
    /// Read-only: time (ISO 8601) and folder name of the last daily backup since startup.
    public var lastBackup: String?
    /// Read-only: when the next daily backup starts (ISO 8601, UTC; the current time if it
    /// is due right now). Missing when `backup_daily` is off (server session 25).
    public var nextBackup: String?
    /// Read-only: from which snapshot the data folder was last restored (`cinevia-server
    /// restore`, server session 38); missing if never. Clients use it after a reinstall to show
    /// which snapshot applies.
    public var backupRestored: BackupRestored?
    /// Read-only: dry run restoring the newest snapshot (server session 44); missing until one has run.
    public var backupChecked: BackupChecked?
    /// Read-only: ingest status (server session 45); missing on servers without it.
    public var ingest: IngestStatus?
    /// Where each value comes from: `standard`, `configuration` (configuration.json) or `api` (last set with
    /// `PATCH /settings`; stored in `settings.json` in the data folder and takes precedence).
    public var origin: [String: String]
    /// Only with a night window: whether it is open now.
    public var nightWindowOpen: Bool?
    /// Recognize subtitles automatically at night (server session 59): in the night window (without one 01:00 to 06:00) the
    /// server creates `recognize_subtitles` for image-based tracks on its own. Missing on servers without it; default `true`.
    public var subtitleAutomatic: Bool?
    /// At most this many of them per night; missing = no limit (default 30, 10 until server session 64).
    public var subtitlePerDay: Int?
    /// Read-only (server session 65): whether a TMDB key is set (configuration.json `tmdbKey` or
    /// `PATCH` with `tmdb_key`). The server never reveals the key itself. Missing on servers without it.
    public var tmdbKeySet: Bool?
    /// Show stills only after approval (server session 73, task 68; owner 2026-12-11). Missing on servers without it;
    /// default `true`. Off: the server shows stills from own files right away.
    public var stillApproval: Bool?
    /// Compute companion audio automatically for all affected variants (server task 70, owner decision 3 of
    /// 2026-12-13): for each variant that has only DTS/DTS-HD/TrueHD in a language without an equivalent Dolby or
    /// PCM track, the server creates exactly one `convert_audio` with `parameter.companion_audio`. Missing on servers without it;
    /// default `false` (the owner's deputy enables it after acceptance).
    public var companionAudioAutomatic: Bool?

    public init(conversionNightWindow: String? = nil, conversionOrder: String = "continue_watching", conversionConcurrent: Int? = nil,
                conversionsPerDay: Int? = nil, backupDaily: String? = nil, lastBackup: String? = nil,
                nextBackup: String? = nil, backupRestored: BackupRestored? = nil,
                origin: [String: String] = [:], nightWindowOpen: Bool? = nil, backupChecked: BackupChecked? = nil,
                ingest: IngestStatus? = nil, subtitleAutomatic: Bool? = nil, subtitlePerDay: Int? = nil,
                backupFolder: String? = nil, backupKeep: Int? = nil, tmdbKeySet: Bool? = nil,
                stillApproval: Bool? = nil, companionAudioAutomatic: Bool? = nil) {
        self.companionAudioAutomatic = companionAudioAutomatic
        self.stillApproval = stillApproval
        self.tmdbKeySet = tmdbKeySet
        self.backupFolder = backupFolder
        self.backupKeep = backupKeep
        self.subtitleAutomatic = subtitleAutomatic
        self.subtitlePerDay = subtitlePerDay
        self.conversionNightWindow = conversionNightWindow
        self.conversionOrder = conversionOrder
        self.conversionConcurrent = conversionConcurrent
        self.conversionsPerDay = conversionsPerDay
        self.backupDaily = backupDaily
        self.lastBackup = lastBackup
        self.nextBackup = nextBackup
        self.backupRestored = backupRestored
        self.backupChecked = backupChecked
        self.ingest = ingest
        self.origin = origin
        self.nightWindowOpen = nightWindowOpen
    }

    /// `conversion_per_day` was called `conversions_per_day` until 1.0.0 draft 1 (Swift name unchanged); the
    /// old name is also in the response until 1.0.0 (`Stale`), also in `origin`.
    public enum CodingKeys: String, CodingKey, CaseIterable {
        case conversionNightWindow = "conversion_night_window", conversionOrder = "conversion_order"
        case conversionConcurrent = "conversion_concurrent", conversionsPerDay = "conversion_per_day"
        case backupDaily = "backup_daily", lastBackup = "last_backup"
        case nextBackup = "next_backup", backupRestored = "backup_restored"
        case backupChecked = "backup_checked", ingest
        case origin, nightWindowOpen = "night_window_open"
        case subtitleAutomatic = "subtitle_automatic", subtitlePerDay = "subtitle_per_day"
        case backupFolder = "backup_folder", backupKeep = "backup_keep"
        case tmdbKeySet = "tmdb_key_set"
        case stillApproval = "still_approval"
        case companionAudioAutomatic = "companion_audio_automatic"
        case conversionsPerDayStale = "conversions_per_day"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversionNightWindow = try c.decodeIfPresent(String.self, forKey: .conversionNightWindow)
        conversionOrder = try c.decode(String.self, forKey: .conversionOrder)
        conversionConcurrent = try c.decodeIfPresent(Int.self, forKey: .conversionConcurrent)
        conversionsPerDay = try c.decodeIfPresent(Int.self, forKey: .conversionsPerDay)
            ?? c.decodeIfPresent(Int.self, forKey: .conversionsPerDayStale)
        backupDaily = try c.decodeIfPresent(String.self, forKey: .backupDaily)
        lastBackup = try c.decodeIfPresent(String.self, forKey: .lastBackup)
        nextBackup = try c.decodeIfPresent(String.self, forKey: .nextBackup)
        backupRestored = try c.decodeIfPresent(BackupRestored.self, forKey: .backupRestored)
        backupChecked = try c.decodeIfPresent(BackupChecked.self, forKey: .backupChecked)
        ingest = try c.decodeIfPresent(IngestStatus.self, forKey: .ingest)
        origin = try c.decode([String: String].self, forKey: .origin).filter { Stale.fields[$0.key] == nil }
        nightWindowOpen = try c.decodeIfPresent(Bool.self, forKey: .nightWindowOpen)
        subtitleAutomatic = try c.decodeIfPresent(Bool.self, forKey: .subtitleAutomatic)
        subtitlePerDay = try c.decodeIfPresent(Int.self, forKey: .subtitlePerDay)
        backupFolder = try c.decodeIfPresent(String.self, forKey: .backupFolder)
        backupKeep = try c.decodeIfPresent(Int.self, forKey: .backupKeep)
        tmdbKeySet = try c.decodeIfPresent(Bool.self, forKey: .tmdbKeySet)
        stillApproval = try c.decodeIfPresent(Bool.self, forKey: .stillApproval)
        companionAudioAutomatic = try c.decodeIfPresent(Bool.self, forKey: .companionAudioAutomatic)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(conversionNightWindow, forKey: .conversionNightWindow)
        try c.encode(conversionOrder, forKey: .conversionOrder)
        try c.encodeIfPresent(conversionConcurrent, forKey: .conversionConcurrent)
        try c.encodeIfPresent(conversionsPerDay, forKey: .conversionsPerDay)
        try c.encodeIfPresent(conversionsPerDay, forKey: .conversionsPerDayStale)
        try c.encodeIfPresent(backupDaily, forKey: .backupDaily)
        try c.encodeIfPresent(lastBackup, forKey: .lastBackup)
        try c.encodeIfPresent(nextBackup, forKey: .nextBackup)
        try c.encodeIfPresent(backupRestored, forKey: .backupRestored)
        try c.encodeIfPresent(backupChecked, forKey: .backupChecked)
        try c.encodeIfPresent(ingest, forKey: .ingest)
        var h = origin
        for (old, new) in Stale.fields { if let w = h[new], h[old] == nil { h[old] = w } }
        try c.encode(h, forKey: .origin)
        try c.encodeIfPresent(nightWindowOpen, forKey: .nightWindowOpen)
        try c.encodeIfPresent(subtitleAutomatic, forKey: .subtitleAutomatic)
        try c.encodeIfPresent(subtitlePerDay, forKey: .subtitlePerDay)
        try c.encodeIfPresent(backupFolder, forKey: .backupFolder)
        try c.encodeIfPresent(backupKeep, forKey: .backupKeep)
        try c.encodeIfPresent(tmdbKeySet, forKey: .tmdbKeySet)
        try c.encodeIfPresent(stillApproval, forKey: .stillApproval)
        try c.encodeIfPresent(companionAudioAutomatic, forKey: .companionAudioAutomatic)
    }

    /// Fields that `PATCH` can change (without `origin`, `night_window_open`, `last_backup`, `next_backup`,
    /// `backup_restored`, `backup_checked` and `ingest`). `tmdb_key` only in `PATCH` and `origin`
    /// (the response only names `tmdb_key_set`).
    public static let changeable: [String] = [CodingKeys.conversionNightWindow, .conversionOrder, .conversionConcurrent, .conversionsPerDay,
                                             .backupDaily, .subtitleAutomatic, .subtitlePerDay,
                                             .backupFolder, .backupKeep, .stillApproval, .companionAudioAutomatic].map(\.rawValue) + [SettingsChange.CodingKeys.tmdbKey.rawValue]
    /// "HH:MM" with hours 0 to 23 as minute of the day.
    public static func timeMinute(_ text: String) -> Int? {
        let t = text.split(separator: ":", omittingEmptySubsequences: false)
        guard t.count == 2, t[0].count == 2, t[1].count == 2, let h = Int(t[0]), let m = Int(t[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }
    /// "HH:MM-HH:MM" with hours 0 to 24, start different from end (end before start: across midnight).
    public static func nightWindowMinutes(_ text: String) -> (from: Int, to: Int)? {
        let t = text.split(separator: "-").map { $0.split(separator: ":") }
        guard t.count == 2, t.allSatisfy({ $0.count == 2 }) else { return nil }
        let m = t.map { x -> Int? in
            guard let h = Int(x[0]), let mi = Int(x[1]), (0...24).contains(h), (0...59).contains(mi), h * 60 + mi <= 1440 else { return nil }
            return h * 60 + mi
        }
        guard let a = m[0], let b = m[1], a != b else { return nil }
        return (a, b)
    }

    /// First invalid field of a change with reason (same in server and example server), otherwise nil.
    public static func failure(_ a: SettingsChange) -> (field: String, message: Message)? {
        if case let .set(f) = a.conversionNightWindow, nightWindowMinutes(f) == nil {
            return (CodingKeys.conversionNightWindow.rawValue, Message("night_window_format"))
        }
        if let r = a.conversionOrder, !orders.contains(r) {
            return (CodingKeys.conversionOrder.rawValue, Message("one_of", ["values": .list(orders.map { .text($0) })]))
        }
        if case let .set(g) = a.conversionConcurrent, !(1...concurrentAtMost).contains(g) {
            return (CodingKeys.conversionConcurrent.rawValue, Message("range_between", ["from": .whole(1), "to": .whole(concurrentAtMost)]))
        }
        if case let .set(t) = a.conversionsPerDay, !(1...perDayAtMost).contains(t) {
            return (CodingKeys.conversionsPerDay.rawValue, Message("range_between", ["from": .whole(1), "to": .whole(perDayAtMost)]))
        }
        if case let .set(z) = a.backupDaily, timeMinute(z) == nil {
            return (CodingKeys.backupDaily.rawValue, Message("time_format"))
        }
        if case let .set(t) = a.subtitlePerDay, !(1...perDayAtMost).contains(t) {
            return (CodingKeys.subtitlePerDay.rawValue, Message("range_between", ["from": .whole(1), "to": .whole(perDayAtMost)]))
        }
        if case let .set(o) = a.backupFolder, !folderClean(o) {
            return (CodingKeys.backupFolder.rawValue, Message("path_absolute"))
        }
        if case let .set(t) = a.tmdbKey, !isTmdbKeyClean(t) {
            return (SettingsChange.CodingKeys.tmdbKey.rawValue, Message("tmdb_key_format"))
        }
        if case let .set(b) = a.backupKeep, !backupKeepRange.contains(b) {
            return (CodingKeys.backupKeep.rawValue, Message("range_between", ["from": .whole(backupKeepRange.lowerBound),
                                                                                 "to": .whole(backupKeepRange.upperBound)]))
        }
        return nil
    }

    /// TMDB key (server session 65): v3 key (32 hex characters) or read access token (v4), 16 to 1024 visible
    /// ASCII characters without spaces. Whether TMDB accepts it only shows during the lookup (log).
    public static func isTmdbKeyClean(_ s: String) -> Bool {
        (16...1024).contains(s.utf8.count) && s.utf8.allSatisfy { (0x21...0x7e).contains($0) }
    }

    /// Absolute, without `.` and `..` as a component, without control characters, at most 1024 characters.
    public static func folderClean(_ p: String) -> Bool {
        guard p.hasPrefix("/"), p.utf8.count <= 1024, !p.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
        return !p.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    /// Snapshots via the API: 3 to 90 (configuration.json 1 to 365). A token with `manage` should not be able to
    /// clear away all old snapshots in one step.
    public static let backupKeepRange = 3...90

    public static let orders = ["continue_watching", "created"]
    public static let concurrentAtMost = 16
    public static let perDayAtMost = 1000
}

/// `PATCH /settings` (permission `manage`): missing fields stay; `null` switches off
/// (no night window, no limit). `reset: true` discards all values set via the API
/// (then configuration.json applies again), after that the fields of this request apply.
public struct SettingsChange: Codable, Sendable, Equatable {
    public var conversionNightWindow: FieldChange<String>
    /// `null` is invalid here.
    public var conversionOrder: String?
    public var conversionConcurrent: FieldChange<Int>
    public var conversionsPerDay: FieldChange<Int>
    public var backupDaily: FieldChange<String>
    /// `null` is invalid here (server session 59).
    public var subtitleAutomatic: Bool?
    public var subtitlePerDay: FieldChange<Int>
    /// `null`: back to the folder from configuration.json (server session 59).
    public var backupFolder: FieldChange<String>
    /// `null`: back to the number from configuration.json.
    public var backupKeep: FieldChange<Int>
    /// The customer's own TMDB key (server session 65, owner 2026-11-16): posters and a second runtime from TMDB.
    /// `null` switches TMDB off (also one from configuration.json). Write-only.
    public var tmdbKey: FieldChange<String>
    /// `null` is invalid here (server session 73).
    public var stillApproval: Bool?
    /// `null` is invalid here (server task 70).
    public var companionAudioAutomatic: Bool?
    public var reset: Bool?

    public init(conversionNightWindow: FieldChange<String> = .remains, conversionOrder: String? = nil,
                conversionConcurrent: FieldChange<Int> = .remains, conversionsPerDay: FieldChange<Int> = .remains,
                backupDaily: FieldChange<String> = .remains, reset: Bool? = nil,
                subtitleAutomatic: Bool? = nil, subtitlePerDay: FieldChange<Int> = .remains,
                backupFolder: FieldChange<String> = .remains, backupKeep: FieldChange<Int> = .remains,
                tmdbKey: FieldChange<String> = .remains, stillApproval: Bool? = nil, companionAudioAutomatic: Bool? = nil) {
        self.companionAudioAutomatic = companionAudioAutomatic
        self.stillApproval = stillApproval
        self.tmdbKey = tmdbKey
        self.backupFolder = backupFolder
        self.backupKeep = backupKeep
        self.subtitleAutomatic = subtitleAutomatic
        self.subtitlePerDay = subtitlePerDay
        self.conversionNightWindow = conversionNightWindow
        self.conversionOrder = conversionOrder
        self.conversionConcurrent = conversionConcurrent
        self.conversionsPerDay = conversionsPerDay
        self.backupDaily = backupDaily
        self.reset = reset
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversionNightWindow = try c.field(String.self, .conversionNightWindow)
        if c.contains(.conversionOrder), try c.decodeNil(forKey: .conversionOrder) {
            throw DecodingError.valueNotFound(String.self, .init(codingPath: [CodingKeys.conversionOrder],
                                                                 debugDescription: "conversion_order must not be null"))
        }
        conversionOrder = try c.decodeIfPresent(String.self, forKey: .conversionOrder)
        conversionConcurrent = try c.field(Int.self, .conversionConcurrent)
        // Old name until 1.0.0 (Stale); both with different values is an error
        let new = try c.field(Int.self, .conversionsPerDay), old = try c.field(Int.self, .conversionsPerDayStale)
        if new != .remains, old != .remains, new != old {
            throw DecodingError.dataCorruptedError(forKey: .conversionsPerDayStale, in: c,
                                                   debugDescription: "conversion_per_day and conversions_per_day (old name) contradict each other")
        }
        conversionsPerDay = new != .remains ? new : old
        backupDaily = try c.field(String.self, .backupDaily)
        if c.contains(.subtitleAutomatic), try c.decodeNil(forKey: .subtitleAutomatic) {
            throw DecodingError.valueNotFound(Bool.self, .init(codingPath: [CodingKeys.subtitleAutomatic],
                                                               debugDescription: "subtitle_automatic must not be null"))
        }
        subtitleAutomatic = try c.decodeIfPresent(Bool.self, forKey: .subtitleAutomatic)
        subtitlePerDay = try c.field(Int.self, .subtitlePerDay)
        backupFolder = try c.field(String.self, .backupFolder)
        backupKeep = try c.field(Int.self, .backupKeep)
        tmdbKey = try c.field(String.self, .tmdbKey)
        if c.contains(.stillApproval), try c.decodeNil(forKey: .stillApproval) {
            throw DecodingError.valueNotFound(Bool.self, .init(codingPath: [CodingKeys.stillApproval],
                                                               debugDescription: "still_approval must not be null"))
        }
        stillApproval = try c.decodeIfPresent(Bool.self, forKey: .stillApproval)
        if c.contains(.companionAudioAutomatic), try c.decodeNil(forKey: .companionAudioAutomatic) {
            throw DecodingError.valueNotFound(Bool.self, .init(codingPath: [CodingKeys.companionAudioAutomatic],
                                                               debugDescription: "companion_audio_automatic must not be null"))
        }
        companionAudioAutomatic = try c.decodeIfPresent(Bool.self, forKey: .companionAudioAutomatic)
        reset = try c.decodeIfPresent(Bool.self, forKey: .reset)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.field(conversionNightWindow, .conversionNightWindow)
        try c.encodeIfPresent(conversionOrder, forKey: .conversionOrder)
        try c.field(conversionConcurrent, .conversionConcurrent)
        try c.field(conversionsPerDay, .conversionsPerDay)
        try c.field(backupDaily, .backupDaily)
        try c.encodeIfPresent(subtitleAutomatic, forKey: .subtitleAutomatic)
        try c.field(subtitlePerDay, .subtitlePerDay)
        try c.field(backupFolder, .backupFolder)
        try c.field(backupKeep, .backupKeep)
        try c.field(tmdbKey, .tmdbKey)
        try c.encodeIfPresent(stillApproval, forKey: .stillApproval)
        try c.encodeIfPresent(companionAudioAutomatic, forKey: .companionAudioAutomatic)
        try c.encodeIfPresent(reset, forKey: .reset)
    }

    public var empty: Bool {
        conversionNightWindow == .remains && conversionOrder == nil && conversionConcurrent == .remains && conversionsPerDay == .remains
            && backupDaily == .remains && subtitleAutomatic == nil && subtitlePerDay == .remains
            && backupFolder == .remains && backupKeep == .remains && tmdbKey == .remains && stillApproval == nil && companionAudioAutomatic == nil
            && reset != true
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case conversionNightWindow = "conversion_night_window", conversionOrder = "conversion_order"
        case conversionConcurrent = "conversion_concurrent", conversionsPerDay = "conversion_per_day"
        case backupDaily = "backup_daily", reset
        case subtitleAutomatic = "subtitle_automatic", subtitlePerDay = "subtitle_per_day"
        case backupFolder = "backup_folder", backupKeep = "backup_keep"
        case tmdbKey = "tmdb_key"
        case stillApproval = "still_approval"
        case companionAudioAutomatic = "companion_audio_automatic"
        /// Old name of `conversion_per_day`, accepted until 1.0.0 (`Stale`).
        case conversionsPerDayStale = "conversions_per_day"
    }

    /// The fields that `PATCH` knows, without the deprecated names (for error messages).
    public static var known: [String] { CodingKeys.allCases.map(\.rawValue).filter { Stale.fields[$0] == nil } }
}

/// `GET /jobs/overview` (permission `read`): how far along the queue is, when it continues,
/// how long it still needs and how much space the results take. For a progress display
/// in the app without loading all jobs.
public struct JobOverview: Codable, Sendable, Equatable {
    /// Count per status (`waiting`, `running`, `done`, `error`, `canceled`), all kinds.
    public var count: [String: Int]
    /// Only `convert_video`, per status.
    public var video: [String: Int]
    /// With a night window: "23:00-06:30" and whether it is open now.
    public var nightWindow: String?
    public var nightWindowOpen: Bool?
    /// When the next waiting `convert_video` is expected to start (ISO 8601): now if a
    /// slot is free and the window is open, otherwise the start of the next window or day. Missing without
    /// waiting jobs.
    public var nextStart: String?
    /// Since when the longest-running `convert_video` has been computing (ISO 8601); missing when none is running.
    public var runningSince: String?
    /// When the first running `convert_video` is expected to be done (ISO 8601): now plus its
    /// reported `remaining_time` (the converter measures it on the segments of this job), without a report from
    /// the measured speed; missing when none is running or there is nothing to estimate.
    public var nextDone: String?
    /// Why the next one does not start right away: `night_window`, `concurrent`, `daily_limit`; missing when it may start now.
    public var waitingOn: String?
    public static let waitReasons = ["night_window", "concurrent", "daily_limit"]
    /// `convert_video` started today (or this night) and the limit for it.
    public var startedToday: Int
    public var perDay: Int?
    public var concurrent: Int?
    /// Sum of the runtimes (movie, seconds) of the waiting and running `convert_video`.
    public var movieSeconds: Double
    /// Measured speed: seconds of movie per second of compute time (median of the last finished
    /// `convert_video`, Pi about 2.7); missing without a measurement.
    public var speed: Double?
    /// From how many finished jobs `speed` comes.
    public var measured: Int
    /// Pure compute time of the queue in seconds (running ones with their reported `remaining_time`), without
    /// pauses outside the night window; missing without speed.
    public var remainingTime: Double?
    /// Expected end of the queue (ISO 8601) with night window, daily limit and
    /// concurrent converters; missing without speed.
    public var eta: String?
    /// Bytes of all converter results in the catalog (variants `conversion`).
    public var used: Int64
    /// Of these, from `convert_video` (converted variants), with count and movie duration for the estimate.
    public var usedVideo: Int64
    /// Estimated space for the waiting and running `convert_video` in bytes (bytes per second
    /// of the previous results times `movie_seconds`); missing without a result.
    public var spaceEstimated: Int64?
    /// Free space per source holding waiting originals (bytes, from statvfs).
    public var freeSpace: [Free]
    public var message: String
    public var messageCode: String?
    public var messageValues: [String: JSONValue]?
    /// Converters that claimed jobs in the last 15 minutes, with what they are missing (server session 33);
    /// missing when none has reported.
    public var converter: [ConverterStatus]?
    /// Companion audio (server task 70): "n of m variants have companion audio"; missing on servers without it.
    public var companionAudio: CompanionAudioStatus?
    /// Check for places the disc could not be read; missing on servers without it.
    public var integrity: IntegrityStatus?

    public struct IntegrityStatus: Codable, Sendable, Equatable {
        /// Variants checked, all that can be checked, and damaged ones among the checked.
        public var checked: Int
        public var total: Int
        public var damaged: Int
        /// Is the check on (`integrityCheck` in the configuration)?
        public var automatic: Bool
        /// File being checked right now and how far (0...1).
        public var fileId: String?
        public var progress: Double?
        /// `off` or `playback` (someone is watching).
        public var paused: String?
        public init(checked: Int = 0, total: Int = 0, damaged: Int = 0, automatic: Bool = true, fileId: String? = nil,
                    progress: Double? = nil, paused: String? = nil) {
            self.checked = checked; self.total = total; self.damaged = damaged; self.automatic = automatic
            self.fileId = fileId; self.progress = progress; self.paused = paused
        }
        public enum CodingKeys: String, CodingKey, CaseIterable { case checked, total, damaged, automatic, fileId = "file_id", progress, paused }
        /// Values of `paused`.
        public static let pausedValues = ["off", "playback"]
    }

    public struct CompanionAudioStatus: Codable, Sendable, Equatable {
        /// Variants with a valid audio file.
        public var with: Int
        /// Variants that need companion audio (only DTS/DTS-HD/TrueHD in at least one language), including `with`.
        public var affected: Int
        /// Variants with an audio file that no longer matches the original (size, modification time or playlist differ).
        public var invalid: Int
        /// `convert_audio` with `parameter.companion_audio` per status.
        public var waiting: Int
        public var running: Int
        public var failure: Int
        /// Is the automatic queue on (`companion_audio_automatic`)?
        public var automatic: Bool
        /// Why it is not progressing right now: `off`, `space` (under 200 GB free), `playback` (playback from the same
        /// drive); missing when it is running or there is nothing to do.
        public var paused: String?
        public init(with: Int = 0, affected: Int = 0, invalid: Int = 0, waiting: Int = 0, running: Int = 0, failure: Int = 0,
                    automatic: Bool = false, paused: String? = nil) {
            self.with = with
            self.affected = affected
            self.invalid = invalid
            self.waiting = waiting
            self.running = running
            self.failure = failure
            self.automatic = automatic
            self.paused = paused
        }
        public enum CodingKeys: String, CodingKey, CaseIterable { case with, affected, invalid, waiting, running, failure = "error", automatic, paused }
        /// Values of `paused`.
        public static let pausedValues = ["off", "space", "playback"]
    }

    public struct Free: Codable, Sendable, Equatable {
        public var sourceId: String
        public var freeSpace: Int64
        public init(sourceId: String, freeSpace: Int64) {
            self.sourceId = sourceId
            self.freeSpace = freeSpace
        }
        public enum CodingKeys: String, CodingKey, CaseIterable { case sourceId = "source_id", freeSpace = "free" }
    }

    public init(count: [String: Int] = [:], video: [String: Int] = [:], nightWindow: String? = nil, nightWindowOpen: Bool? = nil,
                nextStart: String? = nil, runningSince: String? = nil, nextDone: String? = nil, waitingOn: String? = nil, startedToday: Int = 0, perDay: Int? = nil, concurrent: Int? = nil,
                movieSeconds: Double = 0, speed: Double? = nil, measured: Int = 0, remainingTime: Double? = nil, eta: String? = nil,
                used: Int64 = 0, usedVideo: Int64 = 0, spaceEstimated: Int64? = nil, freeSpace: [Free] = [], message: String = "",
                messageCode: String? = nil, messageValues: [String: JSONValue]? = nil, converter: [ConverterStatus]? = nil, companionAudio: CompanionAudioStatus? = nil) {
        self.companionAudio = companionAudio
        self.converter = converter
        self.count = count
        self.video = video
        self.nightWindow = nightWindow
        self.nightWindowOpen = nightWindowOpen
        self.nextStart = nextStart
        self.runningSince = runningSince
        self.nextDone = nextDone
        self.waitingOn = waitingOn
        self.startedToday = startedToday
        self.perDay = perDay
        self.concurrent = concurrent
        self.movieSeconds = movieSeconds
        self.speed = speed
        self.measured = measured
        self.remainingTime = remainingTime
        self.eta = eta
        self.used = used
        self.usedVideo = usedVideo
        self.spaceEstimated = spaceEstimated
        self.freeSpace = freeSpace
        self.message = message
        self.messageCode = messageCode
        self.messageValues = messageValues
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case count, video, nightWindow = "night_window", nightWindowOpen = "night_window_open", nextStart = "next_start", waitingOn = "waiting_on"
        case runningSince = "running_since", nextDone = "next_done"
        case startedToday = "started_today", perDay = "per_day", concurrent, movieSeconds = "movie_seconds", speed, measured
        case remainingTime = "remaining_time", eta = "eta", used, usedVideo = "used_video", spaceEstimated = "space_estimated", freeSpace = "free"
        case message, messageCode = "message_code", messageValues = "message_values", converter, companionAudio = "companion_audio", integrity
    }

    /// Short text: "174 waiting (30.6 h of film), 0 running, 2 done; at 2.7x real time 11.3 h of compute time".
    ///
    /// `count` (per kind and status, without scan): if jobs of kinds other than `convert_video` are waiting or running,
    /// the message appends them (`_other`, server session 48); the video part stays word for word the same.
    public static func summary(waiting: Int, running: Int, done: Int, movieSeconds: Double, speed: Double?,
                                       remainingTime: Double?, other: [String: [String: Int]] = [:]) -> Message {
        var values: [String: JSONValue] = ["waiting": .whole(waiting), "running": .whole(running), "done": .whole(done),
                                         "hours": .number((movieSeconds / 360).rounded() / 10)]
        var code = "jobs_overview"
        if let speed, let remainingTime {
            values["speed"] = .number((speed * 10).rounded() / 10)
            values["compute_hours"] = .number((remainingTime / 360).rounded() / 10)
            code += "_time"
        }
        let open = other.filter { $0.key != JobKind.convertVideo.rawValue && ($0.value["waiting", default: 0] + $0.value["running", default: 0]) > 0 }
        guard !open.isEmpty else { return Message(code, values) }
        values["other_waiting"] = .whole(open.values.reduce(0) { $0 + $1["waiting", default: 0] })
        values["other_running"] = .whole(open.values.reduce(0) { $0 + $1["running", default: 0] })
        values["kinds"] = .list(open.keys.sorted().map { .text($0) })
        return Message(code + "_other", values)
    }
}
