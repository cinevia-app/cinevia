import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Pruefung {
    /// S54 (Server-Sitzung 16): Fortsetzung heisst `nach` (`weiter` als Parameter gibt 400 statt still
    /// der ersten Seite), `GET /quellen` mit den Kennungen aus `Speicherort.quelle_id`, Filter
    /// `umwandlung` der Titelliste (jeder Treffer traegt den Stand). Liest nur.
    func s54() async throws {
        let t = try token()
        // Fortsetzung
        let erste = try await klient.anfrage("GET", "/titel?limit=1", token: t)
        let seite = try dekodiere(Suchergebnis.self, erste, "GET /titel?limit=1")
        if let w = seite.weiter {
            let falsch = try await klient.anfrage("GET", "/titel?limit=1&weiter=\(w)", token: t)
            if falsch.status == 200, let s = try? Protokoll.decoder.decode(Suchergebnis.self, from: falsch.daten), s.eintraege.first?.id == seite.eintraege.first?.id {
                meldungen.append("GET /titel?weiter=\(w): 200 mit der ersten Seite; der Parameter heisst nach, ein Client merkt den Fehler so nicht (400 erwartet)")
            } else {
                pruefe(falsch.status == 400, "GET /titel?weiter=\(w): Status \(falsch.status) statt 400")
            }
            let zweite = try dekodiere(Suchergebnis.self, try await klient.anfrage("GET", "/titel?limit=1&nach=\(w)", token: t), "GET /titel?nach=\(w)")
            pruefe(zweite.eintraege.first?.id != seite.eintraege.first?.id, "GET /titel?nach=\(w): wieder die erste Seite")
        } else {
            k.hinweise.append("S54: nur ein Titel, Fortsetzung nicht pruefbar")
        }

        // Quellen
        let q = try await klient.anfrage("GET", "/quellen", token: t)
        if q.status == 404 {
            meldungen.append("GET /quellen: 404 (in openapi.yaml beschrieben)")
        } else if pruefe(q.status == 200, "GET /quellen: Status \(q.status) statt 200") {
            json(q, "GET /quellen")
            let quellen = try dekodiere(Liste<Quelle>.self, q, "GET /quellen").eintraege
            pruefe(!quellen.isEmpty, "GET /quellen: leer")
            let ids = Set(quellen.map(\.id))
            if let erster = seite.eintraege.first {
                let v = try dekodiere(Titel.self, try await klient.anfrage("GET", "/titel/\(erster.id)", token: t), "GET /titel/\(erster.id)")
                for o in v.fassungen.flatMap(\.speicherorte) where !ids.contains(o.quelleId) {
                    meldungen.append("\(erster.id): Speicherort \(o.id) mit quelle_id \(o.quelleId), die GET /quellen nicht nennt")
                }
            }
            if let eine = quellen.first {
                let e = try await klient.anfrage("GET", "/quellen/\(eine.id)", token: t)
                if pruefe(e.status == 200, "GET /quellen/\(eine.id): Status \(e.status) statt 200") {
                    pruefe(try dekodiere(Quelle.self, e, "GET /quellen/\(eine.id)").id == eine.id, "GET /quellen/\(eine.id): andere id")
                }
            }
            problem(try await klient.anfrage("GET", "/quellen/qu-gibtesnicht-pruefung", token: t), 404, "nicht_gefunden", "GET /quellen/qu-gibtesnicht-pruefung")
            k.hinweise.append("S54: \(quellen.count) Quellen (\(quellen.map { "\($0.id) \($0.erreichbar ? "erreichbar" : "nicht erreichbar"), \($0.dateien ?? 0) Dateien" }.joined(separator: "; ")))")
        }

        // Filter umwandlung
        let u = try await klient.anfrage("GET", "/titel?umwandlung=moeglich&limit=500", token: t)
        if u.status == 400 {
            meldungen.append("GET /titel?umwandlung=moeglich: 400 (Filter unbekannt)")
            return
        }
        guard pruefe(u.status == 200, "GET /titel?umwandlung=moeglich: Status \(u.status) statt 200") else { return }
        let moeglich = try dekodiere(Suchergebnis.self, u, "GET /titel?umwandlung=moeglich")
        let falsch = moeglich.eintraege.filter { $0.umwandlung != .moeglich }
        pruefe(falsch.isEmpty, "GET /titel?umwandlung=moeglich: \(falsch.count) Treffer mit anderem Stand (\(falsch.prefix(3).map { "\($0.id) \($0.umwandlung?.rawValue ?? "ohne")" }.joined(separator: ", ")))")
        problem(try await klient.anfrage("GET", "/titel?umwandlung=bald", token: t), 400, "ungueltige_anfrage", "GET /titel?umwandlung=bald")
        var zahlen: [String] = ["\(moeglich.gesamt ?? moeglich.eintraege.count) moeglich"]
        for s in [Umwandlungsstand.wartet, .laeuft, .fertig] {
            let a = try await klient.anfrage("GET", "/titel?umwandlung=\(s.rawValue)&limit=500", token: t)
            guard a.status == 200, let l = try? Protokoll.decoder.decode(Suchergebnis.self, from: a.daten) else { continue }
            pruefe(l.eintraege.allSatisfy { $0.umwandlung == s }, "GET /titel?umwandlung=\(s.rawValue): Treffer mit anderem Stand")
            zahlen.append("\(l.gesamt ?? l.eintraege.count) \(s.rawValue)")
        }
        k.hinweise.append("S54: DVD-Titel nach Umwandlung: \(zahlen.joined(separator: ", "))")
    }
}

