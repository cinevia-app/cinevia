import Foundation
import Testing
import CineviaProtocol
@testable import cinevia_server

/// Protection against request floods and load peaks (server session 17): request limit, `load` in `/server`,
/// ingest during copy operations and streams.
@Suite("Request limit and load", .serialized, .timeLimit(.minutes(3)))
struct RequestLimitTests {
    @Test func bucketFillsItselfAndReportsOnce() {
        let g = RequestLimit(perSecond: 2, peak: 3, reportDistance: 60)
        #expect(g.check("a", now: 100) == .freeSpace)
        #expect(g.check("a", now: 100) == .freeSpace)
        #expect(g.check("a", now: 100) == .freeSpace)
        // Bucket empty: one token arrives after 0.5 s, Retry-After at least 1
        #expect(g.check("a", now: 100) == .refused(waitFor: 1, report: true, previously: 0))
        #expect(g.check("a", now: 100.1) == .refused(waitFor: 1, report: false, previously: 0))
        // another key has its own bucket
        #expect(g.check("b", now: 100.1) == .freeSpace)
        #expect(g.check("a", now: 100.6) == .freeSpace)
        // heavy request (weight 3) waits until three tokens are available
        #expect(g.check("a", weight: 3, now: 100.6) == .refused(waitFor: 2, report: false, previously: 0))
        // after the report interval the next violation counts as new, with the count of the previous ones
        for _ in 0..<3 { _ = g.check("a", now: 200) }
        #expect(g.check("a", now: 200) == .refused(waitFor: 1, report: true, previously: 3))
        #expect(RequestLimit.weight(limit: nil) == 1 && RequestLimit.weight(limit: 50) == 1)
        #expect(RequestLimit.weight(limit: 51) == 2 && RequestLimit.weight(limit: 200) == 4)
        #expect(RequestLimit.weight(limit: .max) == 20 && RequestLimit.weight(limit: .min) == 1)
    }

    /// One request with a huge number ended the whole process, `limit` even without a token.
    @Test func hugeNumbersDoNotEndTheServer() async throws {
        try await HTTPTests.withServer { u in
            let huge = "9223372036854775807"
            for n in [huge, "9223372036854775806", "-9223372036854775808", "9223372036854775808", "1e308"] {
                _ = try await HTTPTests.curl(u, "/api/v2/server?limit=\(n)", register: false)
                for p in ["/titles", "/series", "/progress", "/lists/watchlist", "/genres", "/jobs", "/audit", "/review/duplicates", "/review/matches", "/sources/source/content"] {
                    for q in ["limit=\(n)", "after=s\(n)", "after=a\(n)", "after=s\(n)&limit=2"] {
                        #expect(try await HTTPTests.curl(u, "/api/v2\(p)?\(q)").status != 0, "\(p)?\(q)")
                    }
                }
            }
            #expect(try await HTTPTests.curl(u, "/api/v2/titles?after=s\(huge)").status == 400)
            for (tool, more) in [("search_titles", [:]), ("open_matches", [:]), ("list_series", [:]), ("get_watchlist", [:]), ("get_check_reports", [:]),
                                 ("list_source_content", ["source_id": "source"]), ("list_episodes", ["series_id": "ser-1"])] as [(String, [String: Any])] {
                var a = more
                a["after"] = "s" + huge
                #expect(try await MCPTests.modern(u, "tools/call", ["name": tool, "arguments": a], name: tool).status != 0, "\(tool)")
                a["after"] = nil; a["from"] = Int.max
                #expect(try await MCPTests.modern(u, "tools/call", ["name": tool, "arguments": a], name: tool).status != 0, "\(tool)")
                a["from"] = nil; a["limit"] = Int.max
                #expect(try await MCPTests.modern(u, "tools/call", ["name": tool, "arguments": a], name: tool).status != 0, "\(tool)")
            }
            #expect(try await HTTPTests.curl(u, "/api/v2/server").status == 200)
        }
    }

