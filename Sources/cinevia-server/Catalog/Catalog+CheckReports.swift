import CineviaProtocol

/// Check reports per title (docs/test-bench.md): the newest per variant, model, software and
/// version. Table `check_report`; `Title.last_check` is the newest overall.
extension Catalog {
    enum CheckReportMessage: Equatable {
        case new(CheckReport), replaced(CheckReport), invalid(Message), notFound
    }

    static func checkReportId(_ n: Int64) -> String { "pb-\(n)" }

    func checkReportTable() throws {
        try db.run("""
            CREATE TABLE IF NOT EXISTS check_report (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title INTEGER NOT NULL,
                key TEXT NOT NULL,
                checked_at TEXT NOT NULL,
                report TEXT NOT NULL,
                UNIQUE (title, key)
            )
            """)
    }

    /// Without lock. Newest first.
    func checkReportsRaw(_ n: Int64) throws -> [CheckReport] {
        let s = try db.instruction("SELECT id, report FROM check_report WHERE title = ? ORDER BY checked_at DESC, id DESC")
        s.bindTo(1, n)
        var r: [CheckReport] = []
        while try s.line() {
            var b = try Self.fromJSON(CheckReport.self, s.text(1))
            b.id = Self.checkReportId(s.number(0))
            b.titleId = Self.titleId(n)
            r.append(b)
        }
        return r
    }

    /// nil if the title does not exist.
    func checkReports(_ n: Int64, model: String? = nil, fileId: String? = nil) throws -> [CheckReport]? {
        try db.withLock {
            guard try titleRaw(n) != nil else { return nil }
            return try checkReportsRaw(n).filter { (model == nil || $0.device.model == model) && (fileId == nil || $0.fileId == fileId) }
        }
    }

    func checkReportReport(_ n: Int64, _ intake: CheckReport, now: Int64 = Posix.now) throws -> CheckReportMessage {
        let r: CheckReportMessage = try db.withLock {
            try db.transaction {
                guard try titleRaw(n) != nil else { return .notFound }
                guard let f = AccessGrant.number(intake.fileId, prefix: "dat-"),
                      try db.texts("SELECT title FROM variant WHERE id = ?", String(f)).first == String(n) else {
                    return .invalid(Message("file_not_from_title", ["file_id": .text(intake.fileId), "title_id": .text(Self.titleId(n))]))
                }
                if let w = intake.conflictMessage { return .invalid(w) }
                var b = intake
                b.id = nil
                b.titleId = nil
                let old = try db.instruction("SELECT id FROM check_report WHERE title = ? AND key = ?")
                old.bindTo(1, n); old.bindTo(2, b.key)
                let present: Int64? = try old.line() ? old.number(0) : nil
                let s = try db.instruction("INSERT OR REPLACE INTO check_report (id, title, key, checked_at, report) VALUES (?, ?, ?, ?, ?)")
                s.bindTo(1, present); s.bindTo(2, n); s.bindTo(3, b.key); s.bindTo(4, b.checkedAt); s.bindTo(5, try Self.json(b))
                try s.done()
                b.id = Self.checkReportId(present ?? db.lastLine)
                b.titleId = Self.titleId(n)
                let v = try db.instruction("UPDATE title SET version = version + 1, changed = ? WHERE id = ?")
                v.bindTo(1, now); v.bindTo(2, n)
                try v.done()
                return present == nil ? .new(b) : .replaced(b)
            }
        }
        switch r {
        case .new, .replaced:
            forget(title: [n])
            events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(n))])
        default: break
        }
        return r
    }
}
