import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing

/// Bilder in `tools/call` (MCP `content` mit `type: image`, `data` Base64, `mimeType`).
@Suite("Bilder im Werkzeugergebnis")
struct BildTests {
    /// Kleinstes PNG (1x1, transparent).
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!

    static func server() -> MCPServer {
        let foto = Werkzeug(name: "bildschirmfoto", titel: "Bildschirmfoto", beschreibung: "Bild des Bildschirms",
                            eingabe: ["type": "object", "properties": ["nur_bild": ["type": "boolean"]]], hinweise: .lesend) { a, _ in
            let nurBild = a["nur_bild"]?.bool == true
            return WerkzeugErgebnis(struktur: nurBild ? nil : ["breite": 1, "hoehe": 1], text: nurBild ? "" : "1x1 Bildpunkte",
                                    bilder: [WerkzeugBild(daten: png, mimeType: "image/png")])
        }
        return MCPServer(info: ServerInfo(name: "test", titel: "Test", version: "1"), werkzeuge: [foto])
    }

    func rufe(_ argumente: JSONWert, aera: Aera) async throws -> [JSONWert] {
        let n: JSONWert = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "bildschirmfoto", "arguments": argumente]]
        let a = await Self.server().bearbeiteAnfrage(n, umfeld: AnfrageUmfeld(aera: aera))
        #expect(a["result"]?["isError"]?.bool == false, "\(a.jsonText())")
        return try #require(a["result"]?["content"]?.liste)
    }

    @Test(arguments: [Aera.legacy, Aera.modern])
    func bildNachDemText(aera: Aera) async throws {
        let c = try await rufe([:], aera: aera)
        // Text, Bild, dann die Struktur als JSON-Text
        #expect(c.map { $0["type"]?.text } == ["text", "image", "text"])
        #expect(c[0]["text"]?.text == "1x1 Bildpunkte")
        #expect(c[1]["mimeType"]?.text == "image/png")
        let daten = try #require(c[1]["data"]?.text)
        #expect(Data(base64Encoded: daten) == Self.png && !daten.contains("\n"))
        #expect(c[1].objekt?.keys.sorted() == ["data", "mimeType", "type"])
    }

    @Test func nurBildOhneText() async throws {
        let c = try await rufe(["nur_bild": true], aera: .legacy)
        #expect(c.map { $0["type"]?.text } == ["image"])
    }

    @Test func ausBase64() {
        #expect(WerkzeugBild(base64: Self.png.base64EncodedString(), mimeType: "image/png")?.daten == Self.png)
        #expect(WerkzeugBild(base64: "kein base64!", mimeType: "image/png") == nil)
    }
}
