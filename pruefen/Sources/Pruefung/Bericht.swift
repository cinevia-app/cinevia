import FilmhortProtokoll
import Foundation

public struct Bericht: Codable, Sendable {
    public var url: String
    public var stufe: Stufe
    public var beginn: String
    public var dauerMs: Int
    public var server: ServerAuskunft?
    /// Woher das Token kam (`--token`, Pairing oder leer).
    public var token: String
    public var befunde: [Befund]
    public var hinweise: [String]

    public var zaehlung: [Ergebnis: Int] {
        Dictionary(grouping: befunde, by: \.ergebnis).mapValues(\.count)
    }

    /// Bestanden, wenn kein MUSS-Punkt abweicht.
    public var bestanden: Bool {
        !befunde.contains { $0.ergebnis == .abweichung && $0.punkt.pflicht == .muss }
    }

    public func json() -> Data {
        let e = Protokoll.encoder
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data()
    }

    static func zelle(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    public func markdown() -> String {
        let z = zaehlung
        var m = "# Konformitaetspruefung Stufe \(stufe.rawValue)\n\n"
        m += "| | |\n|---|---|\n"
        m += "| Server | `\(url)` |\n"
        if let s = server {
            m += "| Name | \(Self.zelle(s.name)) (`\(s.serverId)`) |\n"
            m += "| Software | \(Self.zelle([s.software?.name, s.software?.version].compactMap { $0 }.joined(separator: " "))) |\n"
            m += "| Protokoll | \(s.protokollVersion) (\(s.protokollVersionen.joined(separator: ", "))) |\n"
        }
        m += "| Token | \(token.isEmpty ? "keins" : token) |\n"
        m += "| Beginn | \(beginn), \(dauerMs) ms |\n"
        m += "| Ergebnis | **\(bestanden ? "bestanden" : "nicht bestanden")**: \(z[.bestanden] ?? 0) bestanden, \(z[.abweichung] ?? 0) Abweichungen, \(z[.uebersprungen] ?? 0) uebersprungen |\n\n"
        m += "| Nr. | Punkt | | Ergebnis | Befund |\n|---|---|---|---|---|\n"
        for b in befunde {
            let zeichen = switch b.ergebnis { case .bestanden: "bestanden"; case .abweichung: "**Abweichung**"; case .uebersprungen: "uebersprungen" }
            m += "| \(b.punkt.id) | \(Self.zelle(b.punkt.titel)) | \(b.punkt.pflicht.rawValue) | \(zeichen) | \(Self.zelle(b.meldungen.joined(separator: "; "))) |\n"
        }
        let abw = befunde.filter { $0.ergebnis != .bestanden }
        if !abw.isEmpty {
            m += "\n## Einzelheiten\n"
            for b in abw {
                m += "\n### \(b.punkt.id) \(b.punkt.titel)\n\nBezug: \(b.punkt.bezug)\n\n"
                for x in b.meldungen { m += "- \(x)\n" }
                if !b.anfragen.isEmpty {
                    m += "\n```\n"
                    for a in b.anfragen { m += "\(a.methode) \(a.pfad) -> \(a.status.map(String.init) ?? "keine Antwort")\(a.fehler.map { " (\($0))" } ?? "") \(a.ms) ms\n" }
                    m += "```\n"
                }
            }
        }
        if !hinweise.isEmpty {
            m += "\n## Hinweise\n\n"
            for h in hinweise { m += "- \(h)\n" }
        }
        return m
    }
}
