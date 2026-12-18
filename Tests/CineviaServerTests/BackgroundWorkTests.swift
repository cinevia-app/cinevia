import Foundation
import Testing
import CineviaCore
import NIOConcurrencyHelpers
@testable import cinevia_server

/// Stream priority also against foreign load (server session 43, brief 37 item 2; refined in session 44, brief 38
/// item 2): `LoadPressure` separates own from foreign load, smooths, with hysteresis and hold time; read throttle under high
/// load, threads with low priority, backup waits. No real clock, no real load.
@Suite("Background and load pressure", .serialized, .timeLimit(.minutes(2)))
struct BackgroundWorkTests {
    /// Adjustable measurement: counters as in /proc that the test advances (4 cores, 100 ticks per core and second).
    final class Meter: Sendable {
        let time = NIOLockedValueBox(1000.0)
        let load = NIOLockedValueBox(0.0)
        let m = NIOLockedValueBox(LoadPressure.MeasurementRun(cpu: (0, 0, 0), ownCPU: 0, ownIO: 0, systemIO: 0))
        let measured = NIOLockedValueBox(0)
        let messages = NIOLockedValueBox<[LoadPressure.Status]>([])

        func pressure(_ thresholds: LoadPressure.Thresholds = Meter.sharp) -> LoadPressure {
            LoadPressure(cores: 4, thresholds: thresholds, measure: {
                self.measured.withLockedValue { $0 += 1 }
                var r = self.m.withLockedValue { $0 }
                r.loadavg1 = self.load.withLockedValue { $0 }
                return r
            }, clock: { self.time.withLockedValue { $0 } }, report: { s in self.messages.withLockedValue { $0.append(s) } })
        }
        /// Without smoothing and hold time: every measurement counts at once (for the thresholds themselves).
        static let sharp = LoadPressure.Thresholds(smoothing: 0.000_001, holdTime: 0)

        /// `seconds` pass. Percentages of the whole CPU time: `iowait`, CPU time of others (`foreign`) and of the server
        /// (`own`); of the disk I/O (`io` bytes), `ownFraction` comes from the server.
        func pass(_ seconds: Double, iowait: Double = 0, foreign: Double = 0, own: Double = 0,
                      io: UInt64 = 0, ownFraction: Double = 0) {
            time.withLockedValue { $0 += seconds }
            let t = seconds * 400
            m.withLockedValue { m in
                let w = UInt64(t * iowait / 100), b = UInt64(t * (foreign + own) / 100)
                m.cpu = m.cpu.map { c in (c.total + UInt64(t), c.idle + UInt64(t) - w - b, c.iowait + w) }
                m.ownCPU = m.ownCPU.map { $0 + UInt64(t * own / 100) }
                m.systemIO = m.systemIO.map { $0 + io }
                m.ownIO = m.ownIO.map { $0 + UInt64(Double(io) * ownFraction) }
            }
        }
    }

    @Test func foreignIowaitWithHysteresis() {
        let m = Meter(), d = m.pressure()
        #expect(!d.high())                                   // first measurement: no share yet
        m.pass(2, iowait: 48.5)                          // GitLab like S55 in run 40
        #expect(d.high())
        #expect(d.currentSnapshot().foreignIowait.map { abs($0 - 48.5) < 0.1 } == true)
        m.pass(2, iowait: 15)                            // below on, above off: stays
        #expect(d.high())
        m.pass(2, iowait: 5)
        #expect(!d.high())
        m.pass(2, iowait: 20)                            // below on
        #expect(!d.high())
        #expect(m.messages.withLockedValue { $0.map(\.high) } == [true, false])
    }

    @Test func ownEACountsNot() {
        let m = Meter(), d = m.pressure()
        _ = d.high()
        // iowait 40 %, but 90 % of the disk I/O is our own (ingest, stream): foreign 4 %
        m.pass(2, iowait: 40, io: 100 << 20, ownFraction: 0.9)
        #expect(!d.high())
        let s = d.currentSnapshot()
        #expect(s.iowait == 40 && s.ownIOFraction == 90 && s.foreignIowait.map { abs($0 - 4) < 0.1 } == true)
        // the same I/O from others: high
        m.pass(2, iowait: 40, io: 100 << 20, ownFraction: 0)
        #expect(d.high())
    }

    @Test func ownCpuTimeCountsNot() {
        let m = Meter(), d = m.pressure()
        _ = d.high()
        m.pass(2, foreign: 10, own: 80)                  // the server computes itself: not high
        #expect(!d.high())
        #expect(d.currentSnapshot().ownCPU.map { abs($0 - 80) < 0.1 } == true)
        m.pass(2, foreign: 80, own: 5)                   // others: high
        #expect(d.high())
        m.pass(2, foreign: 60)                             // between off (50) and on (75): stays
        #expect(d.high())
        m.pass(2, foreign: 40)
        #expect(!d.high())
    }

