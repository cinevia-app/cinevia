// swift-tools-version: 6.0
// MCP-Server-Kern ohne Fremdpakete (nur Foundation und ../FilmhortProtokoll).
//
// - FilmhortMCP:      JSON-RPC 2.0, MCP-Methoden, Streamable HTTP als transportunabhaengige Schicht
//                     (HTTPAnfrage rein, HTTPAntwort raus). Der eigentliche Server haengt das in SwiftNIO ein.
// - SocketHTTP:       kleiner HTTP/1.1-Server auf POSIX-Sockets fuer Beispiel und Tests.
// - Beispielkatalog:  In-Memory-Katalog mit sechs Titeln und den neun Werkzeugen aus protokoll/mcp.md,
//                     dazu die REST-Schicht der Stufen A bis C (Beispielrest) fuer die Konformitaetspruefung.
// - mcp-beispielserver: ausfuehrbar, zum Ausprobieren mit Claude Code.
import PackageDescription

let protokoll: Target.Dependency = .product(name: "FilmhortProtokoll", package: "FilmhortProtokoll")

let package = Package(
    name: "FilmhortMCP",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "FilmhortMCP", targets: ["FilmhortMCP"]),
        .library(name: "SocketHTTP", targets: ["SocketHTTP"]),
        .library(name: "Beispielkatalog", targets: ["Beispielkatalog"]),
        .executable(name: "mcp-beispielserver", targets: ["mcp-beispielserver"]),
    ],
    dependencies: [
        // JSONWert sowie die Ein- und Ausgaben der Werkzeuge (Werkzeugdaten).
        .package(path: "../FilmhortProtokoll"),
    ],
    targets: [
        .target(name: "FilmhortMCP", dependencies: [protokoll]),
        .target(name: "SocketHTTP", dependencies: ["FilmhortMCP"]),
        .target(name: "Beispielkatalog", dependencies: ["FilmhortMCP", protokoll]),
        .executableTarget(name: "mcp-beispielserver", dependencies: ["FilmhortMCP", "SocketHTTP", "Beispielkatalog", protokoll]),
        .testTarget(name: "FilmhortMCPTests", dependencies: ["FilmhortMCP", "SocketHTTP", "Beispielkatalog", protokoll]),
    ]
)
