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
}
