import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S78 (Server-Sitzung 52, Auftrag 46 Punkt 2): Empfang bestaetigen. Ein Umwandler, der nach dem Abholen sofort
    /// stirbt, haelt den Auftrag nicht bis zur Frist: mit `empfang_bestaetigen` steht er nach 5 s wieder auf `wartet`,
    /// spaetere Meldungen des toten Umwandlers ergeben `409 auftrag_neu_vergeben`; mit erster Meldung und ohne das Feld
    /// (aeltere Umwandler) bleibt er beim Umwandler. Legt ein Token mit `umwandeln` und einen Auftrag `glaetten` an und
    /// entfernt beides wieder; nur mit `--vergabe` und nur gegen einen lokalen Server ohne laufenden Umwandler (ein
    /// Umwandler mit `glaetten` koennte den Auftrag abholen).
    func s78() async throws {
        guard einstellungen.vergabe else { throw Ueberspringen(grund: "ohne --vergabe (legt ein Token und einen Auftrag an; nur gegen einen lokalen Server)") }
        let t = try token()
        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        guard ich.rechte.contains(.pflegen), ich.rechte.contains(.verwalten) else { throw Ueberspringen(grund: "Token ohne pflegen und verwalten") }

        // Token des "Umwandlers"
        let tn = try await klient.anfrage("POST", "/tokens", json: Data(#"{"name": "Pruefung S78 Umwandler", "rechte": ["lesen", "abspielen", "umwandeln"]}"#.utf8), token: t)
        guard pruefe(tn.status == 201, "POST /tokens: Status \(tn.status) (\(tn.text.prefix(200)))") else { return }
        let neu = try dekodiere(TokenNeu.self, tn, "POST /tokens")
        let u = neu.token
        var auftragId: String?
        defer {
            let k = klient
            let a = auftragId
            Task { if let a { _ = try? await k.anfrage("DELETE", "/auftraege/\(a)", token: t) }; _ = try? await k.anfrage("DELETE", "/tokens/\(neu.id)", token: t) }
        }

        // Auftrag glaetten fuer eine Datei mit Bildrate unter 60
        var kandidaten: [String] = einstellungen.datei.map { [$0] } ?? []
        if let quellen = try? dekodiere(Liste<Quelle>.self, try await klient.anfrage("GET", "/quellen", token: t), "GET /quellen").eintraege {
            for q in quellen where q.erreichbar && kandidaten.count < 30 {
                let a = try await klient.anfrage("GET", "/quellen/\(q.id)/inhalt?medienart=video&limit=200", token: t)
                guard a.status == 200, let l = try? Protokoll.decoder.decode(Quelleninhalt.self, from: a.daten) else { continue }
                kandidaten += l.eintraege.filter { $0.verfuegbarGrund == nil }.compactMap { $0.dateiIds?.first }.prefix(30 - kandidaten.count)
            }
        }
        var auftrag: Auftrag?
        for d in kandidaten {
            let a = try await klient.anfrage("POST", "/auftraege", json: Data(#"{"art": "glaetten", "datei_id": "\#(d)", "parameter": {"bildrate": 60}}"#.utf8), token: t)
            if a.status == 201 { auftrag = try dekodiere(Auftrag.self, a, "POST /auftraege glaetten"); break }
        }
        guard let auftrag else { throw Ueberspringen(grund: "kein neuer Auftrag glaetten unter \(kandidaten.count) Dateien (alle schon 60p, schon offen oder Fassung vorhanden)") }
        auftragId = auftrag.id
        let pfad = "/auftraege/\(auftrag.id)"

        let mit = Data(#"{"kann": {"arten": ["glaetten"], "video": ["hevc"]}, "frist": 600, "empfang_bestaetigen": true, "umwandler": {"name": "protokoll-pruefen S78"}}"#.utf8)
        let ohne = Data(#"{"kann": {"arten": ["glaetten"], "video": ["hevc"]}, "frist": 600, "umwandler": {"name": "protokoll-pruefen S78"}}"#.utf8)
        func abholen(_ koerper: Data) async throws -> Auftrag? {
            let a = try await klient.anfrage("POST", "/auftraege/abholen", json: koerper, token: u)
            guard pruefe(a.status == 200, "POST /auftraege/abholen: Status \(a.status) statt 200 (\(a.text.prefix(200)))") else { return nil }
            let x = try dekodiere(Auftrag.self, a, "POST /auftraege/abholen")
            guard x.id == auftrag.id else {
                // ein aelterer wartender glaetten kam zuerst: zurueckgeben und nicht weiter pruefen
                _ = try? await klient.anfrage("PUT", "/auftraege/\(x.id)/fortschritt", json: Data(#"{"status": "wartet"}"#.utf8), token: u)
                throw Ueberspringen(grund: "anderer wartender Auftrag \(x.id) zuerst abgeholt (zurueckgegeben)")
            }
            return x
        }
        func status() async throws -> Auftrag { try dekodiere(Auftrag.self, try await klient.anfrage("GET", pfad, token: t), "GET \(pfad)") }

        // 1. Abholen mit Bestaetigung, dann "sterben": nichts melden
        guard try await abholen(mit) != nil else { return }
        let beginn = Date()
        var jetzt = try await status()
        while jetzt.status == .laeuft, Date().timeIntervalSince(beginn) < 20 {
            try await Task.sleep(for: .milliseconds(250))
            jetzt = try await status()
        }
        let dauer = Date().timeIntervalSince(beginn)
        guard pruefe(jetzt.status == .wartet, "\(auftrag.id) ohne Bestaetigung nach \(Int(dauer)) s: status \(jetzt.status.rawValue) statt wartet (\(jetzt.meldung ?? "-"))") else { return }
        pruefe(dauer >= 4 && dauer < 15, "\(auftrag.id) wieder wartend nach \(String(format: "%.1f", dauer)) s statt nach rund 5 s")
        pruefe(jetzt.meldung?.contains("nicht bestaetigt") == true, "\(auftrag.id): meldung \(jetzt.meldung ?? "-")")
        pruefe(jetzt.bearbeiter == nil, "\(auftrag.id): bearbeiter \(jetzt.bearbeiter ?? "-") nach dem Zurueckstellen")

        // 2. Der tote Umwandler meldet sich doch noch: 409 auftrag_neu_vergeben
        let spaet = try await klient.anfrage("PUT", pfad + "/fortschritt", json: Data(#"{"status": "laeuft", "fortschritt": 0}"#.utf8), token: u)
        if pruefe(spaet.status == 409, "PUT \(pfad)/fortschritt nach dem Zurueckstellen: Status \(spaet.status) statt 409") {
            pruefe(spaet.text.contains("\"auftrag_neu_vergeben\""), "409 ohne auftrag_neu_vergeben: \(spaet.text.prefix(300))")
        }

        // 3. Wieder abholen und sofort bestaetigen: bleibt beim Umwandler
        guard try await abholen(mit) != nil else { return }
        let ok = try await klient.anfrage("PUT", pfad + "/fortschritt", json: Data(#"{"status": "laeuft", "fortschritt": 0, "meldung": "Angenommen"}"#.utf8), token: u)
        pruefe(ok.status == 200, "Bestaetigung PUT \(pfad)/fortschritt: Status \(ok.status) statt 200 (\(ok.text.prefix(200)))")
        try await Task.sleep(for: .seconds(7))
        let bestaetigt = try await status()
        pruefe(bestaetigt.status == .laeuft, "\(auftrag.id) bestaetigt, nach 7 s: status \(bestaetigt.status.rawValue) statt laeuft")

        // 4. Aelterer Umwandler ohne das Feld: wie bisher bis zur Frist
        let frei = try await klient.anfrage("PUT", pfad + "/fortschritt", json: Data(#"{"status": "wartet"}"#.utf8), token: u)
        pruefe(frei.status == 200, "PUT \(pfad)/fortschritt status wartet: Status \(frei.status)")
        guard try await abholen(ohne) != nil else { return }
        try await Task.sleep(for: .seconds(7))
        let alt = try await status()
        pruefe(alt.status == .laeuft, "\(auftrag.id) ohne empfang_bestaetigen, nach 7 s: status \(alt.status.rawValue) statt laeuft (wie bisher bis zur Frist)")

        // Aufraeumen: Auftrag abbrechen, Token widerrufen (das defer ist nur der Notfall)
        let d = try await klient.anfrage("DELETE", pfad, token: t)
        pruefe(d.status == 200, "DELETE \(pfad): Status \(d.status) statt 200")
        auftragId = nil
        let w = try await klient.anfrage("DELETE", "/tokens/\(neu.id)", token: t)
        pruefe(w.status == 204, "DELETE /tokens/\(neu.id): Status \(w.status) statt 204")
        k.hinweise.append("S78: \(auftrag.id) ohne Bestaetigung nach \(String(format: "%.1f", dauer)) s wieder wartend, danach 409 auftrag_neu_vergeben; bestaetigt und ohne Feld blieb er laufend; Auftrag abgebrochen, Token widerrufen")
    }
}
