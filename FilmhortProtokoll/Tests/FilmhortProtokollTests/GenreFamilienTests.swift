import Testing
@testable import FilmhortProtokoll

/// Genre-Familien: Tabelle, Wortregeln, Sonstiges.
@Suite struct GenreFamilienTests {
    @Test func tabelleNurBekannteFamilien() {
        let ids = Set(GenreFamilien.alle.map(\.id))
        for (q, f) in GenreFamilien.zuordnung {
            #expect(q.hasPrefix("Q") && Int(q.dropFirst()) != nil, "\(q)")
            #expect(f.allSatisfy { ids.contains($0) && $0 != GenreFamilien.sonstiges }, "\(q): \(f)")
            #expect(f == f.sorted { GenreFamilien.position($0) < GenreFamilien.position($1) }, "\(q) nicht in der Reihenfolge von alle")
        }
        for (w, f) in GenreFamilien.woerter {
            #expect(w == w.lowercased() && f.allSatisfy(ids.contains), "\(w)")
        }
        #expect(GenreFamilien.alle.last?.id == GenreFamilien.sonstiges && ids.count == GenreFamilien.alle.count)
    }

    @Test func tabelleVorWortregel() {
        #expect(GenreFamilien.familien(id: "Q1894374", namen: ["tech noir"]) == ["science-fiction"])   // Wort "noir" waere Krimi
        #expect(GenreFamilien.familien(id: "Q23653", namen: ["Anthologieserie"]).isEmpty)
        #expect(GenreFamilien.familien(id: "Q1786567", namen: ["Krankenhausserie", "medical drama"]) == ["drama"])
    }

    @Test func wortregeln() {
        #expect(GenreFamilien.familien(id: "Q999999991", namen: ["Horrorkomödie", "comedy horror"]) == ["horror", "komoedie"])
        #expect(GenreFamilien.familien(id: "Q999999992", namen: ["Kinderfilm", "children's film"]) == ["familie"])
        #expect(GenreFamilien.familien(id: "Q999999993", namen: ["Polizeiserie", "police procedural"]) == ["krimi"])
        #expect(GenreFamilien.familien(id: "Q999999994", namen: ["Heimatfilm"]).isEmpty)
    }

    @Test func ordnenMitSonstiges() {
        var speicher: [String: [String]] = [:]
        let r = GenreFamilien.ordne([("Q2484376", ["Thriller"]), ("Q20442589", ["LGBT-Film"]), ("Q3990883", ["Actionthriller"])], speicher: &speicher)
        #expect(r.familien == ["action", "thriller", "sonstiges"] && r.sonstige == ["Q20442589"])
        #expect(speicher.count == 3)
        let namen = GenreFamilien.namen(familien: r.familien, sonstige: r.sonstige, sprache: "en") { $0 == "Q20442589" ? "LGBT-related film" : nil }
        #expect(namen == ["Action", "Thriller", "LGBT-related film"])
    }

    @Test func findeFamilie() {
        #expect(GenreFamilien.finde("Komödie")?.id == "komoedie" && GenreFamilien.finde("comedy")?.id == "komoedie")
        #expect(GenreFamilien.finde("SCIENCE-FICTION")?.id == "science-fiction" && GenreFamilien.finde("Science Fiction")?.id == "science-fiction")
        #expect(GenreFamilien.finde("Q130232") == nil && GenreFamilien.finde("Filmdrama") == nil)
        #expect(GenreFamilien.familie("krimi")?.name("eng") == "Crime" && GenreFamilien.familie("krimi")?.name("de-DE") == "Krimi")
    }

    /// Die 93 Genres vom Pi (zehnter Lauf, protokoll/abgleich.md) haben alle einen Eintrag in der Tabelle.
    @Test func piGenresInDerTabelle() {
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
        #expect(pi.filter { GenreFamilien.zuordnung[$0] == nil } == [])
    }
}

#if canImport(Foundation)
import Foundation

/// protokoll/genre-familien.md nennt jede Q-ID der Tabelle (sonst: scripts/genre-familien.py laufen lassen).
@Suite struct GenreFamilienSeiteTests {
    @Test func seiteAktuell() throws {
        let pfad = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../protokoll/genre-familien.md")
        let seite = try String(contentsOf: pfad, encoding: .utf8)
        let fehlt = GenreFamilien.zuordnung.keys.filter { !seite.contains("[\($0)]") }.sorted()
        #expect(fehlt.isEmpty, "genre-familien.md veraltet (python3 FilmhortProtokoll/scripts/genre-familien.py): \(fehlt)")
        #expect(seite.contains("(\(GenreFamilien.zuordnung.count) Genres)"))
    }
}
#endif
