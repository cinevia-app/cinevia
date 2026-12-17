// swift-tools-version: 6.0
// Codable-Typen zum Mediathek-Protokoll (protokoll/openapi.yaml) und zu den MCP-Werkzeugen
// (protokoll/mcp.md). Keine Fremdpakete; unter Linux nur FoundationEssentials (ohne ICU), wie der Server.
import PackageDescription

let package = Package(
    name: "FilmhortProtokoll",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "FilmhortProtokoll", targets: ["FilmhortProtokoll"]),
    ],
    targets: [
        .target(name: "FilmhortProtokoll"),
        // Beispiele.json liest der Test ueber #filePath (kein Bundle, laeuft so auch ohne volle Foundation).
        .testTarget(name: "FilmhortProtokollTests", dependencies: ["FilmhortProtokoll"], exclude: ["Beispiele.json"]),
    ]
)
