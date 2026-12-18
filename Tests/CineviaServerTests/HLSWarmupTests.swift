import CineviaCore
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")

/// Warmup per HLS stream (HLS/HLS+Warmup.swift, server session 46, brief 40 item 2): precedence, background rest,
/// read-ahead, measurement. Clock and sleep are set up as in `BackgroundWorkTests`; nothing depends on the real clock.
@Suite("HLS warmup", .timeLimit(.minutes(3)))
struct HLSWarmupTests {
    /// Clock that only advances when someone sleeps or the test sets it.
    final class Timekeeper: Sendable {
        let t = NIOLockedValueBox(1000.0)
        var now: Double { t.withLockedValue { $0 } }
        func before(_ s: Double) { t.withLockedValue { $0 += s } }
        func warmup() -> Warmup { Warmup(clock: { self.now }, sleepFor: { s in self.before(s) }) }
    }

    @Test func warmupBeginsWithTheFirstRequestAndEndsAfterThreeSegmentsPerKind() {
        let u = Timekeeper(), a = u.warmup()
        #expect(!a.active())
        #expect(a.request("dat-1||1"))
        #expect(a.active() && !a.active(except: "dat-1||1"))
        for n in 0..<3 {
            #expect(a.request("dat-1||1", prefix: "v", number: n))
            _ = a.delivered("dat-1||1", prefix: "v", name: "v-\(n).m4s", since: u.now)
        }
        // Video alone is not enough, audio is part of the start
        #expect(a.active())
        for n in 0..<3 {
            #expect(a.request("dat-1||1", prefix: "a2", number: n))
            _ = a.delivered("dat-1||1", prefix: "a2", name: "a2-\(n).m4s", since: u.now)
        }
        #expect(!a.active())
        #expect(!a.request("dat-1||1", prefix: "v", number: 3))
        #expect(a.currentSnapshot().warmups == 1 && a.currentSnapshot().active == 0)
    }

    @Test func warmupEndsAtTheLatestAfterTenSeconds() {
        let u = Timekeeper(), a = u.warmup()
        a.request("s", prefix: "v", number: 0)
        u.before(Warmup.seconds - 0.1)
        #expect(a.active())
        u.before(0.2)
        #expect(!a.active())
        #expect(!a.request("s", prefix: "v", number: 1))
    }

    /// After a pause of more than 20 s and after a jump (seeking) a new warmup begins; the next audio after the jump
    /// does not begin another one.
    @Test func pauseAndJumpBeginNew() {
        let u = Timekeeper(), a = u.warmup()
        a.request("s", prefix: "v", number: 100)
        a.request("s", prefix: "a2", number: 100)
        u.before(15)
        #expect(!a.request("s", prefix: "v", number: 101))
        #expect(!a.request("s", prefix: "v", number: 103))     // player skips one: no jump
        #expect(a.request("s", prefix: "v", number: 300))      // jump
        #expect(a.request("s", prefix: "a2", number: 300))
        #expect(a.currentSnapshot().warmups == 2)
        u.before(Warmup.pause + 1)
        #expect(a.request("s", prefix: "v", number: 301))      // after the pause, warmup again
        #expect(a.currentSnapshot().warmups == 3)
    }

