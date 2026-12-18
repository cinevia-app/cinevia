import CineviaProtocol
import Foundation

extension Check {
    /// S78 (server session 52, job 46 item 2): confirm receipt. A converter that dies right after claiming does not hold
    /// the job until the deadline: with `confirm_receipt` the job is back to `waiting` after 5 s, and later reports from
    /// the dead converter get `409 job_reassigned`; with a first report, and without the field (older converters), the job
    /// stays with the converter. Creates a token with `convert` and a `smooth` job and removes both again; only with
    /// `--assignment` and only against a local server with no converter running (a converter that handles `smooth` could
    /// claim the job).
    func s78() async throws {
        guard settings.assignment else { throw Skip(reason: "without --assignment (creates a token and a job; only against a local server)") }
        let t = try token()
        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        guard me.permissions.contains(.maintain), me.permissions.contains(.manage) else { throw Skip(reason: "token without maintain and manage") }

        // Token of the "converter"
        let tn = try await client.request("POST", "/tokens", json: Data(#"{"name": "Check S78 converter", "permissions": ["read", "play", "convert"]}"#.utf8), token: t)
        guard check(tn.status == 201, "POST /tokens: status \(tn.status) (\(tn.text.prefix(200)))") else { return }
        let new = try decode(NewToken.self, tn, "POST /tokens")
        let u = new.token
        var jobId: String?
        defer {
            let k = client
            let a = jobId
            Task { if let a { _ = try? await k.request("DELETE", "/jobs/\(a)", token: t) }; _ = try? await k.request("DELETE", "/tokens/\(new.id)", token: t) }
        }

        // smooth job for a file with a frame rate below 60
        var candidates: [String] = settings.file.map { [$0] } ?? []
        if let sources = try? decode(Listing<Source>.self, try await client.request("GET", "/sources", token: t), "GET /sources").items {
            for q in sources where q.reachable && candidates.count < 30 {
                let a = try await client.request("GET", "/sources/\(q.id)/content?media_kind=video&limit=200", token: t)
                guard a.status == 200, let l = try? WireProtocol.decoder.decode(SourceContent.self, from: a.data) else { continue }
                candidates += l.items.filter { $0.availableReason == nil }.compactMap { $0.fileIds?.first }.prefix(30 - candidates.count)
            }
        }
        var job: Job?
        for d in candidates {
            let a = try await client.request("POST", "/jobs", json: Data(#"{"kind": "smooth", "file_id": "\#(d)", "parameter": {"frame_rate": 60}}"#.utf8), token: t)
            if a.status == 201 { job = try decode(Job.self, a, "POST /jobs smooth"); break }
        }
        guard let job else { throw Skip(reason: "no new smooth job among \(candidates.count) files (all already 60p, already open, or variant exists)") }
        jobId = job.id
        let path = "/jobs/\(job.id)"

        let with = Data(#"{"supports": {"kinds": ["smooth"], "video": ["hevc"]}, "deadline": 600, "confirm_receipt": true, "converter": {"name": "proto-check S78"}}"#.utf8)
        let without = Data(#"{"supports": {"kinds": ["smooth"], "video": ["hevc"]}, "deadline": 600, "converter": {"name": "proto-check S78"}}"#.utf8)
        func claim(_ body: Data) async throws -> Job? {
            let a = try await client.request("POST", "/jobs/claim", json: body, token: u)
            guard check(a.status == 200, "POST /jobs/claim: status \(a.status) instead of 200 (\(a.text.prefix(200)))") else { return nil }
            let x = try decode(Job.self, a, "POST /jobs/claim")
            guard x.id == job.id else {
                // an older waiting smooth job came first: hand it back and stop checking
                _ = try? await client.request("PUT", "/jobs/\(x.id)/progress", json: Data(#"{"status": "waiting"}"#.utf8), token: u)
                throw Skip(reason: "another waiting job \(x.id) was claimed first (handed back)")
            }
            return x
        }
        func status() async throws -> Job { try decode(Job.self, try await client.request("GET", path, token: t), "GET \(path)") }

        // 1. Claim with confirmation, then "die": report nothing
        guard try await claim(with) != nil else { return }
        let beginning = Date()
        var now = try await status()
        while now.status == .running, Date().timeIntervalSince(beginning) < 20 {
            try await Task.sleep(for: .milliseconds(250))
            now = try await status()
        }
        let duration = Date().timeIntervalSince(beginning)
        guard check(now.status == .waiting, "\(job.id) without confirmation after \(Int(duration)) s: status \(now.status.rawValue) instead of waiting (\(now.message ?? "-"))") else { return }
        check(duration >= 4 && duration < 15, "\(job.id) waiting again after \(String(format: "%.1f", duration)) s instead of after about 5 s")
        check(now.message?.lowercased().contains("confirm") == true, "\(job.id): message \(now.message ?? "-")")
        check(now.editor == nil, "\(job.id): editor \(now.editor ?? "-") after being put back")

        // 2. The dead converter reports after all: 409 job_reassigned
        let late = try await client.request("PUT", path + "/progress", json: Data(#"{"status": "running", "progress": 0}"#.utf8), token: u)
        if check(late.status == 409, "PUT \(path)/progress after being put back: status \(late.status) instead of 409") {
            check(late.text.contains("\"job_reassigned\""), "409 without job_reassigned: \(late.text.prefix(300))")
        }

        // 3. Claim again and confirm right away: stays with the converter
        guard try await claim(with) != nil else { return }
        let ok = try await client.request("PUT", path + "/progress", json: Data(#"{"status": "running", "progress": 0, "message": "Accepted"}"#.utf8), token: u)
        check(ok.status == 200, "confirmation PUT \(path)/progress: status \(ok.status) instead of 200 (\(ok.text.prefix(200)))")
        try await Task.sleep(for: .seconds(7))
        let confirmed = try await status()
        check(confirmed.status == .running, "\(job.id) confirmed, after 7 s: status \(confirmed.status.rawValue) instead of running")

        // 4. Older converter without the field: as before, until the deadline
        let freeSpace = try await client.request("PUT", path + "/progress", json: Data(#"{"status": "waiting"}"#.utf8), token: u)
        check(freeSpace.status == 200, "PUT \(path)/progress status waiting: status \(freeSpace.status)")
        guard try await claim(without) != nil else { return }
        try await Task.sleep(for: .seconds(7))
        let old = try await status()
        check(old.status == .running, "\(job.id) without confirm_receipt, after 7 s: status \(old.status.rawValue) instead of running (as before, until the deadline)")

        // Clean up: cancel the job, revoke the token (the defer is only the fallback)
        let d = try await client.request("DELETE", path, token: t)
        check(d.status == 200, "DELETE \(path): status \(d.status) instead of 200")
        jobId = nil
        let w = try await client.request("DELETE", "/tokens/\(new.id)", token: t)
        check(w.status == 204, "DELETE /tokens/\(new.id): status \(w.status) instead of 204")
        k.hints.append("S78: \(job.id) waiting again after \(String(format: "%.1f", duration)) s without confirmation, then 409 job_reassigned; confirmed and without the field it stayed running; job cancelled, token revoked")
    }
}
