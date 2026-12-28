import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// The same movie as MKV and as a disc image: one title with two variants.
@Suite("Merging identical movies", .timeLimit(.minutes(3)))
struct MergeTests {
    @Test func stem() {
        #expect(Catalog.fileStem("Blade Runner 2049 (2017).mkv") == "bladerunner2049")
        #expect(Catalog.fileStem("blade-runner-2049/blade-runner-2049.img") == "bladerunner2049")
        #expect(Catalog.fileStem("Alien Covenant (2017).mkv") == Catalog.fileStem("alien-covenant/alien-covenant.img"))
        #expect(Catalog.fileStem("Deadpool 2 Super Duper Cut (2018).mkv") != Catalog.fileStem("deadpool-2/deadpool-2.img"))
        #expect(Catalog.fileStem("Film [Director's Cut] (1999).mkv") == "filmdirectorscut")
        #expect(Catalog.fileStem("1917.mkv") == "1917")
    }

    static func movie(_ id: Int64, _ title: String, year: Int? = nil, tmdb: Int? = nil, status: MatchStatus = .suggestion, stem: String,
                     progress: Int64? = nil) -> Catalog.MovieRow {
        Catalog.MovieRow(id: id, identity: Identity(tmdbId: tmdb, title: title, year: year, status: status), stems: [stem], progress: progress)
    }

    @Test func groups() {
        let g = Catalog.duplicates([
            Self.movie(30, "Blade Runner 2049", year: 2017, tmdb: 335984, status: .confirmed, stem: "bladerunner2049"),
            Self.movie(299, "Blade Runner 2049", year: 2017, tmdb: 335984, stem: "bladerunner2049"),
            // same ID, different stem, none confirmed: stay separate
            Self.movie(39, "Deadpool 2", tmdb: 383498, stem: "deadpool2"),
            Self.movie(40, "Deadpool 2 Super Duper Cut", tmdb: 383498, stem: "deadpool2superdupercut"),
            Self.movie(307, "Deadpool 2", tmdb: 383498, stem: "deadpool2", progress: 5),
            // same stem, different year: remake
            Self.movie(80, "Dune", year: 1984, stem: "dune"),
            Self.movie(81, "Dune", year: 2021, stem: "dune"),
            // confirmed with the same ID despite a different stem
            Self.movie(29, "Blade Runner", tmdb: 78, status: .confirmed, stem: "bladerunner"),
            Self.movie(300, "Blade Runner", tmdb: 78, stem: "bladerunnerfinalcut"),
        ])
        #expect(g.map { $0.map(\.id) } == [[29, 300], [30, 299], [307, 39]])
    }

    typealias Copy = Catalog.Copy

    static func disc(_ id: Int64, _ copies: Copy..., status: MatchStatus = .suggestion, tmdb: Int = 82) -> Catalog.MovieRow {
        var m = movie(id, "Movie", tmdb: tmdb, status: status, stem: "stem\(id)")
        m.copies = copies
        return m
    }

    static func hd(image: Bool, codec: String = "vc1", duration: Double = 7056.8, audio: [String] = ["dts eng", "ac3 ger"]) -> Copy {
        Copy(image: image, codec: codec, width: 1920, height: 1080, duration: duration, audio: audio)
    }

    static let uhd = Copy(image: true, codec: "hevc", width: 3840, height: 2160, duration: 7056.8, audio: ["dts eng", "ac3 ger"])
    static let dvd = Copy(image: true, codec: "mpeg2", width: 720, height: 576, duration: 6774, audio: ["ac3 ger"])

    func ids(_ m: [Catalog.MovieRow]) -> [[Int64]] { Catalog.duplicates(m).map { $0.map(\.id).sorted() } }

    /// Image and MKV of one disc are one title without any confirmation
    @Test func sameDisc() {
        let image = Self.disc(1, Self.hd(image: true)), file = Self.disc(2, Self.hd(image: false, duration: 7056.9))
        #expect(ids([image, file]) == [[1, 2]])
        // another length, other audio tracks, two images, another movie: no
        #expect(ids([image, Self.disc(2, Self.hd(image: false, duration: 7062))]).isEmpty)
        #expect(ids([image, Self.disc(2, Self.hd(image: false, audio: ["dts eng"]))]).isEmpty)
        #expect(ids([image, Self.disc(2, Self.hd(image: true))]).isEmpty)
        #expect(ids([image, Self.disc(2, Self.hd(image: false), tmdb: 83)]).isEmpty)
        #expect(Catalog.duplicates([image, file], separated: [Catalog.Pair(1, 2)]).isEmpty)
    }

    /// Whoever reads in the DVD, the Blu-ray and the 4K disc sees three titles, also after confirming and not as a suggestion
    @Test func editionsStaySeparate() {
        let all = [Self.disc(1, Self.dvd, status: .confirmed), Self.disc(2, Self.hd(image: true), status: .confirmed),
                   Self.disc(3, Self.uhd, status: .confirmed), Self.disc(4, Self.hd(image: false))]
        #expect(ids(all) == [[2, 4]])
        #expect(Catalog.possibleDuplicates(all, separated: []).map { $0.map(\.id).sorted() } == [[2, 4]])
    }