    /// Run 45 on the Pi: S71 read only `master.m3u8`, 18 s later the player started (within the pause). Without a
    /// segment and after the window has passed, the next request begins a new warmup: measured from the player, with
    /// precedence.
    /// Two viewers of the same file at different positions (local soak, server session 49): one stream each, no
    /// "jump" on every request. Under a shared key (up to session 48) every request began anew.
    @Test func twoViewerSameFileAreTwoStreams() {
        let s1 = Warmup.key(file: "dat-18", playlist: nil, angle: "1", token: 7, address: "192.168.1.20")
        let s2 = Warmup.key(file: "dat-18", playlist: nil, angle: "1", token: 9, address: "192.168.1.21")
        #expect(s1 != s2)
        #expect(s1 != Warmup.key(file: "dat-18", playlist: nil, angle: "1", token: 7, address: "192.168.1.21"), "same token, different device")
        #expect(s1 == Warmup.key(file: "dat-18", playlist: nil, angle: "1", token: 7, address: "192.168.1.20"))
        #expect(s1 != Warmup.key(file: "dat-18", playlist: "2", angle: "1", token: 7, address: "192.168.1.20"))
        let u = Timekeeper(), a = u.warmup()
        for n in 0..<6 {   // alternating: one from 26 on, the other from 6 on
            a.request(s1, prefix: "v", number: 26 + n)
            u.before(1)
            a.request(s2, prefix: "v", number: 6 + n)
            u.before(1)
        }
        #expect(a.currentSnapshot().warmups == 2)
        // for comparison the old case: one key for both, every request a jump
        let old = u.warmup()
        for n in 0..<3 {
            old.request("dat-18||1", prefix: "v", number: 26 + n)
            old.request("dat-18||1", prefix: "v", number: 6 + n)
        }
        #expect(old.currentSnapshot().warmups == 6)
    }

    @Test func onlyMasterBeforeBeginsNewAfterTheWindow() throws {
        let u = Timekeeper(), a = u.warmup()
        a.request("s")
        _ = a.delivered("s", prefix: "", name: "master.m3u8", since: u.now)
        u.before(5)
        #expect(a.request("s"))                                   // within the window: the same warmup
        u.before(13)
        #expect(!a.active())
        let beginning = u.now
        #expect(a.request("s"))                                   // player: new warmup
        #expect(a.active() && a.currentSnapshot().warmups == 2)
        #expect(a.request("s", prefix: "v", number: 0))
        u.before(0.3)
        _ = a.delivered("s", prefix: "v", name: "v-0.m4s", since: beginning)
        #expect(a.request("s", prefix: "a2", number: 0))
        u.before(0.2)
        let e = try #require(a.delivered("s", prefix: "a2", name: "a2-0.m4s", since: u.now - 0.2))
        #expect(abs(e.seconds - 0.5) < 0.001)
        #expect(a.currentSnapshot().slow == 0)
        // With a segment in the warmup the pause stays the limit: a slow warmup is not restarted
        u.before(15)
        #expect(!a.request("s", prefix: "v", number: 1))
        #expect(a.currentSnapshot().warmups == 2)
    }

    /// Measured up to the first delivered video and audio segment; above 2 s the warmup counts as slow and names the
    /// longest response.
    @Test func measurementToVideoAndAudio() throws {
        let u = Timekeeper(), a = u.warmup()
        let beginning = u.now
        a.request("s")
        u.before(0.4)
        #expect(a.delivered("s", prefix: "", name: "master.m3u8", since: beginning) == nil)
        let v = u.now
        a.request("s", prefix: "v", number: 0)
        u.before(0.6)
        #expect(a.delivered("s", prefix: "v", name: "v-0.m4s", since: v) == nil)
        let t = u.now
        a.request("s", prefix: "a2", number: 0)
        u.before(1.5)
        let e = try #require(a.delivered("s", prefix: "a2", name: "a2-0.m4s", since: t))
        #expect(abs(e.seconds - 2.5) < 0.001 && e.longest == "a2-0.m4s" && abs(e.longestSeconds - 1.5) < 0.001)
        // only once per warmup
        #expect(a.delivered("s", prefix: "v", name: "v-1.m4s", since: u.now) == nil)
        let s = a.currentSnapshot()
        #expect(s.lastMs == 2500 && s.maxMs == 2500 && s.slow == 1 && s.measured == 1 && s.sumMs == 2500)
    }

