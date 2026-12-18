import Foundation
import Testing
@testable import cinevia_server

/// One version number in one place: Version.swift, the converter's link to it and the top entry in
/// CHANGELOG.md must agree.
@Suite struct VersionTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func semver() {
        #expect(Version.number.wholeMatch(of: /\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?/) != nil)
        #expect(Product.version == Version.number)
    }

    @Test func changelogNamesTheVersion() throws {
        let text = try String(contentsOf: Self.root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        // top entry with a number (an "Unreleased" above it is allowed)
        let first = text.split(separator: "\n").first { $0.hasPrefix("## [") && !$0.hasPrefix("## [Unreleased]") }
        // "1.0.0" may also be written as just "1.0" there (template of the public repo)
        var names = ["## [\(Version.number)]"]
        if Version.number.hasSuffix(".0"), !Version.number.contains("-") { names.append("## [\(Version.number.dropLast(2))]") }
        #expect(names.contains { first?.hasPrefix($0) == true }, "CHANGELOG.md: \(first ?? "no entry")")
    }

    /// The example server (CineviaMCP) names the same version as server and converter.
    @Test func exampleServerEqual() throws {
        let text = try String(contentsOf: Self.root.appendingPathComponent("CineviaMCP/Sources/ExampleCatalog/Tools.swift"), encoding: .utf8)
        #expect(text.contains("public static let version = \"\(Version.number)\""), "ExampleServer.version differs from \(Version.number)")
    }

    @Test func converterRefersOnSameFile() throws {
        let path = Self.root.appendingPathComponent("Sources/cinevia-converter/Version.swift").path
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: path)
        #expect(target == "../cinevia-server/Version.swift")
    }
}
