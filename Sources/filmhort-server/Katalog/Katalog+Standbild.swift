import FilmhortProtokoll

/// Freigabe der Standbilder (Server-Sitzung 73, Auftrag 68 Punkt 2; Owner-Entscheidung 11.12.2026: Standbilder erst nach
/// Ansicht zeigen, Anlass eine Nacktszene). Ein Standbild vom Umwandler ist `ungeprueft`; solange zeigen es weder
/// `/titel/{id}/bilder/hintergrund` noch `Titel.bilder` oder die Titelliste (dort gilt der bisherige Rueckfall), bis jemand
/// mit `verwalten` es freigibt. Verwerfen loescht es, merkt die Stelle und legt einen neuen Auftrag an, der alle
/// verworfenen Stellen des Titels meidet. Mit `standbild_freigabe` aus zeigt der Server Standbilder sofort.
extension Katalog {
    static let standbildUngeprueft = "ungeprueft"
    static let standbildFreigegeben = "freigegeben"

    /// Ohne Sperre: darf ein Standbild mit dieser Freigabe gezeigt werden?
    func standbildSichtbar(_ freigabe: String) -> Bool { !standbildFreigabe || freigabe == Self.standbildFreigegeben }

    /// Aus `Einstellungsablage.anwenden`. Aendert die Titelliste (Hintergruende), also den Speicher verwerfen.
    func standbildEinstellen(freigabe: Bool) {
        db.mitSperre {
            guard standbildFreigabe != freigabe else { return }
            standbildFreigabe = freigabe
            titelSpeicher = nil
        }
    }

    /// Ohne Sperre. Titel mit einem Standbild, das gezeigt werden darf (Titelliste).
    func sichtbareStandbilder() throws -> [Int64] {
        if !standbildFreigabe { return try db.anweisung("SELECT titel FROM hintergrundbild").alleZahlen() }
        return try db.anweisung("SELECT titel FROM hintergrundbild WHERE freigabe = 'freigegeben'").alleZahlen()
    }

    /// Ohne Sperre. Verworfene Stellen des Titels (Sekunden), aelteste zuerst.
    func verworfeneSekunden(_ titel: Int64) throws -> [Double] {
        let s = try db.anweisung("SELECT sekunde FROM hintergrund_verworfen WHERE titel = ? AND sekunde IS NOT NULL ORDER BY verworfen, rowid")
        s.binde(1, titel)
        var r: [Double] = []
        while try s.zeile() { if let x = s.kommazahlOderNil(0) { r.append(x) } }
        return r
    }

