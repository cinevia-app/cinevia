import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server


private let movieFile = TestMedia.loose + "/h264_aac.mkv"

/// MCP at `/mcp` against the real catalog, with curl like a client.
@Suite("MCP on the server", .serialized, .timeLimit(.minutes(3)))
struct MCPTests {
    static let version = "2026-07-28"
    static var meta: [String: Any] { [
        "io.modelcontextprotocol/protocolVersion": version,
        "io.modelcontextprotocol/clientCapabilities": [String: Any](),
        "io.modelcontextprotocol/clientInfo": ["name": "test-client", "version": "1"],
    ] }

    /// Request in revision 2026-07-28 (stateless): headers and `_meta` per request.
    static func modern(_ u: HTTPTests.Environment, _ method: String, _ params: [String: Any] = [:], name: String? = nil,
                       token: String? = nil, accept: String = "application/json, text/event-stream") async throws -> HTTPTests.Response {
        var p = params
        p["_meta"] = (params["_meta"] as? [String: Any] ?? [:]).merging(meta) { a, _ in a }
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": p])
        var header = ["MCP-Protocol-Version: \(version)", "Mcp-Method: \(method)", "Accept: \(accept)", "Content-Type: application/json"]
        if let name { header.append("Mcp-Name: \(name)") }
        return try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "--data-binary", String(decoding: body, as: UTF8.self)]
                          + header.flatMap { ["-H", $0] } + ["-H", "Authorization: Bearer \(token ?? u.token)"], register: false)
    }

    static func json(_ a: HTTPTests.Response) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(a.body)) as? [String: Any])
    }

    /// `tools/call`; returns `result`.
    static func call(_ u: HTTPTests.Environment, _ tool: String, _ arguments: [String: Any] = [:], token: String? = nil) async throws -> [String: Any] {
        let a = try await modern(u, "tools/call", ["name": tool, "arguments": arguments], name: tool, token: token)
        #expect(a.status == 200)
        return try #require(try await json(a)["result"] as? [String: Any])
    }

    static func structure(_ r: [String: Any]) -> [String: Any] { r["structuredContent"] as? [String: Any] ?? [:] }
    static func text(_ r: [String: Any]) -> String { ((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }

    static func movie(_ q: String) throws {
        try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: movieFile, toPath: q + "/Film (2020).mkv")
    }

    @Test func registrationAndToolList() async throws {
        try await HTTPTests.withServer { u in
            // Without or with a wrong token: 401 like REST
            let without = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "-H", "content-type: application/json", "--data-binary", "{}"], register: false)
            #expect(without.status == 401 && without.header["www-authenticate"] == "Bearer")
            #expect(try await Self.modern(u, "tools/list", token: "mh1_wrong").status == 401)
            // Foreign origin (DNS rebinding): 403
            let foreign = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "-H", "Origin: https://evil.example", "-H", "content-type: application/json",
                                               "--data-binary", "{}"])
            #expect(foreign.status == 403)

            let d = try Self.json(try await Self.modern(u, "server/discover"))
            let r = try #require(d["result"] as? [String: Any])
            #expect((r["supportedVersions"] as? [String])?.first == Self.version)
            #expect(((r["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: Any])?["name"] as? String == "cinevia")

            let l = try Self.json(try await Self.modern(u, "tools/list"))
            let names = ((l["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            #expect(Set(names) == ["search_titles", "check_title", "open_matches", "set_match",
                                   "confirm_match", "scan_source", "create_job", "create_jobs", "get_check_reports",
                                   "list_genres", "list_series", "list_episodes", "get_offset", "set_offset",
                                   "decide_duplicates", "get_watchlist", "set_watchlist", "list_profiles", "enqueue_dvds",
                                   "get_settings", "set_settings", "clean_up_source", "jobs_overview",
                                   "cancel_job", "retry_job", "list_source_content", "get_source_findings", "check_update", "install_update",
                                   "open_stills", "approve_still", "discard_still", "diagnose", "create_report",
                                   "pending_pairings", "status", "help", "list_devices", "list_jobs",
                                   "continue_watching", "read_log", "prepare_action", "read_performance",
                                   "start_playback", "control_playback"])

            // Token with read only: reading works, maintaining does not (as a tool error, so the model sees it)
            let (_, reader) = try u.services.access.create(name: "Reader", permissions: [.read], now: Posix.now)
            let s = try await Self.call(u, "search_titles", ["search": "klien"], token: reader)   // language-check: german-data (typo of the fixture file name klein.mkv from HTTPTests)
            #expect(s["isError"] as? Bool == false)
            #expect((Self.structure(s)["items"] as? [[String: Any]])?.first?["title"] as? String == "klein")   // language-check: german-data (fixture file klein.mkv from HTTPTests)
            let tid = try #require((Self.structure(s)["items"] as? [[String: Any]])?.first?["id"] as? String)
            let forbidden = try await Self.call(u, "set_match", ["title_id": tid, "year": 2001], token: reader)
            #expect(forbidden["isError"] as? Bool == true && Self.text(forbidden).contains("maintain"))
            let (_, converter) = try u.services.access.create(name: "Converter", permissions: [.convert], now: Posix.now)
            #expect(try await Self.modern(u, "tools/list", token: converter).status == 403)

            // Resources
            let res = try Self.json(try await Self.modern(u, "resources/list"))
            let uris = ((res["result"] as? [String: Any])?["resources"] as? [[String: Any]])?.compactMap { $0["uri"] as? String } ?? []
            #expect(uris.contains("cinevia://catalog") && uris.contains("cinevia://sources"))
            let uri = "cinevia://titles/\(tid)"
            let read = try Self.json(try await Self.modern(u, "resources/read", ["uri": uri], name: uri))
            let content = ((read["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            let t = try WireProtocol.decoder.decode(Title.self, from: Data(content.utf8))
            #expect(t.id == tid && t.identity.title == "klein" && t.variants.count == 1)   // language-check: german-data (fixture file klein.mkv)
            let missing = try await Self.modern(u, "resources/read", ["uri": "cinevia://titles/tit-999"], name: "cinevia://titles/tit-999")
            let missingJSON = try Self.json(missing)
            #expect(missing.status == 200 && missingJSON["error"] != nil)

            // Wrong tool input: error with message, no crash
            let wrong = try await Self.call(u, "check_title", ["title_id": "tit-999"])
            #expect(wrong["isError"] as? Bool == true && Self.text(wrong).contains("tit-999"))
        }
    }

    /// Genres, series, episodes, offset, duplicate movies and the filters of search_titles (as in REST).
    @Test func toolsLikeREST() async throws {
        try await HTTPTests.withServer(source: { q in
            try writeFile(q + "/Matrix (1999).mkv", [1])
            try writeFile(q + "/archive/the-matrix/the-matrix.img", [2, 3])
            try writeFile(q + "/Series/X Files - S01E01 - Pilot.mkv", [4])
            try writeFile(q + "/Series/X Files - S01E02 - Deep Throat.mkv", [5])
        }) { u in
            let g = try await Self.call(u, "list_genres", ["language": "en"])
            #expect(g["isError"] as? Bool == false && Self.structure(g)["language"] as? String == "eng")
            #expect(try await Self.call(u, "list_genres", ["language": "fr"])["isError"] as? Bool == true)

            // Watchlist of the MCP token: set, read, remove
            let watchlisted = try await Self.call(u, "set_watchlist", ["title_id": "tit-1", "watchlisted": true])
            #expect(watchlisted["isError"] as? Bool == false && Self.structure(watchlisted)["watchlisted"] as? Bool == true)
            let ml = Self.structure(try await Self.call(u, "get_watchlist", [:]))
            #expect((ml["items"] as? [[String: Any]])?.first?["title_id"] as? String == "tit-1")
            #expect(try await Self.call(u, "set_watchlist", ["title_id": "tit-999", "watchlisted": true])["isError"] as? Bool == true)
            #expect(Self.structure(try await Self.call(u, "set_watchlist", ["title_id": "tit-1", "watchlisted": false]))["watchlisted"] as? Bool == false)

            let all = try await Self.call(u, "search_titles", ["sort": "name", "limit": 2])
            #expect((Self.structure(all)["items"] as? [[String: Any]])?.count == 2)
            #expect(Self.structure(all)["next"] != nil)
            let second = try await Self.call(u, "search_titles", ["sort": "name", "limit": 2, "from": 2])
            #expect((Self.structure(second)["items"] as? [[String: Any]])?.isEmpty == false)
            // after (cursor continuation, 1.0.0-rc.1) gives the same page as the deprecated from
            let next = try #require(Self.structure(all)["next"] as? String)
            let perAfter = try await Self.call(u, "search_titles", ["sort": "name", "limit": 2, "after": next])
            #expect(((Self.structure(perAfter)["items"] as? [[String: Any]])?.map { $0["id"] as? String })
                    == ((Self.structure(second)["items"] as? [[String: Any]])?.map { $0["id"] as? String }))
            #expect(try await Self.call(u, "search_titles", ["after": "two"])["isError"] as? Bool == true)
            let notPresent = Self.structure(try await Self.call(u, "search_titles", ["available": false]))
            #expect((notPresent["items"] as? [[String: Any]])?.allSatisfy { $0["available"] as? Bool == false && $0["available_reason"] != nil } == true)
            for wrong in [["sort": "trending"], ["fsk": 7], ["year_from": 2000, "year_to": 1990]] as [[String: Any]] {
                #expect(try await Self.call(u, "search_titles", wrong)["isError"] as? Bool == true, "\(wrong)")
            }

            let series = try await Self.call(u, "list_series")
            let s = try #require((Self.structure(series)["items"] as? [[String: Any]])?.first)
            let sid = try #require(s["id"] as? String)
            let episodes = try await Self.call(u, "list_episodes", ["series_id": sid, "season": 1])
            #expect((Self.structure(episodes)["items"] as? [[String: Any]])?.count == 2, "\(Self.text(episodes))")
            #expect(try await Self.call(u, "list_episodes", ["series_id": "ser-n-doesnotexist"])["isError"] as? Bool == true)

            // Offset: reading needs read, setting needs play
            let matrix = try #require((Self.structure(try await Self.call(u, "search_titles", ["search": "matrix"]))["items"] as? [[String: Any]])?.first?["id"] as? String)
            let p = try await Self.call(u, "check_title", ["title_id": matrix, "language": "en"])
            let did = try #require(((Self.structure(p)["title"] as? [String: Any])?["variants"] as? [[String: Any]])?.first?["id"] as? String)
            let (_, reader) = try u.services.access.create(name: "Reader", permissions: [.read], now: Posix.now)
            #expect(Self.structure(try await Self.call(u, "get_offset", ["file_id": did], token: reader))["audio_ms"] as? Int == 0)
            let forbidden = try await Self.call(u, "set_offset", ["file_id": did, "audio_ms": 120], token: reader)
            #expect(forbidden["isError"] as? Bool == true && Self.text(forbidden).contains("play"))
            let isSet = try await Self.call(u, "set_offset", ["file_id": did, "audio_ms": 120])
            #expect(Self.structure(isSet)["audio_ms"] as? Int == 120 && Self.structure(isSet)["subtitle_ms"] as? Int == 0)
            #expect(try await Self.call(u, "set_offset", ["file_id": did, "audio_ms": 9000])["isError"] as? Bool == true)
            #expect(try u.services.catalog.offset(variant: try #require(AccessGrant.number(did, prefix: "dat-")), profile: try u.services.catalog.effectiveProfile(nil).number)?.audioMs == 120)

            // Duplicate movies: keep two Matrix titles separated, then consolidate
            let m = (Self.structure(try await Self.call(u, "search_titles", ["search": "matrix"]))["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
            if m.count == 2 {
                let separated = try await Self.call(u, "decide_duplicates", ["title_ids": m, "decision": "separated"])
                #expect(Self.structure(separated)["decision"] as? String == "separated")
                let together = try await Self.call(u, "decide_duplicates", ["title_ids": m, "decision": "consolidate"])
                #expect(Self.structure(together)["decision"] as? String == "consolidate", "\(Self.text(together))")
                #expect((Self.structure(together)["removed"] as? [String])?.count == 1)
            } else {
                Issue.record("expected two Matrix titles, found \(m)")
            }
            #expect(try await Self.call(u, "decide_duplicates", ["title_ids": [matrix], "decision": "separated"])["isError"] as? Bool == true)
        }
    }

    @Test func matchSetConfirmWithSidecar() async throws {
        try await HTTPTests.withServer { u in
            let open = try await Self.call(u, "open_matches")
            #expect(Self.structure(open)["total"] as? Int == 3)
            let items = Self.structure(open)["items"] as? [[String: Any]] ?? []
            #expect(items.allSatisfy { ($0["reason"] as? String)?.hasPrefix("Only the file name") == true })
            let small = try #require(items.first { ($0["title"] as? [String: Any])?["title"] as? String == "klein" })   // language-check: german-data (fixture file klein.mkv)
            let tid = try #require((small["title"] as? [String: Any])?["id"] as? String)

            // Status open: confirm refuses
            let tooEarly = try await Self.call(u, "confirm_match", ["title_id": tid])
            #expect(tooEarly["isError"] as? Bool == true && Self.text(tooEarly).contains("open"))
            #expect(try await Self.call(u, "set_match", ["title_id": tid])["isError"] as? Bool == true)   // nothing to set

            let isSet = try await Self.call(u, "set_match", ["title_id": tid, "title": "Small", "year": 1999, "note": "per the case"])
            let i = try #require(Self.structure(isSet)["identity"] as? [String: Any])
            #expect(i["status"] as? String == "suggestion" && i["year"] as? Int == 1999 && i["title"] as? String == "Small")
            let sidecar = u.base + "/source/klein.mkv" + WireProtocol.sidecarSuffix   // language-check: german-data (fixture file klein.mkv)
            #expect(FileManager.default.fileExists(atPath: sidecar))

            let b = try await Self.call(u, "confirm_match", ["title_id": tid])
            let j = try #require(Self.structure(b)["identity"] as? [String: Any])
            #expect(j["status"] as? String == "confirmed" && j["locked"] as? Bool == true && j["locked_by"] as? String == "MCP (test-client)")
            #expect(try String(contentsOfFile: sidecar, encoding: .utf8).contains("confirmed"))
            // Again: idempotent
            #expect(try await Self.call(u, "confirm_match", ["title_id": tid])["isError"] as? Bool == false)
            // Locked: set only with unlock
            let locked = try await Self.call(u, "set_match", ["title_id": tid, "year": 2000])
            #expect(locked["isError"] as? Bool == true && Self.text(locked).contains("unlock"))
            let again = try await Self.call(u, "set_match", ["title_id": tid, "year": 2000, "unlock": true])
            let k = try #require(Self.structure(again)["identity"] as? [String: Any])
            #expect(k["status"] as? String == "suggestion" && k["locked"] as? Bool == false && k["year"] as? Int == 2000)

            let pr = try await Self.call(u, "check_title", ["title_id": tid])
            #expect(((Self.structure(pr)["rating"] as? [String: Any])?["status"] as? String) == "suggestion")
            #expect(Self.structure(try await Self.call(u, "open_matches", ["status": ["suggestion"]]))["total"] as? Int == 1)
        }
    }

    @Test func sourceScanWithProgress() async throws {
        try await HTTPTests.withServer { u in
            #expect(try await Self.call(u, "scan_source", ["source_id": "qu-doesnotexist"])["isError"] as? Bool == true)
            try writeFile(u.base + "/source/New (2024).mkv", [1, 2, 3])
            // With progressToken and SSE: first notifications/progress, then the response
            let a = try await Self.modern(u, "tools/call", ["name": "scan_source", "arguments": ["source_id": "qu-source"],
                                                      "_meta": ["progressToken": "p1"]], name: "scan_source")
            #expect(a.status == 200 && a.header["content-type"]?.hasPrefix("text/event-stream") == true)
            let text = String(decoding: a.body, as: UTF8.self)
            #expect(text.contains("notifications/progress") && text.contains("\"result\""))
            #expect(text.contains("1 new") && text.contains("1 titles new"))
            let s = try await Self.call(u, "search_titles", ["search": "new"])
            #expect((Self.structure(s)["items"] as? [[String: Any]])?.first?["year"] as? Int == 2024)
            let q = try Self.json(try await Self.modern(u, "resources/read", ["uri": "cinevia://sources"], name: "cinevia://sources"))
            let qtext = ((q["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            let sources = try WireProtocol.decoder.decode(Listing<Source>.self, from: Data(qtext.utf8))
            #expect(sources.items.map(\.id) == ["qu-source"] && sources.items.first?.files == 4 && sources.items.first?.reachable == true)
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: movieFile)))
    func jobCreate() async throws {
        try await HTTPTests.withServer(source: Self.movie) { u in
            let s = try await Self.call(u, "search_titles", ["search": "film 2020"])
            let tid = try #require((Self.structure(s)["items"] as? [[String: Any]])?.first?["id"] as? String)
            let a = try await Self.call(u, "create_job", ["kind": "smooth", "title_id": tid])
            let job = try #require(Self.structure(a)["job"] as? [String: Any])
            #expect(a["isError"] as? Bool == false && job["status"] as? String == "waiting" && job["kind"] as? String == "smooth")
            #expect((job["parameter"] as? [String: Any])?["frame_rate"] as? Int == 60)
            #expect(Self.text(try await Self.call(u, "create_job", ["kind": "smooth", "title_id": tid])).contains("already existed"))
            let audio = try await Self.call(u, "create_job", ["kind": "convert_audio", "title_id": tid, "target": ["audio": "eac3"]])
            #expect(audio["isError"] as? Bool == true && Self.text(audio).contains("no track"))   // AAC only
            #expect(try await Self.call(u, "create_job", ["kind": "scan", "title_id": tid])["isError"] as? Bool == true)

            // Queue, cancel, retry (like REST; MCP parity 1.0.0-rc.1)
            let ue = try await Self.call(u, "jobs_overview")
            #expect(ue["isError"] as? Bool == false && (Self.structure(ue)["count"] as? [String: Any])?["waiting"] as? Int == 1)
            let aid = try #require(job["id"] as? String)
            #expect(try await Self.call(u, "retry_job", ["job_id": aid])["isError"] as? Bool == true)   // waiting
            let fromPoint = try await Self.call(u, "cancel_job", ["job_id": aid])
            #expect((Self.structure(fromPoint)["job"] as? [String: Any])?["status"] as? String == "canceled", "\(Self.text(fromPoint))")
            #expect(Self.text(try await Self.call(u, "cancel_job", ["job_id": aid])).contains("already canceled"))
            let wd = try await Self.call(u, "retry_job", ["job_id": aid])
            #expect(Self.structure(wd)["new"] as? Bool == true && (Self.structure(wd)["job"] as? [String: Any])?["id"] as? String != aid, "\(Self.text(wd))")
            #expect(Self.structure(try await Self.call(u, "retry_job", ["job_id": aid]))["new"] as? Bool == false)
            #expect(try await Self.call(u, "cancel_job", ["job_id": "job-999999"])["isError"] as? Bool == true)

            // Legacy era with session: initialize, then the same tools
            let ini = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"old","version":"1"}}}"#
            let i = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "-H", "content-type: application/json", "-H", "Accept: application/json, text/event-stream",
                                           "--data-binary", ini])
            #expect(i.status == 200)
            let session = try #require(i.header["mcp-session-id"])
            let call = #"{"jsonrpc":"2.0","id":2,"method":"resources/read","params":{"uri":"cinevia://jobs"}}"#
            let r = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "-H", "content-type: application/json", "-H", "Accept: application/json",
                                           "-H", "Mcp-Session-Id: \(session)", "-H", "MCP-Protocol-Version: 2025-06-18", "--data-binary", call])
            #expect(r.status == 200 && String(decoding: r.body, as: UTF8.self).contains("smooth"))
            #expect(try await HTTPTests.curl(u, "/mcp", ["-X", "DELETE", "-H", "Mcp-Session-Id: \(session)"]).status == 204)
        }
    }

    /// Brief 77: diagnosis and create_report on the running server (permission manage), without secrets.
    @Test func diagnosisAndReport() async throws {
        try await HTTPTests.withServer { u in
            let r = try await Self.call(u, "diagnose")
            let s = Self.structure(r)
            #expect(s["version"] as? String == Product.version, "\(r)")
            let points = (s["points"] as? [[String: Any]]) ?? []
            #expect(points.contains { $0["area"] as? String == "service" && $0["state"] as? String == "ok" })
            #expect(points.contains { $0["area"] as? String == "folder" && $0["name"] as? String == "data" && $0["state"] as? String == "ok" })
            #expect(points.contains { $0["name"] as? String == "source_1" })
            #expect(!Self.text(r).contains("mh1_"))
            let b = try await Self.call(u, "create_report", ["description": "My token mh1_secret123 does not work"])
            let text = Self.structure(b)["text"] as? String ?? ""
            #expect(text.contains("## Diagnosis") && text.contains("mh1_***") && !text.contains("secret123"), "\(text)")
            #expect((Self.structure(b)["title"] as? String)?.hasPrefix("Cinevia") == true)
        }
    }

    /// Brief 87: status, prompts and help resources with the permission read, without secrets.
    @Test func introductionStateAndHelp() async throws {
        try await HTTPTests.withServer { u in
            let (_, reader) = try u.services.access.create(name: "Reader", permissions: [.read], now: Posix.now)
            let z = try await Self.call(u, "status", ["language": "de"], token: reader)
            #expect(z["isError"] as? Bool == false, "\(z)")
            let s = Self.structure(z)
            #expect(s["version"] as? String == Product.version && s["setup"] as? String == "done")
            #expect((s["sources"] as? [[String: Any]])?.count == 1 && (s["title"] as? Int ?? 0) >= 1, "\(s)")
            #expect(s["pending_pairings"] as? Int == 0)
            #expect(!((s["next_steps"] as? [String]) ?? []).isEmpty)
            #expect(Self.text(z).hasPrefix("Cinevia \(Product.version): eingerichtet"), "\(Self.text(z))")   // language-check: german-data
            #expect(!Self.text(z).contains("mh1_"))
            let en = try await Self.call(u, "status", ["language": "en"], token: reader)
            #expect(Self.text(en).contains("set up") && Self.text(en).contains("Next steps"), "\(Self.text(en))")

            // Prompts
            let l = try Self.json(try await Self.modern(u, "prompts/list", token: reader))
            let names = ((l["result"] as? [String: Any])?["prompts"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            #expect(names == ["cinevia_introduction", "cinevia_troubleshooting"])
            let one = try Self.json(try await Self.modern(u, "prompts/get", ["name": "cinevia_introduction", "arguments": ["language": "en"]],
                                                          name: "cinevia_introduction", token: reader))
            let oneText = (((one["result"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["text"] as? String ?? ""
            #expect(oneText.contains("Cinevia") && oneText.contains("cinevia://help/pairing") && oneText.contains("Current state"), "\(one)")
            let fs = try Self.json(try await Self.modern(u, "prompts/get", ["name": "cinevia_troubleshooting",
                                                                           "arguments": ["description": "Token mh1_secret42 does not work"]],
                                                         name: "cinevia_troubleshooting", token: reader))
            let fsText = (((fs["result"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["text"] as? String ?? ""
            #expect(fsText.contains("diagnose") && fsText.contains("create_report") && !fsText.contains("secret42"), "\(fsText)")
            // Read token without manage: the prompt names the way on the server
            #expect(fsText.contains("sudo cinevia-server diagnose"))
            let unknown = try Self.json(try await Self.modern(u, "prompts/get", ["name": "does_not_exist"], name: "does_not_exist"))
            #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32602)

            // Help resources
            let res = try Self.json(try await Self.modern(u, "resources/list", token: reader))
            let list = ((res["result"] as? [String: Any])?["resources"] as? [[String: Any]]) ?? []
            for t in Help.topics.map(\.name) {
                #expect(list.contains { $0["uri"] as? String == "cinevia://help/\(t)" && $0["mimeType"] as? String == "text/markdown" }, "\(t)")
            }
            let templates = try Self.json(try await Self.modern(u, "resources/templates/list", token: reader))
            #expect((((templates["result"] as? [String: Any])?["resourceTemplates"] as? [[String: Any]]) ?? []).contains { $0["uriTemplate"] as? String == "cinevia://help/{topic}" })
            func readInto(_ uri: String) async throws -> String? {
                let r = try Self.json(try await Self.modern(u, "resources/read", ["uri": uri], name: uri, token: reader))
                return (((r["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String)
            }
            #expect(try await readInto("cinevia://help/pairing?language=de")?.hasPrefix("# Geraet koppeln") == true)   // language-check: german-data
            #expect(try await readInto("cinevia://help/pairing")?.hasPrefix("# Pairing a device") == true)
            #expect(try await readInto("cinevia://help/does_not_exist") == nil)
        }
    }

    /// Resources and the review list show a profile what `search_titles`, `check_title` and REST show it, and no more.
    @Test func resourcesObeyTheAgeRating() async throws {
        try await HTTPTests.withServer { u in
            let k = u.services.catalog
            let all = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: k.reachability()).items
            let from6 = try #require(all.first { $0.title == "klein" }), from16 = try #require(all.first { $0.title == "gross" })   // language-check: german-data (fixture names)
            try ProfileTests.fsk(k, from6.id, 6)
            try ProfileTests.fsk(k, from16.id, 16)
            // Both with one TMDB ID: a possible duplicate names both titles
            for t in [from6, from16] {
                let body = #"{"tmdb_id": 78, "status": "suggestion"}"#
                #expect(try await HTTPTests.curl(u, "/api/v2/titles/\(t.id)/identity", ["-X", "PUT", "-H", "content-type: application/json", "--data-binary", body]).status == 200)
            }
            let profile = try await HTTPTests.curl(u, "/api/v2/profiles", ["-X", "POST", "-H", "content-type: application/json", "--data-binary", #"{"name": "Up to 12", "fsk": 12}"#])
            let limited = try HTTPTests.decoder.decode(Profile.self, from: Data(profile.body))
            let z = u.services.access, phone = try z.deviceCreate(name: "Phone", kind: "phone", platform: "ios", client: "", now: Posix.now)
            let token = try z.createAfterPairing(name: "Phone", device: phone.number, now: Posix.now).secret
            func readInto(_ uri: String, _ token: String?) async throws -> String {
                String(decoding: try await Self.modern(u, "resources/read", ["uri": uri], name: uri, token: token).body, as: UTF8.self)
            }
            let one = "cinevia://titles/"
            for uri in ["cinevia://catalog", "cinevia://review_list", one + from16.id] { #expect(try await readInto(uri, token).contains("gross"), "\(uri)") }   // language-check: german-data

            #expect(try await HTTPTests.curl(u, "/api/v2/me", ["-X", "PATCH", "-H", "Authorization: Bearer \(token)", "-H", "content-type: application/json",
                                                              "--data-binary", #"{"profile_id": "\#(limited.id)"}"#], register: false).status == 200)
            for uri in ["cinevia://catalog", "cinevia://review_list", one + from6.id] {
                let text = try await readInto(uri, token)
                #expect(text.contains("klein") && !text.contains("gross"), "\(uri): \(text)")   // language-check: german-data
            }
            let locked = try await readInto(one + from16.id, token)
            #expect(locked.contains("error") && !locked.contains("gross"), "\(locked)")   // language-check: german-data
            let open = try await Self.call(u, "open_matches", token: token)
            #expect(open["isError"] as? Bool == false && !"\(open)".contains("gross") && "\(open)".contains("klein"), "\(open)")   // language-check: german-data
            let review = String(decoding: try await HTTPTests.curl(u, "/api/v2/review", ["-H", "Authorization: Bearer \(token)"], register: false).body, as: UTF8.self)
            #expect(review.contains("klein") && !review.contains("gross"), "\(review)")   // language-check: german-data
            // Without a limit nothing changes
            #expect(try await readInto("cinevia://review_list", nil).contains("same_id_other_name"))
        }
    }

    /// Accept-Language chooses the language of help and status when no argument is given.
    @Test func helpByAcceptLanguage() async throws {
        try await HTTPTests.withServer { u in
            let uri = "cinevia://help/privacy"
            let body = #"{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"\#(uri)","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"t","version":"1"}}}}"#
            let header = ["MCP-Protocol-Version: 2026-07-28", "Mcp-Method: resources/read", "Mcp-Name: \(uri)",
                        "Accept: application/json, text/event-stream", "Content-Type: application/json",
                        "Accept-Language: en-GB,en;q=0.9,de;q=0.5", "Authorization: Bearer \(u.token)"]
            let a = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "--data-binary", body] + header.flatMap { ["-H", $0] }, register: false)
            let r = try Self.json(a)
            let text = (((r["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            #expect(text.hasPrefix("# Privacy"), "\(r)")
        }
    }
}
