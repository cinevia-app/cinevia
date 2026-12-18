import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Server session 56: stale disc runtimes (main playlist formerly an obfuscation playlist), original title by
/// original language, disc label without article. Cases rebuilt from `/titles` and `/review` on the Pi (read only).
@Suite("Lookup: runtime, original title, article", .timeLimit(.minutes(3)))
struct LookupSession56Tests {
    typealias K = Lookup.Candidate

    /// As with tit-446 on the Pi: the catalog recorded 18750.7 s (loop 00020), the variant's tech info now says 8087.371 s
    /// (00800); Wikidata 130 min.
    static func jedi(runtimes: [Double]) -> Identity {
        Identity(title: "Sternreich – Return of the Knights", year: 1983, status: .suggestion, evidence: [
            Evidence(field: .title, source: .existing, value: .text("Sternreich – Return of the Knights"), comparisonSource: .filename,
                  comparisonValue: .text("return-of-the-knights"), matches: true),
        ] + runtimes.map { Evidence(field: .runtime, source: .disc, value: .number($0), matches: nil) }, origin: .wikidata)
    }

    static let candidate = K(source: .wikidata, wikidataId: "Q2001", title: "Die Rückkehr der Ritter",  // language-check: german-data
                            originalTitle: "Sternreich Episode VI: Return of the Knights", year: 1983, duration: 8100, series: false)

    @Test func staleRuntimeTheDiscDrops() {
        let old = Self.jedi(runtimes: [18750.7, 8087.4])
        let i = Lookup.apply(Self.candidate, on: old, kind: .movie, duration: 8087.371, durations: [8087.371])
        let l = i.evidence.filter { $0.field == .runtime }
        #expect(l.count == 1 && l[0].value == .number(8087.4) && l[0].matches == true, "\(l)")
        // without durations (a variant without tech info) everything stays, the old evidence just without comparison
        let without = Lookup.apply(Self.candidate, on: old, kind: .movie, duration: 8087.371, durations: nil)
        #expect(without.evidence.filter { $0.field == .runtime }.map(\.value) == [.number(18750.7), .number(8087.4)])
        #expect(without.evidence.contains { $0.value == .number(18750.7) && $0.matches == nil })
    }

    @Test func multipleVariantsKeepTheirRuntimes() {
        // as with Arbitrage (tit-295): MKV 6404.886 s and disc image 6404.875 s (both 6404.9), plus 13067 s from before
        let old = Self.jedi(runtimes: [13067, 6404.9])
        let i = Lookup.apply(Self.candidate, on: old, kind: .movie, duration: 6404.886, durations: [6404.886, 6404.875])
        #expect(i.evidence.filter { $0.field == .runtime }.map(\.value) == [.number(6404.9)])
        // a runtime as a whole number from the database counts like a decimal number
        var g = Self.jedi(runtimes: [])
        g.evidence.append(Evidence(field: .runtime, source: .disc, value: .whole(5400), matches: nil))
        #expect(Lookup.apply(Self.candidate, on: g, kind: .movie, duration: 5400, durations: [5400]).evidence.contains { $0.field == .runtime })
    }

    @Test func episodesKeepTheirRuntimes() {
        // episodes carry the runtime of their playlist, not that of the variant (main playlist of the disc)
        var f = Self.jedi(runtimes: [2536])
        f.series = SeriesReference(title: "Clinic", season: 1, episode: 17)
        let k = K(source: .wikidata, wikidataId: "Q3003", title: "Clinic", year: 2004, series: true)
        let i = Lookup.apply(k, on: f, kind: .episode, duration: 2883.923, durations: [2883.923])
        #expect(i.evidence.contains { $0.field == .runtime && $0.value == .number(2536) })
    }

