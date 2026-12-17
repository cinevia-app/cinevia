import FilmhortProtokoll

// MARK: Umwandler-Ergebnisse ueber einen Neustart (Server-Sitzung 41, Auftrag 35 Punkt 4)
//
// Ein Ergebnis kommt als `<ziel>.teil` in die Quelle (hochgeladen oder vom Umwandler selbst geschrieben). Der
// Server liest seine Technik, benennt es in `<ziel>` um und traegt es als Fassung ein, dann schreibt er die
// Sidecars. Faellt er (Stromausfall am Pi) zwischen Umbenennen und Eintragen aus, laege `<ziel>` ohne Fassung in
// der Quelle, und das naechste Einlesen machte daraus einen neuen Film (zweiter Titel, Sidecar ohne die
// Fassung). Deshalb vermerkt der Server das Ziel vor dem Umbenennen im Auftrag (`ergebnis_ziel`) und holt beim
// Start, vor dem ersten Einlesen, nach, was liegen blieb. Faellt er nach dem Eintragen, vor den Sidecars aus,
// schreibt der Start die Sidecars der Titel mit laufendem Auftrag und Ergebnis noch einmal.

extension Katalog {
    private struct Vermerk: Codable { var quelle: String; var pfad: String }

    /// Vor dem Umbenennen von `.teil`: wohin das Ergebnis kommt.
    func ergebnisZielVermerken(_ z: ErgebnisZiel) throws {
        let text = try Self.json(Vermerk(quelle: z.quellpfad, pfad: z.pfad))
        try db.mitSperre {
            let u = try db.anweisung("UPDATE auftrag SET ergebnis_ziel = ? WHERE id = ?")
            u.binde(1, text); u.binde(2, z.auftrag)
            try u.fertig()
        }
    }

    /// Beim Start vor dem ersten Einlesen. Gibt die Zahl der nachgetragenen Ergebnisse zurueck.
    @discardableResult
    func ergebnisseNachholen(jetzt: Int64) async -> Int {
        let offen: [(Int64, String)] = (try? db.mitSperre { () throws -> [(Int64, String)] in
            let s = try db.anweisung("SELECT id, ergebnis_ziel FROM auftrag WHERE ergebnis_ziel IS NOT NULL AND ergebnis IS NULL")
            var r: [(Int64, String)] = []
            while try s.zeile() { r.append((s.zahl(0), s.text(1))) }
            return r
        }) ?? []
        var nachgetragen = 0
        for (n, text) in offen {
            let kennung = Self.auftragKennung(n)
            guard let v = try? Self.ausJSON(Vermerk.self, text),
                  let (a, titel, fassung, _, _) = try? db.mitSperre({ try auftragRoh(n) }) else { continue }
            let z = ErgebnisZiel(auftrag: n, titel: titel, original: fassung, quellpfad: v.quelle, pfad: v.pfad,
                                 bezeichnung: Self.dateinamenteil(Self.bezeichnung(a)), anlage: a.anlage)
            guard let info = Posix.info(z.voll) else {
                // nicht umbenannt: der Umwandler liefert noch einmal (`.teil` bleibt fuer ihn liegen)
                logger.info("Ergebnis \(kennung): \(z.pfad) nicht da, der Umwandler liefert es noch einmal")
                ergebnisZielLoeschen(n)
                continue
            }
            do {
                let e = try await Technikleser.lies(pfad: z.voll, groesse: info.groesse, art: Technikleser.dateiArt(z.voll))
                if let grund = Self.ergebnisPruefen(e.technik, z.anlage) {
                    logger.warning("Ergebnis \(kennung): \(z.pfad) passt nicht zum Auftrag (\(grund.text)), bleibt liegen")
                    ergebnisZielLoeschen(n)
                    continue
                }
                let d = try ergebnisAnnehmen(z, e, info: info, jetzt: jetzt)
                nachgetragen += 1
                logger.notice("Ergebnis \(kennung): \(z.pfad) nach dem Neustart als \(d.id) eingetragen (vor dem Ausfall umbenannt, nicht eingetragen)")
            } catch {
                logger.warning("Ergebnis \(kennung): \(z.pfad) nicht nachgetragen: \(error)")
            }
        }
        // Eingetragen, aber vielleicht ohne Sidecar: die Titel laufender Auftraege mit Ergebnis neu schreiben
        let titel = (try? db.mitSperre { () throws -> [Int64] in
            let s = try db.anweisung("SELECT DISTINCT titel FROM auftrag WHERE status = 'laeuft' AND ergebnis IS NOT NULL")
            var r: [Int64] = []
            while try s.zeile() { r.append(s.zahl(0)) }
            return r
        }) ?? []
        for t in titel { sidecarsSchreiben(titel: t, jetzt: jetzt) }
        return nachgetragen
    }

    private func ergebnisZielLoeschen(_ n: Int64) {
        try? db.mitSperre {
            let u = try db.anweisung("UPDATE auftrag SET ergebnis_ziel = NULL WHERE id = ?")
            u.binde(1, n)
            try u.fertig()
        }
    }
}
