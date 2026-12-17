import FilmhortProtokoll

/// Auftrag `vorschaubild` (Server-Sitzung 22, docs/umwandler.md 10): fuer DVD-Titel ohne Poster aus
/// Wikidata/TMDB zieht der Umwandler ein Bild bei 10 % der Laufzeit (ffmpeg, 600 px breit, JPEG; zu dunkel:
/// 15, 20, 25 %, Balken weggeschnitten, Sitzung 23). Der
/// Server dekodiert nichts: er nennt beim Anlegen den Byte-Bereich des Titelstroms um diese Stelle, nimmt
/// das JPEG an (`PUT /auftraege/{id}/ergebnis` mit `Content-Type: image/jpeg`), prueft Kopf und Masse und
/// legt es im Katalog ab. `GET /titel/{id}/bilder/poster` liefert es, wenn der Abgleich kein Poster hat
/// oder dessen Quelle keins liefert.
extension Katalog {
    /// Stelle des Bildes in der Laufzeit; ist das Bild dort zu dunkel (Schwarzvorspann, Blende), nimmt der
    /// Umwandler die naechste (Server-Sitzung 23).
    static let vorschauAnteil = 0.1
    static let vorschauAnteile = [0.1, 0.15, 0.2, 0.25]
    /// So viele Bytes laedt der Umwandler ab der Stelle (bei 4 bis 9 Mbit/s 4 bis 8 s Film, mehrere GOPs).
    static let vorschauBytes = 4 << 20
    /// Groesstes angenommenes Bild und groesste Breite.
    static let vorschauHoechstens = 2 << 20
    static let vorschauBreiteHoechstens = 1920

    /// Aus den Parametern eines DVD-Titels (`dvdParameter`): je Stelle (10, 15, 20, 25 %) die Sekunde und der
    /// Byte-Bereich des Titelstroms dort (im Abschnitt anteilig, auf 2048 Byte abgerundet) in `stellen`;
    /// `sekunde`, `von`, `bis` nennen die erste Stelle fuer Umwandler vor Sitzung 23.
    /// `anteile`, `bytes`, `breite` anders fuer `hintergrundbild` (Server-Sitzung 73).
    static func vorschauParameter(_ dvd: [String: JSONWert], anteile: [Double] = vorschauAnteile, bytes vorschauBytes: Int = vorschauBytes,
                                  breite: Int = 600) -> [String: JSONWert]? {
        guard let dauer = dvd["dauer"]?.zahl, dauer > 0, let ab = dvd["abschnitte"]?.liste, !ab.isEmpty else { return nil }
        let teile = ab.compactMap { x -> (von: Int, bis: Int, start: Double)? in
            guard let v = x["von"]?.ganz, let b = x["bis"]?.ganz else { return nil }
            return (v, b, x["start"]?.zahl ?? 0)
        }
        guard let ende = teile.last?.bis, ende > 0 else { return nil }
        func bereich(_ sekunde: Double) -> (von: Int, bis: Int) {
            let i = teile.lastIndex { $0.start <= sekunde } ?? 0
            let t = teile[i]
            let naechster = i + 1 < teile.count ? teile[i + 1].start : dauer
            let anteil = naechster > t.start ? min(1, max(0, (sekunde - t.start) / (naechster - t.start))) : 0
            var von = t.von + Int(Double(t.bis - t.von) * anteil)
            von -= von % 2048
            let bis = min(ende, von + vorschauBytes)
            if bis - von < vorschauBytes { von = max(0, bis - vorschauBytes); von -= von % 2048 }
            return (von, bis)
        }
        let stellen = anteile.map { a -> [String: JSONWert] in
            let sekunde = (dauer * a * 1000).rounded() / 1000
            let b = bereich(sekunde)
            return ["anteil": .zahl(a), "sekunde": .zahl(sekunde), "von": .ganz(b.von), "bis": .ganz(b.bis)]
        }
        var p = stellen[0].filter { $0.key != "anteil" }
        p["stellen"] = .liste(stellen.map { .objekt($0) })
        p["breite"] = .ganz(breite)
        for k in ["dvd_titel", "dauer", "seitenverhaeltnis", "norm"] { if let w = dvd[k] { p[k] = w } }
        return p
    }

