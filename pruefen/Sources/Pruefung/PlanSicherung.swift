import Foundation
import FilmhortProtokoll

extension Pruefung {
    /// S75 (Server-Sitzung 44, Auftrag 38 Punkt 3): Sicherung pruefen ohne Handarbeit, nur lesend. Hat der Server einen
    /// Trockenlauf der Wiederherstellung hinter sich, nennen `GET /server` und `GET /gesundheit` (ohne Token) denselben
    /// Befund `sicherung_geprueft`: `ergebnis` bekannt, `stand` nicht nach `am`, keine Pfade im Befund; bei `fehler` ein
    /// `befund_code` und `/gesundheit` `eingeschraenkt` mit `sicherung_nicht_wiederherstellbar`, bei `ok` ohne diesen Grund.
    /// Mit Token, das `GET /einstellungen` darf, steht dort derselbe Befund. Loest keine Sicherung aus; ohne Befund
    /// (noch kein Trockenlauf, aelterer Server) uebersprungen.
    func s75() async throws {
        let auskunft = try dekodiere(ServerAuskunft.self, try await klient.anfrage("GET", "/server"), "GET /server")
        let gr = try await klient.anfrage("GET", "/gesundheit")
        guard gr.status == 200 else { throw Ueberspringen(grund: "GET /gesundheit: Status \(gr.status)") }
        let gesundheit = try dekodiere(Gesundheit.self, gr, "GET /gesundheit")
        let nichtWiederherstellbar = gesundheit.gruende?.contains(.sicherungNichtWiederherstellbar) ?? false
        guard let g = auskunft.sicherungGeprueft ?? gesundheit.sicherungGeprueft else {
            pruefe(!nichtWiederherstellbar, "/gesundheit nennt sicherung_nicht_wiederherstellbar ohne sicherung_geprueft")
            throw Ueberspringen(grund: "noch kein Trockenlauf der Sicherung (sicherung_geprueft fehlt; taegliche Sicherung aus oder aelterer Server)")
        }
        pruefe(auskunft.sicherungGeprueft == gesundheit.sicherungGeprueft,
               "sicherung_geprueft: /server und /gesundheit verschieden (\(auskunft.sicherungGeprueft?.ergebnis ?? "fehlt") / \(gesundheit.sicherungGeprueft?.ergebnis ?? "fehlt"))")
        pruefe([SicherungGeprueft.ok, SicherungGeprueft.fehler].contains(g.ergebnis), "sicherung_geprueft: ergebnis \(g.ergebnis) unbekannt")
        let stand = ISO8601DateFormatter().date(from: g.stand), am = ISO8601DateFormatter().date(from: g.am)
        pruefe(stand != nil && am != nil, "sicherung_geprueft: stand \(g.stand) oder am \(g.am) ist keine Zeit")
        if let stand, let am { pruefe(stand <= am, "sicherung_geprueft: stand \(g.stand) nach am \(g.am)") }
        if let b = g.befund { pruefe(!b.hasPrefix("/") && !b.contains(" /"), "sicherung_geprueft: Pfad im Befund (ohne Token lesbar): \(b)") }
        if g.ergebnis == SicherungGeprueft.fehler {
            pruefe(g.befundCode != nil, "sicherung_geprueft: fehler ohne befund_code")
            pruefe(nichtWiederherstellbar && gesundheit.status == "eingeschraenkt",
                   "sicherung_geprueft fehler, /gesundheit \(gesundheit.status) ohne sicherung_nicht_wiederherstellbar")
        } else {
            pruefe(!nichtWiederherstellbar, "sicherung_geprueft ok, /gesundheit nennt trotzdem sicherung_nicht_wiederherstellbar")
        }
        var auch = ""
        if let t = k.token {
            let e = try await klient.anfrage("GET", "/einstellungen", token: t)
            if e.status == 200 {
                let w = try dekodiere(FilmhortProtokoll.Einstellungen.self, e, "GET /einstellungen").sicherungGeprueft
                pruefe(w == g, "GET /einstellungen: sicherung_geprueft \(w?.ergebnis ?? "fehlt"), /server nennt \(g.ergebnis)")
                auch = ", gleich in /einstellungen"
            }
        }
        k.hinweise.append("S75: \(g.ergebnis), Stand \(g.stand), geprueft \(g.am)\(g.befundCode.map { ", \($0)" } ?? "")\(auch)")
    }
}
