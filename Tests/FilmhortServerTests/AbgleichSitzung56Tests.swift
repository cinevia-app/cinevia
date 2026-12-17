import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Server-Sitzung 56: veraltete Laufzeiten der Disc (Hauptplaylist frueher eine Verwirr-Playlist), Originaltitel nach
/// der Originalsprache, Disc-Bezeichnung ohne Artikel. Faelle nachgebaut aus `/titel` und `/pruefen` am Pi (nur gelesen).
@Suite("Abgleich: Laufzeit, Originaltitel, Artikel", .timeLimit(.minutes(3)))
struct AbgleichSitzung56Tests {
    typealias K = Abgleich.Kandidat

    /// Wie tit-446 am Pi: der Katalog legte 18750,7 s an (Schleife 00020), die Technik der Fassung sagt heute 8087,371 s
    /// (00800); Wikidata 130 min.
    static func jedi(laufzeiten: [Double]) -> Identitaet {
        Identitaet(titel: "Sternreich – Return of the Knights", jahr: 1983, status: .vorschlag, belege: [
            Beleg(feld: .titel, quelle: .bestand, wert: .text("Sternreich – Return of the Knights"), vergleichQuelle: .dateiname,
                  vergleichWert: .text("return-of-the-knights"), passt: true),
        ] + laufzeiten.map { Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl($0), passt: nil) }, herkunft: .wikidata)
    }

    static let kandidat = K(quelle: .wikidata, wikidataId: "Q2001", titel: "Die Rückkehr der Ritter",
                            originaltitel: "Sternreich Episode VI: Return of the Knights", jahr: 1983, dauer: 8100, serie: false)

    @Test func veralteteLaufzeitDerDiscFaellt() {
        let alt = Self.jedi(laufzeiten: [18750.7, 8087.4])
        let i = Abgleich.anwenden(Self.kandidat, auf: alt, art: .film, dauer: 8087.371, dauern: [8087.371])
        let l = i.belege.filter { $0.feld == .laufzeit }
        #expect(l.count == 1 && l[0].wert == .zahl(8087.4) && l[0].passt == true, "\(l)")
        // ohne Dauern (eine Fassung ohne Technik) bleibt alles, der alte Beleg nur ohne Vergleich
        let ohne = Abgleich.anwenden(Self.kandidat, auf: alt, art: .film, dauer: 8087.371, dauern: nil)
        #expect(ohne.belege.filter { $0.feld == .laufzeit }.map(\.wert) == [.zahl(18750.7), .zahl(8087.4)])
        #expect(ohne.belege.contains { $0.wert == .zahl(18750.7) && $0.passt == nil })
    }

    @Test func mehrereFassungenBehaltenIhreLaufzeiten() {
        // Wie Arbitrage (tit-295): MKV 6404,886 s und Abbild 6404,875 s (beide 6404,9), dazu 13067 s von frueher
        let alt = Self.jedi(laufzeiten: [13067, 6404.9])
        let i = Abgleich.anwenden(Self.kandidat, auf: alt, art: .film, dauer: 6404.886, dauern: [6404.886, 6404.875])
        #expect(i.belege.filter { $0.feld == .laufzeit }.map(\.wert) == [.zahl(6404.9)])
        // eine Laufzeit als ganze Zahl aus der Datenbank zaehlt wie eine Kommazahl
        var g = Self.jedi(laufzeiten: [])
        g.belege.append(Beleg(feld: .laufzeit, quelle: .disc, wert: .ganz(5400), passt: nil))
        #expect(Abgleich.anwenden(Self.kandidat, auf: g, art: .film, dauer: 5400, dauern: [5400]).belege.contains { $0.feld == .laufzeit })
    }

    @Test func folgenBehaltenIhreLaufzeiten() {
        // Folgen tragen die Laufzeit ihrer Playlist, nicht die der Fassung (Hauptplaylist der Disc)
        var f = Self.jedi(laufzeiten: [2536])
        f.serie = SerienBezug(titel: "Klinik", staffel: 1, folge: 17)
        let k = K(quelle: .wikidata, wikidataId: "Q3003", titel: "Klinik", jahr: 2004, serie: true)
        let i = Abgleich.anwenden(k, auf: f, art: .folge, dauer: 2883.923, dauern: [2883.923])
        #expect(i.belege.contains { $0.feld == .laufzeit && $0.wert == .zahl(2536) })
    }

    @Test func originaltitelNachSprache() throws {
        // Wie Q42051 (tit-222): P1476 in acht Sprachen, Originalsprache Englisch
        func zeile(_ wert: String, _ s: String) -> String {
            #"{"item":{"value":"http://www.wikidata.org/entity/Q2002"},"p":{"value":"originaltitel"},"wert":{"xml:lang":"\#(s)","value":"\#(wert)"},"sprache":{"value":"\#(s)"}}"#
        }
        let sprache = #"{"item":{"value":"http://www.wikidata.org/entity/Q2002"},"p":{"value":"sprache"},"wert":{"value":"eng"}}"#
        let werte = [zeile("스타워즈 에피소드 3", "ko"), zeile("Sternreich Épisode III : La revanche", "fr"),
                     zeile("Sternreich Episode III", "en"), zeile("Sternreich Episode III: Die Rache", "de")]
        let json = #"{"results":{"bindings":["# + (werte + [sprache]).joined(separator: ",") + "]}}"
        #expect(try Abgleich.metadaten(sparql: json)["Q2002"]?.originaltitel == "Sternreich Episode III")
        // ohne Originalsprache und mit mehreren verschiedenen: keiner; ein einziger (auch in mehreren Sprachen): der
        let ohne = #"{"results":{"bindings":["# + werte.joined(separator: ",") + "]}}"
        #expect(try Abgleich.metadaten(sparql: ohne)["Q2002"]?.originaltitel == nil)
        #expect(Abgleich.originaltitel([("Gattaca", "en"), ("Gattaca", "de")], sprache: nil) == "Gattaca")
        #expect(Abgleich.originaltitel([("Gattaca", "en")], sprache: "fre") == "Gattaca")
        #expect(Abgleich.originaltitel([("기생충", "ko"), ("Parasite", "en")], sprache: "kor") == "기생충")
    }

    @Test func abfrageFiltertOriginaltitelNachSprache() {
        // eine Zeile je Wert in der Originalsprache statt je Sprache (LIMIT 1000 bei 50 Suchtreffern)
        let q = Abgleich.sparql(suche: "Sternreich")
        #expect(q.contains("?item wdt:P1476 ?original . ?item wdt:P364 ?ursprache"))
        #expect(q.contains("FILTER(LANGMATCHES(LANG(?original), ?code1) || LANGMATCHES(LANG(?original), ?code2))"))
        #expect(!q.contains("OPTIONAL { ?item wdt:P1476 ?original }"))
        // animierte Kurzfilme (Big Buck Bunny, Sol Levante: Testfilme am Pi) sind Filme
        #expect(q.contains("wd:Q17517379") && q.contains("wd:Q117209498"))
    }

    @Test func alterOriginaltitelWeicht() {
        var alt = Self.jedi(laufzeiten: [])
        alt.wikidataId = "Q2002"
        alt.originaltitel = "스타워즈 에피소드 3"
        var k = Self.kandidat
        k.wikidataId = "Q2002"
        k.originaltitel = "Sternreich Episode III"
        #expect(Abgleich.anwenden(k, auf: alt, art: .film, dauer: nil).originaltitel == "Sternreich Episode III")
        // ohne Wert in der Originalsprache: der alte (aus der ersten Sprache) geht auch
        k.originaltitel = nil
        #expect(Abgleich.anwenden(k, auf: alt, art: .film, dauer: nil).originaltitel == nil)
        // von Hand gesetzt: bleibt
        var hand = alt
        hand.herkunft = .nutzer
        k.originaltitel = "Sternreich Episode III"
        #expect(Abgleich.anwenden(k, auf: hand, art: .film, dauer: nil).originaltitel == "스타워즈 에피소드 3")
        // ein anderes Werk ersetzt einen vorhandenen nicht
        k.wikidataId = "Q9999"
        #expect(Abgleich.anwenden(k, auf: alt, art: .film, dauer: nil).originaltitel == "스타워즈 에피소드 3")
    }

    @Test func bezeichnungOhneArtikel() {
        #expect(Abgleich.gleicheBezeichnung("EMPIRE STRIKES BACK", "The Empire Strikes Back"))
        #expect(Abgleich.gleicheBezeichnung("EMPIRE STRIKES BACK", "Sternreich – The Empire Strikes Back"))
        #expect(Abgleich.gleicheBezeichnung("THE FORCE WAKES", "Sternreich – Force Wakes"))
        #expect(Abgleich.gleicheBezeichnung("UNENDLICHE GESCHICHTE", "Die unendliche Geschichte"))
        // zu kurz, anderes Werk, Artikel nicht am Anfang
        #expect(!Abgleich.gleicheBezeichnung("THING", "The Thing"))
        #expect(!Abgleich.gleicheBezeichnung("EMPIRE STRIKES", "The Empire Strikes Back"))
        #expect(!Abgleich.gleicheBezeichnung("RETURN OF KNIGHTS", "Return of the Knights"))
        // beim Vergleich von Titeln untereinander zaehlt der Artikel weiter
        #expect(!Abgleich.gleichesWerk("Empire Strikes Back", "The Empire Strikes Back"))
    }

    @Test func discBezeichnungOhneArtikelIstBeleg() throws {
        let b = try Zuordnung.Bestand.lesen(text: "kurzname;titel;format\nempire;Sternreich – The Empire Strikes Back (1980);Blu-ray\n")
        let disc = Technikleser.Dischinweis(bezeichnung: "EMPIRE_STRIKES_BACK", metaTitel: [:], stuecke: [], haupt: nil)
        let v = Zuordnung.vorschlag(.init(name: "empire.img", bestand: b, disc: disc))
        #expect(v.identitaet.belege.contains { $0.feld == .discTitel && $0.wert == .text("EMPIRE_STRIKES_BACK") && $0.passt == true })
    }
}
