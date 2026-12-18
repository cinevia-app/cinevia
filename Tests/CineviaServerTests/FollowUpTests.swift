import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Follow-up of vanished IDs (brief 57 item 2): titles that left the catalog before the orphan store existed and
/// came back under a new ID get progress, watchlist, offset and confirmation from an older
/// export of the same server (catalog + follow-up). The case from the Pi, 12 to 14 Nov 2026.
@Suite("Follow-up of vanished IDs", .serialized, .timeLimit(.minutes(3)))
struct FollowUpTests {
    /// Catalog with four titles that have something attached; then the export from back then and the detour without the
    /// orphan store: the folders move to a disk that is not a source, the titles vanish, the orphan store is empty (state
    /// before 1d90169), the disk is added as a source. Alpha moves with a sidecar, Gamma and Delta without.
    static func detour(_ v: String) async throws -> (k: Catalog, e: CatalogExport, old: [String: Int64], profile: Int64, children: ProfileLine, sources: [Catalog.Source]) {
        let archive = v + "/raid/archive", raid2 = v + "/raid2/archive"
        try writeFile(archive + "/alpha/Alpha (2001).iso", MoveTests.large(1))
        try writeFile(archive + "/Beta (2002).mkv", [2, 2])
        try writeFile(archive + "/gamma/Gamma (2003).iso", MoveTests.large(3))
        try writeFile(archive + "/delta/Delta (2004).iso", MoveTests.large(4))
        try LinkFolderTests.folder(raid2)
        let k = try Catalog(path: v + "/catalog.sqlite")
        try await k.ingest(Catalog.sources(off: [archive]))
        _ = try await k.headerChecksumsBackfill()
        var old: [String: Int64] = [:]
        for n in ["alpha", "beta", "gamma", "delta"] { old[n] = try ExportTests.number(k, n) }
        let profile = try k.effectiveProfile(nil).number
        guard case let .ok(children) = try k.profileCreate(ProfileCreation(name: "Kids"), now: 1_700_000_050) else { throw CatalogError.sqlite("profile") }
        // Alpha: progress in two profiles, watchlist, offset
        _ = try k.progressSet(title: old["alpha"]!, profile: profile, ProgressMessage(position: 600, duration: 5400, changedAt: "2026-11-01T20:00:00Z"),
                                    changed: 1_762_027_200, variant: try ExportTests.variant(k, old["alpha"]!), device: nil)
        _ = try k.progressSet(title: old["alpha"]!, profile: children.number, ProgressMessage(position: 0, watched: true, changedAt: "2026-11-02T20:00:00Z"),
                                    changed: 1_762_113_600, variant: nil, device: nil)
        _ = try k.listAdd("watchlist", account: children.account, title: old["alpha"]!, now: 1_762_000_500)
        _ = try k.offsetSet(variant: try ExportTests.variant(k, old["alpha"]!), profile: profile, OffsetMessage(audioMs: -120, subtitleMs: 400), now: 1_762_000_000, device: nil)
        // Gamma: confirmed by a person under a different name
        guard case .changed = try k.identityChange(old["gamma"]!, IdentityChange(tmdbId: .set(4711), title: "Gamma, extended cut", status: .confirmed),
                                                         ifEqual: nil, from: "test", now: 1_700_000_100) else { throw CatalogError.sqlite("identity") }
        // Delta: wrong duplicate from back then (only a suggestion under a foreign name), with progress
        guard case .changed = try k.identityChange(old["delta"]!, IdentityChange(title: "Completely different movie", status: .suggestion),
                                                         ifEqual: nil, from: "test", now: 1_700_000_100) else { throw CatalogError.sqlite("identity") }
        _ = try k.progressSet(title: old["delta"]!, profile: profile, ProgressMessage(position: 77, duration: 5400, changedAt: "2026-11-03T20:00:00Z"),
                                    changed: 1_762_200_000, variant: nil, device: nil)
        #expect(k.sidecarsWrite(title: old["alpha"]!) == 1)
        let e = try CatalogExport.off(try k.export(now: 1_762_300_000).text())
        #expect(e.title.first { $0.nr == old["alpha"] }?.variants?.first?.header != nil)

        for n in ["alpha", "gamma", "delta"] { try FileManager.default.moveItem(atPath: archive + "/" + n, toPath: raid2 + "/" + n) }
        for n in ["gamma/Gamma (2003).iso", "delta/Delta (2004).iso"] { try? FileManager.default.removeItem(atPath: raid2 + "/" + n + WireProtocol.sidecarSuffix) }
        #expect(try await k.ingest(Catalog.sources(off: [archive])).titleRemoved == 3)
        try k.db.run("DELETE FROM title_store; DELETE FROM progress_store; DELETE FROM list_store")
        let sources = Catalog.sources(off: [archive, raid2])
        #expect(try await k.ingest(sources).titleNew == 3)
        _ = try await k.headerChecksumsBackfill()
        return (k, e, old, profile, children, sources)
    }

