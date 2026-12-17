import FilmhortProtokoll
import Foundation

/// S43: Serien aus den Folgen (`GET /serien`, `GET /serien/{id}/folgen`), docs/offen.md Nachtrag b.
extension Pruefung {
    /// Wie viele Serien S43 mit ihren Folgen vergleicht.
    static let serienProbe = 5

    func s43() async throws {
        let t = try token()
        let a = try await klient.anfrage("GET", "/serien?limit=500", token: t)
        if a.status == 404 { throw Ueberspringen(grund: "Server bietet GET /serien nicht") }
        guard pruefe(a.status == 200, "GET /serien: Status \(a.status) statt 200") else { return }
        json(a, "GET /serien")
        let l = try dekodiere(Serienliste.self, a, "Serienliste")
        pruefe(l.gesamt == nil || l.gesamt == l.eintraege.count || l.weiter != nil, "gesamt \(l.gesamt ?? 0) bei \(l.eintraege.count) Eintraegen ohne weiter")
        pruefe(Set(l.eintraege.map(\.id)).count == l.eintraege.count, "Serien-IDs doppelt")
        for s in l.eintraege {
            let wo = "Serie \(s.id) (\(s.titel))"
            pruefe(s.staffeln.map(\.folgen).reduce(0, +) == s.folgen, "\(wo): Staffeln zaehlen \(s.staffeln.map(\.folgen).reduce(0, +)) Folgen statt \(s.folgen)")
            pruefe(s.staffeln.map(\.nummer) == s.staffeln.map(\.nummer).sorted(), "\(wo): Staffeln nicht aufsteigend")
            pruefe(s.gesehen <= s.folgen, "\(wo): \(s.gesehen) gesehen bei \(s.folgen) Folgen")
            pruefe(s.ersteFolge.serie != nil, "\(wo): erste_folge ohne serie")
        }
        for s in l.eintraege.prefix(Self.serienProbe) {
            let wo = "Serie \(s.id)"
            let id = s.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s.id
            let f = try await klient.anfrage("GET", "/serien/\(id)/folgen?limit=500", token: t)
            guard pruefe(f.status == 200, "GET /serien/\(s.id)/folgen: Status \(f.status) statt 200") else { continue }
            let e = try dekodiere(Suchergebnis.self, f, "Suchergebnis (Folgen)")
            if s.folgen <= 500 { pruefe(e.eintraege.count == s.folgen, "\(wo): \(e.eintraege.count) Folgen statt \(s.folgen)") }
            let folge = e.eintraege.compactMap { $0.serie.map { ($0.staffel, $0.folge) } }
            pruefe(folge.count == e.eintraege.count, "\(wo): Folge ohne serie")
            pruefe(zip(folge, folge.dropFirst()).allSatisfy { $0 <= $1 }, "\(wo): Folgen nicht nach Staffel und Folge sortiert")
            pruefe(e.eintraege.first?.id == s.ersteFolge.id, "\(wo): erste Folge \(e.eintraege.first?.id ?? "-") statt erste_folge \(s.ersteFolge.id)")
            if let n = s.naechsteFolge, s.folgen <= 500 { pruefe(e.eintraege.contains { $0.id == n.id }, "\(wo): naechste_folge \(n.id) nicht unter den Folgen") }
            if let st = s.staffeln.last {
                let g = try await klient.anfrage("GET", "/serien/\(id)/folgen?staffel=\(st.nummer)&limit=500", token: t)
                if pruefe(g.status == 200, "GET /serien/\(s.id)/folgen?staffel=\(st.nummer): Status \(g.status)") {
                    let x = try dekodiere(Suchergebnis.self, g, "Suchergebnis (Staffel)")
                    pruefe(x.eintraege.count == st.folgen && x.eintraege.allSatisfy { $0.serie?.staffel == st.nummer },
                           "\(wo) Staffel \(st.nummer): \(x.eintraege.count) Folgen statt \(st.folgen)")
                }
            }
        }
        let u = try await klient.anfrage("GET", "/serien/ser-n-gibt-es-nicht-4711/folgen", token: t)
        pruefe(u.status == 404, "Unbekannte Serie: Status \(u.status) statt 404")
    }
}
