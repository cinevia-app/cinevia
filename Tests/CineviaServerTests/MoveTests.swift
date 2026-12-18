import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Moving disc images (brief 15 step 1): moved, renamed or placed in another source,
/// ingest recognizes the file by size and header checksum; title, progress, watchlist and sidecar
/// follow along. Hardlinks stay one title.
@Suite("Moving disc images", .serialized, .timeLimit(.minutes(3)))
struct MoveTests {
    static func title(_ k: Catalog) throws -> [TitleSummary] { try OrphanedTests.title(k) }

    /// Content larger than 2 MiB (header and end read separately), with a marker byte at the front.
    static func large(_ marker: UInt8, middle: UInt8 = 0) -> [UInt8] {
        var b = [UInt8](repeating: 7, count: 3 * Catalog.headerBytes)
        b[0] = marker
        b[b.count / 2] = middle
        return b
    }

    static func line(_ k: Catalog, _ id: Int64) throws -> (source: String, path: String, header: String?) {
        try k.db.withLock {
            let s = try k.db.instruction("SELECT source, path, header FROM file WHERE id = ?")
            s.bindTo(1, id)
            guard try s.line() else { throw CatalogError.sqlite("file \(id) missing") }
            return (s.text(0), s.text(1), s.textOrNil(2))
        }
    }

    static func placeFrom(_ k: Catalog, title: Int64) throws -> Int64 {
        try #require(Int64(try k.db.texts("SELECT place FROM variant WHERE title = ? ORDER BY id", String(title)).first ?? ""))
    }

    @Test func headerChecksum() async throws {
        try await withTempDirectory { v in
            try writeFile(v + "/a", Self.large(1))
            try writeFile(v + "/b", Self.large(1, middle: 9))   // different middle: same checksum (only header and end)
            try writeFile(v + "/c", Self.large(2))
            try writeFile(v + "/klein", [1, 2, 3])
            let a = try #require(Catalog.headerChecksum(v + "/a"))
            #expect(a.count == 64)
            #expect(Catalog.headerChecksum(v + "/b") == a)
            #expect(Catalog.headerChecksum(v + "/c") != a)
            // small file: size and content once
            var h = SHA256(); h.update(Array("3\n".utf8)); h.update([1, 2, 3])
            #expect(Catalog.headerChecksum(v + "/klein") == hex(h.finalize()).lowercased())
            #expect(Catalog.headerChecksum(v + "/missing") == nil)
        }
    }

    /// Moved within the source (sidecar stays behind), then renamed, then copied into a second source
    /// and deleted at the old place (new inode as on another disk).
    @Test func moveRenameOtherSource() async throws {
        try await withTempDirectory { v in
            let q = v + "/library", z = v + "/archiv"
            try writeFile(q + "/Alpha (2001).iso", Self.large(1))
            try writeFile(q + "/Beta (2002).iso", Self.large(2))
            try FileManager.default.createDirectory(atPath: z, withIntermediateDirectories: true)
            let k = try Catalog(path: v + "/catalog.sqlite")
            k.audit = Audit()
            let sources = Catalog.sources(off: [q, z])
            try await k.ingest(sources)
            let alpha = try ExportTests.number(k, "alpha")
            let place = try Self.placeFrom(k, title: alpha)
            #expect(try Self.line(k, place).header == Catalog.headerChecksum(q + "/Alpha (2001).iso"))
            #expect(k.sidecarsWrite(title: alpha) == 1)
            try k.db.run("""
                INSERT INTO progress (title, profile, variant, position, duration, watched, changed) VALUES (\(alpha), 1, NULL, 600, 5400, 0, 1);
                INSERT INTO list_item (list, account, title, added) VALUES ('watchlist', 'tok-1', \(alpha), 1)
                """)
            k.forget()

            // 1. Moved into a subfolder, the sidecar stays behind
            try FileManager.default.createDirectory(atPath: q + "/Filme", withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: q + "/Alpha (2001).iso", toPath: q + "/Filme/Alpha (2001).iso")
            var e = try await k.ingest(sources)
            #expect(e.moved == 1 && e.new == 0 && e.missing == 0 && e.titleNew == 0 && e.titleRemoved == 0, "\(e)")
            #expect(try Self.line(k, place).path == "Filme/Alpha (2001).iso")
            #expect(!FileManager.default.fileExists(atPath: q + "/Alpha (2001).iso" + WireProtocol.sidecarSuffix))
            let sc = try #require(try SidecarPerFile.readFile(for: q + "/Filme/Alpha (2001).iso"))
            #expect(sc.title.first?.titleId == Catalog.titleId(alpha) && sc.file.paths.contains("Filme/Alpha (2001).iso"), "\(sc.file.paths)")
            var t = try Self.title(k)
            #expect(t.count == 2)
            let a = try #require(t.first { $0.id == Catalog.titleId(alpha) })
            #expect(a.available && a.availableReason == nil)
            #expect(try k.orphanedInfo(try #require(k.source("qu-library"))).isEmpty)
            #expect(k.audit?.items(limit: 5).first.map { ($0.kind, $0.target ?? "") } ?? ("", "") == ("file_moved", Catalog.titleId(alpha)))
            #expect(k.audit?.items(limit: 5).first?.text.contains("library/Alpha (2001).iso -> library/Filme/Alpha (2001).iso") == true)

            // 2. Renamed (sidecar moves along)
            try FileManager.default.moveItem(atPath: q + "/Filme/Alpha (2001).iso", toPath: q + "/Filme/Alpha.iso")
            try FileManager.default.moveItem(atPath: q + "/Filme/Alpha (2001).iso" + WireProtocol.sidecarSuffix,
                                             toPath: q + "/Filme/Alpha.iso" + WireProtocol.sidecarSuffix)
            e = try await k.ingest(sources)
            #expect(e.moved == 1 && e.new == 0 && e.titleNew == 0, "\(e)")
            #expect(try Self.line(k, place).path == "Filme/Alpha.iso")

            // 3. Copied into the second source, deleted at the old place (sidecar stays there)
            try FileManager.default.copyItem(atPath: q + "/Filme/Alpha.iso", toPath: z + "/Alpha.iso")
            try FileManager.default.removeItem(atPath: q + "/Filme/Alpha.iso")
            e = try await k.ingest(sources)
            #expect(e.moved == 1 && e.new == 0 && e.titleNew == 0 && e.missing == 0, "\(e)")
            let new = try Self.line(k, place)
            #expect(new.source == z && new.path == "Alpha.iso")
            #expect(FileManager.default.fileExists(atPath: z + "/Alpha.iso" + WireProtocol.sidecarSuffix))
            #expect(!FileManager.default.fileExists(atPath: q + "/Filme/Alpha.iso" + WireProtocol.sidecarSuffix))
            t = try Self.title(k)
            #expect(t.count == 2 && t.allSatisfy(\.available), "\(t.map(\.title))")
            #expect(try k.db.texts("SELECT COUNT(*) FROM progress WHERE title = ?", String(alpha)).first == "1")
            #expect(try k.db.texts("SELECT COUNT(*) FROM list_item WHERE title = ?", String(alpha)).first == "1")
            // another ingest changes nothing
            e = try await k.ingest(sources)
            #expect(e.moved == 0 && e.new == 0 && e.removed == 0, "\(e)")
        }
    }

