import Foundation
import Testing
@testable import cinevia_server

/// Rename Filmhort -> Cinevia (server session 77): the old state moves into the new folder on first start.  // language-check: german-data (old product name)
@Suite("Move from the old data folder")
struct DataFolderMoveTests {
    let fm = FileManager.default

    func folder() throws -> String {
        let o = NSTemporaryDirectory() + "move-\(UUID().uuidString)"
        try fm.createDirectory(atPath: o, withIntermediateDirectories: true)
        return o
    }

    func writeFile(_ path: String, _ text: String = "x") throws {
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    @Test func alterStatusMovesAt() throws {
        let base = try folder(); defer { try? fm.removeItem(atPath: base) }
        let old = base + "/filmhort", new = base + "/cinevia"  // language-check: german-data (old product name and old data file names)
        try writeFile(old + "/katalog.sqlite", "katalog")
        try writeFile(old + "/zugang.sqlite", "zugang")
        try writeFile(old + "/tls/schluessel.pem", "secret")  // language-check: german-data (old product name and old data file names)
        try writeFile(old + "/einstellungen.json", "{}")  // language-check: german-data (old product name and old data file names)
        let e = Move.adopt(from: old, after: new)
        #expect(e == .adopted(from: old, items: ["einstellungen.json", "katalog.sqlite", "tls", "zugang.sqlite"]))  // language-check: german-data (old product name and old data file names)
        #expect(try String(contentsOfFile: new + "/katalog.sqlite", encoding: .utf8) == "katalog")
        #expect(try String(contentsOfFile: new + "/tls/schluessel.pem", encoding: .utf8) == "secret")  // language-check: german-data (old product name and old data file names)
        #expect(!fm.fileExists(atPath: old + "/katalog.sqlite"))
        #expect(try String(contentsOfFile: old + "/" + Move.hintFile, encoding: .utf8).contains(new))
        // Second start: nothing left to do
        #expect(Move.adopt(from: old, after: new) == .nothing)
    }

    @Test func newStatusRemains() throws {
        let base = try folder(); defer { try? fm.removeItem(atPath: base) }
        let old = base + "/filmhort", new = base + "/cinevia"  // language-check: german-data (old product name and old data file names)
        try writeFile(old + "/katalog.sqlite", "old")
        try writeFile(new + "/zugang.sqlite", "new")
        #expect(Move.adopt(from: old, after: new) == .nothing)
        #expect(try String(contentsOfFile: old + "/katalog.sqlite", encoding: .utf8) == "old")
        #expect(!fm.fileExists(atPath: new + "/katalog.sqlite"))
    }

    @Test func withoutOldStatusNothing() throws {
        let base = try folder(); defer { try? fm.removeItem(atPath: base) }
        #expect(Move.adopt(from: base + "/missing", after: base + "/cinevia") == .nothing)
        try writeFile(base + "/filmhort/web/index.html")   // only web/, no state  // language-check: german-data (old product name and old data file names)
        #expect(Move.adopt(from: base + "/filmhort", after: base + "/cinevia") == .nothing)  // language-check: german-data (old product name and old data file names)
        #expect(!fm.fileExists(atPath: base + "/cinevia"))
    }

    /// What already lies in the new folder (web/ from the package) stays; the rest moves.
    @Test func existingItemsRemain() throws {
        let base = try folder(); defer { try? fm.removeItem(atPath: base) }
        let old = base + "/filmhort", new = base + "/cinevia"  // language-check: german-data (old product name and old data file names)
        try writeFile(old + "/katalog.sqlite")
        try writeFile(old + "/web/index.html", "old")
        try writeFile(new + "/web/index.html", "new")
        #expect(Move.adopt(from: old, after: new) == .adopted(from: old, items: ["katalog.sqlite"]))
        #expect(try String(contentsOfFile: new + "/web/index.html", encoding: .utf8) == "new")
        #expect(fm.fileExists(atPath: old + "/web/index.html"))
    }

    /// An old server is still running (holds the lock): move nothing.
    @Test func runningAlterServer() throws {
        let base = try folder(); defer { try? fm.removeItem(atPath: base) }
        let old = base + "/filmhort", new = base + "/cinevia"  // language-check: german-data (old product name and old data file names)
        try writeFile(old + "/katalog.sqlite")
        let fd = try #require(Backup.lock(old)); defer { close(fd) }
        guard case let .notPossible(from, reason) = Move.adopt(from: old, after: new) else { Issue.record("expected notPossible"); return }
        #expect(from == old && reason.contains("still running"))
        #expect(fm.fileExists(atPath: old + "/katalog.sqlite"))
    }

    @Test func onlyDefaultFolderMoveAt() {
        #expect(Move.alterFolder(forValue: Configuration.systemDirectory) == "/var/lib/filmhort")  // language-check: german-data (old product name and old data file names)
        #expect(Configuration.systemDirectory == "/var/lib/cinevia")
        #expect(Move.alterFolder(forValue: Configuration.homeDirectory)?.hasSuffix("/.filmhort") == true)  // language-check: german-data (old product name and old data file names)
        #expect(Move.alterFolder(forValue: "/tmp/own-data") == nil)
        #expect(Configuration.withOldPlace("/tmp/x/configuration.json") == "/tmp/x/configuration.json")
    }
}
