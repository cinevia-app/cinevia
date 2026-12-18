import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Server session 65 (owner 16.11.2026): parts of one variant together against the runtime, variant word in the name up to 25 %.
/// The numbers are those of the six Lord of the Rings discs on the Pi (run 59: two PAL DVDs each of the Extended Edition,
/// individually `suggestion_mismatched`) and of Deadpool 2 Super Duper Cut (tit-40, 12.6 % longer than the theatrical cut).
@Suite("Lookup: part discs as a sum and variant word", .timeLimit(.minutes(2)))
struct LookupPartsTests {
    typealias T = LookupRuntimeTests

    struct Part: CustomStringConvertible {
        var pi: String
        var actual: Double
        var other: Double
        var minutes: [Double]
        var expected: Double
        var description: String { pi }
    }

    /// Per disc: own runtime, that of the other part, P2047 at Wikidata, expected comparison runtime (Extended). For
    /// Return of the King only the theatrical runtime (201 min, comparison on the Pi) is recorded; 263 min is the Extended Edition.
    static let lotr: [Part] = [
        Part(pi: "tit-244 Fellowship disc1", actual: 6078.8, other: 7049.8, minutes: [178, 208, 228], expected: 13680),
        Part(pi: "tit-245 Fellowship disc2", actual: 7049.8, other: 6078.8, minutes: [178, 208, 228], expected: 13680),
        Part(pi: "tit-249 Two Towers disc1", actual: 6131.2, other: 7413.7, minutes: [235, 179, 223], expected: 14100),
        Part(pi: "tit-250 Two Towers disc2", actual: 7413.7, other: 6131.2, minutes: [235, 179, 223], expected: 14100),
        Part(pi: "tit-246 Return of the King disc1", actual: 7341.9, other: 7801.6, minutes: [201, 263], expected: 15780),
        Part(pi: "tit-247 Return of the King disc2", actual: 7801.6, other: 7341.9, minutes: [201, 263], expected: 15780),
    ]

    @Test(arguments: lotr) func partDiscMatchesAsSum(_ f: Part) throws {
        let sum = ((f.actual + f.other) * 10).rounded() / 10
        let parts = Lookup.Parts(count: 2, sum: sum)
        let i = Lookup.apply(T.candidate(f.minutes), on: T.identity(.inventoryTitleYear, actual: f.actual), kind: .movie, duration: f.actual, pal: true,
                                  durations: [f.actual], parts: parts)
        let l = try #require(i.evidence.first { $0.field == .runtime })
        #expect(l.matches == true && l.comparisonValue == .number(f.expected) && l.value == .number(f.actual))
        #expect(l.hintCode == "runtime_parts" && l.hintValues == ["parts": .whole(2), "minutes": .whole(Int((sum / 60).rounded()))])
        #expect(i.runtimeExpected == f.expected)
        #expect(MCPTools.mismatched(i).isEmpty)
        // without parts mismatched as before; applying twice gives the same result
        let without = Lookup.apply(T.candidate(f.minutes), on: T.identity(.inventoryTitleYear, actual: f.actual), kind: .movie, duration: f.actual, pal: true, durations: [f.actual])
        #expect(without.evidence.contains { $0.field == .runtime && $0.matches == false })
        #expect(Lookup.apply(T.candidate(f.minutes), on: i, kind: .movie, duration: f.actual, pal: true, durations: [f.actual], parts: parts) == i)
        // score and reasons see the sum
        let a = Lookup.Request(title: "Klingenlaeufer", year: 1982, series: false, duration: f.actual, pal: true, parts: parts)  // language-check: german-data
        #expect(Lookup.reasons(T.candidate(f.minutes), a).map(\.code).contains("candidate_runtime_matches"))
    }

    @Test func sumTooShortOrWithoutSecondPart() {
        // Only one part (the second disc is missing): no sum, mismatched
        let k = T.candidate([228])
        let one = Lookup.apply(k, on: T.identity(.inventoryTitleYear, actual: 6078.8), kind: .movie, duration: 6078.8, pal: true, durations: [6078.8],
                                     parts: .init(count: 1, sum: 6078.8))
        #expect(one.evidence.contains { $0.field == .runtime && $0.matches == false })
        // Parts whose sum is far off (two episodes instead of two halves): mismatched
        let far = Lookup.apply(k, on: T.identity(.inventoryTitleYear, actual: 3000), kind: .movie, duration: 3000, durations: [3000],
                                     parts: .init(count: 2, sum: 6000))
        #expect(far.evidence.contains { $0.field == .runtime && $0.matches == false && $0.hintCode == nil })
    }

    @Test func partSpec() {
        let yes: [(String, String, String)] = [
            ("The Lord of the Rings – The Fellowship of the Ring (2001) - disc1.iso", "the lord of the rings the fellowship of the ring 2001", "1"),
            ("The Lord of the Rings – The Two Towers (2002) - disc2.iso", "the lord of the rings the two towers 2002", "2"),
            ("Cleopatra (1963) Teil 2.mkv", "cleopatra 1963", "2"),  // language-check: german-data
            ("Das Boot (1981) - Part A.mkv", "das boot 1981", "a"),  // language-check: german-data
            ("Heat (1995) CD-2.avi", "heat 1995", "2"),
            ("Heat (1995) dvd 1.iso", "heat 1995", "1"),
        ]
        for (name, stem, part) in yes {
            let a = Lookup.partSpec(name)
            #expect(a?.stem == stem && a?.part == part, "\(name): \(String(describing: a))")
        }
        for name in ["Rocky 2.mkv", "Blade Runner 2049 (2017).mkv", "Ocean's 11 (2001).mkv", "Teil 2.mkv", "Disc1.iso",  // language-check: german-data
                     "Harry Potter und die Heiligtuemer des Todes Teil 2 (2011).mkv", "Apollo 13 (1995).mkv", "Kill Bill Vol. 2 (2004).mkv",  // language-check: german-data
                     "Movie - disc10.iso", "Movie - disce.iso"] {
            #expect(Lookup.partSpec(name) == nil, "\(name)")
        }
    }

