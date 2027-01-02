import Foundation
import CineviaProtocol
import Logging
@testable import cinevia_server
import Testing

/// Server session 59: folder and number of kept backups via `PATCH /settings` (owner 13.11.: backup to the RAID,
/// 14 backups, setup in the browser offers the folder).
@Suite("Backup folder via the API", .timeLimit(.minutes(2)))
struct BackupFolderTests {
    @Test func changeCheck() throws {
        let a = try JSONDecoder().decode(SettingsChange.self, from: Data(#"{"backup_folder": "/mnt/raid/s", "backup_keep": 14}"#.utf8))
        #expect(a.backupFolder == .set("/mnt/raid/s") && a.backupKeep == .set(14) && !a.empty)
        #expect(ServerSettings.failure(a) == nil)
        for wrong in ["relative/x", "/mnt/../etc", "/mnt/./x", "/mnt/a\u{0}b", "/mnt/a\nb"] {
            #expect(ServerSettings.failure(SettingsChange(backupFolder: .set(wrong)))?.message.code == "path_absolute", "\(wrong)")
        }
        #expect(ServerSettings.failure(SettingsChange(backupKeep: .set(2)))?.field == "backup_keep")
        #expect(ServerSettings.failure(SettingsChange(backupKeep: .set(91)))?.field == "backup_keep")
        #expect(ServerSettings.changeable.contains("backup_folder") && ServerSettings.changeable.contains("backup_keep"))
        // Round trip with null
        let n = try JSONDecoder().decode(SettingsChange.self, from: Data(#"{"backup_folder": null}"#.utf8))
        #expect(n.backupFolder == .delete)
        let e = try JSONDecoder().decode(SettingsChange.self, from: JSONEncoder().encode(a))
        #expect(e == a)
    }

    @Test func folderOnlyOnAllowedPlaces() async throws {
        try await withTempDirectory { v in
            let data = v + "/data"
            try Posix.folderCreate(data)
            let standard = data + "/backups"
            // in the data folder: creates the last component
            #expect(Backup.folderSuitable(data + "/other", data: data, configured: standard) == nil)
            #expect(Posix.info(data + "/other")?.isDirectory == true)
            // outside the drives and the data folder
            #expect(Backup.folderSuitable("/etc/cinevia-backup", data: data, configured: standard)?.code == "backup_folder_location")
            #expect(Backup.folderSuitable(v + "/beside", data: data, configured: standard)?.code == "backup_folder_location")
            #expect(Backup.folderSuitable("/mnt", data: data, configured: standard)?.code == "backup_folder_location")
            // Parent folder missing (disk not mounted): create nothing
            #expect(Backup.folderSuitable(data + "/missing/s", data: data, configured: standard)?.code == "backup_folder_missing")
            #expect(Posix.info(data + "/missing") == nil)
            // Link out of the data folder
            try Posix.folderCreate(v + "/outside")
            #expect(symlink(v + "/outside", data + "/link") == 0)
            #expect(Backup.folderSuitable(data + "/link/s", data: data, configured: standard)?.code == "backup_folder_location")
            // a file instead of a folder
            try Certificate.writeFile("x", after: data + "/file", permissions: 0o600)
            #expect(Backup.folderSuitable(data + "/file", data: data, configured: standard)?.code == "no_folder")
            // the folder from configuration.json always applies (the owner set it)
            #expect(Backup.folderSuitable(v + "/outside", data: data, configured: v + "/outside") == nil)
            // without write permission (chmod has no effect as root)
            if !Posix.isRoot {
                try Posix.folderCreate(data + "/readonly")
                chmod(data + "/readonly", 0o500)
                defer { chmod(data + "/readonly", 0o700) }
                #expect(Backup.folderSuitable(data + "/readonly", data: data, configured: standard)?.code == "backup_folder_write")
            }
        }
    }

    @Test func storeWithFolderAndStatuses() async throws {
        try await withTempDirectory { v in
            let data = v + "/data"
            try Posix.folderCreate(data)
            let k = try Catalog(path: v + "/catalog.sqlite")
            let e = SettingsStore(configuration: Configuration(), fromFile: [], path: data + "/settings.json", catalog: k, data: data)
            var g = e.readFile()
            #expect(g.backupFolder == Posix.absolute(data) + "/backups" && g.backupKeep == 7)
            #expect(g.origin["backup_folder"] == "standard" && g.origin["backup_keep"] == "standard")
            // outside: 400 with message, nothing stored
            #expect(throws: SettingsStore.Problem.self) { try e.applyChange(SettingsChange(backupFolder: .set("/etc/x"))) }
            #expect(e.readFile().origin["backup_folder"] == "standard")
            let changed = try e.applyChange(SettingsChange(backupFolder: .set(data + "/raid"), backupKeep: .set(14)))
            #expect(Set(changed) == ["backup_folder", "backup_keep"])
            g = e.readFile()
            #expect(g.backupFolder == Posix.absolute(data) + "/raid" && g.backupKeep == 14 && g.origin["backup_folder"] == "api")
            #expect(e.backupTarget.folder == Posix.absolute(data) + "/raid" && e.backupTarget.keep == 14)
            // across a restart
            let e2 = SettingsStore(configuration: Configuration(), fromFile: [], path: data + "/settings.json", catalog: k, data: data)
            #expect(e2.backupTarget.keep == 14)
            // null: configuration.json again
            var conf = Configuration()
            conf.backupKeep = 21
            conf.backupFolder = data + "/conf"
            let e3 = SettingsStore(configuration: conf, fromFile: ["backupFolder", "backupKeep"], path: data + "/settings.json",
                                        catalog: k, data: data)
            #expect(e3.readFile().backupKeep == 14)
            try e3.applyChange(SettingsChange(backupFolder: .delete, backupKeep: .delete))
            g = e3.readFile()
            #expect(g.backupFolder == data + "/conf" && g.backupKeep == 21 && g.origin["backup_keep"] == "configuration")
        }
    }

    @Test func spaceWatchFollowsTheFolder() {
        let w = SpaceWatch(folder: [.init(path: "/old", reason: .backupSpaceLow)], atLeast: 100, freeSpace: { $0 == "/new" ? 10 : 1000 })
        #expect(w.check().isEmpty)
        w.redirect(.backupSpaceLow, after: "/new")
        #expect(w.check().first?.path == "/new" && w.isTight(.backupSpaceLow))
    }

    /// GET /settings names the last backup right after a restart, not only after the next night.
    @Test func lastBackupSurvivesRestart() async throws {
        try await withTempDirectory { v in
            let data = v + "/data", after = data + "/backups"
            try Posix.folderCreate(data)
            let k = try Catalog(path: data + "/catalog.sqlite")
            for day in 0..<2 { try Backup.save(data: data, after: after, catalog: k, now: 1_762_745_400 + Int64(day) * 86400) }
            let settings = SettingsStore(configuration: Configuration(), fromFile: [], path: data + "/settings.json", catalog: k, data: data)
            Backup.dailyStart(data: data, folder: after, configuration: nil, keep: 7, settings: settings, catalog: k, audit: nil, logger: Logger(label: "test"))
            #expect(settings.readFile().lastBackup == "2025-11-11T03:30:00Z backup-2025-11-11T033000Z")
        }
    }
}
