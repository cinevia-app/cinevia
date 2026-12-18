import Foundation
import Testing
import CineviaCore
import CineviaProtocol
import NIOConcurrencyHelpers
@testable import cinevia_server

/// Background reading while a stream is running (server session 36, brief 30 item 3).
@Suite("Read throttle", .serialized, .timeLimit(.minutes(2)))
struct ReadThrottleTests {
    /// Clock that only advances while sleeping.
    final class Timekeeper: Sendable {
        let time = NIOLockedValueBox(1000.0)
        let slept = NIOLockedValueBox(0.0)
        var now: Double { time.withLockedValue { $0 } }
        func throttle(rate: Double, searchCost: Double = 0, leadIn: Double = 0, stream: NIOLockedValueBox<Bool>) -> ReadThrottle {
            ReadThrottle(rate: rate, searchCost: searchCost, leadIn: leadIn, streamRunning: { stream.withLockedValue { $0 } },
                       clock: { self.now }, sleepFor: { s in
                           self.time.withLockedValue { $0 += s }
                           self.slept.withLockedValue { $0 += s }
                       })
        }
    }

    @Test func withoutStreamWaitingNothingAndCounts() async {
        let u = Timekeeper(), stream = NIOLockedValueBox(false)
        let b = u.throttle(rate: 1_000_000, searchCost: 500_000, stream: stream)
        for _ in 0..<100 { #expect(await b.read(1 << 20, .tech) == 0) }
        #expect(u.slept.withLockedValue { $0 } == 0)
        let s = b.currentSnapshot()
        #expect(s.bytes[.tech] == 100 << 20 && s.reads[.tech] == 100 && s.waited == 0)
    }

    @Test func withStreamHoldsTheRate() async {
        let u = Timekeeper(), stream = NIOLockedValueBox(true)
        let b = u.throttle(rate: 1_048_576, stream: stream)   // 1 MiB/s, no seek cost, no lead-in
        let start = u.now
        for _ in 0..<10 { await b.read(1 << 20, .checksum, follows: true) }
        // 10 MiB at 1 MiB/s: 10 s
        #expect(abs(u.now - start - 10) < 1e-9)
        #expect(abs(b.currentSnapshot().waited - 10) < 1e-9)
    }

    @Test func searchCostOnlyOnJump() async {
        let u = Timekeeper(), stream = NIOLockedValueBox(true)
        let b = u.throttle(rate: 1000, searchCost: 1000, stream: stream)
        #expect(abs(await b.read(1000, .tech, follows: true) - 1) < 1e-9)
        #expect(abs(await b.read(1000, .tech, follows: false) - 2) < 1e-9)
        // 64 small reads across the file cost mostly the head movement
        let before = u.now
        for _ in 0..<64 { await b.read(10, .tech) }
        #expect(abs(u.now - before - 64 * 1.01) < 1e-6)
    }

    @Test func leadInLetsSmallReadsThrough() async {
        let u = Timekeeper(), stream = NIOLockedValueBox(true)
        let b = u.throttle(rate: 1000, leadIn: 0.5, stream: stream)
        #expect(await b.read(400, .tech) == 0)   // 0.4 s ahead
        #expect(abs(await b.read(400, .tech) - 0.3) < 1e-9)   // 0.8 s, 0.5 of it free
    }

    @Test func streamEndsDebtExpires() async {
        let u = Timekeeper(), stream = NIOLockedValueBox(true)
        let b = u.throttle(rate: 1000, stream: stream)
        #expect(await b.read(5000, .tech) > 4.9)
        stream.withLockedValue { $0 = false }
        #expect(await b.read(5000, .tech) == 0)
        // Stream back: only what is read from now on counts
        stream.withLockedValue { $0 = true }
        #expect(abs(await b.read(1000, .tech) - 1) < 1e-9)
    }

    /// Startup: the throttle already counts during the first ingest, but only throttles once the stream query is supplied later.
    @Test func streamQueryDeliveredLate() async {
        let b = ReadThrottle(rate: 1, searchCost: 1_000_000, clock: { 0 }, sleepFor: { _ in })
        #expect(await b.read(1 << 20, .tech) == 0)
        b.streamRunning { true }
        #expect(await b.read(1, .tech) > 0)
        #expect(b.currentSnapshot().reads[.tech] == 2 && b.currentSnapshot().bytes[.tech] == (1 << 20) + 1)
    }

    /// Soak server session 37: the stream question grew by two thunks on every `read` (closure directly in the
    /// `NIOLockedValueBox`); after a few thousand MiB of checksum the stack overflowed (SIGBUS). Now it stays
    /// equally deep, no matter how often it is asked.
    @Test func streamQuestionGrowsNotWithEveryRead() async {
        let asked = NIOLockedValueBox(0)
        let b = ReadThrottle(rate: 1e12, searchCost: 0, leadIn: 1e9, streamRunning: { asked.withLockedValue { $0 += 1 }; return true },
                           clock: { 0 }, sleepFor: { _ in })
        for _ in 0..<200_000 { await b.read(1, .checksum, follows: true) }
        #expect(asked.withLockedValue { $0 } == 200_000)
        b.streamRunning { false }
        for _ in 0..<200_000 { await b.read(1, .checksum, follows: true) }
        #expect(b.currentSnapshot().reads[.checksum] == 400_000)
    }

    @Test func throttledReaderDetectsSequentialRead() async throws {
        let u = Timekeeper(), stream = NIOLockedValueBox(true)
        let b = u.throttle(rate: 1000, searchCost: 1000, stream: stream)
        let l = ThrottledReader(MemoryReader(Array(repeating: 7, count: 10_000)), throttle: b, kind: .tech)
        #expect(l.size == 10_000)
        #expect(try await l.readInto(0..<1000).count == 1000)      // first read: jump, 2 s
        _ = try await l.readInto(1000..<2000)                      // sequential, 1 s
        _ = try await l.readInto(5000..<6000)                      // jump, 2 s
        #expect(abs(u.slept.withLockedValue { $0 } - 5) < 1e-9)
        #expect(b.currentSnapshot().bytes[.tech] == 3000 && b.currentSnapshot().reads[.tech] == 3)
    }

    /// Replaces "ingestThrottledDuringAStream" (pause per file until server session 35).
    @Test func ingestDuringOneStreamsThrottledWithMeasuredValues() async throws {
        try await withTempDirectory { v in
            let q = v + "/source"
            for i in 0..<4 { try writeFile(q + "/movie\(i).mkv", (0..<1000).map { UInt8(($0 + i) % 256) }) }
            let catalog = try Catalog(path: v + "/catalog.sqlite")
            // Real clock: every read costs at least 0.25 s (1000 bytes seek cost at 4000 B/s)
            let throttle = ReadThrottle(rate: 4000, searchCost: 1000, leadIn: 0, streamRunning: { true })
            catalog.readThrottle = throttle
            let start = Date()
            let e = try await catalog.ingest(Catalog.sources(off: [q]))
            #expect(e.techRead == 4 && e.throttled == 4)
            #expect(Date().timeIntervalSince(start) >= 1.0)
            let s = throttle.currentSnapshot()
            #expect((s.bytes[.tech] ?? 0) > 0 && s.waited >= 1.0)
            // Header checksum: 1000 bytes at the front, nothing more at the end
            #expect(s.bytes[.headerChecksum] == 4000)
            let st = catalog.ingestState.withLockedValue { $0 }
            #expect(st.runs == 1 && st.techTotal == 4 && st.lastTech == 4 && st.lastThrottled == 4)
            #expect(st.runningSince == nil && (st.lastSeconds ?? 0) >= 1.0)
        }
    }

    /// `ingest` in `GET /settings` (server session 45): step, tech n of m and throttle during the run,
    /// afterwards the last run. The throttle does not really sleep, it only looks at what the status currently says.
    @Test func ingestStatusDuringAndAfterTheRun() async throws {
        try await withTempDirectory { v in
            let q = v + "/source"
            for i in 0..<3 { try writeFile(q + "/movie\(i).mkv", (0..<1000).map { UInt8(($0 + i) % 256) }) }
            let catalog = try Catalog(path: v + "/catalog.sqlite")
            #expect(catalog.ingestStatus() == IngestStatus())
            let k = NIOLockedValueBox<Catalog?>(nil)
            let watched = NIOLockedValueBox<[IngestStatus]>([])
            let throttle = ReadThrottle(rate: 1_000_000, searchCost: 1_000_000, leadIn: 0, streamRunning: { true }, lastHigh: { true },
                                    sleepFor: { _ in
                                        if let s = k.withLockedValue({ $0 })?.ingestStatus() { watched.withLockedValue { $0.append(s) } }
                                    })
            k.withLockedValue { $0 = catalog }
            catalog.readThrottle = throttle
            let e = try await catalog.ingest(Catalog.sources(off: [q]))
            #expect(e.techRead == 3)
            let all = watched.withLockedValue { $0 }
            let tech = all.filter { $0.step == "tech" }
            #expect(!tech.isEmpty)
            #expect(tech.allSatisfy { $0.techTotal == 3 && ($0.techDone ?? 9) < 3 && $0.throttle == "stream_and_load" && $0.runningSince != nil })
            #expect(Set(tech.compactMap(\.techDone)) == [0, 1, 2])
            // Header checksums after the tech: step completion, without tech counts
            #expect(all.contains { $0.step == "completion" && $0.techTotal == nil })
            let afterwards = catalog.ingestStatus()
            #expect(afterwards.runningSince == nil && afterwards.step == nil && afterwards.throttle == nil)
            #expect(afterwards.last != nil && afterwards.lastTech == 3 && (afterwards.lastSeconds ?? -1) >= 0)
        }
    }

    @Test func ingestWithoutStreamUnthrottled() async throws {
        try await withTempDirectory { v in
            let q = v + "/source"
            for i in 0..<4 { try writeFile(q + "/movie\(i).mkv", (0..<1000).map { UInt8(($0 + i) % 256) }) }
            let catalog = try Catalog(path: v + "/catalog.sqlite")
            let throttle = ReadThrottle(rate: 1, searchCost: 1_000_000, streamRunning: { false })
            catalog.readThrottle = throttle
            let e = try await catalog.ingest(Catalog.sources(off: [q]))
            #expect(e.techRead == 4 && e.throttled == 0)
            #expect(throttle.currentSnapshot().waited == 0)
            // Second run: the headers are broken (not Matroska), so it reads them again; one more run
            let e2 = try await catalog.ingest(Catalog.sources(off: [q]))
            let st = catalog.ingestState.withLockedValue { $0 }
            #expect(st.runs == 2 && st.techTotal == UInt64(4 + e2.techRead) && st.lastTech == e2.techRead)
        }
    }

    @Test func metricsTheIngest() {
        var a = MeasuredValues.Fetch(version: "0.3.0", runtime: 10)
        a.now = 500
        a.ingest = Catalog.IngestState(runs: 3, secondsTotal: 12.5, techTotal: 146, lastSeconds: 2.25,
                                          lastTech: 7, lastThrottled: 2, runningSince: 480)
        var h = ReadThrottle.Status()
        h.bytes[.tech] = 1234; h.reads[.tech] = 5; h.bytes[.checksum] = 1 << 30; h.waited = 3.5
        a.backdrop = h
        let t = MeasuredValues.text(MeasuredValues.Status(), a)
        for z in ["cinevia_ingest_runs_total 3", "cinevia_ingest_seconds_total 12.5",
                  "cinevia_ingest_tech_files_total 146", "cinevia_ingest_last_run_seconds 2.25",
                  "cinevia_ingest_last_run_tech_files 7", "cinevia_ingest_last_run_throttled_files 2",
                  "cinevia_ingest_running_seconds 20",
                  "cinevia_background_read_bytes_total{kind=\"tech\"} 1234",
                  "cinevia_background_read_bytes_total{kind=\"header_checksum\"} 0",
                  "cinevia_background_read_bytes_total{kind=\"checksum\"} 1073741824",
                  "cinevia_background_reads_total{kind=\"tech\"} 5",
                  "cinevia_background_waited_seconds_total 3.5"] {
            #expect(t.contains(z + "\n"), "missing: \(z)")
        }
        // Before the first finished run: no values of the last run
        a.ingest = Catalog.IngestState()
        let t2 = MeasuredValues.text(MeasuredValues.Status(), a)
        #expect(!t2.contains("cinevia_ingest_last_run_seconds") && t2.contains("cinevia_ingest_running_seconds 0\n"))
    }
}

/// Due backup during a stream (server session 36).
@Suite("Backup waits for the stream")
struct BackupDeferralTests {
    @Test func waitingAtMostThreeHours() {
        #expect(!Backup.postpone(streamRunning: false, waitingSince: nil, now: 1000))
        #expect(!Backup.postpone(streamRunning: false, waitingSince: 500, now: 1000))
        #expect(Backup.postpone(streamRunning: true, waitingSince: nil, now: 1000))
        #expect(Backup.postpone(streamRunning: true, waitingSince: 1000, now: 1000 + 3 * 3600 - 1))
        #expect(!Backup.postpone(streamRunning: true, waitingSince: 1000, now: 1000 + 3 * 3600))
    }
}
