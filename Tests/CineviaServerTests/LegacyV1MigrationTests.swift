import ArgumentParser
import Foundation
import Logging
import NIOConcurrencyHelpers
import Testing
import CineviaProtocol
@testable import cinevia_server

/// Wire-compat for app build 18, remove after 2.0.0: command lines, data folders, configuration files and
/// databases of servers before 2.0.0 keep working (German names in, English names stored).
@Suite("Legacy v1: command line and stored data")
struct LegacyV1MigrationTests {
    @Test("Every command path (current and old) parses")
    func commandPaths() throws {
        let paths = Set(LegacyV1.commands.keys.map { $0 } + LegacyV1.commands.values.map { $0 } + [[]])
        for p in paths {
            let a = LegacyV1.arguments(p)
            // The translated path names existing subcommands, level by level.
            var level: [ParsableCommand.Type] = MainCommand.configuration.subcommands
            for word in a {
                let next = level.first { $0.configuration.commandName == word }
                #expect(next != nil, "\(p): no subcommand \(word)")
                level = next?.configuration.subcommands ?? []
            }
            // With --help it parses: ArgumentParser either answers with its help command or exits cleanly.
            do {
                let c = try MainCommand.parseAsRoot(a + ["--help"])
                #expect(String(describing: type(of: c)) == "HelpCommand", "\(p): --help gave \(type(of: c))")
            } catch {
                #expect(MainCommand.exitCode(for: error) == .success, "\(p): \(MainCommand.message(for: error))")
            }
        }
    }

