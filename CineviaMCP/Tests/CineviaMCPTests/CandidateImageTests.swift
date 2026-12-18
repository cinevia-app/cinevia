@testable import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import Testing

/// `GET /titles/{title_id}/candidates/{candidate}/image` in the example server as on the server (server session 54): `image`
/// only on candidates for which the demo has one (`<demo>/candidates/<candidate>.png`), 404 with a code otherwise.
@Suite("Example server: candidate images")
struct CandidateImageTests {
    /// A test medium as in `check/test-media` (the videos themselves are not in the repo), with a text track  // language-check: german-data (path)
    /// (`codec`) and a bitmap track (`format`, like the expected values of the disc images since 11/10).
    static func testMedia(_ folder: URL) throws -> [TestMedium] {
        let expected = #"""
        {"name": "probe", "file": "probe.mkv", "container": "mkv", "duration": 10,
         "video": {"codec": "h264", "width": 720, "height": 576, "frame_rate_value": 25, "scan": "progressive", "hdr": "sdr"},
         "audio": [{"track": 1, "codec": "aac", "language": "ger", "channels": 2}],
         "subtitles": [{"codec": "subrip", "language": "ger", "forced": false},
                        {"format": "pgs", "language": "eng", "forced": false}],
         "chapters": []}
        """#
        try Data(expected.utf8).write(to: folder.appendingPathComponent("probe.expected.json"))  // language-check: german-data (test media file convention)
        try Data(repeating: 0, count: 4096).write(to: folder.appendingPathComponent("probe.mkv"))
        return try TestMedia.load(folder: folder.path)
    }

    @Test func imageOnlyIfTheDemoOneHas() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("candidate-image-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("candidates"), withIntermediateDirectories: true)
        let catalog = #"""
        {"title": [{"id": "tit-1", "title": "Sample", "medium": "probe", "status": "suggestion",
          "candidates": [{"wikidata_id": "Q1", "title": "Sample", "year": 2001, "points": 0.8, "source": "wikidata"},
                         {"tmdb_id": 7, "title": "Sample 2", "points": 0.4}]}]}
        """#
        try Data(catalog.utf8).write(to: folder.appendingPathComponent("catalog.json"))
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try png.write(to: folder.appendingPathComponent("candidates/Q1.png"))
        let media = try Self.testMedia(folder)
        #expect(media.first?.file.tech.subtitles.map(\.format) == [SubtitleFormat(rawValue: "subrip"), .pgs])
        let demo = try Demo.load(folder: folder.path, testMedia: media)
        let r = ExampleRest(catalog: Catalog(demo: demo), token: "secret")
        func fetch(_ path: String) async -> HTTPResponse {
            await r.process(HTTPRequest(method: "GET", path: path, header: ["Authorization": "Bearer secret"]))
        }

        let list = try JSONValue.readInto(await fetch("/api/v2/review").body ?? Data()).asValue(ReviewList.self)
        let k = try #require(list.items.first { $0.title.id == "tit-1" }?.candidates)
        #expect(k.map(\.image) == ["/api/v2/titles/tit-1/candidates/Q1/image", nil])
        #expect(k.first?.year == 2001 && k.first?.source == .wikidata)

        let a = await fetch("/api/v2/titles/tit-1/candidates/Q1/image")
        #expect(a.status == 200 && a.headerLine("Content-Type") == "image/png" && a.body == png)
        let without = await fetch("/api/v2/titles/tit-1/candidates/tmdb-7/image")
        #expect(without.status == 404 && String(decoding: without.body ?? Data(), as: UTF8.self).contains("no_image"))
        let foreign = await fetch("/api/v2/titles/tit-1/candidates/Q2/image")
        #expect(foreign.status == 404 && String(decoding: foreign.body ?? Data(), as: UTF8.self).contains("candidate_unknown"))
        #expect(await r.process(HTTPRequest(method: "GET", path: "/api/v2/titles/tit-1/candidates/Q1/image")).status == 401)
    }

    /// Poster from the candidate image as on the server (session 60, here server session 61): two demo titles without a poster
    /// show the image of their matched candidate, with origin and image attribution; poster, open title, foreign
    /// candidate and candidate without image stay as before.
    @Test func posterFromTheCandidateImage() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("candidate-poster-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for o in ["candidates", "poster"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(o), withIntermediateDirectories: true) }
        let catalog = #"""
        {"title": [
          {"id": "tit-1", "title": "Logo", "medium": "probe", "status": "suggestion", "wikidata_id": "Q1",
           "candidates": [{"wikidata_id": "Q9", "title": "Other", "points": 0.5},
                          {"wikidata_id": "Q1", "title": "Logo", "year": 2001, "points": 0.8, "source": "wikidata",
                           "image_attribution": {"source": "commons", "page": "https://commons.wikimedia.org/wiki/File:Logo.png",
                                             "license": "CC BY-SA 4.0", "license_url": "https://creativecommons.org/licenses/by-sa/4.0", "author": "Example"}}]},
          {"id": "tit-2", "title": "Still", "medium": "probe", "status": "confirmed", "tmdb_id": 7,
           "candidates": [{"tmdb_id": 7, "title": "Still", "points": 0.9,
                           "image_attribution": {"source": "commons", "page": "https://commons.wikimedia.org/wiki/File:Still.png", "license": "Public domain", "author": "Studio"}}]},
          {"id": "tit-3", "title": "Poster", "medium": "probe", "status": "suggestion", "wikidata_id": "Q3",
           "candidates": [{"wikidata_id": "Q3", "title": "Poster", "points": 0.9, "image_attribution": {"source": "commons"}}]},
          {"id": "tit-4", "title": "Open", "medium": "probe", "status": "open", "wikidata_id": "Q4",
           "candidates": [{"wikidata_id": "Q4", "title": "Open", "points": 0.3}]},
          {"id": "tit-5", "title": "Foreign", "medium": "probe", "status": "suggestion", "wikidata_id": "Q5",
           "candidates": [{"wikidata_id": "Q1", "title": "Logo", "points": 0.2}]},
          {"id": "tit-6", "title": "Without Image", "medium": "probe", "status": "suggestion", "wikidata_id": "Q6",
           "candidates": [{"wikidata_id": "Q6", "title": "Without Image", "points": 0.7}]},
          {"id": "tit-7", "title": "Without Identifier", "medium": "probe", "status": "suggestion",
           "candidates": [{"wikidata_id": "Q1", "title": "Logo", "points": 0.7}]}]}
        """#
        try Data(catalog.utf8).write(to: folder.appendingPathComponent("catalog.json"))
        func png(_ n: UInt8) -> Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, n]) }
        for (name, n) in [("candidates/Q1.png", 1), ("candidates/tmdb-7.png", 2), ("candidates/Q3.png", 3), ("candidates/Q4.png", 4), ("poster/tit-3.png", 30)] as [(String, UInt8)] {
            try png(n).write(to: folder.appendingPathComponent(name))
        }
        let demo = try Demo.load(folder: folder.path, testMedia: try Self.testMedia(folder))
        let r = ExampleRest(catalog: Catalog(demo: demo), token: "secret")
        func fetch(_ path: String) async -> HTTPResponse {
            await r.process(HTTPRequest(method: "GET", path: path, header: ["Authorization": "Bearer secret"]))
        }
        func images(_ id: String) async throws -> Title.Images? {
            try JSONValue.readInto(await fetch("/api/v2/titles/\(id)").body ?? Data()).asValue(Title.self).images
        }

        // Two titles with a candidate image: Wikidata ID (not the first candidate) and TMDB ID
        let one = try #require(try await images("tit-1"))
        #expect(one.poster == "/api/v2/titles/tit-1/images/poster" && one.posterOrigin == "candidate")
        #expect(one.posterAttribution == ImageAttribution(source: "commons", page: "https://commons.wikimedia.org/wiki/File:Logo.png", license: "CC BY-SA 4.0",
                                                    licenseUrl: "https://creativecommons.org/licenses/by-sa/4.0", author: "Example"))
        let two = try #require(try await images("tit-2"))
        #expect(two.posterOrigin == "candidate" && two.posterAttribution?.license == "Public domain" && two.posterAttribution?.author == "Studio")
        #expect(two.posterAttribution?.licenseUrl == nil)
        let a = await fetch("/api/v2/titles/tit-1/images/poster")
        #expect(a.status == 200 && a.headerLine("Content-Type") == "image/png" && a.body == png(1))
        #expect(await fetch("/api/v2/titles/tit-2/images/poster").body == png(2))

        // The poster file takes precedence: origin lookup, no attribution of the candidate, the poster itself
        let three = try #require(try await images("tit-3"))
        #expect(three.posterOrigin == "lookup" && three.posterAttribution == nil)
        #expect(await fetch("/api/v2/titles/tit-3/images/poster").body == png(30))

        // No substitute: open title (maybe the wrong movie), candidate with a different identifier, candidate without image, title without identifier
        for id in ["tit-4", "tit-5", "tit-6", "tit-7"] {
            #expect(try await images(id) == nil, "\(id)")
            let without = await fetch("/api/v2/titles/\(id)/images/poster")
            #expect(without.status == 404 && String(decoding: without.body ?? Data(), as: UTF8.self).contains("no_image"), "\(id)")
        }

        // The title list says the same as the single title; the attribution is only on the single title
        let list = try JSONValue.readInto(await fetch("/api/v2/titles?limit=50").body ?? Data()).asValue(SearchResult.self)
        let origin = Dictionary(uniqueKeysWithValues: list.items.map { ($0.id, $0.posterOrigin) })
        #expect(origin["tit-1"] == "candidate" && origin["tit-2"] == "candidate" && origin["tit-3"] == "lookup")
        #expect(origin["tit-4"] == .some(nil) && origin["tit-6"] == .some(nil))
        #expect(list.items.first { $0.id == "tit-4" }?.poster == nil)
        // the review list still names the candidate image on the candidate
        let check = try JSONValue.readInto(await fetch("/api/v2/review").body ?? Data()).asValue(ReviewList.self)
        #expect(check.items.first { $0.title.id == "tit-1" }?.candidates?.map(\.image) == [nil, "/api/v2/titles/tit-1/candidates/Q1/image"])
    }

    /// Image from the film as poster (server session 64, finding 19 of the app): `thumbnail/<title-id>.png` comes after the
    /// poster file and before the candidate image, with origin `thumbnail` and attribution `converter`, as on the server. Plus
    /// `poster_reason` for a title whose candidate image is not a poster.
    @Test func thumbnailAndPosterReason() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("thumbnail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for o in ["candidates", "poster", "thumbnail"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(o), withIntermediateDirectories: true) }
        let catalog = #"""
        {"title": [
          {"id": "tit-1", "title": "Thumbnail Only", "medium": "probe", "status": "open"},
          {"id": "tit-2", "title": "Thumbnail and Candidate", "medium": "probe", "status": "suggestion", "wikidata_id": "Q2",
           "candidates": [{"wikidata_id": "Q2", "title": "Thumbnail and Candidate", "points": 0.8, "image_attribution": {"source": "commons"}}]},
          {"id": "tit-3", "title": "Poster and Thumbnail", "medium": "probe"},
          {"id": "tit-4", "title": "Trade Show Photo", "medium": "probe", "status": "suggestion", "wikidata_id": "Q4", "poster_reason": "image_photo",
           "candidates": [{"wikidata_id": "Q4", "title": "Trade Show Photo", "points": 0.9}]},
          {"id": "tit-5", "title": "Reason next to Thumbnail", "medium": "probe", "poster_reason": "image_unrelated"}]}
        """#
        try Data(catalog.utf8).write(to: folder.appendingPathComponent("catalog.json"))
        func png(_ n: UInt8) -> Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, n]) }
        for (name, n) in [("thumbnail/tit-1.png", 1), ("thumbnail/tit-2.png", 2), ("candidates/Q2.png", 20), ("thumbnail/tit-3.png", 3),
                          ("poster/tit-3.png", 30), ("thumbnail/tit-5.png", 5)] as [(String, UInt8)] {
            try png(n).write(to: folder.appendingPathComponent(name))
        }
        let demo = try Demo.load(folder: folder.path, testMedia: try Self.testMedia(folder))
        let r = ExampleRest(catalog: Catalog(demo: demo), token: "secret")
        func fetch(_ path: String) async -> HTTPResponse {
            await r.process(HTTPRequest(method: "GET", path: path, header: ["Authorization": "Bearer secret"]))
        }
        func images(_ id: String) async throws -> Title.Images? {
            try JSONValue.readInto(await fetch("/api/v2/titles/\(id)").body ?? Data()).asValue(Title.self).images
        }

        // also an open title: the image comes from the film itself
        let one = try #require(try await images("tit-1"))
        #expect(one.poster == "/api/v2/titles/tit-1/images/poster" && one.posterOrigin == "thumbnail")
        #expect(one.posterAttribution == ImageAttribution(source: "converter") && one.posterReason == nil)
        #expect(await fetch("/api/v2/titles/tit-1/images/poster").body == png(1))
        // before the candidate image
        #expect(try await images("tit-2")?.posterOrigin == "thumbnail")
        #expect(await fetch("/api/v2/titles/tit-2/images/poster").body == png(2))
        // after the poster file
        #expect(try await images("tit-3")?.posterOrigin == "lookup")
        #expect(await fetch("/api/v2/titles/tit-3/images/poster").body == png(30))
        // no poster, but the reason; with a poster no reason
        let four = try #require(try await images("tit-4"))
        #expect(four.poster == nil && four.posterOrigin == nil && four.posterReason == "image_photo")
        #expect(await fetch("/api/v2/titles/tit-4/images/poster").status == 404)
        let raw = await fetch("/api/v2/titles/tit-4").body ?? Data()
        #expect(String(decoding: raw, as: UTF8.self).contains(#""poster_reason":"image_photo""#))
        let five = try #require(try await images("tit-5"))
        #expect(five.posterReason == nil && five.posterOrigin == "thumbnail")

        let list = try JSONValue.readInto(await fetch("/api/v2/titles?limit=50").body ?? Data()).asValue(SearchResult.self)
        let origin = Dictionary(uniqueKeysWithValues: list.items.map { ($0.id, $0.posterOrigin) })
        #expect(origin["tit-1"] == "thumbnail" && origin["tit-2"] == "thumbnail" && origin["tit-3"] == "lookup")
        #expect(origin["tit-4"] == .some(nil) && list.items.first { $0.id == "tit-4" }?.poster == nil)
    }

    /// Server session 66: `backdrop_attribution` on the title in `catalog.json` shows up as `images.backdrop_attribution`,
    /// only if `backdrop/<title-id>.png` exists (as on the server only next to `backdrop`).
    @Test func backdropAttribution() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backdrop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("backdrop"), withIntermediateDirectories: true)
        let catalog = #"""
        {"title": [
          {"id": "tit-1", "title": "With Backdrop", "medium": "probe",
           "backdrop_attribution": {"source": "commons", "page": "https://commons.wikimedia.org/wiki/File:Scene.jpg", "license": "CC BY 4.0"}},
          {"id": "tit-2", "title": "Without File", "medium": "probe", "backdrop_attribution": {"source": "commons"}}]}
        """#
        try Data(catalog.utf8).write(to: folder.appendingPathComponent("catalog.json"))
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1]).write(to: folder.appendingPathComponent("backdrop/tit-1.png"))
        let demo = try Demo.load(folder: folder.path, testMedia: try Self.testMedia(folder))
        let r = ExampleRest(catalog: Catalog(demo: demo), token: "secret")
        func fetch(_ path: String) async -> HTTPResponse {
            await r.process(HTTPRequest(method: "GET", path: path, header: ["Authorization": "Bearer secret"]))
        }
        let raw = await fetch("/api/v2/titles/tit-1").body ?? Data()
        let one = try #require(try JSONValue.readInto(raw).asValue(Title.self).images)
        #expect(one.backdrop == "/api/v2/titles/tit-1/images/backdrop")
        #expect(one.backdropAttribution == ImageAttribution(source: "commons", page: "https://commons.wikimedia.org/wiki/File:Scene.jpg", license: "CC BY 4.0"))
        #expect(String(decoding: raw, as: UTF8.self).contains(#""backdrop_attribution""#))
        let two = try JSONValue.readInto(await fetch("/api/v2/titles/tit-2").body ?? Data()).asValue(Title.self).images
        #expect(two?.backdropAttribution == nil)
    }

    /// Server session 68 (app offen.md 1v (1)): `hint_code`/`hint_values` on evidence and `not_readable` from
    /// `catalog.json` arrive in `GET /titles/{title_id}/identity` and `GET /sources`, with the text of the template.
    @Test func hintAndUnreadable() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hint-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let catalog = #"""
        {"not_readable": 3, "title": [
          {"id": "tit-1", "title": "Extended Cut", "medium": "probe", "runtime": 6000, "evidence": [
            {"field": "title", "source": "filename", "value": "Extended Cut", "matches": true},
            {"field": "runtime", "source": "file", "value": 6600, "comparison_source": "wikidata", "comparison_value": 6000,
             "tolerance": 180, "matches": null, "hint_code": "runtime_other_variant", "hint_values": {"minutes": 10, "percent": 10}}]},
          {"id": "tit-2", "title": "Without Hint", "medium": "probe", "evidence": [{"field": "title", "source": "filename", "value": "x", "matches": true}]}]}
        """#
        try Data(catalog.utf8).write(to: folder.appendingPathComponent("catalog.json"))
        let demo = try Demo.load(folder: folder.path, testMedia: try Self.testMedia(folder))
        let r = ExampleRest(catalog: Catalog(demo: demo), token: "secret")
        func fetch(_ path: String) async -> HTTPResponse {
            await r.process(HTTPRequest(method: "GET", path: path, header: ["Authorization": "Bearer secret"]))
        }
        let i = try JSONValue.readInto(await fetch("/api/v2/titles/tit-1/identity").body ?? Data()).asValue(Identity.self)
        let lz = try #require(i.evidence.first { $0.field == .runtime })
        #expect(lz.hintCode == "runtime_other_variant" && lz.hintValues == ["minutes": 10, "percent": 10])
        #expect(lz.hint == "Different variant possible: the file runs 10 min (10 %) longer")
        #expect(lz.value == 6600 && lz.comparisonValue == 6000 && lz.comparisonSource == .wikidata && lz.tolerance == 180 && lz.matches == nil)
        #expect(i.evidence.first { $0.field == .title }?.value == "Extended Cut")
        let raw = await fetch("/api/v2/titles/tit-2/identity").body ?? Data()
        #expect(!String(decoding: raw, as: UTF8.self).contains("hint"))
        let q = try JSONValue.readInto(await fetch("/api/v2/sources").body ?? Data()).asValue(Listing<Source>.self)
        #expect(q.items.map(\.unreadable) == [3])
    }
}