extension Pruefung {
    /// S59 (Server-Sitzung 21): Titelliste mit `?verfuegbar=true|false`. Jeder Treffer traegt den
    /// gefragten Stand, die nicht verfuegbaren einen bekannten `verfuegbar_grund`, die verfuegbaren keinen;
    /// beide Teile zusammen ergeben die ganze Liste. Andere Werte `400`. Liest nur.
    func s59() async throws {
        let t = try token()
        let ja = try await klient.anfrage("GET", "/titel?verfuegbar=true&limit=500", token: t)
        if ja.status == 400 { throw Ueberspringen(grund: "Server kennt den Filter verfuegbar nicht (400)") }
        guard pruefe(ja.status == 200, "GET /titel?verfuegbar=true: Status \(ja.status) statt 200") else { return }
        let nein = try await klient.anfrage("GET", "/titel?verfuegbar=false&limit=500", token: t)
        guard pruefe(nein.status == 200, "GET /titel?verfuegbar=false: Status \(nein.status) statt 200") else { return }
        json(nein, "GET /titel?verfuegbar=false")
        let l = try dekodiere(Suchergebnis.self, ja, "GET /titel?verfuegbar=true")
        let n = try dekodiere(Suchergebnis.self, nein, "GET /titel?verfuegbar=false")
        let alle = try dekodiere(Suchergebnis.self, try await klient.anfrage("GET", "/titel?limit=1", token: t), "GET /titel?limit=1")

        let jaFalsch = l.eintraege.filter { !$0.verfuegbar || $0.verfuegbarGrund != nil }
        pruefe(jaFalsch.isEmpty, "GET /titel?verfuegbar=true: \(jaFalsch.count) Treffer nicht verfuegbar oder mit Grund (\(jaFalsch.prefix(3).map(\.id).joined(separator: ", ")))")
        let neinFalsch = n.eintraege.filter { $0.verfuegbar }
        pruefe(neinFalsch.isEmpty, "GET /titel?verfuegbar=false: \(neinFalsch.count) Treffer verfuegbar (\(neinFalsch.prefix(3).map(\.id).joined(separator: ", ")))")
        let ohneGrund = n.eintraege.filter { !TitelKurz.verfuegbarGruende.contains($0.verfuegbarGrund ?? "") }
        pruefe(ohneGrund.isEmpty, "GET /titel?verfuegbar=false: \(ohneGrund.count) Treffer ohne bekannten verfuegbar_grund (\(ohneGrund.prefix(3).map { "\($0.id) \($0.verfuegbarGrund ?? "ohne")" }.joined(separator: ", ")))")
        pruefe(Set(l.eintraege.map(\.id)).isDisjoint(with: n.eintraege.map(\.id)), "GET /titel?verfuegbar=: Titel in beiden Teilen")
        if let a = alle.gesamt, let x = l.gesamt, let y = n.gesamt {
            pruefe(x + y == a, "GET /titel?verfuegbar=: \(x) + \(y) Titel, die Liste hat \(a)")
        }
        problem(try await klient.anfrage("GET", "/titel?verfuegbar=vielleicht", token: t), 400, "ungueltige_anfrage", "GET /titel?verfuegbar=vielleicht")
        var gruende: [String: Int] = [:]
        for e in n.eintraege { gruende[e.verfuegbarGrund ?? "ohne", default: 0] += 1 }
        k.hinweise.append("S59: \(l.gesamt ?? l.eintraege.count) verfuegbar, \(n.gesamt ?? n.eintraege.count) nicht" +
                          (gruende.isEmpty ? "" : " (\(gruende.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")))"))
    }
}
