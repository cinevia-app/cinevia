import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// Was S68 vergleicht: je Abfrage die Felder, die eine Wiederherstellung aus der Sicherung erhalten muss. Zeiten,
    /// die sich mit jedem Start aendern (`zuletzt_verbunden`, `verbunden`, Herzschlag), bleiben aussen vor.
    static let standAbfragen: [(name: String, pfad: String, felder: [String])] = [
        ("server", "/server", ["server_id", "name", "schluessel_fingerabdruck", "einrichtung"]),
        ("ich", "/ich", ["id", "name", "rechte", "geraet_id", "profil_id"]),
        ("geraete", "/geraete", ["id", "name", "art", "status"]),
        ("quellen", "/quellen", ["id", "pfad", "entfernbar"]),
        ("titel", "/titel?limit=200", ["id", "titel", "jahr"]),
        ("fortschritt", "/fortschritt", ["titel_id", "position", "gesehen"]),
        ("merkliste", "/listen/merkliste", ["titel_id", "liste"]),
        ("einstellungen", "/einstellungen", FilmhortProtokoll.Einstellungen.aenderbar),
    ]

    /// S68 (Server-Sitzung 38): Wiederherstellung aus der Sicherung Ende zu Ende. Mit `--stand DATEI` und ohne die Datei
    /// merkt sich der Punkt den Stand (Server-ID, Schluessel, Zugang, Geraete, Quellen, Titel, Fortschritt, Merkliste,
    /// Einstellungen); gibt es die Datei, vergleicht er nach `filmhort-server wiederherstellen` mit ihr: alles gleich,
    /// dasselbe Token gilt noch (Kopplungen bleiben), `einrichtung` nicht `offen`, und `GET /einstellungen` nennt
    /// `sicherung_wiederhergestellt` mit einem Stand nicht nach dem Einspielen. Nur lesend.
    func s68() async throws {
        guard let datei = einstellungen.stand else { throw Ueberspringen(grund: "ohne --stand DATEI (Stand merken, nach dem Wiederherstellen vergleichen)") }
        let t = try token()
        var jetzt: [String: Any] = [:]
        for q in Self.standAbfragen {
            let a = try await klient.anfrage("GET", q.pfad, token: t)
            if a.status == 403 { throw Ueberspringen(grund: "Token ohne das Recht fuer \(q.pfad) (403); S68 braucht verwalten") }
            guard pruefe(a.status == 200, "GET \(q.pfad): Status \(a.status)") else { throw Abbruch(grund: "Stand unvollstaendig") }
            guard let roh = try? JSONSerialization.jsonObject(with: a.daten) as? [String: Any] else { throw Abbruch(grund: "GET \(q.pfad): kein JSON-Objekt") }
            func auswahl(_ o: [String: Any]) -> [String: Any] { o.filter { q.felder.contains($0.key) } }
            if let e = roh["eintraege"] as? [[String: Any]] { jetzt[q.name] = e.map(auswahl) } else { jetzt[q.name] = auswahl(roh) }
            // Werte aus konfiguration.json kommen nicht aus der Sicherung (`wiederherstellen --ohne-konfiguration`), sondern
            // aus der Datei der neuen Installation, etwa `sicherung_ordner` auf der neuen Wurzel (Server-Sitzung 59)
            if q.name == "einstellungen", let h = roh["herkunft"] as? [String: String], var e = jetzt[q.name] as? [String: Any] {
                for (feld, herkunft) in h where herkunft == "konfiguration" { e.removeValue(forKey: feld) }
                jetzt[q.name] = e
            }
            if q.name == "einstellungen" { k.hinweise.append("S68: sicherung_wiederhergestellt \(Self.kanonisch(roh["sicherung_wiederhergestellt"] ?? "fehlt"))") }
            if q.name == "einstellungen", FileManager.default.fileExists(atPath: datei) {
                let w = try dekodiere(FilmhortProtokoll.Einstellungen.self, a, "GET /einstellungen").sicherungWiederhergestellt
                if pruefe(w != nil, "GET /einstellungen ohne sicherung_wiederhergestellt nach dem Wiederherstellen"), let w {
                    let stand = ISO8601DateFormatter().date(from: w.stand), am = ISO8601DateFormatter().date(from: w.am)
                    pruefe(stand != nil && am != nil && stand! <= am!, "sicherung_wiederhergestellt: stand \(w.stand) nicht vor am \(w.am)")
                    pruefe(!w.version.isEmpty, "sicherung_wiederhergestellt ohne version")
                }
            }
        }
        if let s = jetzt["server"] as? [String: Any] {
            pruefe(s["einrichtung"] as? String != "offen", "einrichtung offen: der Zugang ist nicht zurueckgekommen")
        }
        guard FileManager.default.fileExists(atPath: datei) else {
            let d = try JSONSerialization.data(withJSONObject: jetzt, options: [.sortedKeys, .prettyPrinted])
            try d.write(to: URL(fileURLWithPath: datei))
            k.hinweise.append("S68: Stand gemerkt in \(datei) (\(Self.zusammenfassung(jetzt)))")
            return
        }
        guard let vorher = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: datei))) as? [String: Any] else {
            throw Abbruch(grund: "\(datei) ist kein gemerkter Stand")
        }
        for q in Self.standAbfragen {
            let a = Self.kanonisch(vorher[q.name] ?? NSNull()), b = Self.kanonisch(jetzt[q.name] ?? NSNull())
            pruefe(a == b, "\(q.name) anders als vorher: vorher \(a.prefix(300)), jetzt \(b.prefix(300))")
        }
        k.hinweise.append("S68: verglichen mit \(datei) (\(Self.zusammenfassung(jetzt)))")
    }

    static func kanonisch(_ w: Any) -> String {
        guard JSONSerialization.isValidJSONObject([w]),
              let d = try? JSONSerialization.data(withJSONObject: [w], options: [.sortedKeys, .withoutEscapingSlashes]) else { return String(describing: w) }
        return String(decoding: d.dropFirst().dropLast(), as: UTF8.self)
    }

    static func zusammenfassung(_ s: [String: Any]) -> String {
        let id = (s["server"] as? [String: Any])?["server_id"] as? String ?? "?"
        let n = { (name: String) in (s[name] as? [Any])?.count ?? 0 }
        return "\(id), \(n("geraete")) Geraete, \(n("quellen")) Quellen, \(n("titel")) Titel, \(n("fortschritt")) Fortschritte, \(n("merkliste")) gemerkt"
    }
}
