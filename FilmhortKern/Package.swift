// swift-tools-version: 6.0
// Disc-Kern: Abbilder (UDF, ISO 9660), Blu-ray (MPLS, CLPI), DVD (IFO), Matroska, MP4. Keine
// Fremdpakete, nur die Standardbibliothek (und Foundation in den Tests), damit die App ihn ohne
// swift-nio einbinden kann (filmhort-app, FilmhortEngine). Der Server haengt per Pfad daran.
import PackageDescription

let package = Package(
    name: "FilmhortKern",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "FilmhortKern", targets: ["FilmhortKern"]),
    ],
    targets: [
        .target(name: "FilmhortKern"),
        .testTarget(name: "FilmhortKernTests", dependencies: ["FilmhortKern"], exclude: ["Fuzzdaten"]),
    ]
)
