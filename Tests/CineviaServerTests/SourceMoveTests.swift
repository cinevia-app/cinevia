import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// One source onto a second server (brief 15 step 2): partial export `?source=`, import with
/// `--source-from qu-old=/path/new`. Two catalogs represent two servers; the disc images are dummies
/// whose header cannot be read: if the tech arrives at the target, it comes from the export.
@Suite("Source onto a second server", .serialized, .timeLimit(.minutes(3)))
struct SourceMoveTests {
    typealias H = HTTPTests

    static func variants(_ k: Catalog) throws -> [(id: Int64, title: Int64, path: String, role: String, from: Int64?, tech: String)] {
        try k.db.withLock {
            let s = try k.db.instruction("SELECT f.id, f.title, d.path, f.role, f.derived_from, f.tech FROM variant f JOIN file d ON d.id = f.place ORDER BY d.path")
            var r: [(Int64, Int64, String, String, Int64?, String)] = []
            while try s.line() { r.append((s.number(0), s.number(1), s.text(2), s.text(3), s.numberOrNil(4), s.text(5))) }
            return r
        }
    }

    @Test func partialExportAndImportWithMatch() async throws {
        try await withTempDirectory { v in
            // Server A (Pi): library with Alpha (disc image, converted) and Beta, archive with Gamma
            let med = v + "/a/library", arch = v + "/a/archive", transit = v + "/in-transit"
            try writeFile(med + "/DVD/Alpha (2001).iso", MoveTests.large(1))
            try writeFile(med + "/.conversions/DVD/Alpha (2001).title-1.mkv", [4, 5, 6, 7])
            try writeFile(med + "/Beta (2002).mkv", [8, 9])
            try writeFile(arch + "/Gamma (2003).mkv", [1, 1, 1])
            let a = try Catalog(path: v + "/a.sqlite")
            let qa = Catalog.sources(off: [med, arch])
            try await a.ingest(qa)
            var fa = try Self.variants(a)
            let orig = try #require(fa.first { $0.path == "DVD/Alpha (2001).iso" })
            let abl = try #require(fa.first { $0.path.hasPrefix(".conversions/") })
            let alpha = orig.title
            let tech = #"{"container":"iso","video":{"codec":"mpeg2","width":720,"height":576,"frame_rate":25,"hdr":[]},"audio":[],"subtitles":[],"duration":5400,"chapter_count":12}"#
            var i = Identity(title: "Alpha", year: 2001, status: .confirmed, evidence: [], origin: .user)
            i.wikidataId = "Q4711"
            let snapshot = Catalog.lookupStatus(Lookup.request(i, kind: .movie, duration: 5400), tmdb: false)
            try a.db.run("""
                UPDATE variant SET kind = 'iso', tech = '\(tech)' WHERE id = \(orig.id);
                UPDATE variant SET title = \(alpha), derived_from = \(orig.id), label = 'converted' WHERE id = \(abl.id);
                DELETE FROM title WHERE id = \(abl.title) AND id <> \(alpha);
                UPDATE title SET identity = '\(try Catalog.json(i))' WHERE id = \(alpha);
                INSERT INTO progress (title, profile, variant, position, duration, watched, changed) VALUES (\(alpha), 1, \(orig.id), 600, 5400, 0, 1);
                INSERT INTO list_item (list, account, title, added) VALUES ('watchlist', 'pro-1', \(alpha), 1);
                INSERT INTO lookup (title, snapshot, candidates, poster, checked, backdrop) VALUES (\(alpha), '\(snapshot)', '[]', 'https://image.example/a.jpg', 7, NULL);
                INSERT INTO metadata (title, snapshot, data, fetched) VALUES (\(alpha), 'm1', '{"genres":["Drama"]}', 8);
                INSERT INTO series_lookup (series, snapshot, candidate, poster, checked, backdrop) VALUES ('wd:Q99', 's1', NULL, NULL, 9, NULL);
                """)
            a.forget()
            #expect(a.sidecarsWrite(title: alpha) >= 1)
            // The owner takes Alpha to Lakeside, the sidecar stays behind on the Pi (disc_image_missing)
            try FileManager.default.createDirectory(atPath: transit, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: med + "/DVD/Alpha (2001).iso", toPath: transit + "/Alpha (2001).iso")
            #expect(try await a.ingest(qa).missing == 1)

            let e = try a.export(source: try #require(a.source("qu-library")))
            #expect(e.version == 4 && e.source == "qu-library")
            #expect(Set(e.title.map(\.identity.title)) == ["Alpha", "Beta"], "\(e.title.map(\.identity.title))")
            let ta = try #require(e.title.first { $0.nr == alpha })
            #expect(ta.places.map(\.source) == ["qu-library"] && ta.variants?.count == 2)
            #expect(ta.variants?.first { $0.role == "original" }?.tech.duration == 5400)
            #expect(ta.variants?.first { $0.role == "original" }?.header == Catalog.headerChecksum(transit + "/Alpha (2001).iso"))
            #expect(ta.lookup?.poster == "https://image.example/a.jpg" && ta.metadata?.snapshot == "m1")
            #expect(e.seriesLookup?.map(\.series) == ["wd:Q99"])
            // full: Gamma too
            #expect(try a.export().title.contains { $0.identity.title.hasPrefix("Gamma") })

            // Server B (Lakeside): one source, the Pi files under from-pi/, their conversion in .conversions/from-pi/
            let movies = v + "/b/movies"
            try writeFile(movies + "/Delta (2004).mkv", [3, 3])
            try FileManager.default.createDirectory(atPath: movies + "/from-pi/DVD", withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: transit + "/Alpha (2001).iso", toPath: movies + "/from-pi/DVD/Alpha (2001).iso")
            try FileManager.default.copyItem(atPath: med + "/Beta (2002).mkv", toPath: movies + "/from-pi/Beta (2002).mkv")
            try writeFile(movies + "/.conversions/from-pi/DVD/Alpha (2001).title-1.mkv", [4, 5, 6, 7])
            let b = try Catalog(path: v + "/b.sqlite")
            let qb = Catalog.sources(off: [movies])
            b.sourcesSet(qb)
            let match = ["qu-library": movies + "/from-pi"]
            #expect(b.defaultsSet(e, match: match) == 3)
            let one = try await b.ingest(qb)
            #expect(one.total == 4, "\(one)")
            let r = try b.importCatalog(e, match: match)
            #expect(r.recognized == 2 && r.overName == 0 && r.notFound.isEmpty, "\(r.lines)")
            #expect(!r.withProgress && r.progressUpdates == 0 && r.list == 0)
            #expect(r.lookups == 1 && r.metadata == 1 && r.series == 1 && r.derivations == 1, "\(r.lines)")
            let newAlpha = try ExportTests.number(b, "alpha")
            let (ib, _, _) = try #require(try b.titleRaw(newAlpha))
            #expect(ib.status == .confirmed && ib.wikidataId == "Q4711")
            fa = try Self.variants(b)
            let o = try #require(fa.first { $0.path == "from-pi/DVD/Alpha (2001).iso" })
            #expect(o.title == newAlpha && o.tech.contains("\"duration\":5400") && o.tech.contains("chapter_count"), "\(o.tech)")
            let u = try #require(fa.first { $0.path == ".conversions/from-pi/DVD/Alpha (2001).title-1.mkv" })
            #expect(u.title == newAlpha && u.role == "conversion" && u.from == o.id, "\(u)")
            #expect(try b.db.texts("SELECT header FROM file WHERE path = ?", "from-pi/DVD/Alpha (2001).iso").first == Catalog.headerChecksum(transit + "/Alpha (2001).iso"))
            // Lookup: the same state as computed at the target, so no new request
            #expect(try b.db.texts("SELECT snapshot FROM lookup WHERE title = ?", String(newAlpha)).first
                    == Catalog.lookupStatus(Lookup.request(ib, kind: .movie, duration: 5400), tmdb: false))
            #expect(try b.posterAddress(newAlpha) == "https://image.example/a.jpg")
            #expect(try b.db.texts("SELECT count(*) FROM title WHERE identity LIKE ?", "%Gamma%").first == "0")

            // With progress: a second import brings progress and watchlist, nothing else twice
            let r2 = try b.importCatalog(e, match: match, withProgress: true)
            #expect(r2.progressUpdates == 1 && r2.list == 1 && r2.derivations == 1 && r2.identities == 0, "\(r2.lines)")
            #expect(try b.progress(title: newAlpha, profile: try #require(try b.db.withLock { try b.standardNumberRaw() }))?.position == 600)
        }
    }

