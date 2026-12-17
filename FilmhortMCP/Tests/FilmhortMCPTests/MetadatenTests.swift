@testable import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing

/// Demo-Metadaten, Filter, Sortierung und `GET /genres` im Beispielserver (wie protokoll/openapi.yaml).
@Suite("Metadaten und Filter")
struct MetadatenTests {
    let r = Beispielrest(katalog: Katalog(), token: "geheim")

    func hole(_ pfad: String, kopf: [String: String] = [:]) async -> HTTPAntwort {
        await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: pfad, kopf: kopf.merging(["Authorization": "Bearer geheim"]) { a, _ in a }))
    }

    func ids(_ abfrage: String) async throws -> [String] {
        let a = await hole("/api/v1/titel?" + abfrage)
        #expect(a.status == 200, "\(abfrage)")
        return try JSONWert.lies(a.koerper ?? Data()).als(Suchergebnis.self).eintraege.map(\.id)
    }

    @Test func detailJeSprache() async throws {
        let de = try JSONWert.lies(await hole("/api/v1/titel/tit-0001").koerper ?? Data()).als(Titel.self)
        #expect(de.metadaten?.textsprache == "ger" && de.metadaten?.genres?.contains("Horrorfilm") == true && de.metadaten?.fsk == 18)
        let en = await hole("/api/v1/titel/tit-0001", kopf: ["Accept-Language": "en-US,en;q=0.9"])
        #expect(en.kopfzeile("Vary") == "Accept-Language")
        let t = try JSONWert.lies(en.koerper ?? Data()).als(Titel.self)
        #expect(t.metadaten?.textsprache == "eng" && t.metadaten?.genres?.contains("horror film") == true)
        #expect(try JSONWert.lies(await hole("/api/v1/titel/tit-0002?sprache=eng").koerper ?? Data()).als(Titel.self).metadaten?.folgenbeschreibung?.contains("demo") == true)
        #expect(await hole("/api/v1/titel/tit-0001?sprache=fr").status == 400)
    }

    @Test func filterUndSortierung() async throws {
        #expect(try await ids("genre=Q200092") == ["tit-0001"])
        #expect(try await ids("genre=filmdrama") == ["tit-0002", "tit-0003"])
        #expect(try await ids("genre=drama") == ["tit-0002", "tit-0003"])
        #expect(try await ids("genre=Science%20Fiction") == ["tit-0001"])
        #expect(try await ids("fsk=16") == ["tit-0002", "tit-0003"])
        #expect(try await ids("jahr_von=2011&jahr_bis=2011").count == 3)
        #expect(try await ids("sortierung=-laufzeit").prefix(3) == ["tit-0001", "tit-0002", "tit-0003"])
        #expect(try await ids("suche=dinklage") == ["tit-0002", "tit-0003"])   // Besetzung, Folgen nach Staffel und Folge
        let grund = try JSONWert.lies(await hole("/api/v1/titel?suche=dinklage").koerper ?? Data()).als(Suchergebnis.self).eintraege.map(\.trefferGrund)
        #expect(grund == [.besetzung, .besetzung])
        for falsch in ["fsk=7", "jahr_von=11", "sortierung=bewertung", "jahr_von=2012&jahr_bis=2011"] {
            #expect(await hole("/api/v1/titel?" + falsch).status == 400, "\(falsch)")
        }
        let kurz = try JSONWert.lies(await hole("/api/v1/titel?suche=divide").koerper ?? Data()).als(Suchergebnis.self).eintraege.first
        #expect(kurz?.genres == ["Horror", "Science-Fiction"] && kurz?.laufzeit == 6720)
    }

    @Test func genresMitZaehlern() async throws {
        let g = try JSONWert.lies(await hole("/api/v1/genres?sprache=en").koerper ?? Data()).als(GenreListe.self)
        #expect(g.sprache == "eng" && g.eintraege.map(\.id) == ["drama", "fantasy", "horror", "science-fiction"])
        #expect(g.eintraege.first { $0.id == "horror" } == Genre(id: "horror", name: "Horror", anzahl: 1, genres: [Genre(id: "Q200092", name: "horror film", anzahl: 1)]))
        let de = try JSONWert.lies(await hole("/api/v1/genres").koerper ?? Data()).als(GenreListe.self)
        #expect(de.eintraege.last?.name == "Science-Fiction" && de.eintraege.first?.genres?.first?.name == "Filmdrama")
    }
}

/// `?verfuegbar=` und `verfuegbar_grund` im Beispielserver (Server-Sitzung 21, wie der Server).
@Suite("Verfuegbarkeit im Beispielserver")
struct VerfuegbarBeispielTests {
    @Test func filterUndGrund() async throws {
        let k = Katalog()
        let r = Beispielrest(katalog: k, token: "geheim")
        func liste(_ q: String) async throws -> (Int, [TitelKurz]) {
            let a = await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: "/api/v1/titel?" + q, kopf: ["Authorization": "Bearer geheim"]))
            guard a.status == 200 else { return (a.status, []) }
            return (a.status, try JSONWert.lies(a.koerper ?? Data()).als(Suchergebnis.self).eintraege)
        }
        let alle = try await liste("limit=100").1
        let n0 = try await liste("verfuegbar=false").1, j0 = try await liste("verfuegbar=true").1
        #expect(n0.isEmpty && j0.count == alle.count)
        let falsch = try await liste("verfuegbar=vielleicht").0
        #expect(falsch == 400)

        await k.nichtVerfuegbar(quelle: "qu-ferienhaus", kopiert: ["tit-0001"])
        let nein = try await liste("verfuegbar=false").1
        #expect(nein.contains { $0.id == "tit-0001" && $0.verfuegbarGrund == "wird_kopiert" })
        #expect(nein.filter { $0.id != "tit-0001" }.allSatisfy { $0.verfuegbarGrund == "quelle_nicht_erreichbar" } && nein.count > 1,
                "\(nein.map { ($0.id, $0.verfuegbarGrund ?? "-") })")
        let ja = try await liste("verfuegbar=true").1
        #expect(ja.allSatisfy { $0.verfuegbar && $0.verfuegbarGrund == nil } && ja.count + nein.count == alle.count)
    }
}

extension Katalog {
    func nichtVerfuegbar(quelle: String, kopiert: Set<String>) {
        if let i = quellen.firstIndex(where: { $0.id == quelle }) { quellen[i].erreichbar = false }
        wirdKopiert = kopiert
    }
}