    @Test func progressWatchlistOffsetAndConfirmation() async throws {
        try await withTempDirectory { v in
            let (k, e, old, profile, children, _) = try await Self.detour(v)
            let alpha = try ExportTests.number(k, "alpha"), gamma = try ExportTests.number(k, "gamma"), delta = try ExportTests.number(k, "delta")
            #expect(alpha != old["alpha"] && gamma != old["gamma"] && delta != old["delta"], "new IDs expected")
            #expect(try ExportTests.number(k, "beta") == old["beta"])
            #expect(try k.progress(title: alpha, profile: profile) == nil)

            // dry run: counts, writes nothing
            let probe = try k.idsFollowUp(e, probe: true, now: 1_762_400_000)
            #expect(probe.probe && probe.vanished == 3 && probe.matched == 2 && probe.overName == 0, "\(probe.lines)")
            #expect(probe.progressUpdates == 2 && probe.list == 1 && probe.offsets == 1 && probe.confirmations == 1 && probe.keep == 0, "\(probe.lines)")
            #expect(probe.lines.last == "dry run: nothing written")
            #expect(try k.progress(title: alpha, profile: profile) == nil)
            #expect(try k.listItem("watchlist", account: children.account, title: alpha) == nil)
            #expect(try k.identity(gamma)?.0.status != .confirmed)

            let r = try k.idsFollowUp(e, now: 1_762_400_000)
            #expect(r.vanished == 3 && r.matched == 2 && r.progressUpdates == 2 && r.list == 1 && r.offsets == 1 && r.confirmations == 1, "\(r.lines)")
            #expect(r.transfer.count == 2 && r.transfer[0].hasPrefix("tit-\(old["alpha"]!) (Alpha) -> tit-\(alpha): progress 2, watchlist 1, offset 1"), "\(r.lines)")
            // Alpha: both profiles, watchlist, offset on today's version
            let f = try #require(try k.progress(title: alpha, profile: profile))
            #expect(f.position == 600 && f.duration == 5400 && !f.watched && f.changedAt == TimeFormat.iso(1_762_027_200))
            #expect(try k.progress(title: alpha, profile: children.number)?.watched == true)
            #expect(try k.listItem("watchlist", account: children.account, title: alpha)?.addedAt == TimeFormat.iso(1_762_000_500))
            let vs = try #require(try k.offset(variant: try ExportTests.variant(k, alpha), profile: profile))
            #expect(vs.audioMs == -120 && vs.subtitleMs == 400)
            // Gamma: the person's confirmation applies again, today's ID stays, the sidecar names it
            let (i, _) = try #require(try k.identity(gamma))
            #expect(i.status == .confirmed && i.title == "Gamma, extended cut" && i.tmdbId == 4711 && i.locked)
            let sc = try #require(try SidecarPerFile.readFile(for: v + "/raid2/archive/gamma/Gamma (2003).iso"))
            #expect(sc.title.map(\.titleId) == [Catalog.titleId(gamma)] && sc.title.first?.identity.status == .confirmed)
            // Delta: back then a suggestion under a foreign name; its progress does not go to today's title
            #expect(try k.progress(title: delta, profile: profile) == nil)
            #expect(r.open.count == 1 && r.open[0].contains("Completely different movie") && r.open[0].contains("different name (today tit-\(delta)"), "\(r.open)")
            // Beta was never gone and stays as it is; old IDs do not come back
            #expect(try OrphanedTests.title(k).count == 4)
            #expect(try k.identity(old["alpha"]!) == nil)

            // a second run changes nothing
            let r2 = try k.idsFollowUp(e, now: 1_762_500_000)
            #expect(r2.progressUpdates == 0 && r2.list == 0 && r2.offsets == 0 && r2.confirmations == 0 && r2.keep == 2 && r2.changed.isEmpty, "\(r2.lines)")
            #expect(try k.progress(title: alpha, profile: profile)?.position == 600)
        }
    }

