import FilmhortProtokoll

/// Warum ein Scan nicht angelegt wird (`POST /quellen/{id}/scannen`, MCP `quelle_scannen`).
enum ScanFehler: Error {
    /// Fuer die Quelle laeuft schon einer (409 mit dessen `auftrag_id`).
    case laeuftSchon(Auftrag)
    /// `pfad` ist kein Unterordner der Quelle (absolut, `.`/`..`, versteckt, Link).
    case pfadUngueltig
    /// Den Ordner gibt es nicht (404).
    case ordnerFehlt(String)
}

/// Scans als Auftraege (Server-Sitzung 26, Auftrag 20 Punkt 2). Ein Scan steht wie die Auftraege des
/// Umwandlers in der Tabelle `auftrag` (`art = 'scan'`, ohne Titel und Fassung), damit `GET /auftraege/{id}`
/// und `/ereignisse` ihn zeigen; der Umwandler holt ihn nie ab, und Warteschlange und Uebersicht
/// lassen ihn aus. Er laeuft im Server selbst, in der Reihe der anderen Einlesen (Zeitplan, Beobachter):
/// `wartet`, bis die Reihe frei ist, dann `laeuft`, dann `fertig` oder `fehler`.
extension Katalog {
    /// `pfad` aus `ScanAnfrage` oder `GET /quellen/{id}/inhalt` pruefen: relativ zur Quelle, jedes Stueck
    /// ein Ordner, kein Link (ausser einem, dem das Einlesen gefolgt ist), nicht versteckt (ausser `.umwandlungen` direkt in der Quelle, das das
    /// Einlesen auch liest). nil: die ganze Quelle.
    static func unterordner(_ q: Quelle, _ pfad: String?, gefolgt: Set<String> = []) throws -> String? {
        guard let roh = pfad else { return nil }
        let teile = roh.split(separator: "/").map(String.init)
        guard !teile.isEmpty else { return nil }
        guard !roh.hasPrefix("/"), !roh.contains("\0") else { throw ScanFehler.pfadUngueltig }
        for (i, t) in teile.enumerated() where t == "." || t == ".." || (t.hasPrefix(".") && !(i == 0 && t == Posix.umwandlungsordner)) {
            throw ScanFehler.pfadUngueltig
        }
        var p = q.pfad
        for t in teile {
            p += "/" + t
            // Ein Ordner-Link nur, wenn das Einlesen ihm gefolgt ist (`gefolgt`, Linkregel.swift)
            if Posix.istLink(p), !gefolgt.contains(p) { throw ScanFehler.pfadUngueltig }
            guard Posix.info(p)?.istVerzeichnis == true else { throw ScanFehler.ordnerFehlt(teile.joined(separator: "/")) }
        }
        return teile.joined(separator: "/")
    }

    /// Legt den Scan an (`wartet`) oder wirft `laeuftSchon`. Pruefen und Anlegen in einer Transaktion,
    /// damit zwei gleichzeitige Anfragen nicht zwei Scans derselben Quelle anlegen.
    func scanAnlegen(_ q: Quelle, unterordner: String?, pruefsummen: Bool, jetzt: Int64) throws -> Auftrag {
        var p: [String: JSONWert] = [:]
        if let unterordner { p["pfad"] = .text(unterordner) }
        if pruefsummen { p["pruefsummen"] = .bool(true) }
        let json = try Self.json(AuftragAnlage(art: .scan, quelleId: q.id, parameter: p.isEmpty ? nil : p))
        let m = Meldung("scan_wartet")
        let a = try db.mitSperre { () throws -> Auftrag in
            try db.transaktion {
                let s = try db.anweisung("""
                    SELECT \(Self.spalten) FROM auftrag
                    WHERE art = 'scan' AND status IN ('wartet', 'laeuft') AND json_extract(anlage, '$.quelle_id') = ? LIMIT 1
                    """)
                s.binde(1, q.id)
                if try s.zeile() { throw ScanFehler.laeuftSchon(try auftragAus(s)) }
                let i = try db.anweisung("INSERT INTO auftrag (art, status, anlage, fortschritt, meldung, meldung_code, angelegt) VALUES ('scan', 'wartet', ?, 0, ?, ?, ?)")
                i.binde(1, json); i.binde(2, m.text); i.binde(3, m.code); i.binde(4, jetzt)
                try i.fertig()
                return try auftragRoh(db.letzteZeile)!.0
            }
        }
        melde(a)
        return a
    }

