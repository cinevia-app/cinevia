import CineviaMCP
import CineviaProtocol
import Testing

/// prompts/list and prompts/get in the core (server task 87), both eras.
@Suite("MCP: Prompts")
struct PromptTests {
    struct Source: PromptSource {
        func prompts() async -> [Prompt] {
            [Prompt(name: "hello", title: "Hello", description: "Greeting",
                    arguments: [PromptArgument(name: "who", description: "Name", required: true), PromptArgument(name: "language", description: "de/en")])]
        }

        func fetch(name: String, arguments: [String: String]) async throws -> PromptResult {
            PromptResult(description: "Greeting", messages: [PromptMessage(.user, (arguments["language"] == "en" ? "Hello " : "Hallo ") + (arguments["who"] ?? "?"))])  // language-check: german-data (German greeting for language de)
        }
    }

    static func server(_ withPrompts: Bool = true) -> MCPServer {
        MCPServer(info: ServerInfo(name: "test", title: "Test", version: "1"), tools: [], prompts: withPrompts ? Source() : nil)
    }

    static func call(_ s: MCPServer, _ method: String, _ params: JSONValue = [:], era: Era = .modern) async -> JSONValue {
        await s.processRequest(["jsonrpc": "2.0", "id": 1, "method": .text(method), "params": params], context: RequestContext(era: era))
    }

    @Test(arguments: [Era.modern, .legacy]) func listAndFetch(_ era: Era) async throws {
        let s = Self.server()
        let l = await Self.call(s, "prompts/list", era: era)
        let p = try #require(l["result"]?["prompts"]?.list?.first)
        #expect(p["name"]?.text == "hello" && p["title"]?.text == "Hello")
        #expect(p["arguments"]?.list?.first?["required"] == .bool(true))
        if era == .modern { #expect(l["result"]?["ttlMs"]?.whole == 300_000) }

        let g = await Self.call(s, "prompts/get", ["name": "hello", "arguments": ["who": "World", "language": "en"]], era: era)
        let n = try #require(g["result"]?["messages"]?.list?.first)
        #expect(n["role"]?.text == "user" && n["content"]?["type"]?.text == "text" && n["content"]?["text"]?.text == "Hello World")
        #expect(g["result"]?["description"]?.text == "Greeting")
    }

    @Test func failure() async throws {
        let s = Self.server()
        // required argument missing, unknown prompt, argument not text: -32602
        #expect(await Self.call(s, "prompts/get", ["name": "hello"])["error"]?["code"]?.whole == -32602)
        #expect(await Self.call(s, "prompts/get", ["name": "does_not_exist"])["error"]?["code"]?.whole == -32602)
        #expect(await Self.call(s, "prompts/get", ["name": "hello", "arguments": ["who": 3]])["error"]?["code"]?.whole == -32602)
        #expect(await Self.call(s, "prompts/get", [:])["error"]?["code"]?.whole == -32602)
    }

    @Test func capabilityOnlyWithSource() async throws {
        let with = await Self.call(Self.server(), "server/discover")
        #expect(with["result"]?["capabilities"]?["prompts"]?["listChanged"] == .bool(false))
        let without = await Self.call(Self.server(false), "server/discover")
        #expect(without["result"]?["capabilities"]?["prompts"] == nil)
        #expect(await Self.call(Self.server(false), "prompts/list")["result"]?["prompts"]?.list?.isEmpty == true)
    }
}
