import Foundation
import FilmhortProtokoll

extension Pruefung {
    /// S65 (Server-Sitzung 32, Auftrag 26 Punkt 3): Selbstaktualisierung lesen, ohne etwas auszuloesen. Ohne
    /// Token `401`; mit `verwalten`: `GET /aktualisierung` mit `version` gleich `software.version` aus `/server`,
    /// bekanntem `zustand` und `weg`, `kanal` leer oder eine http(s)-Adresse; `aktualisierung_verfuegbar` in
    /// `/server` und `/gesundheit` passt zu `verfuegbar`. `POST /aktualisierung/einspielen` mit einer Fassung,
    /// die kein Kanal anbietet (`0.0.0-pruefung`), antwortet `409 keine_aktualisierung`. Nie gesendet:
    /// `POST /aktualisierung/pruefen` (riefe den Kanal ab) und ein Einspielen ohne `version`.
    func s65() async throws {
        let ohne = try await klient.anfrage("GET", "/aktualisierung")
        if ohne.status == 404 { throw Ueberspringen(grund: "Server kennt GET /aktualisierung nicht (aelter als Protokoll mit Selbstaktualisierung)") }
        problem(ohne, 401, "nicht_angemeldet", "GET /aktualisierung ohne Token")
        problem(try await klient.anfrage("POST", "/aktualisierung/einspielen", json: Data(#"{"version":"0.0.0-pruefung"}"#.utf8)), 401,
                "nicht_angemeldet", "POST /aktualisierung/einspielen ohne Token")
        let auskunft = try dekodiere(ServerAuskunft.self, try await klient.anfrage("GET", "/server"), "GET /server")
        guard let t = k.token else { k.hinweise.append("S65: ohne Token nur 401 geprueft"); return }
        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        guard ich.rechte.contains(.verwalten) else {
            problem(try await klient.anfrage("GET", "/aktualisierung", token: t), 403, "recht_fehlt", "GET /aktualisierung ohne verwalten")
            k.hinweise.append("S65: Token ohne verwalten, nur 401/403 geprueft")
            return
        }
        let r = try await klient.anfrage("GET", "/aktualisierung", token: t)
        guard pruefe(r.status == 200, "GET /aktualisierung mit verwalten: Status \(r.status) statt 200") else { return }
        json(r, "GET /aktualisierung")
        let a = try dekodiere(Aktualisierung.self, r, "GET /aktualisierung")
        if let sw = auskunft.software {
            pruefe(a.version == sw.version, "GET /aktualisierung: version \(a.version), /server nennt \(sw.version)")
        }
        pruefe(a.zustand.istBekannt, "GET /aktualisierung: zustand \(a.zustand.rawValue) unbekannt")
        pruefe(a.weg.istBekannt, "GET /aktualisierung: weg \(a.weg.rawValue) unbekannt")
        if let kanal = a.kanal { pruefe(kanal.hasPrefix("https://") || kanal.hasPrefix("http://"), "GET /aktualisierung: kanal \(kanal) ist keine http(s)-Adresse") }
        if a.zustand == .verfuegbar {
            pruefe(a.verfuegbar != nil, "GET /aktualisierung: zustand verfuegbar ohne verfuegbar")
            pruefe(auskunft.aktualisierungVerfuegbar == a.verfuegbar?.version,
                   "GET /server: aktualisierung_verfuegbar \(auskunft.aktualisierungVerfuegbar ?? "fehlt"), /aktualisierung nennt \(a.verfuegbar?.version ?? "-")")
        }
        if let v = auskunft.aktualisierungVerfuegbar {
            pruefe(a.verfuegbar?.version == v, "GET /server: aktualisierung_verfuegbar \(v), /aktualisierung nennt \(a.verfuegbar?.version ?? "nichts")")
        }
        let g = try await klient.anfrage("GET", "/gesundheit")
        if g.status == 200, let x = try? Protokoll.decoder.decode(Gesundheit.self, from: g.daten) {
            pruefe(x.aktualisierungVerfuegbar == auskunft.aktualisierungVerfuegbar,
                   "GET /gesundheit: aktualisierung_verfuegbar \(x.aktualisierungVerfuegbar ?? "fehlt"), /server nennt \(auskunft.aktualisierungVerfuegbar ?? "fehlt")")
        }
        let e = try await klient.anfrage("POST", "/aktualisierung/einspielen", json: Data(#"{"version":"0.0.0-pruefung"}"#.utf8), token: t)
        if a.zustand == .laeuft {
            problem(e, 409, "aktualisierung_laeuft", "POST /aktualisierung/einspielen waehrend eines Laufs")
        } else {
            problem(e, 409, "keine_aktualisierung", "POST /aktualisierung/einspielen mit nicht angebotener Fassung")
        }
        pruefe(e.status != 202, "POST /aktualisierung/einspielen mit 0.0.0-pruefung hat einen Lauf begonnen")
        k.hinweise.append("S65: \(a.version), zustand \(a.zustand.rawValue), weg \(a.weg.rawValue), kanal \(a.kanal == nil ? "aus" : "an")"
                          + (a.verfuegbar.map { ", verfuegbar \($0.version)" } ?? ""))
    }
}
