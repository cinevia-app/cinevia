import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Server session 59 (owner 2026-11-13): runtime lookup (a) all values of P2047, compared with the nearest one;
/// (b) up to 8 % longer with a second piece of evidence (checksum, or title and year from the inventory list, disc label)
/// a neutral piece of evidence with hint `runtime_other_variant` instead of `matches: false`.
///
/// Reproduced from the copy of the Pi catalog of 11-12 (30 titles `suggestion_mismatched`, 30 of them with runtime
/// counter-evidence): file runtimes and all P2047 values from the cached Wikidata responses; titles replaced.
@Suite("Lookup: runtime with several values and another variant", .timeLimit(.minutes(3)))
struct LookupRuntimeTests {
    typealias K = Lookup.Candidate

    enum Second { case none, inventoryTitleYear, checksum, label }
    enum Expected: Equatable { case matches(Double), hint(Double, minutes: Int, percent: Int), mismatched(Double) }

    struct Case: CustomStringConvertible {
        var pi: String
        var actual: Double
        var minutes: [Double]
        var second: Second
        var expected: Expected
        /// PAL DVD (25 frames/s): the file runs 4 % faster than the theatrical runtime (server session 60).
        var pal = false
        var description: String { pi }
    }

    /// Inventory list with title and year; depending on the case also the disc checksum or disc label (as on the Pi:
    /// MKV with title and year, disc images with checksum and label). `actual`: runtime evidence of the file without
    /// comparison, as the scan creates it.
    static func identity(_ second: Second, actual: Double? = nil, title: String = "Blade Runner", year: Int = 1982) -> Identity {
        let sum = String(repeating: "cd", count: 32)
        var b = [Evidence(field: .title, source: .filename, value: .text(title), matches: nil)]
        if second != .none {
            b.append(Evidence(field: .title, source: .existing, value: .text(title), comparisonSource: .filename,
                           comparisonValue: .text(Match.normal(title)), matches: true))
        }
        if second == .inventoryTitleYear { b.append(Evidence(field: .year, source: .existing, value: .whole(year), matches: nil)) }
        if second == .checksum {
            b.append(Evidence(field: .discId, source: .existing, value: .text(sum), comparisonSource: .disc, comparisonValue: .text(sum), matches: true))
        }
        if second == .label {
            b.append(Evidence(field: .discTitle, source: .disc, value: .text(title.uppercased().replacing(" ", with: "_")),
                           comparisonSource: .filename, comparisonValue: .text(title), matches: true))
        }
        if let actual { b.append(Evidence(field: .runtime, source: .disc, value: .number((actual * 10).rounded() / 10), matches: nil)) }
        return Identity(title: title, year: year, status: .suggestion, evidence: b, origin: second == .none ? .filename : .existing)
    }

    static func candidate(_ minutes: [Double], title: String = "Blade Runner", year: Int = 1982) -> K {
        var k = K(source: .wikidata, wikidataId: "Q9001", title: title, year: year, duration: minutes.first.map { $0 * 60 }, series: false)
        if minutes.count > 1 { k.durations = minutes.map { $0 * 60 } }
        return k
    }

