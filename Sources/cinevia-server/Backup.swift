#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CSQLite
import CineviaProtocol
import Logging

/// Backup of the data directory (server session 22, docs/operations.md 11): `backup` creates a complete snapshot under
/// `<after>/backup-<UTC time>/`, `restore` puts it back.
///
/// - Databases (`catalog.sqlite`, `access.sqlite`, `lookup.sqlite`) with `VACUUM INTO`: one read
///   transaction, so consistent, even while the server writes; without `-wal`/`-shm`.
/// - Tokens are stored in `access.sqlite` only as SHA-256 (never in plain text); devices and pairings likewise.
/// - `settings.json`, `configuration.json`, `sources.json` and `tls/` (certificate and key: without them the
///   fingerprint changes and every paired device would have to pair again) as a copy, plus `update/channel-trust.json`
///   (fingerprint of the update channel confirmed in the web client), if they exist.
/// - `export.json`: catalog export version 4 without tokens as an enclosure (readable, importable on any server).
/// - `snapshot.json`: time, version, schema and per file size and SHA-256; the folder is created as `.part`
///   and renamed only at the end, so an aborted run leaves no half snapshot.
/// Not included: `audit.jsonl` (log, grows), `images/` (cache, reloads), `web/`.
enum Backup {
    static let databases = ["catalog.sqlite", "access.sqlite", "lookup.sqlite"]
    /// `sources.json`: sources from `POST /sources` (setup in the browser); missing until server session 38, after a
    /// restore the folders chosen in the browser were gone.
    static let files = ["settings.json", "configuration.json", SourceManagement.filename]
    /// Trust in the update channel confirmed in the web client (ChannelTrust); missing until server session 54,
    /// after a restore the fingerprint had to be confirmed again (list 54 item 5).
    static let channelTrust = "update/channel-trust.json"
    /// Remark in the data directory: which snapshot was restored last (`backup_restored`).
    static let remarkFile = "restored.json"
    static let tlsFolder = "tls"
    static let prefix = "backup-"
    /// Snapshot name prefixes that are read: the current one and the one of servers before 2.0.
    static let prefixes = [prefix, LegacyV1.backupPrefix]
    static let statusFile = "snapshot.json"
    static let exportFile = "export.json"
    /// The daily backup keeps this many snapshots.
    static let retainStandard = 7

    struct Entry: Codable, Sendable, Equatable {
        var name: String
        var bytes: Int64
        var sha256: String
    }

    struct Status: Codable, Sendable, Equatable {
        var format = 1
        var time: String
        var version: String
        var schema: Int
        var title: Int?
        var files: [Entry]
        /// Counted on the copies before the snapshot was finished (server session 44); the dry run compares against it.
        var content: Content?
    }

    enum Problem: Error, CustomStringConvertible {
        case sqlite(String)
        case checksum(String)
        case no(String)
        case running(String)
        case new(Int)
        var description: String {
            switch self {
            case let .sqlite(m): "SQLite: \(m)"
            case let .checksum(n): "checksum of \(n) does not match; the backup is damaged"
            case let .no(m): m
            case let .running(d): "the server is running with \(d) (lock \(d)/\(lockFile)); stop it first"
            case let .new(s): "the backup comes from a newer version (schema \(s), this one knows \(Catalog.schemaVersion)); install that version first"
            }
        }
    }

    /// `backup-2026-11-10T033000Z`: sorted by time, without colons (Windows, Samba).
    static func name(_ now: Int64) -> String {
        prefix + String(TimeFormat.iso(now).filter { $0 != ":" })
    }

    /// Folders with backups under `after`, oldest first (without `.part`); snapshots of older servers
    /// (`LegacyV1.backupPrefix`) count as well and are sorted by their time, not by name.
    static func statuses(_ after: String) -> [String] {
        Posix.items(after).filter { n in prefixes.contains { n.hasPrefix($0) } && !n.hasSuffix(".part") && Posix.info(after + "/" + n)?.isDirectory == true }
            .sorted { (time($0) ?? 0, $0) < (time($1) ?? 0, $1) }
    }

    // MARK: Backup

