import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Rating an image from Wikidata P18 (server session 64, brief 58 item 2, app finding 19): on the Apple TV,
/// Shaun of the Dead showed a convention photo as its poster. P3383 (poster) before P154 (logo) before P18, and P18 only if
/// Commons identifies it as a poster or wordmark; otherwise no poster and `poster_reason`.
@Suite("Rating an image from P18", .timeLimit(.minutes(3)))
struct ImageVerdictTests {
    /// The 21 images from P18 that the Pi showed as posters on 2026-11-15: file name, categories and start of the
    /// description as Commons gives them (shortened).
    static let fromPi: [(file: String, categories: String, description: String, verdict: Lookup.ImageVerdict)] = [
        ("WonderCon%202012%20-%20Ed%20and%20Shaun%20of%20the%20Dead%20%287019312491%29.jpg",
         "Taken with Sony DSC-T900|Flickr images reviewed by FlickreviewR|Cosplay at WonderCon 2012|2 cosplayers|Cosplay of Shaun of the Dead",
         "photo 2012 Pop Culture Geek taken by Doug Kline", .mismatched("photo")),
        ("Avatar%20Flight%20of%20Passage%20%2833825582954%29.jpg",
         "Taken with Canon EOS 700D|Avatar Flight of Passage|Na'vi|Animatronics|May 2017 in Florida", "Avatar Flight of Passage.", .mismatched("photo")),
        ("Deadpool,_Georgia_Viaduct,_Vancouver,_April_6_2015_-_3.jpg",
         "Flickr images reviewed by FlickreviewR|With costume|Deadpool Vancouver film set|Cosplay of Deadpool|Actors in character",
         "Deadpool, Georgia Viaduct, Vancouver, April 6 2015", .mismatched("photo")),
        ("Movie advertisement on bus in Brisbane, Australia.jpg",
         "Deadpool 2|Self-published work|Buses in Australia photographed in 2018|Advertisements on buses in Australia",
         "Movie advertisement on bus in Brisbane, Australia", .mismatched("photo")),
        ("Warner Brothers studio tour (13084977233).jpg",
         "Gravity (film)|Taken with Canon Digital IXUS 300 HS|Film costumes|Warner Bros. Studio Tour Hollywood|Warner Bros. Museum",
         "Sokol spacesuit worn by Sandra Bullock as Dr. Ryan Stone", .mismatched("photo")),
        ("InceptionCast2July10.jpg", "Ken Watanabe|Cillian Murphy|Self-published work|Flickr images reviewed by trusted users|Film premieres",
         "The cast of Inception at a premiere in July 2010", .mismatched("photo")),
        ("World War Z in Glasgow 030 (9194785674).jpg",
         "World War Z|Flickr images reviewed by FlickreviewR|Photographs by Mark Harkin|August 2011 in Glasgow|Location shooting in Scotland",
         "In August 2011 George Square and surrounding streets in Glasgow were transformed", .mismatched("photo")),
        ("Cannes 2014 (2).jpg", "Qu'est-ce qu'on a fait au Bon Dieu ?|Christian Clavier|Ary Abittan|Unidentified people",
         "L'équipe de \"Qu'est-ce qu'on a fait au bon Dieu ?\" au festival de Cannes", .mismatched("without_reference")),
        ("The.Matrix.glmatrix.1.png", "XScreenSaver|Matrix digital rain|Attribution only license",
         "The Matrix - Screenshot of the famous GLMatrix screensaver", .mismatched("without_reference")),
        ("The.Matrix.glmatrix.2.png", "XScreenSaver|Screensavers|Matrix digital rain|Attribution only license|Cyberspace in art",
         "The Matrix - Screenshot of the famous GLMatrix screensaver", .mismatched("without_reference")),
        ("Dunkirk-Teaser-Poster-640x949.jpg", "Dunkirk (2017 film)|Film posters|Self-published work", "Dunkirk 2017", .poster),
        ("Batman Begins logo.png", "Text logos|With trademark|PD textlogo|Batman Begins logos|2005 film logos", "Logo of Batman Begins", .logo),
        ("Batman 3.JPG", "Text logos|The Dark Knight Rises|With trademark|PD textlogo|Movie logos in English language", "Batman 3", .logo),
        ("Dune (Logo).png", "Text logos|Dune (1984 film)|PD textlogo|Movie logos in English language|Dune logos", "Logo del film Dune.", .logo),
        ("The hangover - Part II.svg", "PD textlogo|SVG text logos|SVG logos of films|The Hangover Part II",
         "Logo original du film Very Bad Trip 2", .logo),
        ("Prometheus.svg", "Prometheus (film)|PD textlogo|SVG text logos|SVG logos of films|Alien and Predator logos",
         "Logo du film Prometheus réalisé par Ridley Scott", .logo),
    ]

