#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol
import NIOConcurrencyHelpers

/// Settings that `PATCH /settings` (and MCP `set_settings`) change at runtime.
///
/// Values from the API live in `settings.json` in the data directory and take precedence over
/// `configuration.json`: for the system service the configuration lives under `/etc` and is read-only
/// there (`ProtectSystem=strict`), while the data directory is writable. A key in the file means
/// "set via the API", `null` means "off" (no night window, no limit). `reset`
/// deletes the file; then configuration.json applies again.
final class SettingsStore: Sendable {
    /// Values from configuration.json (and defaults), as read at startup.
    struct Values: Equatable, Sendable {
        var nightWindow: String?
        var order: String
        var concurrent: Int?
        var perDay: Int?
        var backup: String?
        var subtitleAutomatic = true
        var subtitlePerDay: Int? = Catalog.subtitlePerDayStandard
        /// Folder of the backups; nil only without a data directory (tests, examples).
        var backupFolder: String?
        var backupKeep = Backup.retainStandard
        /// The customer's own TMDB key (server session 65); never in responses, log or audit.
        var tmdbKey: String?
        /// Show stills only after approval (server session 73, task 68); only via the API.
        var stillApproval = true
        /// Companion audio queue (server task 70); only via the API, off by default.
        var companionAudioAutomatic = false
    }

    let path: String?
    private let base: Values
    /// Which fields were present in configuration.json (otherwise default).
    private let fromFile: Set<String>
    private let state: NIOLockedValueBox<[String: JSONValue]>
    private let catalog: Catalog
    /// Last daily backup (time and folder name) for `last_backup`.
    let lastBackup = NIOLockedValueBox<String?>(nil)
    /// Note left by `restore` (`backup_restored`), read at startup.
    let backupRestored = NIOLockedValueBox<BackupRestored?>(nil)
    /// Dry run of restoring the newest snapshot (`backup_checked`), read at startup.
    let backupChecked = NIOLockedValueBox<BackupChecked?>(nil)
    /// When `backup_daily` was switched on or changed via the API since startup: a time of day that has
    /// already passed today is then not made up by the server (`Backup.due`).
    let backupSet = NIOLockedValueBox<Int64?>(nil)
    /// Folder of the daily backup once it is running (`Backup.dailyStart`); without it there is no
    /// `next_backup`.
    let backupFolder = NIOLockedValueBox<String?>(nil)
    /// Data directory for checking `backup_folder`; nil: no check (tests, examples).
    private let data: String?
    /// Receives the TMDB key now in effect whenever it changes (the lookup, Commands.swift).
    let onTmdb = NIOLockedValueBox<(@Sendable (String?) -> Void)?>(nil)

    /// `path` nil: in memory only (tests, examples).
    init(configuration k: Configuration, fromFile: Set<String>, path: String?, catalog: Catalog, data: String? = nil) {
        self.path = path
        self.data = data
        base = Values(nightWindow: k.conversionNightWindow, order: k.conversionOrder, concurrent: k.conversionConcurrent,
                      perDay: k.conversionsPerDay, backup: k.backupDaily, subtitleAutomatic: k.subtitleAutomatic,
                      subtitlePerDay: k.subtitlePerDay,
                      backupFolder: k.backupFolder.map(Posix.absolute) ?? data.map { Posix.absolute($0) + "/backups" },
                      backupKeep: k.backupKeep, tmdbKey: k.tmdbKey)
        self.fromFile = fromFile
        self.catalog = catalog
        var read: [String: JSONValue] = [:]
        if let path, Posix.info(path) != nil, let text = try? Certificate.readText(path),
           case let .object(o)? = try? JSONDecoder().decode(JSONValue.self, from: LegacyV1.storedData(Data(text.utf8))) {
            // Carry old names (saved before 1.0.0-rc.1) forward under the new name
            var o = o
            for (old, new) in Stale.fields { if let w = o.removeValue(forKey: old), o[new] == nil { o[new] = w } }
            read = o.filter { ServerSettings.changeable.contains($0.key) }
        }
        state = NIOLockedValueBox(read)
        apply(values(read))
    }

    /// Configuration key (camelCase) to the API field.
    static let configurationNames: [String: String] = [
        "conversionNightWindow": ServerSettings.CodingKeys.conversionNightWindow.rawValue,
        "conversionOrder": ServerSettings.CodingKeys.conversionOrder.rawValue,
        "conversionConcurrent": ServerSettings.CodingKeys.conversionConcurrent.rawValue,
        "conversionPerDay": ServerSettings.CodingKeys.conversionsPerDay.rawValue,
        "conversionsPerDay": ServerSettings.CodingKeys.conversionsPerDay.rawValue,
        "backupDaily": ServerSettings.CodingKeys.backupDaily.rawValue,
        "subtitleAutomatic": ServerSettings.CodingKeys.subtitleAutomatic.rawValue,
        "subtitlePerDay": ServerSettings.CodingKeys.subtitlePerDay.rawValue,
        "backupFolder": ServerSettings.CodingKeys.backupFolder.rawValue,
        "backupKeep": ServerSettings.CodingKeys.backupKeep.rawValue,
        "tmdbKey": SettingsChange.CodingKeys.tmdbKey.rawValue,
        "stillApproval": ServerSettings.CodingKeys.stillApproval.rawValue,
        "companionAudioAutomatic": ServerSettings.CodingKeys.companionAudioAutomatic.rawValue,
    ]

