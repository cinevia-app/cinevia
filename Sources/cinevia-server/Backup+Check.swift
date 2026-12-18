#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CSQLite
import CineviaProtocol
import Foundation

/// Checking backups without manual work (server session 44, task 38 item 3): a backup is only as good as its
/// restore. After every backup the server restores the new snapshot with the same code as
/// `cinevia-server restore` into a throwaway directory and checks there what came back:
/// - every file with size and SHA-256 as in `snapshot.json` (before and after copying),
/// - every database opens read-only and passes `PRAGMA quick_check`,
/// - tokens, pairings, titles, playback positions, list items (watchlist), settings and sources in the same
///   number as at backup time (`snapshot.json` `content`, counted on the copies in the snapshot before it was finished).
/// The throwaway directory is in the backups folder (`.check-<snapshot>`: there is space there, and it does not end up on
/// the SD card when the backups are on the disk) and is deleted afterwards. The result appears as
/// `backup_checked` in `/server`, `/health` and `/settings` and survives restarts in
/// `<data>/backup-checked.json`.
extension Backup {
    static let checkedFile = "backup-checked.json"
    static let checkPrefix = ".check-"

    /// What a snapshot contains (`snapshot.json` `content`, since server session 44); nil = file or table missing.
    struct Content: Codable, Sendable, Equatable {
        var tokens: Int?
        var pairings: Int?
        var title: Int?
        var playbackStates: Int?
        var listItems: Int?
        var settings: Int?
        var sources: Int?

        /// "3 tokens, 2 pairings, 135 titles, ..." (for log and audit, never for `/health`).
        var text: String {
            let parts: [(String, Int?)] = [("tokens", tokens), ("pairings", pairings), ("titles", title), ("playback positions", playbackStates),
                                          ("list items", listItems), ("settings", settings), ("sources", sources)]
            return parts.compactMap { n, w in w.map { "\($0) \(n)" } }.joined(separator: ", ")
        }
    }

