import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import filmhort_server

/// SPARQL-Antwort wie von query.wikidata.org (gekuerzt): Mad Max: Fury Road mit mehreren Daten.
let madMaxSparql = """
    {"head":{"vars":["item"]},"results":{"bindings":[
    {"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q1757288"},"itemLabel":{"type":"literal","value":"Mad Max: Fury Road"},
     "typ":{"type":"uri","value":"http://www.wikidata.org/entity/Q11424"},"datum":{"type":"literal","value":"2015-05-22T00:00:00Z"},
     "tmdb":{"type":"literal","value":"76341"},"imdb":{"type":"literal","value":"tt1392190"},"dauer":{"type":"literal","value":"120"},
     "plakat":{"type":"uri","value":"http://commons.wikimedia.org/wiki/Special:FilePath/Mad%20Max%20Plakat.jpg"}},
    {"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q1757288"},"itemLabel":{"type":"literal","value":"Mad Max: Fury Road"},
     "typ":{"type":"uri","value":"http://www.wikidata.org/entity/Q11424"},"datum":{"type":"literal","value":"2015-05-14T00:00:00Z"}},
    {"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q999"},"itemLabel":{"type":"literal","value":"Mad Max"},
     "typ":{"type":"uri","value":"http://www.wikidata.org/entity/Q11424"},"datum":{"type":"literal","value":"1979-04-12T00:00:00Z"}}
    ]}}
    """

/// Zaehlt Abrufe und antwortet aus einer Tabelle (Teil der Adresse -> Antwort).
final class Netzersatz: @unchecked Sendable {
    let sperre = NIOLock()
    var adressen: [String] = []
    var kopf: [[(String, String)]] = []
    let antworten: [(String, Abruf.Antwort)]
    init(_ a: [(String, Abruf.Antwort)]) { antworten = a }
    func abrufer() -> @Sendable (String, [(String, String)], Int64) async throws -> Abruf.Antwort {
        { u, k, _ in
            self.sperre.withLock { self.adressen.append(u); self.kopf.append(k) }
            return self.antworten.first { u.contains($0.0) }?.1 ?? Abruf.Antwort(status: 404, koerper: [])
        }
    }
}

