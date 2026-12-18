// swift-tools-version: 6.0
// MCP server core without third-party packages (only Foundation and ../CineviaProtocol).
//
// - CineviaMCP:       JSON-RPC 2.0, MCP methods, Streamable HTTP as a transport-independent layer
//                     (HTTPRequest in, HTTPResponse out). The real server plugs this into SwiftNIO.
// - SocketHTTP:       small HTTP/1.1 server on POSIX sockets for the example and tests.
// - ExampleCatalog:   in-memory catalog with six titles and the nine tools from protocol/mcp.md,
//                     plus the REST layer of levels A to C (REST.swift) for the conformance check.
// - mcp-example-server: executable, for trying out with Claude Code.
import PackageDescription

let proto: Target.Dependency = .product(name: "CineviaProtocol", package: "CineviaProtocol")

let package = Package(
    name: "CineviaMCP",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "CineviaMCP", targets: ["CineviaMCP"]),
        .library(name: "SocketHTTP", targets: ["SocketHTTP"]),
        .library(name: "ExampleCatalog", targets: ["ExampleCatalog"]),
        .executable(name: "mcp-example-server", targets: ["mcp-example-server"]),
    ],
    dependencies: [
        // JSONValue as well as the inputs and outputs of the tools (ToolData).
        .package(path: "../CineviaProtocol"),
    ],
    targets: [
        .target(name: "CineviaMCP", dependencies: [proto]),
        .target(name: "SocketHTTP", dependencies: ["CineviaMCP"]),
        .target(name: "ExampleCatalog", dependencies: ["CineviaMCP", proto]),
        .executableTarget(name: "mcp-example-server", dependencies: ["CineviaMCP", "SocketHTTP", "ExampleCatalog", proto]),
        .testTarget(name: "CineviaMCPTests", dependencies: ["CineviaMCP", "SocketHTTP", "ExampleCatalog", proto]),
    ]
)
