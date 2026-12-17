import Testing
@testable import FilmhortProtokoll

/// Tolerante und geordnete Suche (Server-Sitzung 30): Faltung, Artikel, Stufen, Jahr, Folgen, Tippfehler.
@Suite("Titelsuche", .timeLimit(.minutes(1)))
struct TitelsucheTests {
    typealias T = Titelsuche

    static func treffer(_ anfrage: String, _ f: T.Suchform) -> T.Treffer? { T.treffer(T.Anfrage(anfrage), f) }
    static func grund(_ anfrage: String, _ f: T.Suchform) -> TrefferGrund? { treffer(anfrage, f)?.grund }

    @Test func faltung() {
        #expect(T.woerter("Amélie (2001)").map(\.text) == ["amelie", "2001"])
        // ä = ae = a, ß = ss
        #expect(T.woerter("Müller").map(\.text) == T.woerter("Mueller").map(\.text))
        #expect(T.woerter("Muller").map(\.text) == T.woerter("Mueller").map(\.text))
        #expect(T.woerter("Straße").map(\.text) == ["strasse"])
        #expect(T.woerter("Ça n'est pas").map(\.text) == ["ca", "n", "est", "pas"])
        // zerlegte Form (NFD): e + U+0301
        #expect(T.woerter("Ame\u{301}lie").map(\.text) == ["amelie"])
        #expect(T.sortierschluessel("The Divide") == "divide")
    }

    @Test func nahe() {
        func n(_ a: String, _ b: String) -> Bool { T.nahe(Array(a.utf8)[...], Array(b.utf8)[...]) }
        #expect(n("runer", "runner") && n("bladr", "blade") && n("ab", "ba") && n("matirx", "matrix") && n("abc", "abc"))
        #expect(!n("abc", "xyz") && !n("abc", "bca") && !n("runr", "runner"))
    }

    @Test func stufen() throws {
        let matrix = T.Suchform(titel: "The Matrix", originaltitel: "The Matrix", jahr: 1999,
                                besetzung: ["Keanu Reeves", "Carrie-Anne Moss"], regie: ["Lana Wachowski"],
                                inhalt: ["Ein Hacker erfährt, dass die Welt eine Simulation ist."])
        #expect(Self.grund("matrix", matrix) == .titel)                  // Artikel zaehlt nicht
        #expect(Self.grund("The Matrix!", matrix) == .titel)              // Satzzeichen auch nicht
        #expect(Self.grund("MATR", matrix) == .titelAnfang)
        #expect(Self.grund("atri", matrix) == .titelTeilwort)
        #expect(Self.grund("reeves", matrix) == .besetzung)
        #expect(Self.grund("wachowski", matrix) == .regie)
        #expect(Self.grund("matirx", matrix) == .tippfehler)
        #expect(Self.grund("simulation", matrix) == .inhalt)
        #expect(Self.grund("matrix reeves", matrix) == .besetzung)        // gemischt: der schwaechste Ort
        #expect(Self.grund("mat", matrix) == .titelAnfang)
        #expect(Self.treffer("xyz", matrix) == nil && Self.treffer("matrix xyz", matrix) == nil)
        #expect(Self.grund("reevs", matrix) == .besetzung)                 // Name mit Tippfehler
        #expect(Self.treffer("mtx", matrix) == nil)                         // drei Zeichen: kein Tippfehler

        // Reihenfolge der Raenge
        let r = ["matrix", "matr", "atri", "reeves", "wachowski", "matirx", "simulation"].map { Self.treffer($0, matrix)!.rang }
        #expect(r == r.sorted() && Set(r).count == r.count, "\(r)")
        // Relevanz faellt mit dem Rang
        let rel = ["matrix", "matr", "atri", "reeves", "matirx", "simulation"].map { Self.treffer($0, matrix)!.relevanz }
        #expect(rel == rel.sorted(by: >) && rel.first == 1 && rel.allSatisfy { $0 > 0 }, "\(rel)")
    }

    @Test func woerterInBeliebigerReihenfolge() {
        let herr = T.Suchform(titel: "Der Herr der Ringe: Die Gefährten", originaltitel: "The Lord of the Rings: The Fellowship of the Ring")
        #expect(Self.grund("Herr der Ringe", herr) == .titelAnfang)
        #expect(Self.grund("gefaehrten herr", herr) == .titelWoerter)
        #expect(Self.grund("gefahrten", herr) == .titelWoerter)            // ä = a
        #expect(Self.grund("fellowship", herr) == .originaltitel)
        #expect(Self.grund("lord of the rings", herr) == .originaltitel)   // Anfang des Originaltitels
        // kuerzere Titel vor laengeren bei gleichem Grund
        let kurz = T.Suchform(titel: "Ringe")
        #expect(Self.treffer("ringe", kurz)!.rang == 0)
        let a = Self.treffer("herr", herr)!, b = Self.treffer("herr", T.Suchform(titel: "Herr Lehmann"))!
        #expect(T.Treffer.vor(b, a) == true)
    }

