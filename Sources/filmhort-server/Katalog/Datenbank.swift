import CSQLite
import NIOConcurrencyHelpers

/// Duenne Huelle um eine SQLite-Verbindung. Alle Zugriffe laufen unter `sperre`; wer mehrere
/// Schritte zusammenhaengend braucht (Transaktion), nimmt `mitSperre`.
final class Datenbank: @unchecked Sendable {
    private let db: OpaquePointer
    private let sperre = NIOLock()
    /// Groesse einer Seite (fuer `geschriebeneBytes`).
    private var seite = 4096
    /// Vor jeder Anweisung, deren SQL eines der Muster enthaelt (`FROM fortschritt` ...), laeuft `arbeit` (unter der
    /// Sperre, nicht verschachtelt). Der Katalog sichert damit ausstehende Wiedergabestaende, bevor jemand die
    /// Tabelle liest oder aendert (Katalog+Fortschritt.swift); so muss keine Abfrage daran denken.
    struct Vorarbeit { var muster: [String]; var arbeit: () throws -> Void }
    var vorarbeit: Vorarbeit?
    private var inVorarbeit = false

    private func vorher(_ sql: String) throws {
        guard let v = vorarbeit, !inVorarbeit, v.muster.contains(where: { sql.contains($0) }) else { return }
        inVorarbeit = true
        defer { inVorarbeit = false }
        try v.arbeit()
    }

    /// Laeuft gerade eine Transaktion auf dieser Verbindung?
    var inTransaktion: Bool { sqlite3_get_autocommit(db) == 0 }

    init(pfad: String) throws {
        var h: OpaquePointer?
        let r = sqlite3_open_v2(pfad, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard r == SQLITE_OK, let h else {
            let meldung = h.map { String(cString: sqlite3_errmsg($0)) } ?? "Fehler \(r)"
            if let h { sqlite3_close(h) }
            throw KatalogFehler.sqlite("oeffnen \(pfad): \(meldung)")
        }
        db = h
        sqlite3_busy_timeout(db, 5000)   // ein zweiter Prozess (Befehl `token`) schreibt kurz mit
        try ausfuehren("PRAGMA journal_mode=WAL")
        try ausfuehren("PRAGMA synchronous=NORMAL")
        try ausfuehren("CREATE TABLE IF NOT EXISTS meta (schluessel TEXT PRIMARY KEY, wert TEXT NOT NULL)")
        if let s = try? anweisung("PRAGMA page_size"), (try? s.zeile()) == true { seite = max(512, Int(s.zahl(0))) }
    }

    /// Seit dem Oeffnen in die Datei geschriebene Seiten (im WAL-Modus: in das WAL) als Bytes und als Anzahl
    /// (`SQLITE_DBSTATUS_CACHE_WRITE`). Der Checkpoint, der geaenderte Seiten spaeter noch einmal in die Datenbank
    /// schreibt, zaehlt nicht mit. Fuer `filmhort_schreib_*` (Server-Sitzung 42).
    func geschrieben() -> (bytes: UInt64, seiten: UInt64) {
        var jetzt: Int32 = 0, hoch: Int32 = 0
        guard sqlite3_db_status(db, SQLITE_DBSTATUS_CACHE_WRITE, &jetzt, &hoch, 0) == SQLITE_OK, jetzt > 0 else { return (0, 0) }
        return (UInt64(jetzt) * UInt64(seite), UInt64(jetzt))
    }

    deinit { sqlite3_close(db) }

    /// Uebernimmt das WAL in die Datenbank (passiver Checkpoint: wartet auf niemanden, stoert keinen Leser), damit
    /// die naechste Schreibtransaktion das WAL von vorn beginnt. SQLite tut das nach einem Commit von selbst, aber
    /// nicht, wenn auf derselben Verbindung noch eine Abfrage offen ist; schreibt eine Stelle immer so, waechst das
    /// WAL ohne Ende (Lauf 63: `zugang.sqlite-wal`). Der Server ruft dies stuendlich. Ergebnis: Saetze im WAL und wie
    /// viele davon uebernommen sind; nil, wenn SQLite ablehnt (Transaktion offen).
    @discardableResult
    func walUebernehmen() -> (saetze: Int, uebernommen: Int)? {
        mitSperre {
            var saetze: Int32 = 0, uebernommen: Int32 = 0
            guard sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, &saetze, &uebernommen) == SQLITE_OK else { return nil }
            return (Int(saetze), Int(uebernommen))
        }
    }

    func mitSperre<T>(_ arbeit: () throws -> T) rethrows -> T { try sperre.withLock(arbeit) }

    // MARK: Ohne Sperre (innerhalb von mitSperre aufrufen)