    /// Breite und Hoehe aus dem SOF-Segment eines JPEG; nil, wenn es keins ist.
    static func jpegMasse(_ b: [UInt8]) -> (breite: Int, hoehe: Int)? {
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF else { return nil }
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { return nil }
            let marke = b[i + 1]
            if marke == 0xFF { i += 1; continue }
            if marke == 0xD8 || marke == 0x01 || (0xD0...0xD7).contains(marke) { i += 2; continue }
            let laenge = Int(b[i + 2]) << 8 | Int(b[i + 3])
            // SOF0 bis SOF15 ohne DHT (C4), JPG (C8) und DAC (CC)
            if (0xC0...0xCF).contains(marke), ![0xC4, 0xC8, 0xCC].contains(marke) {
                let h = Int(b[i + 5]) << 8 | Int(b[i + 6]), w = Int(b[i + 7]) << 8 | Int(b[i + 8])
                return w > 0 && h > 0 ? (w, h) : nil
            }
            if marke == 0xDA || laenge < 2 { return nil }
            i += 2 + laenge
        }
        return nil
    }

    /// `PUT /auftraege/{id}/ergebnis` mit einem JPEG: nur fuer laufende `vorschaubild` und `hintergrundbild` (Server-Sitzung
    /// 73, `hintergrundbildAblegen`) dieses Umwandlers.
    /// Legt das Bild zum Titel ab (ein frueheres wird ersetzt) und schliesst den Auftrag ab.
    func vorschaubildAnnehmen(_ n: Int64, bild: [UInt8], token: Int64, jetzt: Int64, sekunde gemeldet: Double? = nil) throws -> Auftrag {
        try db.mitSperre { () throws -> Void in
            try db.transaktion {
                let s = try db.anweisung("SELECT art, status, bearbeiter_token, titel, anlage, fassung FROM auftrag WHERE id = ?")
                s.binde(1, n)
                guard try s.zeile() else { throw AuftragsFehler.nichtGefunden }
                let id = Self.auftragKennung(n)
                guard s.text(1) == AuftragStatus.laeuft.rawValue, s.zahlOderNil(2) == token else {
                    throw nichtZugeteilt(n, id: id, status: s.text(1), token: token)
                }
                let art = AuftragArt(rawValue: s.text(0))
                guard art == .vorschaubild || art == .hintergrundbild else {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("bild_nur_vorschaubild", ["auftrag_id": .text(id)]))
                }
                let titel = s.zahl(3), fassung = s.zahlOderNil(5)
                let parameter = (try? Self.ausJSON(AuftragAnlage.self, s.text(4)))?.parameter
                // die Stelle, die der Umwandler genommen hat (Sitzung 23), sonst die erste
                var sekunde = parameter?["sekunde"]?.zahl
                if let g = gemeldet {
                    guard g >= 0, g <= (parameter?["dauer"]?.zahl ?? .infinity) else {
                        throw AuftragsFehler.ungueltig(feld: "sekunde", meldung: Meldung("bereich_sekunden", ["von": .zahl(0), "bis": .zahl(parameter?["dauer"]?.zahl ?? 0)]))
                    }
                    sekunde = g
                }
                let meldung: String
                if art == .hintergrundbild {
                    meldung = try hintergrundbildAblegen(n, titel: titel, fassung: fassung, bild: bild, sekunde: sekunde, jetzt: jetzt)
                } else {
                guard bild.count <= Self.vorschauHoechstens, let m = Self.jpegMasse(bild), m.breite <= Self.vorschauBreiteHoechstens,
                      m.hoehe <= Self.vorschauBreiteHoechstens else {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("bild_ungueltig", ["bytes": .ganz(Self.vorschauHoechstens),
                                                                                                         "breite": .ganz(Self.vorschauBreiteHoechstens)]))
                }
                let e = try db.anweisung("INSERT OR REPLACE INTO vorschaubild (titel, bild, breite, hoehe, sekunde, auftrag, angelegt) VALUES (?, ?, ?, ?, ?, ?, ?)")
                e.binde(1, titel); e.binde(2, bytes: bild); e.binde(3, Int64(m.breite)); e.binde(4, Int64(m.hoehe))
                e.binde(5, sekunde); e.binde(6, n); e.binde(7, jetzt)
                try e.fertig()
                meldung = "Vorschaubild \(m.breite)x\(m.hoehe)"
                }
                let u = try db.anweisung("""
                    UPDATE auftrag SET status = 'fertig', fortschritt = 1, meldung = ?, beendet = ?, frist_bis = NULL, restzeit = NULL,
                        meldung_code = NULL, meldung_werte = NULL WHERE id = ?
                    """)
                u.binde(1, meldung); u.binde(2, jetzt); u.binde(3, n)
                try u.fertig()
                try zeilenErneuern([titel])
            }
        }
        guard let a = try auftrag(n, jetzt: jetzt) else { throw AuftragsFehler.nichtGefunden }
        ereignisse?.senden(.auftragGeaendert, ["auftrag_id": .text(a.id), "status": .text(a.status.rawValue), "fortschritt": .zahl(1)])
        return a
    }

    /// Ohne Sperre. Gibt es ein Vorschaubild zum Titel?
    func hatVorschaubild(_ titel: Int64) throws -> Bool {
        let s = try db.anweisung("SELECT 1 FROM vorschaubild WHERE titel = ?")
        s.binde(1, titel)
        return try s.zeile()
    }

    /// Das Bild und ein ETag (Auftrag und Zeit, wechselt mit einem neuen Bild).
    func vorschaubild(_ titel: Int64) throws -> (bild: [UInt8], etag: String)? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT bild, auftrag, angelegt FROM vorschaubild WHERE titel = ?")
            s.binde(1, titel)
            guard try s.zeile() else { return nil }
            return (s.bytes(0), "\"vorschau-\(titel)-\(s.zahlOderNil(1) ?? 0)-\(s.zahl(2))\"")
        }
    }

    /// DVD-Titel ohne Poster aus dem Abgleich, ohne Vorschaubild und ohne offenen `vorschaubild`, deren
    /// Abbild da ist; aufsteigend nach Kennung. Nimmt die Sperre.
    func vorschaubildKandidaten() throws -> [Int64] {
        try db.mitSperre {
            let offen = Set(try db.anweisung("SELECT titel FROM auftrag WHERE art = 'vorschaubild' AND status IN ('wartet', 'laeuft')").alleZahlen())
            let haben = Set(try db.anweisung("SELECT titel FROM vorschaubild").alleZahlen())
            var r: [Int64] = []
            for z in try zeilen().sorted(by: { $0.id < $1.id }) where z.dvd && !z.abbildFehlt {
                guard !offen.contains(z.id), !haben.contains(z.id), try posterQuelle(z.id) == nil else { continue }
                r.append(z.id)
            }
            return r
        }
    }
}

extension Anweisung {
    /// Erste Spalte aller Zeilen als Zahl.
    func alleZahlen() throws -> [Int64] {
        var r: [Int64] = []
        while try zeile() { r.append(zahl(0)) }
        return r
    }
}
