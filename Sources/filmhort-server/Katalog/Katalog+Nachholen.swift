import FilmhortProtokoll

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: Sidecars nachholen und nicht lesbare Dateien (Server-Sitzung 65, Lauf 59)
//
// Am Pi lief der erste Start unter systemd, bevor der Dienstnutzer in der Gruppe der Quellen war: 364 Sidecars kamen
// nicht auf die Platte ("Permission denied"), und nach dem Nachzug der Gruppe schrieb der Server sie nicht noch einmal.
// Seither merkt sich der Katalog die Titel, deren Sidecar scheiterte, und versucht es nach jedem vollen Einlesen
// erneut (ohne je Datei wieder zu warnen). Alle Sidecars einmal neu zu schreiben, ist mit Absicht nicht gebaut: neben
// einem falschen Doppel (Katalog+Doppel) schriebe das die fremden Titel neben die fremde Datei, also genau den Zustand,
// den die Reparatur aufloesen soll. Was vor diesem Stand scheiterte, kommt erst mit der naechsten Aenderung des Titels.
//
// Im selben Lauf waren 143 Abbilder fuer den Dienstnutzer nicht lesbar (0600 eines anderen Nutzers). Das Einlesen
// bemerkte es nicht, weil es die Technik schon kannte; erst Stream und HLS scheiterten mit 500. Nach jedem vollen
// Einlesen prueft der Server deshalb fuer jede vorhandene Datei das Leserecht (`access`, liest nichts), nennt die
// Zahl je Quelle in `GET /quellen` (`nicht_lesbar`) und schreibt beim Wechsel eine Warnung ins Log.

extension Katalog {
    static let sidecarOffenMeta = "sidecar_offen"

    /// Merkt sich, ob die Sidecar eines Titels geschrieben ist (aus `sidecarsSchreiben`).
    func sidecarErgebnis(titel n: Int64, gescheitert: Bool) {
        db.mitSperre {
            if sidecarOffen == nil { sidecarOffen = Self.sidecarOffenLesen(db) }
            if gescheitert { sidecarOffen?.insert(n) } else { sidecarOffen?.remove(n) }
        }
    }

    /// Ohne Sperre (Aufrufer haelt sie).
    private static func sidecarOffenLesen(_ db: Datenbank) -> Set<Int64> {
        guard let s = try? db.anweisung("SELECT wert FROM meta WHERE schluessel = ?") else { return [] }
        s.binde(1, sidecarOffenMeta)
        guard (try? s.zeile()) == true, let l = try? ausJSON([Int64].self, s.text(0)) else { return [] }
        return Set(l)
    }

    /// Nach einem vollen Einlesen: gescheiterte Sidecars noch einmal schreiben, Stand in `meta`.
    /// Liefert (geschrieben, Titel weiter offen).
    @discardableResult
    func sidecarsNachholen() -> (geschrieben: Int, offen: Int) {
        guard sidecarsAn else { return (0, 0) }
        let vorher: Set<Int64> = db.mitSperre {
            if sidecarOffen == nil { sidecarOffen = Self.sidecarOffenLesen(db) }
            return sidecarOffen ?? []
        }
        var geschrieben = 0
        for t in vorher.sorted() { geschrieben += sidecarsSchreiben(titel: t, leise: true) }
        let nachher: Set<Int64> = db.mitSperre { sidecarOffen ?? [] }
        let gespeichert = (try? db.meta(Self.sidecarOffenMeta)).flatMap { try? Self.ausJSON([Int64].self, $0) }.map(Set.init) ?? []
        if nachher != gespeichert {
            do {
                try db.mitSperre {
                    let s = try db.anweisung("INSERT OR REPLACE INTO meta VALUES (?, ?)")
                    s.binde(1, Self.sidecarOffenMeta); s.binde(2, try Self.json(nachher.sorted()))
                    try s.fertig()
                }
            } catch {
                logger.warning("Sidecars: offene Titel nicht gespeichert: \(error)")
            }
        }
        if !vorher.isEmpty, vorher != nachher {
            logger.info("Sidecars nachgeholt: \(geschrieben) geschrieben, \(nachher.count) Titel weiter nicht schreibbar")
        }
        return (geschrieben, nachher.count)
    }

    /// Nach einem vollen Einlesen: vorhandene Dateien je erreichbarer Quelle, die der Server nicht lesen darf.
    func lesbarkeitPruefen(_ quellen: [Quelle]) {
        let erreichbar = erreichbarkeit()
        var neu: [String: [String]] = [:]
        for q in quellen where erreichbar[q.pfad] == true {
            let pfade: [String] = (try? db.mitSperre { () throws -> [String] in
                var r: [String] = []
                let s = try db.anweisung("SELECT pfad FROM datei WHERE quelle = ? AND fehlt IS NULL ORDER BY pfad")
                s.binde(1, q.pfad)
                while try s.zeile() { r.append(s.text(0)) }
                return r
            }) ?? []
            let weg = pfade.filter { access(q.pfad + "/" + $0, R_OK) != 0 && errno == EACCES }
            if !weg.isEmpty { neu[q.pfad] = weg }
        }
        let alt: [String: [String]] = db.mitSperre { let a = nichtLesbar; nichtLesbar = neu; return a }
        for q in quellen where alt[q.pfad] != neu[q.pfad] {
            if let l = neu[q.pfad] {
                logger.warning("Quelle \(q.name): \(l.count) Dateien fuer den Server nicht lesbar (Leserecht fehlt): \(l.prefix(3).joined(separator: ", "))\(l.count > 3 ? ", ..." : ""); Stream und HLS scheitern dort, Abhilfe docs/betrieb.md (Rechte der Quellen)")
            } else if alt[q.pfad] != nil {
                logger.notice("Quelle \(q.name): alle Dateien wieder lesbar")
            }
        }
    }
}
