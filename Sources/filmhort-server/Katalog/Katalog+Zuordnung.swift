import FilmhortProtokoll

/// Vorschlaege beim Einlesen (neue Titel) und einmal fuer den Bestand (Titel, die noch so heissen
/// wie ihre Datei und niemand angefasst hat). Siehe `Zuordnung`.
extension Katalog {
    /// Fassung der Pruefliste: aendert sich die Regel, laufen alte Titel einmal neu durch.
    static let zuordnungStand = "5"

    func hinweise(_ o: Ort, _ erg: Technikleser.Ergebnis) -> Zuordnung.Hinweise {
        let teile = o.pfad.split(separator: "/")
        var pruefsumme: String?
        if let b = Posix.lesen(o.vollerPfad + ".sha256", hoechstens: 4096),
           let erstes = String(decoding: b, as: UTF8.self).split(whereSeparator: { $0 == " " || $0.isNewline }).first,
           erstes.count == 64 {
            pruefsumme = erstes.lowercased()
        }
        return Zuordnung.Hinweise(name: o.name, ordner: teile.count > 1 ? String(teile[teile.count - 2]) : nil, bestand: bestand,
                                  disc: erg.disc, dauer: erg.disc == nil ? erg.technik.dauer : nil, pruefsumme: pruefsumme)
    }

    /// Technik der Folgen-Stuecke, die noch fehlen (vor der Transaktion, weil asynchron).
    func folgenTechnik(_ v: Zuordnung.Vorschlag, _ o: Ort, _ technik: inout [String?: Technikleser.Ergebnis]) async {
        for f in v.folgen where technik[f.playlist] == nil {
            technik[f.playlist] = try? await Technikleser.lies(pfad: o.vollerPfad, groesse: o.groesse, playlist: f.playlist)
        }
    }

    /// Legt die Titel eines Vorschlags an (einer, oder einer je Folge) mit ihren Fassungen.
    func titelAusVorschlag(_ v: Zuordnung.Vorschlag, ort o: Ort, technik: [String?: Technikleser.Ergebnis], rolle: DateiRolle,
                           jetzt: Int64) throws -> [Int64] {
        let haupt = technik[nil]!
        guard !v.folgen.isEmpty else {
            let tid = try titelAnlegen(art: v.art, v.identitaet, jetzt: jetzt)
            try fassungAnlegen(titel: tid, ort: o.id, playlist: haupt.playlist ?? "", rolle: rolle, art: haupt.art, technik: haupt.technik)
            return [tid]
        }
        var r: [Int64] = []
        for (n, f) in v.folgen.enumerated() {
            let erg = technik[f.playlist] ?? haupt
            let tid = try titelAnlegen(art: .folge, Zuordnung.folgenIdentitaet(v, f, index: n), jetzt: jetzt)
            try fassungAnlegen(titel: tid, ort: o.id, playlist: f.playlist, rolle: rolle, art: erg.art, technik: erg.technik)
            r.append(tid)
        }
        return r
    }

    /// Ein Titel darf neu vorgeschlagen werden, solange kein Mensch ihn angefasst hat: nicht
    /// bestaetigt, nicht gesperrt, Herkunft aus den Regeln (Dateiname, Bestand, Disc, Abgleich),
    /// keine Kennung fuer den Film selbst. Herkunft `nutzer` oder `sidecar` bleibt, wie sie ist.
    static func unberuehrt(_ i: Identitaet, dateiname: String) -> Bool {
        let regel: Set<String> = ["dateiname", "bestand", "disc", "wikidata", "tmdb"]
        return i.status != .bestaetigt && !i.gesperrt && i.tmdbId == nil && i.wikidataId == nil
            && regel.contains(i.herkunft?.rawValue ?? "dateiname")
    }

