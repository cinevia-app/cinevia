import Foundation
import Testing
@testable import filmhort_server

/// Eine Versionsnummer an einer Stelle: Version.swift, der Verweis des Umwandlers darauf und der
/// oberste Eintrag in CHANGELOG.md muessen zusammenpassen.
@Suite struct VersionTests {
    static let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func semver() {
        #expect(Version.nummer.wholeMatch(of: /\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?/) != nil)
        #expect(Produkt.version == Version.nummer)
    }

    @Test func changelogNenntDieVersion() throws {
        let text = try String(contentsOf: Self.wurzel.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        // oberster Eintrag mit Nummer (ein "Unreleased" darueber ist erlaubt)
        let erste = text.split(separator: "\n").first { $0.hasPrefix("## [") && !$0.hasPrefix("## [Unreleased]") }
        // "1.0.0" darf dort auch kurz "1.0" heissen (Vorlage des oeffentlichen Repos)
        var namen = ["## [\(Version.nummer)]"]
        if Version.nummer.hasSuffix(".0"), !Version.nummer.contains("-") { namen.append("## [\(Version.nummer.dropLast(2))]") }
        #expect(namen.contains { erste?.hasPrefix($0) == true }, "CHANGELOG.md: \(erste ?? "kein Eintrag")")
    }

    /// Der Beispielserver (FilmhortMCP) nennt dieselbe Version wie Server und Umwandler.
    @Test func beispielserverGleich() throws {
        let text = try String(contentsOf: Self.wurzel.appendingPathComponent("FilmhortMCP/Sources/Beispielkatalog/Werkzeuge.swift"), encoding: .utf8)
        #expect(text.contains("public static let version = \"\(Version.nummer)\""), "Beispielserver.version weicht von \(Version.nummer) ab")
    }

    @Test func umwandlerVerweistAufDieselbeDatei() throws {
        let pfad = Self.wurzel.appendingPathComponent("Sources/filmhort-umwandler/Version.swift").path
        let ziel = try FileManager.default.destinationOfSymbolicLink(atPath: pfad)
        #expect(ziel == "../filmhort-server/Version.swift")
    }
}
