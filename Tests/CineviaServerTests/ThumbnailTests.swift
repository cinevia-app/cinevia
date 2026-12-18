import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests
private let gattaca = NSHomeDirectory() + "/Testdaten/gattaca.img" // language-check: german-data

private func json(_ u: H.Environment, _ method: String, _ path: String, _ text: String) async throws -> H.Response {
    try await H.curl(u, path, ["-X", method, "-H", "content-type: application/json", "--data-binary", text])
}

/// Smallest JPEG the server accepts: SOI, APP0, SOF0 with width and height, EOI (it does not check image data).
func jpegHeader(width: Int, height: Int, fillLevel: Int = 0) -> [UInt8] {
    var b: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 2, 0, 0, 1, 0, 1, 0, 0]
    b += [0xFF, 0xC0, 0x00, 0x11, 0x08, UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8), UInt8(width & 0xFF), 0x03,
          0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01]
    b += Array(repeating: 0, count: fillLevel)
    return b + [0xFF, 0xD9]
}

/// Job `thumbnail` (server session 22): image at 10 % of the runtime as poster fallback.
@Suite("Job thumbnail", .serialized, .timeLimit(.minutes(5)))
struct ThumbnailTests {
    @Test func parameterOnTenPercent() {
        // 4 sections of 300 s and 100 MB, duration 1200 s: 120 s lies at 40 % of the first section
        let fromPoint: [JSONValue] = (0..<4).map { k in .object(["from": .whole(k * 100_000_000), "to": .whole((k + 1) * 100_000_000), "start": .number(Double(k) * 300)]) }
        let p = Catalog.previewParameter(["sections": .list(fromPoint), "duration": .number(1200), "dvd_title": .whole(3), "norm": .text("pal")])
        #expect(p?["second"]?.number == 120 && p?["dvd_title"]?.whole == 3 && p?["width"]?.whole == 600)
        let from = p?["from"]?.whole ?? -1, to = p?["to"]?.whole ?? -1
        #expect(from == 40_000_000 - 40_000_000 % 2048 && to == from + Catalog.previewBytes && from % 2048 == 0)
        // Short title: the range ends at the stream and then starts earlier
        let short = Catalog.previewParameter(["sections": .list([.object(["from": .whole(0), "to": .whole(3_000_000), "start": .number(0)])]), "duration": .number(10)])
        #expect(short?["from"]?.whole == 0 && short?["to"]?.whole == 3_000_000)
        #expect(Catalog.previewParameter(["duration": .number(10)]) == nil)
        // Session 23: positions at 10, 15, 20, 25 %; the first equals from/to/second, 300 s at the start of section 2
        let st = (p?["positions"]?.list ?? []).map { ($0["fraction"]?.number ?? -1, $0["second"]?.number ?? -1, $0["from"]?.whole ?? -1, $0["to"]?.whole ?? -1) }
        #expect(st.map(\.1) == [120, 180, 240, 300] && st.map(\.0) == [0.1, 0.15, 0.2, 0.25], "\(st)")
        #expect(st.first?.2 == from && st.first?.3 == to)
        #expect(st.last?.2 == 100_000_000 - 100_000_000 % 2048 && st.allSatisfy { $0.3 - $0.2 == Catalog.previewBytes && $0.2 % 2048 == 0 })
    }

    @Test func jpegDimensions() {
        #expect(Catalog.jpegDimensions(jpegHeader(width: 600, height: 338)).map { [$0.width, $0.height] } == [600, 338])
        #expect(Catalog.jpegDimensions([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0]) == nil)
        #expect(Catalog.jpegDimensions([0xFF, 0xD8, 0xFF, 0xD9]) == nil)
    }