    @Test func rateTheImagesFromThePi() {
        for b in Self.fromPi {
            #expect(Lookup.imageVerdict(categories: b.categories, description: b.description, file: b.file) == b.verdict, "\(b.file)")
        }
        // Commons did not answer: not rated, so no poster
        #expect(Lookup.imageVerdict(categories: nil, description: nil, file: "Film%20poster.jpg") == .mismatched("unchecked"))
        // A photographed poster stays a photo, even if name and category say "Poster"
        #expect(Lookup.imageVerdict(categories: "Film posters|Taken with Canon EOS 5D", description: nil, file: "Poster.jpg") == .mismatched("photo"))
        // Without categories, the file name or the description is enough
        #expect(Lookup.imageVerdict(categories: "", description: nil, file: "Metropolis_Plakat_1927.jpg") == .poster)
        #expect(Lookup.imageVerdict(categories: "", description: "Title card of the film", file: "X.png") == .logo)
        #expect(Lookup.imageVerdict(categories: "", description: nil, file: "X.png") == .mismatched("without_reference"))
    }

    /// P18 carries the marker `image`, P3383 does not; categories and description come from the same response as the license.
    @Test func originAndSpecs() throws {
        let k = try Lookup.candidates(sparql: CandidatesImageTests.sparql([
            CandidatesImageTests.line("Q1", "Foto", extra: #","image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Foto.jpg"}"#),
            CandidatesImageTests.line("Q2", "Plakat", extra: #","poster":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Plakat.jpg"},"image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Foto.jpg"}"#),
        ]))
        #expect(k.map(\.posterKind) == ["image", nil])
        #expect(k[1].poster?.contains("Plakat.jpg") == true)
        let m = try #require(Lookup.commonsMetadata(Self.specs("Cosplay at WonderCon 2012|Taken with Sony", "<p>Two <b>visitors</b></p>")))
        #expect(m["Categories"] == "Cosplay at WonderCon 2012|Taken with Sony" && Lookup.plaintext(m["ImageDescription"] ?? "") == "Two visitors")
    }

    static func specs(_ categories: String, _ description: String) -> String {
        #"""
        {"query":{"pages":{"-1":{"title":"File:X.jpg","imageinfo":[{"extmetadata":{
        "Categories":{"value":"\#(categories)","source":"commons-categories","hidden":""},
        "ImageDescription":{"value":"\#(description)","source":"commons-desc-page"},
        "Artist":{"value":"Beispiel","source":"commons-desc-page"},
        "LicenseShortName":{"value":"CC BY 2.0","source":"commons-desc-page","hidden":""}}}]}}}}
        """#
    }

    /// Full path with the app's case: the candidate has only a convention photo (P18, portrait). Previously it became the poster
    /// (`lookup`); now the title has no poster and names the reason. The background is not part of the rule.
    @Test func fairPhotoIsNoPoster() async throws {
        let high = BackgroundTests.png(1200, 1600)
        let response = CandidatesImageTests.sparql([
            CandidatesImageTests.line("Q501", "klein", extra: #","tmdb":{"value":"501"},"image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/WonderCon%202012%20-%20Klein.jpg"}"#),
        ])
        let network = NetworkFallback([("FilePath/WonderCon", .init(status: 200, type: "image/png", body: high)),
                               ("w/api.php", .init(status: 200, type: "application/json",
                                                   body: Array(Self.specs("Cosplay at WonderCon 2012|Flickr images reviewed by FlickreviewR", "photo 2012").utf8))),
                               ("query.wikidata.org", .init(status: 200, type: "application/sparql-results+json", body: Array(response.utf8)))])
        try await H.withServer(adjust: { d, v in
            let store = try Store(directory: v)
            store.fetcher = network.fetcher()
            d.store = store
        }) { u in
            let k = u.services.catalog
            let t = try #require(try k.titleSearch(search: "klein", status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
            _ = await k.lookUp(Lookup(store: try #require(u.services.store), tmdbKey: nil))
            let n = try #require(AccessGrant.number(t.id, prefix: "tit-"))
            #expect(try k.posterAddress(n) == nil)
            #expect(network.addresses.contains { $0.contains("iiextmetadatafilter=LicenseShortName%7CLicenseUrl%7CArtist%7CCategories%7CImageDescription") })
            let raw = try #require(try k.lookupCandidates(n)?.first { $0.wikidataId == "Q501" })
            #expect(raw.poster == nil && raw.imageReason == "photo" && raw.imageAttribution == nil)

            let a = try await H.curl(u, "/api/v2/titles/\(t.id)")
            let title = try WireProtocol.decoder.decode(Title.self, from: Data(a.body))
            #expect(title.identity.status == .suggestion && title.identity.wikidataId == "Q501")
            #expect(title.images?.poster == nil && title.images?.posterOrigin == nil && title.images?.posterAttribution == nil)
            #expect(title.images?.posterReason == "image_photo")
            #expect(String(decoding: a.body, as: UTF8.self).contains(#""poster_reason":"image_photo""#))
            #expect(try await H.curl(u, "/api/v2/titles/\(t.id)/images/poster").status == 404)
            let l = try await H.curl(u, "/api/v2/titles?search=klein")
            let e = try #require(try WireProtocol.decoder.decode(Listing<TitleSummary>.self, from: Data(l.body)).items.first { $0.id == t.id })
            #expect(e.poster == nil && e.posterOrigin == nil)
            #expect(try await H.curl(u, "/api/v2/titles/\(t.id)/candidates/Q501/image").status == 404)
        }
    }

    /// Order poster, logo, image: a photo in P18 next to a logo in P154 shows the logo (`candidate`), without a reason;
    /// a poster in P18 (category "Film posters", portrait) stays the poster from the lookup.
    @Test func logoBeforePhotoAndPosterFromP18() async throws {
        let high = BackgroundTests.png(640, 949), landscape = BackgroundTests.png(500, 194)
        func run(_ line: String, _ categories: String, _ check: @Sendable @escaping (Title.Images?, Lookup.Candidate) -> Void) async throws {
            let network = NetworkFallback([("FilePath/Klein%20Logo.png", .init(status: 200, type: "image/png", body: landscape)),
                                   ("FilePath/", .init(status: 200, type: "image/png", body: high)),
                                   ("w/api.php", .init(status: 200, type: "application/json", body: Array(Self.specs(categories, "x").utf8))),
                                   ("query.wikidata.org", .init(status: 200, type: "application/sparql-results+json",
                                                                body: Array(CandidatesImageTests.sparql([line]).utf8)))])
            try await H.withServer(adjust: { d, v in
                let store = try Store(directory: v)
                store.fetcher = network.fetcher()
                d.store = store
            }) { u in
                let k = u.services.catalog
                let t = try #require(try k.titleSearch(search: "klein", status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
                _ = await k.lookUp(Lookup(store: try #require(u.services.store), tmdbKey: nil))
                let n = try #require(AccessGrant.number(t.id, prefix: "tit-"))
                let a = try await H.curl(u, "/api/v2/titles/\(t.id)")
                check(try WireProtocol.decoder.decode(Title.self, from: Data(a.body)).images, try #require(try k.lookupCandidates(n)?.first))
            }
        }
        try await run(CandidatesImageTests.line("Q501", "klein", extra: #","tmdb":{"value":"501"},"image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Premiere.jpg"},"logo":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Klein%20Logo.png"}"#),
                       "Film premieres|Flickr images") { b, k in
            #expect(b?.posterOrigin == "candidate" && b?.posterReason == nil)
            #expect(b?.posterAttribution?.page == "https://commons.wikimedia.org/wiki/File:Klein%20Logo.png")
            #expect(k.poster == nil && k.logo != nil && k.imageReason == "photo")
        }
        try await run(CandidatesImageTests.line("Q501", "klein", extra: #","tmdb":{"value":"501"},"image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Klein-Teaser.jpg"}"#),
                       "Klein (film)|Film posters") { b, k in
            #expect(b?.posterOrigin == "lookup" && b?.posterReason == nil)
            #expect(b?.posterAttribution?.page == "https://commons.wikimedia.org/wiki/File:Klein-Teaser.jpg")
            #expect(k.poster != nil && k.imageReason == nil)
        }
    }

    /// Commons does not answer: `unchecked`, and a later lookup checks again. The title does not wait for a change.
    @Test func uncheckedIsRetried() async throws {
        try await withTempDirectory { v in
            try writeFile(v + "/movies/Small (2001).mkv", [1])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [v + "/movies"]))
            let n = try ExportTests.number(k, "small")
            _ = try k.identityChange(n, IdentityChange(wikidataId: .set("Q501")), ifEqual: nil, from: "test", now: 1)
            let line = CandidatesImageTests.line("Q501", "Small", extra: #","image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Small.jpg"}"#)
            let common: [(String, Fetch.Response)] = [
                ("FilePath/", .init(status: 200, type: "image/png", body: BackgroundTests.png(640, 949))),
                ("wd%3AQ501", .init(status: 200, type: "application/sparql-results+json", body: Array(CandidatesImageTests.sparql([line]).utf8))),
                ("query.wikidata.org", .init(status: 200, body: Array(emptySparqlResponse.utf8)))]
            let store = try Store(directory: v)
            store.pauseWithoutSpec = 0
            store.fetcher = NetworkFallback([("w/api.php", .init(status: 503, body: []))] + common).fetcher()
            let a = Lookup(store: store, tmdbKey: nil)
            _ = await k.lookUp(a)
            #expect(try k.title(n, reachable: [:])?.0.images?.posterReason == "image_unchecked")
            let asked = store.fetches
            _ = await k.lookUp(a)
            #expect(store.fetches == asked)   // not again right away
            k.imageRetrySeconds = 0

            let network = NetworkFallback([("w/api.php", .init(status: 200, type: "application/json", body: Array(Self.specs("Film posters", "x").utf8)))] + common)
            store.fetcher = network.fetcher()
            _ = await k.lookUp(a)
            let images = try k.title(n, reachable: [:])?.0.images
            #expect(images?.posterOrigin == "lookup" && images?.posterReason == nil, "\(String(describing: images))")
            let fetches = store.fetches
            _ = await k.lookUp(a)
            #expect(store.fetches == fetches)   // checked: nothing left to do
        }
    }
}
