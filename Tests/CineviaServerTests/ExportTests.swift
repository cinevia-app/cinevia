import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Backup and migration: export from one catalog, import into a freshly scanned one with a different
/// source folder (docs/operations.md, backup and migration).
@Suite("Export and import", .serialized, .timeLimit(.minutes(3)))
struct ExportTests {
    typealias H = HTTPTests

    static func number(_ k: Catalog, _ part: String) throws -> Int64 {
        let t = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 100, fromPoint: 0, reachable: [:]).items
        let e = try #require(t.first { $0.title.lowercased().contains(part) }, "\(part) not in \(t.map(\.title))")
        return try #require(AccessGrant.number(e.id, prefix: "tit-"))
    }

    static func variant(_ k: Catalog, _ title: Int64) throws -> Int64 {
        let f = try #require(try k.variants(title: title, reachable: [:])?.first)
        return try #require(AccessGrant.number(f.id, prefix: "dat-"))
    }

    /// Source with three movies; in the second folder "Heat" is at a different path (folder renamed).
    static func source(_ q: String, heatFolder: String) throws {
        try writeFile(q + "/Blade Runner (1982).mkv", [1, 2, 3])
        try writeFile(q + "/Arrival (2016).mkv", [4, 5])
        try writeFile(q + "/\(heatFolder)/Heat (1995).mkv", [6, 7, 8, 9])
    }

    /// Old catalog with everything the export should carry.
    static func oldCatalog(_ v: String) async throws -> (Catalog, AccessGrant, secret: String) {
        let q = v + "/old/movies"
        try source(q, heatFolder: "crime")
        let k = try Catalog(path: v + "/old/catalog.sqlite")
        try await k.ingest(Catalog.sources(off: [q]))
        let access = try AccessGrant(path: v + "/old/access.sqlite")
        let g = try access.deviceCreate(name: "Living room", kind: "tv", platform: "tvos", client: "Test", now: 1_700_000_000)
        let (_, secret) = try access.create(name: "TV", permissions: [.read, .play], device: g.number, now: 1_700_000_000)

        let blade = try number(k, "blade"), arrival = try number(k, "arrival"), heat = try number(k, "heat")
        // Second profile with age rating and PIN; the device uses it
        guard case let .ok(children) = try k.profileCreate(ProfileCreation(name: "Kids", color: "#33AA55", fsk: 16, pin: "1234"), now: 1_700_000_050) else {
            Issue.record("profile not created"); return (k, access, secret)
        }
        try access.profileChoose(device: g.number, children.number)
        guard case .changed = try k.identityChange(arrival, IdentityChange(tmdbId: .set(329865), title: "Arrival",
                                                                                     year: .set(2016), status: .confirmed),
                                                         ifEqual: nil, from: "test", now: 1_700_000_100) else {
            Issue.record("identity not set"); return (k, access, secret)
        }
        _ = try k.progressSet(title: blade, profile: try k.effectiveProfile(nil).number, ProgressMessage(position: 1234.5, duration: 7000, changedAt: "2026-11-01T20:00:00Z"),
                                    changed: 1_762_027_200, variant: try variant(k, blade), device: g.number)
        _ = try k.progressSet(title: heat, profile: children.number, ProgressMessage(position: 0, watched: true, changedAt: "2026-11-02T20:00:00Z"),
                                    changed: 1_762_113_600, variant: nil, device: nil)
        _ = try k.offsetSet(variant: try variant(k, heat), profile: try k.effectiveProfile(nil).number, OffsetMessage(audioMs: -120, subtitleMs: 400), now: 1_762_000_000, device: g.number)
        _ = try k.listAdd("watchlist", account: children.account, title: arrival, now: 1_762_000_500)
        let report = try WireProtocol.decoder.decode(CheckReport.self, from: Data(CheckReportHTTPTests.text(Catalog.fileId(try variant(k, blade))).utf8))
        guard case .new = try k.checkReportReport(blade, report) else { Issue.record("check report not reported"); return (k, access, secret) }
        guard case .separated = try k.duplicatesDecide([blade, heat], consolidate: false) else { Issue.record("not separated"); return (k, access, secret) }
        return (k, access, secret)
    }

    @Test func forthAndBack() async throws {
        try await withTempDirectory { v in
            let (old, oldAccess, secret) = try await Self.oldCatalog(v)
            let e = try old.export(access: try oldAccess.export(), now: 1_762_200_000)
            #expect(e.title.count == 3 && e.separated.count == 1 && e.version == 4 && e.jobs == [])
            #expect(e.profiles?.map(\.name) == ["Familie", "Kids"] && e.access?.devices.first?.profile == e.profiles?.last?.nr)
            #expect(e.profiles?.last?.pin?.contains("1234") == false)
            #expect(e.access?.tokens.count == 1 && e.access?.devices.count == 1 && e.access?.serverId == oldAccess.serverId)
            // text there and back, stable
            let text = try e.text()
            #expect(try CatalogExport.off(text) == e)
            #expect(try old.export(access: try oldAccess.export(), now: 1_762_200_000).text() == text)
            #expect(!text.contains(secret))

            // New machine: different source folder, Heat in the renamed subfolder
            let q = v + "/new/media"
            try Self.source(q, heatFolder: "thriller")
            // a new movie the export does not know
            try writeFile(q + "/Dune (2021).mkv", [10])
            let new = try Catalog(path: v + "/new/catalog.sqlite")
            try await new.ingest(Catalog.sources(off: [q]))
            let access = try AccessGrant(path: v + "/new/access.sqlite")

            // probe writes nothing
            let probe = try new.importCatalog(e, probe: true, now: 1_762_300_000)
            #expect(probe.probe && probe.recognized == 3 && probe.progressUpdates == 2)
            #expect(try new.progress(title: try Self.number(new, "blade"), profile: try new.effectiveProfile(nil).number) == nil)
            #expect(try access.importCatalog(e.access!, probe: true) == (1, 1))
            #expect(try access.tokens().isEmpty)

            // A profile of the new server with the name from the file is reused; there is none here
            let r = try new.importCatalog(e, withDevices: true, now: 1_762_300_000)
            #expect(r.recognized == 3 && r.overName == 1 && r.notFound.isEmpty, "\(r.lines)")
            #expect(r.identities == 1 && r.progressUpdates == 2 && r.offsets == 1 && r.checkReports == 1 && r.separated == 1)
            #expect(r.list == 1 && r.profiles == 2)
            let z = try access.importCatalog(e.access!, profiles: r.profileNumbers)
            #expect(z == (1, 1))
            let children = try #require(try new.profiles().first { $0.name == "Kids" })
            let pin = try #require(children.pin)
            #expect(children.fsk == 16 && children.color == "#33AA55" && Catalog.pinMatches("1234", pin))
            #expect(try access.profileNumber(device: 1) == children.number)

            let blade = try Self.number(new, "blade"), arrival = try Self.number(new, "arrival"), heat = try Self.number(new, "heat")
            let (i, _) = try #require(try new.identity(arrival))
            #expect(try new.listItem("watchlist", account: children.account, title: arrival)?.addedAt == TimeFormat.iso(1_762_000_500))
            #expect(i.status == .confirmed && i.tmdbId == 329865 && i.locked)
            let bladeVariant = Catalog.fileId(try Self.variant(new, blade))
            let f = try #require(try new.progress(title: blade, profile: try new.effectiveProfile(nil).number))
            #expect(f.position == 1234.5 && f.fileId == bladeVariant && f.deviceId != nil)
            #expect(try new.progress(title: heat, profile: children.number)?.watched == true)
            #expect(try new.progress(title: heat, profile: try new.effectiveProfile(nil).number) == nil)
            let vs = try #require(try new.offset(variant: try Self.variant(new, heat), profile: try new.effectiveProfile(nil).number))
            #expect(vs.audioMs == -120 && vs.subtitleMs == 400 && vs.deviceId == "ger-1")
            let pb = try #require(try new.checkReports(blade)?.first)
            #expect(pb.fileId == bladeVariant && pb.titleId == Catalog.titleId(blade))
            #expect(try new.separatePairs() == [Catalog.Pair(blade, heat)])

            // tokens stay valid, the server ID moves along (after the restart)
            #expect(try access.check(secret, now: Posix.now)?.name == "TV")
            #expect(try AccessGrant(path: v + "/new/access.sqlite").serverId == oldAccess.serverId)
            // a second time into the access database: rejected
            #expect(throws: ImportError.self) { try access.importCatalog(e.access!) }

            // a second import no longer changes the identity (equal), progress stays
            let r2 = try new.importCatalog(e, now: 1_762_400_000)
            #expect(r2.identities == 0 && r2.recognized == 3)
            #expect(try new.profiles().count == 2)
        }
    }

    /// Version 1 (before profiles): progress, offset and lists end up in the default profile.
    @Test func versionOne() async throws {
        try await withTempDirectory { v in
            let (old, _, _) = try await Self.oldCatalog(v)
            var e = try old.export(now: 1_762_200_000)
            e.version = 1
            e.profiles = nil
            for i in e.title.indices {
                e.title[i].progress = e.title[i].progressUpdates?.first.map { var f = $0; f.profile = nil; return f }
                e.title[i].progressUpdates = nil
                for j in e.title[i].offset.indices { e.title[i].offset[j].profile = nil }
                for j in (e.title[i].list ?? []).indices { e.title[i].list![j].account = "ger-1" }
            }
            let text = try e.text()
            #expect(!text.contains("progressUpdates") && !text.contains("\"profiles\""))
            let q = v + "/new/media"
            try Self.source(q, heatFolder: "crime")
            let new = try Catalog(path: v + "/new/catalog.sqlite")
            try await new.ingest(Catalog.sources(off: [q]))
            let r = try new.importCatalog(try CatalogExport.off(text), now: 1_762_300_000)
            #expect(r.progressUpdates == 2 && r.offsets == 1 && r.list == 1 && r.profiles == 0)
            let std = try new.effectiveProfile(nil)
            #expect(try new.profiles().count == 1)
            #expect(try new.progress(title: try Self.number(new, "heat"), profile: std.number)?.watched == true)
            #expect(try new.listTitle("watchlist", account: std.account) == [try Self.number(new, "arrival")])
        }
    }

    /// An old title whose files now yield two titles: gets consolidated.
    @Test func consolidate() async throws {
        try await withTempDirectory { v in
            let q = v + "/old"
            try writeFile(q + "/Matrix (1999).mkv", [1])
            try writeFile(q + "/archive/the-matrix/the-matrix.img", [2, 3])
            let old = try Catalog(path: v + "/old.sqlite")
            try await old.ingest(Catalog.sources(off: [q]))
            let title = try old.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            let ids = try title.map { try #require(AccessGrant.number($0.id, prefix: "tit-")) }
            if ids.count == 2 {
                guard case .consolidated = try old.duplicatesDecide(ids, consolidate: true) else { Issue.record("not consolidated"); return }
            }
            let e = try old.export()
            #expect(e.title.count == 1 && e.title.first?.places.count == 2)

            let new = try Catalog(path: v + "/new.sqlite")
            try await new.ingest(Catalog.sources(off: [q]))
            let before = try new.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).total
            let r = try new.importCatalog(e)
            #expect(r.consolidated == (before == 2 ? 1 : 0), "\(r.lines)")
            #expect(try new.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).total == 1)
        }
    }

    /// Version 3: after the import the variant from the converter is attached to the title again (a fresh
    /// scan makes `.conversions/` a separate title), the jobs come along; a
    /// running one waits again, a second import creates no duplicates.
    @Test func conversionAndJobs() async throws {
        try await withTempDirectory { v in
            func source(_ q: String) throws {
                try writeFile(q + "/Film (2020).mkv", [1, 2, 3])
                try writeFile(q + "/.conversions/Film (2020) [converted].mkv", [4, 5, 6, 7])
            }
            /// Variants: number, title, path, role, derived_from, label
            func variants(_ k: Catalog) throws -> [(id: Int64, title: Int64, path: String, role: String, from: Int64?, label: String?)] {
                let s = try k.db.instruction("SELECT f.id, f.title, d.path, f.role, f.derived_from, f.label FROM variant f JOIN file d ON d.id = f.place ORDER BY d.path")
                var r: [(Int64, Int64, String, String, Int64?, String?)] = []
                while try s.line() { r.append((s.number(0), s.number(1), s.text(2), s.text(3), s.numberOrNil(4), s.textOrNil(5))) }
                return r
            }
            func jobs(_ k: Catalog) throws -> [(status: String, title: Int64?, variant: Int64?, result: Int64?, creation: String)] {
                let s = try k.db.instruction("SELECT status, title, variant, result, creation FROM job ORDER BY id")
                var r: [(String, Int64?, Int64?, Int64?, String)] = []
                while try s.line() { r.append((s.text(0), s.numberOrNil(1), s.numberOrNil(2), s.numberOrNil(3), s.text(4))) }
                return r
            }
            let qa = v + "/old/movies"
            try source(qa)
            let old = try Catalog(path: v + "/old/catalog.sqlite")
            try await old.ingest(Catalog.sources(off: [qa]))
            // State after an accepted result (without converter): variant attached to the original's title
            let fa = try variants(old)
            #expect(fa.count == 2 && fa[0].path.hasPrefix(".conversions/") && fa[0].role == "conversion")
            let (abl, orig) = (fa[0], fa[1])
            try old.db.run("UPDATE variant SET title = \(orig.title), derived_from = \(orig.id), label = 'converted' WHERE id = \(abl.id)")
            try old.db.run("DELETE FROM title WHERE id = \(abl.title)")
            let creation = #"{"kind":"convert_video","title_id":"tit-\#(orig.title)","file_id":"dat-\#(orig.id)","parameter":{"crf":18}}"#
            try old.db.run("""
                INSERT INTO job (kind, status, title, variant, creation, progress, message, created, started, finished, editor, result)
                VALUES ('convert_video', 'done', \(orig.title), \(orig.id), '\(creation)', 1, 'Result accepted', 1700000000, 1700000100, 1700000900, 'pi', \(abl.id)),
                       ('smooth', 'running', \(orig.title), \(orig.id), '{"kind":"smooth"}', 0.4, '40 %', 1700001000, 1700001100, NULL, 'mac', NULL)
                """)
            old.forget()
            let e = try old.export(now: 1_762_200_000)
            #expect(e.version == 4 && e.title.count == 1 && e.jobs?.count == 2)
            #expect(e.title.first?.derivations == [.init(place: .init(path: abl.path, playlist: "", size: 4, source: "qu-movies"),
                                                         from: .init(path: "Film (2020).mkv", playlist: "", size: 3, source: "qu-movies"),
                                                         role: "conversion", label: "converted")])
            #expect(try CatalogExport.off(try e.text()) == e)

            // New machine: the scan makes the converted file a separate title
            let qn = v + "/new/media"
            try source(qn)
            let new = try Catalog(path: v + "/new/catalog.sqlite")
            try await new.ingest(Catalog.sources(off: [qn]))
            let before = try variants(new)
            #expect(Set(before.map(\.title)).count == 2)
            let probe = try new.importCatalog(e, probe: true)
            #expect(try probe.derivations == 1 && probe.jobs == 2 && Set(variants(new).map(\.title)).count == 2)

            let r = try new.importCatalog(e)
            #expect(r.derivations == 1 && r.jobs == 2 && r.notFound.isEmpty, "\(r.lines)")
            let fn = try variants(new)
            let (nAbl, nOrig) = (fn[0], fn[1])
            #expect(nAbl.title == nOrig.title && nAbl.from == nOrig.id && nAbl.label == "converted" && nAbl.role == "conversion")
            #expect(try new.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).total == 1)
            let d = try #require(try new.variants(title: nOrig.title, reachable: [:])?.first { $0.role == .conversion })
            #expect(d.derivedFrom == Catalog.fileId(nOrig.id) && d.label == "converted")
            let au = try jobs(new)
            #expect(au.map(\.status) == ["done", "waiting"])
            #expect(au.allSatisfy { $0.title == nOrig.title && $0.variant == nOrig.id })
            #expect(au[0].result == nAbl.id && au[1].result == nil)
            #expect(au[0].creation.contains("\"title_id\":\"\(Catalog.titleId(nOrig.title))\"") && au[0].creation.contains("crf"))
            let waiting = try #require(try new.job(2))
            #expect(waiting.status == .waiting && waiting.editor == nil && waiting.messageCode == "waiting_on_converter")

            // second import: no duplicates
            let r2 = try new.importCatalog(e)
            #expect(try r2.jobs == 0 && r2.derivations == 1 && jobs(new).count == 2)
        }
    }

    /// Result of `convert_video` next to the disc image (not in `.conversions/`), like Running Man
    /// on the Pi (`dat-1025`). The export lists the variant under `title[].derivations`, not at the top of the
    /// file (owner's finding 10.11.2026: looked at the top and found nothing).
    @Test func resultBesideTheDiscImage() async throws {
        try await withTempDirectory { v in
            func source(_ q: String) throws {
                try writeFile(q + "/Running Man (1987).mkv", [1, 2, 3])
                try writeFile(q + "/Running Man (1987).title-20.h264.mkv", [4, 5])
            }
            func variants(_ k: Catalog) throws -> [String: (id: Int64, title: Int64, role: String, from: Int64?, label: String?)] {
                let s = try k.db.instruction("SELECT f.id, f.title, d.path, f.role, f.derived_from, f.label FROM variant f JOIN file d ON d.id = f.place")
                var r: [String: (Int64, Int64, String, Int64?, String?)] = [:]
                while try s.line() { r[s.text(2)] = (s.number(0), s.number(1), s.text(3), s.numberOrNil(4), s.textOrNil(5)) }
                return r
            }
            let (pOrig, pAbl) = ("Running Man (1987).mkv", "Running Man (1987).title-20.h264.mkv")
            let qa = v + "/old/library"
            try source(qa)
            let old = try Catalog(path: v + "/old/catalog.sqlite")
            try await old.ingest(Catalog.sources(off: [qa]))
            let fa = try variants(old)
            let orig = try #require(fa[pOrig]), abl = try #require(fa[pAbl])
            // State after the accepted result (as on the Pi): role conversion on the original's title
            try old.db.run("UPDATE variant SET title = \(orig.title), role = 'conversion', derived_from = \(orig.id), label = 'converted' WHERE id = \(abl.id)")
            if abl.title != orig.title { try old.db.run("DELETE FROM title WHERE id = \(abl.title)") }
            old.forget()
            let e = try old.export(now: 1_762_200_000)
            #expect(e.summary == "1 titles, 1 variants from the converter, 0 jobs")
            #expect(e.title.first?.places.map(\.path) == [pOrig])
            #expect(e.title.first?.derivations?.map(\.place.path) == [pAbl] && e.title.first?.derivations?.first?.from?.path == pOrig)
            // In the file: under title[].derivations, no key at the top
            let json = try #require(try JSONSerialization.jsonObject(with: Data(e.text().utf8)) as? [String: Any])
            #expect(json["derivations"] == nil)
            let t0 = try #require((json["title"] as? [[String: Any]])?.first)
            #expect((t0["derivations"] as? [[String: Any]])?.count == 1)

            // New machine: freshly scanned, the file is an original; the import restores role and link
            let qn = v + "/new/movies"
            try source(qn)
            let new = try Catalog(path: v + "/new/catalog.sqlite")
            try await new.ingest(Catalog.sources(off: [qn]))
            let r = try new.importCatalog(e)
            #expect(r.derivations == 1 && r.notFound.isEmpty, "\(r.lines)")
            let fn = try variants(new)
            let nOrig = try #require(fn[pOrig]), nAbl = try #require(fn[pAbl])
            #expect(nAbl.title == nOrig.title && nAbl.role == "conversion" && nAbl.from == nOrig.id && nAbl.label == "converted")
            #expect(try new.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).total == 1)
            #expect(try new.export().derivationsCount == 1)
        }
    }

    @Test func foreignFile() {
        #expect(throws: ImportError.self) { try CatalogExport.off(#"{"title": []}"#) }
        #expect(throws: ImportError.self) { try CatalogExport.off("<html>") }
    }

    @Test func overHTTP() async throws {
        try await H.withServer { u in
            let a = try await H.curl(u, "/api/v2/export")
            #expect(a.status == 200)
            #expect(a.header["content-disposition"]?.hasPrefix("attachment; filename=") == true)
            let e = try CatalogExport.off(String(decoding: a.body, as: UTF8.self))
            #expect(e.title.count >= 2 && e.access == nil)
            // client view from the protocol (CatalogExport schema)
            let d = try WireProtocol.decoder.decode(ExportFile.self, from: Data(a.body))
            #expect(d.format == "filmhort-export" && d.version == CatalogExport.currentVersion && d.title.count == e.title.count)   // language-check: german-data
            let b = try await H.curl(u, "/api/v2/export?tokens=true")
            #expect(try CatalogExport.off(String(decoding: b.body, as: UTF8.self)).access?.tokens.count == 1)
            #expect(try await H.curl(u, "/api/v2/export?tokens=yes").status == 400)
            // only with manage
            let (_, readFile) = try u.services.access.create(name: "read only", permissions: [.read], now: Posix.now)
            #expect(try await H.curl(u, "/api/v2/export", ["-H", "Authorization: Bearer \(readFile)"], register: false).status == 403)
        }
    }
}