    @Test func jahrAlsFilter() {
        let alt = T.Suchform(titel: "The Running Man", jahr: 1987), neu = T.Suchform(titel: "The Running Man", jahr: 2025)
        #expect(Self.grund("Running Man 1987", alt) == .titel)
        #expect(Self.treffer("Running Man 1987", neu) == nil)
        #expect(Self.treffer("running man 1987", T.Suchform(titel: "The Running Man")) == nil)   // ohne Jahr: nicht bestaetigt
        // Jahr im Titel bleibt ein Wort
        let blade = T.Suchform(titel: "Blade Runner 2049", jahr: 2017)
        #expect(Self.grund("blade runner 2049", blade) == .titel)
        #expect(Self.grund("2049", blade) == .titelAnfang || Self.grund("2049", blade) == .titelWoerter)
        #expect(Self.grund("runner 2017", blade) == .titelWoerter)
        #expect(Self.grund("1987", alt) == .jahr)
    }

    @Test func folgen() {
        let pilot = T.Suchform(titel: "Breaking Bad", serie: "Breaking Bad", folgentitel: "Pilot", staffel: 1, folge: 1, jahr: 2008)
        let zwei = T.Suchform(titel: "Breaking Bad", serie: "Breaking Bad", folgentitel: "Cat's in the Bag...", staffel: 1, folge: 2)
        #expect(Self.grund("breaking bad", pilot) == .titel)
        #expect(Self.grund("breaking bad pilot", pilot) == .serie)
        #expect(Self.grund("pilot", pilot) == .serie)
        #expect(Self.grund("breaking bad s01e02", zwei) == .titel)
        #expect(Self.treffer("breaking bad s01e02", pilot) == nil)
        #expect(Self.grund("breaking s1", zwei) == .titelAnfang)
        // Folgentitel ist der Titel, Serie getrennt
        let folge = T.Suchform(titel: "Ozymandias", serie: "Breaking Bad", staffel: 5, folge: 14)
        #expect(Self.grund("breaking bad", folge) == .serie)
        #expect(Self.grund("breaking ozymandias", folge) == .serie)
    }

    /// Zusammengeschrieben und mit Zahlen (Liste 32/33): "bladerunner", "bladerunner2049", "spider man".
    @Test func ohneLeerzeichen() {
        let alt = T.Suchform(titel: "Blade Runner", jahr: 1982), neu = T.Suchform(titel: "Blade Runner 2049", jahr: 2017)
        let cut = T.Suchform(titel: "Blade Runner: The Final Cut", jahr: 2007)
        #expect(Self.grund("bladerunner", alt) == .titel)
        #expect(Self.grund("BladeRunner!", alt) == .titel)
        #expect(Self.grund("bladerunner", neu) == .titelAnfang)
        #expect(Self.grund("bladerunner", cut) == .titelAnfang)
        #expect(T.Treffer.vor(Self.treffer("bladerunner", alt)!, Self.treffer("bladerunner", neu)!) == true)
        #expect(Self.grund("bladerunner2049", neu) == .titel)
        #expect(Self.grund("bladerunner 2049", neu) == .titel)
        #expect(Self.grund("blade runner2049", neu) == .titel)
        #expect(Self.treffer("bladerunner2049", alt) == nil)
        #expect(Self.grund("bladerun", neu) == .titelAnfang)                 // waehrend des Tippens
        #expect(Self.grund("runner2049", neu) == .titelWoerter)             // ab einer Wortgrenze
        #expect(Self.treffer("derrunner", neu) == nil)                       // nicht mitten im Wort
        #expect(Self.grund("bladerunner 1982", alt) == .titel)              // Jahr filtert weiter
        #expect(Self.treffer("bladerunner 1982", neu) == nil)
        #expect(Self.grund("bladerunnr", alt) == .tippfehler)               // ein Tippfehler ab sechs Zeichen
        #expect(Self.treffer("bldrnr", alt) == nil)
        // umgekehrt: Anfrage mit Leerzeichen, Titel zusammengeschrieben
        let spider = T.Suchform(titel: "Spiderman", jahr: 2002)
        #expect(Self.grund("spider man", spider) == .titel)
        #expect(Self.grund("Spider-Man", spider) == .titel)
        // Originaltitel und Serie
        let la = T.Suchform(titel: "Die Klapperschlange", originaltitel: "Escape from New York")
        #expect(Self.grund("escapefromnewyork", la) == .originaltitel)
        let folge = T.Suchform(titel: "Ozymandias", serie: "Breaking Bad", staffel: 5, folge: 14)
        #expect(Self.grund("breakingbad", folge) == .serie)
        #expect(Self.grund("breakingbad s05e14", folge) == .serie)
        // Artikel: wie getippt, auch ohne den vorderen
        let knight = T.Suchform(titel: "The Dark Knight")
        #expect(Self.grund("thedarkknight", knight) == .titel)
        #expect(Self.grund("darkknight", knight) == .titel)
        let herr = T.Suchform(titel: "Der Herr der Ringe")
        #expect(Self.grund("herrderringe", herr) == .titel)
        #expect(Self.grund("derherrderringe", herr) == .titel)
        // wortweise gleich gut: der wortweise Grund bleibt
        #expect(Self.grund("blade runner", alt) == .titel)
        #expect(Self.grund("runner", neu) == .titelWoerter)
    }

    @Test func anfrageOhneWoerter() {
        #expect(T.Anfrage("  ?!  ").leer)
        #expect(!T.Anfrage("die").leer)          // nur Artikel: bleibt
        #expect(Self.grund("die", T.Suchform(titel: "Die")) == .titel)
    }
}
