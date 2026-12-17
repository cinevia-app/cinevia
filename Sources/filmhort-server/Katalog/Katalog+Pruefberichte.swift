import FilmhortProtokoll

/// Pruefberichte je Titel (protokoll-3, docs/pruefstand.md): je Fassung, Modell, Software und
/// Version der neueste. Tabelle `pruefbericht`; `Titel.letzte_pruefung` ist der neueste insgesamt.
extension Katalog {
    enum PruefberichtMeldung: Equatable {
        case neu(Pruefbericht), ersetzt(Pruefbericht), ungueltig(Meldung), nichtGefunden
    }

    static func pruefberichtKennung(_ n: Int64) -> String { "pb-\(n)" }

    func pruefberichtTabelle() throws {
        try db.ausfuehren("""
            CREATE TABLE IF NOT EXISTS pruefbericht (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                titel INTEGER NOT NULL,
                schluessel TEXT NOT NULL,
                geprueft_am TEXT NOT NULL,
                bericht TEXT NOT NULL,
                UNIQUE (titel, schluessel)
            )
            """)
    }

    /// Ohne Sperre. Neueste zuerst.
    func pruefberichteRoh(_ n: Int64) throws -> [Pruefbericht] {
        let s = try db.anweisung("SELECT id, bericht FROM pruefbericht WHERE titel = ? ORDER BY geprueft_am DESC, id DESC")
        s.binde(1, n)
        var r: [Pruefbericht] = []
        while try s.zeile() {
            var b = try Self.ausJSON(Pruefbericht.self, s.text(1))
            b.id = Self.pruefberichtKennung(s.zahl(0))
            b.titelId = Self.titelKennung(n)
            r.append(b)
        }
        return r
    }

    /// nil, wenn es den Titel nicht gibt.
    func pruefberichte(_ n: Int64, modell: String? = nil, dateiId: String? = nil) throws -> [Pruefbericht]? {
        try db.mitSperre {
            guard try titelRoh(n) != nil else { return nil }
            return try pruefberichteRoh(n).filter { (modell == nil || $0.geraet.modell == modell) && (dateiId == nil || $0.dateiId == dateiId) }
        }
    }

    func pruefberichtMelden(_ n: Int64, _ eingang: Pruefbericht, jetzt: Int64 = Posix.jetzt) throws -> PruefberichtMeldung {
        let r: PruefberichtMeldung = try db.mitSperre {
            try db.transaktion {
                guard try titelRoh(n) != nil else { return .nichtGefunden }
                guard let f = Zugang.nummer(eingang.dateiId, praefix: "dat-"),
                      try db.texte("SELECT titel FROM fassung WHERE id = ?", String(f)).first == String(n) else {
                    return .ungueltig(Meldung("datei_nicht_vom_titel", ["datei_id": .text(eingang.dateiId), "titel_id": .text(Self.titelKennung(n))]))
                }
                if let w = eingang.widerspruchMeldung { return .ungueltig(w) }
                var b = eingang
                b.id = nil
                b.titelId = nil
                let alt = try db.anweisung("SELECT id FROM pruefbericht WHERE titel = ? AND schluessel = ?")
                alt.binde(1, n); alt.binde(2, b.schluessel)
                let vorhanden: Int64? = try alt.zeile() ? alt.zahl(0) : nil
                let s = try db.anweisung("INSERT OR REPLACE INTO pruefbericht (id, titel, schluessel, geprueft_am, bericht) VALUES (?, ?, ?, ?, ?)")
                s.binde(1, vorhanden); s.binde(2, n); s.binde(3, b.schluessel); s.binde(4, b.geprueftAm); s.binde(5, try Self.json(b))
                try s.fertig()
                b.id = Self.pruefberichtKennung(vorhanden ?? db.letzteZeile)
                b.titelId = Self.titelKennung(n)
                let v = try db.anweisung("UPDATE titel SET version = version + 1, geaendert = ? WHERE id = ?")
                v.binde(1, jetzt); v.binde(2, n)
                try v.fertig()
                return vorhanden == nil ? .neu(b) : .ersetzt(b)
            }
        }
        switch r {
        case .neu, .ersetzt:
            vergessen(titel: [n])
            ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(n))])
        default: break
        }
        return r
    }
}
