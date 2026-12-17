import Foundation
import Testing

/// Der Server baut fuer Linux gegen FoundationEssentials (Static Linux SDK, musl). Dort fehlen die
/// String-Methoden aus NSString (`range(of:options:)`, `trimmingCharacters(in:)`,
/// `components(separatedBy:)`, `replacingOccurrences(of:with:)`, `String(format:)` ...). Auf dem Mac
/// kompiliert das trotzdem, erst `linux-dist` faellt um (Pipeline 28432: `range(of: ".m", options:
/// .backwards)` traf das private `BackwardsOption` aus Bonjour/Ankuendigung.swift). Dieser Test sucht
/// die Muster im Quelltext, damit der Fehler schon in `testen:server` auffaellt.
@Suite("Linux: keine Foundation-only-APIs im Server")
struct LinuxQuelltextTests {
    static let verboten: [(muster: String, ersatz: String)] = [
        ("range(of:", "eigene Suche (firstRange(of:) aus der Standardbibliothek, Schleife ueber Array(s))"),
        ("trimmingCharacters(in:", "ohneRand(_:)"),
        ("components(separatedBy:", "split(separator:omittingEmptySubsequences:)"),
        ("replacingOccurrences(of:", "eigene Ersetzung"),
        ("String(format:", "eigene Formatierung"),
        ("NSString", "String"),
        (".regularExpression", "eigener Vergleich"),
        ("NSRegularExpression", "eigener Vergleich"),
        ("DateFormatter", "Zeitformat"),
        ("NumberFormatter", "eigene Formatierung"),
        (".caseInsensitive", "lowercased()"),
        // /proc und /sys (st_size 0): Foundation unter Linux liest sie falsch (Server-Sitzung 83)
        ("contentsOfFile: \"/proc", "Posix.text(_:)"),
        ("contentsOfFile: \"/sys", "Posix.text(_:)"),
        ("contents(atPath: \"/proc", "Posix.text(_:)"),
        ("contents(atPath: \"/sys", "Posix.text(_:)"),
        ("localizedCaseInsensitive", "lowercased()"),
    ]

    /// Eigene Helfer mit gleichem Namen (nur in dieser Datei erlaubt).
    static let ausnahmen: [String: [String]] = [
        "Bonjour/Ankuendigung.swift": ["range(of:"],
    ]

    static var serverOrdner: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/filmhort-server")
    }

    @Test func keineFoundationOnlyAPIs() throws {
        let fm = FileManager.default
        let basis = Self.serverOrdner.path
        let dateien = try #require(fm.enumerator(atPath: basis)).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        #expect(dateien.count > 50, "Quelltext nicht gefunden unter \(basis)")
        var funde: [String] = []
        for d in dateien.sorted() {
            let text = try String(contentsOfFile: basis + "/" + d, encoding: .utf8)
            for (nr, zeile) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = zeile.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                for (m, ersatz) in Self.verboten where code.contains(m) && !(Self.ausnahmen[d] ?? []).contains(m) {
                    funde.append("\(d):\(nr + 1): \(m) -> \(ersatz)")
                }
            }
        }
        #expect(funde.isEmpty, "Unter Linux (FoundationEssentials) nicht vorhanden:\n\(funde.joined(separator: "\n"))")
    }

    /// Der Test selbst findet das Muster (sonst prueft er nichts).
    @Test func erkenntDasMuster() {
        let zeile = #"guard let r = etag.range(of: ".m", options: .backwards) else { return }"#
        #expect(Self.verboten.contains { zeile.contains($0.muster) })
    }
}
