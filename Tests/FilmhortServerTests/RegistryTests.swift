import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// server.json fuer die offizielle MCP Registry (Auftrag 87): Grenzen des Schemas 2025-12-11 und gleiche Version wie
/// das Programm, gleiches Image wie das Label in den Dockerfiles. Volle Schemapruefung: docs/mcp-verzeichnisse.md.
@Suite("MCP Registry: server.json")
struct RegistryTests {
    static let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func passtZumProgramm() throws {
        let d = try JSONWert.lies(Data(contentsOf: Self.wurzel.appendingPathComponent("server.json")))
        let name = try #require(d["name"]?.text)
        #expect(name == "io.github.cinevia-app/cinevia")
        #expect(name.range(of: #"^[a-zA-Z0-9.-]+/[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil)
        #expect(d["$schema"]?.text == "https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json")
        let beschreibung = try #require(d["description"]?.text)
        #expect(!beschreibung.isEmpty && beschreibung.count <= 100, "\(beschreibung.count) Zeichen")
        #expect((d["title"]?.text?.count ?? 0) <= 100)
        #expect(d["version"]?.text == Version.nummer, "server.json version mit Version.swift anheben")

        let remote = try #require(d["remotes"]?.liste?.first)
        #expect(remote["type"]?.text == "streamable-http" && remote["url"]?.text?.hasSuffix(MCPAnbindung.pfad) == true)
        let paket = try #require(d["packages"]?.liste?.first)
        #expect(paket["registryType"]?.text == "oci" && paket["version"] == nil, "OCI: Version nur im Image-Tag (Registry lehnt das Feld ab)")
        #expect(paket["identifier"]?.text == "ghcr.io/cinevia-app/cinevia-server:\(Version.nummer)")

        let meta = try #require(d["_meta"]?["io.modelcontextprotocol.registry/publisher-provided"])
        #expect(meta.jsonText().utf8.count < 4096)
        #expect(d.jsonText().utf8.count < 131_072)

        for datei in ["Dockerfile", "Dockerfile.dist"] {
            let s = try String(contentsOf: Self.wurzel.appendingPathComponent(datei), encoding: .utf8)
            #expect(s.contains("LABEL io.modelcontextprotocol.server.name=\"\(name)\""), "\(datei)")
        }
    }
}