    func ausfuehren(_ sql: String) throws {
        try vorher(sql)
        var meldung: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &meldung) == SQLITE_OK else {
            let m = meldung.map { String(cString: $0) } ?? "?"
            sqlite3_free(meldung)
            throw KatalogFehler.sqlite(m)
        }
    }

    func transaktion<T>(_ arbeit: () throws -> T) throws -> T {
        try ausfuehren("BEGIN IMMEDIATE")
        do {
            let r = try arbeit()
            try ausfuehren("COMMIT")
            return r
        } catch {
            try? ausfuehren("ROLLBACK")
            throw error
        }
    }

    /// `ohneVorarbeit`: fuer Abfragen, denen ein bis zu einer Minute alter Stand reicht (Reihenfolge der Auftraege).
    func anweisung(_ sql: String, ohneVorarbeit: Bool = false) throws -> Anweisung {
        if !ohneVorarbeit { try vorher(sql) }
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw fehler(sql) }
        return Anweisung(s: s, db: self)
    }

    /// Baut eine Tabelle mit `id INTEGER PRIMARY KEY` auf `AUTOINCREMENT` um, damit SQLite die ID
    /// einer geloeschten Zeile nicht neu vergibt (protokoll/abgleich.md Zeile 18). Die Zeilen
    /// behalten ihre IDs; `sqlite_sequence` steht danach auf der hoechsten. Indizes der Tabelle
    /// gehen mit und werden aus `sqlite_master` neu angelegt. Ohne Sperre, in einer Transaktion.
    func mitAutoincrement(_ tabelle: String) throws {
        guard let sql = try texte("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", tabelle).first else { return }
        guard !sql.uppercased().contains("AUTOINCREMENT") else { return }
        // ohne range(of:): unter Linux gibt es nur FoundationEssentials
        guard sql.contains("id INTEGER PRIMARY KEY") else { throw fehler("\(tabelle): keine id-Spalte") }
        let neu = sql.replacing("id INTEGER PRIMARY KEY", with: "id INTEGER PRIMARY KEY AUTOINCREMENT", maxReplacements: 1)
            .replacing(tabelle, with: "\(tabelle)_neu", maxReplacements: 1)
        let indizes = try texte("SELECT sql FROM sqlite_master WHERE type = 'index' AND tbl_name = ? AND sql IS NOT NULL", tabelle)
        try ausfuehren("""
            \(neu);
            INSERT INTO \(tabelle)_neu SELECT * FROM \(tabelle);
            DROP TABLE \(tabelle);
            ALTER TABLE \(tabelle)_neu RENAME TO \(tabelle);
            """)
        for i in indizes { try ausfuehren(i) }
    }

    /// Erste Spalte aller Zeilen; die Anweisung ist danach abgeschlossen (sonst sperrt sie DROP TABLE).
    func texte(_ sql: String, _ wert: String) throws -> [String] {
        let s = try anweisung(sql)
        s.binde(1, wert)
        var r: [String] = []
        while try s.zeile() { r.append(s.text(0)) }
        return r
    }

    var geaenderteZeilen: Int { Int(sqlite3_changes(db)) }
    var letzteZeile: Int64 { sqlite3_last_insert_rowid(db) }

    func fehler(_ was: String) -> KatalogFehler {
        .sqlite("\(was): \(String(cString: sqlite3_errmsg(db)))")
    }

    // MARK: Schluessel/Wert

    func meta(_ schluessel: String) throws -> String? {
        try mitSperre {
            let s = try anweisung("SELECT wert FROM meta WHERE schluessel = ?")
            s.binde(1, schluessel)
            return try s.zeile() ? s.text(0) : nil
        }
    }

    /// Setzt den Wert nur, wenn es noch keinen gibt, und liefert den gueltigen.
    func metaEinmal(_ schluessel: String, _ neu: () throws -> String) throws -> String {
        try mitSperre {
            let s = try anweisung("INSERT OR IGNORE INTO meta VALUES (?, ?)")
            s.binde(1, schluessel); s.binde(2, try neu())
            try s.fertig()
            let l = try anweisung("SELECT wert FROM meta WHERE schluessel = ?")
            l.binde(1, schluessel)
            guard try l.zeile() else { throw fehler("meta \(schluessel)") }
            return l.text(0)
        }
    }
}

/// Vorbereitete Anweisung; wird beim Freigeben abgeschlossen.
final class Anweisung {
    let s: OpaquePointer
    private let db: Datenbank

    init(s: OpaquePointer, db: Datenbank) { self.s = s; self.db = db }
    deinit { sqlite3_finalize(s) }

    func zuruecksetzen() { sqlite3_reset(s); sqlite3_clear_bindings(s) }

    func binde(_ i: Int32, _ t: String) {
        sqlite3_bind_text(s, i, t, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    func binde(_ i: Int32, _ z: Int64) { sqlite3_bind_int64(s, i, z) }
    func binde(_ i: Int32, _ t: String?) {
        if let t { binde(i, t) } else { sqlite3_bind_null(s, i) }
    }
    func binde(_ i: Int32, _ d: Double?) {
        if let d { sqlite3_bind_double(s, i, d) } else { sqlite3_bind_null(s, i) }
    }
    func binde(_ i: Int32, _ z: Int64?) {
        if let z { sqlite3_bind_int64(s, i, z) } else { sqlite3_bind_null(s, i) }
    }
    /// Bytes als BLOB (Vorschaubilder).
    func binde(_ i: Int32, bytes b: [UInt8]) {
        b.withUnsafeBytes { p in
            _ = sqlite3_bind_blob(s, i, p.baseAddress, Int32(p.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }

    /// Naechste Zeile; false am Ende.
    func zeile() throws -> Bool {
        switch sqlite3_step(s) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw db.fehler("Abfrage")
        }
    }

    /// Fuer Anweisungen ohne Ergebnis.
    func fertig() throws {
        guard sqlite3_step(s) == SQLITE_DONE else { throw db.fehler("Schritt") }
    }

    func zahl(_ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
    func zahlOderNil(_ i: Int32) -> Int64? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : sqlite3_column_int64(s, i) }
    func text(_ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    func textOderNil(_ i: Int32) -> String? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : text(i) }
    func bytes(_ i: Int32) -> [UInt8] {
        let n = Int(sqlite3_column_bytes(s, i))
        guard n > 0, let p = sqlite3_column_blob(s, i) else { return [] }
        return Array(UnsafeRawBufferPointer(start: p, count: n))
    }
    func kommazahlOderNil(_ i: Int32) -> Double? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : sqlite3_column_double(s, i) }
}
