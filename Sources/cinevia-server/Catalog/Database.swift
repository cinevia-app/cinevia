import CSQLite
import NIOConcurrencyHelpers

/// Thin wrapper around a SQLite connection. All access runs under `lock`; whoever needs several
/// steps in one piece (transaction) uses `withLock`.
final class Database: @unchecked Sendable {
    private let db: OpaquePointer
    private let lock = NIOLock()
    /// Size of a page (for `written`).
    private var page = 4096
    /// Before every statement whose SQL contains one of the patterns (`FROM progress` ...), `work` runs (under the
    /// lock, not nested). The catalog uses this to save pending playback positions before anyone reads or changes the
    /// table (Catalog+PlaybackProgress.swift); this way no query has to remember it.
    struct Prework { var pattern: [String]; var work: () throws -> Void }
    var prework: Prework?
    private var inPrework = false

    private func before(_ sql: String) throws {
        guard let v = prework, !inPrework, v.pattern.contains(where: { sql.contains($0) }) else { return }
        inPrework = true
        defer { inPrework = false }
        try v.work()
    }

    /// Is a transaction currently running on this connection?
    var inTransaction: Bool { sqlite3_get_autocommit(db) == 0 }

    init(path: String) throws {
        var h: OpaquePointer?
        let r = sqlite3_open_v2(path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard r == SQLITE_OK, let h else {
            let message = h.map { String(cString: sqlite3_errmsg($0)) } ?? "error \(r)"
            if let h { sqlite3_close(h) }
            throw CatalogError.sqlite("open \(path): \(message)")
        }
        db = h
        sqlite3_busy_timeout(db, 5000)   // a second process (command `token`) writes briefly as well
        try run("PRAGMA journal_mode=WAL")
        try run("PRAGMA synchronous=NORMAL")
        try LegacyV1.migrateDatabase(self)
        try LegacyV1.migrateDVDTitleNames(self)
        try LegacyV1.migrateCompanionAudioSnapshots(self)
        try run("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        if let s = try? instruction("PRAGMA page_size"), (try? s.line()) == true { page = max(512, Int(s.number(0))) }
    }

    /// Pages written to the file since opening (in WAL mode: to the WAL), as bytes and as a count
    /// (`SQLITE_DBSTATUS_CACHE_WRITE`). The checkpoint that later writes changed pages into the database once more
    /// does not count. For `cinevia_write_*` (server session 42).
    func written() -> (bytes: UInt64, pages: UInt64) {
        var now: Int32 = 0, high: Int32 = 0
        guard sqlite3_db_status(db, SQLITE_DBSTATUS_CACHE_WRITE, &now, &high, 0) == SQLITE_OK, now > 0 else { return (0, 0) }
        return (UInt64(now) * UInt64(page), UInt64(now))
    }

    deinit { sqlite3_close(db) }

    /// Transfers the WAL into the database (passive checkpoint: waits for no one, disturbs no reader) so that
    /// the next write transaction starts the WAL from the beginning. SQLite does this by itself after a commit, but
    /// not while a query is still open on the same connection; if some code always writes that way, the
    /// WAL grows without end (run 63: `access.sqlite-wal`). The server calls this hourly. Result: records in the WAL and how
    /// many of them were transferred; nil if SQLite refuses (transaction open).
    @discardableResult
    func walAdopt() -> (records: Int, adopted: Int)? {
        withLock {
            var records: Int32 = 0, adopted: Int32 = 0
            guard sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, &records, &adopted) == SQLITE_OK else { return nil }
            return (Int(records), Int(adopted))
        }
    }

    func withLock<T>(_ work: () throws -> T) rethrows -> T { try lock.withLock(work) }

    // MARK: Without lock (call inside withLock)

    func run(_ sql: String) throws {
        try before(sql)
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            let m = message.map { String(cString: $0) } ?? "?"
            sqlite3_free(message)
            throw CatalogError.sqlite(m)
        }
    }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let r = try work()
            try run("COMMIT")
            return r
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    /// `withoutPrework`: for queries that can live with a state up to a minute old (order of the jobs).
    func instruction(_ sql: String, withoutPrework: Bool = false) throws -> Instruction {
        if !withoutPrework { try before(sql) }
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw failure(sql) }
        return Instruction(s: s, db: self)
    }

    /// Rebuilds a table with `id INTEGER PRIMARY KEY` to use `AUTOINCREMENT`, so that SQLite does not reassign the ID
    /// of a deleted row (protocol/reconciliation.md line 18). The rows
    /// keep their IDs; `sqlite_sequence` is afterwards at the highest. The table's indexes
    /// go along and are recreated from `sqlite_master`. Without lock, in a transaction.
    func withAutoincrement(_ table: String) throws {
        guard let sql = try texts("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", table).first else { return }
        guard !sql.uppercased().contains("AUTOINCREMENT") else { return }
        // without range(of:): on Linux there is only FoundationEssentials
        guard sql.contains("id INTEGER PRIMARY KEY") else { throw failure("\(table): no id column") }
        let new = sql.replacing("id INTEGER PRIMARY KEY", with: "id INTEGER PRIMARY KEY AUTOINCREMENT", maxReplacements: 1)
            .replacing(table, with: "\(table)_new", maxReplacements: 1)
        let indices = try texts("SELECT sql FROM sqlite_master WHERE type = 'index' AND tbl_name = ? AND sql IS NOT NULL", table)
        try run("""
            \(new);
            INSERT INTO \(table)_new SELECT * FROM \(table);
            DROP TABLE \(table);
            ALTER TABLE \(table)_new RENAME TO \(table);
            """)
        for i in indices { try run(i) }
    }

    /// First column of all rows; the statement is finished afterwards (otherwise it blocks DROP TABLE).
    func texts(_ sql: String, _ value: String) throws -> [String] {
        let s = try instruction(sql)
        s.bindTo(1, value)
        var r: [String] = []
        while try s.line() { r.append(s.text(0)) }
        return r
    }

    var changedLines: Int { Int(sqlite3_changes(db)) }
    var lastLine: Int64 { sqlite3_last_insert_rowid(db) }

    func failure(_ was: String) -> CatalogError {
        .sqlite("\(was): \(String(cString: sqlite3_errmsg(db)))")
    }

    // MARK: Key/value

    func meta(_ key: String) throws -> String? {
        try withLock {
            let s = try instruction("SELECT value FROM meta WHERE key = ?")
            s.bindTo(1, key)
            return try s.line() ? s.text(0) : nil
        }
    }

    /// Sets the value only if there is none yet, and returns the valid one.
    func metaOnce(_ key: String, _ new: () throws -> String) throws -> String {
        try withLock {
            let s = try instruction("INSERT OR IGNORE INTO meta VALUES (?, ?)")
            s.bindTo(1, key); s.bindTo(2, try new())
            try s.done()
            let l = try instruction("SELECT value FROM meta WHERE key = ?")
            l.bindTo(1, key)
            guard try l.line() else { throw failure("meta \(key)") }
            return l.text(0)
        }
    }
}

