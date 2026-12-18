import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let home = FileManager.default.homeDirectoryForCurrentUser.path

@Suite("Matching: suggestions without network", .timeLimit(.minutes(3)))
struct MatchTests {
    typealias Z = Match

    @Test func namePattern() {
        let a = Z.pattern("Akte X S01E01-E04")   // language-check: german-data
        #expect(a.title == "Akte X" && a.season == 1 && a.episodes == 1...4 && a.episodesText == "S01E01-E04" && !a.shortName)
        let k = Z.pattern("akte-x-s01e01-e04")
        #expect(k.title == "Akte X" && k.season == 1 && k.episodes == 1...4 && k.shortName)
        let g = Z.pattern("game-of-thrones-s03e01-e02")
        #expect(g.title == "Game Of Thrones" && g.season == 3 && g.episodes == 1...2)
        #expect(Z.pattern("Dune (2021)") == .init(title: "Dune", year: 2021))
        #expect(Z.pattern("Blade Runner 2049 (2017)").title == "Blade Runner 2049")
        #expect(Z.pattern("the-game").title == "The Game" && Z.pattern("the-game").shortName)
        #expect(Z.pattern("Mad.Max.Fury.Road").title == "Mad Max Fury Road")
        #expect(Z.pattern("Breaking Bad S02E05").episodes == 5...5 && Z.pattern("Lost 1x03").season == 1)
        #expect(Z.pattern("Series S01E01 - E03").episodes == 1...3)
        #expect(Z.pattern("game-of-thrones-s03").season == 3 && Z.pattern("game-of-thrones-s03").episodes == nil)
        #expect(Z.pattern("S01E01").title == "S01E01" && Z.pattern("1917").title == "1917")
        let lotr = Z.pattern("The Lord of the Rings – The Two Towers (2002) - disc1")
        #expect(lotr.title == "The Lord of the Rings – The Two Towers" && lotr.year == 2002)
        // Suffix after the year in parentheses, with and without a hyphen (server session 57); an episode token stays an episode
        #expect(Z.pattern("Sol Levante (2020) SDR") == .init(title: "Sol Levante", year: 2020))
        #expect(Z.pattern("Sol Levante (2020) - HDR10") == .init(title: "Sol Levante", year: 2020))
        #expect(Z.pattern("Blade Runner (1982) Final Cut") == .init(title: "Blade Runner", year: 1982))
        let show = Z.pattern("Show (2004) S01E01")
        #expect(show.title == "Show (2004)" && show.year == nil && show.season == 1 && show.episodes == 1...1)
        #expect(Z.pattern("Show (2004) S02").season == 2 && Z.pattern("Show (2004) Uncut S01E03").episodes == 3...3)
        #expect(Z.pattern("Film (2001) (2002)") == .init(title: "Film (2001)", year: 2002))
        #expect(Z.pattern("(2012) Extended").title == "(2012) Extended")
        #expect(Z.suggestion(.init(name: "Sol Levante (2020) SDR.mkv")).identity.year == 2020)
        let plex = Z.pattern("The Divide (2011) {tmdb-38541}")
        #expect(plex.title == "The Divide" && plex.year == 2011 && plex.tmdbId == 38541)
        #expect(Z.pattern("Heat [imdbid-tt0113277] (1995)").imdbId == "tt0113277" && Z.pattern("Heat [imdbid-tt0113277] (1995)").year == 1995)
        let v = Z.suggestion(.init(name: "The Divide (2011) {tmdb-38541}.mkv"))
        #expect(v.identity.tmdbId == 38541 && v.identity.title == "The Divide" && Lookup.request(v.identity, kind: v.kind, duration: nil).tmdbId == 38541)
        #expect(Z.stem("Mr. Nobody") == "Mr. Nobody" && Z.stem("Dune (2021).mkv") == "Dune (2021)")
        #expect(Z.similar("Mad Max: Fury Road", "Mad Max Fury Road") && Z.similar("Akte X", "Akte X S01E01-E04"))
        #expect(Z.similar("Die fabelhafte Welt der Amélie", "die-fabelhafte-welt-der-amelie".replacing("-", with: " ")))   // language-check: german-data
        #expect(!Z.similar("Dune", "Dunkirk") && Z.similar("Spider-Man", "Spiderman"))
    }

