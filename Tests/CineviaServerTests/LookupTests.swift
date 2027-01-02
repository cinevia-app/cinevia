import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix
import Testing
@testable import cinevia_server

/// SPARQL response as from query.wikidata.org (shortened): Mad Max: Fury Road with several dates.
let madMaxSparql = """
    {"head":{"vars":["item"]},"results":{"bindings":[
    {"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q1757288"},"itemLabel":{"type":"literal","value":"Mad Max: Fury Road"},
     "type":{"type":"uri","value":"http://www.wikidata.org/entity/Q11424"},"date":{"type":"literal","value":"2015-05-22T00:00:00Z"},
     "tmdb":{"type":"literal","value":"76341"},"imdb":{"type":"literal","value":"tt1392190"},"duration":{"type":"literal","value":"120"},
     "poster":{"type":"uri","value":"http://commons.wikimedia.org/wiki/Special:FilePath/Mad%20Max%20Poster.jpg"}},
    {"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q1757288"},"itemLabel":{"type":"literal","value":"Mad Max: Fury Road"},
     "type":{"type":"uri","value":"http://www.wikidata.org/entity/Q11424"},"date":{"type":"literal","value":"2015-05-14T00:00:00Z"}},
    {"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q999"},"itemLabel":{"type":"literal","value":"Mad Max"},
     "type":{"type":"uri","value":"http://www.wikidata.org/entity/Q11424"},"date":{"type":"literal","value":"1979-04-12T00:00:00Z"}}
    ]}}
    """

/// Counts fetches and answers from a table (part of the address -> response).
final class NetworkFallback: @unchecked Sendable {
    let lock = NIOLock()
    var addresses: [String] = []
    var header: [[(String, String)]] = []
    let responses: [(String, Fetch.Response)]
    init(_ a: [(String, Fetch.Response)]) { responses = a }
    func fetcher() -> @Sendable (String, [(String, String)], Int64) async throws -> Fetch.Response {
        { u, k, _ in
            self.lock.withLock { self.addresses.append(u); self.header.append(k) }
            return self.responses.first { u.contains($0.0) }?.1 ?? Fetch.Response(status: 404, body: [])
        }
    }
}

/// Small local HTTP server: answers per path and remembers what arrived.
final class RedirectServer: Sendable {
    struct Request: Sendable { var path: String; var authorization: String?; var accept: String? }
    typealias Answer = @Sendable (String) -> (HTTPResponseStatus, [(String, String)], String)
    private let received: NIOLockedValueBox<[Request]>
    private let channel: Channel
    var port: Int { channel.localAddress!.port! }
    var requests: [Request] { received.withLockedValue { $0 } }

    private init(_ c: Channel, _ r: NIOLockedValueBox<[Request]>) { channel = c; received = r }

    static func start(_ answer: @escaping Answer) async throws -> RedirectServer {
        let received = NIOLockedValueBox<[Request]>([])
        let c = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.configureHTTPServerPipeline()
                    try ch.pipeline.syncOperations.addHandler(Handler(answer, received))
                }
            }
            // reachable as 127.0.0.1 and as localhost
            .bind(host: "127.0.0.1", port: 0).get()
        return RedirectServer(c, received)
    }

    func stop() { channel.close(promise: nil) }

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart
        let answer: Answer
        let received: NIOLockedValueBox<[Request]>
        init(_ a: @escaping Answer, _ r: NIOLockedValueBox<[Request]>) { answer = a; received = r }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard case let .head(k) = unwrapInboundIn(data) else { return }
            received.withLockedValue { $0.append(Request(path: k.uri, authorization: k.headers.first(name: "Authorization"), accept: k.headers.first(name: "Accept"))) }
            let (status, header, body) = answer(k.uri)
            var h = HTTPHeaders(header)
            h.add(name: "Content-Length", value: String(body.utf8.count))
            context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: status, headers: h))), promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(string: body)))), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        }
    }
}

