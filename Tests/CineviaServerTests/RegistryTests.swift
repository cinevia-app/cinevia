import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// server.json for the official MCP Registry (brief 87): limits of the 2025-12-11 schema and the same version as
/// the program, the same image as the label in the Dockerfiles. Full schema validation: docs/mcp-directories.md.
@Suite("MCP Registry: server.json")
struct RegistryTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func matchesToProgram() throws {
        let d = try JSONValue.readInto(Data(contentsOf: Self.root.appendingPathComponent("server.json")))
        let name = try #require(d["name"]?.text)
        #expect(name == "io.github.cinevia-app/cinevia")
        #expect(name.range(of: #"^[a-zA-Z0-9.-]+/[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil)
        #expect(d["$schema"]?.text == "https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json")
        let description = try #require(d["description"]?.text)
        #expect(!description.isEmpty && description.count <= 100, "\(description.count) characters")
        #expect((d["title"]?.text?.count ?? 0) <= 100)
        #expect(d["version"]?.text == Version.number, "raise the server.json version together with Version.swift")

        let remote = try #require(d["remotes"]?.list?.first)
        #expect(remote["type"]?.text == "streamable-http" && remote["url"]?.text?.hasSuffix(MCPIntegration.path) == true)
        let packet = try #require(d["packages"]?.list?.first)
        #expect(packet["registryType"]?.text == "oci" && packet["version"] == nil, "OCI: version only in the image tag (the registry rejects the field)")

        #expect(packet["identifier"]?.text == "ghcr.io/cinevia-app/cinevia-server:\(Version.number)")

        let meta = try #require(d["_meta"]?["io.modelcontextprotocol.registry/publisher-provided"])
        #expect(meta.jsonText().utf8.count < 4096)
        #expect(d.jsonText().utf8.count < 131_072)

        for file in ["Dockerfile", "Dockerfile.dist"] {
            let s = try String(contentsOf: Self.root.appendingPathComponent(file), encoding: .utf8)
            #expect(s.contains("LABEL io.modelcontextprotocol.server.name=\"\(name)\""), "\(file)")
        }
    }
}