    /// A running stream gives way to one warming up until its first segments are there, at most 2 s.
    @Test func precedenceWaitsForTheWarmupAtMostTwoSeconds() async {
        let u = Timekeeper(), a = u.warmup()
        a.request("running", prefix: "v", number: 0)
        u.before(15)
        a.request("running", prefix: "v", number: 1)   // follows (5 would be a jump)
        // no other warmup: no waiting
        #expect(await a.precedence("running") == 0)
        a.request("new", prefix: "v", number: 0)
        // its own warmup does not hold it up
        #expect(await a.precedence("new") == 0)
        let w = await a.precedence("running")
        #expect(w >= Warmup.precedenceAtMost && w < Warmup.precedenceAtMost + 0.1)
        #expect(a.currentSnapshot().precedenceWaited == w)
    }

    @Test func precedenceEndsWithTheWarmup() async {
        let u = Timekeeper()
        let beginning = u.now
        let delivered = NIOLockedValueBox(false)
        let box = NIOLockedValueBox<Warmup?>(nil)
        // the new stream delivers its first segments after 0.5 s (while the running one waits)
        let a = Warmup(clock: { u.now }) { s in
            u.before(s)
            guard u.now - beginning >= 0.5, !delivered.withLockedValue({ $0 }), let a = box.withLockedValue({ $0 }) else { return }
            delivered.withLockedValue { $0 = true }
            for n in 0..<3 {
                _ = a.delivered("new", prefix: "v", name: "v-\(n).m4s", since: beginning)
                _ = a.delivered("new", prefix: "a2", name: "a2-\(n).m4s", since: beginning)
            }
        }
        box.withLockedValue { $0 = a }
        a.request("new", prefix: "v", number: 0)
        let w = await a.precedence("running")
        #expect(w >= 0.5 && w < 0.6, "\(w)")
    }

    /// During a warmup background reading rests completely and then continues at the rate for one stream.
    @Test func backgroundRestsInWarmup() async {
        let u = Timekeeper()
        let warmup = NIOLockedValueBox(true)
        let b = ReadThrottle(rate: 1_048_576, leadIn: 0, streamRunning: { true }, clock: { u.now }) { s in
            u.before(s)
            // the warmup ends after 1.5 s
            if u.now >= 1001.5 { warmup.withLockedValue { $0 = false } }
        }
        b.warmupActive { warmup.withLockedValue { $0 } }
        let w = await b.read(1 << 20, .tech, follows: true)
        // 1.5 s rest, then 1 s for 1 MiB at 1 MiB/s
        #expect(abs(w - 2.5) < 0.01, "\(w)")
        let s = b.currentSnapshot()
        #expect(abs(s.waitedWarmup - 1.5) < 0.01 && abs(s.waited - 2.5) < 0.01)
        // no warmup, no rest
        #expect(await b.read(0, .tech, follows: true) >= 0)
        #expect(abs(b.currentSnapshot().waitedWarmup - 1.5) < 0.01)
    }

    /// Rests at most `Warmup.seconds`, even if the warmup does not end (query hangs).
    @Test func backgroundRestsAtMostTenSeconds() async {
        let u = Timekeeper()
        let b = ReadThrottle(rate: 1_073_741_824, leadIn: 0, streamRunning: { false }, clock: { u.now }) { s in u.before(s) }
        b.warmupActive { true }
        let w = await b.read(1, .headerChecksum)
        #expect(w >= Warmup.seconds && w < Warmup.seconds + 0.3)
    }