    /// Creates a snapshot and returns its folder. `catalog`: open catalog of the running server
    /// (otherwise it is opened) for the export.
    @discardableResult
    /// `configuration`: path of configuration.json if it is not in the data directory (systemd: /etc/cinevia).
    static func save(data: String, after: String, configuration: String? = nil, catalog open: Catalog? = nil,
                        now: Int64 = Posix.now) throws -> (folder: String, snapshot: Status) {
        guard Posix.info(data + "/catalog.sqlite") != nil else { throw Problem.no("no catalog in \(data)") }
        // batched playback positions belong in the backup (the copy reads the file, not memory)
        try open?.progressSave()
        try folderCreate(after, permissions: 0o700)
        let target = after + "/" + name(now)
        let part = target + ".part"
        if Posix.info(target) != nil { throw Problem.no("\(target) already exists") }
        try deleteRecursive(part)
        try folderCreate(part, permissions: 0o700)
        do {
            for d in databases where Posix.info(data + "/" + d) != nil {
                try vacuumInto(data + "/" + d, part + "/" + d)
            }
            for d in files {
                let source = d == Configuration.filename ? configuration ?? data + "/" + d : data + "/" + d
                if Posix.info(source) != nil { try copy(source, part + "/" + d) }
            }
            if Posix.info(data + "/" + channelTrust)?.isDirectory == false, !Posix.isLink(data + "/" + channelTrust) {
                try folderCreate(part + "/update", permissions: 0o700)
                try copy(data + "/" + channelTrust, part + "/" + channelTrust)
            }
            if Posix.info(data + "/" + tlsFolder)?.isDirectory == true {
                try folderCreate(part + "/" + tlsFolder, permissions: 0o700)
                for d in Posix.items(data + "/" + tlsFolder).sorted() where Posix.info(data + "/" + tlsFolder + "/" + d)?.isDirectory == false {
                    try copy(data + "/" + tlsFolder + "/" + d, part + "/" + tlsFolder + "/" + d)
                }
            }
            // The export reads from the original (like `export`), never from the copy: otherwise the copy would not stay untouched
            let catalog = try open ?? Catalog(path: data + "/catalog.sqlite")
            let e = try catalog.export(now: now)
            try writeFile(Array(try e.text().utf8), part + "/" + exportFile)
            var items: [Entry] = []
            for n in content(part) { items.append(Entry(name: n, bytes: Int64(Posix.info(part + "/" + n)?.size ?? 0), sha256: try sum(part + "/" + n))) }
            let snapshot = Status(time: TimeFormat.iso(now), version: Product.version, schema: catalog.newerSchema ?? Catalog.schemaVersion, title: e.title.count, files: items,
                              content: try contentCount(part))
            try writeFile(Array(try WireProtocol.encoder.encode(snapshot)), part + "/" + statusFile)
            try Posix.renameItem(part, target)
            return (target, snapshot)
        } catch {
            try? deleteRecursive(part)
            throw error
        }
    }

    /// Deletes older snapshots beyond `keep`; returns the deleted names. `restorable` false (the trial restore of the
    /// newest one failed): the newest snapshot that can still be restored stays too, and without any nothing is deleted.
    @discardableResult
    static func cleanup(_ after: String, keep: Int, restorable: Bool = true) throws -> [String] {
        let all = statuses(after)
        guard all.count > keep else { return [] }
        var method = Array(all.prefix(all.count - keep))
        if !restorable {
            guard let good = all.dropLast().last(where: { dryRun(after + "/" + $0).0.result == BackupChecked.ok }) else { return [] }
            method.removeAll { $0 == good }
        }
        for n in method { try deleteRecursive(after + "/" + n) }
        return method
    }

    // MARK: Daily

    /// Time of a snapshot from its name (`backup-2026-11-10T033000Z`, also the prefix of older servers).
    static func time(_ name: String) -> Int64? {
        guard let p = prefixes.first(where: { name.hasPrefix($0) }) else { return nil }
        var t = String(name.dropFirst(p.count))
        guard t.count == 18 else { return nil }
        t.insert(":", at: t.index(t.startIndex, offsetBy: 13))
        t.insert(":", at: t.index(t.startIndex, offsetBy: 16))
        return TimeFormat.fromISO(t)
    }

    /// Up to this long after the configured time the server catches up on a missed backup (restart,
    /// power outage); after that it waits for the next day.
    static let catchUpSeconds: Int64 = 6 * 3600
    /// Up to this long after the time a backup counts as on time (the loop checks every 30 s).
    static let onTimeSeconds: Int64 = 120

