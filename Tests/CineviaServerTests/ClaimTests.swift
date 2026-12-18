import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Long polling `POST /jobs/claim` (server session 51): a job never goes to a connection the converter
/// has already closed. Before, after a converter ended, the job hung as `running` until the deadline expired
/// (test server: twice, 600 s each).
@Suite("Claim without a claimer", .serialized, .timeLimit(.minutes(3)))
struct ClaimTests {
    /// Sends the whole request and returns the open connection without reading the response.
    static func sendMessage(port: Int, _ request: String) -> Int32 {
        let fd = socket(AF_INET, tcpSocketType, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(port).bigEndian)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r == 0 {
            let b = Array(request.utf8)
            _ = b.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, FuzzRequestsTests.withoutSignal) }
        }
        return fd
    }

    @Test func closedConnectionGetsNoJob() async throws {
        try await HTTPTests.withServer(tls: false, adjust: { d, _ in d.claimWait = 5 }) { u in
            let k = u.services.catalog
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(AccessGrant.number(dat, prefix: "dat-"))
            let tech = #"{"container":"mkv","video":{"codec":"h264","width":720,"height":576,"frame_rate":25,"hdr":["sdr"]},"audio":[],"subtitles":[{"track":3,"format":"vobsub","language":"ger"}],"duration":100}"#
            try k.db.run("UPDATE variant SET tech = '\(tech)' WHERE id = \(n)")
            k.forget()
            let port = u.channel.localAddress!.port!
            func request(_ path: String, _ text: String) -> String {
                "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(u.token)\r\nContent-Type: application/json\r\n"
                    + "Content-Length: \(text.utf8.count)\r\n\r\n\(text)"
            }
            let claim = request("/api/v2/jobs/claim", #"{"supports": {"kinds": ["recognize_subtitles"]}, "deadline": 600}"#)
            // As after a converter ends: three claimers wait (nothing there yet) beyond one round and
            // then close; the server saw the close long before the job appears, but their loops
            // are still running (claimWait 5 s). A claimer that closes immediately ends in the first round already.
            let open = (0..<3).map { _ in Self.sendMessage(port: port, claim) }
            try await Task.sleep(for: .milliseconds(1500))
            for fd in open { close(fd) }
            try await Task.sleep(for: .milliseconds(300))
            let creation = try WireProtocol.decoder.decode(JobCreation.self, from: Data(#"{"kind": "recognize_subtitles", "file_id": "\#(dat)", "parameter": {"track": 3}}"#.utf8))
            let job = try k.jobCreate(try await k.jobPrepare(creation), now: Posix.now).0
            let number = try #require(AccessGrant.number(job.id, prefix: "job-"))
            // The next round of each loop comes after at most 1 s; wait for it, also under load
            try await Task.sleep(for: .milliseconds(2500))
            let a = try #require(try k.job(number))
            #expect(a.status == .waiting, "\(a.status) \(a.message ?? "") \(u.transcript.all.suffix(3))")
            // A connected claimer gets it afterwards as usual. Do not half-close after 1.5 s of silence (default of
            // `raw`): for the server that is a claimer that left and gets no job (CI 30311 under
            // load: `status` nil). So wait up to 20 s here.
            let r = FuzzRequestsTests.raw(port: port, Array(claim.utf8), waitFor: 20)
            #expect(r.status == 200)
            #expect(try k.job(number)?.status == .running)
        }
    }

    /// Confirm receipt (server session 52, brief 46 item 2): a converter with `confirm_receipt` that reports nothing
    /// after claiming (dies while the response is in transit) loses the job after the confirmation deadline,
    /// not only after the 600 s deadline; later reports from it get `409 job_reassigned`. If it confirms,
    /// or does not send the field (older converters), the job stays with it.
    @Test func withoutConfirmationReassigned() async throws {
        try await HTTPTests.withServer(adjust: { d, _ in d.claimWait = 2 }) { u in
            let k = u.services.catalog
            k.receipt.deadline = 0.5
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(AccessGrant.number(dat, prefix: "dat-"))
            let tech = #"{"container":"mkv","video":{"codec":"h264","width":720,"height":576,"frame_rate":25,"hdr":["sdr"]},"audio":[],"subtitles":[{"track":3,"format":"vobsub","language":"ger"}],"duration":100}"#
            try k.db.run("UPDATE variant SET tech = '\(tech)' WHERE id = \(n)")
            k.forget()
            let creation = try WireProtocol.decoder.decode(JobCreation.self, from: Data(#"{"kind": "recognize_subtitles", "file_id": "\#(dat)", "parameter": {"track": 3}}"#.utf8))
            let job = try k.jobCreate(try await k.jobPrepare(creation), now: Posix.now).0
            let number = try #require(AccessGrant.number(job.id, prefix: "job-"))
            func json(_ method: String, _ path: String, _ text: String) async throws -> HTTPTests.Response {
                try await HTTPTests.curl(u, path, ["-X", method, "-H", "content-type: application/json", "--data-binary", text])
            }
            let with = #"{"supports": {"kinds": ["recognize_subtitles"]}, "deadline": 600, "confirm_receipt": true}"#
            let progress = "/api/v2/jobs/\(job.id)/progress"
            /// Wait up to 10 s for a state (under CI load the timer fires later, never earlier).
            func waitFor(_ to: @escaping () throws -> Bool) async throws {
                let beginning = Date()
                while try !to(), Date().timeIntervalSince(beginning) < 10 { try await Task.sleep(for: .milliseconds(50)) }
            }

            // 1. Claimed, nothing reported: waiting again after 0.5 s, counted, in the log
            let a = try await json("POST", "/api/v2/jobs/claim", with)
            #expect(a.status == 200 && String(decoding: a.body, as: UTF8.self).contains(job.id))
            try await waitFor { try k.job(number)?.status == .waiting }
            let w = try #require(try k.job(number))
            #expect(w.status == .waiting && w.message == "Converter did not confirm receipt, waiting again", "\(w)")
            #expect(k.receipt.reassignedStatus[.notConfirmed] == 1 && k.receipt.pending == 0)
            #expect(u.transcript.all.contains { $0.contains("\(job.id): ") && $0.contains("did not confirm receipt within 0.5 s, waiting again and will be reassigned") })
            // 2. The old converter reports after all: 409 job_reassigned, it stops working
            let late = try await json("PUT", progress, #"{"status": "running", "progress": 0}"#)
            #expect(late.status == 409 && String(decoding: late.body, as: UTF8.self).contains(#""code":"job_reassigned""#),
                    "\(late.status) \(String(decoding: late.body, as: UTF8.self))")
            #expect(try k.job(number)?.status == .waiting)
            // 3. Claimed again and confirmed at once: stays with the converter. From here a 4 s confirmation deadline: between
            // claiming and confirming there are two curl calls, under load more than 0.5 s (locally with limited parallelism
            // 2 reassigned instead of 1); afterwards the check runs past the deadline as before
            let deadline = 4.0
            k.receipt.deadline = deadline
            #expect(try await json("POST", "/api/v2/jobs/claim", with).status == 200)
            #expect(try await json("PUT", progress, #"{"status": "running", "progress": 0, "message": "Accepted"}"#).status == 200)
            try await Task.sleep(for: .seconds(deadline + 0.7))
            #expect(try k.job(number)?.status == .running && k.receipt.pending == 0)
            // 4. Older converter without the field: as before, the job stays with it until the deadline
            #expect(try await json("PUT", progress, #"{"status": "waiting"}"#).status == 200)
            #expect(try await json("POST", "/api/v2/jobs/claim", #"{"supports": {"kinds": ["recognize_subtitles"]}, "deadline": 600}"#).status == 200)
            try await Task.sleep(for: .seconds(deadline + 0.7))
            #expect(try k.job(number)?.status == .running && k.receipt.pending == 0)
            #expect(k.receipt.reassignedStatus[.notConfirmed] == 1)
        }
    }

    /// Recheck without a timer (for example when the event loop ended): the next claim or listing resets a job whose
    /// confirmation is overdue; a confirmation from another token does not count.
    @Test func recheckWithoutTimer() async throws {
        try await HTTPTests.withServer(tls: false) { u in
            let k = u.services.catalog
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(AccessGrant.number(dat, prefix: "dat-"))
            let tech = #"{"container":"mkv","video":{"codec":"h264","width":720,"height":576,"frame_rate":25,"hdr":["sdr"]},"audio":[],"subtitles":[{"track":3,"format":"vobsub","language":"ger"}],"duration":100}"#
            try k.db.run("UPDATE variant SET tech = '\(tech)' WHERE id = \(n)")
            k.forget()
            let creation = try WireProtocol.decoder.decode(JobCreation.self, from: Data(#"{"kind": "recognize_subtitles", "file_id": "\#(dat)", "parameter": {"track": 3}}"#.utf8))
            let job = try k.jobCreate(try await k.jobPrepare(creation), now: Posix.now).0
            let number = try #require(AccessGrant.number(job.id, prefix: "job-"))
            _ = try #require(try k.jobClaim(supports: .init(kinds: [.recognizeSubtitles]), deadline: 600, editor: "u", token: 7, now: Posix.now))
            let now = Double(Posix.now)
            k.receipt.expect(number, token: 7, now: now - 10)
            k.receipt.confirm(number, token: 8)                             // other token: does not count
            #expect(k.receipt.pending == 1)
            _ = try k.jobs(status: [], kind: nil, limit: 10, fromPoint: 0, now: Posix.now)
            #expect(try k.job(number)?.status == .waiting && k.receipt.pending == 0)
            #expect(k.receipt.wasRevoked(number, token: 7) && !k.receipt.wasRevoked(number, token: 8))
            #expect(throws: JobError.notAssigned(Message("job_reassigned", ["job_id": .text(job.id), "status": .text("waiting")]))) {
                try k.jobReport(number, JobMessage(status: .running, progress: 0), token: 7, now: Posix.now)
            }
            #expect(throws: JobError.notAssigned(Message("job_not_assigned", ["job_id": .text(job.id), "status": .text("waiting")]))) {
                try k.jobReport(number, JobMessage(status: .running, progress: 0), token: 8, now: Posix.now)
            }
        }
    }

    /// Return only while the job is still assigned to this token and has no result.
    @Test func returnOnlyByOwner() async throws {
        try await HTTPTests.withServer(tls: false) { u in
            let k = u.services.catalog
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(AccessGrant.number(dat, prefix: "dat-"))
            let tech = #"{"container":"mkv","video":{"codec":"h264","width":720,"height":576,"frame_rate":25,"hdr":["sdr"]},"audio":[],"subtitles":[{"track":3,"format":"vobsub","language":"ger"}],"duration":100}"#
            try k.db.run("UPDATE variant SET tech = '\(tech)' WHERE id = \(n)")
            k.forget()
            let creation = try WireProtocol.decoder.decode(JobCreation.self, from: Data(#"{"kind": "recognize_subtitles", "file_id": "\#(dat)", "parameter": {"track": 3}}"#.utf8))
            let job = try k.jobCreate(try await k.jobPrepare(creation), now: Posix.now).0
            let number = try #require(AccessGrant.number(job.id, prefix: "job-"))
            #expect(try k.jobReturn(number, token: 7) == nil)          // waiting anyway
            let fetched = try #require(try k.jobClaim(supports: .init(kinds: [.recognizeSubtitles]), deadline: 600, editor: "u", token: 7, now: Posix.now))
            #expect(fetched.id == job.id && fetched.status == .running)
            #expect(try k.jobReturn(number, token: 8) == nil)          // other token
            #expect(try k.job(number)?.status == .running)
            let back = try #require(try k.jobReturn(number, token: 7))
            #expect(back.status == .waiting && back.message == "Converter was no longer connected, waiting again")
            #expect(try k.jobReturn(number, token: 7) == nil)          // only once
        }
    }
}
