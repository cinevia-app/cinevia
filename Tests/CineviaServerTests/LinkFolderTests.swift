import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Links to folders and files in the sources (brief 56 item 2, LinkRule.swift). Reason: on the Pi, 25 disc image
/// folders moved to a second RAID and left links behind; the server did not follow them, 75 files and 100 titles
/// vanished from the catalog.
@Suite("Links to folders in sources", .serialized, .timeLimit(.minutes(3)))
struct LinkFolderTests {
    static func link(_ target: String, _ place: String) throws {
        try FileManager.default.createDirectory(atPath: Posix.parentFolder(place), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: place, withDestinationPath: target)
    }

    static func folder(_ p: String) throws { try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true) }

    static func lines(_ k: Catalog) throws -> [String] { try k.places().map { Posix.filename($0.source) + ":" + $0.path }.sorted() }

    /// The case from the Pi: a folder moves to a second disk outside all sources, a link stays at the old place.
    /// Same rows, same titles, progress and watchlist stay, nothing new, nothing removed; delivery comes from the
    /// target.
    @Test func moveWithLinkKeepsEverything() async throws {
        try await withTempDirectory { v in
            let archive = v + "/raid/archive", raid2 = v + "/raid2/archive"
            try writeFile(archive + "/alpha-2001/Alpha (2001).iso", MoveTests.large(1))
            try writeFile(archive + "/alpha-2001/makemkv.log", [1])
            try writeFile(archive + "/Beta (2002).mkv", [2, 2])
            try Self.folder(raid2)
            let k = try Catalog(path: v + "/catalog.sqlite")
            k.linkLocked = [try #require(Posix.realPath(v))].map { $0 + "/data" }
            let sources = Catalog.sources(off: [archive])
            try await k.ingest(sources)
            let alpha = try ExportTests.number(k, "alpha")
            let place = try MoveTests.placeFrom(k, title: alpha)
            #expect(k.sidecarsWrite(title: alpha) == 1)
            try k.db.run("""
                INSERT INTO progress (title, profile, variant, position, duration, watched, changed) VALUES (\(alpha), 1, NULL, 600, 5400, 0, 1);
                INSERT INTO list_item (list, account, title, added) VALUES ('watchlist', 'tok-1', \(alpha), 1)
                """)
            k.forget()
            let before = try Self.lines(k)

            // Copy (new inode as on another disk), delete at the old place, set the link
            try FileManager.default.copyItem(atPath: archive + "/alpha-2001", toPath: raid2 + "/alpha-2001")
            try FileManager.default.removeItem(atPath: archive + "/alpha-2001")
            try Self.link(raid2 + "/alpha-2001", archive + "/alpha-2001")
            let e = try await k.ingest(sources)
            #expect(e.new == 0 && e.removed == 0 && e.missing == 0 && e.titleNew == 0 && e.titleRemoved == 0 && e.total == 3, "\(e)")
            #expect(try Self.lines(k) == before)
            #expect(try MoveTests.placeFrom(k, title: alpha) == place)
            let t = try OrphanedTests.title(k)
            #expect(t.count == 2 && t.allSatisfy(\.available), "\(t.map { ($0.title, $0.availableReason ?? "") })")
            #expect(try k.db.texts("SELECT COUNT(*) FROM progress WHERE title = ?", String(alpha)).first == "1")
            #expect(try k.db.texts("SELECT COUNT(*) FROM list_item WHERE title = ?", String(alpha)).first == "1")
            // The link shows up in the info and its target among the allowed roots; the file is found and opened
            let real = try #require(Posix.realPath(raid2 + "/alpha-2001"))
            #expect(k.linked[archive] == [Linked(path: "alpha-2001", target: real, folder: true, reason: nil)])
            #expect(k.allowedRoots.contains(real))
            let o = try #require(try k.place(id: place))
            let (fd, failure) = Posix.openWithin(o.fullPath, k.allowedRoots)
            #expect(fd >= 0 && failure == 0)
            if fd >= 0 { close(fd) }
            let a = try #require(try k.sourcesInfo().first)
            #expect(a.links == [SourceLink(path: "alpha-2001", target: real, kind: .folder, tracked: true)])
            #expect(try k.sourcesInfo(withRoot: false).first?.links?.first?.target == nil)
            // The sidecar is written through the link next to the file, and a second run changes nothing
            #expect(k.sidecarsWrite(title: alpha) == 1)
            #expect(FileManager.default.fileExists(atPath: raid2 + "/alpha-2001/Alpha (2001).iso" + WireProtocol.sidecarSuffix))
            let without = k.ingestWithoutWrite
            #expect(try await k.ingest(sources).total == 3)
            #expect(k.ingestWithoutWrite == without + 1)
            // After a restart the catalog knows the targets before the first ingest
            let new = try Catalog(path: v + "/catalog.sqlite")
            new.sourcesSet(sources)
            #expect(new.allowedRoots.contains(real) && new.followedFolder == [archive + "/alpha-2001"])
        }
    }

    /// The target is currently absent (second disk not mounted): the files behind the link stay in the catalog with
    /// titles, progress and watchlist, `available: false` with `source_unreachable`; when the target returns,
    /// everything is as before. Without this the titles would be deleted on the first start without the disk.
    @Test func targetMissingFilesRemain() async throws {
        try await withTempDirectory { v in
            let q = v + "/archive", raid2 = v + "/raid2"
            try writeFile(raid2 + "/gamma/Gamma (2003).mkv", [3, 3, 3])
            try writeFile(q + "/Delta (2004).mkv", [4])
            try Self.link(raid2 + "/gamma", q + "/gamma")
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q])
            #expect(try await k.ingest(sources).total == 2)
            let gamma = try ExportTests.number(k, "gamma")
            try k.db.run("INSERT INTO progress (title, profile, variant, position, duration, watched, changed) VALUES (\(gamma), 1, NULL, 60, 5400, 0, 1)")
            k.forget()
            let place = try #require(try k.place(id: try MoveTests.placeFrom(k, title: gamma)))
            #expect(k.sourceReachable(place))

            try FileManager.default.moveItem(atPath: raid2, toPath: v + "/unmounted")
            #expect(!k.sourceReachable(place))   // immediately, not only after ingest: 503 instead of 404
            var e = try await k.ingest(sources)
            #expect(e.removed == 0 && e.titleRemoved == 0 && e.missing == 0 && e.total == 1, "\(e)")
            #expect(k.linked[q] == [Linked(path: "gamma", target: raid2 + "/gamma", folder: true, reason: .targetMissing)])
            var t = try OrphanedTests.title(k)
            #expect(t.count == 2)
            #expect(t.first { $0.title == "Gamma" }.map { ($0.available, $0.availableReason ?? "") } ?? (true, "") == (false, "source_unreachable"))
            #expect(t.first { $0.title == "Delta" }?.available == true)
            #expect(try k.db.texts("SELECT COUNT(*) FROM progress WHERE title = ?", String(gamma)).first == "1")
            // Further runs without the target change nothing and write nothing
            let without = k.ingestWithoutWrite
            e = try await k.ingest(sources)
            #expect(e.removed == 0 && k.ingestWithoutWrite == without + 1, "\(e)")
            #expect(try k.sourcesInfo().first?.links == [SourceLink(path: "gamma", target: raid2 + "/gamma", kind: .folder, tracked: false, reason: .targetMissing)])

            try FileManager.default.moveItem(atPath: v + "/unmounted", toPath: raid2)
            e = try await k.ingest(sources)
            #expect(e.new == 0 && e.removed == 0 && e.titleNew == 0 && e.total == 2, "\(e)")
            t = try OrphanedTests.title(k)
            #expect(t.count == 2 && t.allSatisfy(\.available))
            #expect(try ExportTests.number(k, "gamma") == gamma)
        }
    }

    /// A file link whose target is missing is a missing file: with a sidecar next to it the title stays as
    /// `disc_image_missing`; when the target returns, it is back.
    @Test func fileLinkWithoutTargetIsMissingFile() async throws {
        try await withTempDirectory { v in
            let q = v + "/library", disk = v + "/disk"
            try writeFile(disk + "/zeta.iso", [6, 6, 6])
            try Self.link(disk + "/zeta.iso", q + "/Zeta (2006).iso")
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q])
            #expect(try await k.ingest(sources).total == 1)
            let zeta = try ExportTests.number(k, "zeta")
            #expect(k.sidecarsWrite(title: zeta) == 1)
            #expect(k.linked[q]?.map(\.folder) == [false])
            try FileManager.default.moveItem(atPath: disk, toPath: v + "/gone")
            var e = try await k.ingest(sources)
            #expect(e.missing == 1 && e.removed == 0 && e.titleRemoved == 0, "\(e)")
            #expect(k.linked[q] == [Linked(path: "Zeta (2006).iso", target: disk + "/zeta.iso", folder: false, reason: .targetMissing)])
            #expect(try OrphanedTests.title(k).map { $0.availableReason ?? "" } == ["disc_image_missing"])
            try FileManager.default.moveItem(atPath: v + "/gone", toPath: disk)
            e = try await k.ingest(sources)
            #expect(e.againPresent == 1 && e.titleNew == 0, "\(e)")
            #expect(try OrphanedTests.title(k).map { ($0.id, $0.available) }.first ?? ("", false) == (Catalog.titleId(zeta), true))
        }
    }

    /// A link to a folder that another source already reads (on the Pi: link in `archiv`, target in the third
    /// source): the same file on two paths is one title with two locations, not a second title.
    @Test func linkInOtherSourceIsNoSecondTitle() async throws {
        try await withTempDirectory { v in
            let a = v + "/raid/archive", b = v + "/raid2/archive"
            try writeFile(b + "/eps/Epsilon (2005).mkv", [5, 5])
            try Self.folder(a)
            try writeFile(a + "/notes.txt", [1])   // a completely empty source counts as not mounted
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [a, b])
            try await k.ingest(sources)
            let eps = try ExportTests.number(k, "epsilon")
            try Self.link(b + "/eps", a + "/eps")
            let e = try await k.ingest(sources)
            #expect(e.new == 1 && e.titleNew == 0 && e.double == 1, "\(e)")
            let t = try OrphanedTests.title(k)
            #expect(t.map(\.id) == [Catalog.titleId(eps)])
            let f = try #require(try k.variants(title: eps, reachable: k.reachability()))
            #expect(f.count == 1 && f[0].locations.map(\.path).sorted() == ["eps/Epsilon (2005).mkv", "eps/Epsilon (2005).mkv"])
            #expect(Set(f[0].locations.map(\.sourceId)).count == 2)
            // Link gone again: one location, the title stays
            try FileManager.default.removeItem(atPath: a + "/eps")
            #expect(try await k.ingest(sources).titleRemoved == 0)
            #expect(try OrphanedTests.title(k).map(\.id) == [Catalog.titleId(eps)])
            #expect(k.linked.isEmpty)
        }
    }

    /// Loops end: link to its own folder, to one above, to the source, and two folders outside that point at each
    /// other. Each file is in the catalog at most as often as there are paths without a loop.
    @Test func loopsAreNotFollowed() async throws {
        try await withTempDirectory { v in
            let q = v + "/source", x = v + "/x", y = v + "/y"
            try writeFile(q + "/a/b/Film (2001).mkv", [1])
            try Self.link(q + "/a", q + "/a/b/up")            // folder above
            try Self.link(q + "/a/b", q + "/a/b/self")        // the folder itself
            try Self.link(q, q + "/a/root")                   // the source
            try Self.link("..", q + "/a/b/relative")          // relative, upward
            try writeFile(x + "/X (2002).mkv", [2]); try writeFile(y + "/Y (2003).mkv", [3])
            try Self.link(y, x + "/to-y"); try Self.link(x, y + "/to-x")
            try Self.link(x, q + "/x")
            let k = try Catalog(path: v + "/catalog.sqlite")
            let e = try await k.ingest(Catalog.sources(off: [q]))
            #expect(try Self.lines(k) == ["source:a/b/Film (2001).mkv", "source:x/X (2002).mkv", "source:x/to-y/Y (2003).mkv"], "\(e)")
            let l = Dictionary(uniqueKeysWithValues: (k.linked[q] ?? []).map { ($0.path, $0.reason) })
            #expect(l == ["a/b/up": .loop, "a/b/self": .loop, "a/root": .loop, "a/b/relative": .loop,
                          "x": nil, "x/to-y": nil, "x/to-y/to-x": .loop], "\(l)")
            // The observer only descends into followed links
            let b = Observer.folderUnder(Catalog.sources(off: [q]), atMost: 100, followed: k.followedFolder).folder.map(\.path)
            #expect(b == [q, q + "/a", q + "/x", q + "/a/b", q + "/x/to-y"], "\(b)")
        }
    }

    /// The limits (SECURITY.md "Files"): never into the data folder or a system folder, not even via a folder that
    /// contains it; with `linksAfterOutside: false` only targets inside a source; the owner rule.
    @Test func limits() async throws {
        try await withTempDirectory { v in
            let q = v + "/source", second = v + "/second", data = v + "/server/data", outer = v + "/outer"
            try writeFile(q + "/Film (2001).mkv", [1])
            try writeFile(second + "/folder/Two (2002).mkv", [2])
            try writeFile(data + "/tls/key.mkv", Array("PRIVATE KEY".utf8))
            try writeFile(outer + "/Three (2003).mkv", [3])
            try Self.link(data, q + "/data")                        // data folder
            try Self.link(data + "/tls", q + "/tls")                // inside it
            try Self.link(v + "/server", q + "/server")              // contains it
            try Self.link(data + "/tls/key.mkv", q + "/Key (1999).mkv")
            try Self.link("/etc", q + "/etc")
            try Self.link(outer, q + "/outer")
            try Self.link(outer + "/Three (2003).mkv", q + "/Three (2003).mkv")
            try Self.link(second + "/folder", q + "/second")
            let k = try Catalog(path: v + "/catalog.sqlite")
            k.linkLocked = [try #require(Posix.realPath(data))]
            let sources = Catalog.sources(off: [q, second])
            try await k.ingest(sources)
            #expect(try Self.lines(k) == ["second:folder/Two (2002).mkv", "source:Film (2001).mkv", "source:Three (2003).mkv",
                                           "source:outer/Three (2003).mkv", "source:second/Two (2002).mkv"])
            var l = Dictionary(uniqueKeysWithValues: (k.linked[q] ?? []).map { ($0.path, $0.reason) })
            #expect(l == ["data": .locked, "tls": .locked, "server": .locked, "Key (1999).mkv": .locked, "etc": .locked,
                          "outer": nil, "Three (2003).mkv": nil, "second": nil], "\(l)")
            #expect(!k.allowedRoots.contains { $0.hasSuffix("/data") || $0.hasSuffix("/tls") || $0 == "/etc" || $0 == "/private/etc" })

            // Switched off: only the target in the second source remains; the files behind the other links leave the catalog
            k.linksAfterOutside = false
            let e = try await k.ingest(sources)
            #expect(e.removed == 2, "\(e)")
            #expect(try Self.lines(k) == ["second:folder/Two (2002).mkv", "source:Film (2001).mkv", "source:second/Two (2002).mkv"])
            l = Dictionary(uniqueKeysWithValues: (k.linked[q] ?? []).map { ($0.path, $0.reason) })
            #expect(l["outer"] == .some(.outside) && l["Three (2003).mkv"] == .some(.outside) && l["second"] == .some(nil) && l["data"] == .some(.outside), "\(l)")
            #expect(k.allowedRoots.count == 3)   // two sources and the target in the second

            // Owner: root, the server, the owner of the source; nobody else
            #expect(LinkRule.ownerAllowed(link: 0, server: 999, source: 1000))
            #expect(LinkRule.ownerAllowed(link: 999, server: 999, source: 1000))
            #expect(LinkRule.ownerAllowed(link: 1000, server: 999, source: 1000))
            #expect(!LinkRule.ownerAllowed(link: 1001, server: 999, source: 1000))
            #expect(!LinkRule.ownerAllowed(link: 1001, server: 999, source: nil))
            // The rule itself: system folders and everything inside, exact collection folders, not what lies below them
            #expect(LinkRule.systemFolder("/etc/ssl") && LinkRule.systemFolder("/") && LinkRule.systemFolder("/mnt") && LinkRule.systemFolder("/home"))
            #expect(!LinkRule.systemFolder("/mnt/raid2/movie-backup/archive") && !LinkRule.systemFolder("/home/pi/movies"))
        }
    }

    /// A link swapped after ingest does not count: neither the folder link that now points into the data folder, nor
    /// a file that is now replaced by a link. After the next ingest the files are no longer in the catalog.
    @Test func swappedFolderLinkIsNotDelivered() async throws {
        try await withTempDirectory { v in
            let q = v + "/source", outer = v + "/outer", data = v + "/data"
            try writeFile(outer + "/secret.mkv", [1, 2, 3])
            try writeFile(data + "/secret.mkv", Array("PRIVATE KEY".utf8))
            try Self.link(outer, q + "/folder")
            let k = try Catalog(path: v + "/catalog.sqlite")
            k.linkLocked = [try #require(Posix.realPath(data))]
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            let id = try #require(try k.places().first?.id)
            #expect(try k.place(id: id) != nil)
            try FileManager.default.removeItem(atPath: q + "/folder")
            try Self.link(data, q + "/folder")
            #expect(try k.place(id: id) == nil)
            #expect(Posix.openWithin(q + "/folder/secret.mkv", k.allowedRoots).failure == EACCES)
            let e = try await k.ingest(sources)
            #expect(e.removed == 1 && e.total == 0, "\(e)")
            #expect(k.linked[q]?.first?.reason == .locked && k.allowedRoots.count == 1)
        }
    }

    /// Observer: a link to a folder counts in the folder's snapshot (new, gone, other target triggers an ingest);
    /// content and scan of a subfolder go through followed links.
    @Test func observerContentAndScan() async throws {
        try await withTempDirectory { v in
            let q = v + "/source", outer = v + "/outer", different = v + "/different"
            try writeFile(q + "/Film (2001).mkv", [1])
            try writeFile(outer + "/deep/Show S01E01.mkv", [2])
            try Self.folder(different)
            let without = Observer.snapshot(q)
            try Self.link(outer, q + "/series")
            let with = Observer.snapshot(q)
            #expect(without["series"] == nil && with["series"] == "l|" + (Posix.realPath(outer) ?? ""))
            try FileManager.default.removeItem(atPath: q + "/series")
            try Self.link(different, q + "/series")
            #expect(Observer.snapshot(q)["series"] == "l|" + (Posix.realPath(different) ?? ""))
            #expect(Observer.grown(old: with, new: Observer.snapshot(q)).isEmpty)
            try FileManager.default.removeItem(atPath: q + "/series")
            try Self.link(outer, q + "/series")

            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q])
            // Before ingest the link is not followed: no subfolder for the scan
            #expect(throws: ScanError.self) { try Catalog.subfolder(sources[0], "series/deep", followed: k.followedFolder) }
            try await k.ingest(sources)
            #expect(try Catalog.subfolder(sources[0], "series/deep", followed: k.followedFolder) == "series/deep")
            let content = try k.sourceContent(sources[0], subfolder: nil, mediaKinds: [], sidecar: nil, limit: 50, fromPoint: 0).items.map(\.path)
            #expect(content == ["Film (2001).mkv", "series/deep/Show S01E01.mkv"], "\(content)")
            // Scan only the subfolder behind the link: the rest counts as seen, the links outside stay remembered
            try writeFile(outer + "/deep/Show S01E02.mkv", [3])
            let e = try await k.ingest(sources, only: sources[0], subfolder: "series/deep")
            #expect(e.new == 1 && e.removed == 0, "\(e)")
            #expect(k.linked[q]?.map(\.path) == ["series"])
            #expect(Observer.folderUnder(sources, atMost: 100, followed: k.followedFolder).folder.map(\.path) == [q, q + "/series", q + "/series/deep"])
        }
    }
}