    /// Where a place of the export belongs: source of the same name, mapping into a source or a folder
    /// in it (longest match), converter results in `.conversions` of the root; without a source nil.
    @Test func targetPlace() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/k.sqlite")
            k.sourcesSet(Catalog.sources(off: ["/srv/movies", "/srv/movies/series", "/srv/archive"]))
            func o(_ q: String?, _ p: String) -> CatalogExport.Place { .init(path: p, playlist: "", size: 1, source: q) }
            #expect(k.targetPlace(o("qu-archive", "A/b.iso"), match: [:])! == ("/srv/archive", "A/b.iso"))
            #expect(k.targetPlace(o("qu-library", "A/b.iso"), match: [:]) == nil)
            #expect(k.targetPlace(o(nil, "A/b.iso"), match: ["qu-library": "/srv/movies"]) == nil)
            let z = ["qu-library": "/srv/movies/from-pi/", "qu-tv": "/srv/movies/series/pi", "qu-archive": "/srv/movies"]
            #expect(k.targetPlace(o("qu-library", "A/b.iso"), match: z)! == ("/srv/movies", "from-pi/A/b.iso"))
            #expect(k.targetPlace(o("qu-library", ".conversions/A/b.mkv"), match: z)! == ("/srv/movies", ".conversions/from-pi/A/b.mkv"))
            #expect(k.targetPlace(o("qu-tv", "S01/e1.mkv"), match: z)! == ("/srv/movies/series", "pi/S01/e1.mkv"))
            #expect(k.targetPlace(o("qu-archive", "x.mkv"), match: z)! == ("/srv/movies", "x.mkv"))
            #expect(k.targetPlace(o("qu-library", "x.mkv"), match: ["qu-library": "/elsewhere"]) == nil)
        }
    }

    @Test func overHTTP() async throws {
        try await H.withServer { u in
            let a = try await H.curl(u, "/api/v2/export?source=qu-source")
            #expect(a.status == 200)
            let e = try CatalogExport.off(String(decoding: a.body, as: UTF8.self))
            #expect(e.source == "qu-source" && !e.title.isEmpty && e.title.allSatisfy { $0.places.allSatisfy { $0.source == "qu-source" } })
            let n = try await H.curl(u, "/api/v2/export?source=qu-none")
            #expect(n.status == 404 && String(decoding: n.body, as: UTF8.self).contains("source_unknown"))
            let audit = u.services.audit.items(limit: 3)
            #expect(audit.contains { $0.kind == "export" && $0.target == "qu-source" && $0.text.hasPrefix("Partial export qu-source") })
        }
    }
}
