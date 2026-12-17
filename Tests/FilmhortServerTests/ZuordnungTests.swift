import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let heim = FileManager.default.homeDirectoryForCurrentUser.path

@Suite("Zuordnung: Vorschlaege ohne Netz", .timeLimit(.minutes(3)))
struct ZuordnungTests {
    typealias Z = Zuordnung

    @Test func namensmuster() {
        let a = Z.muster("Akte X S01E01-E04")
        #expect(a.titel == "Akte X" && a.staffel == 1 && a.folgen == 1...4 && a.folgenText == "S01E01-E04" && !a.kurzname)
        let k = Z.muster("akte-x-s01e01-e04")
        #expect(k.titel == "Akte X" && k.staffel == 1 && k.folgen == 1...4 && k.kurzname)
        let g = Z.muster("game-of-thrones-s03e01-e02")
        #expect(g.titel == "Game Of Thrones" && g.staffel == 3 && g.folgen == 1...2)
        #expect(Z.muster("Dune (2021)") == .init(titel: "Dune", jahr: 2021))
        #expect(Z.muster("Blade Runner 2049 (2017)").titel == "Blade Runner 2049")
        #expect(Z.muster("the-game").titel == "The Game" && Z.muster("the-game").kurzname)
        #expect(Z.muster("Mad.Max.Fury.Road").titel == "Mad Max Fury Road")
        #expect(Z.muster("Breaking Bad S02E05").folgen == 5...5 && Z.muster("Lost 1x03").staffel == 1)
        #expect(Z.muster("Serie S01E01 - E03").folgen == 1...3)
        #expect(Z.muster("game-of-thrones-s03").staffel == 3 && Z.muster("game-of-thrones-s03").folgen == nil)
        #expect(Z.muster("S01E01").titel == "S01E01" && Z.muster("1917").titel == "1917")
        let lotr = Z.muster("The Lord of the Rings – The Two Towers (2002) - disc1")
        #expect(lotr.titel == "The Lord of the Rings – The Two Towers" && lotr.jahr == 2002)
        // Zusatz hinter dem Klammerjahr, mit und ohne Bindestrich (Server-Sitzung 57); ein Folgenwort bleibt eine Folge
        #expect(Z.muster("Sol Levante (2020) SDR") == .init(titel: "Sol Levante", jahr: 2020))
        #expect(Z.muster("Sol Levante (2020) - HDR10") == .init(titel: "Sol Levante", jahr: 2020))
        #expect(Z.muster("Blade Runner (1982) Final Cut") == .init(titel: "Blade Runner", jahr: 1982))
        let show = Z.muster("Show (2004) S01E01")
        #expect(show.titel == "Show (2004)" && show.jahr == nil && show.staffel == 1 && show.folgen == 1...1)
        #expect(Z.muster("Show (2004) S02").staffel == 2 && Z.muster("Show (2004) Uncut S01E03").folgen == 3...3)
        #expect(Z.muster("Film (2001) (2002)") == .init(titel: "Film (2001)", jahr: 2002))
        #expect(Z.muster("(2012) Extended").titel == "(2012) Extended")
        #expect(Z.vorschlag(.init(name: "Sol Levante (2020) SDR.mkv")).identitaet.jahr == 2020)
        let plex = Z.muster("The Divide (2011) {tmdb-38541}")
        #expect(plex.titel == "The Divide" && plex.jahr == 2011 && plex.tmdbId == 38541)
        #expect(Z.muster("Heat [imdbid-tt0113277] (1995)").imdbId == "tt0113277" && Z.muster("Heat [imdbid-tt0113277] (1995)").jahr == 1995)
        let v = Z.vorschlag(.init(name: "The Divide (2011) {tmdb-38541}.mkv"))
        #expect(v.identitaet.tmdbId == 38541 && v.identitaet.titel == "The Divide" && Abgleich.anfrage(v.identitaet, art: v.art, dauer: nil).tmdbId == 38541)
        #expect(Z.stamm("Mr. Nobody") == "Mr. Nobody" && Z.stamm("Dune (2021).mkv") == "Dune (2021)")
        #expect(Z.aehnlich("Mad Max: Fury Road", "Mad Max Fury Road") && Z.aehnlich("Akte X", "Akte X S01E01-E04"))
        #expect(Z.aehnlich("Die fabelhafte Welt der Amélie", "die-fabelhafte-welt-der-amelie".replacing("-", with: " ")))
        #expect(!Z.aehnlich("Dune", "Dunkirk") && Z.aehnlich("Spider-Man", "Spiderman"))
    }