    /// Einmal je `zuordnungStand` und Bestandsliste: unberuehrte Titel mit genau einer Fassung neu
    /// vorschlagen; ein Serien-Abbild wird dabei in Folgen geteilt (der alte Titel wird die erste
    /// Folge, Fortschritt bleibt dort). Notizen des Nutzers bleiben. Liefert die Zahl geaenderter Titel.
    @discardableResult
    func zuordnungNachziehen(erzwingen: Bool = false) async throws -> Int {
        let stand = "\(Self.zuordnungStand):\(bestand?.eintraege.count ?? 0)"
        if !erzwingen, try db.meta("zuordnung_stand") == stand { return 0 }
        let (geaendert, kandidaten) = try await neuVorschlagen(nur: nil)
        try db.mitSperre {
            try db.ausfuehren("INSERT OR REPLACE INTO meta VALUES ('zuordnung_stand', '\(stand)')")
        }
        if !geaendert.isEmpty { logger.info("Zuordnung: \(geaendert.count) von \(kandidaten) unberuehrten Titeln neu vorgeschlagen") }
        return geaendert.count
    }

    /// Hat sich mit dem Umzug geaendert, was die Zuordnung aus dem Pfad liest (Namensmuster, Eintrag der Bestandsliste)?
    /// Ein Verschieben in einen anderen Ordner bei gleichem Namen aendert meist nichts; dann bleibt der Titel, wie er ist.
    func umzugAendertVorschlag(_ z: Umzug) -> Bool {
        func teile(_ pfad: String) -> (name: String, ordner: String?) {
            let t = pfad.split(separator: "/").map(String.init)
            return (t.last ?? pfad, t.count > 1 ? t[t.count - 2] : nil)
        }
        let a = teile(z.vonPfad), b = teile(z.nachPfad)
        let sa = Zuordnung.stamm(a.name), sb = Zuordnung.stamm(b.name)
        if Zuordnung.muster(sa) != Zuordnung.muster(sb) { return true }
        guard let bestand else { return false }
        return bestand.eintrag(stamm: sa, ordner: a.ordner)?.0 != bestand.eintrag(stamm: sb, ordner: b.ordner)?.0
    }

    /// Nach einem Umzug (Katalog+Umzug; Server-Sitzung 57): heisst die Datei jetzt anders, wird ein unberuehrter Titel
    /// aus dem neuen Namen neu vorgeschlagen, wie `zuordnungNachziehen` es fuer alle tut. Vorher blieb der Titel beim
    /// alten Namen, bis sich `zuordnungStand` aenderte (am Pi: "Sol Levante (2020) SDR" ohne Jahr, nach dem Umbenennen
    /// in "Sol Levante (2020) - SDR" unveraendert). Bestaetigte, gesperrte und von Hand gesetzte Titel bleiben.
    /// Liefert die geaenderten Titel.
    @discardableResult
    func zuordnungNachUmzug(_ umzuege: [Umzug]) async throws -> [Int64] {
        let orte = Set(umzuege.filter { !$0.nurSidecar && umzugAendertVorschlag($0) }.map(\.datei))
        guard !orte.isEmpty else { return [] }
        let (geaendert, _) = try await neuVorschlagen(nur: orte)
        if !geaendert.isEmpty {
            logger.info("Zuordnung: \(geaendert.count) Titel nach dem Umbenennen neu vorgeschlagen (\(geaendert.map(Self.titelKennung).joined(separator: ", ")))")
        }
        return geaendert
    }

