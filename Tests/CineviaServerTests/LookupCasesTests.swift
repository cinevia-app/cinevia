import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Cases from the fifty-second run on the Pi (server session 55): 39 open titles after the re-lookup, in two
/// classes. Names and IDs are replaced; the structure (points, evidence, gaps) is the real one.
@Suite("Lookup: cases from run 52", .timeLimit(.minutes(3)))
struct LookupCasesTests {
    typealias K = Lookup.Candidate

    // MARK: Class "several equivalent": a series without a year, the only one with exactly that name

    /// As with 37 episodes on the Pi: the series itself 0.7 (same title, TMDB), two series whose name only begins with it,
    /// 0.58; a movie with the same alias 0.3. A gap of 0.12 was not enough for "unique".
    static let series = Lookup.Request(title: "Querschlaeger", series: true)
    static func seriesCandidates() -> [K] {
        let k = [
            K(source: .wikidata, wikidataId: "Q1001", tmdbSeries: 501, title: "Querschlaeger", year: 2009, series: true),
            K(source: .wikidata, wikidataId: "Q1002", tmdbSeries: 502, title: "Die Spezialisten", originalTitle: "Querschlaeger der Wissenschaft",  // language-check: german-data
              year: 1985, series: true),
            K(source: .wikidata, wikidataId: "Q1003", tmdbSeries: 503, title: "Querschlaeger & Monster", year: 2018, series: true),
            K(source: .wikidata, wikidataId: "Q1004", tmdbId: 504, title: "Nicht tragbar", originalTitle: "The Querschlaeger", year: 1961,  // language-check: german-data
              series: false, names: ["Querschlaeger"]),
        ]
        return k.map { var x = $0; x.points = Lookup.points($0, series); return x }.sorted { $0.points > $1.points }
    }

    @Test func onlySameNameWins() {
        let k = Self.seriesCandidates()
        #expect(k.map(\.points) == [0.7, 0.58, 0.58, 0.3])
        // without the request, the old rule: a gap of 0.12 is no winner
        #expect(Lookup.unique(k) == nil)
        // with it: the only one of the right kind with the same name; the others merely begin that way
        #expect(Lookup.unique(k, Self.series)?.wikidataId == "Q1001")
        #expect(Lookup.onlyEqual(k[0], Array(k[1...2]), Self.series))
    }

    @Test func tieRemainsOpen() {
        // a second series with exactly that name (remake): no winner
        var k = Self.seriesCandidates()
        k.insert(K(source: .wikidata, wikidataId: "Q1005", tmdbSeries: 505, title: "Querschlaeger", year: 2019, series: true, points: 0.7), at: 1)
        #expect(Lookup.unique(k, Self.series) == nil)
        // without a TMDB ID the name alone is not enough (0.6 < 0.7)
        let without = Self.seriesCandidates().map { var x = $0; x.tmdbSeries = nil; x.tmdbId = nil; x.points = Lookup.points(x, Self.series); return x }
            .sorted { $0.points > $1.points }
        #expect(without.first?.points == 0.6 && Lookup.unique(without, Self.series) == nil)
        // wrong kind: the request is for a movie, the one with the same name is a series
        let movie = Lookup.Request(title: "Querschlaeger", series: false)
        #expect(!Lookup.onlyEqual(Self.seriesCandidates()[0], [Self.seriesCandidates()[1]], movie))
        // a close candidate that has exactly that name via an alias is equivalent
        var alias = Self.seriesCandidates()
        alias[1].names = ["Querschlaeger"]
        alias[1].points = Lookup.points(alias[1], Self.series)
        #expect(Lookup.unique(alias.sorted { $0.points > $1.points }, Self.series) == nil)
    }

