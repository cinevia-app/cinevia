import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

/// Poster aus dem Bild des Kandidaten der Zuordnung, wenn es kein Plakat gibt (Server-Sitzung 60, Auftrag 54 Punkt 2;
/// Befund 17 der App: fuenf von sechs Kacheln in "Weiterschauen" ohne Bild).
@Suite("Poster aus dem Kandidatenbild", .timeLimit(.minutes(3)))
struct KandidatPosterTests {
    static let lizenz = #"""
        {"batchcomplete":"","query":{"pages":{"-1":{"ns":6,"title":"File:Klein Logo.png","missing":"","known":"","imageinfo":[{"extmetadata":{
        "Artist":{"value":"<a href=\"//commons.wikimedia.org/wiki/User:Beispiel\" title=\"User:Beispiel\">Bei &amp; Spiel</a>\n","source":"commons-desc-page"},
        "LicenseShortName":{"value":"CC BY-SA 4.0","source":"commons-desc-page","hidden":""},
        "LicenseUrl":{"value":"https://creativecommons.org/licenses/by-sa/4.0","source":"commons-desc-page","hidden":""}}}]}}}}
        """#

    @Test func lizenzAusCommons() throws {
        let m = try #require(Abgleich.commonsLizenz(Self.lizenz))
        #expect(m.lizenz == "CC BY-SA 4.0" && m.url == "https://creativecommons.org/licenses/by-sa/4.0" && m.urheber == "Bei & Spiel")
        #expect(Abgleich.commonsLizenz(#"{"query":{"pages":{"1":{"title":"File:X.png"}}}}"#) == nil)
        #expect(Abgleich.commonsDatei("https://commons.wikimedia.org/wiki/Special:FilePath/Dune%20%28Logo%29.png?width=500") == "Dune%20%28Logo%29.png")
        #expect(Abgleich.commonsDatei("https://image.tmdb.org/t/p/w500/x.jpg") == nil)
        #expect(Abgleich.klartext("<span>A</span>\n &quot;B&quot;  C") == "A \"B\" C")
    }

    /// Ganzer Weg: Kandidat nur mit Logo (quer, kein Plakat), Zuordnung `vorschlag`. Titel, Titelliste und Poster nennen
    /// das Bild mit Herkunft und Nachweis; ein offener Titel (Kandidat nicht zugeordnet) bekommt keins.
    @Test func ueberHTTP() async throws {
        let quer = HintergrundTests.png(500, 194)
        let antwort = KandidatenBildTests.sparql([
            KandidatenBildTests.zeile("Q501", "klein", extra: #","tmdb":{"value":"501"},"logo":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Klein%20Logo.png"}"#),
        ])
        let netz = Netzersatz([("FilePath/Klein%20Logo.png", .init(status: 200, typ: "image/png", koerper: quer)),
                               ("w/api.php", .init(status: 200, typ: "application/json", koerper: Array(Self.lizenz.utf8))),
                               ("query.wikidata.org", .init(status: 200, typ: "application/sparql-results+json", koerper: Array(antwort.utf8)))])
        try await H.mitServer(anpassen: { d, v in
            let ablage = try Ablage(verzeichnis: v)
            ablage.abrufer = netz.abrufer()
            d.ablage = ablage
        }) { u in
            let k = u.dienste.katalog
            let t = try #require(try k.titelSuchen(suche: "klein", status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
            #expect(t.poster == nil)
            _ = await k.abgleichen(Abgleich(ablage: try #require(u.dienste.ablage), tmdbSchluessel: nil))
            // das Logo ist quer: kein Plakat aus dem Abgleich
            let n = try #require(Zugang.nummer(t.id, praefix: "tit-"))
            #expect(try k.posterAdresse(n) == nil)

            let a = try await H.curl(u, "/api/v1/titel/\(t.id)")
            #expect(a.status == 200)
            let titel = try Protokoll.decoder.decode(Titel.self, from: Data(a.koerper))
            #expect(titel.identitaet.status == .vorschlag && titel.identitaet.wikidataId == "Q501")
            let b = try #require(titel.bilder)
            #expect(b.poster == "/api/v1/titel/\(t.id)/bilder/poster" && b.posterHerkunft == "kandidat")
            #expect(b.posterNachweis == BildNachweis(quelle: "commons", seite: "https://commons.wikimedia.org/wiki/File:Klein%20Logo.png",
                                                     lizenz: "CC BY-SA 4.0", lizenzUrl: "https://creativecommons.org/licenses/by-sa/4.0",
                                                     urheber: "Bei & Spiel"))
            let roh = String(decoding: a.koerper, as: UTF8.self)
            #expect(roh.contains(#""poster_herkunft":"kandidat""#) && roh.contains(#""lizenz_url":"#))

            let l = try await H.curl(u, "/api/v1/titel?suche=klein")
            let liste = try Protokoll.decoder.decode(Liste<TitelKurz>.self, from: Data(l.koerper))
            let e = try #require(liste.eintraege.first { $0.id == t.id })
            #expect(e.poster == "/api/v1/titel/\(t.id)/bilder/poster" && e.posterHerkunft == "kandidat")

            let p1 = try await H.curl(u, "/api/v1/titel/\(t.id)/bilder/poster")
            #expect(p1.status == 200 && p1.koerper == quer)
            let p2 = try await H.curl(u, "/api/v1/titel/\(t.id)/bilder/poster")
            #expect(p2.status == 200 && netz.adressen.filter { $0.contains("FilePath/Klein%20Logo.png") }.count == 1)
            // dasselbe Bild wie in der Pruefliste
            let kb = try await H.curl(u, "/api/v1/titel/\(t.id)/kandidaten/Q501/bild")
            #expect(kb.status == 200 && kb.koerper == quer)

            // Zuordnung zurueck auf offen (andere Kennung): das Bild gehoert nicht mehr zum Titel
            _ = try k.identitaetAendern(n, IdentitaetAenderung(wikidataId: .setzen("Q999")), wennGleich: nil, von: "test", jetzt: 1)
            let c = try await H.curl(u, "/api/v1/titel/\(t.id)")
            let ohne = try Protokoll.decoder.decode(Titel.self, from: Data(c.koerper))
            #expect(ohne.bilder?.poster == nil && ohne.bilder?.posterHerkunft == nil)
            #expect(try await H.curl(u, "/api/v1/titel/\(t.id)/bilder/poster").status == 404)
            let l2 = try await H.curl(u, "/api/v1/titel?suche=klein")
            let e2 = try #require(try Protokoll.decoder.decode(Liste<TitelKurz>.self, from: Data(l2.koerper)).eintraege.first { $0.id == t.id })
            #expect(e2.poster == nil && e2.posterHerkunft == nil)
        }
    }
}