    @Test("Old options are rewritten, values and positional arguments stay")
    func options() {
        #expect(LegacyV1.arguments(["starten", "--daten", "/x", "--quelle=/filme"])
            == ["start", "--data", "/x", "--source=/filme"])
        #expect(LegacyV1.arguments(["token", "anlegen", "--rechte", "lesen"]).prefix(3) == ["token", "create", "--permissions"])
        #expect(LegacyV1.arguments(["start", "--data", "/daten"]) == ["start", "--data", "/daten"])
    }

    @Test("Data folder: old file names are renamed, new ones are never overwritten")
    func dataFolder() throws {
        let d = NSTemporaryDirectory() + "legacy-data-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: d) }
        let fm = FileManager.default
        for f in ["tls", "aktualisierung", "untertitel/tit-1", "sicherungen/2026-01-01"] {
            try fm.createDirectory(atPath: d + "/" + f, withIntermediateDirectories: true)
        }
        let files = ["katalog.sqlite": "k", "katalog.sqlite-wal": "w", "zugang.sqlite": "z", "einstellungen.json": "{}",
                     "konfiguration.json": "{}", "quellen.json": "{}", "sicherung-geprueft.json": "{}",
                     "tls/schluessel.pem": "key", "tls/zertifikat.pem": "cert", "aktualisierung/kanal-vertrauen.json": "{}",
                     "untertitel/tit-1/de.vtt": "WEBVTT", "abgleich.sqlite": "a"]
        for (f, t) in files { try t.write(toFile: d + "/" + f, atomically: true, encoding: .utf8) }
        // A file that already has its new name wins: the old one stays where it is.
        try "new".write(toFile: d + "/lookup.sqlite", atomically: true, encoding: .utf8)

        let lines = LegacyV1.migrateDataFolder(d)
        #expect(lines.count == 13)   // abgleich.sqlite stays: lookup.sqlite exists
        for (old, new) in ["katalog.sqlite": "catalog.sqlite", "katalog.sqlite-wal": "catalog.sqlite-wal",
                           "zugang.sqlite": "access.sqlite", "einstellungen.json": "settings.json",
                           "konfiguration.json": "configuration.json", "quellen.json": "sources.json",
                           "sicherung-geprueft.json": "backup-checked.json", "tls/schluessel.pem": "tls/key.pem",
                           "tls/zertifikat.pem": "tls/certificate.pem",
                           "aktualisierung/kanal-vertrauen.json": "update/channel-trust.json",
                           "untertitel/tit-1/de.vtt": "subtitles/tit-1/de.vtt"] {
            #expect(fm.fileExists(atPath: d + "/" + new), "\(new)")
            #expect(!fm.fileExists(atPath: d + "/" + old), "\(old)")
            #expect(try String(contentsOfFile: d + "/" + new, encoding: .utf8) == files[old], "\(new)")
        }
        #expect(try String(contentsOfFile: d + "/lookup.sqlite", encoding: .utf8) == "new")
        #expect(fm.fileExists(atPath: d + "/abgleich.sqlite"))
        #expect(fm.fileExists(atPath: d + "/backups/2026-01-01"))
        // Idempotent
        #expect(LegacyV1.migrateDataFolder(d).isEmpty)
        // Old names are still read when only they exist
        try "x".write(toFile: d + "/wiederhergestellt.json", atomically: true, encoding: .utf8)
        #expect(LegacyV1.readPath(d + "/restored.json") == d + "/wiederhergestellt.json")
        #expect(LegacyV1.readPath(d + "/settings.json") == d + "/settings.json")
    }

    @Test("configuration.json with the old keys reads like the new one")
    func configuration() throws {
        let d = NSTemporaryDirectory() + "legacy-conf-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: d) }
        try #"{"quellen": ["/filme"], "logStufe": "debug", "umwandlungJeTag": 3, "sicherungBehalten": 5}"#
            .write(toFile: d + "/konfiguration.json", atomically: true, encoding: .utf8)
        let c = try #require(try Configuration.readFile(d + "/configuration.json"))
        #expect(c.sources == ["/filme"])
        #expect(c.logLevel == "debug")
        #expect(c.conversionsPerDay == 3)
        #expect(c.backupKeep == 5)
    }

    @Test("Stored JSON: old keys and values are translated, free text stays")
    func storedJSON() throws {
        let old = Data(#"{"format": "mediathek-begleitdatei", "titel": "Das Boot", "zustand": "bestaetigt"}"#.utf8)
        let new = try JSONValue.readInto(LegacyV1.storedData(old))
        guard case let .object(o) = new else { Issue.record("no object"); return }
        #expect(o["title"] == .text("Das Boot"))
        #expect(o["titel"] == nil)
    }

    /// Files as a 1.x server wrote them (snake_case keys and values of protocol 1, not the camelCase of configuration.json).
    @Test("Channel trust and update state of 1.x are read")
    func oldChannelTrustAndUpdateStateAreRead() throws {
        let data = NSTemporaryDirectory() + "legacy-update-\(UUID().uuidString)", d = data + "/update"
        let old = data + "/aktualisierung"
        try FileManager.default.createDirectory(atPath: old, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: data) }
        let channel = "https://updates.example.org/freigaben.json", fingerprint = Base64.encode([UInt8](repeating: 7, count: 32))
        try #"{"fingerabdruck": "\#(fingerprint)", "gesetzt_am": "2026-11-13T10:00:00Z", "kanal": "\#(channel)", "von": "tok-1"}"#
            .write(toFile: old + "/kanal-vertrauen.json", atomically: true, encoding: .utf8)
        try #"""
        {"stand": {"version": "1.0.0", "kanal": "\#(channel)", "zuletzt_geprueft": "2026-12-18T03:10:00Z", "zustand": "laeuft",
          "schritt": "einspielen", "weg": "automatisch", "verfuegbar": {"version": "9.9.9", "datum": "2026-12-18", "hinweis": "fertig"}},
         "archiv": {"plattform": "linux-x86_64", "url": "https://updates.example.org/a.tar.gz", "sha256": "00", "groesse": 5, "signatur": "xx"},
         "ziel": "2.0.0", "seit": 1766020000}
        """#.write(toFile: old + "/stand.json", atomically: true, encoding: .utf8)
        _ = LegacyV1.migrateDataFolder(data)
        let trust = try #require(ChannelTrustPolicy.forValue(channel: channel, fingerprint: nil, caFile: nil, folder: d))
        #expect(trust.source == .web && trust.snapshot.fingerprint == fingerprint && trust.snapshot.setAt == "2026-11-13T10:00:00Z")

        var environment = Updater.Environment(channel: channel, folder: d, program: "/usr/local/bin/cinevia-server")
        environment.version = "2.0.0"
        let done = NIOLockedValueBox<[String]>([])
        let u = Updater(environment, logger: Logger(label: "test"), proto: { kind, _, _ in done.withLockedValue { $0.append(kind) } })
        #expect(u.snapshot.state == .done)
        #expect(u.snapshot.lastChecked == "2026-12-18T03:10:00Z")
        #expect(u.snapshot.available?.version == "9.9.9" && u.snapshot.available?.hint == "fertig")
        #expect(done.withLockedValue { $0 } == ["update_done"])
        // What the current server writes goes through the same translation: unchanged
        let current = try Data(contentsOf: URL(fileURLWithPath: d + "/snapshot.json"))
        #expect(LegacyV1.camelData(current) == current)
        let saved = try JSONDecoder().decode(Updater.Saved.self, from: current)
        #expect(saved.archive?.signature == "xx" && saved.archive?.size == 5 && saved.since == 1_766_020_000 && saved.target == "2.0.0")
    }

    /// Servers before 0.3.0 had no `result_target`, `message_code` and `result_info`: the migration stopped there
    /// ("no such column") and the server did not start.
    @Test("Database of an early version without the later columns is migrated")
    func databaseWithoutLaterColumns() throws {
        let d = NSTemporaryDirectory() + "legacy-db-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: d) }
        let db = try Database(path: d + "/catalog.sqlite")
        try db.run("CREATE TABLE auftrag (id INTEGER PRIMARY KEY, art TEXT); INSERT INTO auftrag (art) VALUES ('ton_umwandeln')")
        #expect(try LegacyV1.migrateDatabase(db))
        #expect(try db.texts("SELECT kind FROM job WHERE kind <> ?", "") == ["convert_audio"])
        #expect(try !LegacyV1.migrateDatabase(db))
    }
}

/// Snapshots of servers before 2.0 (`sicherung-<time>`) next to new ones (`backup-<time>`): ordered by time,
/// cleaned up and restorable.
@Suite("LegacyV1 backup snapshots")
struct LegacyV1BackupTests {
    @Test func oldAndNewSnapshotsByTime() async throws {
        try await withTempDirectory { v in
            let data = v + "/data", after = v + "/s"
            try FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
            let k = try Catalog(path: data + "/catalog.sqlite")
            for day in 0..<3 { try Backup.save(data: data, after: after, catalog: k, now: 1_762_745_400 + Int64(day) * 86400) }
            // the two oldest as an older server named them
            for n in ["2025-11-10T033000Z", "2025-11-11T033000Z"] {
                try FileManager.default.moveItem(atPath: after + "/backup-" + n, toPath: after + "/sicherung-" + n)
            }
            #expect(Backup.time("sicherung-2025-11-10T033000Z") == 1_762_745_400)
            #expect(Backup.statuses(after) == ["sicherung-2025-11-10T033000Z", "sicherung-2025-11-11T033000Z", "backup-2025-11-12T033000Z"])
            // a new snapshot is the newest one, the oldest (old name) goes first
            try Backup.save(data: data, after: after, catalog: k, now: 1_762_745_400 + 3 * 86400)
            #expect(try Backup.cleanup(after, keep: 2) == ["sicherung-2025-11-10T033000Z", "sicherung-2025-11-11T033000Z"])
            #expect(Backup.statuses(after) == ["backup-2025-11-12T033000Z", "backup-2025-11-13T033000Z"])
        }
    }

    /// A backup of a server before 2.0 lists its files under the old names; the check looked for the new one only and
    /// refused every such backup ("without catalog.sqlite").
    @Test func backupWithOldFileNamesIsRestored() async throws {
        try await withTempDirectory { v in
            let data = v + "/data", after = v + "/s", card = v + "/new-card", fm = FileManager.default
            try fm.createDirectory(atPath: data, withIntermediateDirectories: true)
            let k = try Catalog(path: data + "/catalog.sqlite")
            try Backup.save(data: data, after: after, catalog: k, now: 1_762_745_400)
            let b = after + "/" + (try #require(Backup.statuses(after).first))
            try fm.moveItem(atPath: b + "/catalog.sqlite", toPath: b + "/katalog.sqlite")
            let s = try String(contentsOfFile: b + "/snapshot.json", encoding: .utf8)
            try s.replacingOccurrences(of: "\"catalog.sqlite\"", with: "\"katalog.sqlite\"").write(toFile: b + "/stand.json", atomically: true, encoding: .utf8)
            try fm.removeItem(atPath: b + "/snapshot.json")
            let r = try Backup.restore(from: b, data: card)
            #expect(r.files.contains("catalog.sqlite"))
            #expect(fm.fileExists(atPath: card + "/catalog.sqlite") && !fm.fileExists(atPath: card + "/katalog.sqlite"))
        }
    }
}

/// DVD title names before 2.0 (`titel-3`) in stored tech become `title-3` when the catalog is opened; v1 shows the old name.
@Suite("LegacyV1 DVD title names")
struct LegacyV1DVDTitleTests {
    @Test func storedTechIsMigratedOnOpen() async throws {
        try await withTempDirectory { v in
            let path = v + "/catalog.sqlite"
            do {
                let k = try Catalog(path: path)
                // two variants as a server before 2.0 wrote them, one Blu-ray playlist
                for (pl, tech) in [("titel-3", #"{"playlist":{"name":"titel-3","duration":2776.9},"container":"iso"}"#),
                                   ("titel-4", #"{"playlist":{"name":"titel-4"},"note":"titel-4 (free text)"}"#),
                                   ("00800.mpls", #"{"playlist":{"name":"00800.mpls"}}"#)] {
                    let s = try k.db.instruction("INSERT INTO variant (title, place, playlist, role, kind, tech) VALUES (1, 1, ?, 'main', 'file', ?)", withoutPrework: true)
                    s.bindTo(1, pl)
                    s.bindTo(2, tech)
                    try s.done()
                }
            }
            let k = try Catalog(path: path)
            #expect(try k.db.texts("SELECT playlist FROM variant WHERE playlist <> ? ORDER BY rowid", "") == ["title-3", "title-4", "00800.mpls"])
            let techs = try k.db.texts("SELECT tech FROM variant WHERE tech <> ? ORDER BY rowid", "")
            #expect(techs[0].contains(#""name":"title-3""#) && techs[1].contains(#""name":"title-4""#) && techs[2].contains("00800.mpls"))
            #expect(techs[1].contains("titel-4 (free text)"))
            #expect(!techs.joined().contains(#""name":"titel-"#))
        }
    }

    @Test func names() {
        #expect(LegacyV1.dvdTitleName("titel-12") == "title-12")
        #expect(LegacyV1.dvdTitleName("titel-") == nil && LegacyV1.dvdTitleName("title-1") == nil && LegacyV1.dvdTitleName("titel-x") == nil)
        #expect(LegacyV1.v1DVDTitleName("title-12") == "titel-12")
        #expect(LegacyV1.v1DVDTitleName("title-x") == nil && LegacyV1.v1DVDTitleName("00800.mpls") == nil)
        // stored JSON of older servers (sidecars, export) as well
        let j = LegacyV1.storedJSON(.object(["playlist": .object(["name": .text("titel-2")])]))
        #expect(j == .object(["playlist": .object(["name": .text("title-2")])]))
    }

}

/// Approval list of servers before 2.0 (old file name, German keys, old signed text) next to `approvals.json`;
/// test keys only (`UpdateTests.seed`).
@Suite("LegacyV1 approval list")
struct LegacyV1ApprovalTests {
    static let x = [UInt8](repeating: 7, count: 12)

    static func archive(_ v: String, prefix: String) -> ApprovalList.Archive {
        var a = ApprovalList.Archive(platform: UpdateTests.pl, url: "http://a/\(v)", sha256: hex(SHA256.hash(x)).lowercased(), size: x.count, signature: "")
        ApprovalList.sign(&a, version: v, seed: UpdateTests.seed, prefix: prefix)
        return a
    }

    @Test func newFormatIsSignedWithTheNewText() throws {
        let a = Self.archive("2.0.0", prefix: ApprovalList.messagePrefix)
        let s = try #require(ApprovalList.base64(a.signature))
        #expect(ApprovalList.messagePrefix == "cinevia-approval 1")
        #expect(Ed25519.check(signature: s, message: ApprovalList.message(version: "2.0.0", platform: a.platform, sha256: a.sha256, size: a.size), key: UpdateTests.key))
        #expect(!Ed25519.check(signature: s, message: ApprovalList.message(version: "2.0.0", platform: a.platform, sha256: a.sha256, size: a.size,
                                                                          prefix: LegacyV1.approvalMessagePrefix), key: UpdateTests.key))
        #expect(ApprovalList.signatureValid(a, version: "2.0.0", key: [UpdateTests.key]))
        #expect(!ApprovalList.signatureValid(a, version: "2.0.1", key: [UpdateTests.key]))
    }

    @Test func oldListIsReadAndItsSignaturesAccepted() throws {
        let list = ApprovalList.Listing(format: 1, approvals: [.init(version: "2.0.0", date: "2026-12-18", hint: "new", archive: [Self.archive("2.0.0", prefix: LegacyV1.approvalMessagePrefix)])])
        let old = try LegacyV1.approvalListJSON(list)
        // exactly what servers 1.x decode
        for k in ["\"freigaben\"", "\"datum\"", "\"hinweis\"", "\"plattform\"", "\"groesse\"", "\"signatur\""] { #expect(old.contains(k)) }
        #expect(!old.contains("\"approvals\"") && !old.contains("\"signature\""))
        let n = try #require(try ApprovalList.newest(Array(old.utf8), current: "1.0.0", platform: UpdateTests.pl))
        #expect(n.0.version == "2.0.0" && n.0.hint == "new" && n.1.size == Self.x.count)
        #expect(ApprovalList.signatureValid(n.1, version: "2.0.0", key: [UpdateTests.key]))
        #expect(!ApprovalList.signatureValid(n.1, version: "2.0.0", key: ApprovalList.key))
        // the signed text of 1.x: product name of 1.x, then "freigabe 1"
        let s = try #require(ApprovalList.base64(n.1.signature))
        let text = Array("\(LegacyV1.productId)-freigabe 1\n2.0.0\n\(n.1.platform)\n\(n.1.sha256)\n\(n.1.size)\n".utf8)   // wire-compat for app build 18, remove after 2.0.0
        #expect(Ed25519.check(signature: s, message: text, key: UpdateTests.key))
        // a current list stays as it is
        let new = Array(try JSONEncoder().encode(list))
        #expect(LegacyV1.approvalList(new) == new)
        #expect(LegacyV1.approvalFile == "freigaben.json")   // wire-compat for app build 18, remove after 2.0.0
    }
}


/// Sidecars of servers before 2.0 (`<file>.mediathek.json`, German keys, `format: mediathek-sidecar`): server 2.0.0
/// logged them as "not readable" and ignored them (seen on the Pi 18.12.2026, 452 sidecars). Shortened copy of a real one.
@Suite("LegacyV1 sidecars")
struct LegacyV1SidecarTests {
    static let old = #"""
{
  "datei": {
    "art": "img",
    "groesse": 12,
    "pfade": [
      "solo/solo.img"
    ],
    "technik": {
      "audio": [
        {
          "codec": "dtshd",
          "kanaele": 8,
          "kern": "dts",
          "sprache": "eng",
          "spur": 4352
        },
        {
          "codec": "eac3",
          "kanaele": 6,
          "kern": "ac3",
          "sprache": "ger",
          "spur": 4353
        }
      ],
      "bitrate": 41848330,
      "container": "img",
      "dauer": 8086.704,
      "kapitel_anzahl": 51,
      "playlist": {
        "name": "00800.mpls",
        "nummer": 800,
        "weitere": 5
      },
      "untertitel": [
        {
          "format": "pgs",
          "sprache": "eng",
          "spur": 4608
        }
      ],
      "video": {
        "anzeige_breite": 1920,
        "anzeige_hoehe": 1080,
        "bildrate": 23.976,
        "breite": 1920,
        "codec": "h264",
        "hdr": [
          "sdr"
        ],
        "hoehe": 1080,
        "seitenverhaeltnis": "16:9",
        "zeilensprung": false
      }
    }
  },
  "format": "mediathek-sidecar",
  "geschrieben_am": "2026-12-11T16:05:51Z",
  "titel": [
    {
      "art": "film",
      "dauer": 8086.704,
      "identitaet": {
        "belege": [
          {
            "feld": "titel",
            "quelle": "dateiname",
            "wert": "solo"
          },
          {
            "feld": "titel",
            "passt": true,
            "quelle": "bestand",
            "vergleich_quelle": "dateiname",
            "vergleich_wert": "solo",
            "wert": "Star Wars – Solo: A Star Wars Story"
          }
        ],
        "gesperrt": false,
        "herkunft": "wikidata",
        "jahr": 2018,
        "laufzeit_soll": 8100,
        "status": "vorschlag",
        "titel": "Star Wars – Solo: A Star Wars Story",
        "tmdb_id": 348350,
        "wikidata_id": "Q27038847"
      },
      "playlist": "00800.mpls",
      "titel_id": "tit-455"
    }
  ],
  "version": 1
}
"""#

    @Test func oldSidecarIsRead() async throws {
        try await withTempDirectory { v in
            let file = v + "/solo.img"
            try Data(repeating: 1, count: 12).write(to: URL(fileURLWithPath: file))
            try Data(Self.old.utf8).write(to: URL(fileURLWithPath: file + LegacyV1.sidecarSuffix))
            let s = try #require(try SidecarPerFile.readFile(for: file))
            #expect(s.format == Sidecar.formatName && s.file.size == 12 && s.file.paths == ["solo/solo.img"])
            #expect(s.file.tech?.audio.count == 2 && s.file.tech?.playlist?.name == "00800.mpls")
            let t = try #require(s.title.first)
            #expect(t.titleId == "tit-455" && t.kind == .movie && t.playlist == "00800.mpls")
            #expect(t.identity.title == "Star Wars – Solo: A Star Wars Story" && t.identity.year == 2018)
            #expect(t.identity.tmdbId == 348350 && t.identity.wikidataId == "Q27038847" && !t.identity.locked)
            #expect(t.identity.status == .suggestion)
            // written again: current name and format, the old file goes
            try s.writeFile(for: file)
            #expect(FileManager.default.fileExists(atPath: file + WireProtocol.sidecarSuffix))
            #expect(!FileManager.default.fileExists(atPath: file + LegacyV1.sidecarSuffix))
            #expect(try SidecarPerFile.readFile(for: file) == s)
        }
    }

    @Test func unknownFormatStaysUnreadable() async throws {
        try await withTempDirectory { v in
            let file = v + "/x.mkv"
            try Data([1]).write(to: URL(fileURLWithPath: file))
            let other = Self.old.replacingOccurrences(of: LegacyV1.sidecarFormatName, with: "other-sidecar")
            try Data(other.utf8).write(to: URL(fileURLWithPath: file + LegacyV1.sidecarSuffix))
            #expect(throws: SidecarError.self) { try SidecarPerFile.readFile(for: file) }
        }
    }
}

/// Exports and stream URLs of servers before 2.0.1 (old export format name, old signature domain of `z1_` URLs).
@Suite("LegacyV1 export and media access")
struct LegacyV1ExportTests {
    @Test func oldExportIsImported() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/a.sqlite")
            let e = try k.export(now: 1_762_200_000)
            #expect(e.format == "cinevia-export")
            // as a server before 2.0.1 wrote it (backup export.json)
            let text = try e.text().replacingOccurrences(of: "\"cinevia-export\"", with: "\"\(LegacyV1.exportFormatName)\"")
            let old = try CatalogExport.off(text)
            #expect(old.format == LegacyV1.exportFormatName || old.format == CatalogExport.formatName)
            let target = try Catalog(path: v + "/b.sqlite")
            _ = try target.importCatalog(old, probe: true, now: 1_762_300_000)
            _ = try target.idsFollowUp(old, probe: true, now: 1_762_300_000)
            var other = old
            other.format = "other-export"
            #expect(throws: ImportError.self) { try target.importCatalog(other, probe: true, now: 1_762_300_000) }
        }
    }

    @Test func mediaURLsFrom200StayValid() {
        let m = MediaAccess(key: Array("secret".utf8))
        let content = "7.3.22600"
        let old = MediaAccess.prefix + content + "." + m.signature(content, domain: LegacyV1.mediaAccessDomain)
        #expect(m.check(old, file: 7, now: 1001) == 3)
        #expect(m.check(old, file: 7, now: 22600) == nil)
        let new = m.issue(file: 7, token: 3, now: 1000)
        #expect(new != old && m.check(new, file: 7, now: 1001) == 3)
        #expect(m.check(MediaAccess.prefix + content + "." + m.signature(content, domain: "other|"), file: 7, now: 1001) == nil)
    }
}

/// `companion_audio.snapshot` of servers before 2.0: German JSON keys. 2.0.0 and 2.0.1 left them, and the companion audio
/// was silently no longer offered.
@Suite("LegacyV1 companion audio")
struct LegacyV1CompanionAudioTests {
    static let old = #"{"geaendert":5,"groesse":10,"playlist":"00800.mpls","sha256":"ab"}"#   // language-check: german-data

    static func row(_ k: Catalog, path: String, snapshot: String) throws {
        let s = try k.db.instruction("INSERT INTO companion_audio (variant, source, path, size, changed, tech, snapshot, created) VALUES (1, '/s', ?, 1, 1, ?, ?, 1)", withoutPrework: true)
        s.bindTo(1, path)
        s.bindTo(2, #"{"container":"mka","audio":[],"subtitles":[]}"#)
        s.bindTo(3, snapshot)
        try s.done()
    }

    /// Database already opened by 2.0.0: English tables, old keys in the snapshot.
    @Test func databaseOf200IsRepaired() async throws {
        try await withTempDirectory { v in
            let path = v + "/catalog.sqlite"
            do { let k = try Catalog(path: path); try Self.row(k, path: "a.mka", snapshot: Self.old) }
            for _ in 1...2 {   // the second time there is nothing left to do
                let k = try Catalog(path: path)
                let t = try #require(try k.db.texts("SELECT snapshot FROM companion_audio WHERE path = ?", "a.mka").first)
                let q = try Catalog.fromJSON(Catalog.CompanionAudioSource.self, t)
                #expect(q == .init(size: 10, changed: 5, playlist: "00800.mpls", sha256: "ab"))
                #expect(try k.db.withLock { try k.companionAudioUnreadable() }.isEmpty)
            }
        }
    }

    /// Database of 1.x: German table and columns.
    @Test func databaseOf1xIsMigrated() async throws {
        try await withTempDirectory { v in
            let path = v + "/catalog.sqlite"
            do {
                let k = try Catalog(path: path)
                try Self.row(k, path: "a.mka", snapshot: Self.old)
                for (old, new) in try #require(LegacyV1.columns["companion_audio"]) { try k.db.run("ALTER TABLE companion_audio RENAME COLUMN \(new) TO \(old)") }
                try k.db.run("ALTER TABLE companion_audio RENAME TO begleitton")   // language-check: german-data
                // The catalog creates the table when opening; a 1.x database does not have it.
            }
            let k = try Catalog(path: path)
            let t = try #require(try k.db.texts("SELECT snapshot FROM companion_audio WHERE path = ?", "a.mka").first)
            #expect(try Catalog.fromJSON(Catalog.CompanionAudioSource.self, t).size == 10)
        }
    }

    /// What cannot be read is reported, not skipped silently.
    @Test func unreadableIsReported() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/catalog.sqlite")
            try Self.row(k, path: "broken.mka", snapshot: "{}")
            let o = try k.companionAudioOrphaned()
            #expect(o.count == 1 && o.first?.reason == "unreadable" && o.first?.path == "broken.mka")
        }
    }
}
