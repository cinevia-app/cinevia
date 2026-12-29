import CineviaProtocol
import Foundation

/// Lossless migration of databases written before 2.0.0 (German table, column and value names) to the
/// current names. Runs when a database is opened, before any `CREATE TABLE IF NOT EXISTS`; a database that
/// has no old names is not touched.
extension LegacyV1 {
    /// Columns of the `meta` table.
    static let metaColumns = ["schluessel": "key", "wert": "value"]   // wire-compat for app build 18, remove after 2.0.0

    /// Stored values that never were on the wire.
    static let storedValues: [String: String] = [
        "umgewandelt": "converted",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Columns holding one enum value (or a comma list of them), current names.
    static let enumColumns: [(table: String, column: String)] = [
        ("title", "kind"), ("job", "kind"), ("job", "status"), ("job", "result_target"), ("variant", "role"),
        ("variant", "kind"), ("variant", "label"), ("token", "permissions"), ("device", "kind"), ("logo", "kind"),
        ("list_item", "list"), ("list_store", "list"), ("file", "tech_status"), ("lookup", "snapshot"),
        ("series_lookup", "snapshot"), ("metadata", "snapshot"),
        ("backdrop_image", "approval"), ("fetch", "status"), ("fetch", "type"),
    ]

    /// Columns holding JSON, current names.
    static let jsonColumns: [(table: String, column: String)] = [
        ("title", "identity"), ("variant", "tech"), ("job", "creation"), ("job", "message_values"), ("job", "result_info"),
        ("metadata", "data"), ("lookup", "candidates"), ("series_lookup", "candidate"), ("companion_audio", "tech"),
        ("companion_audio", "snapshot"), ("companion_audio", "check_result"), ("check_report", "report"),
    ]

    /// JSON keys whose string values are free text (never translated as enum values).
    static let freeText: Set<String> = [
        "title", "original_title", "name", "path", "description", "overview", "text", "message", "hint", "role",
        "label", "series", "tagline", "character", "comment", "reason", "detail", "url", "address",
    ]

    /// Translates `db` in place when it still has old names. Returns whether anything changed.
    @discardableResult
    static func migrateDatabase(_ db: Database) throws -> Bool {
        let present = Set(try db.texts("SELECT name FROM sqlite_master WHERE type = 'table' AND name <> ?", ""))
        let oldTables = present.filter { tables[$0] != nil && !present.contains(tables[$0]!) }
        let metaOld = try present.contains("meta") && (db.texts("SELECT name FROM pragma_table_info(?)", "meta")).contains("schluessel")   // wire-compat for app build 18, remove after 2.0.0
        guard !oldTables.isEmpty || metaOld else { return false }
        try db.run("PRAGMA legacy_alter_table = OFF")
        try db.transaction {
            for t in oldTables.sorted() { try db.run("ALTER TABLE \(t) RENAME TO \(tables[t]!)") }
            let now = Set(try db.texts("SELECT name FROM sqlite_master WHERE type = 'table' AND name <> ?", ""))
            var renames = columns
            renames["meta"] = metaColumns
            for (t, cols) in renames where now.contains(t) {
                let have = Set(try db.texts("SELECT name FROM pragma_table_info(?)", t))
                for (old, new) in cols.sorted(by: { $0.key < $1.key }) where have.contains(old) && !have.contains(new) {
                    try db.run("ALTER TABLE \(t) RENAME COLUMN \(old) TO \(new)")
                }
            }
            // Old index names: the code creates the current ones again.
            for i in try db.texts("SELECT name FROM sqlite_master WHERE type = 'index' AND sql IS NOT NULL AND name <> ?", "") {
                try db.run("DROP INDEX IF EXISTS \(i)")
            }
            if now.contains("meta") {
                for (old, new) in metaKeys { try update(db, "meta", "key", old, new) }
            }
            let enumMap = values.merging(storedValues) { a, _ in a }
            // A database from an early version lacks columns that were added later; `Catalog` creates them after this.
            var have: [String: Set<String>] = [:]
            for t in now { have[t] = Set(try db.texts("SELECT name FROM pragma_table_info(?)", t)) }
            func has(_ t: String, _ c: String) -> Bool { have[t]?.contains(c) ?? false }
            for (t, c) in enumColumns where has(t, c) {
                for v in try db.texts("SELECT DISTINCT \(c) FROM \(t) WHERE \(c) IS NOT NULL AND \(c) <> ?", "") {
                    let n = v.split(separator: ",", omittingEmptySubsequences: false)
                        .map { enumMap[String($0)] ?? String($0) }.joined(separator: ",")
                    if n != v { try update(db, t, c, v, n) }
                }
            }
            if has("job", "message_code") {
                for (old, new) in messageCodes { try update(db, "job", "message_code", old, new) }
            }
            for (t, c) in jsonColumns where has(t, c) {
                try translateJSONColumn(db, t, c)
            }
        }
        return true
    }

    /// `companion_audio.snapshot` is JSON, but 2.0.0 and 2.0.1 migrated it like a plain value: the old keys stayed, the
    /// rows were unreadable and finished companion audio was silently not offered. Repairs databases that went
    /// through such a migration; runs on every open and only touches rows that still have the old keys.
    static func migrateCompanionAudioSnapshots(_ db: Database) throws {
        guard try !db.texts("SELECT name FROM pragma_table_info(?) WHERE name = 'snapshot'", "companion_audio").isEmpty else { return }
        try translateJSONColumn(db, "companion_audio", "snapshot")
    }

    /// Old DVD title name (`titel-3`) -> current one (`title-3`); nil for every other name.
    static func dvdTitleName(_ s: String) -> String? {
        guard s.hasPrefix(dvdTitlePrefix), s.count > dvdTitlePrefix.count, s.dropFirst(dvdTitlePrefix.count).allSatisfy(\.isNumber) else { return nil }
        return "title-" + s.dropFirst(dvdTitlePrefix.count)
    }

    /// Current DVD title name -> the v1 one (`title-3` -> `titel-3`); nil for every other text.
    static func v1DVDTitleName(_ s: String) -> String? {
        guard s.hasPrefix("title-"), s.count > 6, s.dropFirst(6).allSatisfy(\.isNumber) else { return nil }
        return dvdTitlePrefix + s.dropFirst(6)
    }

    static let dvdTitlePrefix = "titel-"   // wire-compat for app build 18, remove after 2.0.0

    /// DVD title names written before 2.0 (`titel-3`): the `variant.playlist` column and every JSON column; runs
    /// on every open and only touches rows that still contain the old name.
    static func migrateDVDTitleNames(_ db: Database) throws {
        let present = Set(try db.texts("SELECT name FROM sqlite_master WHERE type = 'table' AND name <> ?", ""))
        if present.contains("variant"), Set(try db.texts("SELECT name FROM pragma_table_info(?)", "variant")).contains("playlist") {
            for old in try db.texts("SELECT DISTINCT playlist FROM variant WHERE playlist LIKE ? || '%'", dvdTitlePrefix) {
                if let new = dvdTitleName(old) { try update(db, "variant", "playlist", old, new) }
            }
        }
        for (t, c) in jsonColumns where present.contains(t) {
            guard Set(try db.texts("SELECT name FROM pragma_table_info(?)", t)).contains(c) else { continue }
            let s = try db.instruction("SELECT rowid, \(c) FROM \(t) WHERE \(c) LIKE '%' || ? || '%'", withoutPrework: true)
            s.bindTo(1, "\"" + dvdTitlePrefix)
            var changes: [(Int64, String)] = []
            while try s.line() {
                guard let v = try? JSONValue.readInto(Data(s.text(1).utf8)) else { continue }
                let n = dvdTitleNames(v)
                if n != v, let text = try? n.jsonText(pretty: false) { changes.append((s.number(0), text)) }
            }
            for (id, text) in changes {
                let u = try db.instruction("UPDATE \(t) SET \(c) = ? WHERE rowid = ?", withoutPrework: true)
                u.bindTo(1, text)
                u.bindTo(2, id)
                try u.done()
            }
        }
    }

    /// Every text in `v` that is exactly an old DVD title name, to the current one.
    static func dvdTitleNames(_ v: JSONValue) -> JSONValue {
        switch v {
        case .object(let o): return .object(o.mapValues(dvdTitleNames))
        case .list(let l): return .list(l.map(dvdTitleNames))
        case .text(let s): return dvdTitleName(s).map { .text($0) } ?? v
        default: return v
        }
    }

    static func update(_ db: Database, _ table: String, _ column: String, _ old: String, _ new: String) throws {
        let s = try db.instruction("UPDATE \(table) SET \(column) = ? WHERE \(column) = ?", withoutPrework: true)
        s.bindTo(1, new)
        s.bindTo(2, old)
        try s.done()
    }

    static func translateJSONColumn(_ db: Database, _ table: String, _ column: String) throws {
        let s = try db.instruction("SELECT rowid, \(column) FROM \(table) WHERE \(column) IS NOT NULL", withoutPrework: true)
        var changes: [(Int64, String)] = []
        while try s.line() {
            let raw = s.text(1)
            guard let v = try? JSONValue.readInto(Data(raw.utf8)) else { continue }
            let n = storedJSON(v)
            if n != v, let text = try? n.jsonText(pretty: false) { changes.append((s.number(0), text)) }
        }
        for (id, text) in changes {
            let u = try db.instruction("UPDATE \(table) SET \(column) = ? WHERE rowid = ?", withoutPrework: true)
            u.bindTo(1, text)
            u.bindTo(2, id)
            try u.done()
        }
    }

    /// Stored JSON (database columns, settings, sidecars, export): old keys and enum values to current ones.
    static func storedJSON(_ v: JSONValue, key parent: String? = nil) -> JSONValue {
        switch v {
        case .object(let o):
            var r: [String: JSONValue] = [:]
            for (k, x) in o {
                let n = storedKeys[k] ?? key(k, keys)
                r[n] = storedJSON(x, key: n)
            }
            return .object(r)
        case .list(let l):
            return .list(l.map { storedJSON($0, key: parent) })
        case .text(let s):
            if let t = dvdTitleName(s) { return .text(t) }   // DVD title name (tech, sidecar `playlist`, disc pieces)
            if let p = parent, freeText.contains(p) { return v }
            return .text(values[s] ?? storedValues[s] ?? s)
        default:
            return v
        }
    }
}
