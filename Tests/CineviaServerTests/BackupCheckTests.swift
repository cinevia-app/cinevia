import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Check a backup without manual work (server session 44, brief 38 item 3): dry run of the restore into a
/// throwaway directory, finding `backup_checked`, reason `backup_not_restorable`.
@Suite("Check backup", .serialized, .timeLimit(.minutes(3)))
struct BackupCheckTests {
    /// Data directory with tokens, settings and sources; backed up to `<v>/backups`.
    private func backedUp(_ v: String) throws -> (data: String, folder: String, snapshot: Backup.Status) {
        let data = v + "/data"
        try FileManager.default.createDirectory(atPath: data + "/tls", withIntermediateDirectories: true)
        _ = try Catalog(path: data + "/catalog.sqlite")
        let access = try AccessGrant(path: data + "/access.sqlite")
        _ = try access.create(name: "Phone", permissions: [.read], now: 1_700_000_000)
        _ = try access.create(name: "TV", permissions: [.read, .play], now: 1_700_000_000)
        try Data(#"{"backup_daily": "03:30"}"#.utf8).write(to: URL(fileURLWithPath: data + "/settings.json"))
        try SourceManagement.writeFile(data + "/" + SourceManagement.filename, [v + "/Movies", v + "/Shows"])
        try Data("-----BEGIN PRIVATE KEY-----\nabc\n".utf8).write(to: URL(fileURLWithPath: data + "/tls/key.pem"))
        let (folder, snapshot) = try Backup.save(data: data, after: v + "/backups", now: 1_762_745_400)
        return (data, folder, snapshot)
    }

    @Test func saveCountsDenContent() async throws {
        try await withTempDirectory { v in
            let (_, folder, snapshot) = try backedUp(v)
            let i = try #require(snapshot.content)
            #expect(i.tokens == 2 && i.pairings == 0 && i.title == 0 && i.playbackStates == 0 && i.listItems == 0)
            #expect(i.settings == 1 && i.sources == 2)
            #expect(i.text == "2 tokens, 0 pairings, 0 titles, 0 playback positions, 0 list items, 1 settings, 2 sources")
            // Counting writes nothing into the snapshot (immutable): checksums equal, no -wal/-shm
            #expect(try Backup.check(folder) == snapshot)
            #expect(!FileManager.default.fileExists(atPath: folder + "/catalog.sqlite-wal"))
            #expect(!FileManager.default.fileExists(atPath: folder + "/access.sqlite-shm"))
        }
    }

    @Test func dryRunOk() async throws {
        try await withTempDirectory { v in
            let (data, folder, snapshot) = try backedUp(v)
            let before = try FileManager.default.contentsOfDirectory(atPath: data).sorted()
            let (g, content) = Backup.dryRun(folder, now: 1_762_745_460)
            #expect(g.result == BackupChecked.ok && g.findingCode == nil)
            #expect(g.snapshot == snapshot.time && g.at == TimeFormat.iso(1_762_745_460))
            #expect(g.finding?.contains("content complete") == true)
            #expect(content == snapshot.content)
            // Throwaway directory gone again, data directory and snapshot untouched
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/backups") == [Posix.filename(folder)])
            #expect(try FileManager.default.contentsOfDirectory(atPath: data).sorted() == before)
            #expect(try Backup.check(folder) == snapshot)
        }
    }

    @Test func damagedFileIsNotRestorable() async throws {
        try await withTempDirectory { v in
            let (_, folder, _) = try backedUp(v)
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: folder + "/access.sqlite"))
            try h.seek(toOffset: 200)
            h.write(Data([0xFF, 0x00, 0xFF]))
            try h.close()
            let (g, content) = Backup.dryRun(folder)
            #expect(g.result == BackupChecked.failure && g.findingCode == "checksum" && content == nil)
            #expect(g.finding?.contains("access.sqlite") == true)
            #expect(g.finding?.contains(v) == false)                    // no paths (readable without a token)
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/backups") == [Posix.filename(folder)])
        }
    }

    @Test func missingIsIncomplete() async throws {
        try await withTempDirectory { v in
            let (_, folder, snapshot) = try backedUp(v)
            // snapshot.json claims more than comes back (like a token lost while copying)
            var different = snapshot
            different.content?.tokens = 3
            try Data(try WireProtocol.encoder.encode(different)).write(to: URL(fileURLWithPath: folder + "/snapshot.json"))
            let (g, _) = Backup.dryRun(folder)
            #expect(g.result == BackupChecked.failure && g.findingCode == "incomplete")
            #expect(g.finding?.contains("backed up 3 tokens") == true && g.finding?.contains("restored 2 tokens") == true)
        }
    }

    @Test func olderStatusWithoutCount() async throws {
        try await withTempDirectory { v in
            let (_, folder, snapshot) = try backedUp(v)
            var old = snapshot
            old.content = nil
            try Data(try WireProtocol.encoder.encode(old)).write(to: URL(fileURLWithPath: folder + "/snapshot.json"))
            let (g, content) = Backup.dryRun(folder)
            #expect(g.result == BackupChecked.ok && g.finding?.contains("without counts") == true)
            #expect(content?.tokens == 2)
        }
    }

    @Test func noBackupAndNewerVariant() async throws {
        try await withTempDirectory { v in
            let (g, _) = Backup.dryRun(v + "/does-not-exist")
            #expect(g.result == BackupChecked.failure && g.findingCode == "no_backup")
            let (_, folder, snapshot) = try backedUp(v)
            var new = snapshot
            new.schema = Catalog.schemaVersion + 1
            try Data(try WireProtocol.encoder.encode(new)).write(to: URL(fileURLWithPath: folder + "/snapshot.json"))
            #expect(Backup.dryRun(folder).0.findingCode == "schema_new")
        }
    }

    @Test func findingSurvivesRestartAndStandsInDenSettings() async throws {
        try await withTempDirectory { v in
            let (data, folder, _) = try backedUp(v)
            #expect(Backup.checkedRead(data: data) == nil)
            let (g, _) = Backup.dryRun(folder)
            try Backup.checkedWrite(g, data: data)
            #expect(Backup.checkedRead(data: data) == g)
            // not part of the backup (otherwise every snapshot would also check the previous finding)
            #expect(!Backup.allowed(Backup.checkedFile))
            let k = try Catalog(path: data + "/catalog.sqlite")
            let e = SettingsStore(configuration: Configuration(), fromFile: [], path: data + "/settings.json", catalog: k)
            e.backupChecked.withLockedValue { $0 = Backup.checkedRead(data: data) }
            let json = String(decoding: try WireProtocol.encoder.encode(e.readFile()), as: UTF8.self)
            #expect(json.contains(#""backup_checked""#) && json.contains(#""result":"ok""#))
        }
    }

    @Test func healthAndServerEncode() throws {
        let g = BackupChecked(snapshot: "2026-11-11T02:30:04Z", at: "2026-11-11T02:30:09Z", result: "error",
                                  finding: "checksum of access.sqlite does not match; the backup is damaged", findingCode: "checksum")
        let h = Health(status: "limited", version: "0.3.0", runtimeSeconds: 5, catalogReady: true,
                           reasons: [.backupNotRestorable], backupChecked: g)
        let text = String(decoding: try WireProtocol.encoder.encode(h), as: UTF8.self)
        #expect(text.contains(#""backup_not_restorable""#) && text.contains(#""finding_code":"checksum""#))
        #expect(try WireProtocol.decoder.decode(Health.self, from: Data(text.utf8)) == h)
        let s = ServerDetails(name: "n", serverId: "srv-1", backupChecked: g)
        #expect(try WireProtocol.decoder.decode(ServerDetails.self, from: try WireProtocol.encoder.encode(s)).backupChecked == g)
    }
}