    /// Over HTTP with Gattaca (in the test without lookup, so without poster): enqueueing counts the title,
    /// creating names the range, claiming only with `kinds: [thumbnail]`, a PNG is rejected, the JPEG completes
    /// the job; afterwards `images/poster` delivers the image, list and detail name it.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func overHTTP() async throws {
        try await H.withServer(source: { q in
            try FileManager.default.copyItem(atPath: gattaca, toPath: q + "/Gattaca (1997).img")  // APFS: clone; a link out of the source no longer counts
        }, adjust: { d, _ in d.claimWait = 1 }) { u in
            let title = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?search=gattaca").body)).items
            let g = try #require(title.first)
            #expect(g.poster == nil)
            let tmp = NSTemporaryDirectory() + "preview-" + UUID().uuidString
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: tmp) }
            #expect(try await H.curl(u, "/api/v2/titles/\(g.id)/images/poster").status == 404)
            // Enqueue (probe): one thumbnail possible, without creating video jobs
            let probe = try await json(u, "POST", "/api/v2/jobs/enqueue?probe=1", #"{"thumbnails": true}"#)
            let e = try WireProtocol.decoder.decode(EnqueueResult.self, from: Data(probe.body))
            #expect(probe.status == 200 && e.thumbnails == 1 && e.new == 1, "\(String(decoding: probe.body, as: UTF8.self))")

            let a = try await json(u, "POST", "/api/v2/jobs", #"{"kind": "thumbnail", "title_id": "\#(g.id)"}"#)
            #expect(a.status == 201, "\(String(decoding: a.body, as: UTF8.self))")
            let job = try WireProtocol.decoder.decode(Job.self, from: Data(a.body))
            let second = try #require(job.parameter?["second"]?.number), duration = try #require(job.parameter?["duration"]?.number)
            #expect(abs(second - duration / 10) < 0.01 && job.target == nil)
            #expect((job.parameter?["to"]?.whole ?? 0) - (job.parameter?["from"]?.whole ?? 0) == Catalog.previewBytes)
            // open: enqueueing does not count it again
            let probe2 = try WireProtocol.decoder.decode(EnqueueResult.self, from: Data(try await json(u, "POST", "/api/v2/jobs/enqueue?probe=1", #"{"thumbnails": true}"#).body))
            #expect(probe2.thumbnails == 0)

            // without kinds (default) and with only convert_video: nothing
            #expect(try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {}, "deadline": 60}"#).status == 204)
            #expect(try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["h264"], "kinds": ["convert_video"]}, "deadline": 60}"#).status == 204)
            let fetched = try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"kinds": ["thumbnail"]}, "deadline": 60}"#)
            #expect(fetched.status == 200 && (try? WireProtocol.decoder.decode(Job.self, from: Data(fetched.body)))?.id == job.id)

            func image(_ b: [UInt8], type: String = "image/jpeg", query: String = "") async throws -> H.Response {
                let file = tmp + "/image-\(b.count)"
                try Data(b).write(to: URL(fileURLWithPath: file))
                return try await H.curl(u, "/api/v2/jobs/\(job.id)/result" + query, ["-X", "PUT", "-H", "content-type: \(type)", "--data-binary", "@" + file])
            }
            #expect(job.parameter?["positions"]?.list?.count == 4)
            let secondValue = try #require(job.parameter?["positions"]?.list?[1]["second"]?.number)
            let png = try await image([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0, count: 100))
            #expect(png.status == 400 && (try? JSONDecoder().decode(Problem.self, from: Data(png.body)))?.detailValues?["message_code"] == .text("image_invalid"), "\(String(decoding: png.body, as: UTF8.self))")
            let large = try await image(jpegHeader(width: 4000, height: 2000))
            #expect(large.status == 400)
            let jpeg = jpegHeader(width: 600, height: 338, fillLevel: 70_000)   // above the JSON limit of 64 KiB
            // ?second= outside the runtime or not a number: 400
            #expect(try await image(jpeg, query: "?second=\(duration + 10)").status == 400)
            #expect(try await image(jpeg, query: "?second=x").status == 400)
            let ok = try await image(jpeg, query: "?second=\(secondValue)")
            #expect(try u.services.catalog.db.withLock { () throws -> Double? in
                let q = try u.services.catalog.db.instruction("SELECT second FROM thumbnail WHERE title = ?")
                q.bindTo(1, Int64(g.id.dropFirst(4))!)
                return try q.line() ? q.decimalOrNil(0) : nil
            } == secondValue)
            #expect(ok.status == 201, "\(String(decoding: ok.body, as: UTF8.self))")
            let done = try WireProtocol.decoder.decode(Job.self, from: Data(ok.body))
            #expect(done.status == .done && done.message == "Thumbnail 600x338")
            // second time: job is done
            #expect(try await image(jpeg).status == 409)

            let poster = try await H.curl(u, "/api/v2/titles/\(g.id)/images/poster")
            #expect(poster.status == 200 && poster.body == jpeg)
            let detail = try WireProtocol.decoder.decode(Title.self, from: Data(try await H.curl(u, "/api/v2/titles/\(g.id)").body))
            #expect(detail.images?.poster == "/api/v2/titles/\(g.id)/images/poster")
            let list = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?search=gattaca").body)).items
            #expect(list.first?.poster == "/api/v2/titles/\(g.id)/images/poster")
            // with a thumbnail no longer a candidate
            let probe3 = try WireProtocol.decoder.decode(EnqueueResult.self, from: Data(try await json(u, "POST", "/api/v2/jobs/enqueue?probe=1", #"{"thumbnails": true}"#).body))
            #expect(probe3.thumbnails == 0)

            // An image for a convert_video job: rejected
            let v = try await json(u, "POST", "/api/v2/jobs", #"{"kind": "convert_video", "title_id": "\#(g.id)", "parameter": {"only_seconds": 60}}"#)
            let va = try WireProtocol.decoder.decode(Job.self, from: Data(v.body))
            u.services.catalog.conversionNightWindow = nil
            #expect(try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["h264"], "kinds": ["convert_video"]}, "deadline": 60}"#).status == 200)
            let file = tmp + "/image-v"
            try Data(jpeg).write(to: URL(fileURLWithPath: file))
            let wrong = try await H.curl(u, "/api/v2/jobs/\(va.id)/result", ["-X", "PUT", "-H", "content-type: image/jpeg", "--data-binary", "@" + file])
            #expect(wrong.status == 400 && (try? JSONDecoder().decode(Problem.self, from: Data(wrong.body)))?.detailValues?["message_code"] == .text("image_only_thumbnail"), "\(String(decoding: wrong.body, as: UTF8.self))")
        }
    }
}
