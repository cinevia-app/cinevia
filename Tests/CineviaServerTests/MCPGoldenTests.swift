import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// The server's `tools/list` as a golden file (Tests/CineviaServerTests/Golden/mcp-tools-list.json):
/// every change to names, texts or schemas shows up in the diff. Rewrite with
/// `CINEVIA_GOLDEN=write swift test --filter MCPGoldenTests`.
/// Three minutes like the other suites with a server: under runner load the full run exceeded two minutes
/// (CI 29744, locally in every run under load), although the comparison itself takes seconds.
@Suite("MCP: tools/list golden", .serialized, .timeLimit(.minutes(3)))
struct MCPGoldenTests {
    static var file: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/mcp-tools-list.json").path
    }

    static func tools(_ u: HTTPTests.Environment) async throws -> JSONValue {
        let a = try await MCPTests.modern(u, "tools/list")
        #expect(a.status == 200)
        return try #require(try JSONValue.readInto(Data(a.body))["result"]?["tools"])
    }

    @Test func toolsListUnchanged() async throws {
        try await HTTPTests.withServer { u in
            let actual = try await Self.tools(u).jsonText(pretty: true) + "\n"
            if ProcessInfo.processInfo.environment["CINEVIA_GOLDEN"] == "write" {
                try actual.write(toFile: Self.file, atomically: true, encoding: .utf8)
                return
            }
            let expected = try String(contentsOfFile: Self.file, encoding: .utf8)
            #expect(actual == expected, "tools/list differs from Golden/mcp-tools-list.json; if intended: CINEVIA_GOLDEN=write swift test --filter MCPGoldenTests")
        }
    }

    /// The server offers the shared tools (ToolData.shared) exactly as the example catalog describes them.
    @Test func sharedLikeDescribed() async throws {
        try await HTTPTests.withServer { u in
            let tools = try await Self.tools(u).list ?? []
            for b in ToolData.shared {
                let t = try #require(tools.first { $0["name"]?.text == b.name }, "\(b.name) missing")
                #expect(t["inputSchema"] == b.input && t["outputSchema"] == b.output && t["description"]?.text == b.text, "\(b.name)")
            }
            let names = Set(tools.compactMap { $0["name"]?.text })
            // The server has no playback yet
            #expect(names == Set(ToolData.Name.all + ToolData.Name.onlyServer)
                .subtracting([ToolData.Name.playbackStart, ToolData.Name.playbackControl]))
        }
    }
}
