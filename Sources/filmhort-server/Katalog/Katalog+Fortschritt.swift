import FilmhortProtokoll

/// Wiedergabestand je Profil und Titel, geraeteuebergreifend (`/fortschritt`). Er haengt am Titel,
/// nicht an der Fassung; `geaendert` ist die Uhrzeit des Geraets (Sekunden), der juengere Stand gewinnt.
extension Katalog {
    /// Ab diesem Anteil der Dauer gilt ein Titel als gesehen, wenn der Client nichts sagt.
    static let gesehenAb = 0.92

    enum FortschrittSetzen: Sendable, Equatable {
        case gespeichert(Fortschritt)
        /// Der gespeicherte Stand ist juenger; er bleibt.
        case veraltet(Fortschritt)
        case titelFehlt
    }

    private static let fortschrittSpalten = "titel, fassung, position, dauer, gesehen, geaendert, geraet"

    private static func fortschritt(_ s: Anweisung, profil: Int64) -> Fortschritt {
        Fortschritt(titelId: titelKennung(s.zahl(0)), dateiId: s.zahlOderNil(1).map { "dat-\($0)" },
                    position: s.kommazahlOderNil(2) ?? 0, dauer: s.kommazahlOderNil(3), gesehen: s.zahl(4) != 0,
                    geaendertAm: Zeitformat.iso(s.zahl(5)), geraetId: s.zahlOderNil(6).map { "ger-\($0)" }, profilId: "pro-\(profil)")
    }

    func fortschritt(titel: Int64, profil: Int64) throws -> Fortschritt? {
        try db.mitSperre {
            if let e = fortschrittOffen.staende[.init(profil: profil, titel: titel)] { return e.fortschritt(titel: titel, profil: profil) }
            let s = try db.anweisung("SELECT \(Self.fortschrittSpalten) FROM fortschritt WHERE titel = ? AND profil = ?", ohneVorarbeit: true)
            s.binde(1, titel); s.binde(2, profil)
            return try s.zeile() ? Self.fortschritt(s, profil: profil) : nil
        }
    }

    /// Zuletzt geaendert zuerst; `gesamt` ueber alle Seiten. `ohne`: Titel, die das Profil nicht sieht.
    func fortschritte(gesehen: Bool?, profil: Int64, ohne: Set<Int64> = [], limit: Int, ab: Int) throws -> (eintraege: [Fortschritt], gesamt: Int) {
        try db.mitSperre {
            let wo = "WHERE profil = \(profil)" + (gesehen.map { " AND gesehen = \($0 ? 1 : 0)" } ?? "")
            guard ohne.isEmpty else {
                // mit Altersfreigabe: wenige Staende, im Speicher filtern
                let s = try db.anweisung("SELECT \(Self.fortschrittSpalten) FROM fortschritt \(wo) ORDER BY geaendert DESC, titel DESC")
                var r: [Fortschritt] = []
                while try s.zeile() { if !ohne.contains(s.zahl(0)) { r.append(Self.fortschritt(s, profil: profil)) } }
                return (Array(r.dropFirst(ab).prefix(limit)), r.count)
            }
            let z = try db.anweisung("SELECT count(*) FROM fortschritt \(wo)")
            let gesamt = try z.zeile() ? Int(z.zahl(0)) : 0
            let s = try db.anweisung("SELECT \(Self.fortschrittSpalten) FROM fortschritt \(wo) ORDER BY geaendert DESC, titel DESC LIMIT ? OFFSET ?")
            s.binde(1, Int64(limit)); s.binde(2, Int64(ab))
            var r: [Fortschritt] = []
            while try s.zeile() { r.append(Self.fortschritt(s, profil: profil)) }
            return (r, gesamt)
        }
    }

    /// Der Stand gilt sofort (Lesen, Ereignis), in die Datenbank kommt er gebuendelt: spaetestens nach
    /// `fortschrittSichernSekunden`, sofort, wenn `gesehen` wechselt (das Ende eines Films soll kein Stromausfall
    /// mehr nehmen), und vor jedem anderen Zugriff auf die Tabelle (`Datenbank.vorarbeit`). Ein Zuschauer meldet
    /// alle zehn Sekunden; ohne Buendeln waere das jedes Mal eine Transaktion auf der Karte (Server-Sitzung 42).
    func fortschrittSetzen(titel: Int64, profil: Int64, _ m: FortschrittMeldung, geaendert: Int64, fassung: Int64?, geraet: Int64?,
                           uhr: Double = Anfragegrenze.uhr()) throws -> FortschrittSetzen {
        let ergebnis: FortschrittSetzen = try db.mitSperre {
            let t = try db.anweisung("SELECT 1 FROM titel WHERE id = ?")
            t.binde(1, titel)
            guard try t.zeile() else { return .titelFehlt }
            let schluessel = FortschrittOffen.Schluessel(profil: profil, titel: titel)
            var alt = fortschrittOffen.staende[schluessel]
            if alt == nil {
                let a = try db.anweisung("SELECT \(Self.fortschrittSpalten) FROM fortschritt WHERE titel = ? AND profil = ?", ohneVorarbeit: true)
                a.binde(1, titel); a.binde(2, profil)
                if try a.zeile() {
                    alt = .init(fassung: a.zahlOderNil(1), position: a.kommazahlOderNil(2) ?? 0, dauer: a.kommazahlOderNil(3),
                                gesehen: a.zahl(4) != 0, geaendert: a.zahl(5), geraet: a.zahlOderNil(6))
                }
            }
            if let alt, alt.geaendert > geaendert { return .veraltet(alt.fortschritt(titel: titel, profil: profil)) }
            let gesehen = m.gesehen ?? m.dauer.map { $0 > 0 && m.position >= $0 * Self.gesehenAb } ?? false
            let neu = FortschrittOffen.Stand(fassung: fassung, position: m.position, dauer: m.dauer, gesehen: gesehen, geaendert: geaendert, geraet: geraet)
            fortschrittOffen.staende[schluessel] = neu
            fortschrittOffen.seit = fortschrittOffen.seit ?? uhr
            fortschrittOffen.gemeldet &+= 1
            if fortschrittSichernSekunden <= 0 || gesehen != (alt?.gesehen ?? false) || uhr - (fortschrittOffen.seit ?? uhr) >= fortschrittSichernSekunden {
                try fortschrittSichernInSperre()
            }
            return .gespeichert(neu.fortschritt(titel: titel, profil: profil))
        }
        if case let .gespeichert(f) = ergebnis, let daten = try? JSONWert.aus(f).objekt {
            ereignisse?.senden(.fortschrittGeaendert, daten)
        }
        return ergebnis
    }

