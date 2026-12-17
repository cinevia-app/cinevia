import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// `tools/list` des Servers als Golden-Datei (Tests/FilmhortServerTests/Golden/mcp-tools-list.json):
/// jede Aenderung an Namen, Texten oder Schemas faellt im Diff auf. Neu schreiben mit
/// `FILMHORT_GOLDEN=schreiben swift test --filter MCPGoldenTests`.
/// Drei Minuten wie die anderen Suiten mit Server: unter Last des Runners riss der volle Lauf die zwei Minuten
/// (CI 29744, lokal in jedem Lauf unter Last), obwohl der Vergleich selbst Sekunden dauert.
@Suite("MCP: tools/list golden", .serialized, .timeLimit(.minutes(3)))
struct MCPGoldenTests {
    static var datei: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/mcp-tools-list.json").path
    }

    static func werkzeuge(_ u: HTTPTests.Umgebung) async throws -> JSONWert {
        let a = try await MCPTests.modern(u, "tools/list")
        #expect(a.status == 200)
        return try #require(try JSONWert.lies(Data(a.koerper))["result"]?["tools"])
    }

    @Test func toolsListUnveraendert() async throws {
        try await HTTPTests.mitServer { u in
            let ist = try await Self.werkzeuge(u).jsonText(huebsch: true) + "\n"
            if ProcessInfo.processInfo.environment["FILMHORT_GOLDEN"] == "schreiben" {
                try ist.write(toFile: Self.datei, atomically: true, encoding: .utf8)
                return
            }
            let soll = try String(contentsOfFile: Self.datei, encoding: .utf8)
            #expect(ist == soll, "tools/list weicht von Golden/mcp-tools-list.json ab; gewollt: FILMHORT_GOLDEN=schreiben swift test --filter MCPGoldenTests")
        }
    }

    /// Die gemeinsamen Werkzeuge (Werkzeugdaten.gemeinsam) bietet der Server genau so an wie der Beispielkatalog.
    @Test func gemeinsameWieBeschrieben() async throws {
        try await HTTPTests.mitServer { u in
            let tools = try await Self.werkzeuge(u).liste ?? []
            for b in Werkzeugdaten.gemeinsam {
                let t = try #require(tools.first { $0["name"]?.text == b.name }, "\(b.name) fehlt")
                #expect(t["inputSchema"] == b.eingabe && t["outputSchema"] == b.ausgabe && t["description"]?.text == b.text, "\(b.name)")
            }
            let namen = Set(tools.compactMap { $0["name"]?.text })
            // Wiedergabe gibt es am Server noch nicht
            #expect(namen == Set(Werkzeugdaten.Name.alle + Werkzeugdaten.Name.nurServer)
                .subtracting([Werkzeugdaten.Name.wiedergabeStarten, Werkzeugdaten.Name.wiedergabeSteuern]))
        }
    }
}
