import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// `backup` / `restore` and the daily backup (server session 22, docs/operations.md).
@Suite("Backup of the data directory", .serialized, .timeLimit(.minutes(3)))
struct BackupTests {
    private func content(_ p: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: p)) }

    /// Back up, delete and change catalog and settings, restore: everything as before; the
    /// secret of a token is in no file of the backup; the previous state is set aside.
    @Test func saveDeleteRestore() async throws {
        try await withTempDirectory { v in
            let data = v + "/data", after = v + "/backups"
            try FileManager.default.createDirectory(atPath: data + "/tls", withIntermediateDirectories: true)
            let k = try Catalog(path: data + "/catalog.sqlite")
            _ = try k.profileCreate(ProfileCreation(name: "Kids"), now: 1_700_000_000)
            let profileBefore = try k.profiles().map(\.name)
            let access = try AccessGrant(path: data + "/access.sqlite")
            let (_, secret) = try access.create(name: "Phone", permissions: [.read], now: 1_700_000_000)
            try Data(#"{"backup_daily": "03:30"}"#.utf8).write(to: URL(fileURLWithPath: data + "/settings.json"))
            try Data(#"{"port": 8443}"#.utf8).write(to: URL(fileURLWithPath: data + "/configuration.json"))
            try Data("-----BEGIN PRIVATE KEY-----\nabc\n".utf8).write(to: URL(fileURLWithPath: data + "/tls/key.pem"))
            try Data("{}\n".utf8).write(to: URL(fileURLWithPath: data + "/audit.jsonl"))

            // Back up while catalog and access are open (as next to the running server)
            let (folder, snapshot) = try Backup.save(data: data, after: after, catalog: k, now: 1_762_745_400)
            #expect(folder == after + "/backup-2025-11-10T033000Z")
            #expect(snapshot.files.map(\.name) == ["access.sqlite", "catalog.sqlite", "configuration.json", "export.json",
                                                  "settings.json", "tls/key.pem"])
            #expect(Backup.time("backup-2025-11-10T033000Z") == 1_762_745_400)
            #expect(Backup.statuses(after) == ["backup-2025-11-10T033000Z"])
            // export version 4 as an enclosure, without tokens
            let export = try CatalogExport.off(String(decoding: try content(folder + "/export.json"), as: UTF8.self))
            #expect(export.version == CatalogExport.currentVersion && export.version == 4 && export.access == nil)
            // no secret in plain text, anywhere
            for e in snapshot.files {
                let d = try content(folder + "/" + e.name)
                #expect(d.range(of: Data(secret.utf8)) == nil, "\(e.name) contains the token")
                let permissions = try FileManager.default.attributesOfItem(atPath: folder + "/" + e.name)[.posixPermissions] as? Int
                #expect(permissions == 0o600, "\(e.name)")
            }
            #expect(!FileManager.default.fileExists(atPath: folder + "/audit.jsonl"))
            #expect(try Backup.check(folder) == snapshot)

            // if a server is running (lock), restore refuses
            let lock = try #require(Backup.lock(data))
            #expect(throws: Backup.Problem.self) { try Backup.restore(from: folder, data: data) }
            close(lock)

            // delete and change
            try FileManager.default.removeItem(atPath: data + "/catalog.sqlite")
            for z in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: data + "/catalog.sqlite" + z) }
            try Data(#"{"backup_daily": null}"#.utf8).write(to: URL(fileURLWithPath: data + "/settings.json"))
            try Data(#"{"port": 9000}"#.utf8).write(to: URL(fileURLWithPath: data + "/configuration.json"))

            let probe = try Backup.restore(from: folder, data: data, probe: true)
            #expect(probe.aside == nil && !probe.files.contains("export.json"))
            #expect(!FileManager.default.fileExists(atPath: data + "/catalog.sqlite"))

            let w = try Backup.restore(from: folder, data: data, withoutConfiguration: true, now: 1_762_800_000)
            let aside = try #require(w.aside)
            #expect(try content(aside + "/settings.json") == Data(#"{"backup_daily": null}"#.utf8))
            #expect(try content(data + "/settings.json") == Data(#"{"backup_daily": "03:30"}"#.utf8))
            // without configuration: it stays as it was
            #expect(try content(data + "/configuration.json") == Data(#"{"port": 9000}"#.utf8))
            #expect(try Catalog(path: data + "/catalog.sqlite").profiles().map(\.name) == profileBefore)
            let z2 = try AccessGrant(path: data + "/access.sqlite")
            #expect(try z2.tokens().map(\.name) == ["Phone"])
            #expect(try z2.check(secret, now: 1_762_800_000)?.name == "Phone")
            #expect(FileManager.default.fileExists(atPath: data + "/tls/key.pem"))

            // damaged: checksum does not match, nothing is restored
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: folder + "/catalog.sqlite"))
            try h.seek(toOffset: 200); try h.write(contentsOf: Data([0x55])); try h.close()
            #expect(throws: Backup.Problem.self) { try Backup.check(folder) }
        }
    }

    /// Pi broken (server session 38): the whole data directory is gone, the backup was on the disk. The sources
    /// chosen in the browser come back too (`sources.json`, was missing before); the remark names the snapshot;
    /// a snapshot from a newer version is rejected without creating anything.
    @Test func dataDirectoryLostSourcesAndRemark() async throws {
        try await withTempDirectory { v in
            let data = v + "/card/cinevia", disk = v + "/disk/.cinevia-backup"
            try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
            // without the folder on the disk (not mounted): the daily backup does not create it
            #expect(Backup.folderMissing(disk, data: data))
            #expect(!Backup.folderMissing(data + "/backups", data: data))   // the default is created automatically
            try FileManager.default.createDirectory(atPath: disk, withIntermediateDirectories: true)   // as the install script does
            #expect(!Backup.folderMissing(disk, data: data))
            _ = try Catalog(path: data + "/catalog.sqlite")
            let access = try AccessGrant(path: data + "/access.sqlite")
            let (_, secret) = try access.create(name: "TV", permissions: [.read, .play], now: 1_700_000_000)
            try SourceManagement.writeFile(data + "/" + SourceManagement.filename, [v + "/disk/Movies"])
            let (folder, snapshot) = try Backup.save(data: data, after: disk, now: 1_762_745_400)
            #expect(snapshot.files.map(\.name).contains("sources.json"))
            #expect(Backup.allowed("sources.json") && !Backup.allowed(Backup.remarkFile))

            // card gone: new, empty data directory; restore from the folder with the snapshots
            try FileManager.default.removeItem(atPath: v + "/card")
            let w = try Backup.restore(from: folder, data: data, withoutConfiguration: true, now: 1_762_800_000)
            #expect(w.aside == nil)   // nothing to move aside
            #expect(SourceManagement.readFile(data + "/sources.json") == [v + "/disk/Movies"])
            #expect(try AccessGrant(path: data + "/access.sqlite").check(secret, now: 1_762_800_000)?.name == "TV")
            let remark = try #require(Backup.remark(data: data))
            #expect(remark == BackupRestored(snapshot: snapshot.time, at: TimeFormat.iso(1_762_800_000), version: Product.version))
            // and this is how it appears in GET /settings
            let k = try Catalog(path: data + "/catalog.sqlite")
            let e = SettingsStore(configuration: Configuration(), fromFile: [], path: data + "/settings.json", catalog: k)
            e.backupRestored.withLockedValue { $0 = Backup.remark(data: data) }
            let json = String(decoding: try WireProtocol.encoder.encode(e.readFile()), as: UTF8.self)
            #expect(json.contains(#""backup_restored""#) && json.contains(#""snapshot":"\#(snapshot.time)""#))

            // snapshot from a newer version: rejected, the data directory stays untouched
            var new = snapshot
            new.schema = Catalog.schemaVersion + 1
            try Data(try WireProtocol.encoder.encode(new)).write(to: URL(fileURLWithPath: folder + "/snapshot.json"))
            let empty = v + "/card2"
            #expect(throws: Backup.Problem.self) { try Backup.restore(from: folder, data: empty) }
            #expect(!FileManager.default.fileExists(atPath: empty))
        }
    }

    /// The channel trust confirmed in the web client is included (list 54 item 5); nothing else from `update/`
    /// (downloads, state files), not even via a link to the folder.
    @Test func channelTrustBackedUpAndRestored() async throws {
        #expect(Backup.allowed("update/channel-trust.json"))
        for n in ["update/snapshot.json", "update/", "update/a/channel-trust.json"] { #expect(!Backup.allowed(n), "\(n)") }
        try await withTempDirectory { v in
            let data = v + "/data", after = v + "/backups"
            try FileManager.default.createDirectory(atPath: data + "/update", withIntermediateDirectories: true)
            _ = try Catalog(path: data + "/catalog.sqlite")
            let trust = Data(#"{"channel":"https://gitlab.lan:43001","fingerprint":"XHtKbrTo0vCnsd/4sCh8BBrKFW0pKMVDyndLvLlaYvA="}"#.utf8)
            try trust.write(to: URL(fileURLWithPath: data + "/update/channel-trust.json"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: data + "/update/cinevia-server.new"))
            let (folder, snapshot) = try Backup.save(data: data, after: after, now: 1_762_745_400)
            #expect(snapshot.files.map(\.name).filter { $0.hasPrefix("update/") } == ["update/channel-trust.json"])
            try FileManager.default.removeItem(atPath: data)
            let w = try Backup.restore(from: folder, data: data, now: 1_762_800_000)
            #expect(w.files.contains("update/channel-trust.json"))
            #expect(try content(data + "/update/channel-trust.json") == trust)
            // the folder as a link to an identical file outside: rejected
            try FileManager.default.createDirectory(atPath: v + "/elsewhere", withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: folder + "/update/channel-trust.json", toPath: v + "/elsewhere/channel-trust.json")
            try FileManager.default.removeItem(atPath: folder + "/update")
            try FileManager.default.createSymbolicLink(atPath: folder + "/update", withDestinationPath: v + "/elsewhere")
            #expect(throws: Backup.Problem.self) { try Backup.check(folder) }
        }
    }

    /// A foreign backup creates nothing outside the backed-up names and fetches no file via a link.
    @Test func foreignBackupRefused() async throws {
        #expect(Backup.allowed("catalog.sqlite") && Backup.allowed("tls/key.pem") && Backup.allowed("export.json"))
        for n in ["web/index.html", "server.lock", "tls/a/b", "tls/..", "tls/", "../catalog.sqlite", "/etc/passwd", "audit.jsonl"] {
            #expect(!Backup.allowed(n), "\(n)")
        }
        try await withTempDirectory { v in
            let data = v + "/data", after = v + "/backups", outside = v + "/secret.pem"
            try FileManager.default.createDirectory(atPath: data + "/tls", withIntermediateDirectories: true)
            _ = try Catalog(path: data + "/catalog.sqlite")
            try Data("secret\n".utf8).write(to: URL(fileURLWithPath: data + "/tls/key.pem"))
            let (folder, _) = try Backup.save(data: data, after: after, now: 1_762_745_400)
            #expect(throws: Never.self) { try Backup.check(folder) }
            // replace the file with a link to an identical file outside: size and checksum match, still no
            try Data("secret\n".utf8).write(to: URL(fileURLWithPath: outside))
            try FileManager.default.removeItem(atPath: folder + "/tls/key.pem")
            try FileManager.default.createSymbolicLink(atPath: folder + "/tls/key.pem", withDestinationPath: outside)
            #expect(throws: Backup.Problem.self) { try Backup.check(folder) }
            // likewise the tls folder as a link
            try FileManager.default.removeItem(atPath: folder + "/tls")
            try FileManager.default.createDirectory(atPath: v + "/elsewhere", withIntermediateDirectories: true)
            try Data("secret\n".utf8).write(to: URL(fileURLWithPath: v + "/elsewhere/key.pem"))
            try FileManager.default.createSymbolicLink(atPath: folder + "/tls", withDestinationPath: v + "/elsewhere")
            #expect(throws: Backup.Problem.self) { try Backup.check(folder) }
        }
    }

    @Test func cleanUpKeepsSeven() async throws {
        try await withTempDirectory { v in
            let data = v + "/data", after = v + "/s"
            try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
            let k = try Catalog(path: data + "/catalog.sqlite")
            for day in 0..<9 { try Backup.save(data: data, after: after, catalog: k, now: 1_762_745_400 + Int64(day) * 86400) }
            // an aborted run does not count
            try FileManager.default.createDirectory(atPath: after + "/backup-2030-01-01T000000Z.part", withIntermediateDirectories: true)
            #expect(Backup.statuses(after).count == 9)
            let method = try Backup.cleanup(after, keep: Backup.retainStandard)
            #expect(method == ["backup-2025-11-10T033000Z", "backup-2025-11-11T033000Z"])
            #expect(Backup.statuses(after).first == "backup-2025-11-12T033000Z" && Backup.statuses(after).count == 7)
            // same second: no overwriting
            #expect(throws: (any Error).self) { try Backup.save(data: data, after: after, catalog: k, now: 1_762_745_400 + 8 * 86400) }
        }
    }

    /// Due from the configured minute, once per day, caught up until 6 hours later (if missed).
    @Test func due() {
        let now = Posix.now
        let m = NightWindow.minute(now)
        #expect(!Backup.due(minute: nil, now: now, last: nil))
        #expect(Backup.due(minute: m, now: now, last: nil))
        #expect(Backup.due(minute: m, now: now, last: now - 86400))
        #expect(!Backup.due(minute: m, now: now, last: now - now % 60))
        // set to 2 hours ago, none yet today: catch up; 7 hours ago: tomorrow
        #expect(Backup.due(minute: (m - 120 + 1440) % 1440, now: now, last: now - 86400))
        #expect(!Backup.due(minute: (m - 420 + 1440) % 1440, now: now, last: now - 86400))
        // in one minute: not yet
        #expect(!Backup.due(minute: (m + 1) % 1440, now: now, last: now - 3600))
        #expect(ServerSettings.timeMinute("03:30") == 210 && ServerSettings.timeMinute("24:00") == nil
                && ServerSettings.timeMinute("3:30") == nil && ServerSettings.timeMinute("23:59") == 1439)
    }

    /// Finding of the app session (server session 25): `backup_daily` set to 03:30 at 06:56 backed up immediately.
    /// Only what was really missed is caught up: the setting was already in effect at that time, the last backup is missing
    /// or older than 24 hours. On time (up to 2 minutes after) as before.
    @Test func catchUpOnlyIfMissed() {
        let now = Posix.now
        let m = NightWindow.minute(now)
        let before206 = (m - 206 + 1440) % 1440      // "03:30" when now is "06:56"
        let appointment = now - 206 * 60 - now % 60
        // just switched on, no backup yet: wait until tomorrow
        #expect(!Backup.due(minute: before206, now: now, last: nil, isSet: now - 5))
        #expect(Backup.next(minute: before206, now: now, last: nil, isSet: now - 5) == appointment + 86_400)
        // already set like this yesterday (set before the time), server was off at 03:30: catch up
        #expect(Backup.due(minute: before206, now: now, last: appointment - 86_400 + 20, isSet: appointment - 3600))
        #expect(Backup.next(minute: before206, now: now, last: nil, isSet: appointment - 3600) == now)
        // after a restart (set time unknown): only if the last one is older than 24 hours or missing
        #expect(Backup.due(minute: before206, now: now, last: nil))
        #expect(Backup.due(minute: before206, now: now, last: now - 86_400))
        #expect(!Backup.due(minute: before206, now: now, last: now - 20 * 3600))
        // on time, "set" does not count (set one minute before, the loop comes 40 s after the time)
        let p = now - 40
        #expect(Backup.due(minute: NightWindow.minute(p - p % 60), now: p - p % 60 + 40, last: nil, isSet: p - p % 60 - 60))
        // already backed up today: tomorrow
        #expect(Backup.next(minute: before206, now: now, last: appointment + 10) == appointment + 86_400)
        #expect(Backup.next(minute: nil, now: now, last: nil) == nil)
    }

    /// `next_backup` in `GET`/`PATCH /settings` as soon as the daily backup runs.
    @Test func nextBackupInSettings() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/catalog.sqlite")
            let a = SettingsStore(configuration: Configuration(), fromFile: [], path: nil, catalog: k)
            let now = Posix.now
            let m = (NightWindow.minute(now) - 206 + 1440) % 1440
            let time = (m / 60 < 10 ? "0" : "") + "\(m / 60):" + (m % 60 < 10 ? "0" : "") + "\(m % 60)"
            try a.applyChange(SettingsChange(backupDaily: .set(time)), time: now)
            #expect(a.readFile(now: now).nextBackup == nil, "no value without a running backup")
            try FileManager.default.createDirectory(atPath: v + "/backups", withIntermediateDirectories: true)
            a.backupFolder.withLockedValue { $0 = v + "/backups" }
            let appointment = now - 206 * 60 - now % 60
            let e = a.readFile(now: now)
            #expect(e.nextBackup == TimeFormat.iso(appointment + 86_400), "\(e.nextBackup ?? "-")")
            let json = String(decoding: try WireProtocol.encoder.encode(e), as: UTF8.self)
            #expect(json.contains("\"next_backup\""))
            try a.applyChange(SettingsChange(backupDaily: .delete), time: now)
            #expect(a.readFile(now: now).nextBackup == nil)
        }
    }

    @Test func settingSet() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/catalog.sqlite")
            let a = SettingsStore(configuration: Configuration(), fromFile: [], path: v + "/settings.json", catalog: k)
            #expect(a.readFile().backupDaily == nil && a.backupMinute == nil && a.readFile().origin["backup_daily"] == "standard")
            #expect(try a.applyChange(SettingsChange(backupDaily: .set("03:30"))) == ["backup_daily"])
            #expect(a.backupMinute == 210 && a.readFile().origin["backup_daily"] == "api")
            #expect(throws: SettingsStore.Problem.self) { try a.applyChange(SettingsChange(backupDaily: .set("25:00"))) }
            // survives a restart
            let b = SettingsStore(configuration: Configuration(), fromFile: [], path: v + "/settings.json", catalog: k)
            #expect(b.readFile().backupDaily == "03:30")
            try b.applyChange(SettingsChange(backupDaily: .delete))
            #expect(b.backupMinute == nil)
        }
    }

    /// The trial restore fails for days (card defect): the last snapshot that can be restored stays.
    @Test func unrestorableBackupsKeepTheLastGoodOne() async throws {
        try await withTempDirectory { v in
            let data = v + "/data", after = v + "/backups"
            try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
            let k = try Catalog(path: data + "/catalog.sqlite")
            _ = try k.profileCreate(ProfileCreation(name: "Kids"), now: 1_700_000_000)
            let settings = SettingsStore(configuration: Configuration(), fromFile: [], path: nil, catalog: k)
            /// One night; `good` false: the snapshot is damaged right after it was written.
            @Sendable func night(_ day: Int64, good: Bool) throws -> Backup.Round {
                try Backup.dailyRound(data: data, folder: after, keep: 2, settings: settings, catalog: k, now: 1_762_745_400 + day * 86400) { target in
                    if !good { try? Data("x".utf8).write(to: URL(fileURLWithPath: target + "/catalog.sqlite")) }
                    return Backup.dryRun(target)
                }
            }
            #expect(try night(0, good: true).checked.result == BackupChecked.ok)
            for day in 1...3 { #expect(try night(Int64(day), good: false).checked.result == BackupChecked.failure) }
            let first = after + "/backup-2025-11-10T033000Z"
            #expect(Backup.statuses(after).first == "backup-2025-11-10T033000Z")
            #expect(Backup.dryRun(first).0.result == BackupChecked.ok)
            #expect(settings.backupChecked.withLockedValue { $0 }?.result == BackupChecked.failure)   // /health: backup_not_restorable
            // The damaged ones do not pile up: the two newest and the good one
            #expect(Backup.statuses(after).count == 3)
            // A good one again: back to the two newest
            #expect(try night(4, good: true).checked.result == BackupChecked.ok)
            #expect(Backup.statuses(after) == ["backup-2025-11-13T033000Z", "backup-2025-11-14T033000Z"])
        }
    }
}