    /// Ausstehende Wiedergabestaende in einem Zug in die Datenbank. `wennFaellig`: nur, wenn der aelteste so lange
    /// wartet wie `fortschrittSichernSekunden` (Takt im Server). Liefert, wie viele geschrieben wurden.
    @discardableResult
    func fortschrittSichern(wennFaellig: Bool = false, uhr: Double = Anfragegrenze.uhr()) throws -> Int {
        try db.mitSperre {
            if wennFaellig, let seit = fortschrittOffen.seit, uhr - seit < fortschrittSichernSekunden { return 0 }
            return try fortschrittSichernInSperre()
        }
    }

    /// Unter `db.mitSperre`; innerhalb einer laufenden Transaktion ohne eigene.
    @discardableResult
    func fortschrittSichernInSperre() throws -> Int {
        let offen = fortschrittOffen.staende
        guard !offen.isEmpty else { return 0 }
        func schreiben() throws {
            // nur fuer Titel, die es noch gibt (einer kann inzwischen entfernt oder zusammengelegt sein)
            let s = try db.anweisung("""
                INSERT OR REPLACE INTO fortschritt (\(Self.fortschrittSpalten), profil)
                SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8 WHERE EXISTS (SELECT 1 FROM titel WHERE id = ?1)
                  AND coalesce((SELECT geaendert FROM fortschritt WHERE titel = ?1 AND profil = ?8), -1) <= ?6
                """, ohneVorarbeit: true)
            for (k, e) in offen {
                s.zuruecksetzen()
                s.binde(1, k.titel); s.binde(2, e.fassung); s.binde(3, e.position); s.binde(4, e.dauer)
                s.binde(5, Int64(e.gesehen ? 1 : 0)); s.binde(6, e.geaendert); s.binde(7, e.geraet); s.binde(8, k.profil)
                try s.fertig()
            }
        }
        if db.inTransaktion { try schreiben() } else { try db.transaktion(schreiben) }
        fortschrittOffen.staende = [:]
        fortschrittOffen.seit = nil
        fortschrittOffen.laeufe &+= 1
        return offen.count
    }

    /// Fuer `GET /metrics`: ausstehende Staende, Meldungen und Schreiblaeufe seit dem Start.
    var fortschrittStand: (ausstehend: Int, gemeldet: UInt64, laeufe: UInt64) {
        db.mitSperre { (fortschrittOffen.staende.count, fortschrittOffen.gemeldet, fortschrittOffen.laeufe) }
    }

    /// true, wenn es einen Stand gab.
    func fortschrittLoeschen(titel: Int64, profil: Int64) throws -> Bool {
        try db.mitSperre {
            let offen = fortschrittOffen.staende.removeValue(forKey: .init(profil: profil, titel: titel)) != nil
            if fortschrittOffen.staende.isEmpty { fortschrittOffen.seit = nil }
            let s = try db.anweisung("DELETE FROM fortschritt WHERE titel = ? AND profil = ?", ohneVorarbeit: true)
            s.binde(1, titel); s.binde(2, profil)
            try s.fertig()
            return db.geaenderteZeilen > 0 || offen
        }
    }
}

/// Wiedergabestaende, die der Katalog noch nicht geschrieben hat (je Profil und Titel der neueste).
struct FortschrittOffen {
    struct Schluessel: Hashable { var profil: Int64; var titel: Int64 }
    struct Stand: Equatable {
        var fassung: Int64?
        var position: Double
        var dauer: Double?
        var gesehen: Bool
        var geaendert: Int64
        var geraet: Int64?

        func fortschritt(titel: Int64, profil: Int64) -> Fortschritt {
            Fortschritt(titelId: Katalog.titelKennung(titel), dateiId: fassung.map { "dat-\($0)" }, position: position, dauer: dauer,
                        gesehen: gesehen, geaendertAm: Zeitformat.iso(geaendert), geraetId: geraet.map { "ger-\($0)" }, profilId: "pro-\(profil)")
        }
    }

    var staende: [Schluessel: Stand] = [:]
    /// Monotone Uhr, seit der aelteste ausstehende wartet.
    var seit: Double?
    /// Meldungen und Schreiblaeufe seit dem Start.
    var gemeldet: UInt64 = 0
    var laeufe: UInt64 = 0
}
