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
        #expect(Help.topics.map(\.name) == ["installation", "apps", "pairing", "remote_access", "discs", "sources", "converter", "companion_audio",
                                               "backup", "moving", "update", "privacy"])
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

    /// Mistakes that would do harm or lead nowhere: the normal port never belongs in the router, the HD DVD needs its name.
    @Test func whatMustBeThere() throws {
        for s in ["de", "en"] {
            let away = try #require(Help.topic("remote_access")).text(s)
            #expect(away.contains(s == "de" ? "Nie den normalen Port 8443 freigeben" : "Never forward the normal port 8443"))   // language-check: german-data
            let discs = try #require(Help.topic("discs")).text(s)
            for w in ["HD DVD.mkv", "HVDVD_TS", "Xbox 360", "LibreDrive", "1.0.1", "cinevia-app/cinevia-sichern"] { #expect(discs.contains(w), "\(s): \(w)") }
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
            + Self.docs("docs/server.md") + Self.docs("SECURITY.md") + Self.docs("docs/remote-access.md")
        let tools = Set(ToolData.Name.all + ToolData.Name.onlyServer)
        let otherwise: Set<String> = ["companion_audio_automatic", "convert_audio", "network_mode: host", "backup_daily", "remote_access"]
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

    // MARK: Shared help (KnowledgeData.swift)

    @Test func sharedTopicsComplete() {
        let k = Knowledge.shared
        #expect(k.entries.count > 150 && k.sections.count >= 10)
        for e in k.entries {
            for l in ["de", "en"] {
                let t = k.render(e, l)
                #expect(!t.contains("[[") && !t.contains("{{") && t.count > 80, "\(e.id) \(l)")
            }
        }
    }

    /// Every topic is found by its own first question, in both languages.
    @Test func searchFindsEveryTopic() {
        let k = Knowledge.shared
        var missed: [String] = []
        for e in k.entries {
            for l in ["de", "en"] {
                guard let q = e.text(l).questions.first else { continue }
                if !k.search(q, l, limit: 3).contains(where: { $0.entry.id == e.id }) { missed.append("\(e.id) \(l)") }
            }
        }
        #expect(missed.isEmpty, "\(missed)")
    }

    @Test func answers() throws {
        func ask(_ q: String, _ l: String) throws -> String { try MCPTools.help(HelpInput(question: q, language: l)).1 }
        #expect(try ask("bash: curl: command not found", "en").contains("apt install -y curl"))
        #expect(try ask("Handy geklaut, wie sperre ich es aus?", "de").contains("revoke"))
        #expect(try ask("xqzt vlorp", "en").contains("nothing on this"))
        #expect(try MCPTools.help(HelpInput(topic: "pairing", language: "en")).0.topic == "pairing")
        #expect(try MCPTools.help(HelpInput(topic: "change-port", language: "en")).1.contains("9443"))
        #expect(try MCPTools.help(HelpInput(topic: "playback", language: "en")).0.topics?.isEmpty == false)
        #expect(throws: (any Error).self) { try MCPTools.help(HelpInput(topic: "nothing_like_it")) }
    }
}