    /// The 13 cases from list 58 item 5 (MKV and disc image each, where the Pi has both) and those that stay mismatched.
    static let cases: [Case] = [
        // (a) another runtime at Wikidata matches
        Case(pi: "tit-29 (MKV)", actual: 7056.9, minutes: [112, 116], second: .inventoryTitleYear, expected: .matches(6960)),
        Case(pi: "tit-300 (disc image)", actual: 7056.8, minutes: [112, 116], second: .checksum, expected: .matches(6960)),
        Case(pi: "tit-221 (MKV)", actual: 8087.4, minutes: [130, 134], second: .inventoryTitleYear, expected: .matches(8040)),
        Case(pi: "tit-446 (disc image)", actual: 8087.4, minutes: [130, 134], second: .checksum, expected: .matches(8040)),
        Case(pi: "tit-391 (disc image, shorter than the first value)", actual: 10177.2, minutes: [182, 169], second: .checksum, expected: .matches(10140)),
        // (b) up to 8 % longer, second piece of evidence
        Case(pi: "tit-188", actual: 5590.9, minutes: [88], second: .inventoryTitleYear, expected: .hint(5280, minutes: 5, percent: 6)),
        Case(pi: "tit-216", actual: 8469.9, minutes: [131], second: .inventoryTitleYear, expected: .hint(7860, minutes: 10, percent: 8)),
        Case(pi: "tit-218", actual: 5960.1, minutes: [95], second: .inventoryTitleYear, expected: .hint(5700, minutes: 4, percent: 5)),
        Case(pi: "tit-219 (MKV)", actual: 7484.7, minutes: [121], second: .inventoryTitleYear, expected: .hint(7260, minutes: 4, percent: 3)),
        Case(pi: "tit-269 (disc image)", actual: 7484.7, minutes: [121], second: .checksum, expected: .hint(7260, minutes: 4, percent: 3)),
        Case(pi: "tit-225 (MKV, nearest of two values)", actual: 7641.6, minutes: [122, 124], second: .inventoryTitleYear,
             expected: .hint(7440, minutes: 3, percent: 3)),
        Case(pi: "tit-356 (disc image)", actual: 7641.6, minutes: [122, 124], second: .label, expected: .hint(7440, minutes: 3, percent: 3)),
        Case(pi: "tit-228 (MKV)", actual: 8170.9, minutes: [133], second: .inventoryTitleYear, expected: .hint(7980, minutes: 3, percent: 2)),
        Case(pi: "tit-477 (disc image)", actual: 8170.9, minutes: [133], second: .checksum, expected: .hint(7980, minutes: 3, percent: 2)),
        Case(pi: "tit-262", actual: 7383.7, minutes: [116], second: .inventoryTitleYear, expected: .hint(6960, minutes: 7, percent: 6)),
        // stay mismatched: more than 8 % longer, shorter, half a disc, wrong namesake, without second evidence
        Case(pi: "tit-40 (Super Duper Cut, 12.6 %)", actual: 8039.6, minutes: [119], second: .inventoryTitleYear, expected: .mismatched(7140)),
        Case(pi: "tit-255 (shorter)", actual: 6527.6, minutes: [113], second: .inventoryTitleYear, expected: .mismatched(6780)),
        Case(pi: "tit-261 (shorter)", actual: 5660.7, minutes: [106], second: .inventoryTitleYear, expected: .mismatched(6360)),
        // Session 59 had reproduced tit-248 without PAL and counted it as mismatched "one of two discs"; it is the
        // theatrical cut as a PAL DVD (720x576, 25 frames/s): 179 min * 24/25 is 24 s off the file (server session 60)
        Case(pi: "tit-248 (theatrical cut, PAL)", actual: 10324.5, minutes: [235, 179, 223], second: .inventoryTitleYear, expected: .matches(10740), pal: true),
        // one of two discs of the Extended Edition (PAL): stays mismatched, only both together make 228 min * 24/25
        Case(pi: "tit-244 (disc 1 of 2, PAL)", actual: 6078.8, minutes: [178, 208, 228], second: .inventoryTitleYear, expected: .mismatched(10680), pal: true),
        Case(pi: "tit-90 (wrong namesake)", actual: 3124.8, minutes: [139], second: .label, expected: .mismatched(8340)),
        Case(pi: "tit-188 without inventory", actual: 5590.9, minutes: [88], second: .none, expected: .mismatched(5280)),
    ]