    /// The reason is attached to the winner (no silent winner) and comes from a SPARQL response via candidates().
    @Test func reasonOnWinner() async throws {
        func line(_ q: String, _ name: String, type: String = "Q5398426", tmdb: String? = nil, original: String? = nil, beginning: String) -> String {
            var z = #"{"item":{"type":"uri","value":"http://www.wikidata.org/entity/\#(q)"},"itemLabel":{"type":"literal","value":"\#(name)"},"#
            z += #""type":{"type":"uri","value":"http://www.wikidata.org/entity/\#(type)"},"start":{"type":"literal","value":"\#(beginning)-01-01T00:00:00Z"}"#
            if let t = tmdb { z += #","tmdbSeries":{"type":"literal","value":"\#(t)"}"# }
            if let o = original { z += #","original":{"type":"literal","value":"\#(o)"}"# }
            return z + "}"
        }
        let response = #"{"results":{"bindings":["# + [line("Q1001", "Querschlaeger", tmdb: "501", beginning: "2009"),
                                                       line("Q1002", "Die Spezialisten", tmdb: "502", original: "Querschlaeger der Wissenschaft", beginning: "1985"),  // language-check: german-data
                                                       line("Q1003", "Querschlaeger & Monster", tmdb: "503", beginning: "2018")].joined(separator: ",") + "]}}"
        try await withTempDirectory { v in
            let store = try Store(directory: v)
            let network = NetworkFallback([("query.wikidata.org", .init(status: 200, type: "application/sparql-results+json", body: Array(response.utf8)))])
            store.fetcher = network.fetcher()
            let k = try await Lookup(store: store, tmdbKey: nil).candidates(Self.series)
            #expect(k.map(\.wikidataId) == ["Q1001", "Q1002", "Q1003"])
            #expect(k[0].reasons?.compactMap(\.textCode) == ["candidate_title_equal", "candidate_tmdb_id", "candidate_only_match"])
            #expect(k[0].reasons?.last?.text == "The only one with the same name; 2 more are only similarly named")
            #expect(k[1].reasons?.contains { $0.textCode == "candidate_only_match" } == false)
            #expect(Lookup.unique(k, Self.series)?.wikidataId == "Q1001")
        }
    }

    @Test func episodeIsSuggestion() {
        // the episode from the file name (one of them was created by hand on the Pi: origin user stays)
        let v = Match.suggestion(.init(name: "Querschlaeger S01E01.mkv", duration: 2739))
        #expect(v.kind == .episode && v.identity.status == .open)
        let i = Lookup.apply(Self.seriesCandidates()[0], on: v.identity, kind: .episode, duration: nil)
        #expect(i.series?.wikidataId == "Q1001" && i.series?.tmdbId == 501)
        #expect(i.evidence.contains { $0.field == .title && $0.source == .wikidata && $0.matches == true })
        #expect(i.status == .suggestion && i.status != .confirmed && Match.trust(i) == 0.7)
        var n = v.identity
        n.origin = .user
        #expect(Lookup.apply(Self.seriesCandidates()[0], on: n, kind: .episode, duration: nil).origin == .user)
    }

    // MARK: Class "disc with inventory list": German disc title against English inventory

    /// As with two disc images on the Pi: inventory list "Series – English Title" with year and matching checksum, disc title
    /// German, label English, Wikidata label German with original title "Series Episode VI: English Title",
    /// runtime of the main playlist 5.2 h (feature film 130 min). Trust 0.3, so open, although everything fits.
    static func discIdentity() -> Identity {
        let sum = String(repeating: "from", count: 32)
        return Identity(title: "Sternreich – Return of the Knights", year: 1983, status: .open, evidence: [
            Evidence(field: .title, source: .filename, value: .text("Return Of The Knights"), matches: nil),
            Evidence(field: .title, source: .existing, value: .text("Sternreich – Return of the Knights"), comparisonSource: .filename,
                  comparisonValue: .text("return-of-the-knights"), matches: true),
            Evidence(field: .year, source: .existing, value: .whole(1983), matches: nil),
            Evidence(field: .discId, source: .existing, value: .text(sum), comparisonSource: .disc, comparisonValue: .text(sum), matches: true),
            Evidence(field: .discTitle, source: .disc, value: .text("Die Rückkehr der Ritter"), comparisonSource: .existing,  // language-check: german-data
                  comparisonValue: .text("Sternreich – Return of the Knights"), matches: false),
            Evidence(field: .discTitle, source: .disc, value: .text("RETURN_OF_THE_KNIGHTS"), comparisonSource: .existing,
                  comparisonValue: .text("Sternreich – Return of the Knights"), matches: nil),
            // from the previous lookup (state 8)
            Evidence(field: .runtime, source: .disc, value: .number(18750.7), comparisonSource: .wikidata, comparisonValue: .number(7800), tolerance: 180, matches: false),
            Evidence(field: .title, source: .wikidata, value: .text("Die Rückkehr der Ritter"), comparisonSource: .existing,  // language-check: german-data
                  comparisonValue: .text("Sternreich – Return of the Knights"), matches: false),
            Evidence(field: .year, source: .wikidata, value: .whole(1983), comparisonSource: .existing, comparisonValue: .whole(1983), matches: true),
        ], origin: .wikidata)
    }
    static let discCandidate = K(source: .wikidata, wikidataId: "Q2001", tmdbId: 601, title: "Die Rückkehr der Ritter",  // language-check: german-data
                                originalTitle: "Sternreich Episode VI: Return of the Knights", year: 1983, duration: 7800, series: false)

    @Test func sameWork() {
        #expect(Lookup.sameWork("Sternreich Episode VI: Return of the Knights", "Sternreich – Return of the Knights"))
        #expect(Lookup.sameWork("Rogue Two: A Sternreich Story - Blu-ray™", "Sternreich – Rogue Two: A Sternreich Story"))
        #expect(Lookup.sameWork("The Force Wakes - BLU-RAY™", "Sternreich – The Force Wakes"))
        #expect(Lookup.sameWork("RETURN OF THE KNIGHTS", "Sternreich – Return of the Knights"))
        // not: another work of the series, a short remainder, a name that only begins with the title
        #expect(!Lookup.sameWork("Sternreich Episode V: The Empire Strikes", "Sternreich – Return of the Knights"))
        #expect(!Lookup.sameWork("Die Rückkehr der Ritter", "Sternreich – Return of the Knights"))  // language-check: german-data
        #expect(!Lookup.sameWork("Reihe Teil 2: Der Ring", "Reihe – Ring"))  // language-check: german-data
        #expect(Lookup.searchTexts("Solo: A Sternreich Story - Blu-ray™") == ["Solo: A Sternreich Story", "A Sternreich Story"])
    }

    @Test func discWithGermanTitleIsSuggestion() {
        let old = Self.discIdentity()
        #expect(Match.trust(old) == 0.3 && old.status == .open)
        // lookup via the known ID (as on the Pi): the title evidence matches via the original title, the disc titles
        // match via the candidate (German) or the same work (label); the runtime remains counter-evidence
        let i = Lookup.apply(Self.discCandidate, on: old, kind: .movie, duration: nil)
        #expect(i.evidence.contains { $0.field == .title && $0.source == .wikidata && $0.matches == true })
        let disc = i.evidence.filter { $0.field == .discTitle }
        #expect(disc.count == 2 && disc.allSatisfy { $0.matches == true })
        #expect(disc[0].comparisonSource == .wikidata && disc[0].comparisonValue == .text("Die Rückkehr der Ritter"))  // language-check: german-data
        #expect(disc[1].comparisonSource == .existing)
        #expect(i.evidence.contains { $0.field == .runtime && $0.matches == false })
        #expect(i.status == .suggestion && Match.trust(i) == 0.8)
        // applied twice: same result
        #expect(Lookup.apply(Self.discCandidate, on: i, kind: .movie, duration: nil) == i)
    }

    @Test func discTitleRemainsCounterEvidenceOnForeignCandidates() {
        // a candidate whose title does not match the inventory does not make the disc title match, even if it has that name
        var foreign = Self.discCandidate
        foreign.originalTitle = "Knights of Somewhere Else"
        let i = Lookup.apply(foreign, on: Self.discIdentity(), kind: .movie, duration: nil)
        #expect(i.evidence.contains { $0.field == .title && $0.source == .wikidata && $0.matches == false })
        #expect(i.evidence.contains { $0.field == .discTitle && $0.matches == false })
        #expect(i.status == .open)
    }

    @Test func englishLabelAsName() throws {
        // Wikidata: German label, original title (P1476) truncated, English label (rdfs:label en) complete
        let response = #"{"results":{"bindings":[{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q2002"},"#
            + #""itemLabel":{"type":"literal","value":"Das Reich schlaegt zurueck"},"type":{"type":"uri","value":"http://www.wikidata.org/entity/Q11424"},"#  // language-check: german-data
            + #""original":{"type":"literal","value":"Sternreich: Episode V"},"english":{"type":"literal","value":"The Realm Strikes Back"}}]}}"#
        let k = try #require(try Lookup.candidates(sparql: response).first)
        #expect(k.title == "Das Reich schlaegt zurueck" && k.names == ["The Realm Strikes Back"])  // language-check: german-data
        #expect(Lookup.sparql(wikidataId: "Q2002").contains(#"BIND(COALESCE(?en, ?mul) AS ?english)"#))
        var old = Self.discIdentity()
        old.title = "Sternreich – The Realm Strikes Back"
        old.evidence = old.evidence.map { b in
            var x = b
            if case .text("Sternreich – Return of the Knights")? = b.comparisonValue { x.comparisonValue = .text("Sternreich – The Realm Strikes Back") }
            if case .text("Die Rückkehr der Ritter") = b.value { x.value = .text("Das Reich schlaegt zurueck") }  // language-check: german-data
            if case .text("RETURN_OF_THE_KNIGHTS") = b.value { x.value = .text("REALM_STRIKES_BACK") }
            return x
        }
        var with = k
        with.year = 1980
        let i = Lookup.apply(with, on: old, kind: .movie, duration: nil)
        #expect(i.evidence.contains { $0.field == .title && $0.source == .wikidata && $0.matches == true })
        // the German disc title matches via the candidate; the label without article stays without counter-evidence
        #expect(i.evidence.contains { $0.field == .discTitle && $0.matches == true && $0.comparisonSource == .wikidata })
        #expect(!i.evidence.contains { $0.field == .discTitle && $0.matches == false })
        #expect(i.status == .suggestion)
        // without the English label it would stay open (as on the Pi in run 52)
        var without = with
        without.names = nil
        #expect(Lookup.apply(without, on: old, kind: .movie, duration: nil).status == .open)
    }

    @Test func runtimeAsWholeNumber() throws {
        // 8352.0 comes back from the database as .whole(8352): the disc evidence is compared, no second one is added
        var v = Match.suggestion(.init(name: "Stadtgeschichten (2008).mkv", duration: 8352)).identity
        v = try JSONDecoder().decode(Identity.self, from: JSONEncoder().encode(v))
        #expect(v.evidence.contains { $0.field == .runtime && $0.value == .whole(8352) })
        let k = K(source: .wikidata, wikidataId: "Q3001", title: "Stadtgeschichten", year: 2008, duration: 8700, series: false)
        for duration in [8352, nil] as [Double?] {
            let i = Lookup.apply(k, on: v, kind: .movie, duration: duration, pal: true)
            let l = i.evidence.filter { $0.field == .runtime }
            #expect(l.count == 1 && l[0].value == .number(8352) && l[0].matches == true, "\(l)")
            #expect(Lookup.apply(k, on: i, kind: .movie, duration: duration, pal: true) == i)
        }
        // several files (two disc evidence entries): the one of the main version is compared, not the first
        var two = v
        two.evidence.insert(Evidence(field: .runtime, source: .disc, value: .whole(13067), matches: nil), at: 0)
        let z = Lookup.apply(k, on: two, kind: .movie, duration: 8352, pal: true).evidence.filter { $0.field == .runtime }
        #expect(z.count == 2 && z[0].matches == nil && z[1].matches == true)
    }

    @Test func discTitleOtherLanguageOnIngest() throws {
        // disc with German and English title, inventory English: the English one matches, so no counter-evidence
        let b = try Match.Inventory.readFile(text: "kurzname;titel;format\nrotk;Sternreich – Return of the Knights (1983);Blu-ray\n")  // language-check: german-data
        let d = TechnicalReader.DiscHint(label: "RETURN_OF_THE_KNIGHTS",
                                         metaTitle: ["ger": "Die Rückkehr der Ritter", "eng": "Return of the Knights - Blu-ray™"], pieces: [], main: nil)  // language-check: german-data
        let v = Match.suggestion(.init(name: "rotk.img", existing: b, disc: d))
        let disc = v.identity.evidence.filter { $0.field == .discTitle }
        #expect(disc.count == 2 && disc.allSatisfy { $0.matches == true })
        // only the German one: counter-evidence as before (only the lookup resolves it)
        let onlyDe = TechnicalReader.DiscHint(label: "BDROM", metaTitle: ["ger": "Die Rückkehr der Ritter"], pieces: [], main: nil)  // language-check: german-data
        let w = Match.suggestion(.init(name: "rotk.img", existing: b, disc: onlyDe))
        #expect(w.identity.evidence.contains { $0.field == .discTitle && $0.matches == false })
    }
}
