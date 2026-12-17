import FilmhortProtokoll

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: Pruefsummen beim Scannen (Server-Sitzung 27, Auftrag 21 Punkt 3)
//
// `POST /quellen/{id}/scannen` mit `pruefsummen: true` rechnet nach dem Einlesen SHA-256 ueber jede Video- und
// Abbilddatei des Scans, die noch keine hat (neu, geaendert oder nie gerechnet). Die Summe steht in
// `datei.sha256`, faellt weg, sobald sich Groesse oder Aenderungszeit aendern (wie die Kopfsumme), und geht in
// `Datei.sha256`, `Speicherort.sha256`, `Quelleneintrag.sha256`, die Sidecar und den Export.
//
// Gedrosselt wie der Umwandler: ausserhalb von `umwandlung_nachtfenster` wartet der Scan; waehrend eines Streams
// liest er durch die Lesebremse (Lesebremse.swift, wie die Technik beim Einlesen). Abbrechen ueber
// `DELETE /auftraege/{id}`; schon gerechnete Summen bleiben. Das Einlesen anderer Quellen wartet nicht
// darauf: die Summen laufen ausserhalb der Reihe der Einlesen.

extension Katalog {
    /// Je `pread` gelesene Bytes.
    static let pruefStueck = 1 << 20

    /// Ergebnis von `pruefsummenRechnen`.
    struct Pruefsummenlauf: Sendable, Equatable {
        var gerechnet = 0
        /// Waehrend des Lesens geaendert, verschwunden oder nicht lesbar.
        var uebersprungen = 0
        var abgebrochen = false
    }

    /// Dateien eines Scans ohne SHA-256 (ohne Doppel, ohne fehlende, ohne `.teil`), nach Pfad.
    func pruefsummenOffen(_ q: Quelle, unterordner: String?) throws -> [Ort] {
        try db.mitSperre { () throws -> [Ort] in
            let s = try db.anweisung("""
                SELECT id, pfad, groesse, geaendert FROM datei
                WHERE quelle = ? AND sha256 IS NULL AND doppel_von IS NULL AND fehlt IS NULL ORDER BY pfad
                """)
            s.binde(1, q.pfad)
            var r: [Ort] = []
            while try s.zeile() {
                let p = s.text(1)
                guard ["video", "abbild"].contains(Medienart.art(p)), !p.hasSuffix(".teil"),
                      unterordner.map({ Self.liegtUnter(p, $0) }) ?? true else { continue }
                r.append(Ort(id: s.zahl(0), quelle: q.name, pfad: p, groesse: UInt64(s.zahl(2)), geaendert: s.zahl(3),
                             vollerPfad: q.pfad + "/" + p, quellpfad: q.pfad))
            }
            return r
        }
    }