    @Test(arguments: cases) func piCase(_ f: Case) throws {
        let i = Lookup.apply(Self.candidate(f.minutes), on: Self.identity(f.second, actual: f.actual), kind: .movie, duration: f.actual, pal: f.pal,
                                  durations: [f.actual])
        let l = i.evidence.filter { $0.field == .runtime }
        try #require(l.count == 1, "\(l)")
        let b = l[0]
        #expect(b.comparisonSource == .wikidata && b.tolerance == 180)
        switch f.expected {
        case let .matches(expected):
            #expect(b.matches == true && b.comparisonValue == .number(expected) && b.hintCode == nil)
            #expect(i.runtimeExpected == expected)
        case let .hint(expected, minutes, percent):
            #expect(b.matches == nil && b.comparisonValue == .number(expected) && b.hintCode == "runtime_other_variant")
            #expect(b.hintValues == ["minutes": .whole(minutes), "percent": .whole(percent)])
            #expect(b.hint == "Different variant possible: the file runs \(minutes) min (\(percent) %) longer")
            #expect(MCPTools.mismatched(i).isEmpty)
        case let .mismatched(expected):
            #expect(b.matches == false && b.comparisonValue == .number(expected) && b.hintCode == nil)
        }
        // applied twice: the same (the hint is created anew, it does not stick from the previous run)
        #expect(Lookup.apply(Self.candidate(f.minutes), on: i, kind: .movie, duration: f.actual, pal: f.pal, durations: [f.actual]) == i)
    }

    @Test func countLikeAtPi() {
        // Of the 22 reproduced cases: 6 match via (a) (tit-248 with PAL among them), 10 become hint (b), 6 stay
        // mismatched (including the partial disc tit-244)
        var a = 0, b = 0, u = 0
        for f in Self.cases {
            switch f.expected { case .matches: a += 1; case .hint: b += 1; case .mismatched: u += 1 }
        }
        #expect((a, b, u) == (6, 10, 6))
    }

    @Test func conflictingYearPreventsHint() {
        // Inventory and disc match, but the candidate is a work from another year: no second evidence for this work
        let i = Lookup.apply(Self.candidate([88], year: 1990), on: Self.identity(.checksum), kind: .movie, duration: 5590.9, durations: [5590.9])
        #expect(i.evidence.contains { $0.field == .runtime && $0.matches == false && $0.hintCode == nil })
        // Candidate title does not match (namesake): likewise
        let j = Lookup.apply(Self.candidate([88], title: "Something else"), on: Self.identity(.checksum), kind: .movie, duration: 5590.9, durations: [5590.9])
        #expect(j.evidence.contains { $0.field == .runtime && $0.matches == false })
        // Year from the inventory list without a title comparison against the inventory: title and year only count together
        var withoutTitle = Self.identity(.inventoryTitleYear)
        withoutTitle.evidence.removeAll { $0.field == .title && $0.source == .existing }
        let k = Lookup.apply(Self.candidate([88]), on: withoutTitle, kind: .movie, duration: 5590.9, durations: [5590.9])
        #expect(k.evidence.contains { $0.field == .runtime && $0.matches == false })
    }

    @Test func limits() {
        let evidence = Self.identity(.checksum).evidence + [Evidence(field: .title, source: .wikidata, value: .text("Blade Runner"), matches: true)]
        let k = Self.candidate([100])
        // 3 minutes matches anyway; just above, a hint; exactly 8 % still does, above it not
        #expect(Lookup.otherVariant(actual: 6180, expected: 6000, evidence: evidence, candidate: k) == nil)
        #expect(Lookup.otherVariant(actual: 6181, expected: 6000, evidence: evidence, candidate: k)?.code == "runtime_other_variant")
        #expect(Lookup.otherVariant(actual: 6480, expected: 6000, evidence: evidence, candidate: k) != nil)
        #expect(Lookup.otherVariant(actual: 6481, expected: 6000, evidence: evidence, candidate: k) == nil)
        #expect(Lookup.otherVariant(actual: 5700, expected: 6000, evidence: evidence, candidate: k) == nil)
    }

