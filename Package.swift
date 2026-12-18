// swift-tools-version: 6.0
import PackageDescription

// The product name appears only here (package and module names) and in `Product.swift`.
let package = Package(
    name: "cinevia",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .executable(name: "cinevia-server", targets: ["cinevia-server"]),
        .executable(name: "cinevia-converter", targets: ["cinevia-converter"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.30.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        // JSON types of the protocol (protocol/openapi.yaml), in the same repository.
        .package(path: "CineviaProtocol"),
        // Disc core without dependencies (also for the app), in the same repository.
        .package(path: "CineviaCore"),
        // MCP core (JSON-RPC, Streamable HTTP), in the same repository.
        .package(path: "CineviaMCP"),
    ],
    targets: [
        // SQLite from the system (macOS SDK, libsqlite3-dev; for musl see scripts/build-linux.sh).
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),

        .executableTarget(
            name: "cinevia-server",
            dependencies: [
                .product(name: "CineviaCore", package: "CineviaCore"),
                "CSQLite",
                .product(name: "CineviaProtocol", package: "CineviaProtocol"),
                .product(name: "CineviaMCP", package: "CineviaMCP"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),

        // Optional converter (docs/converter.md): motion smoothing via VideoToolbox (macOS only),
        // audio conversion via ffmpeg as an external program, service against the server (`serve`).
        .executableTarget(
            name: "cinevia-converter",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "CineviaProtocol", package: "CineviaProtocol"),
            ]
        ),

        .testTarget(
            name: "CineviaServerTests",
            dependencies: [
                "cinevia-server",
                .product(name: "CineviaCore", package: "CineviaCore"),
                .product(name: "CineviaProtocol", package: "CineviaProtocol"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ]
        ),
        .testTarget(
            name: "CineviaConverterTests",
            dependencies: [
                "cinevia-converter",
                .product(name: "CineviaProtocol", package: "CineviaProtocol"),
                .product(name: "CineviaMCP", package: "CineviaMCP"),
                .product(name: "SocketHTTP", package: "CineviaMCP"),
            ],
            // Subtitle images for realTesseract (TextRecognitionTests), from check/tools/text_probe.py
            exclude: ["Images"]
        ),
    ]
)
