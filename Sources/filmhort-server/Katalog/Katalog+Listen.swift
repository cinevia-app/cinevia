import FilmhortProtokoll

/// Listen je Konto (`/listen/{liste}`): Tabelle `liste_eintrag` mit Liste, Konto (`ger-<n>` oder
/// `tok-<n>`, `Listen.konto`), Titel und Zeitpunkt. Geloeschte Titel fallen heraus, zusammengelegte
/// ziehen mit (`listenAufraeumen`, `legeZusammen`); entfernte Geraete und Tokens raeumt
/// `listenEntfernen(konto:)` ab.
extension Katalog {
    enum ListeSetzen: Sendable, Equatable {
        case gespeichert(ListenEintrag, neu: Bool)
        case titelFehlt
    }

    /// Titel-Nummern der Liste eines Kontos (fuer `gemerkt` in `GET /titel`).
    func listenTitel(_ liste: String, konto: String) throws -> Set<Int64> {
        try db.mitSperre {
            let s = try db.anweisung("SELECT titel FROM liste_eintrag WHERE liste = ? AND konto = ?")
            s.binde(1, liste); s.binde(2, konto)
            var r = Set<Int64>()
            while try s.zeile() { r.insert(s.zahl(0)) }
            return r
        }
    }

    func listenEintrag(_ liste: String, konto: String, titel: Int64) throws -> ListenEintrag? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT hinzugefuegt FROM liste_eintrag WHERE liste = ? AND konto = ? AND titel = ?")
            s.binde(1, liste); s.binde(2, konto); s.binde(3, titel)
            return try s.zeile() ? ListenEintrag(titelId: Self.titelKennung(titel), liste: liste, hinzugefuegtAm: Zeitformat.iso(s.zahl(0))) : nil
        }
    }

    /// Juengste zuerst, mit Kurzform des Titels; `gesamt` ueber alle Seiten.
    /// `ohne`: Titel, die das Profil nicht sieht (Altersfreigabe); sie bleiben gespeichert, fehlen aber in der Liste.
    func listenEintraege(_ liste: String, konto: String, ohne: Set<Int64> = [], limit: Int, ab: Int, erreichbar: [String: Bool], sprache: String) throws -> (eintraege: [ListenEintrag], gesamt: Int) {
        try db.mitSperre {
            let s = try db.anweisung("SELECT titel, hinzugefuegt FROM liste_eintrag WHERE liste = ? AND konto = ? ORDER BY hinzugefuegt DESC, titel DESC")
            s.binde(1, liste); s.binde(2, konto)
            var alle: [(Int64, Int64)] = []
            while try s.zeile() { if !ohne.contains(s.zahl(0)) { alle.append((s.zahl(0), s.zahl(1))) } }
            let zeilen = Dictionary(try zeilen().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let auftraege = try offeneVideoauftraege()
            let r = alle.dropFirst(ab).prefix(limit).map { t, zeit in
                var kurz = zeilen[t].map { Self.kurz($0, erreichbar: erreichbar, sprache: sprache, auftraege: auftraege) }
                kurz?.gemerkt = liste == Listen.merkliste ? true : nil
                return ListenEintrag(titelId: Self.titelKennung(t), liste: liste, hinzugefuegtAm: Zeitformat.iso(zeit), titel: kurz)
            }
            return (Array(r), alle.count)
        }
    }

    /// Aufnehmen (idempotent: ein schon enthaltener Titel behaelt seinen Zeitpunkt).
    func listeAufnehmen(_ liste: String, konto: String, titel: Int64, jetzt: Int64) throws -> ListeSetzen {
        let e: ListeSetzen = try db.mitSperre {
            try db.transaktion {
                let t = try db.anweisung("SELECT 1 FROM titel WHERE id = ?")
                t.binde(1, titel)
                guard try t.zeile() else { return .titelFehlt }
                let s = try db.anweisung("INSERT OR IGNORE INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES (?, ?, ?, ?)")
                s.binde(1, liste); s.binde(2, konto); s.binde(3, titel); s.binde(4, jetzt)
                try s.fertig()
                let neu = db.geaenderteZeilen > 0
                let z = try db.anweisung("SELECT hinzugefuegt FROM liste_eintrag WHERE liste = ? AND konto = ? AND titel = ?")
                z.binde(1, liste); z.binde(2, konto); z.binde(3, titel)
                let zeit = try z.zeile() ? z.zahl(0) : jetzt
                return .gespeichert(ListenEintrag(titelId: Self.titelKennung(titel), liste: liste, hinzugefuegtAm: Zeitformat.iso(zeit)), neu: neu)
            }
        }
        if case .gespeichert(_, true) = e { listeGemeldet(liste, konto: konto, titel: titel, enthalten: true) }
        return e
    }

    /// true, wenn der Titel auf der Liste stand.
    func listeEntfernen(_ liste: String, konto: String, titel: Int64) throws -> Bool {
        let weg: Bool = try db.mitSperre {
            let s = try db.anweisung("DELETE FROM liste_eintrag WHERE liste = ? AND konto = ? AND titel = ?")
            s.binde(1, liste); s.binde(2, konto); s.binde(3, titel)
            try s.fertig()
            return db.geaenderteZeilen > 0
        }
        if weg { listeGemeldet(liste, konto: konto, titel: titel, enthalten: false) }
        return weg
    }

    /// Alle Listen eines Kontos (Geraet entkoppelt und entfernt, Token widerrufen). Anzahl der Eintraege.
    @discardableResult
    func listenEntfernen(konto: String) throws -> Int {
        try db.mitSperre {
            let s = try db.anweisung("DELETE FROM liste_eintrag WHERE konto = ?")
            s.binde(1, konto)
            try s.fertig()
            return db.geaenderteZeilen
        }
    }

    /// Nur Eintraege dieser Konten behalten (Start: Geraete und Tokens aus dem Zugang). Anzahl der entfernten.
    func listenBehalten(konten: Set<String>) throws -> Int {
        try db.mitSperre {
            let s = try db.anweisung("SELECT DISTINCT konto FROM liste_eintrag")
            var weg: [String] = []
            while try s.zeile() { if !konten.contains(s.text(0)) { weg.append(s.text(0)) } }
            var n = 0
            let d = try db.anweisung("DELETE FROM liste_eintrag WHERE konto = ?")
            for k in weg { d.zuruecksetzen(); d.binde(1, k); try d.fertig(); n += db.geaenderteZeilen }
            return n
        }
    }

    private func listeGemeldet(_ liste: String, konto: String, titel: Int64, enthalten: Bool) {
        if let d = try? JSONWert.aus(ListeGeaendert(liste: liste, titelId: Self.titelKennung(titel), enthalten: enthalten, konto: konto)).objekt {
            ereignisse?.senden(.listeGeaendert, d)
        }
    }
}