    /// An encrypted HD DVD image says nothing about its content: only name or confirmation join it with a file, never with
    /// the image of another HD disc
    @Test func hdDVD() {
        let image = Self.disc(1, Copy(image: true, hddvd: true)), file = Self.disc(2, Self.hd(image: false))
        #expect(ids([image, file]).isEmpty)
        #expect(Catalog.possibleDuplicates([image, file], separated: []).count == 1)
        #expect(ids([image, Self.disc(2, Self.hd(image: false), status: .confirmed)]) == [[1, 2]])
        #expect(ids([image, Self.disc(3, Self.hd(image: true), status: .confirmed)]).isEmpty)
        #expect(ids([image, Self.disc(3, Self.uhd, status: .confirmed)]).isEmpty)
    }

    /// An MKV named as HD DVD is not the Blu-ray, even after confirming; an MKV without the mark may be either
    @Test func hdDVDFileAndBluray() {
        var file = Self.hd(image: false); file.hddvd = true
        let bluray = Self.disc(3, Self.hd(image: true), status: .confirmed)
        #expect(Catalog.duplicates([Self.disc(1, file), bluray]).isEmpty)
        #expect(Catalog.duplicates([Self.disc(1, Self.hd(image: false)), bluray]).count == 1)
    }

    /// From the disc image to the offer: hdiutil writes a UDF image with an encrypted `HVDVD_TS`
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil"))) func hdDVDFromTheImage() async throws {
        try await withTempDirectory { v in
            var pack: [UInt8] = [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 1, 0x89, 0xC3, 0xF8, 0, 0, 1, 0xFD, 0x07, 0xEC, 0x91, 0, 0]
            pack += [UInt8](repeating: 0xA5, count: 2048 - pack.count)
            try writeFile(v + "/disc/HVDVD_TS/FEATURE_1.EVO", Array(repeatElement(pack, count: 1500).joined()))
            try writeFile(v + "/disc/AACS/MKBROM.AACS", [1])
            try FileManager.default.createDirectory(atPath: v + "/archive/movie-hddvd", withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-o", v + "/archive/movie-hddvd/movie.iso", v + "/disc"]
            try p.run(); p.waitUntilExit()
            let k = try Catalog(path: v + "/k.sqlite")
            try await k.ingest(Catalog.sources(off: [v + "/archive"]))
            let t = try #require(try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 5, fromPoint: 0, reachable: [:]).items.first)
            let n = try #require(AccessGrant.number(t.id, prefix: "tit-"))
            let f = try #require(try k.variants(title: n, reachable: [:]))
            #expect(f.map(\.tech.discFormat) == [.hddvd] && f[0].tech.encrypted == true)
        }
    }

    @Test func inCatalog() async throws {
        try await withTempDirectory { v in
            let m = v + "/library", a = v + "/archive"
            try writeFile(m + "/Blade Runner 2049 (2017).mkv", [1])
            try writeFile(a + "/blade-runner-2049/blade-runner-2049.img", [2, 3])
            try writeFile(m + "/Arrival (2016).mkv", [4])
            let k = try Catalog(path: v + "/k.sqlite")
            let e = try await k.ingest(Catalog.sources(off: [m, a]))
            #expect(e.merged == 1 && e.titleRemoved == 1)
            let t = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            #expect(t.count == 2, "\(t.map(\.title))")
            let b = try #require(t.first { $0.title.lowercased().contains("blade") })
            let n = try #require(AccessGrant.number(b.id, prefix: "tit-"))
            let f = try #require(try k.variants(title: n, reachable: [:]))
            #expect(f.count == 2)
            // a second run changes nothing
            #expect(try await k.ingest(Catalog.sources(off: [m, a])).merged == 0)
        }
    }

    @Test func possiblyEqual() {
        let movies = [
            Self.movie(29, "Blade Runner", tmdb: 78, stem: "bladerunner"),
            Self.movie(300, "Blade Runner", tmdb: 78, stem: "bladerunnerfinalcut"),
            Self.movie(39, "Deadpool 2", tmdb: 383498, stem: "deadpool2"),
            Self.movie(40, "Deadpool 2 Super Duper Cut", tmdb: 383498, stem: "deadpool2superdupercut"),
            // same ID, but the years contradict each other
            Self.movie(50, "Dune", year: 1984, tmdb: 841, stem: "dune"),
            Self.movie(51, "Dune", year: 2021, tmdb: 841, stem: "dune2021"),
            Self.movie(60, "Arrival", stem: "arrival"),
        ]
        #expect(Catalog.possibleDuplicates(movies, separated: []).map { $0.map(\.id) } == [[29, 300], [39, 40]])
        let separated: Set = [Catalog.Pair(300, 29)]
        #expect(Catalog.possibleDuplicates(movies, separated: separated).map { $0.map(\.id) } == [[39, 40]])
        // separated also holds against the confirmation
        let confirmed = [Self.movie(29, "Blade Runner", tmdb: 78, status: .confirmed, stem: "bladerunner"), movies[1]]
        #expect(Catalog.duplicates(confirmed).count == 1)
        #expect(Catalog.duplicates(confirmed, separated: separated).isEmpty)
    }