    /// Is a daily backup due? `minute`: configured minute of the day (local time), `last`:
    /// time of the newest snapshot in the folder (survives restarts), `isSet`: when `backup_daily` was turned on
    /// or changed via the API since the start.
    ///
    /// On time (up to 2 minutes after the time) the server backs up if there is no snapshot since that time
    /// yet. Later it only catches up on what it really missed (server session 25, finding of the
    /// app session): the setting was already in effect at that time (not turned on only afterwards or set to a
    /// time already past), and the last backup is missing or older than 24 hours.
    /// Otherwise it waits until that time on the next day.
    static func due(minute m: Int?, now: Int64, last: Int64?, isSet: Int64? = nil) -> Bool {
        guard let m else { return false }
        let since = Int64((NightWindow.minute(now) - m + 1440) % 1440) * 60 + now % 60
        let appointment = now - since
        guard since < catchUpSeconds, (last ?? 0) < appointment else { return false }
        if since < onTimeSeconds { return true }
        if let isSet, isSet > appointment { return false }
        if let last, now - last < 86_400 { return false }
        return true
    }

    /// When the next daily backup starts (`next_backup`): `now` if it is due
    /// (the loop starts within 30 s), otherwise the time on the next day; nil = off.
    static func next(minute m: Int?, now: Int64, last: Int64?, isSet: Int64? = nil) -> Int64? {
        guard let m else { return nil }
        if due(minute: m, now: now, last: last, isSet: isSet) { return now }
        let since = Int64((NightWindow.minute(now) - m + 1440) % 1440) * 60 + now % 60
        return now - since + 86_400
    }

    /// Time of the newest snapshot in the folder.
    static func last(_ folder: String) -> Int64? {
        statuses(folder).last.flatMap(time)
    }

    /// If a backup folder outside the data directory is missing, the daily backup does not create it
    /// (server session 38): install-server.sh creates it on the disk (`/srv/cinevia/<name>/.cinevia-backup`);
    /// if it is missing, usually the disk is not mounted, and a new folder would end up on the SD card under the empty
    /// mount point. The default `<data>/backups` is still created automatically.
    /// Checks and creates the folder from `PATCH /settings` (`backup_folder`, server session 59); nil = suitable.
    /// Allowed: the folder from configuration.json, everything in the data directory and folders on drives under
    /// /srv, /mnt, /media, /run/media (macOS /Volumes), also after resolving links. The parent folder must
    /// exist (otherwise the new folder would end up under an empty mount point on the SD card); only the
    /// last part is created (0700). A probe file shows whether the service may write there (ProtectSystem, file permissions).
    static func folderSuitable(_ path: String, data: String, configured: String) -> Message? {
        let p = Posix.absolute(path), d = Posix.absolute(data), k = Posix.absolute(configured)
        let values: [String: JSONValue] = ["path": .text(p)]
        let dataPlaces = [d, Posix.realPath(d) ?? d]
        func allowed(_ x: String) -> Bool {
            x == k || dataPlaces.contains { x == $0 || x.hasPrefix($0 + "/") }
                || DriveSearch.allowedUnderSystem.contains { x.hasPrefix($0) && x.count > $0.count }
        }
        guard allowed(p) else { return Message("backup_folder_location", values) }
        let parent = Posix.parentFolder(p)
        guard Posix.info(parent)?.isDirectory == true, let realParent = Posix.realPath(parent) else {
            return Message("backup_folder_missing", ["path": .text(parent)])
        }
        // Links: the real location must be allowed as well (otherwise /mnt/x -> /etc would escape the bounds)
        let real = realParent == "/" ? "/" + Posix.filename(p) : realParent + "/" + Posix.filename(p)
        guard real == p || real == Posix.realPath(k) || allowed(real) else { return Message("backup_folder_location", ["path": .text(real)]) }
        if let i = Posix.info(p, episodeLinks: false) {
            guard i.isDirectory else { return Message("no_folder", values) }
        } else {
            do { try Posix.folderCreate(p, permissions: 0o700) } catch let PosixError.file(_, e) {
                return writeError(p, e)
            } catch { return Message("backup_folder_write", ["path": .text(p), "reason": .text("\(error)")]) }
        }
        if let e = Posix.writeProbe(p) { return writeError(p, e) }
        return nil
    }

