import Testing
@testable import CineviaProtocol

/// Tolerant and ordered search (server session 30): folding, articles, levels, year, episodes, typos.
@Suite("Title search", .timeLimit(.minutes(1)))
struct TitleSearchTests {
    typealias T = TitleSearch

    static func hit(_ request: String, _ f: T.SearchForm) -> T.Hit? { T.hit(T.Request(request), f) }
    static func reason(_ request: String, _ f: T.SearchForm) -> MatchReason? { hit(request, f)?.reason }

    @Test func folding() {
        #expect(T.words("Amélie (2001)").map(\.text) == ["amelie", "2001"])
        // ä = ae = a, ß = ss  // language-check: german-data
        #expect(T.words("Müller").map(\.text) == T.words("Mueller").map(\.text))  // language-check: german-data
        #expect(T.words("Muller").map(\.text) == T.words("Mueller").map(\.text))
        #expect(T.words("Straße").map(\.text) == ["strasse"])  // language-check: german-data
        #expect(T.words("Ça n'est pas").map(\.text) == ["ca", "n", "est", "pas"])
        // decomposed form (NFD): e + U+0301
        #expect(T.words("Ame\u{301}lie").map(\.text) == ["amelie"])
        #expect(T.sortKey("The Divide") == "divide")
    }

    @Test func near() {
        func n(_ a: String, _ b: String) -> Bool { T.near(Array(a.utf8)[...], Array(b.utf8)[...]) }
        #expect(n("runer", "runner") && n("bladr", "blade") && n("ab", "ba") && n("matirx", "matrix") && n("abc", "abc"))
        #expect(!n("abc", "xyz") && !n("abc", "bca") && !n("runr", "runner"))
    }

    @Test func levels() throws {
        let matrix = T.SearchForm(title: "The Matrix", originalTitle: "The Matrix", year: 1999,
                                cast: ["Keanu Reeves", "Carrie-Anne Moss"], director: ["Lana Wachowski"],
                                content: ["A hacker learns that the world is a simulation."])
        #expect(Self.reason("matrix", matrix) == .title)                  // the article does not count
        #expect(Self.reason("The Matrix!", matrix) == .title)              // punctuation neither
        #expect(Self.reason("MATR", matrix) == .titleStart)
        #expect(Self.reason("atri", matrix) == .titlePartial)
        #expect(Self.reason("reeves", matrix) == .cast)
        #expect(Self.reason("wachowski", matrix) == .director)
        #expect(Self.reason("matirx", matrix) == .typo)
        #expect(Self.reason("simulation", matrix) == .content)
        #expect(Self.reason("matrix reeves", matrix) == .cast)        // mixed: the weakest place
        #expect(Self.reason("mat", matrix) == .titleStart)
        #expect(Self.hit("xyz", matrix) == nil && Self.hit("matrix xyz", matrix) == nil)
        #expect(Self.reason("reevs", matrix) == .cast)                 // name with a typo
        #expect(Self.hit("mtx", matrix) == nil)                         // three characters: no typo

        // order of the ranks
        let r = ["matrix", "matr", "atri", "reeves", "wachowski", "matirx", "simulation"].map { Self.hit($0, matrix)!.rank }
        #expect(r == r.sorted() && Set(r).count == r.count, "\(r)")
        // relevance falls with the rank
        let rel = ["matrix", "matr", "atri", "reeves", "matirx", "simulation"].map { Self.hit($0, matrix)!.relevance }
        #expect(rel == rel.sorted(by: >) && rel.first == 1 && rel.allSatisfy { $0 > 0 }, "\(rel)")
    }

    @Test func wordsInAnyOrder() {
        let herr = T.SearchForm(title: "Der Herr der Ringe: Die Gefährten", originalTitle: "The Lord of the Rings: The Fellowship of the Ring")  // language-check: german-data
        #expect(Self.reason("Herr der Ringe", herr) == .titleStart)  // language-check: german-data
        #expect(Self.reason("gefaehrten herr", herr) == .titleWords)
        #expect(Self.reason("gefahrten", herr) == .titleWords)            // ä = a  // language-check: german-data
        #expect(Self.reason("fellowship", herr) == .originalTitle)
        #expect(Self.reason("lord of the rings", herr) == .originalTitle)   // start of the original title
        // shorter titles before longer ones with the same reason
        let short = T.SearchForm(title: "Ringe")
        #expect(Self.hit("ringe", short)!.rank == 0)
        let a = Self.hit("herr", herr)!, b = Self.hit("herr", T.SearchForm(title: "Herr Lehmann"))!
        #expect(T.Hit.before(b, a) == true)
    }

    @Test func yearAsFilter() {
        let old = T.SearchForm(title: "The Running Man", year: 1987), new = T.SearchForm(title: "The Running Man", year: 2025)
        #expect(Self.reason("Running Man 1987", old) == .title)
        #expect(Self.hit("Running Man 1987", new) == nil)
        #expect(Self.hit("running man 1987", T.SearchForm(title: "The Running Man")) == nil)   // without a year: not confirmed
        // a year in the title stays a word
        let blade = T.SearchForm(title: "Blade Runner 2049", year: 2017)
        #expect(Self.reason("blade runner 2049", blade) == .title)
        #expect(Self.reason("2049", blade) == .titleStart || Self.reason("2049", blade) == .titleWords)
        #expect(Self.reason("runner 2017", blade) == .titleWords)
        #expect(Self.reason("1987", old) == .year)
    }

