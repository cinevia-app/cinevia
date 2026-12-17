import FilmhortProtokoll

/// Ton- und Untertitel-Versatz je Profil und Fassung (`/dateien/{id}/versatz`), wie der Fortschritt. Der zuletzt angekommene Wert gilt; `geaendert` ist die Uhrzeit des Servers.
extension Katalog {
    private static func versatz(_ fassung: Int64, _ s: Anweisung, profil: Int64) -> Versatz {
        Versatz(dateiId: dateiKennung(fassung), tonMs: Int(s.zahl(0)), untertitelMs: Int(s.zahl(1)),
                geaendertAm: Zeitformat.iso(s.zahl(2)), geraetId: s.zahlOderNil(3).map { "ger-\($0)" }, profilId: "pro-\(profil)")
    }

    private func fassungDa(_ fassung: Int64) throws -> Bool {
        let s = try db.anweisung("SELECT 1 FROM fassung WHERE id = ?")
        s.binde(1, fassung)
        return try s.zeile()
    }

    private func versatzRoh(_ fassung: Int64, profil: Int64) throws -> Versatz? {
        let s = try db.anweisung("SELECT ton_ms, untertitel_ms, geaendert, geraet FROM versatz WHERE fassung = ? AND profil = ?")
        s.binde(1, fassung); s.binde(2, profil)
        return try s.zeile() ? Self.versatz(fassung, s, profil: profil) : nil
    }

    /// `nil`, wenn es die Fassung nicht gibt; nie gesetzt: beide 0 ohne `geaendert_am`.
    func versatz(fassung: Int64, profil: Int64) throws -> Versatz? {
        try db.mitSperre {
            guard try fassungDa(fassung) else { return nil }
            return try versatzRoh(fassung, profil: profil) ?? Versatz(dateiId: Self.dateiKennung(fassung), profilId: "pro-\(profil)")
        }
    }

    /// Fehlende Felder behalten den gespeicherten Wert. `nil`, wenn es die Fassung nicht gibt.
    func versatzSetzen(fassung: Int64, profil: Int64, _ m: VersatzMeldung, jetzt: Int64, geraet: Int64?) throws -> Versatz? {
        let v: Versatz? = try db.mitSperre {
            try db.transaktion {
                guard try fassungDa(fassung) else { return nil }
                let alt = try versatzRoh(fassung, profil: profil)
                let ton = m.tonMs ?? alt?.tonMs ?? 0, untertitel = m.untertitelMs ?? alt?.untertitelMs ?? 0
                let s = try db.anweisung("INSERT OR REPLACE INTO versatz (profil, fassung, ton_ms, untertitel_ms, geaendert, geraet) VALUES (?, ?, ?, ?, ?, ?)")
                s.binde(1, profil); s.binde(2, fassung); s.binde(3, Int64(ton)); s.binde(4, Int64(untertitel)); s.binde(5, jetzt); s.binde(6, geraet)
                try s.fertig()
                return Versatz(dateiId: Self.dateiKennung(fassung), tonMs: ton, untertitelMs: untertitel,
                               geaendertAm: Zeitformat.iso(jetzt), geraetId: geraet.map { "ger-\($0)" }, profilId: "pro-\(profil)")
            }
        }
        if let v, let daten = try? JSONWert.aus(v).objekt { ereignisse?.senden(.versatzGeaendert, daten) }
        return v
    }
}
