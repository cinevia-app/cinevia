/// The version number of server and converter, defined only here. Appears in `GET /api/v2/server`
/// (`software.version`), in `--version`, in the log, in the sync `User-Agent` and in the MCP `serverInfo`.
/// `Sources/cinevia-converter/Version.swift` is a symlink to this file. For a new
/// version also update `CHANGELOG.md` (top entry); `VersionTests` checks both.
enum Version {
    static let number = "2.0.1"
}