    @Test func episodes() {
        let pilot = T.SearchForm(title: "Breaking Bad", series: "Breaking Bad", episodeTitle: "Pilot", season: 1, episode: 1, year: 2008)
        let two = T.SearchForm(title: "Breaking Bad", series: "Breaking Bad", episodeTitle: "Cat's in the Bag...", season: 1, episode: 2)
        #expect(Self.reason("breaking bad", pilot) == .title)
        #expect(Self.reason("breaking bad pilot", pilot) == .series)
        #expect(Self.reason("pilot", pilot) == .series)
        #expect(Self.reason("breaking bad s01e02", two) == .title)
        #expect(Self.hit("breaking bad s01e02", pilot) == nil)
        #expect(Self.reason("breaking s1", two) == .titleStart)
        // the episode title is the title, the series separate
        let episode = T.SearchForm(title: "Ozymandias", series: "Breaking Bad", season: 5, episode: 14)
        #expect(Self.reason("breaking bad", episode) == .series)
        #expect(Self.reason("breaking ozymandias", episode) == .series)
    }

    /// Written without spaces and with numbers (list 32/33): "bladerunner", "bladerunner2049", "spider man".
    @Test func withoutSpaces() {
        let old = T.SearchForm(title: "Blade Runner", year: 1982), new = T.SearchForm(title: "Blade Runner 2049", year: 2017)
        let cut = T.SearchForm(title: "Blade Runner: The Final Cut", year: 2007)
        #expect(Self.reason("bladerunner", old) == .title)
        #expect(Self.reason("BladeRunner!", old) == .title)
        #expect(Self.reason("bladerunner", new) == .titleStart)
        #expect(Self.reason("bladerunner", cut) == .titleStart)
        #expect(T.Hit.before(Self.hit("bladerunner", old)!, Self.hit("bladerunner", new)!) == true)
        #expect(Self.reason("bladerunner2049", new) == .title)
        #expect(Self.reason("bladerunner 2049", new) == .title)
        #expect(Self.reason("blade runner2049", new) == .title)
        #expect(Self.hit("bladerunner2049", old) == nil)
        #expect(Self.reason("bladerun", new) == .titleStart)                 // while typing
        #expect(Self.reason("runner2049", new) == .titleWords)             // from a word boundary
        #expect(Self.hit("derrunner", new) == nil)                       // not in the middle of a word
        #expect(Self.reason("bladerunner 1982", old) == .title)              // the year still filters
        #expect(Self.hit("bladerunner 1982", new) == nil)
        #expect(Self.reason("bladerunnr", old) == .typo)               // one typo from six characters
        #expect(Self.hit("bldrnr", old) == nil)
        // the other way round: request with spaces, title written as one word
        let spider = T.SearchForm(title: "Spiderman", year: 2002)
        #expect(Self.reason("spider man", spider) == .title)
        #expect(Self.reason("Spider-Man", spider) == .title)
        // original title and series
        let la = T.SearchForm(title: "Die Klapperschlange", originalTitle: "Escape from New York")  // language-check: german-data
        #expect(Self.reason("escapefromnewyork", la) == .originalTitle)
        let episode = T.SearchForm(title: "Ozymandias", series: "Breaking Bad", season: 5, episode: 14)
        #expect(Self.reason("breakingbad", episode) == .series)
        #expect(Self.reason("breakingbad s05e14", episode) == .series)
        // articles: as typed, also without the leading one
        let knight = T.SearchForm(title: "The Dark Knight")
        #expect(Self.reason("thedarkknight", knight) == .title)
        #expect(Self.reason("darkknight", knight) == .title)
        let herr = T.SearchForm(title: "Der Herr der Ringe")  // language-check: german-data
        #expect(Self.reason("herrderringe", herr) == .title)
        #expect(Self.reason("derherrderringe", herr) == .title)
        // equally good word by word: the word-by-word reason stays
        #expect(Self.reason("blade runner", old) == .title)
        #expect(Self.reason("runner", new) == .titleWords)
    }

    @Test func otherNames() {
        let war = T.SearchForm(title: "Star Wars – A New Hope", originalTitle: "Star Wars", year: 1977,
                               otherNames: ["Krieg der Sterne", "Star Wars"])  // language-check: german-data
        #expect(Self.reason("krieg der sterne", war) == .originalTitle && Self.hit("krieg der sterne", war)?.rank == 1)  // language-check: german-data
        #expect(Self.reason("kriegdersterne", war) == .originalTitle)  // language-check: german-data
        #expect(Self.reason("krieg", war) == .originalTitle)  // language-check: german-data
        #expect(Self.reason("krieg der sterne 1977", war) == .originalTitle)  // language-check: german-data
        #expect(Self.hit("krieg der sterne 1980", war) == nil)  // language-check: german-data
        #expect(Self.reason("a new hope", war) == .titleWords)
        // the title that is shown comes before the same match in another name
        #expect(T.Hit.before(Self.hit("krieg der sterne", T.SearchForm(title: "Krieg der Sterne"))!, Self.hit("krieg der sterne", war)!) == true)  // language-check: german-data
        // episodes: the other name belongs to the series
        let x = T.SearchForm(title: "Pilot", series: "The X-Files", season: 1, episode: 1, otherNames: ["Akte X"])  // language-check: german-data
        #expect(Self.reason("akte x", x) == .series && Self.reason("akte x s01e01", x) == .series)  // language-check: german-data
        #expect(Self.hit("akte x s02", x) == nil && Self.reason("x-files", x) == .series)  // language-check: german-data
    }

    @Test func requestWithoutWords() {
        #expect(T.Request("  ?!  ").empty)
        #expect(!T.Request("die").empty)          // only an article: stays  // language-check: german-data
        #expect(Self.reason("die", T.SearchForm(title: "Die")) == .title)
    }
}
