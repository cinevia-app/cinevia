import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Server-Sitzung 65 (Owner 16.11.2026): Teile einer Fassung zusammen gegen die Laufzeit, Fassungswort im Namen bis 25 %.
/// Die Zahlen sind die der sechs Herr-der-Ringe-Discs am Pi (Lauf 59: je zwei PAL-DVDs der Extended Edition, einzeln
/// `vorschlag_unpassend`) und von Deadpool 2 Super Duper Cut (tit-40, 12,6 % laenger als die Kinofassung).
@Suite("Abgleich: Teil-Discs als Summe und Fassungswort", .timeLimit(.minutes(2)))
struct AbgleichTeileTests {
    typealias T = AbgleichLaufzeitTests

    struct Teil: CustomStringConvertible {
        var pi: String
        var ist: Double
        var andere: Double
        var minuten: [Double]
        var soll: Double
        var description: String { pi }
    }

    /// Je Disc: eigene Laufzeit, die des anderen Teils, P2047 bei Wikidata, erwartete Vergleichslaufzeit (Extended). Bei
    /// Return of the King ist nur die Kinolaufzeit (201 min, Vergleich am Pi) belegt; 263 min ist die Extended Edition.
    static let lotr: [Teil] = [
        Teil(pi: "tit-244 Fellowship disc1", ist: 6078.8, andere: 7049.8, minuten: [178, 208, 228], soll: 13680),
        Teil(pi: "tit-245 Fellowship disc2", ist: 7049.8, andere: 6078.8, minuten: [178, 208, 228], soll: 13680),
        Teil(pi: "tit-249 Two Towers disc1", ist: 6131.2, andere: 7413.7, minuten: [235, 179, 223], soll: 14100),
        Teil(pi: "tit-250 Two Towers disc2", ist: 7413.7, andere: 6131.2, minuten: [235, 179, 223], soll: 14100),
        Teil(pi: "tit-246 Return of the King disc1", ist: 7341.9, andere: 7801.6, minuten: [201, 263], soll: 15780),
        Teil(pi: "tit-247 Return of the King disc2", ist: 7801.6, andere: 7341.9, minuten: [201, 263], soll: 15780),
    ]

    @Test(arguments: lotr) func teilDiscPasstAlsSumme(_ f: Teil) throws {
        let summe = ((f.ist + f.andere) * 10).rounded() / 10
        let teile = Abgleich.Teile(anzahl: 2, summe: summe)
        let i = Abgleich.anwenden(T.kandidat(f.minuten), auf: T.identitaet(.bestandTitelJahr, ist: f.ist), art: .film, dauer: f.ist, pal: true,
                                  dauern: [f.ist], teile: teile)
        let l = try #require(i.belege.first { $0.feld == .laufzeit })
        #expect(l.passt == true && l.vergleichWert == .zahl(f.soll) && l.wert == .zahl(f.ist))
        #expect(l.hinweisCode == "laufzeit_teile" && l.hinweisWerte == ["teile": .ganz(2), "minuten": .ganz(Int((summe / 60).rounded()))])
        #expect(i.laufzeitSoll == f.soll)
        #expect(MCPWerkzeuge.unpassend(i).isEmpty)
        // ohne Teile wie bisher unpassend; zweimal angewendet gleich
        let ohne = Abgleich.anwenden(T.kandidat(f.minuten), auf: T.identitaet(.bestandTitelJahr, ist: f.ist), art: .film, dauer: f.ist, pal: true, dauern: [f.ist])
        #expect(ohne.belege.contains { $0.feld == .laufzeit && $0.passt == false })
        #expect(Abgleich.anwenden(T.kandidat(f.minuten), auf: i, art: .film, dauer: f.ist, pal: true, dauern: [f.ist], teile: teile) == i)
        // Punkte und Gruende sehen die Summe
        let a = Abgleich.Anfrage(titel: "Klingenlaeufer", jahr: 1982, serie: false, dauer: f.ist, pal: true, teile: teile)
        #expect(Abgleich.gruende(T.kandidat(f.minuten), a).map(\.code).contains("kandidat_laufzeit_passt"))
    }