    /// SHA-256 der ganzen Datei, oder nil, wenn sie nicht lesbar ist oder nicht mehr `groesse`/`geaendert` hat.
    /// `stueck` nach jedem gelesenen Stueck (Bytes); liefert es false, endet das Lesen mit nil.
    /// Wird die Datei waehrend des Lesens verschoben oder umbenannt (Server-Sitzung 41), gilt die Summe trotzdem:
    /// gelesen wurde ueber den offenen Deskriptor dieselbe Datei, Groesse und Zeit sind unveraendert, und das
    /// Einlesen zieht die Zeile mit ihrer Summe an den neuen Pfad (Umzug). Liegt am alten Pfad inzwischen eine
    /// andere Datei, gilt sie nicht.
    /// `lesen` (Server-Sitzung 43): liest ein Stueck (Deskriptor, Versatz, Laenge) anderswo, etwa auf einem Thread mit
    /// niedriger Prioritaet (`Lesebremse.imHintergrund`); nil oder leer heisst Fehler. Ohne: `pread` hier.
    static func pruefsumme(_ pfad: String, groesse: UInt64, geaendert: Int64,
                           lesen: (@Sendable (Int32, off_t, Int) async -> [UInt8]?)? = nil,
                           stueck: (Int) async -> Bool) async -> String? {
        let fd = open(pfad, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var offen = stat()
        guard fstat(fd, &offen) == 0, UInt64(offen.st_size) == groesse else { return nil }
        func gleich() -> Bool {
            var st = stat()
            guard fstat(fd, &st) == 0, UInt64(st.st_size) == groesse, Posix.info(st).geaendert == geaendert else { return false }
            var amPfad = stat()
            if stat(pfad, &amPfad) != 0 { return errno == ENOENT }   // verschoben oder geloescht: die gelesene Datei zaehlt
            return amPfad.st_dev == st.st_dev && amPfad.st_ino == st.st_ino
        }
        guard gleich() else { return nil }
        var h = SHA256()
        var puffer = [UInt8](repeating: 0, count: pruefStueck)
        var ab: off_t = 0
        while UInt64(ab) < groesse {
            let r: Int
            if let lesen {
                guard let d = await lesen(fd, ab, pruefStueck), !d.isEmpty else { return nil }
                h.update(d)
                r = d.count
            } else {
                r = puffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, pruefStueck, ab) }
                guard r > 0 else { return nil }
                puffer.withUnsafeBufferPointer { h.update(UnsafeBufferPointer(rebasing: $0[0..<r])) }
            }
            ab += off_t(r)
            guard await stueck(r) else { return nil }
        }
        guard gleich() else { return nil }
        return hex(h.finalize()).lowercased()
    }

    /// Ein Stueck mit `pread` (kuerzer am Dateiende); leer bei Fehler oder Ende.
    static func stueckLesen(_ fd: Int32, _ ab: off_t, _ n: Int) -> [UInt8] {
        var puffer = [UInt8](repeating: 0, count: n)
        let r = puffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, n, ab) }
        guard r > 0 else { return [] }
        if r < n { puffer.removeLast(n - r) }
        return puffer
    }

    /// Rechnet die offenen Summen fuer Scan `n` und schreibt Fortschritt und Meldung in den Auftrag.
    func pruefsummenRechnen(_ n: Int64, _ q: Quelle, unterordner: String?) async -> Pruefsummenlauf {
        var lauf = Pruefsummenlauf()
        guard let offen = try? pruefsummenOffen(q, unterordner: unterordner) else { return lauf }
        let gesamt = offen.reduce(UInt64(0)) { $0 + $1.groesse }
        var fertigBytes: UInt64 = 0
        var gemeldet = Anfragegrenze.uhr()
        func gb(_ b: UInt64) -> JSONWert { .zahl((Double(b) / 1e9 * 10).rounded() / 10) }
        func stand(_ i: Int) {
            scanStand(n, .laeuft, Meldung("scan_pruefsummen", ["fertig": .ganz(i), "gesamt": .ganz(offen.count),
                                                               "gb_fertig": gb(fertigBytes), "gb_gesamt": gb(gesamt)]),
                      fortschritt: gesamt == 0 ? 1 : min(0.999, Double(fertigBytes) / Double(gesamt)))
        }
        func abgebrochen() -> Bool { (try? db.mitSperre { try auftragRoh(n)?.0.status }) == .abgebrochen }
        /// Ausserhalb des Nachtfensters warten; false, wenn abgebrochen.
        func fenster(_ i: Int) async -> Bool {
            var gemeldetWarten = false
            while let f = db.mitSperre({ umwandlungNachtfenster }), !f.enthaelt(Nachtfenster.minute(Posix.jetzt)) {
                if abgebrochen() { return false }
                if !gemeldetWarten {
                    let text = db.mitSperre { umwandlungNachtfenster.map { Self.uhrzeit($0.von) + "-" + Self.uhrzeit($0.bis) } } ?? ""
                    scanStand(n, .laeuft, Meldung("scan_pruefsummen_wartet", ["nachtfenster": .text(text), "fertig": .ganz(i),
                                                                              "gesamt": .ganz(offen.count)]), fortschritt: nil)
                    gemeldetWarten = true
                }
                try? await Task.sleep(for: .seconds(pruefWarteTakt))
            }
            if gemeldetWarten { stand(i) }
            return true
        }
        // Lesen auf einem Thread mit niedriger Prioritaet (Hintergrund.swift), wenn die Bremse welche hat
        let bremse = lesebremse
        let lesen: (@Sendable (Int32, off_t, Int) async -> [UInt8]?)?
        if let bremse, bremse.hintergrund != nil {
            lesen = { @Sendable (fd: Int32, ab: off_t, n: Int) async -> [UInt8]? in
                try? await bremse.imHintergrund { () -> [UInt8] in Self.stueckLesen(fd, ab, n) }
            }
        } else { lesen = nil }
        stand(0)
        for (i, o) in offen.enumerated() {
            guard await fenster(i), !abgebrochen() else { lauf.abgebrochen = true; break }
            var weiter = true
            var erstes = true
            let summe = await Self.pruefsumme(o.vollerPfad, groesse: o.groesse, geaendert: o.geaendert, lesen: lesen) { [self] r in
                fertigBytes += UInt64(r)
                if Anfragegrenze.uhr() - gemeldet >= 2 {
                    gemeldet = Anfragegrenze.uhr()
                    if abgebrochen() { weiter = false; return false }
                    stand(i)
                    guard await fenster(i) else { weiter = false; return false }
                }
                // Am Stueck gelesen: nur der erste Zugriff einer Datei kostet die Kopfbewegung (Lesebremse.swift)
                await lesebremse?.gelesen(r, .pruefsumme, folgt: !erstes)
                erstes = false
                return true
            }
            guard weiter else { lauf.abgebrochen = true; break }
            guard let summe else { lauf.uebersprungen += 1; continue }
            let geschrieben = (try? db.mitSperre { () throws -> Bool in
                let u = try db.anweisung("UPDATE datei SET sha256 = ? WHERE id = ? AND groesse = ? AND geaendert = ?")
                u.binde(1, summe); u.binde(2, o.id); u.binde(3, Int64(o.groesse)); u.binde(4, o.geaendert)
                try u.fertig()
                return db.geaenderteZeilen == 1
            }) ?? false
            guard geschrieben else { lauf.uebersprungen += 1; continue }
            lauf.gerechnet += 1
            // Waehrend des Lesens verschoben: keine Sidecar neben den alten Pfad schreiben (dort waere sie
            // verwaist); das Einlesen zieht die Zeile samt Summe um und schreibt die Sidecar am neuen Ort.
            guard Posix.info(o.vollerPfad) != nil else {
                logger.info("SHA-256 \(q.name)/\(o.pfad): waehrend des Lesens verschoben, Summe gilt, Sidecar mit dem Umzug")
                continue
            }
            // Sidecar mit `datei.sha256`, fuer jeden Titel dieser Datei
            let titel = (try? db.mitSperre { () throws -> [Int64] in
                let s = try db.anweisung("SELECT DISTINCT titel FROM fassung WHERE ort = ?")
                s.binde(1, o.id)
                var r: [Int64] = []
                while try s.zeile() { r.append(s.zahl(0)) }
                return r
            }) ?? []
            for t in titel { sidecarsSchreiben(titel: t) }
            if !titel.isEmpty { db.mitSperre { titelSpeicher = nil } }
        }
        if lauf.gerechnet > 0 || lauf.uebersprungen > 0 {
            logger.info("SHA-256 \(q.name)\(unterordner.map { "/" + $0 } ?? ""): \(lauf.gerechnet) gerechnet, \(lauf.uebersprungen) uebersprungen\(lauf.abgebrochen ? ", abgebrochen" : "")")
        }
        return lauf
    }
}
