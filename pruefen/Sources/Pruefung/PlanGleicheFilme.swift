import FilmhortProtokoll
import Foundation

/// S44: Filme, die moeglicherweise derselbe sind (`Pruefliste.gleiche_filme`,
/// `POST /pruefen/gleiche-filme`). Entscheidet nichts: nur Form der Gruppen und abgelehnte Anfragen,
/// damit ein echter Katalog unberuehrt bleibt.
extension Pruefung {
    func s44() async throws {
        let t = try token()
        let a = try await klient.anfrage("GET", "/pruefen", token: t)
        guard pruefe(a.status == 200, "GET /pruefen: Status \(a.status) statt 200") else { return }
        let l = try dekodiere(Pruefliste.self, a, "GET /pruefen")
        guard let gruppen = l.gleicheFilme else { throw Ueberspringen(grund: "Pruefliste ohne gleiche_filme") }
        var gesehen = Set<String>()
        for g in gruppen {
            let wo = "Gruppe \(g.titel.map(\.id).joined(separator: "/"))"
            pruefe(g.titel.count >= 2, "\(wo): weniger als zwei Titel")
            pruefe(!g.grund.isEmpty, "\(wo): grund leer")
            pruefe(g.titel.allSatisfy { $0.art == .film && $0.serie == nil }, "\(wo): nicht nur Filme ohne Serie")
            for x in g.titel {
                pruefe(gesehen.insert(x.id).inserted, "\(x.id) in mehreren Gruppen")
            }
            if let tmdb = g.tmdbId {
                pruefe(g.titel.contains { $0.tmdbId == tmdb }, "\(wo): kein Titel mit tmdb_id \(tmdb)")
                pruefe(g.titel.allSatisfy { $0.tmdbId == nil || $0.tmdbId == tmdb }, "\(wo): Titel mit anderer tmdb_id")
            }
            let jahre = Set(g.titel.compactMap(\.jahr))
            pruefe(jahre.count <= 1, "\(wo): verschiedene Jahre \(jahre.sorted())")
        }
        // Mit titel= nur die Gruppen dieses Titels
        if let x = gruppen.first?.titel.last {
            let b = try await klient.anfrage("GET", "/pruefen?titel=\(x.id)", token: t)
            if pruefe(b.status == 200, "GET /pruefen?titel=\(x.id): Status \(b.status)") {
                let lb = try dekodiere(Pruefliste.self, b, "GET /pruefen?titel=")
                pruefe(lb.gleicheFilme?.allSatisfy { $0.titel.contains { $0.id == x.id } } ?? true, "?titel=\(x.id) liefert fremde Gruppen")
                pruefe(lb.gleicheFilme?.isEmpty == false, "?titel=\(x.id) ohne die eigene Gruppe")
            }
        }
        // Abgelehnte Entscheidungen (aendern nichts)
        var titel = gruppen.first?.titel.first?.id ?? ""
        if titel.isEmpty { titel = try await ersterTitel() }
        func post(_ text: String) async throws -> Antwort {
            try await klient.anfrage("POST", "/pruefen/gleiche-filme", json: Data(text.utf8), token: t)
        }
        let falsch = try await post(#"{"titel": ["\#(titel)", "\#(titel)"], "entscheidung": "vielleicht"}"#)
        if falsch.status == 404, Self.pfadFehlt(falsch) {
            pruefe(false, "POST /pruefen/gleiche-filme fehlt (404), obwohl die Pruefliste gleiche_filme nennt")
            return
        }
        pruefe(falsch.status == 400, "entscheidung vielleicht: Status \(falsch.status) statt 400")
        let einer = try await post(#"{"titel": ["\#(titel)"], "entscheidung": "getrennt"}"#)
        pruefe(einer.status == 400, "nur ein Titel: Status \(einer.status) statt 400")
        let fremd = try await post(#"{"titel": ["tit-999999999", "\#(titel)"], "entscheidung": "getrennt"}"#)
        pruefe(fremd.status == 404, "unbekannter Titel: Status \(fremd.status) statt 404")
        let ohne = try await klient.anfrage("POST", "/pruefen/gleiche-filme", json: Data(#"{"titel": [], "entscheidung": "getrennt"}"#.utf8))
        pruefe(ohne.status == 401, "ohne Token: Status \(ohne.status) statt 401")
    }
}
