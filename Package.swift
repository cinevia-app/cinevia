// swift-tools-version: 6.0
import PackageDescription

// Der Produktname steht nur hier (Paket- und Modulnamen) und in `Produkt.swift`.
let package = Package(
    name: "filmhort",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .executable(name: "cinevia-server", targets: ["filmhort-server"]),
        .executable(name: "cinevia-umwandler", targets: ["filmhort-umwandler"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.30.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        // JSON-Typen des Protokolls (protokoll/openapi.yaml), im selben Repo.
        .package(path: "FilmhortProtokoll"),
        // Disc-Kern ohne Abhaengigkeiten (auch fuer die App), im selben Repo.
        .package(path: "FilmhortKern"),
        // MCP-Kern (JSON-RPC, Streamable HTTP), im selben Repo.
        .package(path: "FilmhortMCP"),
    ],
    targets: [
        // SQLite aus dem System (macOS-SDK, libsqlite3-dev; fuer musl siehe scripts/baue-linux.sh).
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),

        .executableTarget(
            name: "filmhort-server",
            dependencies: [
                .product(name: "FilmhortKern", package: "FilmhortKern"),
                "CSQLite",
                .product(name: "FilmhortProtokoll", package: "FilmhortProtokoll"),
                .product(name: "FilmhortMCP", package: "FilmhortMCP"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),

        // Optionaler Umwandler (docs/umwandler.md): Bewegungsglaettung ueber VideoToolbox (nur macOS),
        // Tonumwandlung ueber ffmpeg als externes Programm, Dienst gegen den Server (`dienen`).
        .executableTarget(
            name: "filmhort-umwandler",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "FilmhortProtokoll", package: "FilmhortProtokoll"),
            ]
        ),

        .testTarget(
            name: "FilmhortServerTests",
            dependencies: [
                "filmhort-server",
                .product(name: "FilmhortKern", package: "FilmhortKern"),
                .product(name: "FilmhortProtokoll", package: "FilmhortProtokoll"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ]
        ),
        .testTarget(
            name: "FilmhortUmwandlerTests",
            dependencies: [
                "filmhort-umwandler",
                .product(name: "FilmhortProtokoll", package: "FilmhortProtokoll"),
                .product(name: "FilmhortMCP", package: "FilmhortMCP"),
                .product(name: "SocketHTTP", package: "FilmhortMCP"),
            ],
            // Untertitelbilder fuer echterTesseract (TexterkennungTests), aus pruefen/werkzeuge/textprobe.py
            exclude: ["Bilder"]
        ),
    ]
)