    @Test func groupsOnlyWithTwoParts() {
        let i = Identity(title: "The Lord of the Rings – The Fellowship of the Ring", year: 2001, status: .suggestion)
        let different = Identity(title: "Fellowship", year: 2001, status: .suggestion)
        let g = Catalog.partGroups([
            (244, "The Lord of the Rings – The Fellowship of the Ring (2001) - disc1.iso", 6078.8, i),
            (245, "The Lord of the Rings – The Fellowship of the Ring (2001) - disc2.iso", 7049.8, i),
            // the same part again as MKV: does not count twice, but gets the sum
            (300, "The Lord of the Rings – The Fellowship of the Ring (2001) - disc1.mkv", 6078.9, i),
            // different title with the same file stem: own group, alone
            (301, "The Lord of the Rings – The Fellowship of the Ring (2001) - disc3.iso", 100, different),
            // only one part
            (246, "The Lord of the Rings – The Return of the King (2003) - disc1.iso", 7341.9, Identity(title: "The Return of the King", year: 2003, status: .suggestion)),
        ])
        let t = Lookup.Parts(count: 2, sum: 13128.6)
        #expect(g[244] == t && g[245] == t && g[300] == t)
        #expect(g[301] == nil && g[246] == nil)
    }

    @Test func statusNamesTheParts() {
        var a = Lookup.Request(title: "X", year: 2001, series: false, duration: 6078.8)
        let without = Catalog.lookupStatus(a, tmdb: false)
        a.parts = .init(count: 2, sum: 13128.6)
        #expect(without.hasPrefix("14|") && !without.contains("parts"))
        #expect(Catalog.lookupStatus(a, tmdb: false).hasSuffix("|teile2:13129"))  // language-check: german-data (lookup status key the server writes)
    }

    // MARK: Variant word

    @Test func superDuperCutWithWord() throws {
        // tit-40 on the Pi: inventory with title and year, 8039.6 s against 119 min (12.6 %)
        let title = "Deadpool 2 Super Duper Cut"
        let i = Lookup.apply(T.candidate([119], title: title, year: 2018), on: T.identity(.inventoryTitleYear, actual: 8039.6, title: title, year: 2018),
                                  kind: .movie, duration: 8039.6, durations: [8039.6])
        let l = try #require(i.evidence.first { $0.field == .runtime })
        #expect(l.matches == nil && l.hintCode == "runtime_other_variant")
        #expect(l.hintValues == ["minutes": .whole(15), "percent": .whole(13), "variant": .text("super duper cut")])
        #expect(MCPTools.mismatched(i).isEmpty)
    }

    @Test func variantWordLimits() {
        let evidence = T.identity(.checksum).evidence + [Evidence(field: .title, source: .wikidata, value: .text("Klingenlaeufer"), matches: true)]  // language-check: german-data
        let k = T.candidate([100])
        // without a word up to 8 % as before, with a word up to 25 %; up to 8 % without `variant`
        #expect(Lookup.otherVariant(actual: 6481, expected: 6000, evidence: evidence, candidate: k) == nil)
        #expect(Lookup.otherVariant(actual: 6481, expected: 6000, evidence: evidence, candidate: k, variantWord: "extended")?.values["variant"] == .text("extended"))
        #expect(Lookup.otherVariant(actual: 7500, expected: 6000, evidence: evidence, candidate: k, variantWord: "extended") != nil)
        #expect(Lookup.otherVariant(actual: 7501, expected: 6000, evidence: evidence, candidate: k, variantWord: "extended") == nil)
        #expect(Lookup.otherVariant(actual: 6400, expected: 6000, evidence: evidence, candidate: k, variantWord: "extended")?.values["variant"] == nil)
        // the word does not replace the second piece of evidence
        let withoutSecond = T.identity(.none, title: "Klingenlaeufer Extended").evidence + [Evidence(field: .title, source: .wikidata, value: .text("Klingenlaeufer"), matches: true)]  // language-check: german-data
        #expect(Lookup.otherVariant(actual: 7000, expected: 6000, evidence: withoutSecond, candidate: k, variantWord: "extended") == nil)
    }

    @Test func variantWords() {
        #expect(Lookup.variantWord(["Deadpool 2 Super Duper Cut"]) == "super duper cut")
        #expect(Lookup.variantWord(["Blade Runner (1982) - Director's Cut"]) == "director s cut")
        #expect(Lookup.variantWord(["Das Boot (1981) Langfassung"]) == "langfassung")  // language-check: german-data
        #expect(Lookup.variantWord(["Kingdom of Heaven", "Kingdom of Heaven (2005) Extended Edition"]) == "extended")
        #expect(Lookup.variantWord(["Apocalypse Now Redux"]) == "redux")
        // no word, not even as part of another one
        #expect(Lookup.variantWord(["Final Fantasy", "The Extendables", "Uncutting"]) == nil)
        #expect(Lookup.variantWord(["Dune (1984)"]) == nil)
    }
}