    private static func writeError(_ p: String, _ e: Int32) -> Message {
        e == EROFS ? Message("backup_folder_read_only", ["path": .text(p)])
            : Message("backup_folder_write", ["path": .text(p), "reason": .text(String(cString: strerror(e)))])
    }

    static func folderMissing(_ folder: String, data: String) -> Bool {
        guard Posix.info(folder)?.isDirectory != true else { return false }
        let d = Posix.absolute(data), o = Posix.absolute(folder)
        return !(o == d || o.hasPrefix(d + "/"))
    }

    /// Checks every minute whether the daily backup is due, then backs up and cleans up.
    /// If a stream is running, the due backup waits (the stream has priority, server session 36), at most this long.
    static let deferralSeconds: Int64 = 3 * 3600

    /// Postpone the due backup now? Only as long as a stream is running or the machine's load is high
    /// (`LoadPressure`, server session 43) and it has not yet waited `deferralSeconds`.
    static func postpone(streamRunning: Bool, lastHigh: Bool = false, waitingSince: Int64?, now: Int64) -> Bool {
        guard streamRunning || lastHigh else { return false }
        return now - (waitingSince ?? now) < deferralSeconds
    }

    /// Reason for the deferral, for the log: for a stream, the request that last counted as a stream.
    static func deferralReason(stream: Bool, who: String?) -> String {
        guard stream else { return "the load is high" }
        return "a stream is running" + (who.map { ": \($0)" } ?? "")
    }

    /// What one daily run did.
    struct Round: Sendable {
        var target: String
        var snapshot: Status
        var checked: BackupChecked
        var content: Content?
        var removed: [String]
    }

    /// One daily run: back up, do a trial restore of the new snapshot (a backup is only as good as its restore, server
    /// session 44), and only then clean up. `probe`: the trial restore (tests let it fail).
    static func dailyRound(data: String, folder: String, configuration: String? = nil, keep: Int, settings: SettingsStore, catalog: Catalog,
                           now: Int64, probe: (String) -> (BackupChecked, Content?) = { dryRun($0) }) throws -> Round {
        let (target, snapshot) = try save(data: data, after: folder, configuration: configuration, catalog: catalog, now: now)
        settings.lastBackup.withLockedValue { $0 = snapshot.time + " " + Posix.filename(target) }
        let (checked, content) = probe(target)
        settings.backupChecked.withLockedValue { $0 = checked }
        let removed = try cleanup(folder, keep: keep, restorable: checked.result == BackupChecked.ok)
        return Round(target: target, snapshot: snapshot, checked: checked, content: content, removed: removed)
    }

