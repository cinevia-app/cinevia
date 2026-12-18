import CineviaProtocol

/// Lists per account (`/lists/{list}`): table `list_item` with list, account (`ger-<n>` or
/// `tok-<n>`, `Lists.account`), title and time. Deleted titles drop out, merged ones
/// move along (list cleanup, `createTogether`); `listRemove(account:)` clears out removed devices
/// and tokens.
extension Catalog {
    enum ListSet: Sendable, Equatable {
        case saved(ListItem, new: Bool)
        case titleMissing
    }

    /// Title numbers of an account's list (for `watchlisted` in `GET /titles`).
    func listTitle(_ list: String, account: String) throws -> Set<Int64> {
        try db.withLock {
            let s = try db.instruction("SELECT title FROM list_item WHERE list = ? AND account = ?")
            s.bindTo(1, list); s.bindTo(2, account)
            var r = Set<Int64>()
            while try s.line() { r.insert(s.number(0)) }
            return r
        }
    }

    func listItem(_ list: String, account: String, title: Int64) throws -> ListItem? {
        try db.withLock {
            let s = try db.instruction("SELECT added FROM list_item WHERE list = ? AND account = ? AND title = ?")
            s.bindTo(1, list); s.bindTo(2, account); s.bindTo(3, title)
            return try s.line() ? ListItem(titleId: Self.titleId(title), list: list, addedAt: TimeFormat.iso(s.number(0))) : nil
        }
    }

    /// Most recent first, with the short form of the title; `total` across all pages.
    /// `without`: titles the profile does not see (age rating); they stay stored but are missing from the list.
    func listItems(_ list: String, account: String, without: Set<Int64> = [], limit: Int, fromPoint: Int, reachable: [String: Bool], language: String) throws -> (items: [ListItem], total: Int) {
        try db.withLock {
            let s = try db.instruction("SELECT title, added FROM list_item WHERE list = ? AND account = ? ORDER BY added DESC, title DESC")
            s.bindTo(1, list); s.bindTo(2, account)
            var all: [(Int64, Int64)] = []
            while try s.line() { if !without.contains(s.number(0)) { all.append((s.number(0), s.number(1))) } }
            let lines = Dictionary(try lines().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let jobs = try openVideoJobs()
            let r = all.dropFirst(fromPoint).prefix(limit).map { t, time in
                var short = lines[t].map { Self.short($0, reachable: reachable, language: language, jobs: jobs) }
                short?.watchlisted = list == Lists.watchlist ? true : nil
                return ListItem(titleId: Self.titleId(t), list: list, addedAt: TimeFormat.iso(time), title: short)
            }
            return (Array(r), all.count)
        }
    }

    /// Add (idempotent: a title already contained keeps its time).
    func listAdd(_ list: String, account: String, title: Int64, now: Int64) throws -> ListSet {
        let e: ListSet = try db.withLock {
            try db.transaction {
                let t = try db.instruction("SELECT 1 FROM title WHERE id = ?")
                t.bindTo(1, title)
                guard try t.line() else { return .titleMissing }
                let s = try db.instruction("INSERT OR IGNORE INTO list_item (list, account, title, added) VALUES (?, ?, ?, ?)")
                s.bindTo(1, list); s.bindTo(2, account); s.bindTo(3, title); s.bindTo(4, now)
                try s.done()
                let new = db.changedLines > 0
                let z = try db.instruction("SELECT added FROM list_item WHERE list = ? AND account = ? AND title = ?")
                z.bindTo(1, list); z.bindTo(2, account); z.bindTo(3, title)
                let time = try z.line() ? z.number(0) : now
                return .saved(ListItem(titleId: Self.titleId(title), list: list, addedAt: TimeFormat.iso(time)), new: new)
            }
        }
        if case .saved(_, true) = e { listReported(list, account: account, title: title, contained: true) }
        return e
    }

    /// true if the title was on the list.
    func listRemove(_ list: String, account: String, title: Int64) throws -> Bool {
        let method: Bool = try db.withLock {
            let s = try db.instruction("DELETE FROM list_item WHERE list = ? AND account = ? AND title = ?")
            s.bindTo(1, list); s.bindTo(2, account); s.bindTo(3, title)
            try s.done()
            return db.changedLines > 0
        }
        if method { listReported(list, account: account, title: title, contained: false) }
        return method
    }

    /// All lists of an account (device unpaired and removed, token revoked). Number of items.
    @discardableResult
    func listRemove(account: String) throws -> Int {
        try db.withLock {
            let s = try db.instruction("DELETE FROM list_item WHERE account = ?")
            s.bindTo(1, account)
            try s.done()
            return db.changedLines
        }
    }

    /// Keep only items of these accounts (startup: devices and tokens from access). Number of removed items.
    func listKeep(accounts: Set<String>) throws -> Int {
        try db.withLock {
            let s = try db.instruction("SELECT DISTINCT account FROM list_item")
            var method: [String] = []
            while try s.line() { if !accounts.contains(s.text(0)) { method.append(s.text(0)) } }
            var n = 0
            let d = try db.instruction("DELETE FROM list_item WHERE account = ?")
            for k in method { d.reset(); d.bindTo(1, k); try d.done(); n += db.changedLines }
            return n
        }
    }

    private func listReported(_ list: String, account: String, title: Int64, contained: Bool) {
        if let d = try? JSONValue.off(ListChanged(list: list, titleId: Self.titleId(title), contained: contained, account: account)).object {
            events?.sendMessage(.listChanged, d)
        }
    }
}