    @Test func originalTitleAfterLanguage() throws {
        // as with Q42051 (tit-222): P1476 in eight languages, original language English
        func line(_ value: String, _ s: String) -> String {
            #"{"item":{"value":"http://www.wikidata.org/entity/Q2002"},"p":{"value":"original_title"},"value":{"xml:lang":"\#(s)","value":"\#(value)"},"language":{"value":"\#(s)"}}"#
        }
        let language = #"{"item":{"value":"http://www.wikidata.org/entity/Q2002"},"p":{"value":"language"},"value":{"value":"eng"}}"#
        let values = [line("스타워즈 에피소드 3", "ko"), line("Sternreich Épisode III : La revanche", "fr"),
                     line("Sternreich Episode III", "en"), line("Sternreich Episode III: Die Rache", "de")]
        let json = #"{"results":{"bindings":["# + (values + [language]).joined(separator: ",") + "]}}"
        #expect(try Lookup.metadata(sparql: json)["Q2002"]?.originalTitle == "Sternreich Episode III")
        // without original language and with several different ones: none; a single one (even in several languages): that one
        let without = #"{"results":{"bindings":["# + values.joined(separator: ",") + "]}}"
        #expect(try Lookup.metadata(sparql: without)["Q2002"]?.originalTitle == nil)
        #expect(Lookup.originalTitle([("Gattaca", "en"), ("Gattaca", "de")], language: nil) == "Gattaca")
        #expect(Lookup.originalTitle([("Gattaca", "en")], language: "fre") == "Gattaca")
        #expect(Lookup.originalTitle([("기생충", "ko"), ("Parasite", "en")], language: "kor") == "기생충")
    }

    @Test func queryFiltersOriginalTitleAfterLanguage() {
        // one row per value in the original language instead of per language (LIMIT 1000 with 50 search hits)
        let q = Lookup.sparql(search: "Sternreich")
        #expect(q.contains("?item wdt:P1476 ?original . ?item wdt:P364 ?originalLanguage"))
        #expect(q.contains("FILTER(LANGMATCHES(LANG(?original), ?code1) || LANGMATCHES(LANG(?original), ?code2))"))
        #expect(!q.contains("OPTIONAL { ?item wdt:P1476 ?original }"))
        // animated short films (Big Buck Bunny, Sol Levante: test movies on the Pi) are movies
        #expect(q.contains("wd:Q17517379") && q.contains("wd:Q117209498"))
    }

    @Test func alterOriginalTitleDeviates() {
        var old = Self.jedi(runtimes: [])
        old.wikidataId = "Q2002"
        old.originalTitle = "스타워즈 에피소드 3"
        var k = Self.candidate
        k.wikidataId = "Q2002"
        k.originalTitle = "Sternreich Episode III"
        #expect(Lookup.apply(k, on: old, kind: .movie, duration: nil).originalTitle == "Sternreich Episode III")
        // without a value in the original language: the old one (from the first language) goes too
        k.originalTitle = nil
        #expect(Lookup.apply(k, on: old, kind: .movie, duration: nil).originalTitle == nil)
        // set by hand: stays
        var hand = old
        hand.origin = .user
        k.originalTitle = "Sternreich Episode III"
        #expect(Lookup.apply(k, on: hand, kind: .movie, duration: nil).originalTitle == "스타워즈 에피소드 3")
        // another work does not replace an existing one
        k.wikidataId = "Q9999"
        #expect(Lookup.apply(k, on: old, kind: .movie, duration: nil).originalTitle == "스타워즈 에피소드 3")
    }

    @Test func labelWithoutArticle() {
        #expect(Lookup.sameLabel("EMPIRE STRIKES BACK", "The Empire Strikes Back"))
        #expect(Lookup.sameLabel("EMPIRE STRIKES BACK", "Sternreich – The Empire Strikes Back"))
        #expect(Lookup.sameLabel("THE FORCE WAKES", "Sternreich – Force Wakes"))
        #expect(Lookup.sameLabel("UNENDLICHE GESCHICHTE", "Die unendliche Geschichte"))
        // too short, another work, article not at the start
        #expect(!Lookup.sameLabel("THING", "The Thing"))
        #expect(!Lookup.sameLabel("EMPIRE STRIKES", "The Empire Strikes Back"))
        #expect(!Lookup.sameLabel("RETURN OF KNIGHTS", "Return of the Knights"))
        // when comparing titles with each other, the article still counts
        #expect(!Lookup.sameWork("Empire Strikes Back", "The Empire Strikes Back"))
    }

    @Test func discLabelWithoutArticleIsEvidence() throws {
        let b = try Match.Inventory.readFile(text: "kurzname;titel;format\nempire;Sternreich – The Empire Strikes Back (1980);Blu-ray\n")  // language-check: german-data
        let disc = TechnicalReader.DiscHint(label: "EMPIRE_STRIKES_BACK", metaTitle: [:], pieces: [], main: nil)
        let v = Match.suggestion(.init(name: "empire.img", existing: b, disc: disc))
        #expect(v.identity.evidence.contains { $0.field == .discTitle && $0.value == .text("EMPIRE_STRIKES_BACK") && $0.matches == true })
    }
}
