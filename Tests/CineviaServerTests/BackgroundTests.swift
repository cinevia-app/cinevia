import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Backdrop images (server session 12): TMDB backdrop and Wikidata P18 when landscape.
@Suite("Backdrop images", .timeLimit(.minutes(3)))
struct BackgroundTests {
    static func png(_ width: Int, _ height: Int) -> [UInt8] {
        func be32(_ x: Int) -> [UInt8] { [UInt8(x >> 24 & 0xFF), UInt8(x >> 16 & 0xFF), UInt8(x >> 8 & 0xFF), UInt8(x & 0xFF)] }
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8) + be32(width) + be32(height) + [8, 2, 0, 0, 0]
    }

    /// SOI, APP0 (JFIF, 16 bytes), SOF2 (progressive) with height before width.
    static func jpeg(_ width: Int, _ height: Int) -> [UInt8] {
        [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
            + [0xFF, 0xC2, 0x00, 0x11, 0x08, UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8), UInt8(width & 0xFF), 3]
            + [UInt8](repeating: 0, count: 9) + [0xFF, 0xD9]
    }

    @Test func dimensions() {
        #expect(ImageDimensions.dimensions(Self.png(1920, 1080))! == (1920, 1080))
        #expect(ImageDimensions.dimensions(Self.jpeg(1280, 853))! == (1280, 853))
        // VP8X: width-1 and height-1 as 24 bits
        let webp: [UInt8] = Array("RIFF".utf8) + [30, 0, 0, 0] + Array("WEBPVP8X".utf8) + [10, 0, 0, 0, 0, 0, 0, 0]
            + [0x7F, 0x07, 0x00, 0x37, 0x04, 0x00] + [0, 0]
        #expect(ImageDimensions.dimensions(webp)! == (1920, 1080))
        #expect(ImageDimensions.landscape(Self.png(1600, 900)))
        #expect(ImageDimensions.landscape(Self.jpeg(800, 600)))        // 4:3 just about
        #expect(!ImageDimensions.landscape(Self.png(1000, 800)))       // 5:4 not
        #expect(!ImageDimensions.landscape(Self.jpeg(600, 900)))
        #expect(ImageDimensions.portrait(Self.jpeg(600, 900)) && !ImageDimensions.portrait(Self.png(500, 500)) && !ImageDimensions.portrait(Self.jpeg(500, 375)))
        #expect(ImageDimensions.dimensions([0x89, 0x50, 0x4E, 0x47]) == nil)
        #expect(ImageDimensions.dimensions(Array("<svg/>".utf8)) == nil)
    }

    @Test func candidates() throws {
        let json = #"{"results":{"bindings":[{"item":{"value":"http://www.wikidata.org/entity/Q1"},"itemLabel":{"value":"One"},"type":{"value":"http://www.wikidata.org/entity/Q11424"},"poster":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Poster.jpg"},"image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Scene.jpg"}}]}}"#
        let k = try #require(try Lookup.candidates(sparql: json).first)
        #expect(k.poster == "https://commons.wikimedia.org/wiki/Special:FilePath/Poster.jpg?width=500")
        #expect(k.backdrop == "https://commons.wikimedia.org/wiki/Special:FilePath/Scene.jpg?width=1280")
        let t = Lookup.TMDBHit(id: 603, title: "Matrix", poster_path: "/p.jpg", backdrop_path: "/b.jpg")
        #expect(Lookup.tmdbCandidate(t, series: false).backdrop == "https://image.tmdb.org/t/p/w1280/b.jpg")
    }

    /// Full run: a landscape Commons image becomes the backdrop (no longer the poster), a portrait one the poster;
    /// episodes inherit the backdrop of their series, the series list names it.
    @Test func inCatalog() async throws {
        try await withTempDirectory { v in
            let q = v + "/movies"
            try writeFile(q + "/Wide (2001).mkv", [1])
            try writeFile(q + "/Tall (2002).mkv", [2])
            try writeFile(q + "/folge1.mkv", [3]) // language-check: german-data
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [q]))
            func number(_ s: String) throws -> Int64 {
                let t = try #require(try k.titleSearch(search: s, status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
                return try #require(AccessGrant.number(t.id, prefix: "tit-"))
            }
            let landscape = try number("wide"), high = try number("tall"), episode = try number("folge1") // language-check: german-data
            _ = try k.identityChange(landscape, IdentityChange(wikidataId: .set("Q901")), ifEqual: nil, from: "test", now: 1)
            _ = try k.identityChange(high, IdentityChange(wikidataId: .set("Q902")), ifEqual: nil, from: "test", now: 1)
            let b = SeriesReference(wikidataId: "Q903", title: "Series", season: 1, episode: 1)
            _ = try k.identityChange(episode, IdentityChange(kind: .episode, series: .set(b)), ifEqual: nil, from: "test", now: 1)
            func response(_ q: String, type: String = "Q11424", image: String) -> Fetch.Response {
                .init(status: 200, type: "application/sparql-results+json", body: Array("""
                    {"results":{"bindings":[{"item":{"value":"http://www.wikidata.org/entity/\(q)"},"itemLabel":{"value":"\(q)"},
                     "type":{"value":"http://www.wikidata.org/entity/\(type)"},"image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/\(image)"}}]}}
                    """.utf8))
            }
            let store = try Store(directory: v)
            let network = NetworkFallback([("FilePath/Wide.png", .init(status: 200, type: "image/png", body: Self.png(1600, 900))),
                                   ("FilePath/Tall.png", .init(status: 200, type: "image/png", body: Self.png(600, 900))),
                                   ("FilePath/Series.png", .init(status: 200, type: "image/png", body: Self.png(1280, 720))),
                                   // since version 13 an image from P18 is assessed: Commons calls all three a poster
                                   ("w/api.php", .init(status: 200, type: "application/json", body: Array(ImageVerdictTests.specs("Film posters", "x").utf8))),
                                   ("wd%3AQ901", response("Q901", image: "Wide.png")), ("wd%3AQ902", response("Q902", image: "Tall.png")),
                                   ("wd%3AQ903", response("Q903", type: "Q5398426", image: "Series.png")),
                                   ("query.wikidata.org", .init(status: 200, body: Array(#"{"results":{"bindings":[]}}"#.utf8)))])
            store.fetcher = network.fetcher()
            let erg = await k.lookUp(Lookup(store: store, tmdbKey: nil))
            #expect(erg.failure == nil)

            let url = "https://commons.wikimedia.org/wiki/Special:FilePath/Wide.png?width=1280"
            #expect(try k.backgroundAddress(landscape) == url)
            // landscape: backdrop only, no poster (list 15 item 5)
            let bq = try #require(try k.title(landscape, reachable: [:])?.0.images)
            #expect(bq.poster == nil && bq.backdrop == "/api/v2/titles/\(Catalog.titleId(landscape))/images/backdrop")
            // Attribution of the backdrop (server session 66): that of the candidate for the same Commons file
            #expect(bq.backdropAttribution?.source == "commons" && bq.backdropAttribution?.page == "https://commons.wikimedia.org/wiki/File:Wide.png")
            #expect(bq.backdropAttribution == (try k.lookupCandidates(landscape)?.first?.imageAttribution))
            #expect(try k.posterAddress(landscape) == nil)
            // portrait: poster yes, backdrop no
            #expect(try k.backgroundAddress(high) == nil)
            #expect(try k.title(high, reachable: [:])?.0.images?.backdrop == nil)
            #expect(try k.title(high, reachable: [:])?.0.images?.poster != nil)
            // Series and its episode
            #expect(try k.seriesBackgroundAddress("ser-Q903") == "https://commons.wikimedia.org/wiki/Special:FilePath/Series.png?width=1280")
            #expect(try k.backgroundAddress(episode) == k.seriesBackgroundAddress("ser-Q903"))
            // the episode shows the series image, with the attribution of its candidate (the series)
            let nf = try k.title(episode, reachable: [:])?.0.images?.backdropAttribution
            #expect(nf?.source == "commons" && nf?.page == "https://commons.wikimedia.org/wiki/File:Series.png" && nf?.license != nil)
            // without a candidate for the file: source and file page
            #expect(try k.db.withLock { try k.backdropAttribution(high, "https://commons.wikimedia.org/wiki/Special:FilePath/Other.jpg?width=1280") }
                    == ImageAttribution(source: "commons", page: "https://commons.wikimedia.org/wiki/File:Other.jpg"))
            // TMDB backdrop: source with credit; no backdrop, no attribution
            #expect(try k.title(high, reachable: [:])?.0.images?.backdropAttribution == nil)
            try k.db.run("UPDATE lookup SET backdrop = 'https://image.tmdb.org/t/p/w1280/b.jpg' WHERE title = \(high)")
            #expect(try k.title(high, reachable: [:])?.0.images?.backdropAttribution == .tmdb)
            try k.db.run("UPDATE lookup SET backdrop = NULL WHERE title = \(high)")
            let s = try #require(try k.series(limit: 5, fromPoint: 0, reachable: [:]).items.first)
            #expect(s.backdrop == "/api/v2/series/ser-Q903/images/backdrop")
            #expect(try s.poster == nil && k.seriesPosterAddress("ser-Q903") == nil)   // P18 landscape: no poster
            // The image is already in the store: serving does not fetch it again
            let before = network.addresses.filter { $0.contains("Wide.png") }.count
            #expect(try await store.image(url)?.type == "image/png")
            #expect(network.addresses.filter { $0.contains("Wide.png") }.count == before)
        }
    }

    /// Commons not reachable during the lookup: the next one fetches the backdrop, for a movie and for a series.
    @Test func backdropIsRetriedAfterNetworkError() async throws {
        try await withTempDirectory { v in
            try writeFile(v + "/movies/Wide (2001).mkv", [1])
            try writeFile(v + "/movies/Part one.mkv", [2, 3])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [v + "/movies"]))
            let movie = try ExportTests.number(k, "wide"), episode = try ExportTests.number(k, "part one")
            _ = try k.identityChange(movie, IdentityChange(wikidataId: .set("Q901")), ifEqual: nil, from: "test", now: 1)
            _ = try k.identityChange(episode, IdentityChange(kind: .episode, series: .set(SeriesReference(wikidataId: "Q903", title: "Series", season: 1, episode: 1))),
                                     ifEqual: nil, from: "test", now: 1)
            func response(_ q: String, type: String, image: String) -> Fetch.Response {
                .init(status: 200, type: "application/sparql-results+json", body: Array("""
                    {"results":{"bindings":[{"item":{"value":"http://www.wikidata.org/entity/\(q)"},"itemLabel":{"value":"\(q)"},
                     "type":{"value":"http://www.wikidata.org/entity/\(type)"},"image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/\(image)"}}]}}
                    """.utf8))
            }
            let network = NetworkFallback([("FilePath/", .init(status: 200, type: "image/png", body: Self.png(1600, 900))),
                                   ("w/api.php", .init(status: 200, type: "application/json", body: Array(ImageVerdictTests.specs("Film posters", "x").utf8))),
                                   ("wd%3AQ901", response("Q901", type: "Q11424", image: "Wide.png")),
                                   ("wd%3AQ903", response("Q903", type: "Q5398426", image: "Series.png")),
                                   ("query.wikidata.org", .init(status: 200, body: Array(emptySparqlResponse.utf8)))])
            let store = try Store(directory: v)
            let normal = network.fetcher()
            store.fetcher = { u, h, z in
                if u.contains("FilePath/") { throw Fetch.Problem.time }
                return try await normal(u, h, z)
            }
            let a = Lookup(store: store, tmdbKey: nil)
            _ = await k.lookUp(a)
            #expect(try k.backgroundAddress(movie) == nil && k.seriesBackgroundAddress("ser-Q903") == nil)
            let asked = store.fetches
            _ = await k.lookUp(a)
            #expect(store.fetches == asked)   // not again right away
            k.imageRetrySeconds = 0

            store.fetcher = normal
            _ = await k.lookUp(a)
            #expect(try k.backgroundAddress(movie)?.contains("Wide.png") == true)
            #expect(try k.seriesBackgroundAddress("ser-Q903")?.contains("Series.png") == true)
            let fetches = store.fetches
            _ = await k.lookUp(a)
            #expect(store.fetches == fetches)
        }
    }
}
