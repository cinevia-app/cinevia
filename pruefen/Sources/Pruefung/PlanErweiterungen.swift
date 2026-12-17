import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// Je Name in `erweiterungen` Anfragen, die der Server dann kennen muss. Nur lesend: `GET`, sonst eine Methode, die
    /// die Route nicht hat (dann `405`, nie eine Wirkung). Unbekannte IDs sind Absicht: `404` mit einer anderen
    /// Meldung als `pfad_unbekannt` zeigt, dass die Route da ist. `winkel` und `treffer_grund` sind Felder (S41, S63).
    static let erweiterungsProben: [String: [(methode: String, pfad: String)]] = [
        "befunde": [("GET", "/quellen/qu-s69-gibtesnicht/befunde")],
        "aktualisierung": [("GET", "/aktualisierung"), ("GET", "/aktualisierung/pruefen"), ("GET", "/aktualisierung/einspielen")],
        "quellen_laufzeit": [("PUT", "/quellen"), ("PUT", "/quellen/qu-s69-gibtesnicht")],
        "einrichtung": [("GET", "/einrichtung"), ("GET", "/einrichtung/laufwerke")],
        "gesundheit": [("GET", "/gesundheit")],
        "metriken": [("GET", "/metrics")],
        "pairing_wartend": [("GET", "/pairing")],
        // Ereignisse und Felder (S74); die Route selbst gehoert zu `aktualisierung`
        "neustart_ankuendigung": [("GET", "/aktualisierung/einspielen")],
    ]

    /// S69 (Server-Sitzung 38): was `erweiterungen` nennt, gibt es; eine unbekannte Route meldet `404` mit `detail_code`
    /// `pfad_unbekannt` (daran erkennen Clients aeltere Server, App-Sitzung Engine 23). Nur lesend.
    func s69() async throws {
        let s = try await klient.anfrage("GET", "/server")
        let auskunft = try dekodiere(ServerAuskunft.self, s, "GET /server")
        let namen = auskunft.erweiterungen.map(\.rawValue)
        let t = k.token
        var geprueft: [String] = []
        for name in namen.sorted() {
            guard let proben = Self.erweiterungsProben[name] else { continue }
            for p in proben {
                let a = try await klient.anfrage(p.methode, p.pfad, token: t)
                pruefe(!(a.status == 404 && Self.detailCode(a) == "pfad_unbekannt"),
                       "erweiterungen nennt \(name), aber \(p.methode) \(p.pfad) gibt 404 pfad_unbekannt")
            }
            geprueft.append(name)
        }
        let u = try await klient.anfrage("GET", "/s69-gibtesnicht", token: t)
        pruefe(u.status == 404, "unbekannte Route: Status \(u.status) statt 404")
        pruefe(Self.detailCode(u) == "pfad_unbekannt", "unbekannte Route: detail_code \(Self.detailCode(u) ?? "fehlt") statt pfad_unbekannt")
        let ohne = Erweiterung.seit020.map(\.rawValue).filter { !namen.contains($0) }
        k.hinweise.append("S69: erweiterungen \(namen.joined(separator: ",")); geprueft \(geprueft.joined(separator: ","))"
            + (ohne.isEmpty ? "" : "; nicht genannt (Versionsregel, 404 moeglich): \(ohne.joined(separator: ","))"))
    }

    static func detailCode(_ a: Antwort) -> String? {
        (try? JSONSerialization.jsonObject(with: a.daten) as? [String: Any])?["detail_code"] as? String
    }
}
