import Foundation
import Testing

/// On Linux the server builds against FoundationEssentials (Static Linux SDK, musl). It lacks the
/// NSString string methods (`range(of:options:)`, `trimmingCharacters(in:)`,
/// `components(separatedBy:)`, `replacingOccurrences(of:with:)`, `String(format:)` ...). On the Mac
/// it still compiles; only `linux-dist` breaks (pipeline 28432: `range(of: ".m", options:
/// .backwards)` hit the private `BackwardsOption` from Bonjour/Announcement.swift). This test searches
/// the source for the patterns so the error already shows up in the server test job.
@Suite("Linux: no Foundation-only APIs in the server")
struct LinuxSourceCodeTests {
    static let forbidden: [(pattern: String, fallback: String)] = [
        ("range(of:", "own search (firstRange(of:) from the standard library, loop over Array(s))"),
        ("trimmingCharacters(in:", "withoutBorder(_:)"),
        ("components(separatedBy:", "split(separator:omittingEmptySubsequences:)"),
        ("replacingOccurrences(of:", "own replacement"),
        ("String(format:", "own formatting"),
        ("NSString", "String"),
        (".regularExpression", "own comparison"),
        ("NSRegularExpression", "own comparison"),
        ("DateFormatter", "TimeFormat"),
        ("NumberFormatter", "own formatting"),
        (".caseInsensitive", "lowercased()"),
        // /proc and /sys (st_size 0): Foundation on Linux reads them wrong (server session 83)
        ("contentsOfFile: \"/proc", "Posix.text(_:)"),
        ("contentsOfFile: \"/sys", "Posix.text(_:)"),
        ("contents(atPath: \"/proc", "Posix.text(_:)"),
        ("contents(atPath: \"/sys", "Posix.text(_:)"),
        ("localizedCaseInsensitive", "lowercased()"),
    ]

    /// Own helpers with the same name (allowed only in this file).
    static let exceptions: [String: [String]] = [
        "Bonjour/Announcement.swift": ["range(of:"],
    ]

    static var serverFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/cinevia-server")
    }

    @Test func noFoundationOnlyAPIs() throws {
        let fm = FileManager.default
        let base = Self.serverFolder.path
        let files = try #require(fm.enumerator(atPath: base)).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        #expect(files.count > 50, "source not found under \(base)")
        var discoveries: [String] = []
        for d in files.sorted() {
            let text = try String(contentsOfFile: base + "/" + d, encoding: .utf8)
            for (nr, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                for (m, fallback) in Self.forbidden where code.contains(m) && !(Self.exceptions[d] ?? []).contains(m) {
                    discoveries.append("\(d):\(nr + 1): \(m) -> \(fallback)")
                }
            }
        }
        #expect(discoveries.isEmpty, "Not available on Linux (FoundationEssentials):\n\(discoveries.joined(separator: "\n"))")
    }

    /// The test itself finds the pattern (otherwise it checks nothing).
    @Test func detectsThePattern() {
        let line = #"guard let r = etag.range(of: ".m", options: .backwards) else { return }"#
        #expect(Self.forbidden.contains { line.contains($0.pattern) })
    }
}