    @Test func nextDuration() {
        var k = Self.candidate([130, 134])
        #expect(Lookup.nextDuration(k, actual: 8087.4, pal: false) == 8040)
        #expect(Lookup.nextDuration(k, actual: 7700, pal: false) == 7800)
        // PAL: the first matching one counts, also via 24/25
        #expect(Lookup.nextDuration(k, actual: 7745, pal: true) == 7800)
        k.duration = nil
        k.durations = nil
        #expect(Lookup.nextDuration(k, actual: 7745, pal: false) == nil)
        // TMDB replaces `duration`, the Wikidata values stay in the comparison
        var t = Self.candidate([130, 134])
        t.duration = 7920
        #expect(Lookup.nextDuration(t, actual: 8200, pal: false) == 8040 && Lookup.nextDuration(t, actual: 7900, pal: false) == 7920)
    }

    @Test func pointsAndReasonsWithTheNextRuntime() {
        let a = Lookup.Request(title: "Blade Runner", year: 1982, series: false, duration: 8087.4)
        let two = Self.candidate([130, 134]), one = Self.candidate([130])
        #expect(Lookup.points(one, a) == 0.8 && Lookup.points(two, a) == 1)
        #expect(Lookup.reasons(two, a).map(\.code).contains("candidate_runtime_matches"))
        #expect(Lookup.reasons(two, a).first { $0.code == "candidate_runtime_matches" }?.values["minutes"] == .whole(134))
    }

    @Test func sparqlDeliversAllRuntimes() throws {
        func line(_ q: String, _ duration: String, type: String = "Q11424") -> String {
            """
            {"item":{"type":"uri","value":"http://www.wikidata.org/entity/\(q)"},"itemLabel":{"type":"literal","value":"Film \(q)"},
             "type":{"type":"uri","value":"http://www.wikidata.org/entity/\(type)"},
             "duration":{"type":"literal","value":"\(duration)"}}
            """
        }
        // Rows come several times (cross product with aliases): each value once, in the order of the response
        let json = "{\"results\":{\"bindings\":[" + [line("Q1", "130"), line("Q1", "134"), line("Q1", "130"), line("Q2", "95"), line("Q2", "95")]
            .joined(separator: ",") + "]}}"
        let k = try Lookup.candidates(sparql: json)
        #expect(k.count == 2)
        #expect(k[0].duration == 7800 && k[0].durations == [7800, 8040])
        #expect(k[1].duration == 5700 && k[1].durations == nil)
    }

    @Test func evidenceWithHintAsJSON() throws {
        let b = Evidence(field: .runtime, source: .disc, value: .number(5590.9), comparisonSource: .wikidata, comparisonValue: .whole(5280),
                      tolerance: 180, matches: nil, hint: Message("runtime_other_variant", ["minutes": .whole(5), "percent": .whole(6)]))
        let text = String(decoding: try JSONEncoder().encode(b), as: UTF8.self)
        #expect(text.contains("\"hint_code\":\"runtime_other_variant\"") && text.contains("\"hint_values\""))
        #expect(try JSONDecoder().decode(Evidence.self, from: Data(text.utf8)) == b)
        // old evidence without a hint reads as before, and evidence without a hint writes none
        let old = try JSONDecoder().decode(Evidence.self, from: Data(#"{"field":"runtime","source":"disc","value":1,"matches":true}"#.utf8))
        #expect(old.hint == nil && old.hintCode == nil)
        #expect(!String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("hint"))
    }

    /// Candidates from the cache of an earlier version (without `durations`) still read.
    @Test func alterCandidateWithoutDurations() throws {
        let old = #"{"source":"wikidata","wikidataId":"Q1","title":"X","duration":7800,"series":false,"points":0.9}"#
        let k = try JSONDecoder().decode(K.self, from: Data(old.utf8))
        #expect(k.durations == nil && k.duration == 7800)
    }
}