    /// Inventory list with the legacy German column names (`LegacyV1.inventoryHeader` maps them).
    static let csv = [
        "\u{FEFF}kurzname;titel;format;gesichert_am;abbild_gb;abbild_sektoren;ziel_medium;sha256;gebrannt_am",   // language-check: german-data
        "dune;Dune (2021);Blu-ray;2026-10-01;48,2;1;M-Disc;ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789;",
        "the-game;The Game (1997);DVD;;;;;;",
        "akte-x-s01e01-e04;Akte X S01E01-E04;DVD;;;;;;",
        #"quote;"Red; White ""and"" Blue (2001)";DVD"#,
        ";without short name;DVD",
    ].joined(separator: "\n")

    @Test func inventoryList() throws {
        let b = try Z.Inventory.readFile(text: Self.csv)
        #expect(b.items.count == 4)
        #expect(b.items[3].title == "Red; White \"and\" Blue (2001)")
        #expect(b.item(stem: "dune", folder: "archive")?.over == "short_name")
        #expect(b.item(stem: "disc_image", folder: "the-game")?.0.title == "The Game (1997)")
        #expect(b.item(stem: "Akte X S01E01-E04", folder: nil)?.over == "title")
        #expect(b.item(stem: "Unknown", folder: nil) == nil)
        #expect(throws: MatchError.self) { try Z.Inventory.readFile(text: "name;titel\na;b") }   // language-check: german-data
    }

    @Test func suggestionFromInventoryAndChecksum() throws {
        let b = try Z.Inventory.readFile(text: Self.csv)
        let v = Z.suggestion(.init(name: "dune.img", folder: "dune", existing: b, duration: 9356,
                                  checksum: "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"))
        let i = v.identity
        #expect(v.kind == .movie && i.title == "Dune" && i.year == 2021 && i.origin == .existing && i.status == .suggestion)
        #expect(i.evidence.contains { $0.field == .title && $0.source == .existing && $0.matches == true })
        #expect(i.evidence.contains { $0.field == .discId && $0.matches == true })
        #expect(i.evidence.contains { $0.field == .runtime && $0.value == .number(9356) })
        #expect(v.trust == 0.95)   // without confirmation at most 0.95
        // a wrong checksum lowers the trust, the suggestion stays
        let f = Z.suggestion(.init(name: "dune.img", folder: "dune", existing: b, checksum: String(repeating: "0", count: 64)))
        #expect(f.trust < v.trust && f.identity.evidence.contains { $0.field == .discId && $0.matches == false })
    }

    @Test func onlyFilename() {
        let v = Z.suggestion(.init(name: "Mad Max Fury Road (2015).mkv", duration: 7223.384))
        #expect(v.identity.title == "Mad Max Fury Road" && v.identity.year == 2015)
        // The file name alone is not a suggestion (trust 0.35)
        #expect(v.identity.status == .open && v.trust == 0.35 && v.identity.origin == .filename)
        // previous identity from the file name: same evidence except the runtime
        #expect(v.identity.evidence.filter { $0.field != .runtime } == Catalog.identity(fromFilename: "Mad Max Fury Road (2015).mkv").evidence)
    }

    static func seriesDisc() -> TechnicalReader.DiscHint {
        // DVD: menu snippets, four episodes, a "play all" runs over 90 min and is dropped
        .init(label: "AKTE_X_S1_D1", pieces: [
            .init(name: "title-1", duration: 30), .init(name: "title-2", duration: 2776.9), .init(name: "title-3", duration: 2710.2),
            .init(name: "title-4", duration: 2742), .init(name: "title-5", duration: 2690.5), .init(name: "title-6", duration: 10919.6),
            .init(name: "title-7", duration: 2776.9),   // copy of title-2 (without content info: same runtime)
        ], main: "title-6")
    }

