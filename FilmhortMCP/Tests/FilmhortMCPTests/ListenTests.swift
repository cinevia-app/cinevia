@testable import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing

/// Merkliste im Beispielserver wie beim Server (`/listen/merkliste`, `gemerkt` in `GET /titel`).
@Suite("Merkliste")
struct ListenTests {
    let r = Beispielrest(katalog: Katalog(), token: "geheim")

    func rufe(_ methode: String, _ pfad: String) async -> HTTPAntwort {
        await r.bearbeite(HTTPAnfrage(methode: methode, pfad: pfad, kopf: ["Authorization": "Bearer geheim"]))
    }

    @Test func aufnehmenLesenEntfernen() async throws {
        let pfad = "/api/v1/listen/merkliste/tit-0002"
        #expect(await rufe("GET", pfad).status == 404)
        let a = await rufe("PUT", pfad)
        #expect(a.status == 201)
        let e = try JSONWert.lies(a.koerper ?? Data()).als(ListenEintrag.self)
        #expect(e.titelId == "tit-0002" && e.liste == "merkliste")
        #expect(await rufe("PUT", pfad).status == 200)
        let titel = try JSONWert.lies(await rufe("GET", "/api/v1/titel?limit=50").koerper ?? Data()).als(Suchergebnis.self).eintraege
        #expect(titel.filter { $0.gemerkt == true }.map(\.id) == ["tit-0002"] && titel.allSatisfy { $0.gemerkt != nil })
        let liste = try JSONWert.lies(await rufe("GET", "/api/v1/listen/merkliste").koerper ?? Data()).als(Liste<ListenEintrag>.self)
        #expect(liste.eintraege.map(\.titelId) == ["tit-0002"] && liste.eintraege.first?.titel?.gemerkt == true)
        let unbekannt = await rufe("GET", "/api/v1/listen/favoriten")
        #expect(unbekannt.status == 404 && (try? JSONWert.lies(unbekannt.koerper ?? Data()).als(Fehler.self))?.detailCode == "liste_unbekannt")
        #expect(await rufe("PUT", "/api/v1/listen/merkliste/tit-9999").status == 404)
        #expect(await rufe("DELETE", pfad).status == 204)
        #expect(await rufe("GET", pfad).status == 404)
    }

    /// App-Sitzung: die Detailansicht traegt `gemerkt` (mit Token), der ETag `.g`; If-Match damit gilt.
    @Test func gemerktInDerDetailansicht() async throws {
        func detail() async throws -> (Titel, String) {
            let a = await rufe("GET", "/api/v1/titel/tit-0003")
            let etag = a.kopf.first { $0.0.lowercased() == "etag" }?.1 ?? ""
            return (try JSONWert.lies(a.koerper ?? Data()).als(Titel.self), etag)
        }
        let (vorher, e1) = try await detail()
        #expect(vorher.gemerkt == false && !e1.hasSuffix(".g\""))
        #expect(await rufe("PUT", "/api/v1/listen/merkliste/tit-0003").status == 201)
        let (nachher, e2) = try await detail()
        #expect(nachher.gemerkt == true && e2.hasSuffix(".g\"") && e2 != e1)
        #expect(Beispielrest.ohneGemerkt(e2) == e1)
        // ohne Demo-Ordner nennt der Beispielserver keine Bilder
        #expect(nachher.bilder == nil)
    }
}