    /// Fuehrt einen angelegten Scan aus und liefert ihn beendet (`fertig` oder `fehler`). Ereignisse
    /// `scan.begonnen` und `scan.beendet` (mit `neu`, `geaendert`, `entfernt`) und `auftrag.geaendert`.
    @discardableResult
    func scanAusfuehren(_ a: Auftrag, _ q: Quelle) async -> Auftrag {
        guard let n = Zugang.nummer(a.id, praefix: "auf-") else { return a }
        let unterordner = a.parameter?["pfad"]?.text
        let pruefsummen = a.parameter?["pruefsummen"] == .bool(true)
        let basis: [String: JSONWert] = ["auftrag_id": .text(a.id), "quelle_id": .text(q.id)]
        do {
            let e = try await einlesen(quellen, nur: q, unterordner: unterordner, begonnen: { [self] in
                scanStand(n, .laeuft, Meldung("scan_liest", ["quelle_id": .text(q.id), "unterordner": .text(unterordner.map { " (\($0))" } ?? "")]), fortschritt: 0)
                ereignisse?.senden(.scanBegonnen, basis)
            })
            var werte: [String: JSONWert] = ["gesamt": .ganz(e.gesamt), "neu": .ganz(e.neu), "geaendert": .ganz(e.geaendert),
                                             "entfernt": .ganz(e.entfernt), "titel_neu": .ganz(e.titelNeu), "titel_entfernt": .ganz(e.titelEntfernt)]
            var code = "scan_fertig"
            if pruefsummen {
                let p = await pruefsummenRechnen(n, q, unterordner: unterordner)
                if p.abgebrochen {
                    ereignisse?.senden(.scanBeendet, basis)
                    return (try? db.mitSperre { try auftragRoh(n)?.0 }) ?? a
                }
                werte["pruefsummen"] = .ganz(p.gerechnet); werte["uebersprungen"] = .ganz(p.uebersprungen)
                code = "scan_fertig_mit_pruefsummen"
            }
            let r = scanStand(n, .fertig, Meldung(code, werte), fortschritt: 1)
            ereignisse?.senden(.scanBeendet, basis.merging(["fortschritt": .zahl(1), "neu": .ganz(e.neu), "geaendert": .ganz(e.geaendert),
                                                            "entfernt": .ganz(e.entfernt)]) { a, _ in a })
            return r ?? a
        } catch {
            logger.error("Scan \(a.id) (\(q.name)): \(error)")
            let r = scanStand(n, .fehler, Meldung("scan_fehler", ["fehler": .text("\(error)")]), fortschritt: nil)
            ereignisse?.senden(.scanBeendet, basis)
            return r ?? a
        }
    }

    /// Stand eines Scans schreiben und melden (`auftrag.geaendert`).
    @discardableResult
    func scanStand(_ n: Int64, _ status: AuftragStatus, _ m: Meldung, fortschritt: Double?, jetzt: Int64 = Posix.jetzt) -> Auftrag? {
        let werte = m.werteOderNil.flatMap { try? Self.json($0) }
        let a = try? db.mitSperre { () throws -> Auftrag? in
            let u = try db.anweisung("""
                UPDATE auftrag SET status = ?1, fortschritt = coalesce(?2, fortschritt), meldung = ?3, meldung_code = ?4, meldung_werte = ?5,
                    begonnen = CASE WHEN ?1 = 'laeuft' THEN ?6 ELSE begonnen END,
                    beendet = CASE WHEN ?1 IN ('fertig', 'fehler') THEN ?6 ELSE beendet END
                WHERE id = ?7 AND art = 'scan' AND status IN ('wartet', 'laeuft')
                """)
            u.binde(1, status.rawValue)
            if let fortschritt { u.binde(2, fortschritt) }
            u.binde(3, m.text); u.binde(4, m.code)
            if let werte { u.binde(5, werte) }
            u.binde(6, jetzt); u.binde(7, n)
            try u.fertig()
            return try auftragRoh(n)?.0
        }
        if let a { melde(a) }
        return a ?? nil
    }

    /// Beim Start: Scans, die beim letzten Ende noch offen waren, sind verloren (`fehler`). Nur der
    /// laufende Server ruft das auf, nicht `sichern` oder `export`, die denselben Katalog oeffnen.
    func offeneScansBeenden(jetzt: Int64) throws {
        let m = Meldung("scan_neustart")
        try db.mitSperre {
            let u = try db.anweisung("UPDATE auftrag SET status = 'fehler', meldung = ?, meldung_code = ?, meldung_werte = NULL, beendet = ? WHERE art = 'scan' AND status IN ('wartet', 'laeuft')")
            u.binde(1, m.text); u.binde(2, m.code); u.binde(3, jetzt)
            try u.fertig()
        }
    }
}

// MARK: Inhalt einer Quelle