    static func dailyStart(data: String, folder: String, configuration: String?, keep: Int, settings: SettingsStore, catalog: Catalog,
                                audit: Audit?, logger: Logger, space: SpaceWatch? = nil, streamRunning: (@Sendable () -> Bool)? = nil,
                                lastHigh: (@Sendable () -> Bool)? = nil, backdrop: Background? = nil,
                                streamWho: (@Sendable () -> String?)? = nil) {
        settings.backupFolder.withLockedValue { $0 = folder }
        let standardFolder = folder
        // `backup_last` right after the start, not only after the next backup
        if let newest = statuses(settings.backupTarget.folder ?? folder).last, let t = time(newest) {
            settings.lastBackup.withLockedValue { $0 = TimeFormat.iso(t) + " " + newest }
        }
        Task.detached {
            var waitingSince: Int64?
            var waitingOn: String?
            while true {
                try? await Task.sleep(for: .seconds(30))
                let now = Posix.now
                let isSet = settings.backupSet.withLockedValue { $0 }
                // Folder and snapshots to keep can change via PATCH /settings (server session 59)
                let target = settings.backupTarget
                let folder = target.folder ?? standardFolder, keep = target.keep
                space?.redirect(.backupSpaceLow, after: folder)
                guard due(minute: settings.backupMinute, now: now, last: last(folder), isSet: isSet) else { continue }
                // Wait during a stream (VACUUM INTO reads the whole catalog and writes it anew),
                // likewise under high machine load, also from other programs (server session 43)
                let stream = streamRunning?() ?? false, last = lastHigh?() ?? false
                if postpone(streamRunning: stream, lastHigh: last, waitingSince: waitingSince, now: now) {
                    let reason = deferralReason(stream: stream, who: streamWho?())
                    if waitingSince == nil { logger.info("Backup waiting: \(reason) (at most \(deferralSeconds / 3600) h)") }
                    waitingSince = waitingSince ?? now
                    waitingOn = reason
                    continue
                }
                if let w = waitingSince { logger.info("Backup after \((now - w) / 60) min deferral (last: \(waitingOn ?? "stream or load"))") }
                waitingSince = nil
                waitingOn = nil
                // Folder on a disk that is currently missing: do not create it under the empty mount point on the SD card
                if folderMissing(folder, data: data) {
                    logger.error("Backup to \(folder) skipped: folder missing (disk not mounted?)")
                    audit?.writeFile("backup", from: "server", "skipped: folder \(folder) missing")
                    try? await Task.sleep(for: .seconds(catchUpSeconds))
                    continue
                }
                // Disk full: do not back up halfway, skip it and say so (self-protection)
                if let space, space.isTight(.backupSpaceLow) || space.isTight(.spaceLow) {
                    logger.error("Backup to \(folder) skipped: space low (GET /health)")
                    audit?.writeFile("backup", from: "server", "skipped: space low")
                    try? await Task.sleep(for: .seconds(catchUpSeconds))
                    continue
                }
                let beginning = RequestLimit.clock()
                do {
                    // on a low-priority thread (Background.swift), not on one of Swift concurrency's
                    @Sendable func work() throws -> Round {
                        try dailyRound(data: data, folder: folder, configuration: configuration, keep: keep, settings: settings, catalog: catalog, now: now)
                    }
                    let round = if let backdrop { try await backdrop.run(work) } else { try work() }
                    let target = round.target, snapshot = round.snapshot, method = round.removed, g = round.checked, content = round.content
                    let bytes = snapshot.files.reduce(Int64(0)) { $0 + $1.bytes }
                    let text = "Backup \(target): \(snapshot.files.count) files, \(bytes / 1024) KiB, \(snapshot.title ?? 0) titles, \(Int(RequestLimit.clock() - beginning)) s"
                        + (method.isEmpty ? "" : "; removed: \(method.joined(separator: ", "))")
                    logger.info("\(text)")
                    audit?.writeFile("backup", from: "server", text)
                    do { try checkedWrite(g, data: data) } catch { logger.warning("check finding not saved: \(error)") }
                    if g.result == BackupChecked.ok {
                        logger.info("Backup checked: \(g.finding ?? "ok")\(content.map { " (\($0.text))" } ?? "")")
                        audit?.writeFile("backup_checked", from: "server", "ok, snapshot \(g.snapshot)")
                    } else {
                        logger.error("Backup \(target) not restorable: \(g.finding ?? "?") (GET /health: backup_not_restorable)")
                        audit?.writeFile("backup_checked", from: "server", "error, snapshot \(g.snapshot): \(g.finding ?? "?")")
                    }
                } catch {
                    logger.error("Backup to \(folder): \(error)")
                    audit?.writeFile("backup", from: "server", "failed: \(error)")
                    // do not retry every half minute: wait for the next slot
                    try? await Task.sleep(for: .seconds(catchUpSeconds))
                }
            }
        }
    }

    // MARK: Check and restore

    /// Reads `snapshot.json` and checks every file against size and SHA-256.
    static func check(_ folder: String) throws -> Status {
        guard let b = Posix.readFile(LegacyV1.readPath(folder + "/" + statusFile), atMost: 1 << 20) else { throw Problem.no("\(folder): no \(statusFile), not a backup") }
        let snapshot = try WireProtocol.decoder.decode(Status.self, from: LegacyV1.storedData(Data(b)))
        guard snapshot.format == 1 else { throw Problem.no("\(folder): format \(snapshot.format) unknown") }
        for e in snapshot.files {
            guard allowed(LegacyV1.backupFiles[e.name] ?? e.name) else { throw Problem.no("\(folder): name \(e.name) not allowed") }
            // No link in the backup: otherwise `restore` would copy a file from outside into the data directory
            guard !Posix.isLink(folder + "/" + e.name),
                  !(e.name.contains("/") && Posix.isLink(folder + "/" + String(e.name.prefix { $0 != "/" }))) else {
                throw Problem.no("\(folder): \(e.name) is a link")
            }
            guard Posix.info(folder + "/" + e.name).map({ Int64($0.size) }) == e.bytes, try sum(folder + "/" + e.name) == e.sha256 else { throw Problem.checksum(e.name) }
        }
        guard snapshot.files.contains(where: { (LegacyV1.backupFiles[$0.name] ?? $0.name) == "catalog.sqlite" }) else { throw Problem.no("\(folder): without catalog.sqlite") }
        return snapshot
    }

