import Testing
@testable import CineviaProtocol

/// Genre families: table, word rules, other.
@Suite struct GenreFamiliesTests {
    @Test func tableOnlyKnownFamilies() {
        let ids = Set(GenreFamilies.all.map(\.id))
        for (q, f) in GenreFamilies.match {
            #expect(q.hasPrefix("Q") && Int(q.dropFirst()) != nil, "\(q)")
            #expect(f.allSatisfy { ids.contains($0) && $0 != GenreFamilies.miscellaneous }, "\(q): \(f)")
            #expect(f == f.sorted { GenreFamilies.position($0) < GenreFamilies.position($1) }, "\(q) not in the order of all")
        }
        for (w, f) in GenreFamilies.words {
            #expect(w == w.lowercased() && f.allSatisfy(ids.contains), "\(w)")
        }
        #expect(GenreFamilies.all.last?.id == GenreFamilies.miscellaneous && ids.count == GenreFamilies.all.count)
    }

    @Test func tableBeforeWordRule() {
        #expect(GenreFamilies.families(id: "Q1894374", names: ["tech noir"]) == ["science-fiction"])   // the word "noir" would be crime
        #expect(GenreFamilies.families(id: "Q23653", names: ["Anthologieserie"]).isEmpty)
        #expect(GenreFamilies.families(id: "Q1786567", names: ["Krankenhausserie", "medical drama"]) == ["drama"])
    }

    @Test func wordRules() {
        #expect(GenreFamilies.families(id: "Q999999991", names: ["Horrorkomödie", "comedy horror"]) == ["horror", "comedy"])  // language-check: german-data
        #expect(GenreFamilies.families(id: "Q999999992", names: ["Kinderfilm", "children's film"]) == ["family"])
        #expect(GenreFamilies.families(id: "Q999999993", names: ["Polizeiserie", "police procedural"]) == ["crime"])
        #expect(GenreFamilies.families(id: "Q999999994", names: ["Heimatfilm"]).isEmpty)
    }

    @Test func sortWithOther() {
        var memory: [String: [String]] = [:]
        let r = GenreFamilies.sort([("Q2484376", ["Thriller"]), ("Q20442589", ["LGBT-Film"]), ("Q3990883", ["Actionthriller"])], memory: &memory)
        #expect(r.families == ["action", "thriller", "other"] && r.other == ["Q20442589"])
        #expect(memory.count == 3)
        let names = GenreFamilies.names(families: r.families, other: r.other, language: "en") { $0 == "Q20442589" ? "LGBT-related film" : nil }
        #expect(names == ["Action", "Thriller", "LGBT-related film"])
    }

    @Test func findFamily() {
        #expect(GenreFamilies.find("Komödie")?.id == "comedy" && GenreFamilies.find("comedy")?.id == "comedy")  // language-check: german-data
        #expect(GenreFamilies.find("SCIENCE-FICTION")?.id == "science-fiction" && GenreFamilies.find("Science Fiction")?.id == "science-fiction")
        #expect(GenreFamilies.find("Q130232") == nil && GenreFamilies.find("Filmdrama") == nil)
        #expect(GenreFamilies.family("crime")?.name("eng") == "Crime" && GenreFamilies.family("crime")?.name("de-DE") == "Krimi")
    }

    /// The 93 genres from the Pi (tenth run, protocol/reconciliation.md) all have an entry in the table.
    @Test func piGenresInTheTable() {
        let pi = ["Q56064758", "Q343782", "Q1366112", "Q98526245", "Q1786567", "Q20220309", "Q188473", "Q23653", "Q170238", "Q471839",
                  "Q319221", "Q2484376", "Q157394", "Q130232", "Q140472311", "Q7644030", "Q67175872", "Q20443008", "Q200092", "Q468478",
                  "Q1535153", "Q174526", "Q1200678", "Q3990883", "Q19367312", "Q959790", "Q652256", "Q2297927", "Q9335576", "Q1341051",
                  "Q369747", "Q2421031", "Q20656232", "Q11304653", "Q2973181", "Q157443", "Q20442589", "Q185867", "Q17013749", "Q113485322",
                  "Q109733333", "Q5778924", "Q172980", "Q2678111", "Q491158", "Q15898171", "Q104765957", "Q3072049", "Q102429885", "Q859369",
                  "Q645928", "Q622548", "Q31888058", "Q496523", "Q326439", "Q116514801", "Q1033891", "Q1342372", "Q628165", "Q860626",
                  "Q10663882", "Q4235011", "Q1894374", "Q580850", "Q2137852", "Q15858553", "Q20656352", "Q1077883", "Q883179", "Q663106",
                  "Q2642760", "Q16538713", "Q93204", "Q47009776", "Q599558", "Q5442753", "Q1776156", "Q846544", "Q542475", "Q904447",
                  "Q25110269", "Q3745429", "Q7210294", "Q7225114", "Q604725", "Q590103", "Q123291714", "Q21401869", "Q909586", "Q116456802",
                  "Q132803402", "Q1747837", "Q3634883"]
        #expect(pi.count == 93 && Set(pi).count == 93)
        #expect(pi.filter { GenreFamilies.match[$0] == nil } == [])
    }
}

#if canImport(Foundation)
import Foundation

/// protocol/genre-families.md names every Q-ID of the table (otherwise: run scripts/genre-families.py).
@Suite struct GenreFamiliesPageTests {
    @Test func pageCurrent() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../protocol/genre-families.md")
        let page = try String(contentsOf: path, encoding: .utf8)
        let missing = GenreFamilies.match.keys.filter { !page.contains("[\($0)]") }.sorted()
        #expect(missing.isEmpty, "genre-families.md out of date (python3 CineviaProtocol/scripts/genre-families.py): \(missing)")
        #expect(page.contains("(\(GenreFamilies.match.count) genres)"))
    }
}
#endif
