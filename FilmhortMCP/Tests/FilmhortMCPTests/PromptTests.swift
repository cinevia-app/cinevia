import FilmhortMCP
import FilmhortProtokoll
import Testing

/// prompts/list und prompts/get im Kern (Auftrag Server 87), beide Aeren.
@Suite("MCP: Prompts")
struct PromptTests {
    struct Quelle: PromptQuelle {
        func prompts() async -> [Prompt] {
            [Prompt(name: "hallo", titel: "Hallo", beschreibung: "Gruss",
                    argumente: [PromptArgument(name: "wer", beschreibung: "Name", pflicht: true), PromptArgument(name: "sprache", beschreibung: "de/en")])]
        }

        func hole(name: String, argumente: [String: String]) async throws -> PromptErgebnis {
            PromptErgebnis(beschreibung: "Gruss", nachrichten: [PromptNachricht(.user, (argumente["sprache"] == "en" ? "Hello " : "Hallo ") + (argumente["wer"] ?? "?"))])
        }
    }

    static func server(_ mitPrompts: Bool = true) -> MCPServer {
        MCPServer(info: ServerInfo(name: "test", titel: "Test", version: "1"), werkzeuge: [], prompts: mitPrompts ? Quelle() : nil)
    }

    static func rufe(_ s: MCPServer, _ methode: String, _ params: JSONWert = [:], aera: Aera = .modern) async -> JSONWert {
        await s.bearbeiteAnfrage(["jsonrpc": "2.0", "id": 1, "method": .text(methode), "params": params], umfeld: AnfrageUmfeld(aera: aera))
    }

    @Test(arguments: [Aera.modern, .legacy]) func listeUndHolen(_ aera: Aera) async throws {
        let s = Self.server()
        let l = await Self.rufe(s, "prompts/list", aera: aera)
        let p = try #require(l["result"]?["prompts"]?.liste?.first)
        #expect(p["name"]?.text == "hallo" && p["title"]?.text == "Hallo")
        #expect(p["arguments"]?.liste?.first?["required"] == .bool(true))
        if aera == .modern { #expect(l["result"]?["ttlMs"]?.ganz == 300_000) }

        let g = await Self.rufe(s, "prompts/get", ["name": "hallo", "arguments": ["wer": "Welt", "sprache": "en"]], aera: aera)
        let n = try #require(g["result"]?["messages"]?.liste?.first)
        #expect(n["role"]?.text == "user" && n["content"]?["type"]?.text == "text" && n["content"]?["text"]?.text == "Hello Welt")
        #expect(g["result"]?["description"]?.text == "Gruss")
    }

    @Test func fehler() async throws {
        let s = Self.server()
        // Pflicht-Argument fehlt, unbekannter Prompt, Argument kein Text: -32602
        #expect(await Self.rufe(s, "prompts/get", ["name": "hallo"])["error"]?["code"]?.ganz == -32602)
        #expect(await Self.rufe(s, "prompts/get", ["name": "gibts_nicht"])["error"]?["code"]?.ganz == -32602)
        #expect(await Self.rufe(s, "prompts/get", ["name": "hallo", "arguments": ["wer": 3]])["error"]?["code"]?.ganz == -32602)
        #expect(await Self.rufe(s, "prompts/get", [:])["error"]?["code"]?.ganz == -32602)
    }

    @Test func faehigkeitNurMitQuelle() async throws {
        let mit = await Self.rufe(Self.server(), "server/discover")
        #expect(mit["result"]?["capabilities"]?["prompts"]?["listChanged"] == .bool(false))
        let ohne = await Self.rufe(Self.server(false), "server/discover")
        #expect(ohne["result"]?["capabilities"]?["prompts"] == nil)
        #expect(await Self.rufe(Self.server(false), "prompts/list")["result"]?["prompts"]?.liste?.isEmpty == true)
    }
}
