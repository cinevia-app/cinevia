import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

private func json(_ u: H.Environment, _ method: String, _ path: String, _ text: String) async throws -> H.Response {
    try await H.curl(u, path, ["-X", method, "-H", "content-type: application/json", "--data-binary", text])
}

private func code(_ a: H.Response) -> String? {
    (try? JSONDecoder().decode(Problem.self, from: Data(a.body)))?.detailValues?["message_code"]?.text
}

/// `recognize_subtitles` on the server (server session 46, docs/converter.md): accept the job, hand it only to converters
/// that support the kind, check the WebVTT and put it next to the file as `.ocr.vtt`; images for text recognition.
@Suite("Recognize subtitles", .serialized, .timeLimit(.minutes(3)))
struct RecognizeSubtitlesTests {
    @Test func jobResultAndFile() async throws {
        try await H.withServer { u in
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(AccessGrant.number(dat, prefix: "dat-"))
            let tech = #"{"container":"mkv","video":{"codec":"h264","width":720,"height":576,"frame_rate":25,"hdr":["sdr"]},"audio":[],"subtitles":[{"track":3,"format":"vobsub","language":"ger"},{"track":4,"format":"srt","language":"eng"},{"track":5,"format":"pgs"}],"duration":60}"#
            let k = u.services.catalog
            try k.db.run("UPDATE variant SET tech = '\(tech)' WHERE id = \(n)")
            k.forget()

            func create(_ p: String) async throws -> H.Response {
                try await json(u, "POST", "/api/v2/jobs", #"{"kind": "recognize_subtitles", "file_id": "\#(dat)", "parameter": \#(p)}"#)
            }
            #expect(code(try await create(#"{"track": 4}"#)) == "track_no_image")
            #expect(code(try await create(#"{"track": 9}"#)) == "track_unknown")
            #expect(try await create(#"{}"#).status == 400)
            #expect(code(try await create(#"{"track": 3, "language": "xx-yy-zz"}"#)) == "language_code")
            let a = try await create(#"{"track": 3}"#)
            #expect(a.status == 201, "\(a.status) \(u.transcript.all.suffix(3))")
            let job = try WireProtocol.decoder.decode(Job.self, from: Data(a.body))
            #expect(job.parameter?["language"] == "ger" && job.parameter?["tesseract_language"] == "deu" && job.parameter?["format"] == "vobsub")
            // the same one again: 200 with the same job
            let b = try await create(#"{"track": 3}"#)
            let equal = try WireProtocol.decoder.decode(Job.self, from: Data(b.body))
            #expect(b.status == 200 && equal.id == job.id)
            // without a language in the track: English for tesseract, language undetermined
            let without = try WireProtocol.decoder.decode(Job.self, from: Data(try await create(#"{"track": 5, "language": "fr"}"#).body))
            #expect(without.parameter?["language"] == "fre" && without.parameter?["tesseract_language"] == "fra" && without.parameter?["format"] == "pgs")
            #expect(try await json(u, "DELETE", "/api/v2/jobs/\(without.id)", "").status == 200)

            // only to converters that explicitly support the kind
            #expect(try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {}, "deadline": 60}"#).status == 204)
            #expect(try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"kinds": ["thumbnail"]}, "deadline": 60}"#).status == 204)
            let fetched = try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"kinds": ["recognize_subtitles"]}, "deadline": 60}"#)
            #expect(fetched.status == 200 && (try? WireProtocol.decoder.decode(Job.self, from: Data(fetched.body)))?.id == job.id)

            func result(_ text: String, type: String = "text/vtt") async throws -> H.Response {
                let file = u.base + "/result-\(text.utf8.count).vtt"
                try Data(text.utf8).write(to: URL(fileURLWithPath: file))
                return try await H.curl(u, "/api/v2/jobs/\(job.id)/result", ["-X", "PUT", "-H", "content-type: \(type)", "--data-binary", "@" + file])
            }
            #expect(code(try await result("hello")) == "subtitle_invalid")
            #expect(code(try await result("WEBVTT\n\n00:00:05.000 --> 00:00:04.000\nwrong\n")) == "subtitle_invalid")
            #expect(code(try await result("WEBVTT\n\n00:59:00.000 --> 00:59:02.000\ntoo late\n")) == "subtitle_invalid")
            #expect(code(try await result("WEBVTT\n\n")) == "subtitle_invalid")
            let text = "WEBVTT\n\n00:00:01.000 --> 00:00:03.500\nHello world\n\n00:01.000 --> 00:04.000 line:10%\nTop\n\n00:00:10.000 --> 00:00:12.000\nÄrger über Öl\n"  // language-check: german-data
            let ok = try await result(text)
            #expect(ok.status == 201, "\(String(decoding: ok.body, as: UTF8.self))")
            let done = try WireProtocol.decoder.decode(Job.self, from: Data(ok.body))
            #expect(done.status == .done && done.message == "Subtitles recognized: klein.de.ocr.vtt")
            #expect(done.messageCode == "subtitles_recognized" && done.messageValues?["file"]?.text == "klein.de.ocr.vtt")
            let stored = u.base + "/source/klein.de.ocr.vtt"
            #expect(String(decoding: try Data(contentsOf: URL(fileURLWithPath: stored)), as: UTF8.self) == text)
            // done: no second result
            #expect(try await result(text).status == 409)

            // afterwards the file is a track from 10001 on
            let tracks = try await H.curl(u, "/api/v2/files/\(dat)/subtitles")
            #expect(String(decoding: tracks.body, as: UTF8.self).contains(#""file":"klein.de.ocr.vtt""#), "\(String(decoding: tracks.body, as: UTF8.self))")
            // and marked as detected (server session 64); tracks in the container and other files do not carry the field
            let list = try WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: Data(tracks.body))
            #expect(list.items.filter { $0.detected == true }.map(\.file) == ["klein.de.ocr.vtt"])
            #expect(list.items.filter { $0.file != "klein.de.ocr.vtt" }.allSatisfy { $0.detected == nil })
            // ... and it is text: no second recognition (S76 with a converter that has tesseract; server session 50)
            #expect(code(try await create(#"{"track": 10001}"#)) == "track_no_image")
            #expect(code(try await create(#"{"track": 10002}"#)) == "track_unknown")
        }
    }

    @Test func notInDiscImages() async throws {
        try await H.withServer { u in
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(AccessGrant.number(dat, prefix: "dat-"))
            let tech = #"{"container":"iso","subtitles":[{"track":32,"format":"vobsub","language":"ger"}],"audio":[]}"#
            try u.services.catalog.db.run("UPDATE variant SET tech = '\(tech)' WHERE id = \(n)")
            u.services.catalog.forget()
            let a = try await json(u, "POST", "/api/v2/jobs", #"{"kind": "recognize_subtitles", "file_id": "\#(dat)", "parameter": {"track": 32}}"#)
            #expect(code(a) == "recognize_subtitles_only_file")
        }
    }

    @Test func namesNewAndDetected() async throws {
        try await withTempDirectory { v in
            let movie = v + "/Film (2001).mkv"
            try writeFile(movie, [1])
            #expect(Catalog.detectedPath(video: movie, language: "ger") == v + "/Film (2001).de.ocr.vtt")
            #expect(Catalog.detectedPath(video: movie, language: "und") == v + "/Film (2001).ocr.vtt")  // language-check: german-data
            try writeFile(v + "/Film (2001).de.ocr.vtt", [1])
            #expect(Catalog.detectedPath(video: movie, language: "ger") == v + "/Film (2001).de.ocr-2.vtt")
            // never over an existing file
            #expect(throws: (any Error).self) { try Posix.writeNew(v + "/Film (2001).de.ocr.vtt", [2]) }
            try Posix.writeNew(v + "/Film (2001).de.ocr-2.vtt", Array("WEBVTT\n".utf8))
            let d = SubtitleFiles.find(video: movie)
            #expect(d.map(\.name) == ["Film (2001).de.ocr-2.vtt", "Film (2001).de.ocr.vtt"])
            #expect(d.allSatisfy { $0.detected && $0.language == "ger" && $0.format == .webvtt })
            #expect(!SubtitleFiles.detected("Film (2001).de.srt", base: "Film (2001)"))
        }
    }

    /// Dark text on white, opaque, twice as large; the transparent part and the dark outline become white.
    @Test func imageForTheTextRecognition() {
        let colors: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)] = [(0, 0, 0, 0), (255, 255, 255, 255), (0, 0, 0, 255), (255, 255, 255, 128)]
        let t = PNG.textRecognition(width: 2, height: 1, colors: colors, pixel: [1, 0])
        #expect(t.width == 4 && t.height == 2 && t.pixel == [1, 1, 0, 0, 1, 1, 0, 0])
        #expect(t.colors.map(\.r) == [255, 0, 255, 127] && t.colors.allSatisfy { $0.a == 255 && $0.r == $0.g && $0.g == $0.b })
        let png = PNG.palette(width: 2, height: 1, colors: colors, pixel: [1, 0], ocr: true)
        // IHDR: 4 x 2
        #expect(Array(png[16..<24]) == [0, 0, 0, 4, 0, 0, 0, 2])

        // with border (server session 51): the first white of the palette (here the transparent one), the image in the middle
        let r = PNG.textRecognition(width: 2, height: 1, colors: colors, pixel: [1, 0], border: 1)
        #expect(r.width == 6 && r.height == 4 && r.colors.count == 4)
        let w: UInt8 = 0
        // without white in the palette (light text becomes black): appended
        let withoutWhite = PNG.textRecognition(width: 1, height: 1, colors: [(255, 255, 255, 255)], pixel: [0], border: 1)
        #expect(withoutWhite.colors.count == 2 && withoutWhite.colors[1].r == 255 && withoutWhite.pixel[0] == 1 && withoutWhite.pixel[5] == 0 && withoutWhite.colors[0].r == 0)
        #expect(r.pixel == [w, w, w, w, w, w,
                            w, 1, 1, 0, 0, w,
                            w, 1, 1, 0, 0, w,
                            w, w, w, w, w, w])
        let withBorder = PNG.palette(width: 2, height: 1, colors: colors, pixel: [1, 0], ocr: true, border: 16)
        #expect(Array(withBorder[16..<24]) == [0, 0, 0, 36, 0, 0, 0, 34])
        // full palette: no room for a new color, the border takes the brightest
        let full = (0..<256).map { i -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) in (UInt8(i), UInt8(i), UInt8(i), 255) }
        let v = PNG.textRecognition(width: 1, height: 1, colors: full, pixel: [200], border: 2)
        #expect(v.colors.count == 256 && v.colors[Int(v.pixel[0])].r == 255 && v.pixel[2 * 6 + 2] == 200)
        // capped above the limit
        #expect(PNG.textRecognition(width: 1, height: 1, colors: colors, pixel: [1], border: 1000).width == 2 + 2 * PNG.atMostBorder)
    }

    /// `?border=` only with `rendering=ocr` and only 0 to 64; the image grows by twice the border.
    @Test func imageWithBorderOverHTTP() async throws {
        // VobSub in Matroska, generated in the test (the test media are missing on the CI runner)
        try await HTTPTests.withServer(source: { q in try writeFile(q + "/ImageSample.mkv", FuzzReaderTests.subtitleMKV(algo: 0)) }) { u in
            let d = try #require(u.ids["ImageSample.mkv"])
            let list = try await HTTPTests.curl(u, "/api/v2/files/\(d)/subtitles")
            let track = try #require(((try? JSONSerialization.jsonObject(with: Data(list.body)) as? [String: Any])?["items"] as? [[String: Any]])?
                .first?["track"] as? Int, "\(String(decoding: list.body, as: UTF8.self))")
            let path = "/api/v2/files/\(d)/subtitles/\(track)/images/"
            let plan = try await HTTPTests.curl(u, "/api/v2/files/\(d)/subtitles/\(track)?format=images")
            guard plan.status == 200, let number = (try? JSONSerialization.jsonObject(with: Data(plan.body)) as? [String: Any])
                .flatMap({ ($0["items"] as? [[String: Any]])?.first?["number"] as? Int }) else {
                Issue.record("schedule: \(plan.status)"); return
            }
            func dimensions(_ a: HTTPTests.Response) -> [UInt8] { Array(a.body[16..<24]) }
            func bigEndian(_ b: ArraySlice<UInt8>) -> Int { b.reduce(0) { $0 << 8 | Int($1) } }
            let ocr = try await HTTPTests.curl(u, path + "\(number)?rendering=ocr")
            let border = try await HTTPTests.curl(u, path + "\(number)?rendering=ocr&border=16")
            #expect(ocr.status == 200 && border.status == 200)
            let o = dimensions(ocr), r = dimensions(border)
            #expect(bigEndian(r[0..<4]) == bigEndian(o[0..<4]) + 32 && bigEndian(r[4..<8]) == bigEndian(o[4..<8]) + 32)
            #expect(try await HTTPTests.curl(u, path + "\(number)?border=16").status == 400)
            #expect(try await HTTPTests.curl(u, path + "\(number)?rendering=ocr&border=65").status == 400)
            #expect(try await HTTPTests.curl(u, path + "\(number)?rendering=ocr&border=-1").status == 400)
        }
    }

    @Test func webvttCheck() throws {
        #expect(throws: (any Error).self) { try Catalog.webvttCheck([0xFF, 0xFE] + Array("WEBVTT\n".utf8), duration: nil) }
        #expect(throws: (any Error).self) { try Catalog.webvttCheck(Array("WEBVTT\n\n00:00:02.000 --> 00:00:03.000\nb\n\n00:00:01.000 --> 00:00:04.000\na\n".utf8), duration: nil) }
        let withBOM = try Catalog.webvttCheck([0xEF, 0xBB, 0xBF] + Array("WEBVTT\r\n\r\n00:00:01.000 --> 00:00:02.000\r\nx\r\n".utf8), duration: 10)
        #expect(withBOM.hasPrefix("WEBVTT"))
        #expect(Catalog.time("01:02:03.500") == 3723.5 && Catalog.time("02:03.250") == 123.25 && Catalog.time("1:60.000") == nil)
    }
}
