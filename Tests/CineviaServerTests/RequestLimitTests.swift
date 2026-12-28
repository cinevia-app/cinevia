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
