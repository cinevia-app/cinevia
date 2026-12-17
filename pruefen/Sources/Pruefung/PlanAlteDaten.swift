import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S70 (Server-Sitzung 39): ein Datenverzeichnis, wie es eine aeltere Fassung angelegt hat (0.2.0, 0.3.0 vor der
    /// Einrichtung), mit dem heutigen Server. Mit `--alt-stand DATEI` und ohne die Datei merkt sich der Punkt am alten
    /// Server denselben Stand wie S68 (Server-ID, Schluessel, Zugang, Geraete, Quellen, Titel, Fortschritt, Merkliste,
    /// Einstellungen); Abfragen, die der alte Server nicht kennt (404), und Felder, die er nicht liefert, fehlen im Stand.
    /// Gibt es die Datei, vergleicht er am heutigen Server: jede Abfrage beantwortet, jedes damals gelieferte Feld gleich,
    /// `einrichtung` `fertig` (das Token hat `verwalten`), dasselbe Token gilt, Geraete weiter `gekoppelt`,
    /// `GET /einstellungen` vollstaendig (Vorgaben fuer Felder, die es damals nicht gab). Nur lesend.
    func s70() async throws {
        guard let datei = einstellungen.altStand else {
            throw Ueberspringen(grund: "ohne --alt-stand DATEI (Stand am alten Server merken, mit dem heutigen vergleichen)")
        }
        let t = try token()
        let server = try await klient.anfrage("GET", "/server")
        let auskunft = try? JSONSerialization.jsonObject(with: server.daten) as? [String: Any]
        let version = (auskunft?["software"] as? [String: Any])?["version"] as? String ?? "?"
        var jetzt: [String: Any] = [:]
        var unbekannt: [String] = []
        var roheEinstellungen: [String: Any]?
        for q in Self.standAbfragen {
            let a = try await klient.anfrage("GET", q.pfad, token: t)
            if a.status == 404 { unbekannt.append(q.name); continue }
            if a.status == 403 { throw Ueberspringen(grund: "Token ohne das Recht fuer \(q.pfad) (403); S70 braucht verwalten") }
            guard pruefe(a.status == 200, "GET \(q.pfad): Status \(a.status) (\(version))") else { throw Abbruch(grund: "Stand unvollstaendig") }
            guard let roh = try? JSONSerialization.jsonObject(with: a.daten) as? [String: Any] else { throw Abbruch(grund: "GET \(q.pfad): kein JSON-Objekt") }
            func auswahl(_ o: [String: Any]) -> [String: Any] { o.filter { q.felder.contains($0.key) } }
            if let e = roh["eintraege"] as? [[String: Any]] { jetzt[q.name] = e.map(auswahl) } else { jetzt[q.name] = auswahl(roh) }
            if q.name == "einstellungen" { roheEinstellungen = roh }
        }
        guard FileManager.default.fileExists(atPath: datei) else {
            var stand = jetzt
            stand["_version"] = version
            stand["_unbekannt"] = unbekannt
            let d = try JSONSerialization.data(withJSONObject: stand, options: [.sortedKeys, .prettyPrinted])
            try d.write(to: URL(fileURLWithPath: datei))
            k.hinweise.append("S70: Stand von \(version) gemerkt in \(datei) (\(Self.zusammenfassung(jetzt)))"
                + (unbekannt.isEmpty ? "" : "; kennt nicht: \(unbekannt.joined(separator: ","))"))
            return
        }
        guard let vorher = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: datei))) as? [String: Any] else {
            throw Abbruch(grund: "\(datei) ist kein gemerkter Stand")
        }
        let alt = vorher["_version"] as? String ?? "?"
        pruefe(unbekannt.isEmpty, "der heutige Server (\(version)) kennt nicht: \(unbekannt.joined(separator: ","))")
        if let s = jetzt["server"] as? [String: Any] {
            pruefe(s["einrichtung"] as? String == "fertig", "einrichtung \(s["einrichtung"] ?? "fehlt") statt fertig: der Zugang von \(alt) zaehlt nicht")
        }
        for q in Self.standAbfragen {
            guard let v = vorher[q.name] else { continue }   // kannte der alte Server nicht
            let a = Self.kanonischNach(v, felderAus: v), b = Self.kanonischNach(jetzt[q.name] ?? NSNull(), felderAus: v)
            pruefe(a == b, "\(q.name) anders als unter \(alt): vorher \(a.prefix(300)), jetzt \(b.prefix(300))")
        }
        if let g = jetzt["geraete"] as? [[String: Any]], let gv = vorher["geraete"] as? [[String: Any]] {
            let warGekoppelt = Set(gv.filter { $0["status"] as? String == "gekoppelt" }.compactMap { $0["id"] as? String })
            let istGekoppelt = Set(g.filter { $0["status"] as? String == "gekoppelt" }.compactMap { $0["id"] as? String })
            pruefe(warGekoppelt.isSubset(of: istGekoppelt), "Kopplungen verloren: \(warGekoppelt.subtracting(istGekoppelt).sorted())")
        }
        if let roh = roheEinstellungen {
            let fehlen = FilmhortProtokoll.Einstellungen.aenderbar.filter { roh[$0] == nil }
            let e = try? JSONSerialization.data(withJSONObject: roh)
            pruefe(e.flatMap { try? JSONDecoder().decode(FilmhortProtokoll.Einstellungen.self, from: $0) } != nil,
                   "GET /einstellungen laesst sich nicht als Einstellungen lesen")
            if !fehlen.isEmpty { k.hinweise.append("S70: Einstellungen ohne Wert (aus): \(fehlen.joined(separator: ","))") }
        }
        let vu = vorher["_unbekannt"] as? [String] ?? []
        k.hinweise.append("S70: \(alt) -> \(version), verglichen mit \(datei) (\(Self.zusammenfassung(jetzt)))"
            + (vu.isEmpty ? "" : "; neu seit \(alt): \(vu.joined(separator: ","))"))
    }

    /// Nur die Felder, die der alte Stand kannte: Objekte auf seine Schluessel, Listen auf die Schluessel seiner Eintraege
    /// beschraenkt und sortiert (die Reihenfolge einer Liste ist nicht Teil des Stands).
    public static func kanonischNach(_ w: Any, felderAus v: Any) -> String {
        if let o = w as? [String: Any], let ov = v as? [String: Any] {
            return kanonisch(o.filter { ov[$0.key] != nil })
        }
        if let l = w as? [[String: Any]], let lv = v as? [[String: Any]] {
            let felder = Set(lv.flatMap(\.keys))
            return l.map { kanonisch($0.filter { felder.contains($0.key) }) }.sorted().joined(separator: "\n")
        }
        return kanonisch(w)
    }
}
