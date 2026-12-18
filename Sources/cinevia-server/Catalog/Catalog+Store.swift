import CineviaProtocol

// MARK: Store of removed titles (server session 62, job 56 item 3)
//
// When a source moves to another disk, the server often first sees the files disappear and later
// reappear elsewhere: moved before the new disk was a source; the source replaced in the configuration; the folder
// in transit for days. It detects the move via the header checksum (Catalog+Move) only as long as the old row is still in the
// catalog. Once it was gone, it created the title anew from the sidecar: new identifier, progress and watchlist
// lost (on the Pi 12 to 14 Nov 2026: 25 disc image folders, 99 titles with new identifiers).
//
// Therefore a title that leaves the catalog with its last file goes into the store: identifier, name, progress
// and watchlist. If a sidecar later names this identifier with the same name, the title is recreated with the same identifier
// and gets progress and watchlist back. A sidecar of a foreign server does not hit the store
// (identifier and name must match) and gets a new identifier as before. Entries older than `storeDays` go.
extension Catalog {
    /// A removed title stays in the store this long.
    static let storeDays: Int64 = 365

    /// Without lock, on opening.
    func storeTables() throws {
        try db.run("""
            CREATE TABLE IF NOT EXISTS title_store (
                title INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                created INTEGER NOT NULL,
                removed INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS title_store_removed ON title_store (removed);
            CREATE TABLE IF NOT EXISTS progress_store (
                profile INTEGER NOT NULL,
                title INTEGER NOT NULL,
                position REAL NOT NULL,
                duration REAL,
                watched INTEGER NOT NULL,
                changed INTEGER NOT NULL,
                device INTEGER,
                PRIMARY KEY (profile, title)
            );
            CREATE INDEX IF NOT EXISTS progress_store_title ON progress_store (title);
            CREATE TABLE IF NOT EXISTS list_store (
                list TEXT NOT NULL,
                account TEXT NOT NULL,
                title INTEGER NOT NULL,
                added INTEGER NOT NULL,
                PRIMARY KEY (list, account, title)
            );
            CREATE INDEX IF NOT EXISTS list_store_title ON list_store (title);
            """)
    }

    /// Without lock, in the transaction of the cleanup, before the titles without a variant are deleted: store them with
    /// progress and watchlist. At the same time clears entries older than `storeDays` from the store.
    func titleStore(now: Int64 = Posix.now) throws {
        let old = try db.instruction("DELETE FROM title_store WHERE removed < ?")
        old.bindTo(1, now - Self.storeDays * 86400)
        try old.done()
        let t = try db.instruction("""
            INSERT OR REPLACE INTO title_store (title, name, created, removed)
            SELECT id, coalesce(json_extract(identity, '$.title'), ''), created, ? FROM title WHERE id NOT IN (SELECT title FROM variant)
            """)
        t.bindTo(1, now)
        try t.done()
        try db.run("""
            INSERT OR REPLACE INTO progress_store (profile, title, position, duration, watched, changed, device)
            SELECT profile, title, position, duration, watched, changed, device FROM progress WHERE title NOT IN (SELECT title FROM variant);
            INSERT OR REPLACE INTO list_store (list, account, title, added)
            SELECT list, account, title, added FROM list_item WHERE title NOT IN (SELECT title FROM variant);
            DELETE FROM progress_store WHERE title NOT IN (SELECT title FROM title_store);
            DELETE FROM list_store WHERE title NOT IN (SELECT title FROM title_store)
            """)
    }

    /// Without lock, in the follow-up transaction: if the title `n` with the name `name` is in the store (and
    /// is not in the catalog), it is recreated with the same identifier and the identity `i`, with progress and
    /// watchlist from back then. The variant from back then no longer exists; the progress applies to the title.
    func titleFromStore(_ n: Int64, name: String, kind: TitleKind, _ i: Identity, now: Int64) throws -> Bool {
        let s = try db.instruction("SELECT name, created FROM title_store WHERE title = ?")
        s.bindTo(1, n)
        guard try s.line(), s.text(0) == name else { return false }
        let created = s.number(1)
        let t = try db.instruction("INSERT INTO title (id, kind, identity, created, changed) VALUES (?, ?, ?, ?, ?)")
        t.bindTo(1, n); t.bindTo(2, kind.rawValue); t.bindTo(3, try Self.json(i)); t.bindTo(4, created); t.bindTo(5, now)
        try t.done()
        let f = try db.instruction("""
            INSERT OR IGNORE INTO progress (profile, title, variant, position, duration, watched, changed, device)
            SELECT profile, title, NULL, position, duration, watched, changed, device FROM progress_store WHERE title = ?
            """)
        f.bindTo(1, n)
        try f.done()
        let progress = db.changedLines
        let l = try db.instruction("""
            INSERT OR IGNORE INTO list_item (list, account, title, added)
            SELECT list, account, title, added FROM list_store WHERE title = ?
            """)
        l.bindTo(1, n)
        try l.done()
        let list = db.changedLines
        for table in ["title_store", "progress_store", "list_store"] {
            let d = try db.instruction("DELETE FROM \(table) WHERE title = ?")
            d.bindTo(1, n)
            try d.done()
        }
        logger.notice("\(Self.titleId(n)) (\(name)) is back: identifier kept\(progress > 0 ? ", progress restored" : "")\(list > 0 ? ", watchlist restored" : "")")
        return true
    }

    /// Number of titles in the store (tests, information).
    func storeCount() throws -> Int {
        try db.withLock {
            let s = try db.instruction("SELECT count(*) FROM title_store")
            return try s.line() ? Int(s.number(0)) : 0
        }
    }
}