    @Test func seriesInEpisodes() throws {
        let b = try Z.Inventory.readFile(text: Self.csv)
        let v = Z.suggestion(.init(name: "Akte X S01E01-E04.iso", existing: b, disc: Self.seriesDisc()))
        #expect(v.kind == .episode && v.episodes.map(\.playlist) == ["title-2", "title-3", "title-4", "title-5"] && v.episodes.map(\.episode) == [1, 2, 3, 4])
        let f3 = Z.episodesIdentity(v, v.episodes[2], index: 2)
        #expect(f3.title == "Akte X S01E03" && f3.series == SeriesReference(title: "Akte X", season: 1, episode: 3) && f3.status == .suggestion)
        #expect(f3.evidence.contains { $0.field == .episode && $0.source == .disc && $0.value == .text("part 3, title-4") })
        #expect(f3.evidence.contains { $0.field == .runtime && $0.value == .number(2742) })
        // label "AKTE_X_S1_D1" is not counter-evidence
        #expect(!f3.evidence.contains { $0.matches == false })

        // count does not match (three pieces for four episodes): one title with a note
        var d = Self.seriesDisc()
        d.pieces.removeAll { $0.name == "title-5" }
        let e = Z.suggestion(.init(name: "akte-x-s01e01-e04.img", disc: d))
        #expect(e.episodes.isEmpty && e.kind == .episode && e.identity.title == "Akte X S01E01-E04" && e.identity.series?.episode == 1)
        // Dr. House S01E05-E08: two episodes of equal length (0:42:06), but different content
        let house = TechnicalReader.DiscHint(label: "DR_HOUSE_S01E05_E08", pieces: [
            .init(name: "title-1", duration: 10100, content: "1:8058658816"), .init(name: "title-2", duration: 2531, content: "1:2028244992"),
            .init(name: "title-3", duration: 2517, content: "1:2016014336"), .init(name: "title-4", duration: 2526, content: "1:2007027712"),
            .init(name: "title-5", duration: 2526, content: "1:2007371776")], main: "title-1")
        let h = Z.suggestion(.init(name: "Dr. House S01E05-E08.iso", disc: house))
        #expect(h.episodes.map(\.playlist) == ["title-2", "title-3", "title-4", "title-5"] && h.episodes.map(\.episode) == [5, 6, 7, 8])
        #expect(Z.suggestion(.init(name: "Game of Thrones S01E02.mkv")).identity.title == "Game of Thrones S01E02")
        #expect(e.identity.evidence.contains { $0.field == .note })
    }

    @Test func discTitleInsteadOfShortName() {
        let d = TechnicalReader.DiscHint(label: "BDROM", metaTitle: ["eng": "The Loved Ones"], pieces: [], main: nil)
        let v = Z.suggestion(.init(name: "the-loved-ones.img", disc: d))
        #expect(v.identity.title == "The Loved Ones" && v.identity.origin == .disc && v.identity.status == .suggestion)
        #expect(!v.identity.evidence.contains { $0.value == .text("BDROM") })
        // against a real file name the disc title is only a comparison
        let w = Z.suggestion(.init(name: "Dune (2021).img", disc: .init(label: "DUNE", metaTitle: ["ger": "Dune"])))
        #expect(w.identity.origin == .filename && w.identity.evidence.filter { $0.field == .discTitle }.allSatisfy { $0.matches == true })
        #expect(TechnicalReader.metaName("<di:discinfo><di:title><di:name>Fast &amp; Furious</di:name></di:title>") == "Fast & Furious")
    }

    @Test func trust() {
        var i = Identity(title: "X", status: .open, evidence: [Evidence(field: .title, source: .filename, value: .text("X"), matches: nil)])
        #expect(Z.trust(i) == 0.3)
        i.evidence.append(Evidence(field: .title, source: .wikidata, value: .text("X"), comparisonSource: .filename, comparisonValue: .text("X"), matches: true))
        i.year = 2000
        #expect(Z.trust(i) == 0.75)
        i.evidence.append(Evidence(field: .runtime, source: .disc, value: .number(100), comparisonSource: .wikidata, comparisonValue: .number(6000), matches: false))
        #expect(Z.trust(i) == 0.5)
        i.status = .confirmed
        #expect(Z.trust(i) == 1)
    }

