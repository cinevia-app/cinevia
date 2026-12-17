import Foundation
import FilmhortProtokoll

extension Pruefung {
    /// Bekannte Schritte von `einlesen.schritt` (offene Liste: ein anderer Wert ist ein Hinweis, keine Abweichung).
    static let einlesenSchritte: Set<String> = ["dateien", "technik", "abschluss"]

    /// S77 (Server-Sitzung 48, Auftrag 42 Punkt 2): `einlesen` in `GET /einstellungen` (Recht `verwalten`), nur lesend.
    /// Zweimal gelesen: Zeiten sind Zeiten, Zahlen nicht negativ, `technik_fertig` hoechstens `technik_gesamt`, Angaben
    /// zum laufenden Lauf (`schritt`, `bremse`, `technik_*`) nur mit `laeuft_seit`, Angaben zum letzten (`zuletzt_*`) nur
    /// mit `zuletzt`, ein laufender Lauf beginnt nicht vor dem Ende des letzten, und beim selben Lauf geht
    /// `technik_fertig` nicht zurueck. Die Zahlen stehen nicht in `GET /server`. Ohne Token mit `verwalten` oder ohne
    /// das Feld (aelterer Server) uebersprungen. Loest kein Einlesen aus.
    func s77() async throws {
        guard let t = k.token else { throw Ueberspringen(grund: "ohne Token (GET /einstellungen braucht verwalten)") }
        let e1 = try await klient.anfrage("GET", "/einstellungen", token: t)
        if e1.status == 401 || e1.status == 403 { throw Ueberspringen(grund: "GET /einstellungen: Status \(e1.status), Token ohne verwalten") }
        guard pruefe(e1.status == 200, "GET /einstellungen: Status \(e1.status) statt 200") else { return }
        guard let erst = try dekodiere(FilmhortProtokoll.Einstellungen.self, e1, "GET /einstellungen").einlesen else {
            throw Ueberspringen(grund: "GET /einstellungen ohne einlesen (aelterer Server)")
        }
        pruefeEinlesen(erst, "erstes Lesen")
        let e2 = try await klient.anfrage("GET", "/einstellungen", token: t)
        guard pruefe(e2.status == 200, "GET /einstellungen (zweites Lesen): Status \(e2.status)") else { return }
        let zweit = try dekodiere(FilmhortProtokoll.Einstellungen.self, e2, "GET /einstellungen").einlesen
        guard pruefe(zweit != nil, "einlesen fehlt beim zweiten Lesen") , let zweit else { return }
        pruefeEinlesen(zweit, "zweites Lesen")
        if let s1 = erst.laeuftSeit, s1 == zweit.laeuftSeit, let f1 = erst.technikFertig, let f2 = zweit.technikFertig {
            pruefe(f2 >= f1, "einlesen: technik_fertig beim selben Lauf (seit \(s1)) von \(f1) auf \(f2) zurueck")
        }
        if let z1 = erst.zuletzt.flatMap(Self.zeit), let z2 = zweit.zuletzt.flatMap(Self.zeit) {
            pruefe(z2 >= z1, "einlesen: zuletzt ging zurueck (\(erst.zuletzt!) -> \(zweit.zuletzt!))")
        }
        let s = try await klient.anfrage("GET", "/server")
        pruefe(!s.text.contains("\"technik_gesamt\"") && !s.text.contains("\"zuletzt_technik\""), "GET /server (ohne Token) nennt die Zahlen von einlesen")
        let stand = zweit.laeuftSeit.map { "laeuft seit \($0)\(zweit.schritt.map { ", \($0)" } ?? "")\(zweit.technikGesamt.map { ", Technik \(zweit.technikFertig ?? 0) von \($0)" } ?? "")\(zweit.bremse.map { ", Bremse \($0)" } ?? "")" }
            ?? "ruht"
        k.hinweise.append("S77: \(stand); zuletzt \(zweit.zuletzt ?? "noch keiner")\(zweit.zuletztSekunden.map { String(format: " (%.1f s", $0) + ", Technik \(zweit.zuletztTechnik ?? 0))" } ?? "")")
    }

    func pruefeEinlesen(_ e: EinlesenStand, _ wann: String) {
        for (name, wert) in [("laeuft_seit", e.laeuftSeit), ("zuletzt", e.zuletzt)] {
            if let w = wert { pruefe(Self.zeit(w) != nil, "einlesen (\(wann)): \(name) \(w) ist keine Zeit") }
        }
        for (name, wert) in [("technik_fertig", e.technikFertig), ("technik_gesamt", e.technikGesamt), ("zuletzt_technik", e.zuletztTechnik)] {
            if let w = wert { pruefe(w >= 0, "einlesen (\(wann)): \(name) \(w) negativ") }
        }
        if let s = e.zuletztSekunden { pruefe(s >= 0, "einlesen (\(wann)): zuletzt_sekunden \(s) negativ") }
        if let f = e.technikFertig, let g = e.technikGesamt { pruefe(f <= g, "einlesen (\(wann)): technik_fertig \(f) ueber technik_gesamt \(g)") }
        if e.laeuftSeit == nil {
            pruefe(e.schritt == nil && e.bremse == nil && e.technikFertig == nil && e.technikGesamt == nil,
                   "einlesen (\(wann)): schritt, bremse oder technik_* ohne laeuft_seit")
        }
        if e.zuletzt == nil {
            pruefe(e.zuletztSekunden == nil && e.zuletztTechnik == nil, "einlesen (\(wann)): zuletzt_sekunden oder zuletzt_technik ohne zuletzt")
        }
        if let s = e.schritt, !Self.einlesenSchritte.contains(s) { k.hinweise.append("S77: unbekannter Schritt \(s) (offene Liste)") }
        if let l = e.laeuftSeit.flatMap(Self.zeit), let z = e.zuletzt.flatMap(Self.zeit) {
            pruefe(l >= z, "einlesen (\(wann)): laufender Lauf seit \(e.laeuftSeit!) beginnt vor dem Ende des letzten (\(e.zuletzt!))")
        }
    }
}
