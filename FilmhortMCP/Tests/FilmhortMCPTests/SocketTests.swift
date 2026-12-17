import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import SocketHTTP
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("Ende zu Ende ueber Sockets")
struct SocketTests {
    @Test func initializeUndWerkzeugUeberHTTP() async throws {
        let transport = await Beispielserver.baue(katalog: Katalog(scanSchritt: .zero))
        let http = SocketHTTPServer(port: 0) { await transport.bearbeite($0) }
        try http.starte()
        defer { http.stoppe() }
        let url = URL(string: "http://127.0.0.1:\(http.port)/mcp")!

        func post(_ w: JSONWert, sitzung: String?) async throws -> (HTTPURLResponse, Data) {
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let sitzung { r.setValue(sitzung, forHTTPHeaderField: "Mcp-Session-Id") }
            r.httpBody = w.daten()
            let (d, a) = try await URLSession.shared.data(for: r)
            return (a as! HTTPURLResponse, d)
        }

        let (a1, d1) = try await post(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]], sitzung: nil)
        #expect(a1.statusCode == 200)
        let sitzung = try #require(a1.value(forHTTPHeaderField: "Mcp-Session-Id"))
        #expect(try JSONWert.lies(d1)["result"]?["protocolVersion"]?.text == "2025-06-18")

        let (a2, _) = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"], sitzung: sitzung)
        #expect(a2.statusCode == 202)

        let (a3, d3) = try await post(["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                       "params": ["name": "offene_zuordnungen", "arguments": [:]]], sitzung: sitzung)
        #expect(a3.statusCode == 200)
        #expect(try JSONWert.lies(d3)["result"]?["structuredContent"]?["gesamt"]?.ganz == 5)

        // SSE-Antwort mit Fortschritt, chunked uebertragen
        let (a4, d4) = try await post(["jsonrpc": "2.0", "id": 3, "method": "tools/call",
                                       "params": ["name": "quelle_scannen", "arguments": ["quelle_id": "qu-ferienhaus"], "_meta": ["progressToken": 5]]],
                                      sitzung: sitzung)
        #expect(a4.value(forHTTPHeaderField: "Content-Type") == "text/event-stream")
        let text = String(decoding: d4, as: UTF8.self)
        #expect(text.components(separatedBy: "notifications/progress").count - 1 == 3)
        #expect(text.contains("\"id\":3"))
    }
}