    private func values(_ api: [String: JSONValue]) -> Values {
        var w = base
        typealias K = ServerSettings.CodingKeys
        if let v = api[K.conversionNightWindow.rawValue] { w.nightWindow = v.text }
        if let v = api[K.conversionOrder.rawValue]?.text { w.order = v }
        if let v = api[K.conversionConcurrent.rawValue] { w.concurrent = v.whole }
        if let v = api[K.conversionsPerDay.rawValue] { w.perDay = v.whole }
        if let v = api[K.backupDaily.rawValue] { w.backup = v.text }
        if case let .bool(b)? = api[K.subtitleAutomatic.rawValue] { w.subtitleAutomatic = b }
        if let v = api[K.subtitlePerDay.rawValue] { w.subtitlePerDay = v.whole }
        if let v = api[K.backupFolder.rawValue]?.text { w.backupFolder = v }
        if let v = api[K.backupKeep.rawValue]?.whole { w.backupKeep = v }
        if let v = api[SettingsChange.CodingKeys.tmdbKey.rawValue] { w.tmdbKey = v.text }
        if w.tmdbKey?.withoutBorder(" ").isEmpty == true { w.tmdbKey = nil }
        if case let .bool(b)? = api[K.stillApproval.rawValue] { w.stillApproval = b }
        if case let .bool(b)? = api[K.companionAudioAutomatic.rawValue] { w.companionAudioAutomatic = b }
        return w
    }

    private func apply(_ w: Values) {
        catalog.conversionSet(nightWindow: w.nightWindow.flatMap(NightWindow.init), order: w.order,
                                     concurrent: w.concurrent, perDay: w.perDay)
        catalog.subtitleSet(automatic: w.subtitleAutomatic, perDay: w.subtitlePerDay)
        catalog.stillSet(approval: w.stillApproval)
        catalog.companionAudioSet(automatic: w.companionAudioAutomatic)
        onTmdb.withLockedValue { $0 }?(w.tmdbKey)
    }

    /// The TMDB key now in effect (API before configuration.json); nil = TMDB off.
    var tmdbKey: String? { values(state.withLockedValue { $0 }).tmdbKey }

    func readFile(now: Int64 = Posix.now) -> ServerSettings {
        let api = state.withLockedValue { $0 }
        let w = values(api)
        var origin: [String: String] = [:]
        for (conf, field) in Self.configurationNames {
            // two names in configuration.json for one field (conversionPerDay, old conversionsPerDay)
            let value = api[field] != nil ? "api" : fromFile.contains(conf) ? "configuration" : "standard"
            if origin[field] == nil || origin[field] == "standard" { origin[field] = value }
        }
        return ServerSettings(conversionNightWindow: w.nightWindow, conversionOrder: w.order, conversionConcurrent: w.concurrent,
                             conversionsPerDay: w.perDay, backupDaily: w.backup, lastBackup: lastBackup.withLockedValue { $0 },
                             nextBackup: nextBackup(w, now: now),
                             backupRestored: backupRestored.withLockedValue { $0 },
                             origin: origin,
                             nightWindowOpen: w.nightWindow.flatMap(NightWindow.init).map { $0.contains(NightWindow.minute(now)) },
                             backupChecked: backupChecked.withLockedValue { $0 },
                             ingest: catalog.ingestStatus(), subtitleAutomatic: w.subtitleAutomatic,
                             subtitlePerDay: w.subtitlePerDay, backupFolder: w.backupFolder, backupKeep: w.backupKeep,
                             tmdbKeySet: w.tmdbKey != nil, stillApproval: w.stillApproval,
                             companionAudioAutomatic: w.companionAudioAutomatic)
    }

    /// Folder and number of snapshots now in effect (API before configuration.json); `Backup.dailyStart` reads
    /// them before every backup.
    var backupTarget: (folder: String?, keep: Int) {
        let w = values(state.withLockedValue { $0 })
        return (w.backupFolder, w.backupKeep)
    }

    private func nextBackup(_ w: Values, now: Int64) -> String? {
        guard let running = backupFolder.withLockedValue({ $0 }) else { return nil }
        let folder = w.backupFolder ?? running
        return Backup.next(minute: w.backup.flatMap(ServerSettings.timeMinute), now: now, last: Backup.last(folder),
                                  isSet: backupSet.withLockedValue { $0 }).map(TimeFormat.iso)
    }

