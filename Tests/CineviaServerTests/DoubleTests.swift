import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Hardlinks and links: one file with several locations (docs/offen.md, addendum e).
@Suite("Double: hardlink in the archive and in the library", .timeLimit(.minutes(3)))
struct DoubleTests {
    func title(_ k: Catalog) throws -> [TitleSummary] {
        try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 50, fromPoint: 0, reachable: [:]).items
    }

    @Test func hardlinkIsLocation() async throws {
        try await withTempDirectory { v in
            let archive = v + "/archiv", library = v + "/library"
            try writeFile(archive + "/gattaca/gattaca.img", [1, 2, 3])
            try writeFile(archive + "/dune/dune.img", [4, 5])
            try writeFile(library + "/Arrival (2016).iso", [6, 7])  // another separate file, different name
            let fm = FileManager.default
            try fm.createDirectory(atPath: library, withIntermediateDirectories: true)
            try fm.linkItem(atPath: archive + "/gattaca/gattaca.img", toPath: library + "/Gattaca (1997).iso")
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [archive, library])
            var e = try await k.ingest(sources)
            #expect(e.total == 4 && e.double == 1)
            var t = try title(k)
            #expect(t.count == 3, "\(t.map(\.title))")
            let g = try #require(t.first { $0.title.lowercased().contains("gattaca") })
            let n = try #require(AccessGrant.number(g.id, prefix: "tit-"))
            var f = try #require(try k.variants(title: n, reachable: [:]))
            #expect(f.count == 1 && f[0].locations.map(\.path).sorted() == ["Gattaca (1997).iso", "gattaca/gattaca.img"])

            // The separate file later becomes a hardlink: the two titles become one
            try fm.removeItem(atPath: library + "/Arrival (2016).iso")
            try fm.linkItem(atPath: archive + "/dune/dune.img", toPath: library + "/Arrival (2016).iso")
            e = try await k.ingest(sources)
            #expect(e.double == 1 && e.titleRemoved == 1)
            t = try title(k)
            #expect(t.count == 2, "\(t.map(\.title))")

            // The disc image in the archive goes away: the title stays, with the link as its location
            try fm.removeItem(atPath: archive + "/gattaca")
            e = try await k.ingest(sources)
            #expect(e.removed == 1 && e.titleRemoved == 0)
            f = try #require(try k.variants(title: n, reachable: [:]))
            #expect(f.count == 1 && f[0].locations.map(\.path) == ["Gattaca (1997).iso"])
            #expect(try title(k).count == 2)
        }
    }

    /// `?location=` (addendum from the app session): exactly this location; without it, the first reachable one.
    @Test func locationChoose() async throws {
        try await withTempDirectory { v in
            let archive = v + "/archiv", library = v + "/library"
            try writeFile(archive + "/gattaca/gattaca.img", [1, 2, 3])
            try FileManager.default.createDirectory(atPath: library, withIntermediateDirectories: true)
            try FileManager.default.linkItem(atPath: archive + "/gattaca/gattaca.img", toPath: library + "/Gattaca (1997).iso")
            let k = try Catalog(path: v + "/k.sqlite")
            _ = try await k.ingest(Catalog.sources(off: [archive, library]))
            let t = try #require(try title(k).first)
            let tn = try #require(AccessGrant.number(t.id, prefix: "tit-"))
            let all = try #require(try k.variants(title: tn, reachable: [:]))
            let f = try #require(all.first)
            let n = try #require(AccessGrant.number(f.id, prefix: "dat-"))
            #expect(try k.place(variant: n)?.path == "gattaca/gattaca.img")
            let link = try #require(f.locations.first { $0.path == "Gattaca (1997).iso" })
            #expect(try k.place(variant: n, location: link.id)?.fullPath == library + "/Gattaca (1997).iso")
            #expect(try k.place(variant: n, location: "ort-999") == nil)
            // Archive gone (drive unmounted): without a location, the link
            try FileManager.default.moveItem(atPath: archive, toPath: v + "/archiv-ab")
            #expect(try k.place(variant: n)?.path == "Gattaca (1997).iso")
        }
    }

    /// The X-Files on the Pi (docs/offen.md 38): next to the library link lay an old sidecar with `film`.
    /// After merging, the server writes the sidecar there as well; a rebuild from the library alone
    /// then finds the episode instead of the movie.
    @Test func sidecarBesideTheLink() async throws {
        try await withTempDirectory { v in
            let archive = v + "/archiv", library = v + "/library"
            try writeFile(archive + "/akte-x-s01e01-e04/akte-x-s01e01-e04.img", [1, 2, 3])
            let fm = FileManager.default
            try fm.createDirectory(atPath: library, withIntermediateDirectories: true)
            let link = library + "/Akte X S01E01-E04.iso"
            try fm.linkItem(atPath: archive + "/akte-x-s01e01-e04/akte-x-s01e01-e04.img", toPath: link)
            let old = SidecarPerFile(file: .init(kind: .iso, size: 3, paths: ["Akte X S01E01-E04.iso"]),
                                     title: [.init(titleId: "tit-7", kind: .movie, identity: Identity(title: "Akte X S01E01-E04", status: .open,
                                                                                                         origin: .filename))],
                                     writtenAt: "2026-11-08T12:00:00Z")
            try old.writeFile(for: link)
            // The archive is read first and is the main file; that is how it was on the Pi
            let k = try Catalog(path: v + "/k.sqlite")
            let e = try await k.ingest(Catalog.sources(off: [archive, library]))
            #expect(e.double == 1)
            let t = try title(k)
            #expect(t.map(\.kind) == [.episode], "\(t.map { "\($0.title) \($0.kind.rawValue)" })")
            let beside = try #require(try SidecarPerFile.readFile(for: link))
            #expect(beside.title.map(\.kind) == [.episode] && beside.file.paths.count == 2)
            // Rebuild from the library alone
            let k2 = try Catalog(path: v + "/k2.sqlite")
            try await k2.ingest(Catalog.sources(off: [library]))
            #expect(try title(k2).map(\.kind) == [.episode])
        }
    }

    /// On the Pi (server session 56): a DVD ISO (8.1 GB) was deleted, a new Blu-ray disc image (48 GB) got its
    /// inode number. The same number with a different size is not a hardlink: neither do the variants of the old file move to the
    /// new one, nor does a remaining file of a different size become a double, nor does the new one take over a sidecar of a different
    /// size. The test reproduces the reuse of the number by setting the `node` column.
    @Test func newAssignedInodeNumberIsNoDouble() async throws {
        try await withTempDirectory { v in
            let q = v + "/archiv"
            try writeFile(q + "/Klinik S01E17-E20.iso", Array(repeating: 1, count: 8))
            try writeFile(q + "/Andere (2001).mkv", Array(repeating: 2, count: 12))
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            let sources = Catalog.sources(off: [q])
            _ = try await k.ingest(sources)
            #expect(try title(k).count == 2)

            // The ISO disappears, a new disc image of a different size gets its number
            try FileManager.default.removeItem(atPath: q + "/Klinik S01E17-E20.iso")
            try writeFile(q + "/rueckkehr/rueckkehr.img", Array(repeating: 3, count: 20))
            let new = try #require(Posix.info(q + "/rueckkehr/rueckkehr.img")?.node)
            try k.db.run("UPDATE file SET node = '\(new)' WHERE path = 'Klinik S01E17-E20.iso'")
            let e = try await k.ingest(sources)
            #expect(e.double == 0)
            let t = try title(k)
            #expect(!t.contains { $0.title.contains("Klinik") }, "\(t.map(\.title))")
            let r = try #require(t.first { $0.title.lowercased().contains("rueckkehr") })
            let rn = try #require(AccessGrant.number(r.id, prefix: "tit-"))
            #expect(try k.variants(title: rn, reachable: [:])?.flatMap { $0.locations.map(\.path) } == ["rueckkehr/rueckkehr.img"])

            // A remaining file of a different size with the same number does not become a double
            try k.db.run("UPDATE file SET node = '\(new)' WHERE path = 'Andere (2001).mkv'")
            #expect(try await k.ingest(sources).double == 0)
            #expect(try title(k).count == 2)
        }
    }

    @Test func sidecarOtherSizeCountsNot() async throws {
        try await withTempDirectory { v in
            let q = v + "/archiv"
            try writeFile(q + "/Klinik S01E17-E20.iso", Array(repeating: 1, count: 8))
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [q])
            _ = try await k.ingest(sources)
            let old = try #require(try title(k).first)
            let n = try #require(AccessGrant.number(old.id, prefix: "tit-"))
            _ = k.sidecarsWrite(title: n)
            let sidecar = q + "/Klinik S01E17-E20.iso.cinevia.json"
            #expect(FileManager.default.fileExists(atPath: sidecar))
            // The sidecar now lies next to another disc image of a different size (as on the Pi after the double bug)
            try writeFile(q + "/rueckkehr.img", Array(repeating: 3, count: 20))
            try FileManager.default.copyItem(atPath: sidecar, toPath: q + "/rueckkehr.img.cinevia.json")
            _ = try await k.ingest(sources)
            let t = try title(k)
            #expect(t.count == 2 && t.contains { $0.title.lowercased().contains("rueckkehr") }, "\(t.map(\.title))")
        }
    }

    // MARK: Repairing wrong doubles (server session 57)

    /// Reproduces the state on the Pi: the variants of the missing file `old` hang on the foreign file `foreign`,
    /// the missing file's row is gone, and so is the foreign file's own title.
    func distort(_ k: Catalog, old: String, foreign: String) throws {
        let a = try #require(Int64(try k.db.texts("SELECT id FROM file WHERE path = ?", old).first ?? ""))
        let f = try #require(Int64(try k.db.texts("SELECT id FROM file WHERE path = ?", foreign).first ?? ""))
        try k.db.run("""
            DELETE FROM variant WHERE place = \(f);
            UPDATE variant SET place = \(f), playlist = '0080' || id || '.mpls' WHERE place = \(a);
            DELETE FROM file WHERE id = \(a);
            DELETE FROM title WHERE id NOT IN (SELECT title FROM variant)
            """)
        k.forget()
    }

    /// Case Dr. House on the Pi: the episodes of a deleted DVD ISO hang on a Blu-ray disc image of a different size, the
    /// ISO's sidecar is still at the old place. Without the switch everything stays; with the switch the variants go back to
    /// the missing file (`disc_image_missing`, same ID), the disc image gets its own title, the sidecar with
    /// the foreign titles next to it goes to `.orphaned/`; once.
    @Test func repairWithOrphanedSidecar() async throws {
        try await withTempDirectory { v in
            let library = v + "/library", archive = v + "/archiv"
            try writeFile(library + "/Klinik S01E17-E20.iso", Array(repeating: 1, count: 8))
            try writeFile(archive + "/rueckkehr/rueckkehr.img", Array(repeating: 3, count: 20))
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [library, archive])
            _ = try await k.ingest(sources)
            let clinic = try #require(try OrphanedTests.title(k).first { $0.title.contains("Klinik") })
            let n = try #require(AccessGrant.number(clinic.id, prefix: "tit-"))
            #expect(k.sidecarsWrite(title: n) == 1)
            try k.db.run("INSERT INTO progress (title, profile, variant, position, duration, watched, changed) VALUES (\(n), 1, NULL, 60, 2500, 0, 1)")
            // In the undisturbed catalog the search finds nothing
            let orphans0 = sources.map { ($0, [String]()) }
            #expect(try k.wrongDoubleSearch(orphans0).isEmpty)
            let fm = FileManager.default
            try fm.removeItem(atPath: library + "/Klinik S01E17-E20.iso")
            // as on the Pi: the sidecar with the foreign titles also lies next to the disc image
            try? fm.removeItem(atPath: archive + "/rueckkehr/rueckkehr.img.cinevia.json")
            try fm.copyItem(atPath: library + "/Klinik S01E17-E20.iso.cinevia.json", toPath: archive + "/rueckkehr/rueckkehr.img.cinevia.json")
            try distort(k, old: "Klinik S01E17-E20.iso", foreign: "rueckkehr/rueckkehr.img")
            var t = try OrphanedTests.title(k)
            #expect(t.count == 1 && t[0].id == clinic.id && t[0].available, "\(t.map(\.title))")

            // Without the switch: nothing changes
            var e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 0)
            t = try OrphanedTests.title(k)
            #expect(t.count == 1 && t[0].available)
            #expect(try k.db.meta(Catalog.doubleRepairMeta) == nil)

            // If the title still has a variant on the missing file, the existing one is not a wrong double
            let orphans = [(sources[0], ["Klinik S01E17-E20.iso"]), (sources[1], [])]
            #expect(try k.wrongDoubleSearch(orphans).map(\.reason) == ["sidecar_other_size"])
            try k.db.run("""
                INSERT INTO file (source, path, size, changed, watched, missing) VALUES ('\(library)', 'x.iso', 8, 0, 0, 1);
                INSERT INTO variant (title, place, playlist, role, kind, tech) SELECT \(n), (SELECT id FROM file WHERE path = 'x.iso'), 'p', role, kind, tech FROM variant WHERE title = \(n) LIMIT 1
                """)
            #expect(try k.wrongDoubleSearch(orphans).isEmpty)
            try k.db.run("DELETE FROM variant WHERE playlist = 'p'; DELETE FROM file WHERE path = 'x.iso'")

            k.doubleRepairOn = true
            e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 1 && e.titleRemoved == 0, "\(e)")
            t = try OrphanedTests.title(k)
            let again = try #require(t.first { $0.id == clinic.id })
            #expect(!again.available && again.availableReason == "disc_image_missing")
            #expect(try k.variants(title: n, reachable: k.reachability())?.flatMap { $0.locations.map(\.path) } == ["Klinik S01E17-E20.iso"])
            #expect(try k.db.texts("SELECT COUNT(*) FROM progress WHERE title = ?", String(n)).first == "1")
            // the playlist again as in the missing file's sidecar (on the foreign file it had been changed)
            #expect(try k.db.texts("SELECT playlist FROM variant WHERE title = ?", String(n)) == [""])
            let own = try #require(t.first { $0.title.lowercased().contains("rueckkehr") })
            #expect(t.count == 2 && own.available && own.id != clinic.id, "\(t.map(\.title))")
            // the sidecar next to the disc image now names its own title
            let beside = try SidecarPerFile.readFile(for: archive + "/rueckkehr/rueckkehr.img")
            #expect(beside == nil || beside?.title.map(\.titleId) == [own.id])
            #expect(fm.fileExists(atPath: archive + "/.orphaned/rueckkehr/rueckkehr.img.cinevia.json"))
            #expect(try k.db.meta(Catalog.doubleRepairMeta) == Catalog.doubleRepairStatus)

            // Further runs: nothing more, the title stays recorded (sidecar at the old place)
            e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 0 && e.titleRemoved == 0 && e.removed == 0, "\(e)")
            #expect(try OrphanedTests.title(k).count == 2)
        }
    }

    /// Case The X-Files on the Pi: the variant hangs on a text file. If there is no sidecar at the old place anymore, the one next to
    /// the text file (it describes the ISO) becomes the anchor at the old name; without any sidecar everything stays as it is.
    @Test func repairFileWithoutMediaExtension() async throws {
        try await withTempDirectory { v in
            let q = v + "/archiv"
            try writeFile(q + "/Akte (1999).iso", Array(repeating: 1, count: 8))
            try writeFile(q + "/Other (2000).iso", Array(repeating: 2, count: 9))
            try writeFile(q + "/testmovies/NOTES.txt", Array("Notes".utf8))
            try writeFile(q + "/testmovies/INFO.txt", Array("Info".utf8))
            let k = try Catalog(path: v + "/k.sqlite")
            k.doubleRepairOn = true
            let sources = Catalog.sources(off: [q])
            var e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 0)
            let record = try #require(try OrphanedTests.title(k).first { $0.title.contains("Akte") })
            let without = try #require(try OrphanedTests.title(k).first { $0.title.contains("Other") })
            let n = try #require(AccessGrant.number(record.id, prefix: "tit-"))
            #expect(k.sidecarsWrite(title: n) == 1)
            let fm = FileManager.default
            try fm.moveItem(atPath: q + "/Akte (1999).iso.cinevia.json", toPath: q + "/testmovies/NOTES.txt.cinevia.json")
            try fm.removeItem(atPath: q + "/Akte (1999).iso")
            try fm.removeItem(atPath: q + "/Other (2000).iso")
            try distort(k, old: "Akte (1999).iso", foreign: "testmovies/NOTES.txt")
            try k.db.run("""
                UPDATE variant SET place = (SELECT id FROM file WHERE path = 'testmovies/INFO.txt') WHERE place = (SELECT id FROM file WHERE path = 'Other (2000).iso');
                DELETE FROM file WHERE path = 'Other (2000).iso';
                DELETE FROM meta WHERE key = '\(Catalog.doubleRepairMeta)'
                """)
            k.forget()

            e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 1 && e.titleRemoved == 0, "\(e)")
            let t = try OrphanedTests.title(k)
            let again = try #require(t.first { $0.id == record.id })
            #expect(!again.available && again.availableReason == "disc_image_missing")
            #expect(try k.variants(title: n, reachable: k.reachability())?.flatMap { $0.locations.map(\.path) } == ["testmovies/Akte (1999).iso"])
            #expect(!fm.fileExists(atPath: q + "/testmovies/NOTES.txt.cinevia.json"))
            #expect(fm.fileExists(atPath: q + "/testmovies/Akte (1999).iso.cinevia.json"))
            // without a sidecar of the missing file: unchanged on the text file
            #expect(try k.variants(title: try #require(AccessGrant.number(without.id, prefix: "tit-")), reachable: k.reachability())?.flatMap { $0.locations.map(\.path) } == ["testmovies/INFO.txt"])
            e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 0 && e.titleRemoved == 0, "\(e)")
            #expect(try OrphanedTests.title(k).contains { $0.id == record.id })
        }
    }

    /// Brief 52 item 4 (on the Pi `Sol Levante (2020) - HDR10.mkv.sha256` with seven episodes of King of Queens, created before
    /// d17988e): a file without a media extension is never a double of a media file, not even with the same number, size
    /// and time. Neither do the variants of a vanished file move to it, nor does it become the main file of a hardlink.
    @Test func fileWithoutMediaExtensionIsNoDouble() async throws {
        try await withTempDirectory { v in
            let q = v + "/archiv"
            try writeFile(q + "/King of Queens S01E08-E14.iso", Array(repeating: 1, count: 8))
            try writeFile(q + "/testmovies/Sol Levante (2020) - HDR10.mkv.sha256", Array(repeating: 2, count: 8))
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            let sources = Catalog.sources(off: [q])
            _ = try await k.ingest(sources)
            let koq = try #require(try title(k).first { $0.title.contains("King") })
            let n = try #require(AccessGrant.number(koq.id, prefix: "tit-"))

            // The ISO disappears; the checksum file has (simulated) the same number, size and time
            try FileManager.default.removeItem(atPath: q + "/King of Queens S01E08-E14.iso")
            let sha = try #require(Posix.info(q + "/testmovies/Sol Levante (2020) - HDR10.mkv.sha256"))
            try k.db.run("UPDATE file SET node = '\(sha.node)', size = \(sha.size), changed = \(sha.changed) WHERE path = 'King of Queens S01E08-E14.iso'")
            _ = try await k.ingest(sources)
            let places = try k.variants(title: n, reachable: [:])?.flatMap { $0.locations.map(\.path) } ?? []
            #expect(!places.contains { $0.hasSuffix(".sha256") }, "\(places)")
            let after = try title(k).map(\.title)
            #expect(!after.contains { $0.contains("King") }, "\(after)")

            // Real hardlink: the media file stays the main file and is read, even if the other one is older
            let fm = FileManager.default
            try writeFile(q + "/a-checksum.txt", Array(repeating: 4, count: 6))
            _ = try await k.ingest(sources)
            try fm.linkItem(atPath: q + "/a-checksum.txt", toPath: q + "/Gattaca (1997).mkv")
            let e = try await k.ingest(sources)
            #expect(e.double == 0, "\(e)")
            let all = try title(k).map(\.title)
            #expect(all.contains { $0.contains("Gattaca") }, "\(all)")
            let double = try k.db.texts("SELECT path FROM file WHERE double_from IS NOT NULL AND source <> ?", "")
            #expect(double.isEmpty, "\(double)")
        }
    }

    /// Case Fight Club on the copy of the Pi catalog (server session 58): next to the foreign file lies a sidecar
    /// of the same size with the foreign title (rewritten after the bug). If it stays there (sidecars off,
    /// source read-only), re-reading the foreign file must not take in the repaired title again. Before that,
    /// the probe only shows what would happen.
    @Test func repairWithoutSidecarsTakesForeignTitleNotAgain() async throws {
        try await withTempDirectory { v in
            let library = v + "/library", archive = v + "/archiv"
            try writeFile(library + "/Faust (1999).iso", Array(repeating: 1, count: 8))
            try writeFile(archive + "/pazifik/pazifik.img", Array(repeating: 3, count: 20))
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [library, archive])
            _ = try await k.ingest(sources)
            let faust = try #require(try OrphanedTests.title(k).first { $0.title.contains("Faust") })
            let n = try #require(AccessGrant.number(faust.id, prefix: "tit-"))
            #expect(k.sidecarsWrite(title: n) == 1)
            try FileManager.default.removeItem(atPath: library + "/Faust (1999).iso")
            try distort(k, old: "Faust (1999).iso", foreign: "pazifik/pazifik.img")
            // The sidecar next to the disc image names Faust with the disc image's size (written by the server after the bug)
            k.sidecarsOn = true
            #expect(k.sidecarsWrite(title: n) == 1)
            let beside = try #require(try SidecarPerFile.readFile(for: archive + "/pazifik/pazifik.img"))
            #expect(beside.file.size == 20 && beside.title.map(\.titleId) == [faust.id])
            k.sidecarsOn = false

            // Probe: nothing changes, once per start
            k.doubleRepairProbe = true
            var e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 0 && !k.doubleRepairProbe)
            #expect(try k.variants(title: n, reachable: k.reachability())?.flatMap { $0.locations.map(\.path) } == ["pazifik/pazifik.img"])
            #expect(try k.db.meta(Catalog.doubleRepairMeta) == nil)

            k.doubleRepairOn = true
            e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 1, "\(e)")
            #expect(try k.variants(title: n, reachable: k.reachability())?.flatMap { $0.locations.map(\.path) } == ["Faust (1999).iso"])
            let t = try OrphanedTests.title(k)
            #expect(t.count == 2 && t.contains { $0.title.lowercased().contains("pazifik") }, "\(t.map(\.title))")
            #expect(FileManager.default.fileExists(atPath: archive + "/pazifik/pazifik.img.cinevia.json"))
            // not even after a restart (catalog reopened, tech of the foreign file re-read)
            try k.db.run("UPDATE file SET tech_status = NULL WHERE path = 'pazifik/pazifik.img'")
            try k.db.run("DELETE FROM variant WHERE place = (SELECT id FROM file WHERE path = 'pazifik/pazifik.img')")
            k.forget()
            _ = try await k.ingest(sources)
            #expect(try k.variants(title: n, reachable: k.reachability())?.flatMap { $0.locations.map(\.path) } == ["Faust (1999).iso"])
        }
    }

    /// Run 60 on the Pi (server session 66): after the repair Fight Club hung on the missing ISO again, but kept
    /// the runtime (52 min) and tracks of the Pacific episode and stayed `suggestion_mismatched`. Now only the container
    /// remains of the tech, and the disc's runtime evidence goes away; a catalog on which the old repair already ran
    /// is followed up once. Run 61: the kind stayed that of the foreign file (`mkv` on an `.iso`); now by the
    /// extension of the missing file, also where the follow-up with state "1" already ran.
    @Test func repairForgetsForeignTech() async throws {
        try await withTempDirectory { v in
            let library = v + "/library", archive = v + "/archiv"
            try writeFile(library + "/Faust (1999).iso", Array(repeating: 1, count: 8))
            try writeFile(archive + "/pazifik/pazifik.img", Array(repeating: 3, count: 20))
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [library, archive])
            _ = try await k.ingest(sources)
            let faust = try #require(try OrphanedTests.title(k).first { $0.title.contains("Faust") })
            let n = try #require(AccessGrant.number(faust.id, prefix: "tit-"))
            #expect(k.sidecarsWrite(title: n) == 1)
            try FileManager.default.removeItem(atPath: library + "/Faust (1999).iso")
            try distort(k, old: "Faust (1999).iso", foreign: "pazifik/pazifik.img")
            // tech and evidence as on the Pi: read from the foreign file
            func foreignMake() throws {
                let tech = Tech(duration: 3124.8, container: .img, audio: [AudioTrack(track: 4352, codec: .init(rawValue: "dtshd"), language: "eng")])
                try k.db.withLock {
                    guard var (i, _, _) = try k.titleRaw(n) else { return }
                    i.evidence.removeAll { $0.field == .runtime }
                    i.evidence.append(Evidence(field: .runtime, source: .disc, value: .number(3124.8), comparisonSource: .wikidata, comparisonValue: .number(8340), matches: false))
                    let s = try k.db.instruction("UPDATE title SET identity = ? WHERE id = ?")
                    s.bindTo(1, try Catalog.json(i)); s.bindTo(2, n); try s.done()
                    let f = try k.db.instruction("UPDATE variant SET tech = ?, kind = 'mkv' WHERE title = ?")
                    f.bindTo(1, try Catalog.json(tech)); f.bindTo(2, n); try f.done()
                }
                k.forget()
            }
            func tech() throws -> [Tech] {
                try k.db.texts("SELECT tech FROM variant WHERE title = ?", String(n)).map { try Catalog.fromJSON(Tech.self, $0) }
            }
            func kind() throws -> [String] { try k.db.texts("SELECT kind FROM variant WHERE title = ?", String(n)) }
            func version() throws -> String? { try k.db.texts("SELECT version FROM title WHERE id = ?", String(n)).first }
            func runtimeEvidenceItems() throws -> [Evidence] {
                try k.db.withLock { try k.titleRaw(n)?.0.evidence.filter { $0.field == .runtime } ?? [] }
            }
            try foreignMake()
            #expect(try runtimeEvidenceItems().map(\.matches) == [false])
            // Without a completed repair, the start follows up nothing
            #expect(try k.foreignTechFollowUp().isEmpty)
            #expect(try k.db.meta(Catalog.doubleTechMeta) == nil)

            k.doubleRepairOn = true
            let e = try await k.ingest(sources)
            #expect(e.doubleRepaired == 1, "\(e)")
            #expect(try k.variants(title: n, reachable: k.reachability())?.flatMap { $0.locations.map(\.path) } == ["Faust (1999).iso"])
            var t = try tech()
            #expect(t.count == 1 && t[0].duration == nil && t[0].audio.isEmpty && t[0].video == nil, "\(t)")
            #expect(t.first?.container == .iso, "\(t)")
            #expect(try kind() == ["iso"])
            #expect(try runtimeEvidenceItems().isEmpty)

            // Catalog on which the old repair ran: follow up once, then no more
            try foreignMake()
            #expect(try k.foreignTechFollowUp() == [n])
            t = try tech()
            #expect(t.count == 1 && t[0].duration == nil && t[0].audio.isEmpty && t[0].container == .iso, "\(t)")
            #expect(try kind() == ["iso"])
            #expect(try runtimeEvidenceItems().isEmpty)
            #expect(try k.db.meta(Catalog.doubleTechMeta) == "2")
            try foreignMake()
            #expect(try k.foreignTechFollowUp().isEmpty)

            // As on the Pi after session 66: tech already empty (state "1"), but the kind of the foreign file
            try k.db.withLock {
                try k.db.run("UPDATE variant SET kind = 'mkv', tech = '{\"audio\":[],\"container\":\"mkv\",\"subtitles\":[]}' WHERE title = \(n)")
                try k.db.run("UPDATE meta SET value = '1' WHERE key = '\(Catalog.doubleTechMeta)'")
            }
            k.forget()
            let before = try version()
            #expect(try k.foreignTechFollowUp() == [n])
            #expect(try kind() == ["iso"])
            #expect(try tech().first?.container == .iso)
            #expect(try version() != before)
            #expect(try k.db.meta(Catalog.doubleTechMeta) == "2")
            #expect(try k.foreignTechFollowUp().isEmpty)
            // The disc image's own title keeps its tech
            let own = try #require(try OrphanedTests.title(k).first { $0.title.lowercased().contains("pazifik") })
            #expect(try k.variants(title: try #require(AccessGrant.number(own.id, prefix: "tit-")), reachable: k.reachability())?.count == 1)
        }
    }
}
