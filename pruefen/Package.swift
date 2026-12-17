// swift-tools-version: 6.0
// Konformitaetspruefung eines Servers gegen protokoll/openapi.yaml (Pruefplan in
// protokoll/konformitaet.md, Abschnitt 3.4). Nur Foundation und URLSession, dazu die Protokoll-Typen.
//
// - Pruefung:          Pruefplan, HTTP-Klient, Bericht (Markdown und JSON)
// - protokoll-pruefen: ausfuehrbar, `protokoll-pruefen --url http://127.0.0.1:8443 --token mh1_...`
import PackageDescription

let package = Package(
    name: "pruefen",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "protokoll-pruefen", targets: ["protokoll-pruefen"]),
        .library(name: "Pruefung", targets: ["Pruefung"]),
    ],
    dependencies: [
        .package(path: "../FilmhortProtokoll"),
        // Nur fuer den Test gegen den Beispielserver im selben Prozess.
        .package(path: "../FilmhortMCP"),
    ],
    targets: [
        .target(name: "Pruefung", dependencies: [.product(name: "FilmhortProtokoll", package: "FilmhortProtokoll")]),
        .executableTarget(name: "protokoll-pruefen", dependencies: ["Pruefung"]),
        .testTarget(name: "PruefungTests", dependencies: [
            "Pruefung",
            .product(name: "SocketHTTP", package: "FilmhortMCP"),
            .product(name: "Beispielkatalog", package: "FilmhortMCP"),
        ]),
    ]
)