    @Test func loadavgSwitchesNot() {
        // Run 41 on the Pi: loadavg 2.2 with 4 cores (0.55 per core), iowait 5 %: the first version stayed high for four hours
        let m = Meter(), d = m.pressure()
        m.load.withLockedValue { $0 = 15.8 }
        _ = d.high()
        m.pass(2, iowait: 5, foreign: 20)
        #expect(!d.high())
        #expect(d.currentSnapshot().loadavg1 == 15.8)
    }

    @Test func smoothingAndHoldTime() {
        let m = Meter(), d = m.pressure(LoadPressure.Thresholds())   // default: 20 s smoothing, 60 s hold time
        _ = d.high()
        m.pass(2, iowait: 30)                            // first measurement counts in full
        #expect(d.high())
        // short quiet moment: smoothed still above off, and the hold time is not over
        m.pass(2, iowait: 0)
        #expect(d.high())
        // long quiet, but off only 60 s after the switch
        for _ in 0..<20 { m.pass(2, iowait: 0) }         // 42 s since the switch
        #expect(d.high())
        for _ in 0..<10 { m.pass(2, iowait: 0) }         // 62 s
        #expect(!d.high())
        // single burst of 2 s at 40 %: smoothed below 25 %, stays off
        m.pass(2, iowait: 40)
        #expect(!d.high())
        #expect(d.currentSnapshot().foreignIowait.map { $0 < 25 } == true)
    }

    @Test func measuresAtMostAllTwoSeconds() {
        let m = Meter(), d = m.pressure()
        for _ in 0..<1000 { _ = d.high() }
        #expect(m.measured.withLockedValue { $0 } == 1)
        m.pass(1.9, iowait: 90)
        #expect(!d.high())                                   // still the old value
        m.pass(0.1, iowait: 90)
        #expect(d.high())
        #expect(m.measured.withLockedValue { $0 } == 2)
        // ongoing time with high load counts even without a switch
        m.pass(30, iowait: 90)
        #expect(abs(d.currentSnapshot().secondsHigh - 30) < 1e-9)
    }

    @Test func snapshotMeasuresNew() {
        // Run 41: nobody asked, "high" stayed for four hours; the metric now measures by itself
        let m = Meter(), d = m.pressure()
        _ = d.high()
        m.pass(2, iowait: 50)
        #expect(d.currentSnapshot().high)
        m.pass(600, iowait: 0)
        let s = d.currentSnapshot()
        #expect(!s.high && s.change == 2 && abs(s.secondsHigh - 600) < 1e-9)
    }

