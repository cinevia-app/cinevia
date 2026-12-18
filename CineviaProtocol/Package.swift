// swift-tools-version: 6.0
// Codable types for the library protocol (protocol/openapi.yaml) and the MCP tools
// (protocol/mcp.md). No third-party packages; on Linux only FoundationEssentials (without ICU), like the server.
import PackageDescription

let package = Package(
    name: "CineviaProtocol",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "CineviaProtocol", targets: ["CineviaProtocol"]),
    ],
    targets: [
        .target(name: "CineviaProtocol"),
        // The test reads Examples.json via #filePath (no bundle, so it also runs without full Foundation).
        .testTarget(name: "CineviaProtocolTests", dependencies: ["CineviaProtocol"], exclude: ["Examples.json"]),
    ]
)
