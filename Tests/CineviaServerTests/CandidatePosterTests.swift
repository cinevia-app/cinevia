import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Poster from the image of the identity's candidate when there is no poster (server session 60, brief 54 item 2;
/// app finding 17: five of six tiles in "Continue watching" without an image).
@Suite("Poster from the candidate image", .timeLimit(.minutes(3)))
struct CandidatePosterTests {
    static let license = #"""
        {"batchcomplete":"","query":{"pages":{"-1":{"ns":6,"title":"File:Klein Logo.png","missing":"","known":"","imageinfo":[{"extmetadata":{
        "Artist":{"value":"<a href=\"//commons.wikimedia.org/wiki/User:Beispiel\" title=\"User:Beispiel\">Bei &amp; Spiel</a>\n","source":"commons-desc-page"},
        "LicenseShortName":{"value":"CC BY-SA 4.0","source":"commons-desc-page","hidden":""},
        "LicenseUrl":{"value":"https://creativecommons.org/licenses/by-sa/4.0","source":"commons-desc-page","hidden":""}}}]}}}}
        """#

    @Test func licenseFromCommons() throws {
        let m = try #require(Lookup.commonsLicense(Self.license))
        #expect(m.license == "CC BY-SA 4.0" && m.url == "https://creativecommons.org/licenses/by-sa/4.0" && m.author == "Bei & Spiel")
        #expect(Lookup.commonsLicense(#"{"query":{"pages":{"1":{"title":"File:X.png"}}}}"#) == nil)
        #expect(Lookup.commonsFile("https://commons.wikimedia.org/wiki/Special:FilePath/Dune%20%28Logo%29.png?width=500") == "Dune%20%28Logo%29.png")
        #expect(Lookup.commonsFile("https://image.tmdb.org/t/p/w500/x.jpg") == nil)
        #expect(Lookup.plaintext("<span>A</span>\n &quot;B&quot;  C") == "A \"B\" C")
    }

    /// Full path: candidate with only a logo (landscape, no poster), identity `suggestion`. Title, title list and poster name
    /// the image with origin and attribution; a pending title (candidate not assigned) gets none.
    @Test func overHTTP() async throws {
        let landscape = BackgroundTests.png(500, 194)
        let response = CandidatesImageTests.sparql([
            CandidatesImageTests.line("Q501", "klein", extra: #","tmdb":{"value":"501"},"logo":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Klein%20Logo.png"}"#),
        ])
        let network = NetworkFallback([("FilePath/Klein%20Logo.png", .init(status: 200, type: "image/png", body: landscape)),
                               ("w/api.php", .init(status: 200, type: "application/json", body: Array(Self.license.utf8))),
                               ("query.wikidata.org", .init(status: 200, type: "application/sparql-results+json", body: Array(response.utf8)))])
        try await H.withServer(adjust: { d, v in
            let store = try Store(directory: v)
            store.fetcher = network.fetcher()
            d.store = store
        }) { u in
            let k = u.services.catalog
            let t = try #require(try k.titleSearch(search: "klein", status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
            #expect(t.poster == nil)
            _ = await k.lookUp(Lookup(store: try #require(u.services.store), tmdbKey: nil))
            // the logo is landscape: no poster from the lookup
            let n = try #require(AccessGrant.number(t.id, prefix: "tit-"))
            #expect(try k.posterAddress(n) == nil)

            let a = try await H.curl(u, "/api/v2/titles/\(t.id)")
            #expect(a.status == 200)
            let title = try WireProtocol.decoder.decode(Title.self, from: Data(a.body))
            #expect(title.identity.status == .suggestion && title.identity.wikidataId == "Q501")
            let b = try #require(title.images)
            #expect(b.poster == "/api/v2/titles/\(t.id)/images/poster" && b.posterOrigin == "candidate")
            #expect(b.posterAttribution == ImageAttribution(source: "commons", page: "https://commons.wikimedia.org/wiki/File:Klein%20Logo.png",
                                                     license: "CC BY-SA 4.0", licenseUrl: "https://creativecommons.org/licenses/by-sa/4.0",
                                                     author: "Bei & Spiel"))
            let raw = String(decoding: a.body, as: UTF8.self)
            #expect(raw.contains(#""poster_origin":"candidate""#) && raw.contains(#""license_url":"#))

            let l = try await H.curl(u, "/api/v2/titles?search=klein")
            let list = try WireProtocol.decoder.decode(Listing<TitleSummary>.self, from: Data(l.body))
            let e = try #require(list.items.first { $0.id == t.id })
            #expect(e.poster == "/api/v2/titles/\(t.id)/images/poster" && e.posterOrigin == "candidate")

            let p1 = try await H.curl(u, "/api/v2/titles/\(t.id)/images/poster")
            #expect(p1.status == 200 && p1.body == landscape)
            let p2 = try await H.curl(u, "/api/v2/titles/\(t.id)/images/poster")
            #expect(p2.status == 200 && network.addresses.filter { $0.contains("FilePath/Klein%20Logo.png") }.count == 1)
            // the same image as in the review list
            let kb = try await H.curl(u, "/api/v2/titles/\(t.id)/candidates/Q501/image")
            #expect(kb.status == 200 && kb.body == landscape)

            // Identity back to pending (different ID): the image no longer belongs to the title
            _ = try k.identityChange(n, IdentityChange(wikidataId: .set("Q999")), ifEqual: nil, from: "test", now: 1)
            let c = try await H.curl(u, "/api/v2/titles/\(t.id)")
            let without = try WireProtocol.decoder.decode(Title.self, from: Data(c.body))
            #expect(without.images?.poster == nil && without.images?.posterOrigin == nil)
            #expect(try await H.curl(u, "/api/v2/titles/\(t.id)/images/poster").status == 404)
            let l2 = try await H.curl(u, "/api/v2/titles?search=klein")
            let e2 = try #require(try WireProtocol.decoder.decode(Listing<TitleSummary>.self, from: Data(l2.body)).items.first { $0.id == t.id })
            #expect(e2.poster == nil && e2.posterOrigin == nil)
        }
    }
}
