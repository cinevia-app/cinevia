import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

private func json(_ u: H.Environment, _ method: String, _ path: String, _ text: String, token: String? = nil) async throws -> H.Response {
    var a = ["-X", method, "-H", "content-type: application/json", "--data-binary", text]
    if let t = token { a += ["-H", "Authorization: Bearer \(t)"] }
    return try await H.curl(u, path, a, register: token == nil)
}

/// Brief 14 step 3: `GET /jobs?status=error` with `message_code`, `POST /jobs/{id}/retry`.
@Suite("Retrying jobs", .serialized, .timeLimit(.minutes(3)))
struct JobRetryTests {
    /// protocol/openapi.yaml: `target.frame_rate` for smooth. `parameter.frame_rate`, the older place, stays valid and wins.
    @Test func smoothToTheFrameRateOfTheTarget() async throws {
        try await H.withServer { u in
            let dat = try #require(u.ids["klein.mkv"])
            let tech = #"{"container":"mkv","video":{"codec":"h264","width":320,"height":240,"frame_rate":25,"hdr":["sdr"]},"audio":[{"track":2,"codec":"dts","channels":6},{"track":3,"codec":"dts","channels":6}],"subtitles":[],"duration":10}"#
            let k = u.services.catalog
            try k.db.run("UPDATE variant SET tech = '\(tech)' WHERE id = \(try #require(AccessGrant.number(dat, prefix: "dat-")))")
            k.forget()
            func create(_ rest: String) async throws -> (Int, Job?) {
                let r = try await json(u, "POST", "/api/v2/jobs", #"{"file_id": "\#(dat)", \#(rest)}"#)
                return (r.status, try? WireProtocol.decoder.decode(Job.self, from: Data(r.body)))
            }
            let target = try await create(#""kind": "smooth", "target": {"frame_rate": 48}"#)
            #expect(target.0 == 201 && target.1?.parameter?["frame_rate"] == 48, "\(target)")
            #expect(try await create(#""kind": "smooth", "target": {"frame_rate": 59.94}"#).1?.parameter?["frame_rate"] == 59.94)
            #expect(try await create(#""kind": "smooth", "parameter": {"frame_rate": 50}"#).1?.parameter?["frame_rate"] == 50)
            #expect(try await create(#""kind": "smooth", "target": {"frame_rate": 48}, "parameter": {"frame_rate": 50}"#).1?.parameter?["frame_rate"] == 50)
            #expect(try await create(#""kind": "smooth""#).1?.parameter?["frame_rate"] == 60)
            #expect(try await create(#""kind": "smooth", "target": {"frame_rate": 25}"#).0 == 400)   // the movie has that already
            let audio = try await create(#""kind": "convert_audio", "target": {"audio": "eac3", "tracks": [3]}"#)
            #expect(audio.1?.parameter?["tracks"] == .list([.whole(3)]), "\(audio)")
        }
    }

    @Test func retryAfterCancelAndError() async throws {
        try await H.withServer { u in
            let dat = try #require(u.ids["klein.mkv"])
            // tech as for a 25 fps movie (the dummy has none that can be read)
            let tech = #"{"container":"mkv","video":{"codec":"h264","width":320,"height":240,"frame_rate":25,"hdr":["sdr"]},"audio":[],"subtitles":[],"duration":10}"#
            let k = u.services.catalog
            try k.db.run("UPDATE variant SET tech = '\(tech)' WHERE id = \(try #require(AccessGrant.number(dat, prefix: "dat-")))")
            k.forget()

            let a = try await json(u, "POST", "/api/v2/jobs", #"{"kind": "smooth", "file_id": "\#(dat)", "parameter": {"frame_rate": 50}}"#)
            #expect(a.status == 201, "\(u.transcript.all.suffix(3))")
            let first = try WireProtocol.decoder.decode(Job.self, from: Data(a.body))
            // open: not retryable
            let open = try await json(u, "POST", "/api/v2/jobs/\(first.id)/retry", "")
            #expect(open.status == 409 && String(decoding: open.body, as: UTF8.self).contains("job_not_retryable"))
            #expect(try await json(u, "DELETE", "/api/v2/jobs/\(first.id)", "").status == 200)

            // without manage: 403; unknown: 404
            let (_, readFile) = try u.services.access.create(name: "Read only", permissions: [.read], now: Posix.now)
            #expect(try await json(u, "POST", "/api/v2/jobs/\(first.id)/retry", "", token: readFile).status == 403)
            #expect(try await json(u, "POST", "/api/v2/jobs/job-99999/retry", "").status == 404)
            #expect(try await json(u, "GET", "/api/v2/jobs/\(first.id)/retry", "").status == 405)

            // canceled: created anew, same creation, Location pointing to the new one
            let w = try await json(u, "POST", "/api/v2/jobs/\(first.id)/retry", "")
            #expect(w.status == 201)
            let new = try WireProtocol.decoder.decode(Job.self, from: Data(w.body))
            #expect(new.id != first.id && new.status == .waiting && new.kind == .smooth && new.fileId == dat)
            #expect(new.parameter?["frame_rate"] == 50 && new.target == first.target && w.header["location"] == "/api/v2/jobs/\(new.id)")
            // once more: the same one is already open, 200 with it
            let again = try await json(u, "POST", "/api/v2/jobs/\(first.id)/retry", "")
            #expect(try again.status == 200 && (try WireProtocol.decoder.decode(Job.self, from: Data(again.body)).id) == new.id)

            // error with a code: in the list with message_code, retryable
            let n = try #require(AccessGrant.number(new.id, prefix: "job-"))
            try k.db.run("UPDATE job SET status = 'error', message = 'Space low', message_code = 'space_low', finished = 1 WHERE id = \(n)")
            let list = try await H.curl(u, "/api/v2/jobs?status=error")
            let failure = try WireProtocol.decoder.decode(Listing<Job>.self, from: Data(list.body)).items
            #expect(failure.map(\.id) == [new.id] && failure.first?.messageCode == "space_low")
            #expect(String(decoding: list.body, as: UTF8.self).contains(#""message_code":"space_low""#))
            let third = try await json(u, "POST", "/api/v2/jobs/\(new.id)/retry", "")
            #expect(third.status == 201)

            // done: not retryable

            try k.db.run("UPDATE job SET status = 'done', finished = 1 WHERE id = \(n)")
            #expect(try await json(u, "POST", "/api/v2/jobs/\(new.id)/retry", "").status == 409)

            let audit = u.services.audit.items(limit: 50).filter { $0.kind == "job_retried" }
            #expect(audit.count == 3 && audit.contains { $0.target == first.id && $0.text == "new as \(new.id)" })
        }
    }
}
