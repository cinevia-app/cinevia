import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S58: verwaiste Sidecars (Server-Sitzung 20). `GET /quellen/{id}` nennt `verwaiste_sidecars`; Titel
    /// daraus, die noch im Katalog stehen, haben einen Speicherort mit diesem Pfad, der nicht erreichbar
    /// ist. `POST /quellen/{id}/aufraeumen?probe=1` teilt genau diese Sidecars in `verschoben` und `bleibt`
    /// und aendert nichts. Ohne Aufraeumen; am Pi nur lesend.
    func s58() async throws {
        let t = try token()
        let l = try await klient.anfrage("GET", "/quellen", token: t)
        if [404, 405].contains(l.status) { throw Ueberspringen(grund: "Server kennt GET /quellen nicht (\(l.status))") }
        let quellen = try dekodiere(Liste<Quelle>.self, l, "GET /quellen").eintraege
        pruefe(quellen.allSatisfy { $0.verwaisteSidecars == nil }, "GET /quellen: verwaiste_sidecars gehoert nur zu GET /quellen/{id}")
        var hinweise: [String] = []
        for q in quellen where q.erreichbar {
            let e = try await klient.anfrage("GET", "/quellen/\(q.id)", token: t)
            guard pruefe(e.status == 200, "GET /quellen/\(q.id): Status \(e.status)") else { continue }
            json(e, "GET /quellen/\(q.id)")
            guard let verwaist = try dekodiere(Quelle.self, e, "GET /quellen/\(q.id)").verwaisteSidecars else {
                throw Ueberspringen(grund: "Server nennt keine verwaiste_sidecars")
            }
            let pfade = verwaist.map(\.pfad)
            pruefe(Set(pfade).count == pfade.count, "\(q.id): verwaiste_sidecars mit doppeltem Pfad")
            let imKatalog = verwaist.flatMap { v in v.titel.filter(\.imKatalog).map { (v.pfad, $0) } }
            // Hoechstens fuenf Titel nachsehen (am Pi sind es Dutzende)
            for (pfad, x) in imKatalog.prefix(5) {
                let ti = try await klient.anfrage("GET", "/titel/\(x.id)", token: t)
                guard pruefe(ti.status == 200, "\(q.id): Titel \(x.id) aus verwaiste_sidecars im Katalog, GET /titel: \(ti.status)") else { continue }
                let titel = try dekodiere(Titel.self, ti, "GET /titel/\(x.id)")
                let orte = titel.fassungen.flatMap(\.speicherorte).filter { $0.quelleId == q.id && $0.pfad == pfad }
                pruefe(!orte.isEmpty && orte.allSatisfy { !$0.erreichbar }, "\(x.id): Speicherort \(pfad) fehlt oder ist erreichbar")
            }
            let p = try await klient.anfrage("POST", "/quellen/\(q.id)/aufraeumen?probe=1", token: t)
            if [404, 405].contains(p.status) {
                throw Ueberspringen(grund: "Server kennt POST /quellen/{id}/aufraeumen nicht (\(p.status))")
            }
            if p.status == 403 { throw Ueberspringen(grund: "Token ohne pflegen (aufraeumen 403)") }
            guard pruefe(p.status == 200, "POST /quellen/\(q.id)/aufraeumen?probe=1: Status \(p.status)") else { continue }
            let a = try dekodiere(Aufraeumen.self, p, "POST /quellen/\(q.id)/aufraeumen?probe=1")
            pruefe(a.probe && a.quelleId == q.id, "aufraeumen?probe=1: probe \(a.probe), quelle_id \(a.quelleId)")
            let geteilt = a.verschoben + a.bleibt.map(\.pfad)
            pruefe(Set(geteilt) == Set(pfade) && geteilt.count == pfade.count,
                   "\(q.id): aufraeumen teilt \(geteilt.count) Sidecars, verwaist sind \(pfade.count)")
            let ids = Set(imKatalog.map(\.1.id))
            pruefe(Set(a.titelEntfernt).isSubset(of: ids), "\(q.id): titel_entfernt nicht aus verwaiste_sidecars")
            pruefe(a.bleibt.allSatisfy { $0.grundCode == "aufraeumen_haengt" && !$0.titelIds.isEmpty }, "\(q.id): bleibt ohne Grund oder Titel")
            let nachher = try dekodiere(Quelle.self, try await klient.anfrage("GET", "/quellen/\(q.id)", token: t), "GET /quellen/\(q.id)")
            pruefe(nachher.verwaisteSidecars?.map(\.pfad) == pfade, "\(q.id): Vorschau hat verwaiste_sidecars geaendert")
            let titel = verwaist.reduce(0) { $0 + $1.titel.count }
            hinweise.append("\(q.id) \(pfade.count) verwaiste Sidecars (\(titel) Titel, \(ids.count) im Katalog), Vorschau: \(a.verschoben.count) nach \(a.ziel), \(a.titelEntfernt.count) Titel, \(a.bleibt.count) bleiben")
        }
        problem(try await klient.anfrage("POST", "/quellen/qu-gibt-es-nicht/aufraeumen?probe=1", token: t), 404, "nicht_gefunden", "POST /quellen/qu-gibt-es-nicht/aufraeumen")
        if let q = quellen.first {
            problem(try await klient.anfrage("POST", "/quellen/\(q.id)/aufraeumen?probe=vielleicht", token: t), 400, "ungueltige_anfrage", "aufraeumen?probe=vielleicht")
        }
        k.hinweise.append("S58: " + (hinweise.isEmpty ? "keine erreichbare Quelle" : hinweise.joined(separator: "; ")))
    }
}
