import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S67 (Server-Sitzung 34): `GET /quellen/{id}/befunde` nennt genau die verwaisten Sidecars aus
    /// `GET /quellen/{id}`, nach `pfad` sortiert, mit stimmigen Zahlen, und jeder Vorschlag passt zu Kandidat und
    /// Titeln. Kandidaten (hoechstens fuenf) liegen als erreichbarer Speicherort ihrer Fassung vor. Nur lesend:
    /// danach sind die verwaisten Sidecars dieselben.
    func s67() async throws {
        let t = try token()
        let l = try await klient.anfrage("GET", "/quellen", token: t)
        if [404, 405].contains(l.status) { throw Ueberspringen(grund: "Server kennt GET /quellen nicht (\(l.status))") }
        let quellen = try dekodiere(Liste<Quelle>.self, l, "GET /quellen").eintraege
        let ids = Set(quellen.map(\.id))
        var hinweise: [String] = []
        var nachgesehen = 0
        for q in quellen where q.erreichbar {
            let vorher = try dekodiere(Quelle.self, try await klient.anfrage("GET", "/quellen/\(q.id)", token: t), "GET /quellen/\(q.id)")
            let pfade = (vorher.verwaisteSidecars ?? []).map(\.pfad)
            let r = try await klient.anfrage("GET", "/quellen/\(q.id)/befunde", token: t)
            if [404, 405].contains(r.status) && hinweise.isEmpty { throw Ueberspringen(grund: "Server kennt GET /quellen/{id}/befunde nicht (\(r.status))") }
            if r.status == 403 { throw Ueberspringen(grund: "Token ohne verwalten (befunde 403)") }
            guard pruefe(r.status == 200, "GET /quellen/\(q.id)/befunde: Status \(r.status)") else { continue }
            json(r, "GET /quellen/\(q.id)/befunde")
            let b = try dekodiere(Quellenbefunde.self, r, "GET /quellen/\(q.id)/befunde")
            let bp = b.befunde.map(\.pfad)
            pruefe(b.quelleId == q.id, "befunde: quelle_id \(b.quelleId) statt \(q.id)")
            pruefe(bp == bp.sorted() && Set(bp).count == bp.count, "\(q.id): befunde nicht nach pfad sortiert oder doppelt")
            pruefe(Set(bp) == Set(pfade), "\(q.id): befunde nennt \(bp.count) Pfade, verwaiste_sidecars \(pfade.count)")
            pruefe(b.abbildFehlt + b.sidecarVerwaist == bp.count && b.abbildFehlt == b.befunde.filter { $0.grund == "abbild_fehlt" }.count,
                   "\(q.id): abbild_fehlt \(b.abbildFehlt) + sidecar_verwaist \(b.sidecarVerwaist) passt nicht zu \(bp.count) Befunden")
            pruefe(b.titelImKatalog == Set(b.befunde.flatMap { $0.titel.filter(\.imKatalog).map(\.id) }).count, "\(q.id): titel_im_katalog stimmt nicht")
            pruefe(b.mitKandidat == b.befunde.filter { $0.kandidat != nil }.count, "\(q.id): mit_kandidat stimmt nicht")
            pruefe(b.vorschlaege.values.reduce(0, +) == bp.count, "\(q.id): vorschlaege zaehlen \(b.vorschlaege.values.reduce(0, +)) statt \(bp.count)")
            for x in b.befunde {
                pruefe(Quellenbefund.grundWerte.contains(x.grund) && Quellenbefund.vorschlagWerte.contains(x.vorschlag), "\(x.pfad): grund \(x.grund), vorschlag \(x.vorschlag)")
                pruefe((x.grund == "abbild_fehlt") == x.titel.contains(where: \.imKatalog), "\(x.pfad): grund \(x.grund) passt nicht zu im_katalog")
                pruefe(x.vorschlagCode == "befund_" + x.vorschlag && !x.vorschlagText.isEmpty, "\(x.pfad): vorschlag_code \(x.vorschlagCode ?? "-")")
                let haengt = x.titel.contains { !($0.haengt ?? []).isEmpty }
                let soll: String
                if let k = x.kandidat {
                    pruefe(ids.contains(k.quelleId) && Quellenbefund.Kandidat.passtWerte.contains(k.passt) && x.kandidaten >= 1,
                           "\(x.pfad): kandidat \(k.quelleId):\(k.pfad) passt \(k.passt), kandidaten \(x.kandidaten)")
                    soll = k.passt == "name_und_groesse" ? "verschieben" : "neu_rechnen"
                } else {
                    pruefe(x.kandidaten == 0, "\(x.pfad): ohne kandidat, aber kandidaten \(x.kandidaten)")
                    soll = haengt ? "behalten" : "sidecar_verwaisen"
                }
                pruefe(x.vorschlag == soll, "\(x.pfad): vorschlag \(x.vorschlag), erwartet \(soll)")
                // Kandidat als erreichbarer Speicherort seiner Fassung (hoechstens fuenf nachsehen)
                if let k = x.kandidat, let d = k.dateiIds?.first, nachgesehen < 5 {
                    nachgesehen += 1
                    let dr = try await klient.anfrage("GET", "/dateien/\(d)", token: t)
                    guard pruefe(dr.status == 200, "\(x.pfad): GET /dateien/\(d) des Kandidaten: \(dr.status)") else { continue }
                    let orte = try dekodiere(Datei.self, dr, "GET /dateien/\(d)").speicherorte
                    pruefe(orte.contains { $0.quelleId == k.quelleId && $0.pfad == k.pfad && $0.erreichbar },
                           "\(x.pfad): Kandidat \(k.quelleId):\(k.pfad) ist kein erreichbarer Speicherort von \(d)")
                }
            }
            let nachher = try dekodiere(Quelle.self, try await klient.anfrage("GET", "/quellen/\(q.id)", token: t), "GET /quellen/\(q.id)")
            pruefe(nachher.verwaisteSidecars?.map(\.pfad) ?? [] == pfade, "\(q.id): befunde hat verwaiste_sidecars geaendert")
            let v = b.vorschlaege.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
            hinweise.append("\(q.id) \(bp.count) Befunde (\(b.abbildFehlt) abbild_fehlt, \(b.sidecarVerwaist) sidecar_verwaist), \(b.titelImKatalog) Titel im Katalog, \(b.mitKandidat) mit Kandidat\(v.isEmpty ? "" : ", " + v)")
        }
        problem(try await klient.anfrage("GET", "/quellen/qu-gibt-es-nicht/befunde", token: t), 404, "nicht_gefunden", "GET /quellen/qu-gibt-es-nicht/befunde")
        k.hinweise.append("S67: " + (hinweise.isEmpty ? "keine erreichbare Quelle" : hinweise.joined(separator: "; ")))
    }
}