extension Katalog {
    /// `GET /quellen/{id}/inhalt` (Server-Sitzung 26): jede Datei unter der Quelle (oder `unterordner`),
    /// wie sie auf dem Datentraeger liegt, nach `pfad` sortiert; versteckte Eintraege und nicht verfolgte Ordner-Links wie
    /// beim Einlesen nicht, Sidecars schon. Dazu aus dem Katalog die Fassungen (`datei_ids`, bei Hardlinks
    /// und Links die der Hauptdatei), der Sidecar-Zustand und `verfuegbar_grund`. `ab` aus dem Cursor `s<n>`.
    func quelleInhalt(_ q: Quelle, unterordner: String?, medienarten: Set<String>, sidecar: String?, limit: Int, ab: Int) throws -> Liste<Quelleneintrag> {
        let wurzel = unterordner.map { q.pfad + "/" + $0 } ?? q.pfad
        var eintraege: [Quelleneintrag] = []
        let gefolgt = gefolgteOrdner
        func lauf(_ rel: String) {
            let voll = rel.isEmpty ? wurzel : wurzel + "/" + rel
            let namen = Posix.eintraege(voll)
            let da = Set(namen)
            for name in namen where !name.hasPrefix(".") || (rel.isEmpty && unterordner == nil && name == Posix.umwandlungsordner) {
                let r = rel.isEmpty ? name : rel + "/" + name
                let p = wurzel + "/" + r
                guard let i = Posix.info(p) else { continue }
                if i.istVerzeichnis {
                    if !Posix.istLink(p) || gefolgt.contains(p) { lauf(r) }
                    continue
                }
                guard i.istDatei else { continue }
                let pfad = unterordner.map { $0 + "/" + r } ?? r
                var e = Quelleneintrag(pfad: pfad, groesse: Int64(i.groesse), geaendertAm: Zeitformat.iso(i.geaendert),
                                       medienart: FilmhortProtokoll.Medienart(rawValue: Medienart.art(name)))
                if name.hasSuffix(Protokoll.sidecarEndung) {
                    let datei = String(name.dropLast(Protokoll.sidecarEndung.count))
                    if !datei.isEmpty, !da.contains(datei) { e.sidecar = "verwaist" }
                } else if ["video", "abbild"].contains(e.medienart.rawValue) {
                    e.sidecar = da.contains(Protokoll.sidecarName(zu: name)) ? "vorhanden" : "fehlt"
                }
                eintraege.append(e)
            }
        }
        lauf("")
        eintraege.sort { $0.pfad < $1.pfad }
        // Fassungen je Pfad aus dem Katalog (fuer eine verwaiste Sidecar die der fehlenden Datei)
        let (fassungen, kopiert, fehlt, summen) = try db.mitSperre { () throws -> ([String: [Int64]], Set<String>, Set<String>, [String: (UInt64, Int64, String)]) in
            let s = try db.anweisung("""
                SELECT d.id, d.pfad, f.id, d.fehlt FROM datei d JOIN fassung f ON f.ort = coalesce(d.doppel_von, d.id)
                WHERE d.quelle = ? ORDER BY f.id
                """)
            s.binde(1, q.pfad)
            var r: [String: [Int64]] = [:], k = Set<String>(), weg = Set<String>()
            while try s.zeile() {
                let pfad = s.text(1)
                r[pfad, default: []].append(s.zahl(2))
                if wirdKopiert.contains(s.zahl(0)) { k.insert(pfad) }
                if s.zahlOderNil(3) != nil { weg.insert(pfad) }
            }
            // SHA-256 aus einem Scan mit `pruefsummen` (bei Doppeln die der Hauptdatei)
            let h = try db.anweisung("""
                SELECT d.pfad, d.groesse, d.geaendert, coalesce(d.sha256, h.sha256) FROM datei d LEFT JOIN datei h ON h.id = d.doppel_von
                WHERE d.quelle = ? AND coalesce(d.sha256, h.sha256) IS NOT NULL
                """)
            h.binde(1, q.pfad)
            var summen: [String: (UInt64, Int64, String)] = [:]
            while try h.zeile() { summen[h.text(0)] = (UInt64(h.zahl(1)), h.zahl(2), h.text(3)) }
            return (r, k, weg, summen)
        }
        for i in eintraege.indices {
            var pfad = eintraege[i].pfad
            if eintraege[i].sidecar == "verwaist" { pfad = String(pfad.dropLast(Protokoll.sidecarEndung.count)) }
            if let f = fassungen[pfad] { eintraege[i].dateiIds = f.map(Self.dateiKennung) }
            if eintraege[i].sidecar == "verwaist" { eintraege[i].verfuegbarGrund = fehlt.contains(pfad) ? "abbild_fehlt" : nil }
            else if kopiert.contains(pfad) { eintraege[i].verfuegbarGrund = "wird_kopiert" }
            // Nur, solange die Datei auf der Platte noch so ist wie beim Rechnen
            if eintraege[i].sidecar != "verwaist", let (g, t, h) = summen[pfad], g == UInt64(eintraege[i].groesse),
               Zeitformat.iso(t) == eintraege[i].geaendertAm { eintraege[i].sha256 = h }
        }
        let gefiltert = eintraege.filter { (medienarten.isEmpty || medienarten.contains($0.medienart.rawValue)) && (sidecar == nil || $0.sidecar == sidecar) }
        let seite = Array(gefiltert.dropFirst(ab).prefix(limit))
        return Liste(seite, weiter: ab + limit < gefiltert.count ? "s\(ab + limit)" : nil)
    }
}