/// Prepared statement; finalized on release.
final class Instruction {
    let s: OpaquePointer
    private let db: Database

    init(s: OpaquePointer, db: Database) { self.s = s; self.db = db }
    deinit { sqlite3_finalize(s) }

    func reset() { sqlite3_reset(s); sqlite3_clear_bindings(s) }

    func bindTo(_ i: Int32, _ t: String) {
        sqlite3_bind_text(s, i, t, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    func bindTo(_ i: Int32, _ z: Int64) { sqlite3_bind_int64(s, i, z) }
    func bindTo(_ i: Int32, _ t: String?) {
        if let t { bindTo(i, t) } else { sqlite3_bind_null(s, i) }
    }
    func bindTo(_ i: Int32, _ d: Double?) {
        if let d { sqlite3_bind_double(s, i, d) } else { sqlite3_bind_null(s, i) }
    }
    func bindTo(_ i: Int32, _ z: Int64?) {
        if let z { sqlite3_bind_int64(s, i, z) } else { sqlite3_bind_null(s, i) }
    }
    /// Bytes as BLOB (thumbnails).
    func bindTo(_ i: Int32, bytes b: [UInt8]) {
        b.withUnsafeBytes { p in
            _ = sqlite3_bind_blob(s, i, p.baseAddress, Int32(p.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }

    /// Next row; false at the end.
    func line() throws -> Bool {
        switch sqlite3_step(s) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw db.failure("query")
        }
    }

    /// For statements without a result.
    func done() throws {
        guard sqlite3_step(s) == SQLITE_DONE else { throw db.failure("step") }
    }

    func number(_ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
    func numberOrNil(_ i: Int32) -> Int64? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : sqlite3_column_int64(s, i) }
    func text(_ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    func textOrNil(_ i: Int32) -> String? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : text(i) }
    func bytes(_ i: Int32) -> [UInt8] {
        let n = Int(sqlite3_column_bytes(s, i))
        guard n > 0, let p = sqlite3_column_blob(s, i) else { return [] }
        return Array(UnsafeRawBufferPointer(start: p, count: n))
    }
    func decimalOrNil(_ i: Int32) -> Double? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : sqlite3_column_double(s, i) }
}
