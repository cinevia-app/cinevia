import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Orphaned sidecars (brief 14 step 2): disc image gone, sidecar still there. The catalog keeps the titles
/// (`available: false`, `disc_image_missing`), `cleanup` moves the sidecars to `.orphaned/`, unless
/// progress or a watchlist item is attached to a title; when the disc image returns, the sidecar applies again.
@Suite("Orphaned sidecars", .serialized, .timeLimit(.minutes(3)))
struct OrphanedTests {
    typealias H = HTTPTests

    static func title(_ k: Catalog) throws -> [TitleSummary] {
        try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 100, fromPoint: 0, reachable: k.reachability()).items
    }

    @Test func recordCleanUpRetrieve() async throws {
        try await withTempDirectory { v in
            let q = v + "/library", method = v + "/elsewhere"
            try writeFile(q + "/Alpha (2001).iso", [1, 2, 3])
            try writeFile(q + "/Beta (2002).iso", [4, 5, 6, 7])
            try writeFile(q + "/Gamma (2003).mkv", [8])
            try FileManager.default.createDirectory(atPath: method, withIntermediateDirectories: true)
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            let alpha = try ExportTests.number(k, "alpha"), beta = try ExportTests.number(k, "beta")
            // sidecars as after a match
            let written: [Int] = [k.sidecarsWrite(title: alpha), k.sidecarsWrite(title: beta)]
            #expect(written == [1, 1])
            // tech as with real DVDs (the dummies have no readable IFO)
            let mpeg2 = #"{"container":"iso","video":{"codec":"mpeg2"},"duration":5400}"#
            try k.db.run("UPDATE variant SET kind = 'iso', tech = '\(mpeg2)' WHERE place IN (SELECT id FROM file WHERE path LIKE '%.iso')")
            k.forget()
            // Beta is on a watchlist
            try k.db.run("INSERT INTO list_item (list, account, title, added) VALUES ('watchlist', 'tok-1', \(beta), 1)")

            // owner rearranges: both disc images gone, sidecars stay
            try FileManager.default.moveItem(atPath: q + "/Alpha (2001).iso", toPath: method + "/Alpha (2001).iso")
            try FileManager.default.moveItem(atPath: q + "/Beta (2002).iso", toPath: method + "/Beta (2002).iso")
            let e = try await k.ingest(sources)
            #expect(e.missing == 2 && e.removed == 0 && e.titleRemoved == 0, "\(e)")
            var t = try Self.title(k)
            #expect(t.count == 3)
            for id in [alpha, beta] {
                let x = try #require(t.first { $0.id == Catalog.titleId(id) })
                #expect(!x.available && x.availableReason == "disc_image_missing" && x.conversion == nil, "\(x)")
            }
            #expect(t.first { $0.title.hasPrefix("Gamma") }?.availableReason == nil)
            #expect(try k.sourcesInfo().first?.files == 1)
            // a second scan changes nothing (missing stays, no new "missing")
            #expect(try await k.ingest(sources).missing == 0)

            let source = try #require(k.source("qu-library"))
            let info = try k.orphanedInfo(source)
            #expect(info.map(\.path) == ["Alpha (2001).iso", "Beta (2002).iso"], "\(info)")
            #expect(info.allSatisfy { $0.missingSince != nil && $0.title.count == 1 && $0.title[0].inCatalog })
            #expect(info[1].title[0].attached == ["watchlist"] && info[0].title[0].attached == nil)

            // enqueue: both titles are listed per title under skipped
            let one = try await k.enqueue(Enqueue(probe: true), now: 1_800_000_000)
            #expect(one.possible == 0)
            let missing = (one.skipped ?? []).filter { $0.reasonCode == "skipped_disc_image_missing" }
            #expect(Set(missing.compactMap(\.titleId)) == [Catalog.titleId(alpha), Catalog.titleId(beta)] && missing.allSatisfy { $0.path == nil },
                    "\(one.skipped ?? [])")

            // probe: counts, changes nothing
            let probe = try k.cleanup(source, probe: true)
            #expect(probe.moved == ["Alpha (2001).iso"] && probe.titleRemoved == [Catalog.titleId(alpha)], "\(probe)")
            #expect(probe.remains.map(\.path) == ["Beta (2002).iso"] && probe.remains.first?.reasonCode == "cleanup_attached")
            #expect(probe.messageCode == "cleanup_dry_run")
            #expect(FileManager.default.fileExists(atPath: q + "/Alpha (2001).iso" + WireProtocol.sidecarSuffix))
            #expect(try Self.title(k).count == 3)

            let a = try k.cleanup(source, probe: false)
            #expect(a.moved == ["Alpha (2001).iso"] && a.titleRemoved == [Catalog.titleId(alpha)] && a.failure == nil, "\(a)")
            let orphaned = q + "/.orphaned/Alpha (2001).iso" + WireProtocol.sidecarSuffix
            #expect(FileManager.default.fileExists(atPath: orphaned))
            #expect(!FileManager.default.fileExists(atPath: q + "/Alpha (2001).iso" + WireProtocol.sidecarSuffix))
            #expect(FileManager.default.fileExists(atPath: q + "/Beta (2002).iso" + WireProtocol.sidecarSuffix))
            t = try Self.title(k)
            #expect(t.count == 2 && !t.contains { $0.id == Catalog.titleId(alpha) })
            #expect(try k.orphanedInfo(source).map(\.path) == ["Beta (2002).iso"])
            // .orphaned/ is not scanned
            let after = try await k.ingest(sources)
            #expect(after.new == 0 && after.total == 1 && after.missing == 0, "\(after)")

            // Alpha returns: the sidecar from .orphaned/ applies (title from the sidecar, not from the file name)
            var sc = try #require(try SidecarPerFile.readFile(for: q + "/.orphaned/Alpha (2001).iso"))
            sc.title[0].identity.title = "Alpha Real"
            try sc.writeFile(for: q + "/.orphaned/Alpha (2001).iso")
            try FileManager.default.moveItem(atPath: method + "/Alpha (2001).iso", toPath: q + "/Alpha (2001).iso")
            _ = try await k.ingest(sources)
            #expect(FileManager.default.fileExists(atPath: q + "/Alpha (2001).iso" + WireProtocol.sidecarSuffix))
            #expect(!FileManager.default.fileExists(atPath: orphaned))
            t = try Self.title(k)
            #expect(t.contains { $0.title == "Alpha Real" && $0.available }, "\(t.map(\.title))")

            // Beta returns: the same title, available again, watchlist still there
            try FileManager.default.moveItem(atPath: method + "/Beta (2002).iso", toPath: q + "/Beta (2002).iso")
            let back = try await k.ingest(sources)
            #expect(back.againPresent == 1 && back.missing == 0, "\(back)")
            let b = try #require(try Self.title(k).first { $0.id == Catalog.titleId(beta) })
            #expect(b.available && b.availableReason == nil)
            #expect(try k.db.texts("SELECT COUNT(*) FROM list_item WHERE title = ?", String(beta)).first == "1")
            #expect(try k.orphanedInfo(source).isEmpty)
        }
    }

    /// A sidecar in `.orphaned/` with a different size stays there (a different file with the same name).
    /// `.orphaned` as a link to a folder outside the source: cleanup does not write outside.
    @Test func orphanedAsLinkRefused() async throws {
        try await withTempDirectory { v in
            let q = v + "/library", outside = v + "/outside"
            try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: q + "/" + Catalog.orphanedFolder, withDestinationPath: outside)
            #expect(throws: PosixError.self) { try Catalog.folderChain(q, Catalog.orphanedFolder + "/Movies/Alpha.iso") }
            #expect(Posix.items(outside).isEmpty)
            // without link as before
            try FileManager.default.removeItem(atPath: q + "/" + Catalog.orphanedFolder)
            try Catalog.folderChain(q, Catalog.orphanedFolder + "/Movies/Alpha.iso")
            #expect(Posix.info(q + "/" + Catalog.orphanedFolder + "/Movies")?.isDirectory == true)
        }
    }

    @Test func retrieveOnlyOnSameSize() async throws {
        try await withTempDirectory { v in
            let q = v + "/q"
            try writeFile(q + "/Delta (2004).iso", [1, 2, 3])
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            #expect(k.sidecarsWrite(title: try ExportTests.number(k, "delta")) == 1)
            try FileManager.default.removeItem(atPath: q + "/Delta (2004).iso")
            _ = try await k.ingest(sources)
            let source = try #require(k.source("qu-q"))
            #expect(try k.cleanup(source, probe: false).moved == ["Delta (2004).iso"])
            try writeFile(q + "/Subfolder/Delta (2004).iso", [9, 9, 9, 9, 9])
            _ = try await k.ingest(sources)
            #expect(FileManager.default.fileExists(atPath: q + "/.orphaned/Delta (2004).iso" + WireProtocol.sidecarSuffix))
            // same name in another folder and same size: returns there
            try? FileManager.default.removeItem(atPath: q + "/Subfolder/Delta (2004).iso" + WireProtocol.sidecarSuffix)
            try FileManager.default.removeItem(atPath: q + "/Subfolder/Delta (2004).iso")
            _ = try await k.ingest(sources)
            try writeFile(q + "/Subfolder/Delta (2004).iso", [1, 2, 3])
            _ = try await k.ingest(sources)
            #expect(!FileManager.default.fileExists(atPath: q + "/.orphaned/Delta (2004).iso" + WireProtocol.sidecarSuffix))
            #expect(FileManager.default.fileExists(atPath: q + "/Subfolder/Delta (2004).iso" + WireProtocol.sidecarSuffix))
        }
    }

    /// Over HTTP: `GET /sources/{id}` with `orphaned_sidecars`, `cleanup` needs `maintain`;
    /// stream, chapters, content, subtitles and HLS of a missing file return 404 `file_missing`.
    @Test func overHTTP() async throws {
        try await H.withServer(source: { q in try writeFile(q + "/Epsilon (2005).iso", [1, 2, 3]) }) { u in
            let q = u.base + "/source"
            let file = try #require(u.ids["Epsilon (2005).iso"])
            #expect(u.services.catalog.sidecarsWrite(title: try ExportTests.number(u.services.catalog, "epsilon")) == 1)
            try FileManager.default.removeItem(atPath: q + "/Epsilon (2005).iso")
            _ = try await u.services.catalog.ingest(Catalog.sources(off: [q]))
            let s = try await H.curl(u, "/api/v2/files/\(file)/stream")
            #expect(s.status == 404 && String(decoding: s.body, as: UTF8.self).contains("file_missing"), "\(s.status)")
            // chapters and disc image content likewise, not 500 file_unreadable (twentieth run on the Pi, session 23);
            // subtitles and HLS also before the format check, not 406/501 (twenty-second run, session 25)
            for path in ["chapters", "content/", "subtitles/0?format=images", "hls/master.m3u8"] {
                let r = try await H.curl(u, "/api/v2/files/\(file)/\(path)")
                #expect(r.status == 404 && String(decoding: r.body, as: UTF8.self).contains("file_missing"), "\(path): \(r.status) \(String(decoding: r.body, as: UTF8.self))")
            }
            let g = try await H.curl(u, "/api/v2/sources/qu-source")
            #expect(g.status == 200)
            let source = try WireProtocol.decoder.decode(CineviaProtocol.Source.self, from: Data(g.body))
            #expect(source.orphanedSidecars?.map(\.path) == ["Epsilon (2005).iso"] && source.orphanedSidecars?.first?.title.first?.inCatalog == true)
            let list = try await H.curl(u, "/api/v2/sources")
            #expect(!String(decoding: list.body, as: UTF8.self).contains("orphaned_sidecars"))
            let (_, readFile) = try u.services.access.create(name: "read only", permissions: [.read], now: Posix.now)
            #expect(try await H.curl(u, "/api/v2/sources/qu-source/cleanup?probe=1", ["-X", "POST", "-H", "Authorization: Bearer \(readFile)"], register: false).status == 403)
            let p = try await H.curl(u, "/api/v2/sources/qu-source/cleanup?probe=1", ["-X", "POST"])
            let probe = try WireProtocol.decoder.decode(Cleanup.self, from: Data(p.body))
            #expect(p.status == 200 && probe.probe && probe.moved == ["Epsilon (2005).iso"] && probe.titleRemoved.count == 1)
            let a = try await H.curl(u, "/api/v2/sources/qu-source/cleanup", ["-X", "POST"])
            #expect(a.status == 200 && FileManager.default.fileExists(atPath: q + "/.orphaned/Epsilon (2005).iso" + WireProtocol.sidecarSuffix))
            #expect(try await H.curl(u, "/api/v2/sources/qu-unknown/cleanup", ["-X", "POST"]).status == 404)
            #expect(String(decoding: try await H.curl(u, "/api/v2/audit").body, as: UTF8.self).contains("cleanup"))
        }
    }
}
