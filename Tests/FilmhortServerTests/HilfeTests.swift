import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Hilfetexte fuer MCP (Auftrag 87) bleiben bei der Doku: genannte Befehle, Werkzeuge und Einstellungen gibt es.
@Suite("MCP-Hilfe")
struct HilfeTests {
    static let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static func doku(_ datei: String) throws -> String { try String(contentsOf: wurzel.appendingPathComponent(datei), encoding: .utf8) }

    /// Woerter in Backticks.
    static func codes(_ s: String) -> Set<String> {
        var r: Set<String> = []
        var teile = s.split(separator: "`", omittingEmptySubsequences: false)
        teile.removeFirst()
        for (i, t) in teile.enumerated() where i % 2 == 0 { r.insert(String(t)) }
        return r
    }

    @Test func alleThemenZweisprachig() {
        #expect(Hilfe.themen.map(\.name) == ["koppeln", "quellen", "begleitton", "sicherung", "aktualisierung", "datenschutz"])
        for t in Hilfe.themen {
            #expect(t.text("de").hasPrefix("# ") && t.text("en").hasPrefix("# "), "\(t.name)")
            #expect(t.text("de") != t.text("en") && t.titel("de") != t.titel("en"), "\(t.name)")
            for s in ["de", "en"] { #expect(!t.text(s).contains("mh1_") && !t.text(s).contains("  "), "\(t.name) \(s)") }
            // Werkzeuge und Einstellungen in beiden Sprachen dieselben
            let werkzeuge = Set(Werkzeugdaten.Name.alle + Werkzeugdaten.Name.nurServer)
            let de = Self.codes(t.text("de")).filter { werkzeuge.contains($0) }, en = Self.codes(t.text("en")).filter { werkzeuge.contains($0) }
            #expect(de == en, "\(t.name): \(de.symmetricDifference(en))")
        }
    }

    @Test func zerlegen() {
        #expect(Hilfe.zerlege("cinevia://hilfe/koppeln")?.thema.name == "koppeln")
        #expect(Hilfe.zerlege("cinevia://hilfe/koppeln")?.sprache == nil)
        #expect(Hilfe.zerlege("cinevia://hilfe/sicherung?sprache=en")?.sprache == "en")
        #expect(Hilfe.zerlege("cinevia://hilfe/sicherung?lang=de-AT")?.sprache == "de")
        #expect(Hilfe.zerlege("cinevia://hilfe/") == nil && Hilfe.zerlege("cinevia://hilfe/x") == nil && Hilfe.zerlege("mediathek://katalog") == nil)
    }

    /// Jeder Befehl `cinevia-server <befehl>` und jede Einstellung in Anfuehrungszeichen steht so auch in der Doku;
    /// jedes Wort in Backticks, das wie ein Werkzeug aussieht (a_b), ist ein Werkzeug oder eine bekannte Einstellung.
    @Test func wieInDerDoku() throws {
        let doku = try Self.doku("docs/installation.md") + Self.doku("docs/installation.en.md") + Self.doku("docs/betrieb.md")
            + Self.doku("docs/server.md") + Self.doku("SECURITY.md")
        let werkzeuge = Set(Werkzeugdaten.Name.alle + Werkzeugdaten.Name.nurServer)
        let sonst: Set<String> = ["begleitton_automatisch", "ton_umwandeln", "network_mode: host"]
        for t in Hilfe.themen {
            for s in ["de", "en"] {
                let text = t.text(s)
                for c in Self.codes(text) {
                    if let r = c.range(of: "\(Produkt.kennung)-server ") {
                        let befehl = c[r.upperBound...].split(separator: " ").first.map(String.init) ?? ""
                        #expect(doku.contains("\(Produkt.kennung)-server \(befehl)"), "\(t.name)/\(s): \(c)")
                    }
                    if c.hasPrefix("\""), let ende = c.dropFirst().firstIndex(of: "\"") {
                        let schluessel = String(c[c.index(after: c.startIndex)..<ende])
                        #expect(doku.contains("\"\(schluessel)\""), "\(t.name)/\(s): \(schluessel)")
                    }
                    if c.range(of: #"^[a-z]+(_[a-z]+)+$"#, options: .regularExpression) != nil {
                        #expect(werkzeuge.contains(c) || sonst.contains(c), "\(t.name)/\(s): \(c)")
                    }
                }
                for k in ["aktualisierungKanal", "mcpKopplung"] where text.contains(k) {
                    #expect(doku.contains(k), "\(k)")
                }
            }
        }
    }
}