    @Test func withoutProcStatNeverHigh() {
        let m = Meter()
        m.m.withLockedValue { $0 = LoadPressure.MeasurementRun() }
        let d = m.pressure()
        for _ in 0..<5 { m.pass(2); #expect(!d.high()) }
        #if os(Linux)
        #expect(LoadPressure.linux(cores: 4) { _ in } != nil)
        #else
        #expect(LoadPressure.linux(cores: 4) { _ in } == nil)   // macOS: no /proc/stat
        #endif
    }

    @Test func procRead() {
        let c = LoadPressure.cpuCounter("cpu  100 5 50 800 40 1 2 0 0 0\ncpu0 1 2 3")
        #expect(c?.total == 998 && c?.idle == 800 && c?.iowait == 40)
        #expect(LoadPressure.cpuCounter("intr 5") == nil && LoadPressure.cpuCounter(nil) == nil)
        // Name with spaces and parentheses; utime 1234, stime 56
        let stat = "4711 (cinevia (x) y) S 1 4711 4711 0 -1 4194560 100 0 0 0 1234 56 0 0 20 0 17 0"
        #expect(LoadPressure.ownTicks(stat) == 1290)
        let io = "rchar: 999\nwchar: 5\nsyscr: 1\nsyscw: 1\nread_bytes: 4096\nwrite_bytes: 8192\ncancelled_write_bytes: 0\n"
        #expect(LoadPressure.ownBytes(io) == 12288)
        #expect(LoadPressure.ownBytes("rchar: 1\n") == nil)
        #expect(LoadPressure.systemBytes("nr_free_pages 5\npgpgin 10\npgpgout 6\npswpin 0\n") == 16 * 1024)
        #if os(Linux)
        #expect(LoadPressure.ownTicks(try? String(contentsOfFile: "/proc/self/stat", encoding: .utf8)) != nil)
        #expect(LoadPressure.ownBytes(try? String(contentsOfFile: "/proc/self/io", encoding: .utf8)) != nil)
        #expect(LoadPressure.systemBytes(try? String(contentsOfFile: "/proc/vmstat", encoding: .utf8)) != nil)
        #endif
    }

    @Test func numberForLog() {
        #expect(LoadPressure.text(3.25) == "3,3" || LoadPressure.text(3.25) == "3,2")
        #expect(LoadPressure.text(48.5) == "48,5" && LoadPressure.text(0) == "0,0" && LoadPressure.text(nil) == "-")
        let s = LoadPressure.Status(high: true, loadavg1: 4.2, foreignCPU: 12.3, ownCPU: 1, foreignIowait: 30.1, ownIOFraction: 5)
        #expect(LoadPressure.text(s, cores: 4) == "CPU others 12,3 %, own 1,0 %, iowait others 30,1 % (own 5,0 % of I/O), loadavg 4,2 on 4 cores")
    }

    // MARK: Read throttle under high load

    final class Timekeeper: Sendable {
        let time = NIOLockedValueBox(1000.0)
        var now: Double { time.withLockedValue { $0 } }
        func throttle(stream: NIOLockedValueBox<Bool>, last: NIOLockedValueBox<Bool>) -> ReadThrottle {
            ReadThrottle(rate: 1000, rateOnLast: 250, searchCost: 0, leadIn: 0, streamRunning: { stream.withLockedValue { $0 } },
                       lastHigh: { last.withLockedValue { $0 } }, clock: { self.now }, sleepFor: { s in self.time.withLockedValue { $0 += s } })
        }
    }

    @Test func throttlePerAfterStreamAndLast() async {
        let u = Timekeeper(), stream = NIOLockedValueBox(false), last = NIOLockedValueBox(false)
        let b = u.throttle(stream: stream, last: last)
        #expect(await b.read(1000, .tech) == 0)                    // neither: free
        last.withLockedValue { $0 = true }
        #expect(abs(await b.read(1000, .tech) - 0.5) < 1e-9)        // load only: mild level (rateWithoutStream)
        stream.withLockedValue { $0 = true }
        #expect(abs(await b.read(1000, .tech) - 4) < 1e-9)          // stream and load: rateOnLast
        last.withLockedValue { $0 = false }
        #expect(abs(await b.read(1000, .tech) - 1) < 1e-9)          // stream only: rate
        let s = b.currentSnapshot()
        #expect(abs(s.waited - 5.5) < 1e-9 && abs(s.waitedLast - 4.5) < 1e-9 && s.readsLast == 2)
    }

    @Test func rateOnLastStandard() {
        #expect(ReadThrottle().rateOnLast == 2 * 1_048_576)
        #expect(ReadThrottle(rate: 4000).rateOnLast == 1000)
        #expect(ReadThrottle().rateWithoutStream == 16 * 1_048_576)
        #expect(ReadThrottle(rate: 1000).rateWithoutStream == 2000)
    }

    @Test func lastQueryDeliveredLate() async {
        let b = ReadThrottle(rate: 1, searchCost: 0, leadIn: 0, clock: { 0 }, sleepFor: { _ in })
        #expect(await b.read(1000, .headerChecksum) == 0)
        b.lastHigh { true }
        #expect(await b.read(1000, .headerChecksum) > 0)
    }

    // MARK: Threads with low priority

    @Test func threadsRunWithLowerPriority() async throws {
        let h = Background(threads: 2)
        #expect(h.threads == 2)
        #expect(h.priority.cpu, "\(h.description)")
        var watched = Set<String>()
        for _ in 0..<8 { watched.insert(try await h.run { Background.thisThread() }) }
        #if os(Linux)
        // nice 10 always works; ioprio only if the kernel allows it (container): then 2/7
        #expect(watched.allSatisfy { $0.hasPrefix("nice 10, ") }, "\(watched)")
        if h.priority.io { #expect(watched.allSatisfy { $0.hasSuffix("ioprio 2/7") }, "\(watched)") }
        #else
        #expect(watched == ["qos utility"], "\(watched)")
        #endif
        // the calling thread stays as it was (macOS: the QoS of the test run is not fixed)
        #if os(Linux)
        #expect(!Background.thisThread().hasPrefix("nice 10,"))
        #endif
        #expect(h.description.hasPrefix("2 threads"))
    }

    @Test func withoutLowerNormalPriority() async throws {
        let h = Background(threads: 1, lower: false)
        #expect(h.priority == .init(cpu: false, io: false))
        #expect(h.description.contains("normal priority"))
        #if os(Linux)
        #expect(try await h.run { Background.thisThread() }.hasPrefix("nice 0,"))
        #endif
    }

    @Test func throttledReaderReadsOnDenBackgroundThreads() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("background-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let data = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        try Data(data).write(to: URL(fileURLWithPath: folder + "/a.bin"))
        let b = ReadThrottle(backdrop: Background(threads: 1), streamRunning: { false })
        let l = ThrottledReader(try LocalFile(path: folder + "/a.bin"), throttle: b, kind: .tech)
        #expect(try await l.readInto(1000..<5000) == Array(data[1000..<5000]))
        #expect(b.currentSnapshot().bytes[.tech] == 4000)
        // the work itself runs there
        #if os(Linux)
        #expect(try await b.inBackground { Background.thisThread() }.hasPrefix("nice 10,"))
        #else
        #expect(try await b.inBackground { Background.thisThread() } == "qos utility")
        #endif

        // checksum via the background threads equals the one without
        let i = try #require(Posix.info(folder + "/a.bin"))
        let without = await Catalog.checksum(folder + "/a.bin", size: i.size, changed: i.changed) { _ in true }
        let h = Background(threads: 1)
        let with = await Catalog.checksum(folder + "/a.bin", size: i.size, changed: i.changed, readFile: { fd, fromPoint, n in
            try? await h.run { Catalog.pieceRead(fd, fromPoint, n) }
        }) { _ in true }
        #expect(without != nil && without == with)
        // read error: no checksum
        let broken = await Catalog.checksum(folder + "/a.bin", size: i.size, changed: i.changed, readFile: { _, _, _ in nil }) { _ in true }
        #expect(broken == nil)
    }

    // MARK: Backup and metrics

    @Test func backupWaitingAlsoOnHighLast() {
        #expect(Backup.postpone(streamRunning: false, lastHigh: true, waitingSince: nil, now: 1000))
        // Reason in the log: with a stream, the request that counted last (week 17 to 24 Nov on the Pi)
        #expect(Backup.deferralReason(stream: false, who: "GET x") == "the load is high")
        #expect(Backup.deferralReason(stream: true, who: nil) == "a stream is running")
        #expect(Backup.deferralReason(stream: true, who: "GET /files/{file_id}/subtitles/{track} dat-7 from 127.0.0.1")
            == "a stream is running: GET /files/{file_id}/subtitles/{track} dat-7 from 127.0.0.1")
        let l = LoadStatus()
        #expect(l.streamWho(now: 100) == nil)
        l.media(now: 100, who: "GET a")
        l.media(now: 105)
        #expect(l.streamWho(now: 110) == "GET a" && l.streamRunning(now: 110))
        #expect(l.streamWho(now: 105 + LoadStatus.streamTail) == nil)
        #expect(Backup.postpone(streamRunning: false, lastHigh: true, waitingSince: 1000, now: 1000 + 3 * 3600 - 1))
        #expect(!Backup.postpone(streamRunning: false, lastHigh: true, waitingSince: 1000, now: 1000 + 3 * 3600))
        #expect(!Backup.postpone(streamRunning: false, lastHigh: false, waitingSince: nil, now: 1000))
    }

    @Test func metrics() {
        var a = MeasuredValues.Fetch(version: "0.3.0", runtime: 10)
        var h = ReadThrottle.Status()
        h.waited = 7.5; h.waitedLast = 5; h.readsLast = 12
        a.backdrop = h
        a.backgroundThreads = (2, .init(cpu: true, io: false))
        a.loadPressure = LoadPressure.Status(high: true, change: 3, secondsHigh: 42, loadavg1: 6.8, iowait: 48.5,
                                      foreignCPU: 20, ownCPU: 2.5, foreignIowait: 44, ownIOFraction: 9.5)
        let t = MeasuredValues.text(MeasuredValues.Status(), a)
        for z in ["cinevia_background_waited_seconds_total 7.5", "cinevia_background_waited_last_seconds_total 5",
                  "cinevia_background_reads_last_total 12", "cinevia_background_threads 2",
                  "cinevia_background_priority_lowered{kind=\"cpu\"} 1", "cinevia_background_priority_lowered{kind=\"io\"} 0",
                  "cinevia_load_high 1", "cinevia_load_high_seconds_total 42", "cinevia_load_high_change_total 3",
                  "cinevia_load_foreign_cpu_percent 20", "cinevia_load_own_cpu_percent 2.5", "cinevia_load_foreign_iowait_percent 44",
                  "cinevia_load_own_io_fraction_percent 9.5"] {
            #expect(t.contains(z + "\n"), "missing: \(z)")
        }
        // without load pressure (macOS) no lines for it
        a.loadPressure = nil
        #expect(!MeasuredValues.text(MeasuredValues.Status(), a).contains("cinevia_load_high"))
    }
}