    /// `GET /standbilder`: ungepruefte (mit `alle` auch freigegebene), aelteste zuerst.
    func standbilder(alle: Bool = false) throws -> StandbildListe {
        try db.mitSperre {
            let nachId = Dictionary((try zeilen()).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var verworfen: [Int64: Int] = [:]
            let v = try db.anweisung("SELECT titel, count(*) FROM hintergrund_verworfen GROUP BY titel")
            while try v.zeile() { verworfen[v.zahl(0)] = Int(v.zahl(1)) }
            let s = try db.anweisung(alle
                ? "SELECT titel, breite, hoehe, sekunde, freigabe, angelegt, geprueft, auftrag FROM hintergrundbild ORDER BY angelegt, titel"
                : "SELECT titel, breite, hoehe, sekunde, freigabe, angelegt, geprueft, auftrag FROM hintergrundbild WHERE freigabe = 'ungeprueft' ORDER BY angelegt, titel")
            var r: [Standbild] = []
            while try s.zeile() {
                let t = s.zahl(0)
                r.append(standbildEintrag(t, zeile: nachId[t], breite: s.zahlOderNil(1), hoehe: s.zahlOderNil(2),
                                          sekunde: s.kommazahlOderNil(3), freigabe: s.text(4), angelegt: s.zahl(5),
                                          geprueft: s.zahlOderNil(6), auftrag: s.zahlOderNil(7), verworfen: verworfen[t] ?? 0))
            }
            return StandbildListe(eintraege: r, freigabeNoetig: standbildFreigabe)
        }
    }

    private func standbildEintrag(_ t: Int64, zeile: TitelZeile?, breite: Int64?, hoehe: Int64?, sekunde: Double?, freigabe: String,
                                  angelegt: Int64, geprueft: Int64?, auftrag: Int64?, verworfen: Int) -> Standbild {
        Standbild(titelId: Self.titelKennung(t), titel: zeile?.identitaet.titel ?? Self.titelKennung(t), jahr: zeile?.jahr,
                  bild: "/api/v1/standbilder/\(Self.titelKennung(t))/bild", breite: breite.map(Int.init), hoehe: hoehe.map(Int.init),
                  sekunde: sekunde, freigabe: freigabe, angelegtAm: Zeitformat.iso(angelegt), geprueftAm: geprueft.map(Zeitformat.iso),
                  auftragId: auftrag.map(Self.auftragKennung), verworfen: verworfen)
    }

    /// Ein Eintrag (nach Freigeben); nil ohne Standbild.
    func standbild(_ titel: Int64) throws -> Standbild? {
        try standbilder(alle: true).eintraege.first { $0.titelId == Self.titelKennung(titel) }
    }

    /// `POST /standbilder/{id}/freigeben`: nil ohne Standbild. Schon freigegeben: unveraendert (idempotent).
    func standbildFreigeben(_ titel: Int64, jetzt: Int64) throws -> (Standbild, geaendert: Bool)? {
        let geaendert = try db.mitSperre { () throws -> Bool? in
            let s = try db.anweisung("SELECT freigabe FROM hintergrundbild WHERE titel = ?")
            s.binde(1, titel)
            guard try s.zeile() else { return nil }
            guard s.text(0) != Self.standbildFreigegeben else { return false }
            let u = try db.anweisung("UPDATE hintergrundbild SET freigabe = 'freigegeben', geprueft = ? WHERE titel = ?")
            u.binde(1, jetzt); u.binde(2, titel)
            try u.fertig()
            try zeilenErneuern([titel])
            return true
        }
        guard let geaendert, let e = try standbild(titel) else { return nil }
        return (e, geaendert)
    }

    /// `POST /standbilder/{id}/verwerfen`: Bild loeschen, Stelle merken, neuer Auftrag `hintergrundbild` (von Hand, also
    /// sofort vergeben), der alle verworfenen Stellen meidet. nil ohne Standbild.
    func standbildVerwerfen(_ titel: Int64, jetzt: Int64) async throws -> StandbildVerworfen? {
        let sekunden = try db.mitSperre { () throws -> [Double]? in
            let s = try db.anweisung("SELECT sekunde, auftrag FROM hintergrundbild WHERE titel = ?")
            s.binde(1, titel)
            guard try s.zeile() else { return nil }
            let e = try db.anweisung("INSERT INTO hintergrund_verworfen (titel, sekunde, auftrag, verworfen) VALUES (?, ?, ?, ?)")
            e.binde(1, titel); e.binde(2, s.kommazahlOderNil(0)); e.binde(3, s.zahlOderNil(1)); e.binde(4, jetzt)
            try e.fertig()
            let d = try db.anweisung("DELETE FROM hintergrundbild WHERE titel = ?")
            d.binde(1, titel)
            try d.fertig()
            try zeilenErneuern([titel])
            return try verworfeneSekunden(titel)
        }
        guard let sekunden else { return nil }
        var r = StandbildVerworfen(titelId: Self.titelKennung(titel), verworfeneSekunden: sekunden)
        do {
            let a = try await hintergrundVorbereiten(AuftragAnlage(art: .hintergrundbild, titelId: Self.titelKennung(titel)))
            r.auftrag = try auftragAnlegen(a, jetzt: jetzt).0
        } catch let AuftragsFehler.ungueltig(_, m) {
            r.grund = m.text
        } catch {
            r.grund = "\(error)"
        }
        return r
    }
}