    /// Renaming re-reads the name pattern (server session 57; on the Pi "Sol Levante (2020) SDR" stayed without a year
    /// after renaming): an untouched title gets the suggestion from the new name, notes stay; a
    /// confirmed one stays as it is; moving with the same name changes nothing.
    @Test func renameSuggestsNewBefore() async throws {
        try await withTempDirectory { v in
            let q = v + "/q"
            try writeFile(q + "/Sol Levante SDR.mkv", Self.large(6))
            try writeFile(q + "/Fest (1999).mkv", Self.large(7))
            try writeFile(q + "/Hand SDR.mkv", Self.large(8))
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            let sol = try ExportTests.number(k, "sol levante"), fixed = try ExportTests.number(k, "fest"), hand = try ExportTests.number(k, "hand")
            func applyChange(_ n: Int64, _ f: (inout Identity) -> Void) throws {
                var i = try #require(try k.identity(n)).0
                f(&i)
                try k.db.withLock {
                    let s = try k.db.instruction("UPDATE title SET identity = ? WHERE id = ?")
                    s.bindTo(1, try Catalog.json(i)); s.bindTo(2, n)
                    try s.done()
                }
                k.forget()
            }
            let note = Evidence(field: .note, source: .user, value: .text("from the festival"), matches: nil)
            try applyChange(sol) { $0.evidence.append(note) }
            try applyChange(hand) { $0.status = .confirmed; $0.origin = .user }
            #expect(try #require(try k.identity(sol)).0.title == "Sol Levante SDR")
            func version(_ n: Int64) throws -> String? { try k.db.texts("SELECT version FROM title WHERE id = ?", String(n)).first }
            let fixedBefore = try version(fixed)

            let fm = FileManager.default
            try fm.moveItem(atPath: q + "/Sol Levante SDR.mkv", toPath: q + "/Sol Levante (2020) - SDR.mkv")
            try fm.moveItem(atPath: q + "/Hand SDR.mkv", toPath: q + "/Hand (2001) SDR.mkv")
            try fm.createDirectory(atPath: q + "/Filme", withIntermediateDirectories: true)
            try fm.moveItem(atPath: q + "/Fest (1999).mkv", toPath: q + "/Filme/Fest (1999).mkv")
            let e = try await k.ingest(sources)
            #expect(e.moved == 3 && e.new == 0 && e.titleNew == 0 && e.titleRemoved == 0, "\(e)")
            let s = try #require(try k.identity(sol)).0
            #expect(s.title == "Sol Levante" && s.year == 2020 && s.origin == .filename, "\(s)")
            #expect(s.evidence.contains(note) && s.evidence.contains { $0.field == .title && $0.value == .text("Sol Levante") })
            #expect(!s.evidence.contains { $0.value == .text("Sol Levante SDR") })
            let h = try #require(try k.identity(hand)).0
            #expect(h.title == "Hand SDR" && h.status == .confirmed && h.year == nil, "\(h)")
            #expect(try version(fixed) == fixedBefore)
            #expect(try Self.title(k).count == 3)
            // another ingest changes nothing
            let version2 = try version(sol)
            #expect(try await k.ingest(sources).moved == 0)
            #expect(try version(sol) == version2)
        }
    }

