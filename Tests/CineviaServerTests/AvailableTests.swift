import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import cinevia_server

/// `available_reason` complete (brief 15 step 3): `disc_image_missing`, `source_unreachable`,
/// `being_copied`; the title list filters with `?available=`.
@Suite("Availability", .serialized, .timeLimit(.minutes(3)))
struct AvailableTests {
    typealias H = HTTPTests

    static func list(_ k: Catalog, available: Bool? = nil) throws -> [TitleSummary] {
        var f = TitleFilter()
        f.available = available
        return try k.titleSearch(search: nil, status: [], kind: nil, series: nil, filter: f, limit: 100, fromPoint: 0, reachable: k.reachability()).items
    }

    @Test func allReasonsAndFilter() async throws {
        try await withTempDirectory { v in
            let a = v + "/a", b = v + "/b"
            try writeFile(a + "/Zeta (2006).mkv", [1, 2, 3])
            try writeFile(a + "/Eta (2007).iso", [4, 5, 6, 7])
            try writeFile(b + "/Theta (2008).mkv", [8, 9])
            let k = try Catalog(path: v + "/k.sqlite")
            let sources = Catalog.sources(off: [a, b])
            try await k.ingest(sources)
            #expect(try Self.list(k, available: false).isEmpty && Self.list(k, available: true).count == 3)
            // Eta: disc image gone, sidecar present
            #expect(k.sidecarsWrite(title: try ExportTests.number(k, "eta")) == 1)
            try FileManager.default.removeItem(atPath: a + "/Eta (2007).iso")
            // Theta: source gone (mount)
            try FileManager.default.moveItem(atPath: b, toPath: v + "/b-gone")
            try await k.ingest(sources)

            // Zeta: the file grows while the ingest takes its second look. It grows every 50 ms until the
            // ingest is done, on a thread of its own: a single append after 400 ms (pipeline 29124) and a
            // writer as a Task (29174) did not get their turn in time under CI load, the cooperative pool was
            // full; then the ingest saw no change.
            k.secondLookSeconds = 1.5
            try writeFile(a + "/Zeta (2006).mkv", [1, 2, 3, 4])
            let done = NIOLockedValueBox(false)
            let writer = Thread {
                while !done.withLockedValue({ $0 }) {
                    if let h = FileHandle(forWritingAtPath: a + "/Zeta (2006).mkv") {
                        h.seekToEndOfFile(); h.write(Data([5])); try? h.close()
                    }
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
            writer.start()
            try await Task.sleep(for: .milliseconds(100))
            let e: Catalog.Ingest
            do { e = try await k.ingest(sources) } catch { done.withLockedValue { $0 = true }; throw error }
            done.withLockedValue { $0 = true }
            #expect(e.stillWritten == 1, "\(e)")
            var t = try Self.list(k)
            func reason(_ n: String) -> String? { t.first { $0.title.hasPrefix(n) }?.availableReason }
            #expect(reason("Zeta") == "being_copied" && reason("Eta") == "disc_image_missing" && reason("Theta") == "source_unreachable",
                    "\(t.map { ($0.title, $0.availableReason ?? "-") })")
            #expect(t.allSatisfy { !$0.available })
            #expect(try Self.list(k, available: false).count == 3 && Self.list(k, available: true).isEmpty)

            // Copy done (second look sees no more change), mount back
            k.secondLookSeconds = 0
            try FileManager.default.moveItem(atPath: v + "/b-gone", toPath: b)
            try await k.ingest(sources)
            t = try Self.list(k)
            #expect(reason("Zeta") == nil && reason("Theta") == nil && reason("Eta") == "disc_image_missing")
            #expect(try Self.list(k, available: false).map(\.title) == ["Eta"])
        }
    }

    /// List 22 item 4 (server session 22): a copy over a file the catalog knows grows between two ingests. The
    /// observer sees the new size, the title is `being_copied` immediately; the next ingest (after the idle time,
    /// copy done) lifts it again.
    @Test func copyBetweenTwoIngest() async throws {
        try await withTempDirectory { v in
            let a = v + "/a"
            try writeFile(a + "/Iota (2009).mkv", [1, 2, 3])
            try writeFile(a + "/Kappa (2010).mkv", [4, 5])
            let k = try Catalog(path: v + "/k.sqlite")
            k.secondLookSeconds = 0
            let sources = Catalog.sources(off: [a])
            try await k.ingest(sources)
            let b = try #require(Observer(idle: 60, logger: .init(label: "test")))
            b.equalize(sources)
            defer { b.stop() }

            // Copy begins over the known file: truncated (kernel event), then it grows
            try Data([9]).write(to: URL(fileURLWithPath: a + "/Iota (2009).mkv"))
            b.reportedForTest()
            #expect(b.tickForTest() == [a + "/Iota (2009).mkv"])
            let h = try #require(FileHandle(forWritingAtPath: a + "/Iota (2009).mkv"))
            h.seekToEndOfFile(); h.write(Data(repeating: 7, count: 100)); try h.close()
            // plain write shortly after the last look: throttled, comes with the next tick
            b.reportedForTest(onlyWritten: true)
            let reported = b.tickForTest()
            #expect(reported == [a + "/Iota (2009).mkv"], "\(reported)")
            #expect(try k.growingReported(reported).count == 1)
            // second time: already marked; an unknown file: nothing
            #expect(try k.growingReported(reported).isEmpty)
            #expect(try k.growingReported([a + "/new.mkv", "/elsewhere/x.mkv"]).isEmpty)
            var t = try Self.list(k)
            #expect(t.first { $0.title.hasPrefix("Iota") }?.availableReason == "being_copied")
            #expect(t.first { $0.title.hasPrefix("Kappa") }?.available == true)
            // same size as in the catalog (only the time touched): no being_copied
            #expect(try k.growingReported([a + "/Kappa (2010).mkv"]).isEmpty)

            // Copy done, the ingest after the idle time sees it done
            try await k.ingest(sources)
            t = try Self.list(k)
            #expect(t.allSatisfy { $0.available }, "\(t.map { ($0.title, $0.availableReason ?? "-") })")
        }
    }

    @Test func grownComparesOnlyTheSize() {
        let old = ["a.mkv": "10|100", "b.mkv": "20|100", "S01": "d", "c.mkv": "5|1"]
        let new = ["a.mkv": "30|160", "b.mkv": "20|170", "S01": "d", "d.mkv": "1|1"]
        #expect(Observer.grown(old: old, new: new) == ["a.mkv"])
    }

    @Test func overHTTP() async throws {
        try await H.withServer { u in
            let yes = try await H.curl(u, "/api/v2/titles?available=true")
            let no = try await H.curl(u, "/api/v2/titles?available=false")
            #expect(yes.status == 200 && no.status == 200)
            let l = try WireProtocol.decoder.decode(SearchResult.self, from: Data(yes.body))
            let n = try WireProtocol.decoder.decode(SearchResult.self, from: Data(no.body))
            #expect(!l.items.isEmpty && l.items.allSatisfy(\.available) && n.items.isEmpty)
            let f = try await H.curl(u, "/api/v2/titles?available=maybe")
            #expect(f.status == 400 && String(decoding: f.body, as: UTF8.self).contains("available"))
        }
    }
}
