import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Moving a source to another disk (brief 56 item 3): the files disappear and show up again elsewhere,
/// often not in the same ingest. ID, progress and watchlist stay, nothing is deleted
/// (Catalog+Store, Catalog+Move). The route with a link at the old place is in LinkFolderTests.
@Suite("Moving a source to another disk", .serialized, .timeLimit(.minutes(3)))
struct DiskMoveTests {
    static func attached(_ k: Catalog, _ title: Int64) throws -> (progress: [String], watchlist: [String]) {
        (try k.db.texts("SELECT profile || ':' || position || ':' || coalesce(variant, 'null') FROM progress WHERE title = ?", String(title)),
         try k.db.texts("SELECT list || ':' || account FROM list_item WHERE title = ?", String(title)))
    }

    static func remember(_ k: Catalog, _ title: Int64) throws {
        let f = try ExportTests.variant(k, title)
        try k.db.run("""
            INSERT INTO progress (title, profile, variant, position, duration, watched, changed) VALUES (\(title), 1, \(f), 600, 5400, 0, 1);
            INSERT INTO list_item (list, account, title, added) VALUES ('watchlist', 'tok-1', \(title), 1)
            """)
        k.forget()
    }

    /// The case from the Pi with a gap: the folder moves to a disk that is not a source yet. The ingest sees the
    /// files and their sidecars disappear, the titles leave the catalog. Days later the disk is added as a source:
    /// the same IDs, progress and watchlist as before.
    @Test func firstGoneThenElsewhereAgainPresent() async throws {
        try await withTempDirectory { v in
            let archive = v + "/raid/archive", raid2 = v + "/raid2/archive"
            try writeFile(archive + "/alpha/Alpha (2001).iso", MoveTests.large(1))
            try writeFile(archive + "/Beta (2002).mkv", [2, 2])
            try LinkFolderTests.folder(raid2)
            let k = try Catalog(path: v + "/catalog.sqlite")
            try await k.ingest(Catalog.sources(off: [archive]))
            let alpha = try ExportTests.number(k, "alpha"), beta = try ExportTests.number(k, "beta")
            #expect(k.sidecarsWrite(title: alpha) == 1)
            try Self.remember(k, alpha)

            try FileManager.default.moveItem(atPath: archive + "/alpha", toPath: raid2 + "/alpha")
            var e = try await k.ingest(Catalog.sources(off: [archive]))
            #expect(e.removed == 1 && e.titleRemoved == 1 && e.missing == 0, "\(e)")
            #expect(try OrphanedTests.title(k).map(\.id) == [Catalog.titleId(beta)])
            #expect(try k.storeCount() == 1)
            #expect(try Self.attached(k, alpha) == ([], []))

            // Meanwhile another title is added: the ID of the removed one is not reassigned
            try writeFile(archive + "/Gamma (2003).mkv", [3])
            try await k.ingest(Catalog.sources(off: [archive]))
            #expect(try ExportTests.number(k, "gamma") > alpha)

            e = try await k.ingest(Catalog.sources(off: [archive, raid2]))
            #expect(e.new == 1 && e.titleNew == 1 && e.titleRemoved == 0, "\(e)")
            #expect(try ExportTests.number(k, "alpha") == alpha)
            let h = try Self.attached(k, alpha)
            #expect(h.progress == ["1:600.0:null"] && h.watchlist == ["watchlist:tok-1"], "\(h)")
            #expect(try k.storeCount() == 0)
            let t = try #require(try OrphanedTests.title(k).first { $0.id == Catalog.titleId(alpha) })
            #expect(t.available && t.title == "Alpha" && t.year == 2001)
            // and another run creates nothing twice
            e = try await k.ingest(Catalog.sources(off: [archive, raid2]))
            #expect(e.titleNew == 0 && e.new == 0, "\(e)")
            #expect(try OrphanedTests.title(k).count == 3)
        }
    }