    /// Whoever has kept watching the returned title in the meantime keeps today's state; a profile that no longer
    /// exists (or now has a different name) gets nothing; without a header checksum in the export, file name and size
    /// count; a file with the same name and a different header checksum is not the same.
    @Test func todaysStatusRemainsAndLimits() async throws {
        try await withTempDirectory { v in
            var (k, e, old, profile, children, sources) = try await Self.detour(v)
            let alpha = try ExportTests.number(k, "alpha")
            _ = try k.progressSet(title: alpha, profile: profile, ProgressMessage(position: 1800, duration: 5400, changedAt: "2026-11-14T20:00:00Z"),
                                        changed: 1_763_150_400, variant: nil, device: nil)
            try k.db.run("UPDATE profile SET name = 'Guests' WHERE id = \(children.number)")
            k.db.withLock { k.profileMemory = nil }
            var r = try k.idsFollowUp(e, now: 1_763_200_000)
            #expect(r.progressUpdates == 0 && r.keep == 1 && r.list == 0 && r.offsets == 1, "\(r.lines)")
            #expect(try k.progress(title: alpha, profile: profile)?.position == 1800)
            #expect(try k.progress(title: alpha, profile: children.number) == nil)

            // export without header checksums (version 3 and older): file name, size, playlist
            try k.db.run("DELETE FROM offset")
            for n in e.title.indices { e.title[n].variants = nil }
            r = try k.idsFollowUp(e, probe: true)
            #expect(r.matched == 2 && r.overName == 2 && r.offsets == 1, "\(r.lines)")

            // same name, same size, different content: no match via the header checksum and none via the name
            let (k2, e2, old2, _, _, _) = try await Self.detour(v + "/two")
            try writeFile(v + "/two/raid2/archive/alpha/Alpha (2001).iso", MoveTests.large(9))
            try await k2.ingest(Catalog.sources(off: [v + "/two/raid/archive", v + "/two/raid2/archive"]))
            _ = try await k2.headerChecksumsBackfill()
            let r2 = try k2.idsFollowUp(e2, probe: true)
            #expect(r2.matched == 1 && r2.open.contains { $0.hasPrefix("tit-\(old2["alpha"]!) (Alpha): file or playlist not in the catalog") }, "\(r2.lines)")
            _ = (old, sources)
        }
    }

    /// An export from another server (or a newer one than the catalog) does no harm: titles whose ID
    /// exists here are not looked at; a foreign file is not an export.
    @Test func onlyVanishedIds() async throws {
        try await withTempDirectory { v in
            let (k, _, _, profile, _, _) = try await Self.detour(v)
            let today = try k.export()
            let r = try k.idsFollowUp(today)
            #expect(r.vanished == 0 && r.matched == 0 && r.transfer.isEmpty && r.open.isEmpty, "\(r.lines)")
            #expect(try k.progress(title: try ExportTests.number(k, "alpha"), profile: profile) == nil)
            var foreign = today
            foreign.format = "something-else"
            #expect(throws: ImportError.self) { try k.idsFollowUp(foreign) }
        }
    }
}