@Suite("Lookup with Wikidata and TMDB", .timeLimit(.minutes(3)))
struct LookupTests {
    @Test func sparqlEvaluate() throws {
        let k = try Lookup.candidates(sparql: madMaxSparql)
        #expect(k.count == 2)
        #expect(k[0] == Lookup.Candidate(source: .wikidata, wikidataId: "Q1757288", tmdbId: 76341, imdbId: "tt1392190", title: "Mad Max: Fury Road",
                                          year: 2015, duration: 7200, series: false,
                                          poster: "https://commons.wikimedia.org/wiki/Special:FilePath/Mad%20Max%20Poster.jpg?width=500"))
        let a = Lookup.Request(title: "Mad Max Fury Road", year: 2015, series: false, duration: 7223)
        #expect(Lookup.points(k[0], a) == 1 && Lookup.points(k[1], a) == 0.18)
        #expect(Lookup.unique(k.map { var x = $0; x.points = Lookup.points($0, a); return x })?.wikidataId == "Q1757288")
        // without year and runtime: title and TMDB ID (0.7); without the ID the title is not enough
        #expect(Lookup.points(k[0], .init(title: "Mad Max Fury Road", series: false)) == 0.7)
        #expect(Lookup.points(k[1], .init(title: "Mad Max", series: false)) == 0.6)
        // a series does not match a movie
        var s = k[0]; s.series = true
        #expect(Lookup.points(s, a) == 0.6)
        #expect(Lookup.sparql(search: "Say \"Hi\"").contains(#"mwapi:search "Say \"Hi\"""#))
        #expect(!Lookup.sparql(wikidataId: "Q1; DROP").contains("Q1; DROP"))
    }

    @Test func searchTextsAndPal() {
        #expect(Lookup.searchTexts("Star Wars – A New Hope") == ["Star Wars – A New Hope", "A New Hope"])
        #expect(Lookup.searchTexts("The Lord of the Rings – The Two Towers - disc1") == ["The Lord of the Rings – The Two Towers", "The Two Towers"])
        #expect(Lookup.searchTexts("The Two Towers - Kinofassung") == ["The Two Towers"])  // language-check: german-data
        #expect(Lookup.searchTexts("Deadpool 2 Super Duper Cut") == ["Deadpool 2"])
        #expect(Lookup.searchTexts("Monsieur Claude und seine Toechter") == ["Monsieur Claude und seine Toechter", "Monsieur Claude und seine Töchter"])  // language-check: german-data
        #expect(Lookup.searchTexts("Dune") == ["Dune"] && Lookup.searchTexts("Alien: Covenant") == ["Alien: Covenant", "Covenant"])
        // Catch Me If You Can: DVD 8097 s, theatrical 140 min
        #expect(Lookup.runtimeMatches(actual: 8097, expected: 8400, pal: true) && !Lookup.runtimeMatches(actual: 8097, expected: 8400, pal: false))
    }

    @Test func throttlesAfter429() async throws {
        try await withTempDirectory { v in
            let store = try Store(directory: v)
            let counter = NIOLockedValueBox(0)
            store.fetcher = { _, _, _ in
                let n = counter.withLockedValue { $0 += 1; return $0 }
                return n == 1 ? .init(status: 429, body: [], againAfter: 1) : .init(status: 200, body: Array("ok".utf8))
            }
            let start = ContinuousClock.now
            let r = try await store.text("https://query.wikidata.org/sparql?x", distance: .milliseconds(10))
            #expect(r.status == 200 && r.text == "ok" && counter.withLockedValue { $0 } == 2)
            #expect(ContinuousClock.now - start >= .seconds(1))
        }
    }

    @Test func withoutLabel() throws {
        let json = #"{"results":{"bindings":[{"item":{"value":"http://www.wikidata.org/entity/Q20430699"},"itemLabel":{"value":"Q20430699"},"type":{"value":"http://www.wikidata.org/entity/Q11424"},"original":{"value":"Alien: Covenant"}}]}}"#
        let k = try Lookup.candidates(sparql: json)
        #expect(k.first?.title == "Alien: Covenant" && k.first?.originalTitle == nil)
    }

    /// P18 only without P3383, even if the row with the poster comes later.
    @Test func imageAsFallback() throws {
        func line(_ q: String, poster: String? = nil, image: String? = nil) -> String {
            var f = [#""item":{"value":"http://www.wikidata.org/entity/\#(q)"}"#, #""itemLabel":{"value":"\#(q)x"}"#,
                     #""type":{"value":"http://www.wikidata.org/entity/Q11424"}"#]
            if let poster { f.append(#""poster":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/\#(poster)"}"#) }
            if let image { f.append(#""image":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/\#(image)"}"#) }
            return "{" + f.joined(separator: ",") + "}"
        }
        let json = #"{"results":{"bindings":["# + [line("Q1", image: "Scene.jpg"), line("Q1", poster: "Poster.jpg", image: "Scene.jpg"),
                                                     line("Q2", image: "Only.jpg"), line("Q3")].joined(separator: ",") + "]}}"
        let k = try Lookup.candidates(sparql: json)
        #expect(k.first { $0.wikidataId == "Q1" }?.poster?.contains("Poster.jpg") == true)
        #expect(k.first { $0.wikidataId == "Q2" }?.poster?.contains("Only.jpg") == true)
        #expect(k.first { $0.wikidataId == "Q3" }?.poster == nil)
    }

    @Test func addresses() {
        #expect(Fetch.parse("https://query.wikidata.org/sparql?x=1") == .init(tls: true, computer: "query.wikidata.org", port: 443, path: "/sparql?x=1"))
        #expect(Fetch.parse("http://localhost:8080") == .init(tls: false, computer: "localhost", port: 8080, path: "/"))
        #expect(Fetch.parse("ftp://x") == nil)
        #expect(Fetch.encoded("Mad Max: ä") == "Mad%20Max%3A%20%C3%A4")  // language-check: german-data
    }

    @Test func applyWithEvidenceItems() {
        let v = Match.suggestion(.init(name: "Mad Max Fury Road (2015).mkv", duration: 7223.4))
        let k = Lookup.Candidate(source: .wikidata, wikidataId: "Q1757288", tmdbId: 76341, title: "Mad Max: Fury Road", year: 2015, duration: 7200, series: false)
        let i = Lookup.apply(k, on: v.identity, kind: .movie, duration: 7223.4)
        #expect(i.wikidataId == "Q1757288" && i.tmdbId == 76341 && i.runtimeExpected == 7200 && i.status == .suggestion && i.origin == .wikidata)
        #expect(i.evidence.contains { $0.field == .runtime && $0.comparisonSource == .wikidata && $0.tolerance == 180 && $0.matches == true })
        #expect(i.evidence.filter { $0.field == .runtime }.count == 1)
        #expect(i.evidence.filter { $0.source == .wikidata }.allSatisfy { $0.matches == true })
        // applied twice: no duplicate evidence
        #expect(Lookup.apply(k, on: i, kind: .movie, duration: 7223.4) == i)
        // wrong year: counter-evidence, trust drops
        var j = k; j.year = 1979
        let f = Lookup.apply(j, on: v.identity, kind: .movie, duration: 7223.4)
        #expect(f.evidence.contains { $0.field == .year && $0.matches == false } && Match.trust(f) < Match.trust(i))
    }

    @Test func catalogLookupAndPoster() async throws {
        try await withTempDirectory { v in
            let q = v + "/movies"
            try writeFile(q + "/Mad Max Fury Road (2015).mkv", [1, 2, 3])
            try writeFile(q + "/Akte X S01E01-E04.iso", [4])  // language-check: german-data
            let k = try Catalog(path: v + "/k.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            let store = try Store(directory: v)
            let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            let network = NetworkFallback([("Special:FilePath", .init(status: 200, type: "image/png", body: png)),
                                   ("Mad%20Max", .init(status: 200, type: "application/sparql-results+json", body: Array(madMaxSparql.utf8))),
                                   ("query.wikidata.org", .init(status: 200, body: Array(#"{"results":{"bindings":[]}}"#.utf8)))])
            store.fetcher = network.fetcher()
            let a = Lookup(store: store, tmdbKey: nil)
            let r = await k.lookUp(a)
            // Mad Max (1 query, the poster for the portrait check and its attribution at Commons, version 12), Akte X:  // language-check: german-data
            // de and en without a match
            #expect(r.checked == 2 && r.matched == 1 && r.failure == nil && r.fetches == 5)
            let t = try k.titleSearch(search: "mad max", status: [], kind: nil, series: nil, limit: 5, fromPoint: 0, reachable: [:]).items
            let m = try #require(t.first)
            #expect(m.tmdbId == 76341 && m.status == .suggestion && m.poster == "/api/v2/titles/\(m.id)/images/poster")
            let n = try #require(AccessGrant.number(m.id, prefix: "tit-"))
            let earliest = try #require(try k.checkCandidates(n)?.first)
            #expect(earliest.tmdbId == 76341 && earliest.wikidataId == "Q1757288" && earliest.title == "Mad Max: Fury Road" && earliest.year == 2015 && earliest.points == 1)
            #expect(earliest.source == .wikidata && earliest.image == "/api/v2/titles/\(m.id)/candidates/Q1757288/image")
            #expect(earliest.reasons?.compactMap(\.textCode) == ["candidate_title_equal", "candidate_year_equal", "candidate_tmdb_id"])
            // Fetch the poster once, then from the store
            let url = try #require(try k.posterAddress(n))
            let b1 = try #require(try await store.image(url)), b2 = try #require(try await store.image(url))
            #expect(b1 == b2 && b1.type == "image/png" && FileManager.default.contents(atPath: b1.path).map(Array.init) == png)
            #expect(network.addresses.filter { $0.contains("FilePath") }.count == 1)
            // second run: nothing to do
            let r2 = await k.lookUp(a)
            #expect(r2.checked == 0 && r2.fetches == 0)
            // an ID set by hand: new state, query via the ID, IDs stay
            _ = try k.identityChange(n, IdentityChange(wikidataId: .set("Q999")), ifEqual: nil, from: "test", now: 1)
            let r3 = await k.lookUp(a)
            #expect(r3.checked == 1 && network.addresses.last?.contains("wd%3AQ999") == true)
            #expect(try k.identity(n)?.0.wikidataId == "Q999")
        }
    }

    /// Series poster (server session 4): look up the series itself, logo P154 as fallback, episodes inherit.
    @Test func seriesPoster() async throws {
        try await withTempDirectory { v in
            let q = v + "/series"
            for n in ["a", "b"] { try writeFile(q + "/\(n).mkv", [1]) }
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [q]))
            let all = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            let numbers = try all.map { try #require(AccessGrant.number($0.id, prefix: "tit-")) }
            for (i, n) in numbers.enumerated() {
                let b = SeriesReference(wikidataId: "Q23572", title: "Game of Thrones", season: 1, episode: i + 1)
                _ = try k.identityChange(n, IdentityChange(kind: .episode, series: .set(b)), ifEqual: nil, from: "test", now: 1)
            }
            let got = """
                {"results":{"bindings":[{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q23572"},
                 "itemLabel":{"type":"literal","value":"Game of Thrones"},"type":{"type":"uri","value":"http://www.wikidata.org/entity/Q5398426"},
                 "logo":{"type":"uri","value":"http://commons.wikimedia.org/wiki/Special:FilePath/GoT%20logo.svg"}}]}}
                """
            let store = try Store(directory: v)
            let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            let network = NetworkFallback([("Special:FilePath", .init(status: 200, type: "image/png", body: png)),
                                   ("wd%3AQ23572", .init(status: 200, type: "application/sparql-results+json", body: Array(got.utf8))),
                                   ("query.wikidata.org", .init(status: 200, body: Array(#"{"results":{"bindings":[]}}"#.utf8)))])
            store.fetcher = network.fetcher()
            let a = Lookup(store: store, tmdbKey: nil)
            await k.lookUp(a)
            let logo = "https://commons.wikimedia.org/wiki/Special:FilePath/GoT%20logo.svg?width=500"
            #expect(try k.seriesPosterAddress("ser-Q23572") == logo)
            let s = try #require(try k.series(limit: 5, fromPoint: 0, reachable: [:]).items.first)
            #expect(s.poster == "/api/v2/series/ser-Q23572/images/poster")
            // Episodes without their own poster inherit it
            let f = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            #expect(f.allSatisfy { $0.poster == "/api/v2/series/ser-Q23572/images/poster" }, "\(f.map(\.poster))")
            #expect(try k.posterAddress(numbers[0]) == logo)
            let title = try #require(try k.title(numbers[0], reachable: [:]))
            #expect(title.0.images?.poster != nil)
            // second run: series already looked up
            #expect(await k.seriesLookUp(a) == 0)
        }
    }

    @Test func tmdbKeyNotInMemory() async throws {
        try await withTempDirectory { v in
            let store = try Store(directory: v)
            let network = NetworkFallback([("/search/movie", .init(status: 200, body: Array(#"{"results":[{"id":603,"title":"Matrix","original_title":"The Matrix","release_date":"1999-03-30","poster_path":"/m.jpg"}]}"#.utf8))),
                                   ("/movie/603", .init(status: 200, body: Array(#"{"id":603,"title":"Matrix","original_title":"The Matrix","release_date":"1999-03-30","runtime":136,"poster_path":"/m2.jpg"}"#.utf8))),
                                   ("query.wikidata.org", .init(status: 200, body: Array(#"{"results":{"bindings":[]}}"#.utf8)))])
            store.fetcher = network.fetcher()
            let key = String(repeating: "a1", count: 16)
            let a = Lookup(store: store, tmdbKey: key)
            let k = try await a.candidates(.init(title: "Matrix", year: 1999, series: false, duration: 8160))
            #expect(k.first?.tmdbId == 603 && k.first?.duration == 8160 && k.first?.poster == "https://image.tmdb.org/t/p/w500/m2.jpg" && k.first?.points == 1)
            #expect(network.addresses.contains { $0.contains("api_key=" + key) })
            let saved = try store.db.withLock { try store.db.texts("SELECT key FROM fetch WHERE key LIKE ?", "%themoviedb%") }
            #expect(saved.count == 2 && saved.allSatisfy { !$0.contains(key) })
            // v4 token as Bearer
            let b = Lookup(store: try Store(directory: v + "/b"), tmdbKey: "eyJ.long.token")
            b.store.fetcher = network.fetcher()
            _ = try await b.candidates(.init(title: "Matrix", year: 1999, series: false))
            #expect(network.header.contains { $0.contains { $0 == ("Authorization", "Bearer eyJ.long.token") } })
        }
    }

    /// Against the real Wikidata (only with CINEVIA_NETWORK=1): NIO client with TLS, redirect for the poster.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CINEVIA_NETWORK"] == "1"))
    func realWikidata() async throws {
        try await withTempDirectory { v in
            let a = Lookup(store: try Store(directory: v), tmdbKey: nil)
            let k = try await a.candidates(.init(title: "Mad Max Fury Road", year: 2015, series: false, duration: 7223))
            #expect(k.first?.wikidataId == "Q1757288" && k.first?.tmdbId == 76341)
            let s = try await a.candidates(.init(title: "Akte X", series: true))  // language-check: german-data
            print("Akte X:", s.prefix(3).map { "\($0.title) \($0.wikidataId ?? "") \($0.tmdbSeries.map(String.init) ?? "-") \($0.points)" })
            #expect(s.first?.series == true && s.first?.tmdbSeries == 4087 && Lookup.unique(s)?.wikidataId == "Q2744")
            if let p = k.first?.poster {
                let b = try await a.store.image(p)
                print("Poster:", p, b?.type ?? "none")
            }
        }
    }

    /// `Search.sort` and the comparison with disc labels skip the same leading articles; "on" and "one" are none.
    @Test func articlesAreSkippedInSortAndLabel() {
        #expect(Search.sort("An Education") == "education")
        #expect(Search.sort("Ein Fisch namens Wanda") == "fisch namens wanda")   // language-check: german-data
        #expect(Search.sort("Eine Leiche zum Dessert") == "leiche zum dessert")   // language-check: german-data
        #expect(Search.sort("On Golden Pond") == "on golden pond")
        #expect(Search.sort("One Hour Photo") == "one hour photo")
        #expect(Search.sort("The Divide") == "divide")
        #expect(Lookup.sameLabel("UNFORGETTABLE EDUCATION", "An Unforgettable Education"))
        #expect(Lookup.sameLabel("FISCH_NAMENS_WANDA", "Ein Fisch namens Wanda"))   // language-check: german-data
        #expect(!Lookup.sameLabel("GOLDEN POND", "On Golden Pond"))
    }

    /// A redirect to another host does not get the key (`Authorization`); on the same host it stays.
    @Test func redirectDropsSecretsOnForeignHost() async throws {
        let foreign = try await RedirectServer.start { _ in (.ok, [], "b") }
        let own = try await RedirectServer.start { path in
            switch path {
            case "/c": (.found, [("Location", "http://localhost:\(foreign.port)/target?x=1")], "")
            case "/d": (.found, [("Location", "http://127.0.0.1:\(foreign.port)/port")], "")
            case "/b": (.found, [("Location", "/ok")], "")
            default: (.ok, [], "a")
            }
        }
        defer { foreign.stop(); own.stop() }
        let secrets = [("Authorization", "Bearer secret"), ("Accept", "application/json")]
        let base = "http://127.0.0.1:\(own.port)"
        #expect(try await Fetch.fetch(base + "/c", header: secrets).status == 200)
        #expect(try await Fetch.fetch(base + "/d", header: secrets).status == 200)
        #expect(foreign.requests.map(\.path) == ["/target?x=1", "/port"])
        #expect(foreign.requests.allSatisfy { $0.authorization == nil && $0.accept == "application/json" }, "\(foreign.requests)")
        #expect(try await Fetch.fetch(base + "/b", header: secrets).body == Array("a".utf8))
        #expect(own.requests.last?.path == "/ok" && own.requests.last?.authorization == "Bearer secret", "\(own.requests)")
    }

    /// A redirect without a host keeps host and port; a loop and an oversized response end with their own error.
    @Test func redirectsKeepPort() async throws {
        let s = try await RedirectServer.start { path in
            switch path {
            case "/a": (.found, [("Location", "/b")], "")
            case "/folder/a": (.found, [("Location", "c?x=1")], "")
            case "/d": (.found, [("Location", "/d")], "")
            case "/e": (.ok, [], String(repeating: "x", count: 5000))
            default: (.ok, [], path)
            }
        }
        defer { s.stop() }
        let base = "http://127.0.0.1:\(s.port)"
        #expect(try await Fetch.fetch(base + "/a").body == Array("/b".utf8))
        #expect(try await Fetch.fetch(base + "/folder/a").body == Array("/folder/c?x=1".utf8))
        await #expect(throws: Fetch.Problem.redirects) { try await Fetch.fetch(base + "/d") }
        await #expect(throws: Fetch.Problem.tooLarge(1000)) { try await Fetch.fetch(base + "/e", atMost: 1000) }
    }
}