    /// The source is replaced by the new disk in the configuration, the old folder is gone (disk unplugged).
    /// Even without sidecars the server recognizes the move by size and header checksum: the row moves, nothing is dropped.
    @Test func sourceReplacedWithoutSidecars() async throws {
        try await withTempDirectory { v in
            let old = v + "/disk-old/movies", new = v + "/disk-new/movies"
            try writeFile(old + "/Alpha (2001).iso", MoveTests.large(1))
            try writeFile(old + "/Beta (2002).iso", MoveTests.large(2))
            let k = try Catalog(path: v + "/catalog.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [old]))
            let alpha = try ExportTests.number(k, "alpha"), beta = try ExportTests.number(k, "beta")
            let place = try MoveTests.placeFrom(k, title: alpha)
            try Self.remember(k, alpha)
            let variant = try ExportTests.variant(k, alpha)

            try LinkFolderTests.folder(v + "/disk-new")
            try FileManager.default.copyItem(atPath: old, toPath: new)
            try FileManager.default.removeItem(atPath: v + "/disk-old")
            let e = try await k.ingest(Catalog.sources(off: [new]))
            #expect(e.moved == 2 && e.new == 0 && e.removed == 0 && e.titleNew == 0 && e.titleRemoved == 0, "\(e)")
            #expect(try MoveTests.line(k, place).source == new)
            #expect(try ExportTests.number(k, "alpha") == alpha && ExportTests.number(k, "beta") == beta)
            // The variant is the same, the progress stays attached to it
            let h = try Self.attached(k, alpha)
            #expect(h.progress == ["1:600.0:\(variant)"] && h.watchlist == ["watchlist:tok-1"], "\(h)")
            #expect(try k.storeCount() == 0)
            #expect(try OrphanedTests.title(k).allSatisfy(\.available))
        }
    }

    /// The store gives an ID back only if ID and name match: the sidecar of another server (or a rewritten one)
    /// gets a new ID and no foreign progress. Old entries go after
    /// `storeDays`.
    @Test func storeOnlyOnSameIdAndSameNames() async throws {
        try await withTempDirectory { v in
            let q = v + "/source", method = v + "/method"
            try writeFile(q + "/Alpha (2001).iso", MoveTests.large(1))
            try writeFile(q + "/Beta (2002).iso", MoveTests.large(2))
            try writeFile(q + "/Stays (2003).mkv", [3])   // a source without any file counts as not mounted
            try LinkFolderTests.folder(method)
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            let alpha = try ExportTests.number(k, "alpha"), beta = try ExportTests.number(k, "beta")
            #expect(k.sidecarsWrite(title: alpha) == 1 && k.sidecarsWrite(title: beta) == 1)
            try Self.remember(k, alpha)
            for n in ["Alpha (2001).iso", "Beta (2002).iso"] {
                try FileManager.default.moveItem(atPath: q + "/" + n, toPath: method + "/" + n)
                try FileManager.default.moveItem(atPath: q + "/" + n + WireProtocol.sidecarSuffix, toPath: method + "/" + n + WireProtocol.sidecarSuffix)
            }
            #expect(try await k.ingest(sources).titleRemoved == 2)
            #expect(try k.storeCount() == 2)

            // Alpha comes back with a sidecar that carries a different name under the same ID
            var sc = try #require(try SidecarPerFile.readFile(for: method + "/Alpha (2001).iso"))
            sc.title[0].identity.title = "A Completely Different Film"
            try FileManager.default.moveItem(atPath: method + "/Alpha (2001).iso", toPath: q + "/Alpha (2001).iso")
            try sc.writeFile(for: q + "/Alpha (2001).iso")
            #expect(try await k.ingest(sources).titleNew == 1)
            let foreign = try ExportTests.number(k, "completely different")
            #expect(foreign != alpha && foreign > beta)
            #expect(try Self.attached(k, foreign) == ([], []))
            #expect(try k.storeCount() == 2)

            // After a year the entry goes: Beta then comes back with a new ID
            try k.db.run("UPDATE title_store SET removed = removed - \((Catalog.storeDays + 1) * 86400) WHERE title = \(beta)")
            try FileManager.default.removeItem(atPath: q + "/Alpha (2001).iso")
            try FileManager.default.removeItem(atPath: q + "/Alpha (2001).iso" + WireProtocol.sidecarSuffix)
            #expect(try await k.ingest(sources).titleRemoved == 1)   // stores "A Completely Different Film" and clears Beta

            #expect(try k.db.texts("SELECT title FROM title_store WHERE title > ? ORDER BY title", "0").map { Int64($0) } == [alpha, foreign])
            #expect(try k.db.texts("SELECT count(*) FROM progress_store WHERE title = ?", String(alpha)).first == "1")
            try FileManager.default.moveItem(atPath: method + "/Beta (2002).iso", toPath: q + "/Beta (2002).iso")
            try FileManager.default.moveItem(atPath: method + "/Beta (2002).iso" + WireProtocol.sidecarSuffix, toPath: q + "/Beta (2002).iso" + WireProtocol.sidecarSuffix)
            #expect(try await k.ingest(sources).titleNew == 1)
            #expect(try ExportTests.number(k, "beta") > foreign)
        }
    }
}
