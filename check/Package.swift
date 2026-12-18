// swift-tools-version: 6.0
// Conformance check of a server against protocol/openapi.yaml (check plan in
// protocol/conformance.md, section 3.4). Only Foundation and URLSession, plus the protocol types.
//
// - Check:       check plan, HTTP client, report (Markdown and JSON)
// - proto-check: executable, `proto-check --url http://127.0.0.1:8443 --token mh1_...`
import PackageDescription

let package = Package(
    name: "check",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "proto-check", targets: ["proto-check"]),
        .library(name: "Check", targets: ["Check"]),
    ],
    dependencies: [
        .package(path: "../CineviaProtocol"),
        // Only for the test against the example server in the same process.
        .package(path: "../CineviaMCP"),
    ],
    targets: [
        .target(name: "Check", dependencies: [.product(name: "CineviaProtocol", package: "CineviaProtocol")]),
        .executableTarget(name: "proto-check", dependencies: ["Check"]),
        .testTarget(name: "CheckTests", dependencies: [
            "Check",
            .product(name: "SocketHTTP", package: "CineviaMCP"),
            .product(name: "ExampleCatalog", package: "CineviaMCP"),
        ]),
    ]
)