    static let csv = """
        \u{FEFF}kurzname;titel;format;gesichert_am;abbild_gb;abbild_sektoren;ziel_medium;sha256;gebrannt_am
        dune;Dune (2021);Blu-ray;2026-10-01;48,2;1;M-Disc;ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789;
        the-game;The Game (1997);DVD;;;;;;
        akte-x-s01e01-e04;Akte X S01E01-E04;DVD;;;;;;
        zitat;"Rot; Weiss ""und"" Blau (2001)";DVD
        ;ohne Kurzname;DVD
        """

    @Test func bestandsliste() throws {
        let b = try Z.Bestand.lesen(text: Self.csv)
        #expect(b.eintraege.count == 4)
        #expect(b.eintraege[3].titel == "Rot; Weiss \"und\" Blau (2001)")
        #expect(b.eintrag(stamm: "dune", ordner: "archiv")?.ueber == "kurzname")
        #expect(b.eintrag(stamm: "abbild", ordner: "the-game")?.0.titel == "The Game (1997)")
        #expect(b.eintrag(stamm: "Akte X S01E01-E04", ordner: nil)?.ueber == "titel")
        #expect(b.eintrag(stamm: "Unbekannt", ordner: nil) == nil)
        #expect(throws: ZuordnungsFehler.self) { try Z.Bestand.lesen(text: "name;titel\na;b") }
    }

    @Test func vorschlagAusBestandUndPruefsumme() throws {
        let b = try Z.Bestand.lesen(text: Self.csv)
        let v = Z.vorschlag(.init(name: "dune.img", ordner: "dune", bestand: b, dauer: 9356,
                                  pruefsumme: "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"))
        let i = v.identitaet
        #expect(v.art == .film && i.titel == "Dune" && i.jahr == 2021 && i.herkunft == .bestand && i.status == .vorschlag)
        #expect(i.belege.contains { $0.feld == .titel && $0.quelle == .bestand && $0.passt == true })
        #expect(i.belege.contains { $0.feld == .discId && $0.passt == true })
        #expect(i.belege.contains { $0.feld == .laufzeit && $0.wert == .zahl(9356) })
        #expect(v.vertrauen == 0.95)   // ohne Bestaetigung hoechstens 0,95
        // falsche Pruefsumme senkt das Vertrauen, der Vorschlag bleibt
        let f = Z.vorschlag(.init(name: "dune.img", ordner: "dune", bestand: b, pruefsumme: String(repeating: "0", count: 64)))
        #expect(f.vertrauen < v.vertrauen && f.identitaet.belege.contains { $0.feld == .discId && $0.passt == false })
    }

    @Test func nurDateiname() {
        let v = Z.vorschlag(.init(name: "Mad Max Fury Road (2015).mkv", dauer: 7223.384))
        #expect(v.identitaet.titel == "Mad Max Fury Road" && v.identitaet.jahr == 2015)
        // Der Dateiname allein ist kein Vorschlag (Vertrauen 0,35)
        #expect(v.identitaet.status == .offen && v.vertrauen == 0.35 && v.identitaet.herkunft == .dateiname)
        // bisherige Identitaet aus dem Dateinamen: gleiche Belege bis auf die Laufzeit
        #expect(v.identitaet.belege.filter { $0.feld != .laufzeit } == Katalog.identitaet(ausDateiname: "Mad Max Fury Road (2015).mkv").belege)
    }

    static func serienDisc() -> Technikleser.Dischinweis {
        // DVD: Menue-Schnipsel, vier Folgen, ein "alle abspielen" laeuft ueber 90 min und faellt weg
        .init(bezeichnung: "AKTE_X_S1_D1", stuecke: [
            .init(name: "titel-1", dauer: 30), .init(name: "titel-2", dauer: 2776.9), .init(name: "titel-3", dauer: 2710.2),
            .init(name: "titel-4", dauer: 2742), .init(name: "titel-5", dauer: 2690.5), .init(name: "titel-6", dauer: 10919.6),
            .init(name: "titel-7", dauer: 2776.9),   // Kopie von titel-2 (ohne Inhaltsangabe: gleiche Laufzeit)
        ], haupt: "titel-6")
    }