    /// The same for every number the protocol knows: each numeric field of a body and each numeric parameter of
    /// `openapi.yaml` with extreme values, then everything that reads what was stored on the way.
    @Test func extremeNumbersInEveryField() async throws {
        try await HTTPTests.withServer(adjust: { d, _ in d.claimWait = 0 }) { u in
            let api = try OpenAPIRequests()
            let z = u.services.access, now = Posix.now
            let tv = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: now)
            let (row, token) = try z.create(name: "tv", permissions: Permission.allCases, device: tv.number, now: now)
            let title = try #require(MCPTests.structure(try await MCPTests.call(u, "search_titles"))["items"] as? [[String: Any]]).compactMap { $0["id"] as? String }
            let file = try #require(u.ids["klein.mkv"]), number = try #require(AccessGrant.number(file, prefix: "dat-"))
            // A job in progress, so that the converter's reports count
            try u.services.catalog.db.withLock {
                try u.services.catalog.db.run("""
                    INSERT INTO job (id, kind, status, creation, created, started, title, variant, editor_token, deadline, deadline_to)
                    VALUES (1, 'convert_video', 'running', '{"kind":"convert_video","title_id":"\(title[0])","file_id":"\(file)","parameter":{"duration":5400}}',
                            \(now), \(now), \(AccessGrant.number(title[0], prefix: "tit-")!), \(number), \(row.number), 300, \(now + 300))
                    """)
            }
            let ids = ["title_id": title[0], "file_id": file, "source_id": "source", "device_id": tv.id, "job_id": "job-1", "profile_id": "pro-1", "list": "watchlist"]
            // What would end the test instead of the server
            let without: Set<String> = ["GET /events", "POST /setup", "DELETE /devices/{device_id}", "DELETE /tokens/{token_id}"]
            let operations = api.operations(ids: ids).filter { !without.contains($0.name) }
            #expect(operations.count > 30, "\(operations.count)")
            for f in ["PUT /progress/{title_id}", "PUT /devices/{device_id}/state", "POST /devices/{device_id}/commands", "PUT /jobs/{job_id}/progress",
                      "POST /playback/negotiate", "PATCH /settings", "PUT /titles/{title_id}/check-reports", "PUT /titles/{title_id}/identity"] {
                #expect(operations.contains { $0.name == f }, "\(f)")
            }
            // `chapters`: the test's film is no real one (`file_unreadable`), whatever the number
            for op in operations {
                let status = try await Self.many(u, op.calls, token: token)
                #expect(status.count == op.calls.count && !status.contains(0), "\(op.name): \(status.count) of \(op.calls.count)")
                for (c, s) in zip(op.calls, status) where s >= 500 && s != 501 && s != 503 && !op.name.hasSuffix("/chapters") { Issue.record("\(op.name) \(c.path) \(c.body ?? ""): \(s)") }
                #expect(try await HTTPTests.curl(u, "/api/v2/health", register: false).status == 200, "\(op.name)")
            }
            for p in ["/titles", "/titles/\(title[0])", "/titles/\(title[0])/check-reports", "/progress", "/devices", "/jobs", "/jobs/overview", "/review", "/settings", "/kids",
                      "/profiles", "/audit", "/metrics", "/export", "/files/\(file)", "/files/\(file)/offset"] {
                #expect(try await HTTPTests.curl(u, "/api/v2" + p).status == 200, "\(p)")
            }
            for (tool, a) in [("continue_watching", [:]), ("list_devices", [:]), ("list_jobs", [:]), ("jobs_overview", [:]), ("check_title", ["title_id": title[0]]),
                              ("get_check_reports", ["title_id": title[0]]), ("get_settings", [:]), ("open_matches", [:])] as [(String, [String: Any])] {
                #expect(try await MCPTests.call(u, tool, a)["isError"] as? Bool == false, "\(tool)")
            }
            #expect(try await HTTPTests.curl(u, "/api/v2/health", register: false).status == 200)
        }
    }

    /// Refused before the body, the request was answered a second time at its end: a client that keeps the connection got it as the
    /// answer to its next request.
    @Test func refusedUploadAnswersOnce() async throws {
        try await HTTPTests.withServer { u in
            for (path, token, status) in [("/api/v2/jobs/job-1/result", u.token, 411), ("/api/v2/jobs/x/result", u.token, 404), ("/api/v2/jobs/job-1/result", "wrong", 411)] {
                // The second request on the same connection gets its own answer
                let answers = try await Self.many(u, [.init(method: "put", path: path, body: nil), .init(method: "get", path: "/api/v2/health", body: nil)], token: token)
                #expect(answers == [status, 200], "\(path): \(answers)")
            }
            #expect(try await HTTPTests.curl(u, "/api/v2/health", register: false).status == 200)
        }
    }

    /// Many requests with one curl on one connection; returns the status of each.
    static func many(_ u: HTTPTests.Environment, _ calls: [OpenAPIRequests.Call], token: String) async throws -> [Int] {
        func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let file = u.base + "/many-\(UUID().uuidString)"
        try calls.map { c in
            var l = ["url = " + quoted(u.url(c.path)), "request = \(c.method.uppercased())", "header = " + quoted("Authorization: Bearer \(token)"),
                     "silent", "insecure", "http1.1", "globoff", "max-time = 20", "output = /dev/null", #"write-out = "%{http_code}\n""#]
            if let b = c.body { l += ["header = \"content-type: application/json\"", "data-binary = " + quoted(b)] }
            return l.joined(separator: "\n")
        }.joined(separator: "\nnext\n").write(toFile: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: file) }
        let p = Process(), out = u.base + "/many.txt"
        FileManager.default.createFile(atPath: out, contents: nil)
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-K", file]
        p.standardOutput = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
        try await p.runLet()
        return try String(contentsOfFile: out, encoding: .utf8).split(separator: "\n").compactMap { Int($0) }
    }

    @Test func cpuCounterFromProcStat() {
        let z = LoadStatus.cpuCounter("cpu  100 0 50 800 40 5 5 0 0 0\ncpu0 1 2 3 4 5\n")
        #expect(z?.total == 1000 && z?.iowait == 40)
        #expect(LoadStatus.cpuCounter("intr 1 2 3") == nil)
    }

    @Test func catalogRoutesGet429MediaNot() async throws {
        // The limit's clock stands still: under load (full run, 42 s instead of 2 s) the bucket would otherwise
        // refill between the curl calls, and no 429 came
        try await HTTPTests.withServer(adjust: { d, _ in d.requestLimit = RequestLimit(perSecond: 1, peak: 3, clock: { 1000 }) }) { u in
            // curl opens a new connection per request: the token counts
            var status: [Int] = []
            var refused: HTTPTests.Response?
            for _ in 0..<6 {
                let a = try await HTTPTests.curl(u, "/api/v2/titles?limit=1")
                status.append(a.status)
                if a.status == 429, refused == nil { refused = a }
            }
            #expect(status == [200, 200, 200, 429, 429, 429])
            let a = try #require(refused)
            #expect(Int(a.header["retry-after"] ?? "") ?? 0 >= 1)
            let f = try JSONSerialization.jsonObject(with: Data(a.body)) as? [String: Any]
            #expect(f?["code"] as? String == "too_many_requests" && f?["detail_code"] as? String == "request_limit")
            #expect((f?["detail_values"] as? [String: Any])?["per_second"] as? Int == 1)
            // Stream, images and events do not count
            let dat = try #require(u.ids["klein.mkv"])
            for _ in 0..<5 {
                #expect(try await HTTPTests.curl(u, "/api/v2/files/\(dat)/stream", ["-r", "0-9"]).status == 206)
            }
            // one violation, one audit line and one log line
            let audit = u.services.audit.items(limit: 50).filter { $0.kind == "request_limit" }
            #expect(audit.count == 1 && audit.first?.from.hasPrefix("token:tok-") == true)
            #expect(u.transcript.all.filter { $0.contains("Request limit:") }.count == 1)
            // Load: the stream just now counts as running
            let s = try HTTPTests.decoder.decode(ServerDetails.self, from: Data(try await HTTPTests.curl(u, "/api/v2/server", register: false).body))
            #expect(s.last?.loadavg?.count == 3 && s.last?.cores ?? 0 >= 1 && s.last?.streamRunning == true)
            #expect(s.last?.catalogMs != nil)
            #if os(Linux)
            #expect(s.last?.iowaitPercent != nil)
            #endif
        }
    }

    @Test func withoutTokenCountsTheConnection() async throws {
        try await HTTPTests.withServer(adjust: { d, _ in d.requestLimit = RequestLimit(perSecond: 1, peak: 2, clock: { 1000 }) }) { u in
            // several requests on one connection (curl with several URLs keeps it open)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "--http1.1", "-k", "-w", "%{http_code}\n"]
                + (0..<4).flatMap { _ in ["-o", "/dev/null", u.url("/api/v2/server")] }
            let off = Pipe()
            p.standardOutput = off
            try await p.runLet()
            let codes = String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
            #expect(codes == ["200", "200", "429", "429"])
            #expect(u.services.audit.items(limit: 50).first { $0.kind == "request_limit" }?.from.hasPrefix("address:") == true)  // language-check: german-data (audit source prefix the server writes)
            // a new connection has its own bucket
            #expect(try await HTTPTests.curl(u, "/api/v2/server", register: false).status == 200)
        }
    }

    @Test func growingFileRemainsWithoutTech() async throws {
        try await withTempDirectory { v in
            let q = v + "/source"
            try writeFile(q + "/finished.mkv", (0..<1000).map { UInt8($0 % 256) })
            try writeFile(q + "/copy.mkv", [0x1A, 0x45, 0xDF, 0xA3])
            // rsync writes to a hidden temp name and renames at the end
            try writeFile(q + "/.Movie.mkv.Xa81bQ", [0x1A, 0x45, 0xDF, 0xA3])
            let catalog = try Catalog(path: v + "/catalog.sqlite")
            catalog.secondLookSeconds = 0.4
            // Copy in progress: a bit more every 50 ms
            let writer = Task.detached {
                let h = try FileHandle(forWritingTo: URL(fileURLWithPath: q + "/copy.mkv"))
                while !Task.isCancelled {
                    h.seekToEndOfFile(); h.write(Data(repeating: 0, count: 4096))
                    try? await Task.sleep(for: .milliseconds(50))
                }
                try h.close()
            }
            let e = try await catalog.ingest(Catalog.sources(off: [q]))
            writer.cancel()
            _ = await writer.result
            #expect(e.total == 2 && e.stillWritten == 1)
            #expect(try catalog.variantIds().keys.sorted() == ["finished.mkv"])
            // Copy finished: the next run adds it
            let e2 = try await catalog.ingest(Catalog.sources(off: [q]))
            #expect(e2.stillWritten == 0)
            #expect(try catalog.variantIds().keys.sorted() == ["copy.mkv", "finished.mkv"])
        }
    }
}
