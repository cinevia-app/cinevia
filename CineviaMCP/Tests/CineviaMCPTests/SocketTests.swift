import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import SocketHTTP
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("End to end over sockets")
struct SocketTests {
    @Test func initializeAndToolOverHTTP() async throws {
        let transport = await ExampleServer.build(catalog: Catalog(scanStep: .zero))
        let http = SocketHTTPServer(port: 0) { await transport.process($0) }
        try http.start()
        defer { http.stop() }
        let url = URL(string: "http://127.0.0.1:\(http.port)/mcp")!

        func post(_ w: JSONValue, session: String?) async throws -> (HTTPURLResponse, Data) {
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let session { r.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
            r.httpBody = w.data()
            let (d, a) = try await URLSession.shared.data(for: r)
            return (a as! HTTPURLResponse, d)
        }

        let (a1, d1) = try await post(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]], session: nil)
        #expect(a1.statusCode == 200)
        let session = try #require(a1.value(forHTTPHeaderField: "Mcp-Session-Id"))
        #expect(try JSONValue.readInto(d1)["result"]?["protocolVersion"]?.text == "2025-06-18")

        let (a2, _) = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"], session: session)
        #expect(a2.statusCode == 202)

        let (a3, d3) = try await post(["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                       "params": ["name": "open_matches", "arguments": [:]]], session: session)
        #expect(a3.statusCode == 200)
        #expect(try JSONValue.readInto(d3)["result"]?["structuredContent"]?["total"]?.whole == 5)

        // SSE response with progress, transferred chunked
        let (a4, d4) = try await post(["jsonrpc": "2.0", "id": 3, "method": "tools/call",
                                       "params": ["name": "scan_source", "arguments": ["source_id": "qu-lakeside"], "_meta": ["progressToken": 5]]],
                                      session: session)
        #expect(a4.value(forHTTPHeaderField: "Content-Type") == "text/event-stream")
        let text = String(decoding: d4, as: UTF8.self)
        #expect(text.components(separatedBy: "notifications/progress").count - 1 == 3)
        #expect(text.contains("\"id\":3"))
    }
}