@Suite("Abgleich mit Wikidata und TMDB", .timeLimit(.minutes(3)))
struct AbgleichTests {
    @Test func sparqlAuswerten() throws {
        let k = try Abgleich.kandidaten(sparql: madMaxSparql)
        #expect(k.count == 2)
        #expect(k[0] == Abgleich.Kandidat(quelle: .wikidata, wikidataId: "Q1757288", tmdbId: 76341, imdbId: "tt1392190", titel: "Mad Max: Fury Road",
                                          jahr: 2015, dauer: 7200, serie: false,
                                          poster: "https://commons.wikimedia.org/wiki/Special:FilePath/Mad%20Max%20Plakat.jpg?width=500"))
        let a = Abgleich.Anfrage(titel: "Mad Max Fury Road", jahr: 2015, serie: false, dauer: 7223)
        #expect(Abgleich.punkte(k[0], a) == 1 && Abgleich.punkte(k[1], a) == 0.18)
        #expect(Abgleich.eindeutig(k.map { var x = $0; x.punkte = Abgleich.punkte($0, a); return x })?.wikidataId == "Q1757288")
        // ohne Jahr und Laufzeit: Titel und TMDB-Kennung (0,7), ohne Kennung reicht der Titel nicht
        #expect(Abgleich.punkte(k[0], .init(titel: "Mad Max Fury Road", serie: false)) == 0.7)
        #expect(Abgleich.punkte(k[1], .init(titel: "Mad Max", serie: false)) == 0.6)
        // eine Serie passt nicht zu einem Film
        var s = k[0]; s.serie = true
        #expect(Abgleich.punkte(s, a) == 0.6)
        #expect(Abgleich.sparql(suche: "Say \"Hi\"").contains(#"mwapi:search "Say \"Hi\"""#))
        #expect(!Abgleich.sparql(wikidataId: "Q1; DROP").contains("Q1; DROP"))
    }

    @Test func suchtexteUndPal() {
        #expect(Abgleich.suchtexte("Star Wars – A New Hope") == ["Star Wars – A New Hope", "A New Hope"])
        #expect(Abgleich.suchtexte("The Lord of the Rings – The Two Towers - disc1") == ["The Lord of the Rings – The Two Towers", "The Two Towers"])
        #expect(Abgleich.suchtexte("The Two Towers - Kinofassung") == ["The Two Towers"])
        #expect(Abgleich.suchtexte("Deadpool 2 Super Duper Cut") == ["Deadpool 2"])
        #expect(Abgleich.suchtexte("Monsieur Claude und seine Toechter") == ["Monsieur Claude und seine Toechter", "Monsieur Claude und seine Töchter"])
        #expect(Abgleich.suchtexte("Dune") == ["Dune"] && Abgleich.suchtexte("Alien: Covenant") == ["Alien: Covenant", "Covenant"])
        // Catch Me If You Can: DVD 8097 s, Kino 140 min
        #expect(Abgleich.laufzeitPasst(ist: 8097, soll: 8400, pal: true) && !Abgleich.laufzeitPasst(ist: 8097, soll: 8400, pal: false))
    }

    @Test func bremstNach429() async throws {
        try await mitTempVerzeichnis { v in
            let ablage = try Ablage(verzeichnis: v)
            let zaehler = NIOLockedValueBox(0)
            ablage.abrufer = { _, _, _ in
                let n = zaehler.withLockedValue { $0 += 1; return $0 }
                return n == 1 ? .init(status: 429, koerper: [], wiederNach: 1) : .init(status: 200, koerper: Array("ok".utf8))
            }
            let start = ContinuousClock.now
            let r = try await ablage.text("https://query.wikidata.org/sparql?x", abstand: .milliseconds(10))
            #expect(r.status == 200 && r.text == "ok" && zaehler.withLockedValue { $0 } == 2)
            #expect(ContinuousClock.now - start >= .seconds(1))
        }
    }

    @Test func ohneBezeichnung() throws {
        let json = #"{"results":{"bindings":[{"item":{"value":"http://www.wikidata.org/entity/Q20430699"},"itemLabel":{"value":"Q20430699"},"typ":{"value":"http://www.wikidata.org/entity/Q11424"},"original":{"value":"Alien: Covenant"}}]}}"#
        let k = try Abgleich.kandidaten(sparql: json)
        #expect(k.first?.titel == "Alien: Covenant" && k.first?.originaltitel == nil)
    }

    /// P18 nur ohne P3383, auch wenn die Zeile mit dem Plakat spaeter kommt.
    @Test func bildAlsRueckfall() throws {
        func zeile(_ q: String, plakat: String? = nil, bild: String? = nil) -> String {
            var f = [#""item":{"value":"http://www.wikidata.org/entity/\#(q)"}"#, #""itemLabel":{"value":"\#(q)x"}"#,
                     #""typ":{"value":"http://www.wikidata.org/entity/Q11424"}"#]
            if let plakat { f.append(#""plakat":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/\#(plakat)"}"#) }
            if let bild { f.append(#""bild":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/\#(bild)"}"#) }
            return "{" + f.joined(separator: ",") + "}"
        }
        let json = #"{"results":{"bindings":["# + [zeile("Q1", bild: "Szene.jpg"), zeile("Q1", plakat: "Plakat.jpg", bild: "Szene.jpg"),
                                                     zeile("Q2", bild: "Nur.jpg"), zeile("Q3")].joined(separator: ",") + "]}}"
        let k = try Abgleich.kandidaten(sparql: json)
        #expect(k.first { $0.wikidataId == "Q1" }?.poster?.contains("Plakat.jpg") == true)
        #expect(k.first { $0.wikidataId == "Q2" }?.poster?.contains("Nur.jpg") == true)
        #expect(k.first { $0.wikidataId == "Q3" }?.poster == nil)
    }

    @Test func adressen() {
        #expect(Abruf.zerlegen("https://query.wikidata.org/sparql?x=1") == .init(tls: true, rechner: "query.wikidata.org", port: 443, pfad: "/sparql?x=1"))
        #expect(Abruf.zerlegen("http://localhost:8080") == .init(tls: false, rechner: "localhost", port: 8080, pfad: "/"))
        #expect(Abruf.zerlegen("ftp://x") == nil)
        #expect(Abruf.kodiert("Mad Max: ä") == "Mad%20Max%3A%20%C3%A4")
    }

    @Test func anwendenMitBelegen() {
        let v = Zuordnung.vorschlag(.init(name: "Mad Max Fury Road (2015).mkv", dauer: 7223.4))
        let k = Abgleich.Kandidat(quelle: .wikidata, wikidataId: "Q1757288", tmdbId: 76341, titel: "Mad Max: Fury Road", jahr: 2015, dauer: 7200, serie: false)
        let i = Abgleich.anwenden(k, auf: v.identitaet, art: .film, dauer: 7223.4)
        #expect(i.wikidataId == "Q1757288" && i.tmdbId == 76341 && i.laufzeitSoll == 7200 && i.status == .vorschlag && i.herkunft == .wikidata)
        #expect(i.belege.contains { $0.feld == .laufzeit && $0.vergleichQuelle == .wikidata && $0.toleranz == 180 && $0.passt == true })
        #expect(i.belege.filter { $0.feld == .laufzeit }.count == 1)
        #expect(i.belege.filter { $0.quelle == .wikidata }.allSatisfy { $0.passt == true })
        // zweimal angewendet: keine doppelten Belege
        #expect(Abgleich.anwenden(k, auf: i, art: .film, dauer: 7223.4) == i)
        // falsches Jahr: Gegenbeleg, Vertrauen sinkt
        var j = k; j.jahr = 1979
        let f = Abgleich.anwenden(j, auf: v.identitaet, art: .film, dauer: 7223.4)
        #expect(f.belege.contains { $0.feld == .jahr && $0.passt == false } && Zuordnung.vertrauen(f) < Zuordnung.vertrauen(i))
    }

    @Test func katalogAbgleichUndPoster() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/filme"
            try schreibe(q + "/Mad Max Fury Road (2015).mkv", [1, 2, 3])
            try schreibe(q + "/Akte X S01E01-E04.iso", [4])
            let k = try Katalog(pfad: v + "/k.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [q]))
            let ablage = try Ablage(verzeichnis: v)
            let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            let netz = Netzersatz([("Special:FilePath", .init(status: 200, typ: "image/png", koerper: png)),
                                   ("Mad%20Max", .init(status: 200, typ: "application/sparql-results+json", koerper: Array(madMaxSparql.utf8))),
                                   ("query.wikidata.org", .init(status: 200, koerper: Array(#"{"results":{"bindings":[]}}"#.utf8)))])
            ablage.abrufer = netz.abrufer()
            let a = Abgleich(ablage: ablage, tmdbSchluessel: nil)
            let r = await k.abgleichen(a)
            // Mad Max (1 Abfrage, das Poster zur Pruefung auf Hochformat und sein Nachweis bei Commons, Stand 12), Akte X:
            // de und en ohne Treffer
            #expect(r.geprueft == 2 && r.zugeordnet == 1 && r.fehler == nil && r.abrufe == 5)
            let t = try k.titelSuchen(suche: "mad max", status: [], art: nil, serie: nil, limit: 5, ab: 0, erreichbar: [:]).eintraege
            let m = try #require(t.first)
            #expect(m.tmdbId == 76341 && m.status == .vorschlag && m.poster == "/api/v1/titel/\(m.id)/bilder/poster")
            let n = try #require(Zugang.nummer(m.id, praefix: "tit-"))
            let erster = try #require(try k.pruefKandidaten(n)?.first)
            #expect(erster.tmdbId == 76341 && erster.wikidataId == "Q1757288" && erster.titel == "Mad Max: Fury Road" && erster.jahr == 2015 && erster.punkte == 1)
            #expect(erster.quelle == .wikidata && erster.bild == "/api/v1/titel/\(m.id)/kandidaten/Q1757288/bild")
            #expect(erster.gruende?.compactMap(\.textCode) == ["kandidat_titel_gleich", "kandidat_jahr_gleich", "kandidat_tmdb_kennung"])
            // Poster einmal holen, dann aus der Ablage
            let url = try #require(try k.posterAdresse(n))
            let b1 = try #require(try await ablage.bild(url)), b2 = try #require(try await ablage.bild(url))
            #expect(b1 == b2 && b1.typ == "image/png" && FileManager.default.contents(atPath: b1.pfad).map(Array.init) == png)
            #expect(netz.adressen.filter { $0.contains("FilePath") }.count == 1)
            // zweiter Lauf: nichts zu tun
            let r2 = await k.abgleichen(a)
            #expect(r2.geprueft == 0 && r2.abrufe == 0)
            // eine Kennung von Hand: neuer Stand, Abfrage ueber die ID, IDs bleiben
            _ = try k.identitaetAendern(n, IdentitaetAenderung(wikidataId: .setzen("Q999")), wennGleich: nil, von: "test", jetzt: 1)
            let r3 = await k.abgleichen(a)
            #expect(r3.geprueft == 1 && netz.adressen.last?.contains("wd%3AQ999") == true)
            #expect(try k.identitaet(n)?.0.wikidataId == "Q999")
        }
    }

    /// Serienposter (Server-Sitzung 4): die Serie selbst abgleichen, Logo P154 als Rueckfall, Folgen erben.
    @Test func serienPoster() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/serien"
            for n in ["a", "b"] { try schreibe(q + "/\(n).mkv", [1]) }
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.sidecarsAn = false
            try await k.einlesen(Katalog.quellen(aus: [q]))
            let alle = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            let nummern = try alle.map { try #require(Zugang.nummer($0.id, praefix: "tit-")) }
            for (i, n) in nummern.enumerated() {
                let b = SerienBezug(wikidataId: "Q23572", titel: "Game of Thrones", staffel: 1, folge: i + 1)
                _ = try k.identitaetAendern(n, IdentitaetAenderung(art: .folge, serie: .setzen(b)), wennGleich: nil, von: "test", jetzt: 1)
            }
            let got = """
                {"results":{"bindings":[{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q23572"},
                 "itemLabel":{"type":"literal","value":"Game of Thrones"},"typ":{"type":"uri","value":"http://www.wikidata.org/entity/Q5398426"},
                 "logo":{"type":"uri","value":"http://commons.wikimedia.org/wiki/Special:FilePath/GoT%20logo.svg"}}]}}
                """
            let ablage = try Ablage(verzeichnis: v)
            let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            let netz = Netzersatz([("Special:FilePath", .init(status: 200, typ: "image/png", koerper: png)),
                                   ("wd%3AQ23572", .init(status: 200, typ: "application/sparql-results+json", koerper: Array(got.utf8))),
                                   ("query.wikidata.org", .init(status: 200, koerper: Array(#"{"results":{"bindings":[]}}"#.utf8)))])
            ablage.abrufer = netz.abrufer()
            let a = Abgleich(ablage: ablage, tmdbSchluessel: nil)
            await k.abgleichen(a)
            let logo = "https://commons.wikimedia.org/wiki/Special:FilePath/GoT%20logo.svg?width=500"
            #expect(try k.serienPosterAdresse("ser-Q23572") == logo)
            let s = try #require(try k.serien(limit: 5, ab: 0, erreichbar: [:]).eintraege.first)
            #expect(s.poster == "/api/v1/serien/ser-Q23572/bilder/poster")
            // Folgen ohne eigenes Poster erben es
            let f = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            #expect(f.allSatisfy { $0.poster == "/api/v1/serien/ser-Q23572/bilder/poster" }, "\(f.map(\.poster))")
            #expect(try k.posterAdresse(nummern[0]) == logo)
            let titel = try #require(try k.titel(nummern[0], erreichbar: [:]))
            #expect(titel.0.bilder?.poster != nil)
            // zweiter Lauf: Serie schon abgeglichen
            #expect(await k.serienAbgleichen(a) == 0)
        }
    }

    @Test func tmdbSchluesselNichtImSpeicher() async throws {
        try await mitTempVerzeichnis { v in
            let ablage = try Ablage(verzeichnis: v)
            let netz = Netzersatz([("/search/movie", .init(status: 200, koerper: Array(#"{"results":[{"id":603,"title":"Matrix","original_title":"The Matrix","release_date":"1999-03-30","poster_path":"/m.jpg"}]}"#.utf8))),
                                   ("/movie/603", .init(status: 200, koerper: Array(#"{"id":603,"title":"Matrix","original_title":"The Matrix","release_date":"1999-03-30","runtime":136,"poster_path":"/m2.jpg"}"#.utf8))),
                                   ("query.wikidata.org", .init(status: 200, koerper: Array(#"{"results":{"bindings":[]}}"#.utf8)))])
            ablage.abrufer = netz.abrufer()
            let schluessel = String(repeating: "a1", count: 16)
            let a = Abgleich(ablage: ablage, tmdbSchluessel: schluessel)
            let k = try await a.kandidaten(.init(titel: "Matrix", jahr: 1999, serie: false, dauer: 8160))
            #expect(k.first?.tmdbId == 603 && k.first?.dauer == 8160 && k.first?.poster == "https://image.tmdb.org/t/p/w500/m2.jpg" && k.first?.punkte == 1)
            #expect(netz.adressen.contains { $0.contains("api_key=" + schluessel) })
            let gespeichert = try ablage.db.mitSperre { try ablage.db.texte("SELECT schluessel FROM abruf WHERE schluessel LIKE ?", "%themoviedb%") }
            #expect(gespeichert.count == 2 && gespeichert.allSatisfy { !$0.contains(schluessel) })
            // v4-Token als Bearer
            let b = Abgleich(ablage: try Ablage(verzeichnis: v + "/b"), tmdbSchluessel: "eyJ.lang.token")
            b.ablage.abrufer = netz.abrufer()
            _ = try await b.kandidaten(.init(titel: "Matrix", jahr: 1999, serie: false))
            #expect(netz.kopf.contains { $0.contains { $0 == ("Authorization", "Bearer eyJ.lang.token") } })
        }
    }

    /// Gegen das echte Wikidata (nur mit FILMHORT_NETZ=1): NIO-Client mit TLS, Weiterleitung beim Poster.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILMHORT_NETZ"] == "1"))
    func echtesWikidata() async throws {
        try await mitTempVerzeichnis { v in
            let a = Abgleich(ablage: try Ablage(verzeichnis: v), tmdbSchluessel: nil)
            let k = try await a.kandidaten(.init(titel: "Mad Max Fury Road", jahr: 2015, serie: false, dauer: 7223))
            #expect(k.first?.wikidataId == "Q1757288" && k.first?.tmdbId == 76341)
            let s = try await a.kandidaten(.init(titel: "Akte X", serie: true))
            print("Akte X:", s.prefix(3).map { "\($0.titel) \($0.wikidataId ?? "") \($0.tmdbSerie.map(String.init) ?? "-") \($0.punkte)" })
            #expect(s.first?.serie == true && s.first?.tmdbSerie == 4087 && Abgleich.eindeutig(s)?.wikidataId == "Q2744")
            if let p = k.first?.poster {
                let b = try await a.ablage.bild(p)
                print("Poster:", p, b?.typ ?? "keins")
            }
        }
    }
}