    /// Real disc image: label and pieces; bdmt if the disc has any.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: home + "/Testdaten/the-loved-ones.img")))
    func realDiscImage() async throws {
        let p = home + "/Testdaten/the-loved-ones.img"
        let size = try FileManager.default.attributesOfItem(atPath: p)[.size] as! UInt64
        let d = try #require(try await TechnicalReader.readInto(path: p, size: size).disc)
        #expect(!d.pieces.isEmpty && d.main == "00002.mpls")
        print("the-loved-ones Disc:", d.label, d.metaTitle, d.pieces.count)
        let v = Z.suggestion(.init(name: "the-loved-ones.img", folder: "the-loved-ones", disc: d))
        print("Suggestion:", v.identity.title, v.identity.status.rawValue, v.trust)
        #expect(v.identity.title.lowercased() == "the loved ones")
    }

    /// Scan with inventory list and follow-up of old titles (without real media: tech empty).
    @Test func catalogWithInventory() async throws {
        try await withTempDirectory { v in
            let q = v + "/archive"
            try writeFile(q + "/the-game/the-game.img", [1, 2, 3])
            try writeFile(q + "/Unknown (1999).mkv", [4])
            let k = try Catalog(path: v + "/k.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            var t = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            #expect(t.map(\.title).sorted() == ["The Game", "Unknown"] && t.allSatisfy { $0.status == .open })
            // inventory list added later: follow up once, nothing more the second time
            k.existing = try Z.Inventory.readFile(text: Self.csv)
            #expect(try await k.matchFollowUp() == 1)
            #expect(try await k.matchFollowUp() == 0)
            t = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            let g = try #require(t.first { $0.title == "The Game" })
            #expect(g.year == 1997 && g.status == .suggestion)
            // a new file gets the suggestion right away during the scan
            try writeFile(q + "/dune/dune.img", [5])
            try await k.ingest(Catalog.sources(off: [q]))
            t = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            #expect(t.contains { $0.title == "Dune" && $0.year == 2021 && $0.status == .suggestion })
        }
    }

    /// Blu-ray series from the Pi (09.11.2026, open issue 35): bonus material and second playlists beside the episodes.
    @Test func episodesBesideBonuses() {
        typealias St = TechnicalReader.DiscHint.Piece
        func st(_ name: String, _ parts: [(String, Int)]) -> St {
            St(name: name, duration: Double(parts.reduce(0) { $0 + $1.1 }),
               content: parts.map { "\($0.0)@0-\($0.1 * 45_000)" }.joined(separator: ","))
        }
        func names(_ s: [St], _ n: Int) -> [String]? {
            Match.episodesMatch(.init(label: "X", pieces: s), count: n)?.map(\.name)
        }
        // GoT S01E01-E02: bonus collection of many short clips
        #expect(names([st("00285.mpls", Array(repeating: ("01054", 100), count: 18)), st("00800.mpls", [("01018", 3697)]),
                       st("00801.mpls", [("00002", 3317)])], 2) == ["00800.mpls", "00801.mpls"])
        // GoT S06E01-E03: 01800 plays the same clip as 00800
        #expect(names([st("00800.mpls", [("00045", 3002)]), st("00801.mpls", [("00074", 3222)]), st("00802.mpls", [("01078", 3132)]),
                       st("01800.mpls", [("00045", 3004)])], 3) == ["00800.mpls", "00801.mpls", "00802.mpls"])
        // AHS S03E09-E13: 16-minute bonus
        #expect(names([st("00452.mpls", [("00617", 976)])] + (0..<5).map { st("0080\($0).mpls", [("0060\($0)", 2600 + $0 * 60)]) }, 5)
                == (0..<5).map { "0080\($0).mpls" })
        // GoT S05E09-E10: making-ofs as single clips, also consecutive; the longer block wins
        #expect(names([st("00270.mpls", [("00077", 1562)]), st("00272.mpls", [("00079", 1774)]), st("00315.mpls", [("00155", 1228)]),
                       st("00380.mpls", [("00153", 1094)]), st("00381.mpls", [("00154", 1320)]), st("00808.mpls", [("00045", 3143)]),
                       st("00809.mpls", [("00074", 3615)])], 2) == ["00808.mpls", "00809.mpls"])
        // without a block and ambiguous: nothing
        #expect(names([st("00100.mpls", [("1", 3000)]), st("00300.mpls", [("2", 3000)]), st("00500.mpls", [("3", 3000)])], 2) == nil)
    }
}