    /// Artificially slow disk: every access waits. The segment requests its range (during warmup also the next one's)
    /// before it reads the first window.
    final class SlowDisk: RangeReader, Speakable, @unchecked Sendable {
        let base: LocalFile
        let events = NIOLockedValueBox<[String]>([])
        let readAloud = NIOLockedValueBox<[Range<UInt64>]>([])
        var size: UInt64 { base.size }
        init(_ base: LocalFile) { self.base = base }
        func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
            events.withLockedValue { $0.append("read") }
            try await Task.sleep(nanoseconds: 2_000_000)
            return try await base.readInto(range)
        }
        func readAloud(_ range: Range<UInt64>) {
            events.withLockedValue { $0.append("before") }
            readAloud.withLockedValue { $0.append(range) }
            base.readAloud(range)
        }
    }

    @Test(.enabled(if: ffmpeg != nil)) func segmentRequestsItsRangeBeforehand() async throws {
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let path = try await HLSTests.testMovie(o)
        let i = try await HLS.index(try LocalFile(path: path))
        #expect(i.sections.count >= 3)

        let without = SlowDisk(try LocalFile(path: path))
        let s1 = try await HLS.segmentStream(i, "v", 1, without).whole()
        #expect(without.readAloud.withLockedValue { $0 } == [i.sections[1].cluster..<i.sections[1].readTo])
        #expect(without.events.withLockedValue { $0.first } == "before")

        let with = SlowDisk(try LocalFile(path: path))
        let s2 = try await HLS.segmentStream(i, "a2", 1, with, stock: true).whole()
        #expect(with.readAloud.withLockedValue { $0 } == [i.sections[1].cluster..<i.sections[1].readTo,
                                                         i.sections[2].cluster..<i.sections[2].readTo])
        #expect(with.events.withLockedValue { Array($0.prefix(2)) } == ["before", "before"])
        // read-ahead does not change the content
        #expect(s1 == (try await HLS.segmentStream(i, "v", 1, try LocalFile(path: path)).whole()))
        #expect(s2 == (try await HLS.segmentStream(i, "a2", 1, try LocalFile(path: path)).whole()))
    }

    @Test func metrics() {
        let u = Timekeeper(), a = u.warmup()
        let beginning = u.now
        a.request("s", prefix: "v", number: 0)
        u.before(2.25)
        _ = a.delivered("s", prefix: "v", name: "v-0.m4s", since: beginning)
        _ = a.delivered("s", prefix: "a2", name: "a2-0.m4s", since: beginning)
        var fetch = MeasuredValues.Fetch(version: "0.3.0", runtime: 1, metrics: Metrics(title: 0, filesPresent: 0, filesMissing: 0),
                                    loadavg: nil, iowait: nil, catalogMs: nil, rss: nil)
        fetch.warmup = a.currentSnapshot()
        var h = ReadThrottle.Status()
        h.waitedWarmup = 1.5
        fetch.backdrop = h
        let w = MetricsTests.values(MeasuredValues.text(MeasuredValues.Status(), fetch))
        #expect(w["cinevia_hls_warmup_total"] == 1 && w["cinevia_hls_warmup_measured_total"] == 1)
        #expect(w["cinevia_hls_warmup_ms"] == 2250 && w["cinevia_hls_warmup_ms_at_most"] == 2250 && w["cinevia_hls_warmup_ms_sum"] == 2250)
        #expect(w["cinevia_hls_warmup_slow_total"] == 1 && w["cinevia_hls_warmup_running"] == 1)
        #expect(w["cinevia_hls_precedence_waited_seconds_total"] == 0 && w["cinevia_background_waited_warmup_seconds_total"] == 1.5)
    }

    /// `FileInDiscImage` passes the hint per section on to the disc image's reader (extents in the disc image).
    @Test func discImagePassesTheHintPerSection() throws {
        final class Memo: RangeReader, Speakable, @unchecked Sendable {
            let size: UInt64 = 1 << 30
            let b = NIOLockedValueBox<[Range<UInt64>]>([])
            func readInto(_ range: Range<UInt64>) async throws -> [UInt8] { [] }
            func readAloud(_ range: Range<UInt64>) { b.withLockedValue { $0.append(range) } }
        }
        let m = Memo()
        let e = DiscImageItem(name: "00001.m2ts", isDirectory: false, size: 300, sections: [.init(position: 10_000, length: 100), .init(position: nil, length: 100),
                                                                              .init(position: 50_000, length: 100)])
        FileInDiscImage(reader: m, item: e).readAloud(50..<250)
        #expect(m.b.withLockedValue { $0 } == [10_050..<10_100, 50_000..<50_050])
    }
}
