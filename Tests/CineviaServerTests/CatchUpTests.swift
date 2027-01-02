import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Run 59 (server session 65): catch up on failed sidecars, report unreadable files.
@Suite("Catching up on sidecars and unreadable files", .timeLimit(.minutes(2)))
struct CatchUpTests {
    /// On the Pi the first start under systemd failed to write 364 sidecars (group missing) and never caught up.
    @Test func failedSidecarComesAfter() async throws {
        guard getuid() != 0 else { return }   // as root, chmod has no effect
        try await withTempDirectory { v in
            let q = v + "/library"
            try writeFile(q + "/folder/Arrival (2016).mkv", [1, 2, 3])
            try writeFile(q + "/Dune (2021).mkv", [4, 5, 6])
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [q])
            _ = try await k.ingest(sources)
            let sc = q + "/folder/Arrival (2016).mkv.cinevia.json", other = q + "/Dune (2021).mkv.cinevia.json"
            let all = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 5, fromPoint: 0, reachable: [:]).items
            let t = try #require(all.first { $0.title.contains("Arrival") })
            let d = try #require(all.first { $0.title.contains("Dune") })
            let n = try #require(AccessGrant.number(t.id, prefix: "tit-"))
            #expect(k.sidecarsWrite(title: try #require(AccessGrant.number(d.id, prefix: "tit-"))) == 1)
            #expect(FileManager.default.fileExists(atPath: other))

            // Folder without write permission: the sidecar fails and the title is listed as pending
            try FileManager.default.removeItem(atPath: other)
            chmod(q + "/folder", 0o555)
            defer { chmod(q + "/folder", 0o755) }
            #expect(k.sidecarsWrite(title: n) == 0)
            #expect(k.db.withLock { k.sidecarOpen } == [n])

            // Still no permission: ingest retries quietly and keeps the title (also in meta)
            _ = try await k.ingest(sources)
            #expect(!FileManager.default.fileExists(atPath: sc))
            #expect(try k.db.meta(Catalog.sidecarOpenMeta) == "[\(n)]")

            // Permission restored: the next full ingest catches up; the other one (never failed) stays absent
            chmod(q + "/folder", 0o755)
            _ = try await k.ingest(sources)
            #expect(FileManager.default.fileExists(atPath: sc))
            #expect(!FileManager.default.fileExists(atPath: other))
            #expect(k.db.withLock { k.sidecarOpen } == [])
            #expect(try k.db.meta(Catalog.sidecarOpenMeta) == "[]")
        }
    }

    /// On the Pi, 143 disc images were 0600 owned by another user: ingest did not notice, stream and HLS returned 500.
    @Test func unreadablePerSource() async throws {
        guard getuid() != 0 else { return }
        try await withTempDirectory { v in
            let q = v + "/archiv", m = v + "/library"
            try writeFile(q + "/alien/alien.img", [1, 2, 3])
            try writeFile(q + "/dune/dune.img", [4, 5])
            try writeFile(m + "/Arrival (2016).mkv", [6, 7])
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [q, m])
            _ = try await k.ingest(sources)
            #expect(try k.sourcesInfo().allSatisfy { $0.unreadable == nil })

            chmod(q + "/alien/alien.img", 0o000)
            defer { chmod(q + "/alien/alien.img", 0o644) }
            _ = try await k.ingest(sources)
            let a = try k.sourcesInfo()
            #expect(a.first { $0.name == "archiv" }?.unreadable == 1)
            #expect(a.first { $0.name == "library" }?.unreadable == nil)
            #expect(k.db.withLock { k.unreadable[q] } == ["alien/alien.img"])
            let json = String(decoding: try WireProtocol.encoder.encode(a.first { $0.name == "archiv" }), as: UTF8.self)
            #expect(json.contains("\"unreadable\":1"))

            chmod(q + "/alien/alien.img", 0o644)
            _ = try await k.ingest(sources)
            #expect(try k.sourcesInfo().allSatisfy { $0.unreadable == nil })
        }
    }

    /// The names of kept folders can name a film: only for profiles that see everything
    @Test func keptFoldersOnlyForProfilesThatSeeEverything() async throws {
        try await withTempDirectory { v in
            let q = v + "/library"
            try writeFile(q + "/Secret (2020)/Secret (2020).mkv", [1, 2, 3])
            try writeFile(q + "/Other (2020).mkv", [4, 5])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [q]))
            k.db.withLock { k.sourceState[q] = SourceState(kept: [KeptFolder(path: "Secret (2020)", reason: .unreadable)]) }
            #expect(try k.sourcesInfo().first?.keptFolders?.map(\.path) == ["Secret (2020)"])
            var child = try #require(try k.profiles().first)
            #expect(try k.sourcesInfo(profile: child).first?.keptFolders?.count == 1)
            child.fsk = 6
            let s = try #require(try k.sourcesInfo(profile: child).first)
            #expect(s.keptFolders == nil && s.files == 2)
        }
    }

    /// A folder the server cannot open (permissions, read error) is not an empty folder: its files stay, only what lies
    /// outside it is compared with the disk. Also a folder that can be listed but not entered, and the source itself.
    @Test func unreadableFolderKeepsTitles() async throws {
        guard getuid() != 0 else { return }
        try await withTempDirectory { v in
            let q = v + "/library", folder = q + "/folder"
            try writeFile(folder + "/deep/Arrival (2016).mkv", [1, 2, 3])
            try writeFile(folder + "/Gattaca (1997).mkv", [1, 2])
            try writeFile(q + "/Dune (2021).mkv", [4, 5, 6, 7])
            try writeFile(q + "/Other (2020).mkv", [8, 9, 1, 2, 3])
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            let sources = Catalog.sources(off: [q])
            try await k.ingest(sources)
            let arrival = try ExportTests.number(k, "arrival")
            try DiskMoveTests.remember(k, arrival)
            let before = try DiskMoveTests.attached(k, arrival)
            defer { chmod(q, 0o755); chmod(folder, 0o755) }

            for (path, mode) in [(folder, mode_t(0o000)), (folder, 0o644), (q, 0o000), (q, 0o644)] {
                chmod(path, mode)
                for _ in 0..<2 {
                    let e = try await k.ingest(sources)
                    #expect(e.removed == 0 && e.titleRemoved == 0 && e.new == 0, "\(path) \(String(mode, radix: 8)): \(e)")
                }
                let t = try OrphanedTests.title(k)
                #expect(t.count == 4 && t.first { $0.title.contains("Arrival") }?.availableReason == "source_unreachable", "\(t)")
                chmod(path, 0o755)
                #expect(try await k.ingest(sources).new == 0)
                #expect(try ExportTests.number(k, "arrival") == arrival && DiskMoveTests.attached(k, arrival) == before)
                #expect(try OrphanedTests.title(k).allSatisfy(\.available))
            }

            // Only the unreadable part stays: a file deleted next to it goes
            chmod(folder, 0o000)
            try FileManager.default.removeItem(atPath: q + "/Other (2020).mkv")
            let e = try await k.ingest(sources)
            #expect(e.removed == 1 && e.titleRemoved == 1, "\(e)")
            #expect(try OrphanedTests.title(k).count == 3)
        }
    }
}
