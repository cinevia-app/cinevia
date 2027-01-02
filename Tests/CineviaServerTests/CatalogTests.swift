import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Creates a fresh directory and deletes it again at the end.
func withTempDirectory<T>(_ work: (String) async throws -> T) async throws -> T {
    let p = FileManager.default.temporaryDirectory.appendingPathComponent("server-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: p) }
    return try await work(p)
}

func writeFile(_ path: String, _ content: [UInt8]) throws {
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(content).write(to: URL(fileURLWithPath: path))
}

@Suite("Catalog and configuration", .timeLimit(.minutes(3)))
struct CatalogTests {
    /// After a rollback an older server opens the database of a newer one: it leaves the number, so that the newer one
    /// does not convert the data a second time.
    @Test func newerSchemaIsNotLowered() async throws {
        try await withTempDirectory { v in
            let path = v + "/catalog.sqlite"
            func schema(_ k: Catalog) throws -> String? { try k.db.texts("SELECT value FROM meta WHERE key = ?", "schema").first }
            do {
                let k = try Catalog(path: path)
                #expect(try schema(k) == "\(Catalog.schemaVersion)" && k.newerSchema == nil)
                try k.db.run("UPDATE meta SET value = '99' WHERE key = 'schema'")
            }
            let k = try Catalog(path: path)
            #expect(try schema(k) == "99")
            #expect(k.newerSchema == 99, "reported in the log at the start")
            // A backup of it names the real number: `restore` of an older server then refuses instead of guessing
            let (_, snapshot) = try Backup.save(data: v, after: v + "/backups", catalog: k)
            #expect(snapshot.schema == 99)
            // An older number is still raised
            try k.db.run("UPDATE meta SET value = '2' WHERE key = 'schema'")
            #expect(try schema(try Catalog(path: path)) == "\(Catalog.schemaVersion)")
        }
    }

    @Test func languageCodesExistingDataRewrite() async throws {
        try await withTempDirectory { v in
            let q = v + "/Movies"
            try writeFile(q + "/a.mkv", [1, 2, 3])
            do {
                let k = try Catalog(path: v + "/k.sqlite")
                try await k.ingest(Catalog.sources(off: [q]))
                // Recreate the state before the migration: mixed codes, marker gone
                let t = Tech(container: .mkv, audio: [AudioTrack(track: 1, codec: .ac3, language: "deu"), AudioTrack(track: 2, codec: .aac, language: "en")],
                                subtitles: [SubtitleTrack(track: 3, format: .srt, language: "fra"), SubtitleTrack(track: 4, format: .srt)])
                try k.db.withLock {
                    let u = try k.db.instruction("UPDATE variant SET tech = ?")
                    u.bindTo(1, try Catalog.json(t))
                    try u.done()
                    try k.db.run("DELETE FROM meta WHERE key = 'language_codes'")
                }
            }
            let k = try Catalog(path: v + "/k.sqlite")
            let n = try #require(try k.variantIds()["a.mkv"].flatMap { AccessGrant.number($0, prefix: "dat-") })
            let d = try #require(try k.file(n, reachable: [:]))
            #expect(d.tech.audio.map(\.language) == ["ger", "eng"])
            #expect(d.tech.subtitles.map(\.language) == ["fre", nil])
            #expect(try k.db.meta("language_codes") == Catalog.languageCodeStatus)
        }
    }

    @Test func ingestWithStableIds() async throws {
        try await withTempDirectory { v in
            let q = v + "/Movies"
            try writeFile(q + "/A/a.mkv", [1, 2, 3])
            try writeFile(q + "/b.iso", [4])
            try writeFile(q + "/.hidden", [5])
            try writeFile(q + "/A/a.mkv.cinevia.json", [0x7b, 0x7d])
            try writeFile(q + "/b.iso.part", [7])
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [q])
            #expect(sources == [.init(name: "Movies", path: q)])
            #expect(try await k.ingest(sources) == .init(new: 2, changed: 0, removed: 0, total: 2, titleNew: 2, techRead: 2))
            let before = try k.places()
            #expect(before.map(\.path) == ["A/a.mkv", "b.iso"])
            #expect(before[0].source == "Movies")
            #expect(before[0].fullPath == q + "/A/a.mkv")

            try FileManager.default.removeItem(atPath: q + "/b.iso")
            try writeFile(q + "/A/a.mkv", [1, 2, 3, 4])
            try writeFile(q + "/c.mp4", [6])
            #expect(try await k.ingest(sources) == .init(new: 1, changed: 1, removed: 1, total: 2, titleNew: 1, titleRemoved: 1, techRead: 2))
            let after = try k.places()
            #expect(after.first { $0.path == "A/a.mkv" }?.id == before[0].id)
            #expect(try k.place(id: before[0].id)?.size == 4)
            #expect(try k.place(id: 9999) == nil)

            // Reopened: IDs stay.
            let k2 = try Catalog(path: v + "/k.sqlite")
            #expect(try await k2.ingest(sources).new == 0)
            #expect(try k2.places().map(\.id) == after.map(\.id))
            // Source folder gone (mount missing): files and titles stay.
            try FileManager.default.moveItem(atPath: q, toPath: q + "-gone")
            let method = try await k2.ingest(sources)
            #expect(method.removed == 0 && method.titleRemoved == 0 && k2.count == 2)
            try FileManager.default.moveItem(atPath: q + "-gone", toPath: q)
            // Source removed from the configuration: everything gone.
            let without = try await k2.ingest([])
            #expect(without.removed == 2 && without.titleRemoved == 2)
        }
    }

    /// A disk that is not mounted leaves its empty mount point behind (`nofail`): a source that had files and is suddenly
    /// completely empty counts as unreachable. Without sidecars, so nothing could be restored from the store.
    @Test func emptyMountPointKeepsEverything() async throws {
        try await withTempDirectory { v in
            let q = v + "/disk", away = v + "/disk-content"
            try writeFile(q + "/Alpha (2001)/Alpha (2001).mkv", [1, 2, 3])
            try writeFile(q + "/Beta (2002).mkv", [4, 5])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            let alpha = try ExportTests.number(k, "alpha"), beta = try ExportTests.number(k, "beta")
            try DiskMoveTests.remember(k, alpha)
            let before = try DiskMoveTests.attached(k, alpha), variants = try k.variantIds()

            // like an unmounted disk: the folder stays, its content is gone
            try FileManager.default.moveItem(atPath: q, toPath: away)
            try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
            for _ in 0..<2 {   // the second run takes the short cut (`ingestUnchanged`)
                let e = try await k.ingest(sources)
                #expect(e.removed == 0 && e.titleRemoved == 0, "\(e)")
                let t = try OrphanedTests.title(k)
                #expect(t.count == 2 && t.allSatisfy { !$0.available && $0.availableReason == "source_unreachable" }, "\(t)")
            }
            #expect(try k.sourcesInfo().first?.reachable == false)

            try FileManager.default.removeItem(atPath: q)
            try FileManager.default.moveItem(atPath: away, toPath: q)
            let e = try await k.ingest(sources)
            #expect(e.new == 0 && e.titleNew == 0 && e.removed == 0, "\(e)")
            #expect(try ExportTests.number(k, "alpha") == alpha && ExportTests.number(k, "beta") == beta)
            #expect(try DiskMoveTests.attached(k, alpha) == before && k.variantIds() == variants)
            #expect(try OrphanedTests.title(k).allSatisfy(\.available))
            #expect(try k.sourcesInfo().first?.reachable == true)
        }
    }

    /// Everything really deleted: the owner says so (`kept=1`), then the titles go. A cleanup without it leaves them.
    @Test func emptySourceIsGivenUpOnRequest() async throws {
        try await withTempDirectory { v in
            let q = v + "/disk", other = v + "/other"
            try writeFile(q + "/Alpha (2001).mkv", [1, 2, 3])
            try writeFile(q + "/Twice (2002).mkv", [4, 5, 6, 7])
            try writeFile(other + "/Stays (2003).mkv", [9])
            try FileManager.default.linkItem(atPath: q + "/Twice (2002).mkv", toPath: other + "/Twice (2002).mkv")
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            let sources = Catalog.sources(off: [q, other])
            try await k.ingest(sources)
            let twice = try ExportTests.number(k, "twice")
            try DiskMoveTests.remember(k, try ExportTests.number(k, "alpha"))
            for f in Posix.items(q) { try FileManager.default.removeItem(atPath: q + "/" + f) }
            #expect(try await k.ingest(sources).removed == 0)
            let source = try #require(sources.first)
            #expect(try k.sourcesInfo().first?.keptFolders == [KeptFiles(path: "", reason: .empty, files: 2)])
            // also after a restart
            #expect(try Catalog(path: v + "/k.sqlite").sourceAway(q))

            #expect(try k.cleanup(source, probe: false).titleRemoved.isEmpty)
            #expect(try k.cleanup(source, probe: true, kept: true).titleRemoved.count == 1)
            #expect(try OrphanedTests.title(k).count == 3)
            #expect(try k.cleanup(source, probe: false, kept: true).titleRemoved.count == 1)
            let t = try OrphanedTests.title(k)
            #expect(t.count == 2 && t.allSatisfy(\.available), "\(t)")   // "Twice" lives on at its second place
            #expect(try ExportTests.number(k, "twice") == twice)
            #expect(try k.sourcesInfo().first?.keptFolders == nil && k.sourcesInfo().first?.reachable == true)
            #expect(try await k.ingest(sources).removed == 0)
        }
    }

    /// A disk mounted inside a source is missing: its files stay although the rest of the source is there, and what was written
    /// into the bare mount point is not taken for its content. Ordinary subfolders and single files go as before.
    @Test func missingMountInsideSource() async throws {
        try await withTempDirectory { v in
            let q = v + "/media"
            try writeFile(q + "/disk/Alpha (2001).mkv", [1, 2, 3])
            try writeFile(q + "/folder/Beta (2002).mkv", [4, 5])
            try writeFile(q + "/Gamma (2003).mkv", [6])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            #expect(Posix.isMount("/dev") && !Posix.isMount(q + "/disk"))
            // as if an earlier scan had seen a file system there (mounting needs root)
            k.db.withLock { k.sourceState[q] = SourceState(mounts: ["disk"], kept: []) }
            try FileManager.default.moveItem(atPath: q + "/disk/Alpha (2001).mkv", toPath: v + "/Alpha")
            try writeFile(q + "/disk/Stray (2020).mkv", [7, 7])
            try FileManager.default.removeItem(atPath: q + "/folder/Beta (2002).mkv")
            for u in [nil, "disk"] {
                let e = try await k.ingest(sources, only: u == nil ? nil : sources[0], subfolder: u)
                #expect(e.removed == (u == nil ? 1 : 0) && e.new == 0, "\(e)")
                let t = try OrphanedTests.title(k)
                #expect(t.count == 2 && t.first { $0.title.contains("Alpha") }?.availableReason == "source_unreachable", "\(t)")
                #expect(try k.sourcesInfo().first?.keptFolders == [KeptFiles(path: "disk", reason: .notMounted, files: 1)])
            }
            try FileManager.default.moveItem(atPath: v + "/Alpha", toPath: q + "/disk/Alpha (2001).mkv")
            let e = try await k.ingest(sources)
            #expect(e.removed == 0 && e.new == 1, "\(e)")
            #expect(try OrphanedTests.title(k).allSatisfy(\.available) && k.sourcesInfo().first?.keptFolders == nil)
        }
    }

    /// ext4 reuses the inode number of a just-deleted file immediately (Linux finding, server session 79): a new
    /// file of the same size and time is not a duplicate if the media kind or header checksum differs. Reproduced without
    /// the file system: `node`, time and "not seen" set directly in the catalog.
    @Test func newInodeNumberIsNoDouble() async throws {
        try await withTempDirectory { v in
            let q = v + "/Movies"
            try writeFile(q + "/b.iso", [4])
            try writeFile(q + "/c.mp4", [6])
            try writeFile(q + "/e.iso", [9])
            try writeFile(q + "/d.iso", [4])
            let k = try Catalog(path: v + "/k.sqlite")
            _ = try await k.ingest(Catalog.sources(off: [q]))
            func number(_ sql: String) throws -> Int64 {
                let s = try k.db.instruction(sql)
                _ = try s.line()
                return s.number(0)
            }
            let b = try number("SELECT id FROM file WHERE path = 'b.iso'")
            let run = try number("SELECT watched FROM file WHERE path = 'c.mp4'")
            try k.db.run("UPDATE file SET changed = 100 WHERE path IN ('b.iso', 'c.mp4', 'e.iso', 'd.iso')")
            try k.db.run("UPDATE file SET watched = \(run - 1), header = '\(Catalog.headerChecksum(q + "/b.iso")!)' WHERE id = \(b)")
            func variantsOn(_ path: String) throws -> Int64 {
                try number("SELECT count(*) FROM variant f JOIN file d ON d.id = f.place WHERE d.path = '\(path)'")
            }
            #expect(try variantsOn("b.iso") == 1)
            // different media kind (video instead of disc image): no duplicate
            try k.db.run("UPDATE file SET node = '1:77' WHERE path IN ('b.iso', 'c.mp4')")
            try k.doubleMove(run: run, source: nil)
            #expect(try variantsOn("b.iso") == 1 && variantsOn("c.mp4") == 1)
            // same extension, different content (header checksum): no duplicate
            try k.db.run("UPDATE file SET node = '1:77' WHERE path = 'e.iso'")
            try k.doubleMove(run: run, source: nil)
            #expect(try variantsOn("b.iso") == 1 && variantsOn("e.iso") == 1)
            // same content, but appeared only after the last look at b.iso: no hard link (server session 80)
            try k.db.run("""
                UPDATE file SET node = NULL WHERE path = 'e.iso'; UPDATE file SET node = '1:77' WHERE path = 'd.iso';
                DELETE FROM variant WHERE place = (SELECT id FROM file WHERE path = 'd.iso')
                """)
            #expect(try number("SELECT first_time FROM file WHERE path = 'd.iso'") == run)
            try k.doubleMove(run: run, source: nil)
            #expect(try variantsOn("b.iso") == 1 && variantsOn("d.iso") == 0)
            // same content and already present when b.iso was last seen: duplicate, the variant moves (a new file
            // has no variant at that point yet)
            try k.db.run("UPDATE file SET first_time = \(run - 1) WHERE path = 'd.iso'")
            try k.doubleMove(run: run, source: nil)
            #expect(try variantsOn("b.iso") == 0 && variantsOn("d.iso") == 1)
        }
    }

    /// Linux finding, server session 80 (`oneSourceIngest` red 2 out of 3): `B/b.mkv` deleted, `A/new.mkv` gets
    /// the same inode number under ext4 and has the same size. When ingesting only A, new.mkv counted as a hard link of
    /// (the old row of) b.mkv, got a sidecar next to the missing b.mkv, and that row then stayed as `missing` instead of
    /// going away. Reproduced via `node` and `changed` of the old row, independent of the file system.
    @Test func newFileWithoutHeaderChecksumIsNoDouble() async throws {
        try await withTempDirectory { v in
            let a = v + "/A", b = v + "/B"
            try writeFile(a + "/a.mkv", [1])
            try writeFile(b + "/b.mkv", [2])
            try writeFile(b + "/c.mkv", [4, 4])   // stays: a source without any file counts as not mounted
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [a, b])
            #expect(try await k.ingest(sources).total == 3)
            try FileManager.default.removeItem(atPath: b + "/b.mkv")
            try writeFile(a + "/new.mkv", [3])
            // like ext4: the old row carries number and time of the new file
            let info = try #require(Posix.info(a + "/new.mkv"))
            try k.db.run("UPDATE file SET node = '\(info.node)', changed = \(info.changed) WHERE path = 'b.mkv'")
            let onlyA = try #require(sources.first { $0.path == a })
            async let x = k.ingest(sources, only: onlyA)
            async let y = k.ingest(sources, only: onlyA)
            let (ex, ey) = try await (x, y)
            #expect(ex.new + ey.new == 1 && ex.removed == 0 && ey.removed == 0)
            #expect(try k.places().map(\.path).sorted() == ["a.mkv", "b.mkv", "c.mkv", "new.mkv"])
            // no duplicate: no sidecar next to the missing b.mkv
            #expect(try FileManager.default.contentsOfDirectory(atPath: b).filter { $0.hasPrefix("b.mkv") }.isEmpty)
            let e = try await k.ingest(sources)
            #expect(e.removed == 1, "\(e)")
            #expect(try k.places().map(\.path).sorted() == ["a.mkv", "c.mkv", "new.mkv"])
        }
    }

    /// File with an unreadable header (soak, server session 37): one attempt per state and start, not on every
    /// ingest; previously an observer run re-read all broken files for a single new file.
    @Test func brokenFileOnlyOncePerStatus() async throws {
        try await withTempDirectory { v in
            let q = v + "/Movies"
            try writeFile(q + "/broken.mkv", [1, 2, 3])
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [q])
            #expect(try await k.ingest(sources).techRead == 1)
            // Nothing changed, only another file is new: the broken one is left alone.
            try writeFile(q + "/new.mkv", [4, 5])
            #expect(try await k.ingest(sources).techRead == 1)
            #expect(try await k.ingest(sources).techRead == 0)
            // The file changes (copy finished, repaired): new attempt.
            try writeFile(q + "/broken.mkv", [1, 2, 3, 4])
            #expect(try await k.ingest(sources).techRead == 1)
            // After a restart (new catalog on the same database) all of them once more.
            let k2 = try Catalog(path: v + "/k.sqlite")
            #expect(try await k2.ingest(sources).techRead == 2)
            #expect(try await k2.ingest(sources).techRead == 0)
        }
    }

    /// `scan_source` reads one source; the others stay, even if something is missing there. Two
    /// concurrent runs go one after the other.
    @Test func oneSourceIngest() async throws {
        try await withTempDirectory { v in
            let a = v + "/A", b = v + "/B"
            try writeFile(a + "/a.mkv", [1])
            try writeFile(b + "/b.mkv", [2])
            try writeFile(b + "/c.mkv", [4, 4])   // stays: a source without any file counts as not mounted
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [a, b])
            #expect(try await k.ingest(sources).total == 3)
            try FileManager.default.removeItem(atPath: b + "/b.mkv")
            try writeFile(a + "/new.mkv", [3])
            let onlyA = try #require(sources.first { $0.path == a })
            async let x = k.ingest(sources, only: onlyA)
            async let y = k.ingest(sources, only: onlyA)
            let (ex, ey) = try await (x, y)
            #expect(ex.new + ey.new == 1 && ex.removed == 0 && ey.removed == 0)
            #expect(try k.places().map(\.path).sorted() == ["a.mkv", "b.mkv", "c.mkv", "new.mkv"] && k.sources == sources)
            #expect(try await k.ingest(sources).removed == 1)
        }
    }

    @Test func sameNameSources() {
        let q = Catalog.sources(off: ["/a/Movies", "/b/Movies", "/c/Series"])
        #expect(q.map(\.name) == ["Movies", "Movies-2", "Series"])
    }

    @Test func configurationFile() async throws {
        try await withTempDirectory { v in
            let p = v + "/configuration.json"
            #expect(try Configuration.readFile(p) == nil)
            try writeFile(p, Array(#"{"port": 9000, "sources": ["/x"], "readAheadMiB": 16}"#.utf8))
            let k = try #require(try Configuration.readFile(p))
            #expect(k.port == 9000 && k.sources == ["/x"] && k.readAheadMiB == 16 && k.tls && k.address == "::")
            try writeFile(p, Array(#"{"prot": 9000}"#.utf8))
            #expect(throws: ConfigurationError.self) { try Configuration.readFile(p) }
            try writeFile(p, Array("[1]".utf8))
            #expect(throws: ConfigurationError.self) { try Configuration.readFile(p) }
            var f = Configuration(); f.port = 0
            #expect(throws: ConfigurationError.self) { try f.check() }
            var g = Configuration(); g.certificate = "/a"
            #expect(throws: ConfigurationError.self) { try g.check() }
        }
    }

    @Test func mediaKind() {
        #expect(MediaKind.kind("Movie.MKV") == "video")
        #expect(MediaKind.kind("disc.img") == "disc_image")
        #expect(MediaKind.contentType("x.m2ts") == "video/mp2t")
        #expect(MediaKind.kind(".mkv") == "other")
    }
}

/// Re-choose the main playlist (Catalog+MainPlaylist.swift): an existing catalog with the old choice
/// (loop playlist like Arbitrage `00071.mpls`) switches to the movie on the next ingest.
@Suite("Main playlist", .timeLimit(.minutes(3)))
struct MainPlaylistTests {
    /// MPLS without tracks: PlayItems (clip, IN, OUT in seconds), one entry mark.
    static func mpls(_ items: [(String, Int, Int)]) -> [UInt8] {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v >> 16) + u16(v) }
        let stn: [UInt8] = u16(14) + [UInt8](repeating: 0, count: 14)
        var list: [UInt8] = [0, 0] + u16(items.count) + u16(0)
        for (clip, from, to) in items {
            let b = Array((clip + "M2TS").utf8) + u16(1) + [0] + u32(from * 45_000) + u32(to * 45_000) + [UInt8](repeating: 0, count: 12) + stn
            list += u16(b.count) + b
        }
        list = u32(list.count) + list
        let markers: [UInt8] = u32(16) + u16(1) + [0, 1] + u16(0) + u32(0) + u16(0xFFFF) + u32(0)
        let app: [UInt8] = u32(14) + [UInt8](repeating: 0, count: 14)
        let header = Array("MPLS0200".utf8) + u32(40 + app.count) + u32(40 + app.count + list.count) + u32(0) + [UInt8](repeating: 0, count: 20)
        return header + app + list + markers
    }

    @Test func oldChoiceDetect() {
        typealias D = TechnicalReader.DiscHint
        var d = D(label: "ARBITRAGE", pieces: [.init(name: "00021.mpls", duration: 6404.9), .init(name: "00071.mpls", duration: 13067.0),
                                                       .init(name: "00600.mpls", duration: 67)], main: "00021.mpls")
        #expect(Catalog.oldMainChoice("00071.mpls", d) == "00021.mpls")
        #expect(Catalog.oldMainChoice("00600.mpls", d) == nil)      // not the longest: chosen deliberately
        #expect(Catalog.oldMainChoice("00021.mpls", d) == nil)
        d.main = "00071.mpls"
        #expect(Catalog.oldMainChoice("00071.mpls", d) == nil)
        #expect(Catalog.oldMainChoice("00071.mpls", nil) == nil)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func existingCatalogSwitch() async throws {
        try await withTempDirectory { v in
            let q = v + "/Movies", folder = v + "/disc"
            try writeFile(folder + "/BDMV/index.bdmv", Array("INDX0200".utf8))
            try writeFile(folder + "/BDMV/PLAYLIST/00021.mpls", Self.mpls([("00021", 0, 6404)]))
            try writeFile(folder + "/BDMV/PLAYLIST/00071.mpls", Self.mpls([("00071", 0, 67)] + Array(repeating: ("00072", 0, 65), count: 200)))
            try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-udf-version", "2.50", "-o", q + "/Arbitrage (2012).iso", "-default-volume-name", "ARBITRAGE", folder]
            try await p.runLet()
            try #require(p.terminationStatus == 0)
            func playlist(_ k: Catalog) throws -> String {
                try k.db.withLock { try k.db.texts("SELECT playlist FROM variant WHERE playlist <> ?", "-").first ?? "" }
            }
            do {
                let k = try Catalog(path: v + "/k.sqlite")
                try await k.ingest(Catalog.sources(off: [q]))
                #expect(try playlist(k) == "00021.mpls")
                // Recreate the state before the migration: old choice, marker gone
                try k.db.withLock {
                    try k.db.run("UPDATE variant SET playlist = '00071.mpls'")
                    try k.db.run("DELETE FROM meta WHERE key = 'main_playlist'")
                }
                try await k.ingest(Catalog.sources(off: [q]))
                #expect(try playlist(k) == "00071.mpls")                 // without marker: tech counts as current
            }
            let k = try Catalog(path: v + "/k.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            #expect(try playlist(k) == "00021.mpls")
            let n = try #require(try k.variantIds().values.first.flatMap { AccessGrant.number($0, prefix: "dat-") })
            let d = try #require(try k.file(n, reachable: [:]))
            #expect(Int(d.tech.duration ?? 0) == 6404)
            let sc = try #require(try SidecarPerFile.readFile(for: q + "/Arbitrage (2012).iso"))
            #expect(sc.title.map(\.playlist) == ["00021.mpls"])
            #expect(try k.db.meta("main_playlist") == Catalog.mainPlaylistStatus)
        }
    }
}

/// Nineteenth run on the Pi: after "change in mediathek, archiv" the log adds up both sources.
@Test func ingestOverMultipleSourcesSumUp() {
    var a = Catalog.Ingest(), b = Catalog.Ingest()
    a.total = 230; a.removed = 1; a.missing = 1
    b.total = 560; b.removed = 4; b.titleRemoved = 1; b.moved = 2
    let s = Catalog.Ingest() + a + b
    #expect(s.total == 790 && s.removed == 5 && s.missing == 1 && s.titleRemoved == 1 && s.moved == 2)
}
