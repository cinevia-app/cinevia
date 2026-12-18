import ExampleCatalog
import CineviaMCP
import Foundation
import Testing
import CineviaProtocol

/// Stateless path per MCP 2026-07-28.
struct Modern {
    let transport: StreamableHTTPTransport

    static func new() async -> Modern {
        Modern(transport: await ExampleServer.build(catalog: Catalog(scanStep: .zero)))
    }

    static let meta: JSONValue = [
        "io.modelcontextprotocol/protocolVersion": "2026-07-28",
        "io.modelcontextprotocol/clientInfo": ["name": "test-modern", "version": "1"],
        "io.modelcontextprotocol/clientCapabilities": [:],
    ]

    /// Builds a correct request including headers; `applyChange` may tamper with headers and body.
    func request(_ method: String, _ params: JSONValue = [:], id: JSONValue = 1, progress: JSONValue? = nil,
                 applyChange: (inout [String: String], inout JSONValue) -> Void = { _, _ in }) async -> HTTPResponse {
        var p = params.object ?? [:]
        var m = Self.meta.object!
        if let progress { m["progressToken"] = progress }
        p["_meta"] = .object(m)
        var body: JSONValue = ["jsonrpc": "2.0", "id": id, "method": .text(method), "params": .object(p)]
        var header = ["Content-Type": "application/json", "Accept": "application/json, text/event-stream",
                    "MCP-Protocol-Version": "2026-07-28", "Mcp-Method": method]
        if method == "tools/call", let n = params["name"]?.text { header["Mcp-Name"] = n }
        if method == "resources/read", let u = params["uri"]?.text { header["Mcp-Name"] = u }
        applyChange(&header, &body)
        return await transport.process(HTTPRequest(method: "POST", path: "/mcp", header: header, body: body.data()))
    }

