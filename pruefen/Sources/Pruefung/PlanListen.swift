import FilmhortProtokoll
import Foundation

/// S49: Merkliste je Konto (`/listen/merkliste`, `gemerkt` in `GET /titel`). Stellt den Stand am Ende
/// wieder her: ein Titel, der vorher nicht auf der Liste stand, steht danach auch nicht dort.
extension Pruefung {
    func s49() async throws {
        let t = try token()
        let l = try await klient.anfrage("GET", "/listen/merkliste", token: t)
        if l.status == 404, (try? Protokoll.decoder.decode(Fehler.self, from: l.daten))?.detailCode == "pfad_unbekannt" {
            throw Ueberspringen(grund: "Server kennt /listen/merkliste nicht")
        }
        guard pruefe(l.status == 200, "GET /listen/merkliste: Status \(l.status)") else { return }
        json(l, "GET /listen/merkliste")
        let vorher = try dekodiere(Liste<ListenEintrag>.self, l, "GET /listen/merkliste")
        let gemerkt = Set(vorher.eintraege.map(\.titelId))
        guard let titel = try await alleTitel().first(where: { !gemerkt.contains($0.id) }) else {
            throw Ueberspringen(grund: "kein Titel, der nicht schon auf der Merkliste steht")
        }
        let pfad = "/listen/merkliste/\(titel.id)"
        let a = try await klient.anfrage("PUT", pfad, token: t)
        if a.status == 403 { throw Ueberspringen(grund: "Token ohne Recht abspielen") }
        guard pruefe(a.status == 201, "PUT \(pfad): Status \(a.status) statt 201") else { return }
        let e = try dekodiere(ListenEintrag.self, a, "PUT \(pfad)")
        pruefe(e.titelId == titel.id && e.liste == "merkliste", "PUT: Eintrag \(e.titelId)/\(e.liste)")
        // zweites PUT: 200, Zeitpunkt bleibt
        let b = try await klient.anfrage("PUT", pfad, token: t)
        let e2 = try? Protokoll.decoder.decode(ListenEintrag.self, from: b.daten)
        pruefe(b.status == 200 && e2?.hinzugefuegtAm == e.hinzugefuegtAm, "zweites PUT: Status \(b.status), Zeitpunkt \(e2?.hinzugefuegtAm ?? "-") statt \(e.hinzugefuegtAm)")
        pruefe(try await klient.anfrage("GET", pfad, token: t).status == 200, "GET \(pfad) nach PUT nicht 200")
        let liste = try dekodiere(Liste<ListenEintrag>.self, try await klient.anfrage("GET", "/listen/merkliste", token: t), "GET /listen/merkliste")
        pruefe(liste.eintraege.first?.titelId == titel.id, "GET /listen/merkliste: neuester Eintrag \(liste.eintraege.first?.titelId ?? "-") statt \(titel.id)")
        pruefe(liste.eintraege.first?.titel?.id == titel.id, "GET /listen/merkliste: Eintrag ohne Kurzform des Titels")
        let suche = try dekodiere(Suchergebnis.self, try await klient.anfrage("GET", "/titel?limit=500", token: t), "GET /titel")
        if let k = suche.eintraege.first(where: { $0.id == titel.id }) {
            pruefe(k.gemerkt == true, "GET /titel: \(titel.id) mit gemerkt \(k.gemerkt.map(String.init) ?? "-") statt true")
        }
        problem(try await klient.anfrage("GET", "/listen/pruef-unbekannt", token: t), 404, "nicht_gefunden", "unbekannte Liste")
        // entfernen, auch doppelt 204
        pruefe(try await klient.anfrage("DELETE", pfad, token: t).status == 204, "DELETE \(pfad) nicht 204")
        pruefe(try await klient.anfrage("GET", pfad, token: t).status == 404, "GET \(pfad) nach DELETE nicht 404")
        pruefe(try await klient.anfrage("DELETE", pfad, token: t).status == 204, "zweites DELETE \(pfad) nicht 204")
        k.hinweise.append("S49: \(titel.id) aufgenommen und wieder entfernt, Merkliste vorher \(gemerkt.count) Eintraege")
    }
}
