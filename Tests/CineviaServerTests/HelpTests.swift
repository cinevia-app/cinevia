import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Help texts for MCP (brief 87) stay in line with the docs: the commands, tools and settings they mention exist.
@Suite("MCP help")
struct HelpTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static func docs(_ file: String) throws -> String { try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) }

    /// Words in backticks.
    static func codes(_ s: String) -> Set<String> {
        var r: Set<String> = []
        var parts = s.split(separator: "`", omittingEmptySubsequences: false)
        parts.removeFirst()
        for (i, t) in parts.enumerated() where i % 2 == 0 { r.insert(String(t)) }
        return r
    }

    @Test func allTopicsBilingual() {
        #expect(Help.topics.map(\.name) == ["pairing", "sources", "companion_audio", "backup", "update", "privacy"])
        for t in Help.topics {
            #expect(t.text("de").hasPrefix("# ") && t.text("en").hasPrefix("# "), "\(t.name)")
            #expect(t.text("de") != t.text("en") && t.title("de") != t.title("en"), "\(t.name)")
            for s in ["de", "en"] { #expect(!t.text(s).contains("mh1_") && !t.text(s).contains("  "), "\(t.name) \(s)") }
            // tools and settings are the same in both languages
            let tools = Set(ToolData.Name.all + ToolData.Name.onlyServer)
            let de = Self.codes(t.text("de")).filter { tools.contains($0) }, en = Self.codes(t.text("en")).filter { tools.contains($0) }
            #expect(de == en, "\(t.name): \(de.symmetricDifference(en))")
        }
    }

    @Test func parse() {
        #expect(Help.parse("cinevia://help/pairing")?.topic.name == "pairing")
        #expect(Help.parse("cinevia://help/pairing")?.language == nil)
        #expect(Help.parse("cinevia://help/backup?language=en")?.language == "en")
        #expect(Help.parse("cinevia://help/backup?lang=de-AT")?.language == "de")
        #expect(Help.parse("cinevia://help/") == nil && Help.parse("cinevia://help/x") == nil && Help.parse("cinevia://catalog") == nil)
    }

    /// Every command `cinevia-server <command>` and every quoted setting appears the same way in the docs;
    /// every word in backticks that looks like a tool (a_b) is a tool or a known setting.
    @Test func likeInTheDocs() throws {
        let docs = try Self.docs("docs/installation.de.md") + Self.docs("docs/installation.md") + Self.docs("docs/operations.md")
            + Self.docs("docs/server.md") + Self.docs("SECURITY.md")
        let tools = Set(ToolData.Name.all + ToolData.Name.onlyServer)
        let otherwise: Set<String> = ["companion_audio_automatic", "convert_audio", "network_mode: host"]
        for t in Help.topics {
            for s in ["de", "en"] {
                let text = t.text(s)
                for c in Self.codes(text) {
                    if let r = c.range(of: "\(Product.identifier)-server ") {
                        let command = c[r.upperBound...].split(separator: " ").first.map(String.init) ?? ""
                        #expect(docs.contains("\(Product.identifier)-server \(command)"), "\(t.name)/\(s): \(c)")
                    }
                    if c.hasPrefix("\""), let end = c.dropFirst().firstIndex(of: "\"") {
                        let key = String(c[c.index(after: c.startIndex)..<end])
                        #expect(docs.contains("\"\(key)\""), "\(t.name)/\(s): \(key)")
                    }
                    if c.range(of: #"^[a-z]+(_[a-z]+)+$"#, options: .regularExpression) != nil {
                        #expect(tools.contains(c) || otherwise.contains(c), "\(t.name)/\(s): \(c)")
                    }
                }
                for k in ["updateChannel", "mcpPairing"] where text.contains(k) {
                    #expect(docs.contains(k), "\(k)")
                }
            }
        }
    }
}
