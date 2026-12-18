@testable import ExampleCatalog
import CineviaMCP
import Foundation
import Testing
import CineviaProtocol

/// Collects what a stream writes.
final class Collector: StreamWriter, @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [Data] = []
    var text: String { lock.withLock { parts.map { String(decoding: $0, as: UTF8.self) }.joined() } }
    func writeFile(_ data: Data) -> Bool {
        lock.withLock { parts.append(data) }
        return true
    }
}

/// Test environment: transport without sockets.
struct Environment {
    let transport: StreamableHTTPTransport
    var session = ""

    static func new(token: String? = nil) async -> Environment {
        let k = Catalog(scanStep: .zero)
        return Environment(transport: await ExampleServer.build(catalog: k, token: token))
    }

    static let header = ["Content-Type": "application/json", "Accept": "application/json, text/event-stream"]

    func post(_ w: JSONValue, header extra: [String: String] = [:], withSession: Bool = true) async -> HTTPResponse {
        var k = Self.header.merging(extra) { _, b in b }
        if withSession && !session.isEmpty { k["Mcp-Session-Id"] = session }
        return await transport.process(HTTPRequest(method: "POST", path: "/mcp", header: k, body: w.data()))
    }

    mutating func initialize(version: String = "2025-11-25") async throws -> JSONValue {
        let a = await post(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                            "params": ["protocolVersion": .text(version), "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]]])
        #expect(a.status == 200)
        session = try #require(a.headerLine("Mcp-Session-Id"))
        let b = await post(["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(b.status == 202)
        return try JSONValue.readInto(#require(a.body))
    }

    func call(_ method: String, _ params: JSONValue = [:]) async throws -> JSONValue {
        let a = await post(["jsonrpc": "2.0", "id": 7, "method": .text(method), "params": params])
        #expect(a.status == 200)
        return try JSONValue.readInto(#require(a.body))
    }

    func tool(_ name: String, _ arguments: JSONValue = [:]) async throws -> JSONValue {
        let r = try await call("tools/call", ["name": .text(name), "arguments": arguments])
        return try #require(r["result"])
    }
}

@Suite("Streamable HTTP and JSON-RPC")
struct TransportTests {
    @Test func initializeNegotiatesVersionFrom() async throws {
        var u = await Environment.new()
        let new = try await u.initialize()
        #expect(new["result"]?["protocolVersion"]?.text == "2025-11-25")
        #expect(new["result"]?["serverInfo"]?["name"]?.text == "cinevia")
        #expect(new["result"]?["capabilities"]?["resources"]?["subscribe"]?.bool == true)

        var old = await Environment.new()
        #expect(try await old.initialize(version: "2025-03-26")["result"]?["protocolVersion"]?.text == "2025-03-26")

        var unknown = await Environment.new()
        #expect(try await unknown.initialize(version: "2099-01-01")["result"]?["protocolVersion"]?.text == "2025-11-25")
    }

    @Test func withoutOrWithWrongSession() async throws {
        let u = await Environment.new()
        let without = await u.post(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        #expect(without.status == 400)
        let wrong = await u.post(["jsonrpc": "2.0", "id": 2, "method": "tools/list"], header: ["Mcp-Session-Id": "doesnotexist"])
        #expect(wrong.status == 404)
    }

    @Test func parseErrorAndUnknownMethod() async throws {
        var u = await Environment.new()
        _ = try await u.initialize()
        let broken = await u.transport.process(HTTPRequest(method: "POST", path: "/mcp",
                                                             header: Environment.header.merging(["Mcp-Session-Id": u.session]) { _, b in b },
                                                             body: Data("{broken".utf8)))
        #expect(broken.status == 400)
        #expect(try JSONValue.readInto(#require(broken.body))["error"]?["code"]?.whole == -32700)
        let r = try await u.call("does/not/exist")
        #expect(r["error"]?["code"]?.whole == -32601)
        #expect(try await u.call("ping")["result"] == .object([:]))
    }

    @Test func originAndToken() async throws {
        let u = await Environment.new(token: "secret")
        let withoutToken = await u.post(["jsonrpc": "2.0", "id": 1, "method": "ping"])
        #expect(withoutToken.status == 401)
        #expect(withoutToken.headerLine("WWW-Authenticate") == "Bearer")
        let maliciousPage = await u.post(["jsonrpc": "2.0", "id": 1, "method": "ping"], header: ["Origin": "https://evil.example", "Authorization": "Bearer secret"])
        #expect(maliciousPage.status == 403)
        let local = await u.post(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]],
                                 header: ["Origin": "http://localhost:3000", "Authorization": "Bearer secret"])
        #expect(local.status == 200)
    }

    @Test func getWithoutSSEIs405AndDeleteFinished() async throws {
        var u = await Environment.new()
        _ = try await u.initialize()
        let get = await u.transport.process(HTTPRequest(method: "GET", path: "/mcp", header: ["Accept": "application/json", "Mcp-Session-Id": u.session]))
        #expect(get.status == 405)
        let del = await u.transport.process(HTTPRequest(method: "DELETE", path: "/mcp", header: ["Mcp-Session-Id": u.session]))
        #expect(del.status == 204)
        let afterwards = await u.post(["jsonrpc": "2.0", "id": 3, "method": "ping"])
        #expect(afterwards.status == 404)
    }

    @Test func progressComesAsSSE() async throws {
        var u = await Environment.new()
        _ = try await u.initialize()
        let a = await u.post(["jsonrpc": "2.0", "id": 9, "method": "tools/call",
                              "params": ["name": "scan_source", "arguments": ["source_id": "qu-raid-zuhause"], "_meta": ["progressToken": "fs1"]]])
        #expect(a.headerLine("Content-Type") == "text/event-stream")
        guard case .stream(let generator) = a.content else { Issue.record("no stream"); return }
        let s = Collector()
        await generator(s)
        let text = s.text
        #expect(text.contains("notifications/progress"))
        #expect(text.contains("\"progressToken\":\"fs1\""))
        // the response comes last
        let last = try #require(text.components(separatedBy: "data: ").last)
        let response = try JSONValue.readInto(Data(last.utf8))
        #expect(response["id"]?.whole == 9)
        #expect(response["result"]?["structuredContent"]?["job"]?["status"]?.text == "done")
    }

    @Test func subscriptionReportsChangeOverGetStream() async throws {
        var u = await Environment.new()
        _ = try await u.initialize()
        _ = try await u.call("resources/subscribe", ["uri": "cinevia://files/dat-0003/sidecar"])
        let get = await u.transport.process(HTTPRequest(method: "GET", path: "/mcp", header: ["Accept": "text/event-stream", "Mcp-Session-Id": u.session]))
        guard case .stream(let generator) = get.content else { Issue.record("no stream"); return }
        let s = Collector()
        let run = Task { await generator(s) }
        try await Task.sleep(for: .milliseconds(50))
        _ = try await u.tool("confirm_match", ["title_id": "tit-0002"])
        try await Task.sleep(for: .milliseconds(50))
        // DELETE closes the stream
        _ = await u.transport.process(HTTPRequest(method: "DELETE", path: "/mcp", header: ["Mcp-Session-Id": u.session]))
        await run.value
        #expect(s.text.contains("notifications/resources/updated"))
        #expect(s.text.contains("cinevia://files/dat-0003/sidecar"))
    }
}

@Suite("Tools against the example catalog")
struct ToolTests {
    func environment() async throws -> Environment {
        var u = await Environment.new()
        _ = try await u.initialize()
        return u
    }

    @Test func toolsWithoutProductNames() async throws {
        let u = try await environment()
        let tools = try await u.call("tools/list")["result"]?["tools"]?.list ?? []
        let names = Set(tools.compactMap { $0["name"]?.text })
        #expect(names == ["search_titles", "check_title", "set_match", "confirm_match", "scan_source",
                          "start_playback", "control_playback", "open_matches", "create_job", "create_jobs", "get_check_reports",
                          "list_genres", "list_series", "list_episodes", "get_offset", "set_offset",
                          "decide_duplicates", "get_watchlist", "set_watchlist", "list_profiles", "enqueue_dvds",
                          "get_settings", "set_settings", "clean_up_source", "jobs_overview",
                          "cancel_job", "retry_job", "list_source_content", "get_source_findings", "check_update", "install_update",
                          "open_stills", "approve_still", "discard_still"])
        let everything = JSONValue.list(tools).jsonText().lowercased()
        #expect(!everything.contains("filmhort"))  // language-check: german-data (the old product name must not appear)
        for t in tools {
            #expect(t["inputSchema"]?["type"]?.text == "object")
            #expect(t["outputSchema"]?["type"]?.text == "object")
        }
    }

    @Test func searchToleratesTypo() async throws {
        let u = try await environment()
        let r = try await u.tool("search_titles", ["search": "divde"])
        #expect(r["structuredContent"]?["items"]?.list?.first?["id"]?.text == "tit-0001")
        let series = try await u.tool("search_titles", ["search": "thrones"])
        #expect(series["structuredContent"]?["total"]?.whole == 2)
        let all = try await u.tool("search_titles")
        #expect(all["structuredContent"]?["total"]?.whole == 6)
    }

    @Test func invalidInputIsToolError() async throws {
        let u = try await environment()
        let r = try await u.tool("search_titles", ["limit": "many", "bogus": 1])
        #expect(r["isError"]?.bool == true)
        let text = r["content"]?.list?.first?["text"]?.text ?? ""
        #expect(text.contains("limit"))
        #expect(text.contains("bogus: unknown field"))
        let r2 = try await u.call("tools/call", ["name": "does_not_exist", "arguments": [:]])
        #expect(r2["error"]?["code"]?.whole == -32602)
    }

    @Test func lockedTitleNeedsUnlock() async throws {
        let u = try await environment()
        let r = try await u.tool("set_match", ["title_id": "tit-0001", "tmdb_id": 38541])
        #expect(r["isError"]?.bool == true)
        let r2 = try await u.tool("set_match", ["title_id": "tit-0001", "tmdb_id": 38541, "unlock": true])
        #expect(r2["isError"]?.bool == false)
        #expect(r2["structuredContent"]?["identity"]?["status"]?.text == "suggestion")
    }

    @Test func openTitleMatchAndConfirm() async throws {
        let u = try await environment()
        let before = try await u.tool("confirm_match", ["title_id": "tit-0004"])
        #expect(before["isError"]?.bool == true)
        let set = try await u.tool("set_match", ["title_id": "tit-0004", "title": "Test Movie", "year": 1999])
        #expect(set["structuredContent"]?["identity"]?["status"]?.text == "suggestion")
        let ok = try await u.tool("confirm_match", ["title_id": "tit-0004"])
        let i = ok["structuredContent"]?["identity"]
        #expect(i?["status"]?.text == "confirmed")
        #expect(i?["locked"]?.bool == true)
        #expect(i?["locked_by"]?.text == "MCP (test)")
        let open = try await u.tool("open_matches")
        #expect(open["structuredContent"]?["per_status"]?["open"]?.whole == 2)
    }

    @Test func mismatchedEvidencePreventConfirmation() async throws {
        let u = try await environment()
        // set The Divide to a wrong year: evidence year does not match
        _ = try await u.tool("set_match", ["title_id": "tit-0001", "tmdb_id": 38541, "year": 2012, "unlock": true])
        let no = try await u.tool("confirm_match", ["title_id": "tit-0001"])
        #expect(no["isError"]?.bool == true)
        let yes = try await u.tool("confirm_match", ["title_id": "tit-0001", "despite_conflict": true])
        #expect(yes["isError"]?.bool == false)
    }

    @Test func playbackNegotiate() async throws {
        let u = try await environment()
        // The Divide on the Apple TV (frame_rate_smoothing upfront): the converter's smoothed 60p variant
        // comes before the original, German AC-3 is track 1 there
        let divide = try await u.tool("start_playback", ["title_id": "tit-0001", "device": "Living Room"])
        #expect(divide["isError"]?.bool == false)
        let on = divide["structuredContent"]?["offer"]
        #expect(on?["file_id"]?.text == "dat-0008")
        #expect(on?["kind"]?.text == "conversion")
        #expect(on?["frame_rate"]?.number == 59.94)
        #expect(divide["structuredContent"]?["state"]?["position"]?.number == 2712.4)
        #expect(divide["structuredContent"]?["state"]?["audio_track"]?.whole == 1)

        // Study is not connected
        let method = try await u.tool("start_playback", ["title_id": "tit-0001", "device": "Study"])
        #expect(method["isError"]?.bool == true)

        // DVD (MPEG-2) on the Apple TV: nothing fits, suggest conversion
        let dvd = try await u.tool("start_playback", ["title_id": "tit-0004", "device": "ger-living-room"])
        #expect(dvd["isError"]?.bool == true)
        #expect(dvd["content"]?.list?.first?["text"]?.text?.contains("MPEG-2") == true)

        // the same DVD on the Shield: disc_image_content (no ISO, but MPEG-PS), MPEG-2 in hardware
        let shield = try await u.tool("start_playback", ["title_id": "tit-0004", "device": "Shield"])
        #expect(shield["structuredContent"]?["offer"]?["kind"]?.text == "disc_image_content")

        // UHD in Lakeside: 68 Mbit/s over a 40 Mbit line -> rejected
        let uhd = try await u.tool("start_playback", ["title_id": "tit-0005", "device": "Living Room"])
        #expect(uhd["isError"]?.bool == true)
        #expect(uhd["content"]?.list?.first?["text"]?.text?.contains("line to") == true)
    }

    @Test func control() async throws {
        let u = try await environment()
        let empty = try await u.tool("control_playback", ["device": "Living Room", "command": "pause"])
        #expect(empty["isError"]?.bool == true)
        // GoT has only DTS: Apple TV rejects, Shield passes DTS through (inner M2TS from the disc image)
        let atv = try await u.tool("start_playback", ["title_id": "tit-0002", "device": "Living Room"])
        #expect(atv["isError"]?.bool == true)
        let start = try await u.tool("start_playback", ["title_id": "tit-0002", "device": "Shield", "position": 0])
        #expect(start["structuredContent"]?["offer"]?["kind"]?.text == "disc_image_content")
        let p = try await u.tool("control_playback", ["device": "Shield", "command": "chapters", "chapters": 3])
        #expect(p["structuredContent"]?["state"]?["position"]?.number ?? 0 > 0)
        let wrong = try await u.tool("control_playback", ["device": "Shield", "command": "audio_track", "track": 9])
        #expect(wrong["isError"]?.bool == true)
        let off = try await u.tool("control_playback", ["device": "Shield", "command": "subtitles", "track": .null])
        #expect(off["isError"]?.bool == false)
        let stop = try await u.tool("control_playback", ["device": "Shield", "command": "stop"])
        #expect(stop["structuredContent"]?["state"]?["status"]?.text == "finished")
    }

    @Test func jobs() async throws {
        let u = try await environment()
        let a = try await u.tool("create_job", ["kind": "conversion", "title_id": "tit-0004", "target": ["video": "h264", "audio": "aac", "container": "mp4"]])
        #expect(a["structuredContent"]?["job"]?["file_id"]?.text == "dat-0005")
        #expect(a["structuredContent"]?["job"]?["status"]?.text == "waiting")
        let without = try await u.tool("create_job", ["kind": "import"])
        #expect(without["isError"]?.bool == true)
    }

    @Test func resources() async throws {
        let u = try await environment()
        let list = try await u.call("resources/list")["result"]?["resources"]?.list ?? []
        #expect(list.contains { $0["uri"]?.text == "cinevia://catalog" })
        // one sidecar per file: S01_D1.img with two episodes counts once
        #expect(list.filter { $0["uri"]?.text?.hasSuffix("/sidecar") == true }.count == 8)
        let templates = try await u.call("resources/templates/list")["result"]?["resourceTemplates"]?.list ?? []
        #expect(templates.count == 2)
        let sc = try await u.call("resources/read", ["uri": "cinevia://files/dat-0001/sidecar"])
        let text = try #require(sc["result"]?["contents"]?.list?.first?["text"]?.text)
        let w = try JSONValue.readInto(Data(text.utf8))
        #expect(w["title"]?.list?.first?["identity"]?["tmdb_id"]?.whole == 38541)
        #expect(w["format"]?.text == "library-sidecar")
        #expect(w["file"]?["paths"]?.list?.first?.text == "Filme/The Divide (2011)/The Divide (2011).mkv")  // language-check: german-data (example data path)
        // series disc image: one sidecar, both episodes with their playlist
        let disc = try await u.call("resources/read", ["uri": "cinevia://files/dat-0004/sidecar"])
        let dw = try JSONValue.readInto(Data(try #require(disc["result"]?["contents"]?.list?.first?["text"]?.text).utf8))
        #expect(dw["title"]?.list?.compactMap { $0["playlist"]?.text } == ["00001.mpls", "00002.mpls"])
        #expect(dw["title"]?.list?.compactMap { $0["title_id"]?.text } == ["tit-0002", "tit-0003"])
        let missing = try await u.call("resources/read", ["uri": "cinevia://titles/tit-9999"])
        #expect(missing["error"]?["code"]?.whole == -32002)
    }
}

@Suite("Components")
struct ComponentTests {
    @Test func jsonValueHoldsWholeNumbers() throws {
        let w = try JSONValue.readInto(Data(#"{"id":1,"x":1.5,"b":true,"n":null,"l":[1,"a"]}"#.utf8))
        #expect(w["id"] == .whole(1))
        #expect(w["x"] == .number(1.5))
        #expect(w["b"] == .bool(true))
        #expect(w["n"] == .null)
        #expect(w.jsonText() == #"{"b":true,"id":1,"l":[1,"a"],"n":null,"x":1.5}"#)
    }

    /// Field names come only from the CodingKeys of the types, `off` converts nothing.
    @Test func fromConvertsNoNamesAt() throws {
        struct Probe: Encodable { var runtimeExpected = 1; var freeSpace: [String: Int] = ["camelCase": 1] }
        let w = try JSONValue.off(Probe())
        #expect(w["runtimeExpected"] == .whole(1))
        #expect(w["freeSpace"]?["camelCase"] == .whole(1))
        #expect(try JSONValue.off(PlaybackProgress(titleId: "t", position: 1, watched: false, changedAt: "z"))["title_id"] == .text("t"))
    }

    @Test func schemaChecker() {
        let s: JSONValue = ["type": "object", "required": ["a"], "additionalProperties": false,
                           "properties": ["a": ["type": "integer", "minimum": 1], "b": ["type": ["string", "null"], "enum": ["x", nil]]]]
        #expect(SchemaChecker.check(["a": 2, "b": "x"], against: s).isEmpty)
        #expect(SchemaChecker.check(["a": 2.0], against: s).isEmpty)
        #expect(SchemaChecker.check(["b": nil], against: s) == ["a: missing"])
        #expect(SchemaChecker.check(["a": 0], against: s) == ["a: at least 1"])
        #expect(SchemaChecker.check(["a": 1, "b": "y"], against: s).count == 1)
    }

    @Test func typoDistance() {
        #expect(TitleSearch.hit(TitleSearch.Request("divde"), TitleSearch.SearchForm(title: "The Divide"))?.reason == .typo)
        #expect(Catalog.normalize("Ödön & Söhne") == "odon sohne")  // language-check: german-data (umlaut folding)
    }

    /// Replacement for Foundation functions that FoundationEssentials does not have.
    @Test func fallbackWithoutFoundation() async {
        #expect(Catalog.normalize("Straße") == "strasse")  // language-check: german-data (sharp s folding)
        #expect(Catalog.normalize("Ame\u{301}lie, CRÈME brûlée") == "amelie creme brulee")
        #expect(Catalog.normalize("Łódź") == "lodz")
        #expect(hex([0x00, 0x0f, 0xa5, 0xff]) == "000fa5ff")
        let lock = LockBox()
        final class Counter: @unchecked Sendable { var n = 0 }
        let z = Counter()
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<100 { g.addTask { for _ in 0..<100 { lock.withLock { z.n += 1 } } } }
        }
        #expect(z.n == 10_000)
    }
}

@Suite("REST layer of the example server")
struct ExampleRestTests {
    @Test func ranges() {
        let n: Int64 = 1000
        #expect(ExampleRest.range("bytes=0-99", size: n)?.map { [$0.0, $0.1] } == [0, 99])
        #expect(ExampleRest.range("bytes=990-", size: n)?.map { [$0.0, $0.1] } == [990, 999])
        #expect(ExampleRest.range("bytes=-10", size: n)?.map { [$0.0, $0.1] } == [990, 999])
        #expect(ExampleRest.range("bytes=995-5000", size: n)?.map { [$0.0, $0.1] } == [995, 999])
        #expect(ExampleRest.range("bytes=1000-", size: n) == nil, "416")
        #expect(ExampleRest.range("bytes=-0", size: n) == nil, "416")
        // unreadable or several ranges: whole file
        for w in ["bytes=5-1", "items=0-1", "bytes=0-1,5-9", nil] as [String?] {
            #expect(ExampleRest.range(w, size: n).map { $0 == nil } == true, "\(w ?? "nil")")
        }
    }

    @Test func percent() {
        #expect(ExampleRest.decrypt("Die%20Stra%C3%9Fe") == "Die Straße")  // language-check: german-data (UTF-8 percent decoding)
        #expect(ExampleRest.decrypt("a+b", plusIsEmpty: true) == "a b")
        #expect(ExampleRest.decrypt("a+b") == "a+b")
        #expect(ExampleRest.decrypt("100%") == "100%")
        #expect(ExampleRest.decrypt("%zz") == "%zz")
    }

    @Test func registrationAndMethods() async throws {
        let r = ExampleRest(catalog: Catalog(), token: "secret")
        let without = await r.process(HTTPRequest(method: "GET", path: "/api/v2/titles"))
        #expect(without.status == 401)
        #expect(without.headerLine("WWW-Authenticate") == "Bearer")
        let with = await r.process(HTTPRequest(method: "GET", path: "/api/v2/titles?search=divde", header: ["Authorization": "Bearer secret"]))
        #expect(with.status == 200)
        let e = try JSONValue.readInto(with.body ?? Data()).asValue(SearchResult.self)
        #expect(e.items.first?.id == "tit-0001")
        let wrong = await r.process(HTTPRequest(method: "PUT", path: "/api/v2/server"))
        #expect(wrong.status == 405)
        #expect(wrong.headerLine("Allow") == "GET, HEAD")
        let header = await r.process(HTTPRequest(method: "HEAD", path: "/api/v2/files/dat-0001/stream", header: ["Authorization": "Bearer secret"]))
        #expect(header.headerLine("Content-Length") == "24614813696")
        #expect(header.headerLine("Accept-Ranges") == "bytes")
    }

    static let hidden = ["Authorization": "Bearer secret"]

    static func call(_ r: ExampleRest, _ m: String, _ path: String, _ body: String = "", header: [String: String] = hidden) async -> HTTPResponse {
        await r.process(HTTPRequest(method: m, path: "/api/v2" + path, header: header, body: Data(body.utf8)))
    }

    static func code(_ a: HTTPResponse) -> String? { (try? JSONValue.readInto(a.body ?? Data()))?["code"]?.text }

    @Test func identityWithEDay() async throws {
        let r = ExampleRest(catalog: Catalog(), token: "secret")
        let readFile = await Self.call(r, "GET", "/titles/tit-0004/identity")
        let etag = try #require(readFile.headerLine("ETag"))
        #expect(await Self.call(r, "GET", "/titles/tit-0004").headerLine("ETag") == etag)
        // wrong ETag: 412 with current
        let old = await Self.call(r, "PUT", "/titles/tit-0004/identity", #"{"year": 2001}"#, header: Self.hidden.merging(["If-Match": "\"x\""]) { a, _ in a })
        #expect(old.status == 412 && Self.code(old) == "etag_stale")
        #expect((try? JSONValue.readInto(old.body ?? Data()))?["current"]?["title"]?.text == "DVD_0173")
        // correct ETag: 200, new ETag, the old one is no longer valid
        let new = await Self.call(r, "PUT", "/titles/tit-0004/identity", #"{"title": "The Baader Meinhof Complex", "year": 2008}"#, header: Self.hidden.merging(["If-Match": etag]) { a, _ in a })
        #expect(new.status == 200)
        let etag2 = try #require(new.headerLine("ETag"))
        #expect(etag2 != etag)
        let i = try JSONValue.readInto(new.body ?? Data()).asValue(Identity.self)
        #expect(i.year == 2008 && i.status == .suggestion)
        let again = await Self.call(r, "PUT", "/titles/tit-0004/identity", #"{"year": 2009}"#, header: Self.hidden.merging(["If-Match": etag]) { a, _ in a })
        #expect(again.status == 412)
        // confirming locks; afterwards 409 without locked:false
        let best = await Self.call(r, "PUT", "/titles/tit-0004/identity", #"{"status": "confirmed"}"#)
        #expect(best.status == 200)
        let locked = await Self.call(r, "PUT", "/titles/tit-0004/identity", #"{"year": 2009}"#)
        #expect(locked.status == 409 && Self.code(locked) == "title_locked")
        let on = await Self.call(r, "PUT", "/titles/tit-0004/identity", #"{"year": 2008, "locked": false}"#)
        #expect(on.status == 200)
        // null deletes the field
        let withoutYear = await Self.call(r, "PUT", "/titles/tit-0004/identity", #"{"year": null}"#)
        #expect(withoutYear.status == 200)
        #expect(try JSONValue.readInto(withoutYear.body ?? Data()).asValue(Identity.self).year == nil)
        #expect(withoutYear.headerLine("ETag") != on.headerLine("ETag"))
        // without the maintain permission
        #expect(await Self.call(r, "PUT", "/titles/tit-0004/identity", "{}", header: [:]).status == 401)
    }

    /// Like the real server (hint from the app session, task 48 item 3): `kind`, `series: null`, confirming an open title by PUT,
    /// field errors with a reason, `409` with a message code, exactly one `match.changed` per PUT.
    @Test func identityLikeTheServer() async throws {
        let k = Catalog()
        let r = ExampleRest(catalog: k, token: "secret")
        func detail(_ a: HTTPResponse) -> JSONValue? { try? JSONValue.readInto(a.body ?? Data()) }
        // episode becomes movie: kind and series: null in one call, one event with title_id and status
        let before = Int(await k.lastEventID) ?? 0
        let movie = await Self.call(r, "PUT", "/titles/tit-0002/identity", #"{"kind": "movie", "series": null, "title": "Winter Is Coming"}"#)
        #expect(movie.status == 200)
        let i = try JSONValue.readInto(movie.body ?? Data()).asValue(Identity.self)
        #expect(i.series == nil && i.title == "Winter Is Coming")
        let asMovie = await Self.call(r, "GET", "/titles/tit-0002")
        #expect(detail(asMovie)?["kind"]?.text == "movie")
        let new = try #require(await k.events(after: String(before)))
        #expect(new.map(\.type) == [.matchingChanged])
        #expect(new.first?.data["title_id"]?.text == "tit-0002" && new.first?.data["status"]?.text == i.status.rawValue)
        // only kind: movie becomes episode, series stays empty
        let episode = await Self.call(r, "PUT", "/titles/tit-0002/identity", #"{"kind": "episode"}"#)
        let asEpisode = await Self.call(r, "GET", "/titles/tit-0002")
        #expect(episode.status == 200 && detail(asEpisode)?["kind"]?.text == "episode")
        // open title: PUT confirms it (like the server; only the MCP tool rejects open) and locks
        let best = await Self.call(r, "PUT", "/titles/tit-0005/identity", #"{"status": "confirmed"}"#)
        #expect(best.status == 200)
        let b = try JSONValue.readInto(best.body ?? Data()).asValue(Identity.self)
        #expect(b.status == .confirmed && b.locked && b.lockedBy != nil)
        let too = await Self.call(r, "PUT", "/titles/tit-0005/identity", #"{"year": 2001}"#)
        #expect(too.status == 409 && Self.code(too) == "title_locked" && detail(too)?["detail_code"]?.text == "title_locked_at_by")
        // field errors as on the server: field_invalid with a reason, nothing changed
        for (body, field, reason) in [(#"{"year": 1500}"#, "year", "range_between"), (#"{"tmdb_id": 0}"#, "tmdb_id", "positive_number"),
                                       (#"{"wikidata_id": "X1"}"#, "wikidata_id", "wikidata_id"), (#"{"title": " "}"#, "title", "length"),
                                       (#"{"kind": "series"}"#, "kind", "one_of"), (#"{"status": "done"}"#, "status", "one_of")] {
            let f = await Self.call(r, "PUT", "/titles/tit-0006/identity", body)
            let d = detail(f)
            #expect(f.status == 400 && d?["detail_code"]?.text == "field_invalid", "\(body)")
            #expect(d?["detail_values"]?["field"]?.text == field && d?["detail_values"]?["message_code"]?.text == reason, "\(body)")
        }
        let unchanged = await Self.call(r, "GET", "/titles/tit-0006/identity")
        #expect(try JSONValue.readInto(unchanged.body ?? Data()).asValue(Identity.self).status == .open)
        // 412 with message code and values
        let old = await Self.call(r, "PUT", "/titles/tit-0006/identity", #"{"year": 2001}"#, header: Self.hidden.merging(["If-Match": "\"x\""]) { a, _ in a })
        #expect(old.status == 412 && detail(old)?["detail_code"]?.text == "etag_stale" && detail(old)?["detail_values"]?["title_id"]?.text == "tit-0006")
    }

    @Test func progressWithStale() async throws {
        let r = ExampleRest(catalog: Catalog(), token: "secret")
        // from the example data
        #expect((try? JSONValue.readInto(await Self.call(r, "GET", "/progress/tit-0001").body ?? Data()))?["position"]?.number == 2712.4)
        let new = await Self.call(r, "PUT", "/progress/tit-0001", #"{"position": 600, "changed_at": "2026-11-09T20:00:00Z"}"#)
        #expect(new.status == 200)
        let old = await Self.call(r, "PUT", "/progress/tit-0001", #"{"position": 100, "changed_at": "2026-11-09T19:00:00Z"}"#)
        #expect(old.status == 409 && Self.code(old) == "progress_stale")
        #expect((try? JSONValue.readInto(old.body ?? Data()))?["current"]?["position"]?.number == 600)
        #expect(await Self.call(r, "PUT", "/progress/tit-0001", #"{"position": "x"}"#).status == 400)
        #expect(await Self.call(r, "PUT", "/progress/tit-9999", #"{"position": 1, "changed_at": "2026-11-09T20:00:00Z"}"#).status == 404)
        #expect(await Self.call(r, "DELETE", "/progress/tit-0001").status == 204)
        #expect(await Self.call(r, "GET", "/progress/tit-0001").status == 404)
        #expect(await Self.call(r, "GET", "/progress/tit-0001", header: [:]).status == 401)
    }

    @Test func devicesAndCommands() async throws {
        let k = Catalog()
        let r = ExampleRest(catalog: k, token: "secret")
        let list = await Self.call(r, "GET", "/devices")
        #expect(list.status == 200)
        // not connected: 409 immediately
        let method = await Self.call(r, "POST", "/devices/ger-study/playback", #"{"title_id": "tit-0001"}"#)
        #expect(method.status == 409 && Self.code(method) == "device_unreachable")
        #expect(await Self.call(r, "POST", "/devices/ger-living-room/playback", #"{"title_id": "tit-9999"}"#).status == 404)
        #expect(await Self.call(r, "POST", "/devices/ger-living-room/commands", #"{"command": "dance"}"#).status == 400)
        #expect(await Self.call(r, "POST", "/devices/ger-living-room/commands", #"{"command": "jump"}"#).status == 400)
        let start = await k.lastEventID
        let ok = await Self.call(r, "POST", "/devices/ger-living-room/commands", #"{"command": "pause"}"#)
        #expect(ok.status == 202)
        let q = try JSONValue.readInto(ok.body ?? Data()).asValue(CommandAck.self)
        let e = try #require(await k.events(after: start)?.first { $0.type == .deviceCommand })
        #expect(e.data["command_id"]?.text == q.commandId && e.data["command"]?["command"]?.text == "pause")
        // state only from the device itself
        let foreign = await Self.call(r, "PUT", "/devices/ger-living-room/state", #"{"status": "paused", "time": "2026-11-08T20:00:00Z"}"#)
        #expect(foreign.status == 403)
        // PATCH with manage
        let p = await Self.call(r, "PATCH", "/devices/ger-shield", #"{"name": "Shield Basement"}"#)
        #expect(p.status == 200 && (try? JSONValue.readInto(p.body ?? Data()))?["name"]?.text == "Shield Basement")
        #expect(await Self.call(r, "PATCH", "/devices/ger-shield", #"{"name": ""}"#).status == 400)
    }

    @Test func eventFilter() {
        #expect(ExampleRest.matches(.scanProgress, ["scan."]))
        #expect(ExampleRest.matches(.scanProgress, ["scan"]))
        #expect(!ExampleRest.matches(.titleNew, ["scan."]))
        #expect(ExampleRest.matches(.titleNew, ["title.new"]))
        #expect(ExampleRest.matches(.streamGap, ["scan."]), "gap always")
        #expect(ExampleRest.matches(.titleNew, []))
        let e = Event(id: "7", type: .titleNew, time: "2026-11-08T20:00:00Z", data: ["title_id": "tit-0001"])
        let text = String(decoding: ExampleRest.sse(e), as: UTF8.self)
        #expect(text.hasPrefix("id: 7\nevent: title.new\ndata: {"))
        #expect(text.hasSuffix("}\n\n") && text.components(separatedBy: "\n").count == 5, "data in one line")
    }

    /// Old name `conversions_per_day` (until 1.0.0): accepted, with a Deprecation header; the new one without the header.
    @Test func settingsAlterName() async throws {
        let r = ExampleRest(catalog: Catalog(), token: "secret")
        let old = await Self.call(r, "PATCH", "/settings", #"{"conversions_per_day": 3}"#)
        #expect(old.status == 200 && old.header.contains { $0.0 == "Deprecation" && $0.1 == Stale.header })
        let e = try JSONValue.readInto(old.body ?? Data())
        #expect(e["conversion_per_day"]?.whole == 3 && e["conversions_per_day"]?.whole == 3)
        let new = await Self.call(r, "PATCH", "/settings", #"{"conversion_per_day": 4}"#)
        #expect(new.status == 200 && !new.header.contains { $0.0 == "Deprecation" })
        #expect(await Self.call(r, "PATCH", "/settings", #"{"conversion_per_day": 4, "conversions_per_day": 5}"#).status == 400)
    }

    @Test func reviewListPages() async throws {
        let r = ExampleRest(catalog: Catalog(), token: "secret")
        let a = await Self.call(r, "GET", "/review?limit=1")
        let l = try JSONValue.readInto(a.body ?? Data()).asValue(ReviewList.self)
        #expect(l.items.count == 1 && l.next == "o1")
        #expect(l.items.first?.title.status == .open, "open before suggestion")
        #expect(l.total == (l.perStatus?.open ?? 0) + (l.perStatus?.suggestion ?? 0))
        let only = try JSONValue.readInto(await Self.call(r, "GET", "/review?status=suggestion").body ?? Data()).asValue(ReviewList.self)
        #expect(only.items.allSatisfy { $0.title.status == .suggestion })
    }
}