    func json(_ a: HTTPResponse) throws -> JSONValue { try JSONValue.readInto(#require(a.body)) }
}

@Suite("MCP 2026-07-28 (stateless)")
struct ModernTests {
    @Test func discoverWithoutSession() async throws {
        let m = await Modern.new()
        let a = await m.request("server/discover")
        #expect(a.status == 200)
        #expect(a.headerLine("Mcp-Session-Id") == nil)
        let r = try #require(try m.json(a)["result"])
        #expect(r["resultType"]?.text == "complete")
        #expect(r["supportedVersions"]?.list?.first?.text == "2026-07-28")
        #expect(r["supportedVersions"]?.list?.contains("2025-11-25") == true)
        #expect(r["capabilities"]?["tools"] != nil)
        #expect(r["capabilities"]?["logging"] == nil)
        #expect(r["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"]?.text == "cinevia")
        #expect(r["ttlMs"]?.whole == 3_600_000)
        #expect(r["cacheScope"]?.text == "public")
        #expect(r["instructions"]?.text?.isEmpty == false)
    }

    @Test func toolCallWithHeaderLines() async throws {
        let m = await Modern.new()
        let list = try m.json(await m.request("tools/list"))["result"]
        #expect(list?["tools"]?.list?.count == ToolData.Name.all.count)
        #expect(list?["ttlMs"]?.whole == 300_000)
        let a = await m.request("tools/call", ["name": "confirm_match", "arguments": ["title_id": "tit-0002"]])
        #expect(a.status == 200)
        let r = try m.json(a)["result"]
        #expect(r?["resultType"]?.text == "complete")
        #expect(r?["ttlMs"] == nil)
        #expect(r?["structuredContent"]?["identity"]?["locked_by"]?.text == "MCP (test-modern)")
    }

    @Test func headerLinesAreChecked() async throws {
        let m = await Modern.new()
        let withoutVersion = await m.request("tools/list") { k, _ in k["MCP-Protocol-Version"] = nil }
        #expect(withoutVersion.status == 400)
        #expect(try m.json(withoutVersion)["error"]?["code"]?.whole == -32020)

        let withoutMethod = await m.request("tools/list") { k, _ in k["Mcp-Method"] = nil }
        #expect(try m.json(withoutMethod)["error"]?["code"]?.whole == -32020)

        let wrongMethod = await m.request("tools/list") { k, _ in k["Mcp-Method"] = "tools/call" }
        #expect(try m.json(wrongMethod)["error"]?["code"]?.whole == -32020)

        let wrongName = await m.request("tools/call", ["name": "search_titles", "arguments": [:]]) { k, _ in k["Mcp-Name"] = "check_title" }
        #expect(wrongName.status == 400)
        #expect(try m.json(wrongName)["error"]?["code"]?.whole == -32020)
        #expect(try m.json(wrongName)["id"]?.whole == 1)

        // Base64 guard: =?base64?c2VhcmNoX3RpdGxlcw==?= is "search_titles"
        let encoded = await m.request("tools/call", ["name": "search_titles", "arguments": [:]]) { k, _ in k["Mcp-Name"] = "=?base64?c2VhcmNoX3RpdGxlcw==?=" }
        #expect(encoded.status == 200)

        let versionUnequal = await m.request("tools/list") { k, _ in k["MCP-Protocol-Version"] = "2026-01-01" }
        #expect(try m.json(versionUnequal)["error"]?["code"]?.whole == -32020)
    }

    @Test func metaMissingOrVersionUnknown() async throws {
        let m = await Modern.new()
        let withoutCapabilities = await m.request("tools/list") { _, b in
            guard case .object(var o) = b, case .object(var p) = o["params"]!, case .object(var me) = p["_meta"]! else { return }
            me["io.modelcontextprotocol/clientCapabilities"] = nil
            p["_meta"] = .object(me); o["params"] = .object(p); b = .object(o)
        }
        #expect(withoutCapabilities.status == 400)
        #expect(try m.json(withoutCapabilities)["error"]?["code"]?.whole == -32602)

        let future = await m.request("tools/list") { k, b in
            k["MCP-Protocol-Version"] = "2099-01-01"
            guard case .object(var o) = b, case .object(var p) = o["params"]!, case .object(var me) = p["_meta"]! else { return }
            me["io.modelcontextprotocol/protocolVersion"] = "2099-01-01"
            p["_meta"] = .object(me); o["params"] = .object(p); b = .object(o)
        }
        #expect(future.status == 400)
        let f = try m.json(future)["error"]
        #expect(f?["code"]?.whole == -32022)
        #expect(f?["data"]?["requested"]?.text == "2099-01-01")
        #expect(f?["data"]?["supported"]?.list?.contains("2026-07-28") == true)
    }

    @Test func unknownAndOldMethodsAre404() async throws {
        let m = await Modern.new()
        for method in ["does/not/exist", "ping", "resources/subscribe", "logging/setLevel"] {
            let a = await m.request(method)
            #expect(a.status == 404, "\(method)")
            #expect(try m.json(a)["error"]?["code"]?.whole == -32601)
        }
    }

    @Test func resourceUnknownIs32602() async throws {
        let m = await Modern.new()
        let a = await m.request("resources/read", ["uri": "cinevia://titles/tit-9999"])
        #expect(try m.json(a)["error"]?["code"]?.whole == -32602)
        let ok = try m.json(await m.request("resources/read", ["uri": "cinevia://catalog"]))["result"]
        #expect(ok?["cacheScope"]?.text == "private")
        #expect(ok?["ttlMs"]?.whole == 0)
    }

    @Test func progressWithoutEventIDs() async throws {
        let m = await Modern.new()
        let a = await m.request("tools/call", ["name": "scan_source", "arguments": ["source_id": "qu-lakeside"]], progress: "f1")
        #expect(a.headerLine("Content-Type") == "text/event-stream")
        #expect(a.headerLine("X-Accel-Buffering") == "no")
        guard case .stream(let generator) = a.content else { Issue.record("no stream"); return }
        let s = Collector()
        await generator(s)
        #expect(s.text.contains("notifications/progress"))
        #expect(!s.text.contains("id: "))
        #expect(s.text.contains("\"resultType\":\"complete\""))
    }

    @Test func subscriptionsList() async throws {
        let m = await Modern.new()
        let uri = "cinevia://files/dat-0004/sidecar"
        let a = await m.request("subscriptions/listen", ["notifications": ["resourceSubscriptions": [.text(uri)], "toolsListChanged": true]], id: "abo-7")
        #expect(a.status == 200)
        guard case .stream(let generator) = a.content else { Issue.record("no stream"); return }
        let s = Collector()
        let run = Task { await generator(s) }
        try await Task.sleep(for: .milliseconds(50))
        _ = await m.request("tools/call", ["name": "confirm_match", "arguments": ["title_id": "tit-0003"]])
        try await Task.sleep(for: .milliseconds(50))
        m.transport.server.stopListener()
        await run.value
        let lines = s.text.components(separatedBy: "data: ").dropFirst().compactMap { try? JSONValue.readInto(Data(($0.components(separatedBy: "\n").first ?? "").utf8)) }
        let ack = try #require(lines.first)
        #expect(ack["method"]?.text == "notifications/subscriptions/acknowledged")
        #expect(ack["params"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"]?.text == "abo-7")
        #expect(ack["params"]?["notifications"]?["resourceSubscriptions"]?.list == [.text(uri)])
        #expect(ack["params"]?["notifications"]?["toolsListChanged"] == nil)
        let update = try #require(lines.first { $0["method"]?.text == "notifications/resources/updated" })
        #expect(update["params"]?["uri"]?.text == uri)
        #expect(update["params"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"]?.text == "abo-7")
        // Orderly end: response to subscriptions/listen
        let end = try #require(lines.last)
        #expect(end["id"]?.text == "abo-7")
        #expect(end["result"]?["resultType"]?.text == "complete")
    }

    @Test func getWithoutSessionIs405() async throws {
        let m = await Modern.new()
        let a = await m.transport.process(HTTPRequest(method: "GET", path: "/mcp", header: ["Accept": "text/event-stream"]))
        #expect(a.status == 405)
        let d = await m.transport.process(HTTPRequest(method: "DELETE", path: "/mcp"))
        #expect(d.status == 405)
    }

    @Test func legacyClientRemainsLegacy() async throws {
        // A client per 2025-11-25 with initialize still gets a session.
        var u = await Environment.new()
        let r = try await u.initialize()
        #expect(r["result"]?["protocolVersion"]?.text == "2025-11-25")
        #expect(!u.session.isEmpty)
        let t = try await u.call("tools/list")
        #expect(t["result"]?["resultType"] == nil)
        // Legacy with version header 2026-07-28, but a session: stays legacy
        let old = await u.post(["jsonrpc": "2.0", "id": 3, "method": "ping"], header: ["MCP-Protocol-Version": "2025-11-25"])
        #expect(old.status == 200)
    }
}
