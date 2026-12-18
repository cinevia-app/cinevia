// swift-tools-version: 6.0
// Disc core: images (UDF, ISO 9660), Blu-ray (MPLS, CLPI), DVD (IFO), Matroska, MP4. No
// third-party packages, only the standard library (and Foundation in the tests), so the app can
// include it without swift-nio. The server depends on it by path.
import PackageDescription

let package = Package(
    name: "CineviaCore",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "CineviaCore", targets: ["CineviaCore"]),
    ],
    targets: [
        .target(name: "CineviaCore"),
        .testTarget(name: "CineviaCoreTests", dependencies: ["CineviaCore"], exclude: ["FuzzData"]),
    ]
)