    @Test func summeZuKurzOderOhneZweitenTeil() {
        // Nur ein Teil (die zweite Disc fehlt): keine Summe, unpassend
        let k = T.kandidat([228])
        let eins = Abgleich.anwenden(k, auf: T.identitaet(.bestandTitelJahr, ist: 6078.8), art: .film, dauer: 6078.8, pal: true, dauern: [6078.8],
                                     teile: .init(anzahl: 1, summe: 6078.8))
        #expect(eins.belege.contains { $0.feld == .laufzeit && $0.passt == false })
        // Teile, deren Summe weit daneben liegt (zwei Folgen statt zwei Haelften): unpassend
        let weit = Abgleich.anwenden(k, auf: T.identitaet(.bestandTitelJahr, ist: 3000), art: .film, dauer: 3000, dauern: [3000],
                                     teile: .init(anzahl: 2, summe: 6000))
        #expect(weit.belege.contains { $0.feld == .laufzeit && $0.passt == false && $0.hinweisCode == nil })
    }

    @Test func teilAngabe() {
        let ja: [(String, String, String)] = [
            ("The Lord of the Rings – The Fellowship of the Ring (2001) - disc1.iso", "the lord of the rings the fellowship of the ring 2001", "1"),
            ("The Lord of the Rings – The Two Towers (2002) - disc2.iso", "the lord of the rings the two towers 2002", "2"),
            ("Cleopatra (1963) Teil 2.mkv", "cleopatra 1963", "2"),
            ("Das Boot (1981) - Part A.mkv", "das boot 1981", "a"),
            ("Heat (1995) CD-2.avi", "heat 1995", "2"),
            ("Heat (1995) dvd 1.iso", "heat 1995", "1"),
        ]
        for (name, stamm, teil) in ja {
            let a = Abgleich.teilAngabe(name)
            #expect(a?.stamm == stamm && a?.teil == teil, "\(name): \(String(describing: a))")
        }
        for name in ["Rocky 2.mkv", "Blade Runner 2049 (2017).mkv", "Ocean's 11 (2001).mkv", "Teil 2.mkv", "Disc1.iso",
                     "Harry Potter und die Heiligtuemer des Todes Teil 2 (2011).mkv", "Apollo 13 (1995).mkv", "Kill Bill Vol. 2 (2004).mkv",
                     "Film - disc10.iso", "Film - disce.iso"] {
            #expect(Abgleich.teilAngabe(name) == nil, "\(name)")
        }
    }

    @Test func gruppenNurMitZweiTeilen() {
        let i = Identitaet(titel: "The Lord of the Rings – The Fellowship of the Ring", jahr: 2001, status: .vorschlag)
        let anders = Identitaet(titel: "Fellowship", jahr: 2001, status: .vorschlag)
        let g = Katalog.teilGruppen([
            (244, "The Lord of the Rings – The Fellowship of the Ring (2001) - disc1.iso", 6078.8, i),
            (245, "The Lord of the Rings – The Fellowship of the Ring (2001) - disc2.iso", 7049.8, i),
            // derselbe Teil noch einmal als MKV: zaehlt nicht doppelt, bekommt aber die Summe
            (300, "The Lord of the Rings – The Fellowship of the Ring (2001) - disc1.mkv", 6078.9, i),
            // anderer Titel mit demselben Dateistamm: eigene Gruppe, allein
            (301, "The Lord of the Rings – The Fellowship of the Ring (2001) - disc3.iso", 100, anders),
            // nur ein Teil
            (246, "The Lord of the Rings – The Return of the King (2003) - disc1.iso", 7341.9, Identitaet(titel: "The Return of the King", jahr: 2003, status: .vorschlag)),
        ])
        let t = Abgleich.Teile(anzahl: 2, summe: 13128.6)
        #expect(g[244] == t && g[245] == t && g[300] == t)
        #expect(g[301] == nil && g[246] == nil)
    }