    /// Only what `backup` writes: the databases, the files, the export, the channel trust and files directly in `tls/`
    /// (server session 24: before, a name without `..` was enough, and a foreign backup could create arbitrary files
    /// in the data directory, such as under `web/`).
    static func allowed(_ name: String) -> Bool {
        if databases.contains(name) || files.contains(name) || name == exportFile || name == channelTrust { return true }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == tlsFolder && !parts[1].isEmpty && parts[1] != "." && parts[1] != ".."
    }

    struct Restoration: Sendable {
        var snapshot: Status
        /// Where the previous state was moved (nil with `probe` or an empty data directory).
        var aside: String?
        var files: [String]
    }

    /// Checks the backup, moves the existing files to `<data>/before-restore-<time>/`
    /// (nothing is deleted) and copies the backed-up ones into place. Not while the server
    /// is running with this data directory (lock). `withoutConfiguration`: `configuration.json` stays
    /// (different machine, different paths).
    static func restore(from folder: String, data: String, withoutConfiguration: Bool = false, probe: Bool = false,
                                 now: Int64 = Posix.now) throws -> Restoration {
        let snapshot = try check(folder)
        // The server upgrades older snapshots at startup; it could not cope with a newer one
        guard snapshot.schema <= Catalog.schemaVersion else { throw Problem.new(snapshot.schema) }
        // A backup of a server before 2.0.0 has the old file names; they are restored under the current ones.
        let sources = Dictionary(snapshot.files.map { (LegacyV1.backupFiles[$0.name] ?? $0.name, $0.name) }, uniquingKeysWith: { a, _ in a })
        let names = snapshot.files.map { LegacyV1.backupFiles[$0.name] ?? $0.name }
            .filter { $0 != exportFile && !(withoutConfiguration && $0 == "configuration.json") }
        guard !probe else { return Restoration(snapshot: snapshot, aside: nil, files: names) }
        // New SD card: the data directory and its parents may not exist yet (as on first start)
        try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let lock = lock(data) else { throw Problem.running(data) }
        defer { close(lock) }
        // What gets replaced: the backup's files including the databases' -wal/-shm
        var old: [String] = []
        for n in names {
            for z in databases.contains(n) ? [n, n + "-wal", n + "-shm"] : [n] where Posix.info(data + "/" + z) != nil { old.append(z) }
        }
        var aside: String?
        if !old.isEmpty {
            let b = data + "/before-restore-" + String(TimeFormat.iso(now).filter { $0 != ":" })
            try folderCreate(b, permissions: 0o700)
            for z in old {
                if z.contains("/") { try folderCreate(b + "/" + z.split(separator: "/").dropLast().joined(separator: "/"), permissions: 0o700) }
                try Posix.renameItem(data + "/" + z, b + "/" + z)
            }
            aside = b
        }
        for n in names {
            if n.contains("/") { try folderCreate(data + "/" + n.split(separator: "/").dropLast().joined(separator: "/"), permissions: 0o700) }
            try copy(folder + "/" + (sources[n] ?? n), data + "/" + n)
        }
        let remark = BackupRestored(snapshot: snapshot.time, at: TimeFormat.iso(now), version: snapshot.version)
        try writeFile(Array(try WireProtocol.encoder.encode(remark)), data + "/" + remarkFile)
        return Restoration(snapshot: snapshot, aside: aside, files: names)
    }

    /// Remark of the last restore, if there was one.
    static func remark(data: String) -> BackupRestored? {
        Posix.readFile(LegacyV1.readPath(data + "/" + remarkFile), atMost: 1 << 16).flatMap { try? WireProtocol.decoder.decode(BackupRestored.self, from: LegacyV1.storedData(Data($0))) }
    }