    @Test func decideInCatalog() async throws {
        try await withTempDirectory { v in
            let m = v + "/library"
            try writeFile(m + "/Blade Runner (1982).mkv", [1])
            try writeFile(m + "/Blade Runner Final Cut (1982).mkv", [2])
            try writeFile(m + "/Arrival (2016).mkv", [3])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [m]))
            let t = try k.titleSearch(search: "blade", status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            let numbers = try t.map { try #require(AccessGrant.number($0.id, prefix: "tit-")) }.sorted()
            #expect(numbers.count == 2)
            for n in numbers {
                _ = try k.identityChange(n, IdentityChange(tmdbId: .set(78)), ifEqual: nil, from: "test", now: 1)
            }
            #expect(try k.duplicatesSuggestions().map(\.title.count) == [2])
            #expect(try k.duplicatesSuggestions().first?.tmdbId == 78)
            // separated: no more suggestion, still separate after confirmation and ingest
            guard case .separated = try k.duplicatesDecide(numbers, consolidate: false) else { Issue.record("not separated"); return }
            #expect(try k.duplicatesSuggestions().isEmpty)
            _ = try k.identityChange(numbers[0], IdentityChange(status: .confirmed), ifEqual: nil, from: "test", now: 2)
            #expect(try await k.ingest(Catalog.sources(off: [m])).merged == 0)
            // consolidate: the confirmed one remains, with both variants
            guard case let .consolidated(remains, method) = try k.duplicatesDecide(numbers, consolidate: true) else {
                Issue.record("not consolidated"); return
            }
            #expect(remains == numbers[0] && method == [numbers[1]])
            #expect(try k.variants(title: remains, reachable: [:])?.count == 2)
            #expect(try k.identity(numbers[1]) == nil)
            // Arrival with a different year: contradicts
            let arrival = try #require(try k.titleSearch(search: "arrival", status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first)
            let a = try #require(AccessGrant.number(arrival.id, prefix: "tit-"))
            guard case .notCompatible = try k.duplicatesDecide([remains, a], consolidate: true) else {
                Issue.record("years 1982 and 2016 consolidated"); return
            }
            guard case .notFound = try k.duplicatesDecide([remains, 9999], consolidate: true) else {
                Issue.record("9999 found"); return
            }
        }
    }

    @Test func overHTTP() async throws {
        try await HTTPTests.withServer(source: { q in
            try writeFile(q + "/Blade Runner (1982).mkv", [1])
            try writeFile(q + "/Blade Runner Final Cut (1982).mkv", [2])
        }) { u in
            let k = u.services.catalog
            let t = try k.titleSearch(search: "blade", status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            for n in try t.map({ try #require(AccessGrant.number($0.id, prefix: "tit-")) }) {
                _ = try k.identityChange(n, IdentityChange(tmdbId: .set(78)), ifEqual: nil, from: "test", now: 1)
            }
            func list(_ q: String = "") async throws -> ReviewList {
                try WireProtocol.decoder.decode(ReviewList.self, from: Data(try await HTTPTests.curl(u, "/api/v2/review" + q).body))
            }
            func post(_ text: String) async throws -> HTTPTests.Response {
                try await HTTPTests.curl(u, "/api/v2/review/duplicates", ["-X", "POST", "-H", "content-type: application/json", "--data-binary", text])
            }
            let g = try #require(try await list().duplicates?.first)
            #expect(g.tmdbId == 78 && g.title.count == 2 && g.reason.contains("78"))
            #expect(try await list("?title=\(g.title[1].id)").duplicates?.count == 1)
            #expect(try await list("?title=tit-999").duplicates?.isEmpty == true)
            let ids = g.title.map { "\"\($0.id)\"" }.joined(separator: ",")
            #expect(try await post(#"{"title": [\#(ids)], "decision": "maybe"}"#).status == 400)
            #expect(try await post(#"{"title": ["\#(g.title[0].id)"], "decision": "separated"}"#).status == 400)
            #expect(try await post(#"{"title": ["\#(g.title[0].id)", "tit-999"], "decision": "separated"}"#).status == 404)
            #expect(try await HTTPTests.curl(u, "/api/v2/review/duplicates").status == 405)
            #expect(try await post(#"{"title": [\#(ids)], "decision": "separated"}"#).status == 200)
            #expect(try await list().duplicates?.isEmpty == true)
            let z = try await post(#"{"title": [\#(ids)], "decision": "consolidate"}"#)
            #expect(z.status == 200)
            let e = try WireProtocol.decoder.decode(DuplicatesResult.self, from: Data(z.body))
            #expect(e.remains == g.title[0].id && e.removed == [g.title[1].id])
            #expect(try await HTTPTests.curl(u, "/api/v2/titles/\(g.title[1].id)").status == 404)
        }
    }
}