    /// Unberuehrte Titel mit genau einer Fassung (an den Dateien `nur`, ohne Angabe alle) neu vorschlagen.
    /// Liefert die geaenderten Titel und die Zahl der geprueften.
    private func neuVorschlagen(nur: Set<Int64>?) async throws -> (geaendert: [Int64], kandidaten: Int) {
        struct Kandidat { var titel: Int64; var fassung: Int64; var playlist: String; var ort: Ort; var identitaet: Identitaet }
        let kandidaten: [Kandidat] = try db.mitSperre {
            let s = try db.anweisung("""
                SELECT t.id, t.identitaet, f.id, f.playlist, f.ort FROM titel t JOIN fassung f ON f.titel = t.id
                WHERE (SELECT count(*) FROM fassung x WHERE x.titel = t.id) = 1
                  AND (SELECT count(*) FROM fassung y WHERE y.ort = f.ort) = 1 ORDER BY t.id
                """)
            var roh: [(Int64, Identitaet, Int64, String, Int64)] = []
            while try s.zeile() { roh.append((s.zahl(0), try Self.ausJSON(Identitaet.self, s.text(1)), s.zahl(2), s.text(3), s.zahl(4))) }
            var r: [Kandidat] = []
            for (t, i, f, p, o) in roh where nur?.contains(o) ?? true {
                guard let ort = try orte("SELECT id, quelle, pfad, groesse, geaendert FROM datei WHERE id = ?", o).first,
                      Self.unberuehrt(i, dateiname: ort.name) else { continue }
                r.append(Kandidat(titel: t, fassung: f, playlist: p, ort: ort, identitaet: i))
            }
            return r
        }
        var geaendert: [Int64] = []
        for k in kandidaten {
            let art = Technikleser.dateiArt(k.ort.pfad)
            var technik: [String?: Technikleser.Ergebnis] = [:]
            guard let t = try fassungTechnik(k.fassung) else { continue }
            technik[nil] = Technikleser.Ergebnis(technik: t, art: art, playlist: k.playlist.isEmpty ? nil : k.playlist)
            if art == .iso || art == .img, let erg = try? await Technikleser.lies(pfad: k.ort.vollerPfad, groesse: k.ort.groesse) {
                // Disc-Hinweise stehen nicht in der gespeicherten Technik: Kopf neu lesen.
                technik[nil] = erg
            }
            var v = Zuordnung.vorschlag(hinweise(k.ort, technik[nil]!))
            let notizen = k.identitaet.belege.filter { $0.quelle == .nutzer }
            v.identitaet.belege += notizen
            if v.folgen.isEmpty, v.identitaet == k.identitaet, v.art == .film { continue }
            await folgenTechnik(v, k.ort, &technik)
            let jetzt = Posix.jetzt
            let neue: [Int64] = try db.mitSperre {
                try db.transaktion {
                    var neue: [Int64] = []
                    let erste = v.folgen.first
                    var i = erste.map { Zuordnung.folgenIdentitaet(v, $0, index: 0) } ?? v.identitaet
                    if erste != nil { i.belege += notizen.filter { !i.belege.contains($0) } }
                    let s = try db.anweisung("UPDATE titel SET identitaet = ?, art = ?, version = version + 1, geaendert = ? WHERE id = ?")
                    s.binde(1, try Self.json(i)); s.binde(2, (erste == nil ? v.art : .folge).rawValue); s.binde(3, jetzt); s.binde(4, k.titel)
                    try s.fertig()
                    if let erste {
                        let erg = technik[erste.playlist] ?? technik[nil]!
                        let u = try db.anweisung("UPDATE fassung SET playlist = ?, technik = ?, art = ? WHERE id = ?")
                        u.binde(1, erste.playlist); u.binde(2, try Self.json(erg.technik)); u.binde(3, erg.art.rawValue); u.binde(4, k.fassung)
                        try u.fertig()
                        for (n, f) in v.folgen.enumerated().dropFirst() {
                            let e = technik[f.playlist] ?? technik[nil]!
                            let tid = try titelAnlegen(art: .folge, Zuordnung.folgenIdentitaet(v, f, index: n), jetzt: jetzt)
                            try fassungAnlegen(titel: tid, ort: k.ort.id, playlist: f.playlist, rolle: .original, art: e.art, technik: e.technik)
                            neue.append(tid)
                        }
                    }
                    return neue
                }
            }
            vergessen(titel: [k.titel] + neue)
            geaendert.append(k.titel)
            ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(k.titel))])
            for t in neue { ereignisse?.senden(.titelNeu, ["titel_id": .text(Self.titelKennung(t))]) }
            sidecarsSchreiben(titel: k.titel)
        }
        return (geaendert, kandidaten.count)
    }

    func fassungTechnik(_ f: Int64) throws -> Technik? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT technik FROM fassung WHERE id = ?")
            s.binde(1, f)
            return try s.zeile() ? try Self.ausJSON(Technik.self, s.text(0)) : nil
        }
    }
}