    @Test func serieInFolgen() throws {
        let b = try Z.Bestand.lesen(text: Self.csv)
        let v = Z.vorschlag(.init(name: "Akte X S01E01-E04.iso", bestand: b, disc: Self.serienDisc()))
        #expect(v.art == .folge && v.folgen.map(\.playlist) == ["titel-2", "titel-3", "titel-4", "titel-5"] && v.folgen.map(\.folge) == [1, 2, 3, 4])
        let f3 = Z.folgenIdentitaet(v, v.folgen[2], index: 2)
        #expect(f3.titel == "Akte X S01E03" && f3.serie == SerienBezug(titel: "Akte X", staffel: 1, folge: 3) && f3.status == .vorschlag)
        #expect(f3.belege.contains { $0.feld == .folge && $0.quelle == .disc && $0.wert == .text("Stueck 3, titel-4") })
        #expect(f3.belege.contains { $0.feld == .laufzeit && $0.wert == .zahl(2742) })
        // Label "AKTE_X_S1_D1" ist kein Gegenbeleg
        #expect(!f3.belege.contains { $0.passt == false })

        // Zahl passt nicht (drei Stuecke fuer vier Folgen): ein Titel mit Notiz
        var d = Self.serienDisc()
        d.stuecke.removeAll { $0.name == "titel-5" }
        let e = Z.vorschlag(.init(name: "akte-x-s01e01-e04.img", disc: d))
        #expect(e.folgen.isEmpty && e.art == .folge && e.identitaet.titel == "Akte X S01E01-E04" && e.identitaet.serie?.folge == 1)
        // Dr. House S01E05-E08: zwei Folgen gleich lang (0:42:06), aber verschiedener Inhalt
        let house = Technikleser.Dischinweis(bezeichnung: "DR_HOUSE_S01E05_E08", stuecke: [
            .init(name: "titel-1", dauer: 10100, inhalt: "1:8058658816"), .init(name: "titel-2", dauer: 2531, inhalt: "1:2028244992"),
            .init(name: "titel-3", dauer: 2517, inhalt: "1:2016014336"), .init(name: "titel-4", dauer: 2526, inhalt: "1:2007027712"),
            .init(name: "titel-5", dauer: 2526, inhalt: "1:2007371776")], haupt: "titel-1")
        let h = Z.vorschlag(.init(name: "Dr. House S01E05-E08.iso", disc: house))
        #expect(h.folgen.map(\.playlist) == ["titel-2", "titel-3", "titel-4", "titel-5"] && h.folgen.map(\.folge) == [5, 6, 7, 8])
        #expect(Z.vorschlag(.init(name: "Game of Thrones S01E02.mkv")).identitaet.titel == "Game of Thrones S01E02")
        #expect(e.identitaet.belege.contains { $0.feld == .notiz })
    }

    @Test func discTitelStattKurzname() {
        let d = Technikleser.Dischinweis(bezeichnung: "BDROM", metaTitel: ["eng": "The Loved Ones"], stuecke: [], haupt: nil)
        let v = Z.vorschlag(.init(name: "the-loved-ones.img", disc: d))
        #expect(v.identitaet.titel == "The Loved Ones" && v.identitaet.herkunft == .disc && v.identitaet.status == .vorschlag)
        #expect(!v.identitaet.belege.contains { $0.wert == .text("BDROM") })
        // gegen einen echten Dateinamen ist der Disc-Titel nur ein Vergleich
        let w = Z.vorschlag(.init(name: "Dune (2021).img", disc: .init(bezeichnung: "DUNE", metaTitel: ["ger": "Dune"])))
        #expect(w.identitaet.herkunft == .dateiname && w.identitaet.belege.filter { $0.feld == .discTitel }.allSatisfy { $0.passt == true })
        #expect(Technikleser.metaName("<di:discinfo><di:title><di:name>Fast &amp; Furious</di:name></di:title>") == "Fast & Furious")
    }

