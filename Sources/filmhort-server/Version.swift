/// Die Versionsnummer von Server und Umwandler, nur hier. Erscheint in `GET /api/v1/server`
/// (`software.version`), in `--version`, im Log, im `User-Agent` des Abgleichs und im MCP-`serverInfo`.
/// `Sources/filmhort-umwandler/Version.swift` ist ein Verweis auf diese Datei. Bei einer neuen
/// Version auch `CHANGELOG.md` (oberster Eintrag) nachziehen; `VersionTests` prueft beides.
enum Version {
    static let nummer = "1.0.0"
}
