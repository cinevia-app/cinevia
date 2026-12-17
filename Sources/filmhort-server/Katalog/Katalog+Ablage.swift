import FilmhortProtokoll

// MARK: Ablage entfernter Titel (Server-Sitzung 62, Auftrag 56 Punkt 3)
//
// Zieht eine Quelle auf eine andere Platte, sieht der Server die Dateien oft erst verschwinden und spaeter woanders
// wieder auftauchen: verschoben, bevor die neue Platte Quelle war; die Quelle in der Konfiguration ersetzt; der Ordner
// tagelang unterwegs. Den Umzug ueber die Kopfsumme (Katalog+Umzug) erkennt er nur, solange die alte Zeile noch im
// Katalog steht. Ist sie weg, legte er den Titel aus der Sidecar neu an: neue Kennung, Fortschritt und Merkliste
// verloren (am Pi 12. bis 14.11.2026: 25 Abbild-Ordner, 99 Titel mit neuen Kennungen).
//
// Deshalb kommt ein Titel, der mit seiner letzten Datei aus dem Katalog geht, in die Ablage: Kennung, Name, Fortschritt
// und Merkliste. Nennt spaeter eine Sidecar diese Kennung mit demselben Namen, entsteht der Titel mit derselben Kennung
// wieder und bekommt Fortschritt und Merkliste zurueck. Eine Sidecar eines fremden Servers trifft die Ablage nicht
// (Kennung und Name muessen passen) und bekommt wie bisher eine neue Kennung. Eintraege aelter als `ablageTage` gehen.
extension Katalog {
    /// So lange bleibt ein entfernter Titel in der Ablage.
    static let ablageTage: Int64 = 365

    /// Ohne Sperre, beim Oeffnen.
    func ablageTabellen() throws {
        try db.ausfuehren("""
            CREATE TABLE IF NOT EXISTS titel_ablage (
                titel INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                angelegt INTEGER NOT NULL,
                entfernt INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS titel_ablage_entfernt ON titel_ablage (entfernt);
            CREATE TABLE IF NOT EXISTS fortschritt_ablage (
                profil INTEGER NOT NULL,
                titel INTEGER NOT NULL,
                position REAL NOT NULL,
                dauer REAL,
                gesehen INTEGER NOT NULL,
                geaendert INTEGER NOT NULL,
                geraet INTEGER,
                PRIMARY KEY (profil, titel)
            );
            CREATE INDEX IF NOT EXISTS fortschritt_ablage_titel ON fortschritt_ablage (titel);
            CREATE TABLE IF NOT EXISTS liste_ablage (
                liste TEXT NOT NULL,
                konto TEXT NOT NULL,
                titel INTEGER NOT NULL,
                hinzugefuegt INTEGER NOT NULL,
                PRIMARY KEY (liste, konto, titel)
            );
            CREATE INDEX IF NOT EXISTS liste_ablage_titel ON liste_ablage (titel);
            """)
    }

    /// Ohne Sperre, in der Transaktion des Abraeumens, bevor die Titel ohne Fassung geloescht werden: sie mit
    /// Fortschritt und Merkliste ablegen. Raeumt zugleich die Ablage von Eintraegen aelter als `ablageTage`.
    func titelAblegen(jetzt: Int64 = Posix.jetzt) throws {
        let alt = try db.anweisung("DELETE FROM titel_ablage WHERE entfernt < ?")
        alt.binde(1, jetzt - Self.ablageTage * 86400)
        try alt.fertig()
        let t = try db.anweisung("""
            INSERT OR REPLACE INTO titel_ablage (titel, name, angelegt, entfernt)
            SELECT id, coalesce(json_extract(identitaet, '$.titel'), ''), angelegt, ? FROM titel WHERE id NOT IN (SELECT titel FROM fassung)
            """)
        t.binde(1, jetzt)
        try t.fertig()
        try db.ausfuehren("""
            INSERT OR REPLACE INTO fortschritt_ablage (profil, titel, position, dauer, gesehen, geaendert, geraet)
            SELECT profil, titel, position, dauer, gesehen, geaendert, geraet FROM fortschritt WHERE titel NOT IN (SELECT titel FROM fassung);
            INSERT OR REPLACE INTO liste_ablage (liste, konto, titel, hinzugefuegt)
            SELECT liste, konto, titel, hinzugefuegt FROM liste_eintrag WHERE titel NOT IN (SELECT titel FROM fassung);
            DELETE FROM fortschritt_ablage WHERE titel NOT IN (SELECT titel FROM titel_ablage);
            DELETE FROM liste_ablage WHERE titel NOT IN (SELECT titel FROM titel_ablage)
            """)
    }

    /// Ohne Sperre, in der Transaktion des Nachziehens: liegt der Titel `n` mit dem Namen `name` in der Ablage (und
    /// steht nicht im Katalog), entsteht er mit derselben Kennung und der Identitaet `i` wieder, mit Fortschritt und
    /// Merkliste von damals. Die Fassung von damals gibt es nicht mehr, der Fortschritt gilt fuer den Titel.
    func titelAusAblage(_ n: Int64, name: String, art: TitelArt, _ i: Identitaet, jetzt: Int64) throws -> Bool {
        let s = try db.anweisung("SELECT name, angelegt FROM titel_ablage WHERE titel = ?")
        s.binde(1, n)
        guard try s.zeile(), s.text(0) == name else { return false }
        let angelegt = s.zahl(1)
        let t = try db.anweisung("INSERT INTO titel (id, art, identitaet, angelegt, geaendert) VALUES (?, ?, ?, ?, ?)")
        t.binde(1, n); t.binde(2, art.rawValue); t.binde(3, try Self.json(i)); t.binde(4, angelegt); t.binde(5, jetzt)
        try t.fertig()
        let f = try db.anweisung("""
            INSERT OR IGNORE INTO fortschritt (profil, titel, fassung, position, dauer, gesehen, geaendert, geraet)
            SELECT profil, titel, NULL, position, dauer, gesehen, geaendert, geraet FROM fortschritt_ablage WHERE titel = ?
            """)
        f.binde(1, n)
        try f.fertig()
        let fortschritt = db.geaenderteZeilen
        let l = try db.anweisung("""
            INSERT OR IGNORE INTO liste_eintrag (liste, konto, titel, hinzugefuegt)
            SELECT liste, konto, titel, hinzugefuegt FROM liste_ablage WHERE titel = ?
            """)
        l.binde(1, n)
        try l.fertig()
        let listen = db.geaenderteZeilen
        for tabelle in ["titel_ablage", "fortschritt_ablage", "liste_ablage"] {
            let d = try db.anweisung("DELETE FROM \(tabelle) WHERE titel = ?")
            d.binde(1, n)
            try d.fertig()
        }
        logger.notice("\(Self.titelKennung(n)) (\(name)) ist wieder da: Kennung bleibt\(fortschritt > 0 ? ", Fortschritt zurueck" : "")\(listen > 0 ? ", Merkliste zurueck" : "")")
        return true
    }

    /// Zahl der Titel in der Ablage (Tests, Auskunft).
    func ablageAnzahl() throws -> Int {
        try db.mitSperre {
            let s = try db.anweisung("SELECT count(*) FROM titel_ablage")
            return try s.zeile() ? Int(s.zahl(0)) : 0
        }
    }
}