    /// Minute of the day (local time) of the daily backup; nil = off.
    var backupMinute: Int? {
        values(state.withLockedValue { $0 }).backup.flatMap(ServerSettings.timeMinute)
    }

    enum Problem: Error {
        /// Field and message for `400 invalid_request`
        case invalid(String, Message)
        case notSaved(String)
    }

    /// Checks and applies the change; returns the changed fields (empty: nothing different).
    @discardableResult
    func applyChange(_ a: SettingsChange, time: Int64 = Posix.now) throws -> [String] {
        typealias K = ServerSettings.CodingKeys
        if let (field, m) = ServerSettings.failure(a) { throw Problem.invalid(field, m) }
        // Check and create the folder before taking the lock (file system); only with a data directory
        if case let .set(o) = a.backupFolder, let data, let standard = base.backupFolder,
           let m = Backup.folderSuitable(o, data: data, configured: standard) {
            throw Problem.invalid(K.backupFolder.rawValue, m)
        }
        return try state.withLockedValue { api in
            let before = api
            var new = a.reset == true ? [:] : api
            func set<T>(_ f: FieldChange<T>, _ k: K, _ value: (T) -> JSONValue) {
                switch f {
                case .remains: break
                case .delete: new[k.rawValue] = .null
                case let .set(w): new[k.rawValue] = value(w)
                }
            }
            set(a.conversionNightWindow, .conversionNightWindow) { .text($0) }
            if let r = a.conversionOrder { new[K.conversionOrder.rawValue] = .text(r) }
            set(a.conversionConcurrent, .conversionConcurrent) { .whole($0) }
            set(a.conversionsPerDay, .conversionsPerDay) { .whole($0) }
            set(a.backupDaily, .backupDaily) { .text($0) }
            if let b = a.subtitleAutomatic { new[K.subtitleAutomatic.rawValue] = .bool(b) }
            if let b = a.stillApproval { new[K.stillApproval.rawValue] = .bool(b) }
            if let b = a.companionAudioAutomatic { new[K.companionAudioAutomatic.rawValue] = .bool(b) }
            set(a.subtitlePerDay, .subtitlePerDay) { .whole($0) }
            // null: TMDB off, even if configuration.json has a key
            switch a.tmdbKey {
            case .remains: break
            case .delete: new[SettingsChange.CodingKeys.tmdbKey.rawValue] = .null
            case let .set(t): new[SettingsChange.CodingKeys.tmdbKey.rawValue] = .text(t)
            }
            // null: back to the value from configuration.json (not "off")
            switch a.backupFolder {
            case .remains: break
            case .delete: new[K.backupFolder.rawValue] = nil
            case let .set(o): new[K.backupFolder.rawValue] = .text(Posix.absolute(o))
            }
            switch a.backupKeep {
            case .remains: break
            case .delete: new[K.backupKeep.rawValue] = nil
            case let .set(b): new[K.backupKeep.rawValue] = .whole(b)
            }
            let old = values(before), now = values(new)
            var changed: [String] = []
            if old.nightWindow != now.nightWindow { changed.append(K.conversionNightWindow.rawValue) }
            if old.order != now.order { changed.append(K.conversionOrder.rawValue) }
            if old.concurrent != now.concurrent { changed.append(K.conversionConcurrent.rawValue) }
            if old.perDay != now.perDay { changed.append(K.conversionsPerDay.rawValue) }
            if old.subtitleAutomatic != now.subtitleAutomatic { changed.append(K.subtitleAutomatic.rawValue) }
            if old.subtitlePerDay != now.subtitlePerDay { changed.append(K.subtitlePerDay.rawValue) }
            if old.backupFolder != now.backupFolder { changed.append(K.backupFolder.rawValue) }
            if old.backupKeep != now.backupKeep { changed.append(K.backupKeep.rawValue) }
            if old.stillApproval != now.stillApproval { changed.append(K.stillApproval.rawValue) }
            if old.companionAudioAutomatic != now.companionAudioAutomatic { changed.append(K.companionAudioAutomatic.rawValue) }
            if old.tmdbKey != now.tmdbKey { changed.append(SettingsChange.CodingKeys.tmdbKey.rawValue) }
            if old.backup != now.backup {
                changed.append(K.backupDaily.rawValue)
                backupSet.withLockedValue { $0 = time }
            }
            guard new != before else { return changed }
            if let path {
                do {
                    if new.isEmpty {
                        try Posix.deleteCheck(path)
                    } else {
                        try Certificate.writeFile(JSONValue.object(new).jsonText(pretty: true) + "\n", after: path, permissions: 0o600)
                    }
                } catch let f as Problem { throw f } catch { throw Problem.notSaved("\(error)") }
            }
            api = new
            apply(now)
            return changed
        }
    }
}