    @Test func vertrauen() {
        var i = Identitaet(titel: "X", status: .offen, belege: [Beleg(feld: .titel, quelle: .dateiname, wert: .text("X"), passt: nil)])
        #expect(Z.vertrauen(i) == 0.3)
        i.belege.append(Beleg(feld: .titel, quelle: .wikidata, wert: .text("X"), vergleichQuelle: .dateiname, vergleichWert: .text("X"), passt: true))
        i.jahr = 2000
        #expect(Z.vertrauen(i) == 0.75)
        i.belege.append(Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(100), vergleichQuelle: .wikidata, vergleichWert: .zahl(6000), passt: false))
        #expect(Z.vertrauen(i) == 0.5)
        i.status = .bestaetigt
        #expect(Z.vertrauen(i) == 1)
    }

    /// Echtes Abbild: Label und Stuecke; bdmt, wenn die Disc welche hat.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: heim + "/Testdaten/the-loved-ones.img")))
    func echtesAbbild() async throws {
        let p = heim + "/Testdaten/the-loved-ones.img"
        let groesse = try FileManager.default.attributesOfItem(atPath: p)[.size] as! UInt64
        let d = try #require(try await Technikleser.lies(pfad: p, groesse: groesse).disc)
        #expect(!d.stuecke.isEmpty && d.haupt == "00002.mpls")
        print("the-loved-ones Disc:", d.bezeichnung, d.metaTitel, d.stuecke.count)
        let v = Z.vorschlag(.init(name: "the-loved-ones.img", ordner: "the-loved-ones", disc: d))
        print("Vorschlag:", v.identitaet.titel, v.identitaet.status.rawValue, v.vertrauen)
        #expect(v.identitaet.titel.lowercased() == "the loved ones")
    }

    /// Einlesen mit Bestandsliste und Nachziehen alter Titel (ohne echte Medien: Technik leer).
    @Test func katalogMitBestand() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/archiv"
            try schreibe(q + "/the-game/the-game.img", [1, 2, 3])
            try schreibe(q + "/Unbekannt (1999).mkv", [4])
            let k = try Katalog(pfad: v + "/k.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [q]))
            var t = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            #expect(t.map(\.titel).sorted() == ["The Game", "Unbekannt"] && t.allSatisfy { $0.status == .offen })
            // Bestandsliste kommt spaeter dazu: einmal nachziehen, beim zweiten Mal nichts mehr
            k.bestand = try Z.Bestand.lesen(text: Self.csv)
            #expect(try await k.zuordnungNachziehen() == 1)
            #expect(try await k.zuordnungNachziehen() == 0)
            t = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            let g = try #require(t.first { $0.titel == "The Game" })
            #expect(g.jahr == 1997 && g.status == .vorschlag)
            // eine neue Datei bekommt den Vorschlag gleich beim Einlesen
            try schreibe(q + "/dune/dune.img", [5])
            try await k.einlesen(Katalog.quellen(aus: [q]))
            t = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            #expect(t.contains { $0.titel == "Dune" && $0.jahr == 2021 && $0.status == .vorschlag })
        }
    }

    /// Blu-ray-Serien vom Pi (09.11.2026, docs/offen.md 35): Boni und zweite Playlists neben den Folgen.
    @Test func folgenNebenBoni() {
        typealias St = Technikleser.Dischinweis.Stueck
        func st(_ name: String, _ teile: [(String, Int)]) -> St {
            St(name: name, dauer: Double(teile.reduce(0) { $0 + $1.1 }),
               inhalt: teile.map { "\($0.0)@0-\($0.1 * 45_000)" }.joined(separator: ","))
        }
        func namen(_ s: [St], _ n: Int) -> [String]? {
            Zuordnung.folgenZuordnen(.init(bezeichnung: "X", stuecke: s), anzahl: n)?.map(\.name)
        }
        // GoT S01E01-E02: Bonus-Sammlung aus vielen kurzen Clips
        #expect(namen([st("00285.mpls", Array(repeating: ("01054", 100), count: 18)), st("00800.mpls", [("01018", 3697)]),
                       st("00801.mpls", [("00002", 3317)])], 2) == ["00800.mpls", "00801.mpls"])
        // GoT S06E01-E03: 01800 spielt denselben Clip wie 00800
        #expect(namen([st("00800.mpls", [("00045", 3002)]), st("00801.mpls", [("00074", 3222)]), st("00802.mpls", [("01078", 3132)]),
                       st("01800.mpls", [("00045", 3004)])], 3) == ["00800.mpls", "00801.mpls", "00802.mpls"])
        // AHS S03E09-E13: Bonus von 16 Minuten
        #expect(namen([st("00452.mpls", [("00617", 976)])] + (0..<5).map { st("0080\($0).mpls", [("0060\($0)", 2600 + $0 * 60)]) }, 5)
                == (0..<5).map { "0080\($0).mpls" })
        // GoT S05E09-E10: Making-ofs als Einzelclips, auch fortlaufend; der laengere Block gewinnt
        #expect(namen([st("00270.mpls", [("00077", 1562)]), st("00272.mpls", [("00079", 1774)]), st("00315.mpls", [("00155", 1228)]),
                       st("00380.mpls", [("00153", 1094)]), st("00381.mpls", [("00154", 1320)]), st("00808.mpls", [("00045", 3143)]),
                       st("00809.mpls", [("00074", 3615)])], 2) == ["00808.mpls", "00809.mpls"])
        // ohne Block und Mehrdeutigkeit: nichts
        #expect(namen([st("00100.mpls", [("1", 3000)]), st("00300.mpls", [("2", 3000)]), st("00500.mpls", [("3", 3000)])], 2) == nil)
    }
}