    @Test func standNenntDieTeile() {
        var a = Abgleich.Anfrage(titel: "X", jahr: 2001, serie: false, dauer: 6078.8)
        let ohne = Katalog.abgleichStand(a, tmdb: false)
        a.teile = .init(anzahl: 2, summe: 13128.6)
        #expect(ohne.hasPrefix("14|") && !ohne.contains("teile"))
        #expect(Katalog.abgleichStand(a, tmdb: false).hasSuffix("|teile2:13129"))
    }

    // MARK: Fassungswort

    @Test func superDuperCutMitWort() throws {
        // tit-40 am Pi: Bestand mit Titel und Jahr, 8039,6 s gegen 119 min (12,6 %)
        let titel = "Deadpool 2 Super Duper Cut"
        let i = Abgleich.anwenden(T.kandidat([119], titel: titel, jahr: 2018), auf: T.identitaet(.bestandTitelJahr, ist: 8039.6, titel: titel, jahr: 2018),
                                  art: .film, dauer: 8039.6, dauern: [8039.6])
        let l = try #require(i.belege.first { $0.feld == .laufzeit })
        #expect(l.passt == nil && l.hinweisCode == "laufzeit_andere_fassung")
        #expect(l.hinweisWerte == ["minuten": .ganz(15), "prozent": .ganz(13), "fassung": .text("super duper cut")])
        #expect(MCPWerkzeuge.unpassend(i).isEmpty)
    }

    @Test func fassungswortGrenzen() {
        let belege = T.identitaet(.pruefsumme).belege + [Beleg(feld: .titel, quelle: .wikidata, wert: .text("Klingenlaeufer"), passt: true)]
        let k = T.kandidat([100])
        // ohne Wort wie bisher bis 8 %, mit Wort bis 25 %; bis 8 % ohne `fassung`
        #expect(Abgleich.andereFassung(ist: 6481, soll: 6000, belege: belege, kandidat: k) == nil)
        #expect(Abgleich.andereFassung(ist: 6481, soll: 6000, belege: belege, kandidat: k, fassungswort: "extended")?.werte["fassung"] == .text("extended"))
        #expect(Abgleich.andereFassung(ist: 7500, soll: 6000, belege: belege, kandidat: k, fassungswort: "extended") != nil)
        #expect(Abgleich.andereFassung(ist: 7501, soll: 6000, belege: belege, kandidat: k, fassungswort: "extended") == nil)
        #expect(Abgleich.andereFassung(ist: 6400, soll: 6000, belege: belege, kandidat: k, fassungswort: "extended")?.werte["fassung"] == nil)
        // das Wort ersetzt den zweiten Beleg nicht
        let ohneZweiten = T.identitaet(.keiner, titel: "Klingenlaeufer Extended").belege + [Beleg(feld: .titel, quelle: .wikidata, wert: .text("Klingenlaeufer"), passt: true)]
        #expect(Abgleich.andereFassung(ist: 7000, soll: 6000, belege: ohneZweiten, kandidat: k, fassungswort: "extended") == nil)
    }

    @Test func fassungswoerter() {
        #expect(Abgleich.fassungswort(["Deadpool 2 Super Duper Cut"]) == "super duper cut")
        #expect(Abgleich.fassungswort(["Blade Runner (1982) - Director's Cut"]) == "director s cut")
        #expect(Abgleich.fassungswort(["Das Boot (1981) Langfassung"]) == "langfassung")
        #expect(Abgleich.fassungswort(["Kingdom of Heaven", "Kingdom of Heaven (2005) Extended Edition"]) == "extended")
        #expect(Abgleich.fassungswort(["Apocalypse Now Redux"]) == "redux")
        // kein Wort, auch nicht als Teil eines anderen
        #expect(Abgleich.fassungswort(["Final Fantasy", "The Extendables", "Uncutting"]) == nil)
        #expect(Abgleich.fassungswort(["Dune (1984)"]) == nil)
    }
}