    /// Same size, different content: no move (new title, the old one stays `disc_image_missing`).
    /// Old rows without a header checksum (before server session 21) move by size and file name.
    @Test func otherContentAndOldLines() async throws {
        try await withTempDirectory { v in
            let q = v + "/q"
            try writeFile(q + "/Gamma (2003).iso", Self.large(3))
            try writeFile(q + "/Delta (2004).iso", Self.large(4))
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            let gamma = try ExportTests.number(k, "gamma"), delta = try ExportTests.number(k, "delta")
            #expect(k.sidecarsWrite(title: gamma) == 1 && k.sidecarsWrite(title: delta) == 1)
            // Gamma gone, a different file of the same size and name elsewhere
            try FileManager.default.removeItem(atPath: q + "/Gamma (2003).iso")
            try writeFile(q + "/neu/Gamma (2003).iso", Self.large(30))
            var e = try await k.ingest(sources)
            #expect(e.moved == 0 && e.new == 1 && e.missing == 1, "\(e)")
            // the old place stays recorded (the new title with the same name merges into the old one, same movies)
            #expect(try k.db.texts("SELECT COUNT(*) FROM file WHERE path = ? AND missing IS NOT NULL", "Gamma (2003).iso").first == "1")
            _ = gamma

            // Delta from before the header checksum: size and name are enough
            try k.db.run("UPDATE file SET header = NULL WHERE path = 'Delta (2004).iso'")
            try FileManager.default.createDirectory(atPath: q + "/alt", withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: q + "/Delta (2004).iso", toPath: q + "/alt/Delta (2004).iso")
            e = try await k.ingest(sources)
            #expect(e.moved == 1 && e.new == 0, "\(e)")
            #expect(try Self.line(k, try Self.placeFrom(k, title: delta)).path == "alt/Delta (2004).iso")
            // without a header checksum and with a different name: no move
            try k.db.run("UPDATE file SET header = NULL WHERE path = 'alt/Delta (2004).iso'")
            try FileManager.default.moveItem(atPath: q + "/alt/Delta (2004).iso", toPath: q + "/alt/Anders.iso")
            e = try await k.ingest(sources)
            #expect(e.moved == 0 && e.new == 1, "\(e)")
        }
    }

    /// Hardlinks stay one title: a new link is not a move; if the main file moves, the
    /// link remains its storage location. If the link is copied to another disk, its sidecar moves along and the
    /// copy is attached to the same title.
    @Test func hardlinks() async throws {
        try await withTempDirectory { v in
            let q = v + "/library", z = v + "/archiv", w = v + "/lakeside"
            try writeFile(q + "/Epsilon (2005).iso", Self.large(5))
            try FileManager.default.createDirectory(atPath: z, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: w, withIntermediateDirectories: true)
            try FileManager.default.linkItem(atPath: q + "/Epsilon (2005).iso", toPath: z + "/Epsilon (2005).iso")
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q, z, w])
            var e = try await k.ingest(sources)
            #expect(e.moved == 0 && e.double == 1, "\(e)")
            let eps = try ExportTests.number(k, "epsilon")
            #expect(k.sidecarsWrite(title: eps) == 2)
            #expect(try Self.title(k).count == 1)

            // Main file renamed in the library: the link in the archive stays its double
            try FileManager.default.moveItem(atPath: q + "/Epsilon (2005).iso", toPath: q + "/Epsilon.iso")
            e = try await k.ingest(sources)
            #expect(e.moved == 1 && e.titleNew == 0, "\(e)")
            #expect(try Self.title(k).count == 1)
            #expect(try k.db.texts("SELECT COUNT(*) FROM file WHERE double_from IS NOT NULL AND source = ?", z).first == "1")

            // The link in the archive is copied to another disk and deleted, the sidecar stays behind
            try FileManager.default.copyItem(atPath: z + "/Epsilon (2005).iso", toPath: w + "/Epsilon (2005).iso")
            try FileManager.default.removeItem(atPath: z + "/Epsilon (2005).iso")
            e = try await k.ingest(sources)
            #expect(e.titleNew == 0, "\(e)")
            #expect(!FileManager.default.fileExists(atPath: z + "/Epsilon (2005).iso" + WireProtocol.sidecarSuffix))
            let t = try Self.title(k)
            #expect(t.count == 1 && t.first?.id == Catalog.titleId(eps), "\(t.map(\.title))")
            #expect(try k.db.texts("SELECT COUNT(DISTINCT place) FROM variant WHERE title = ?", String(eps)).first == "2")
        }
    }
}