    // MARK: Data directory lock

    static let lockFile = "server.lock"

    /// Exclusive lock on `<data>/server.lock` (flock); nil if another process holds it.
    /// The server holds it as long as it runs; `restore` checks it. Also nil while a server before 2.0 runs there: it
    /// holds a lock file with another name (`LegacyV1.oldServerRuns`).
    static func lock(_ data: String) -> CInt? {
        guard !LegacyV1.oldServerRuns(data) else { return nil }
        let fd = open(data + "/" + lockFile, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return fd
    }

    // MARK: Helpers

    static func vacuumInto(_ source: String, _ target: String) throws {
        var h: OpaquePointer?
        guard sqlite3_open_v2(source, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let h else {
            let m = h.map { String(cString: sqlite3_errmsg($0)) } ?? "open"
            if let h { sqlite3_close(h) }
            throw Problem.sqlite("\(source): \(m)")
        }
        defer { sqlite3_close(h) }
        sqlite3_busy_timeout(h, 10_000)
        let sql = "VACUUM INTO '" + target.split(separator: "'", omittingEmptySubsequences: false).joined(separator: "''") + "'"
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(h, sql, nil, nil, &message) == SQLITE_OK else {
            let m = message.map { String(cString: $0) } ?? "?"
            sqlite3_free(message)
            throw Problem.sqlite("\(source) -> \(target): \(m)")
        }
        chmod(target, 0o600)
    }

    /// Relative names of all files in `folder` (one level of subfolders, like `tls/`), sorted.
    static func content(_ folder: String) -> [String] {
        var r: [String] = []
        for n in Posix.items(folder).sorted() where n != statusFile {
            if Posix.info(folder + "/" + n)?.isDirectory == true {
                for m in Posix.items(folder + "/" + n).sorted() where Posix.info(folder + "/" + n + "/" + m)?.isDirectory == false { r.append(n + "/" + m) }
            } else { r.append(n) }
        }
        return r
    }

    static func sum(_ path: String) throws -> String {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw PosixError.file(path, errno) }
        defer { close(fd) }
        var s = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, 1 << 20) }
            if n < 0 { throw PosixError.file(path, errno) }
            if n == 0 { break }
            buffer.withUnsafeBufferPointer { s.update(UnsafeBufferPointer(rebasing: $0[0..<n])) }
        }
        return s.finalize().map { let h = String($0, radix: 16); return h.count == 1 ? "0" + h : h }.joined()
    }

    /// Copy with permissions 0600 (keys, settings), content in chunks.
    static func copy(_ from: String, _ after: String) throws {
        let one = open(from, O_RDONLY | O_CLOEXEC)
        guard one >= 0 else { throw PosixError.file(from, errno) }
        defer { close(one) }
        let off = open(after, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard off >= 0 else { throw PosixError.file(after, errno) }
        defer { close(off) }
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(one, $0.baseAddress, 1 << 20) }
            if n < 0 { throw PosixError.file(from, errno) }
            if n == 0 { break }
            var fromPoint = 0
            while fromPoint < n {
                let w = buffer.withUnsafeBytes { write(off, $0.baseAddress! + fromPoint, n - fromPoint) }
                if w < 0 { if errno == EINTR { continue }; throw PosixError.file(after, errno) }
                fromPoint += w
            }
        }
        guard fsync(off) == 0 else { throw PosixError.file(after, errno) }
    }

    static func writeFile(_ b: [UInt8], _ path: String) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PosixError.file(path, errno) }
        defer { close(fd) }
        guard b.withUnsafeBytes({ write(fd, $0.baseAddress, b.count) }) == b.count else { throw PosixError.file(path, errno) }
    }

    static func folderCreate(_ path: String, permissions: mode_t) throws {
        if Posix.info(path)?.isDirectory == true { return }
        guard mkdir(path, permissions) == 0 || errno == EEXIST else { throw PosixError.file(path, errno) }
    }

    static func deleteRecursive(_ path: String) throws {
        guard let i = Posix.info(path, episodeLinks: false) else { return }
        if i.isDirectory {
            for n in Posix.items(path) { try deleteRecursive(path + "/" + n) }
            guard rmdir(path) == 0 else { throw PosixError.file(path, errno) }
        } else {
            try Posix.deleteCheck(path)
        }
    }
}