    /// Counts in a folder with the files of a snapshot (the snapshot itself or the restored
    /// data directory). Throws if a database is not readable or `quick_check` does not say "ok", or if
    /// `settings.json`/`sources.json` is not valid JSON. Writes nothing (databases `immutable`).
    static func contentCount(_ folder: String) throws -> Content {
        var i = Content()
        if Posix.info(folder + "/access.sqlite") != nil {
            let z = try count(folder + "/access.sqlite", ["token", "device"])
            i.tokens = z["token"]; i.pairings = z["device"]
        }
        if Posix.info(folder + "/catalog.sqlite") != nil {
            let k = try count(folder + "/catalog.sqlite", ["title", "progress", "list_item"])
            i.title = k["title"]; i.playbackStates = k["progress"]; i.listItems = k["list_item"]
        }
        if Posix.info(folder + "/lookup.sqlite") != nil { _ = try count(folder + "/lookup.sqlite", []) }
        if let b = Posix.readFile(folder + "/settings.json", atMost: 1 << 20) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(b)) as? [String: Any] else { throw Problem.no("settings.json is not a JSON object") }
            i.settings = o.count
        }
        if let b = Posix.readFile(folder + "/" + SourceManagement.filename, atMost: 1 << 20) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(b)) as? [String: Any], let q = o["sources"] as? [Any] else {
                throw Problem.no("\(SourceManagement.filename) is not readable")
            }
            i.sources = q.count
        }
        return i
    }

    /// Opens a database read-only and immutable (no -wal, no -shm, no lock: the copy's checksums
    /// stay the same), checks it with `quick_check` and counts the rows of the given tables (if one is missing: not in
    /// the result).
    static func count(_ path: String, _ tables: [String]) throws -> [String: Int] {
        var uri = "file:"
        for c in path.unicodeScalars {
            switch c {
            case "%": uri += "%25"
            case "?": uri += "%3f"
            case "#": uri += "%23"
            default: uri.unicodeScalars.append(c)
            }
        }
        uri += "?immutable=1"
        var h: OpaquePointer?
        guard sqlite3_open_v2(uri, &h, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let h else {
            let m = h.map { String(cString: sqlite3_errmsg($0)) } ?? "open"
            if let h { sqlite3_close(h) }
            throw Problem.sqlite("\(Posix.filename(path)): \(m)")
        }
        defer { sqlite3_close(h) }
        func first(_ sql: String) throws -> String? {
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(h, sql, -1, &s, nil) == SQLITE_OK, let s else {
                throw Problem.sqlite("\(Posix.filename(path)): \(String(cString: sqlite3_errmsg(h)))")
            }
            defer { sqlite3_finalize(s) }
            switch sqlite3_step(s) {
            case SQLITE_ROW: return sqlite3_column_text(s, 0).map { String(cString: $0) }
            case SQLITE_DONE: return nil
            default: throw Problem.sqlite("\(Posix.filename(path)): \(String(cString: sqlite3_errmsg(h)))")
            }
        }
        let check = try first("PRAGMA quick_check")
        guard check == "ok" else { throw Problem.sqlite("\(Posix.filename(path)): quick_check \(check ?? "without result")") }
        var r: [String: Int] = [:]
        for t in tables where try first("SELECT name FROM sqlite_master WHERE type = 'table' AND name = '\(t)'") != nil {
            r[t] = Int(try first("SELECT count(*) FROM \(t)") ?? "") ?? 0
        }
        return r
    }

    /// Trial-restores `folder` (a snapshot) into `<backups folder>/.check-<snapshot>` and checks what
    /// came back; deletes the throwaway directory afterwards in any case. Never throws: an error becomes the finding.
    static func dryRun(_ folder: String, now: Int64 = Posix.now) -> (BackupChecked, Content?) {
        let at = TimeFormat.iso(now)
        var statusTime = Posix.filename(folder)
        func failure(_ code: String, _ text: String) -> (BackupChecked, Content?) {
            (BackupChecked(snapshot: statusTime, at: at, result: BackupChecked.failure, finding: text, findingCode: code), nil)
        }
        let parent = String(folder.split(separator: "/", omittingEmptySubsequences: false).dropLast().joined(separator: "/"))
        let target = (parent.isEmpty ? "." : parent) + "/" + checkPrefix + Posix.filename(folder)
        do {
            // Before: snapshot.json and every file against size and SHA-256 (like `restore`)
            let snapshot: Status
            do { snapshot = try check(folder) } catch let f as Problem {
                if case let .checksum(n) = f { return failure("checksum", "checksum of \(n) does not match; the backup is damaged") }
                return failure(Posix.info(folder + "/" + statusFile) == nil ? "no_backup" : "unreadable", "snapshot not readable: \(Self.withoutPath(f.description, folder))")
            }
            statusTime = snapshot.time
            guard snapshot.schema <= Catalog.schemaVersion else { return failure("schema_new", Problem.new(snapshot.schema).description) }
            try? deleteRecursive(target)
            defer { try? deleteRecursive(target) }
            let w = try restore(from: folder, data: target, now: now)
            // After: the same bytes in the restored directory
            for e in snapshot.files where w.files.contains(e.name) {
                guard Posix.info(target + "/" + e.name).map({ Int64($0.size) }) == e.bytes, try sum(target + "/" + e.name) == e.sha256 else {
                    return failure("checksum", "\(e.name) arrived differently on restore (size or checksum)")
                }
            }
            let content: Content
            do { content = try contentCount(target) } catch {
                return failure("unreadable", "not readable after restore: \(Self.withoutPath(String(describing: error), target))")
            }
            if let expected = snapshot.content, expected != content {
                return failure("incomplete", "something is missing after restore: backed up \(expected.text), restored \(content.text)")
            }
            let n = w.files.count
            let text = "restored and checked: \(n) files, checksums equal, databases readable"
                + (snapshot.content == nil ? " (snapshot without counts, older than server session 44)" : ", content complete")
            return (BackupChecked(snapshot: snapshot.time, at: at, result: BackupChecked.ok, finding: text), content)
        } catch {
            return failure("error", "dry run failed: \(Self.withoutPath(String(describing: error), target))")
        }
    }

    /// Removes paths from messages (`/health` is readable without a token).
    static func withoutPath(_ text: String, _ path: String) -> String {
        text.split(separator: path + "/", omittingEmptySubsequences: false).joined()
            .split(separator: path, omittingEmptySubsequences: false).joined()
    }

    /// Last finding from the data directory (survives restarts).
    static func checkedRead(data: String) -> BackupChecked? {
        Posix.readFile(LegacyV1.readPath(data + "/" + checkedFile), atMost: 1 << 16).flatMap { try? WireProtocol.decoder.decode(BackupChecked.self, from: LegacyV1.storedData(Data($0))) }
    }

    static func checkedWrite(_ g: BackupChecked, data: String) throws {
        let part = data + "/" + checkedFile + ".part"
        try writeFile(Array(try WireProtocol.encoder.encode(g)), part)
        try Posix.renameItem(part, data + "/" + checkedFile)
    }
}
