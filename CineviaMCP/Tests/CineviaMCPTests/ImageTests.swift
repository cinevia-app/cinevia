import CineviaMCP
import CineviaProtocol
import Foundation
import Testing

/// Images in `tools/call` (MCP `content` with `type: image`, `data` Base64, `mimeType`).
@Suite("Images in the tool result")
struct ImageTests {
    /// Smallest PNG (1x1, transparent).
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!

    static func server() -> MCPServer {
        let photo = Tool(name: "screenshot", title: "Screenshot", description: "Image of the screen",
                            input: ["type": "object", "properties": ["image_only": ["type": "boolean"]]], hints: .reading) { a, _ in
            let onlyImage = a["image_only"]?.bool == true
            return ToolResult(structure: onlyImage ? nil : ["width": 1, "height": 1], text: onlyImage ? "" : "1x1 pixels",
                                    images: [ToolImage(data: png, mimeType: "image/png")])
        }
        return MCPServer(info: ServerInfo(name: "test", title: "Test", version: "1"), tools: [photo])
    }

    func call(_ arguments: JSONValue, era: Era) async throws -> [JSONValue] {
        let n: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "screenshot", "arguments": arguments]]
        let a = await Self.server().processRequest(n, context: RequestContext(era: era))
        #expect(a["result"]?["isError"]?.bool == false, "\(a.jsonText())")
        return try #require(a["result"]?["content"]?.list)
    }

    @Test(arguments: [Era.legacy, Era.modern])
    func imageAfterTheText(era: Era) async throws {
        let c = try await call([:], era: era)
        // text, image, then the structure as JSON text
        #expect(c.map { $0["type"]?.text } == ["text", "image", "text"])
        #expect(c[0]["text"]?.text == "1x1 pixels")
        #expect(c[1]["mimeType"]?.text == "image/png")
        let data = try #require(c[1]["data"]?.text)
        #expect(Data(base64Encoded: data) == Self.png && !data.contains("\n"))
        #expect(c[1].object?.keys.sorted() == ["data", "mimeType", "type"])
    }

    @Test func onlyImageWithoutText() async throws {
        let c = try await call(["image_only": true], era: .legacy)
        #expect(c.map { $0["type"]?.text } == ["image"])
    }

    @Test func fromBase64() {
        #expect(ToolImage(base64: Self.png.base64EncodedString(), mimeType: "image/png")?.data == Self.png)
        #expect(ToolImage(base64: "not base64!", mimeType: "image/png") == nil)
    }
}
