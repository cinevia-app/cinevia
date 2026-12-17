import Foundation
import FilmhortProtokoll

extension Pruefung {
    /// S64 (Server-Sitzung 31, Auftrag 25 Punkt 2): Erststart und Einrichtung, soweit sie sich an einem
    /// laufenden Server pruefen laesst, ohne etwas zu aendern. `einrichtung` in `/server` und `/gesundheit`
    /// gleich; ist der Server eingerichtet, gibt `POST /einrichtung` kein Token mehr (`409
    /// schon_eingerichtet`, von aussen `403 nur_lokales_netz`). Mit `verwalten`: `GET /einrichtung/laufwerke`
    /// (Groessen stimmig, Vorschlaege unter dem Laufwerk), `GET /pairing` als Liste, `POST /quellen` mit
    /// relativem Pfad `400`; ohne Token `401`. Ein noch offener Server wird nicht eingerichtet (das legte ein
    /// Token an); den Weg dort prueft scripts/pruefe-erstinstallation.sh.
    func s64() async throws {
        let s = try await klient.anfrage("GET", "/server")
        let auskunft = try dekodiere(ServerAuskunft.self, s, "GET /server")
        guard let stand = auskunft.einrichtung else {
            throw Ueberspringen(grund: "Server nennt einrichtung in /server nicht (aelter als Protokoll mit Einrichtung)")
        }
        pruefe(stand.istBekannt, "GET /server: einrichtung \(stand.rawValue) ist weder offen noch fertig")
        let g = try await klient.anfrage("GET", "/gesundheit")
        if g.status == 200, let x = try? Protokoll.decoder.decode(Gesundheit.self, from: g.daten) {
            pruefe(x.einrichtung == stand, "GET /gesundheit: einrichtung \(x.einrichtung?.rawValue ?? "fehlt"), /server nennt \(stand.rawValue)")
        }
        problem(try await klient.anfrage("GET", "/einrichtung/laufwerke"), 401, "nicht_angemeldet", "GET /einrichtung/laufwerke ohne Token")

        var hinweis = "S64: einrichtung \(stand.rawValue)"
        if stand == .fertig {
            let e = try await klient.anfrage("POST", "/einrichtung", json: Self.kodiere(EinrichtungAnfrage(name: "Pruefung")))
            if e.status == 403 {
                problem(e, 403, "nur_lokales_netz", "POST /einrichtung von ausserhalb")
                hinweis += ", POST /einrichtung 403 (Pruefung nicht aus dem eigenen Netz)"
            } else {
                problem(e, 409, "schon_eingerichtet", "POST /einrichtung am eingerichteten Server")
                if e.status == 201 { meldungen.append("POST /einrichtung hat am eingerichteten Server ein Token angelegt; bitte am Rechner widerrufen") }
            }
        } else {
            hinweis += ", POST /einrichtung nicht gesendet (legte ein Token an)"
        }

        guard let t = k.token else { k.hinweise.append(hinweis + "; ohne Token nur der Stand geprueft"); return }
        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        guard ich.rechte.contains(.verwalten) else {
            problem(try await klient.anfrage("GET", "/einrichtung/laufwerke", token: t), 403, "recht_fehlt", "GET /einrichtung/laufwerke ohne verwalten")
            k.hinweise.append(hinweis + "; Laufwerke und Quellen nicht geprueft (Token ohne verwalten)")
            return
        }
        let l = try await klient.anfrage("GET", "/einrichtung/laufwerke", token: t)
        guard pruefe(l.status == 200, "GET /einrichtung/laufwerke: Status \(l.status) statt 200") else { return }
        json(l, "GET /einrichtung/laufwerke")
        let laufwerke = try dekodiere(Laufwerke.self, l, "GET /einrichtung/laufwerke")
        for w in laufwerke.eintraege {
            pruefe(w.pfad.hasPrefix("/"), "Laufwerk \(w.pfad): Pfad nicht absolut")
            if let gr = w.groesse, let fr = w.frei { pruefe(fr <= gr, "Laufwerk \(w.pfad): frei \(fr) groesser als groesse \(gr)") }
            for v in w.vorschlaege {
                pruefe(v.pfad == w.pfad || v.pfad.hasPrefix(w.pfad == "/" ? "/" : w.pfad + "/"),
                       "Laufwerk \(w.pfad): Vorschlag \(v.pfad) liegt nicht darunter")
                pruefe(v.videos > 0, "Laufwerk \(w.pfad): Vorschlag \(v.pfad) ohne Videos")
            }
        }
        let p = try await klient.anfrage("GET", "/pairing", token: t)
        if pruefe(p.status == 200, "GET /pairing mit verwalten: Status \(p.status) statt 200") {
            let w = try dekodiere(Liste<PairingWartend>.self, p, "GET /pairing")
            pruefe(w.eintraege.allSatisfy { $0.status == .wartet && !$0.code.isEmpty }, "GET /pairing: Eintrag nicht wartend oder ohne Code")
        }
        // Nur ungueltige Anlagen: eine gueltige legte eine Quelle an und loeste ein Einlesen aus
        problem(try await klient.anfrage("POST", "/quellen", json: Data(#"{"pfad":"filme"}"#.utf8), token: t), 400, "ungueltige_anfrage",
                "POST /quellen mit relativem Pfad")
        problem(try await klient.anfrage("POST", "/quellen", json: Data(#"{"pfad":"/es/gibt/diesen/ordner/nicht-s64"}"#.utf8), token: t), 400,
                "ungueltige_anfrage", "POST /quellen mit fehlendem Ordner")
        let vorschlaege = laufwerke.eintraege.reduce(0) { $0 + $1.vorschlaege.count }
        k.hinweise.append(hinweis + "; \(laufwerke.eintraege.count) Laufwerke, \(vorschlaege) Vorschlaege")
    }
}
