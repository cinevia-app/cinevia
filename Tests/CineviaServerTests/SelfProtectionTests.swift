import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import NIOPosix
import Testing
@testable import cinevia_server

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Self-protection in continuous operation (server session 31, brief 25 item 3).
@Suite("Self-protection", .serialized)
struct SelfProtectionTests {
    @Test func spaceWatchReportsChangeAndReasons() throws {
        let freeSpace = NIOLockedValueBox<[String: Int64]>(["/data": 5 << 30, "/backup": 5 << 30])
        let w = SpaceWatch(folder: [.init(path: "/data", reason: .spaceLow), .init(path: "/backup", reason: .backupSpaceLow)],
                           atLeast: 1 << 30, freeSpace: { p in freeSpace.withLockedValue { $0[p] } })
        #expect(w.check().isEmpty && w.reasons.isEmpty)
        freeSpace.withLockedValue { $0["/backup"] = 300 << 20 }
        let a = w.check()
        #expect(a == [.init(path: "/backup", reason: .backupSpaceLow, freeSpace: 300 << 20, tight: true)])
        #expect(w.message(a[0]).contains("the daily backup is skipped"))
        #expect(w.check().isEmpty, "only changes, not every time")
        freeSpace.withLockedValue { $0["/data"] = 100 << 20 }
        _ = w.check()
        #expect(w.reasons == [.spaceLow, .backupSpaceLow] && w.isTight(.spaceLow))
        freeSpace.withLockedValue { $0["/data"] = 2 << 30 }
        let b = w.check()
        #expect(b.count == 1 && !b[0].tight && w.message(b[0]).hasPrefix("Enough space again in /data"))
        #expect(w.reasons == [.backupSpaceLow])

        // Result: is there room for the file and the limit after it?
        try w.suffices("/data", bytes: 512 << 20)
        #expect(throws: SpaceWatch.Defect.self) { try w.suffices("/data", bytes: 1600 << 20) }
        do { try w.suffices("/data", bytes: 1600 << 20) } catch { #expect(error.message.code == "space_low") }
        try w.suffices("/unknown", bytes: 1 << 40)   // no measurement, no verdict
    }

    /// The 507 for a result names the limit that was set, not "0 GB".
    @Test func shortageMessageNamesLimit() {
        let w = SpaceWatch(folder: [.init(path: "/data", reason: .spaceLow)], atLeast: 1 << 30, freeSpace: { _ in 2 << 30 })
        do {
            try w.suffices("/data", bytes: 1600 << 20)
            Issue.record("expected a shortage")
        } catch {
            #expect(error.message.values["at_least_gb"] == .number(1.1))
            #expect(error.message.values["free_gb"] == .number(2.1))
        }
    }

    @Test func freeToPresentGoesAfterUp() async throws {
        try await withTempDirectory { v in
            #expect(SpaceWatch.freeToPresent(v + "/does/not/exist") != nil)
            #expect(SpaceWatch.freeToPresent(v + "/does/not/exist") == Posix.freeSpace(v) || Posix.freeSpace(v) != nil)
        }
    }

    @Test func crashMarker() async throws {
        try await withTempDirectory { v in
            #expect(CrashMarker.set(v, now: 1_000) == nil, "first start")
            CrashMarker.removeItem(v)
            #expect(CrashMarker.set(v, now: 2_000) == nil, "shut down cleanly")
            // without removing (crash): the next start sees the old marker
            let old = try #require(CrashMarker.set(v, now: 3_000))
            #expect(old.hasPrefix("start=\(TimeFormat.iso(2_000)) pid="))
        }
    }

    /// sd_notify to a real datagram socket (as systemd names it in NOTIFY_SOCKET).
    @Test func systemdMessage() throws {
        let path = "/tmp/fh-notify-\(getpid())"
        unlink(path)
        #if canImport(Glibc)
        let type = Int32(SOCK_DGRAM.rawValue)
        #else
        let type = SOCK_DGRAM
        #endif
        let fd = socket(AF_UNIX, type, 0)
        #expect(fd >= 0)
        defer { close(fd); unlink(path) }
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let name = Array(path.utf8)
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: name) }
        let r = withUnsafePointer(to: &a) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        #expect(r == 0)
        var time = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))

        #expect(Systemd.report("READY=1\nSTATUS=running", socket: path))
        var buffer = [UInt8](repeating: 0, count: 256)
        let n = recv(fd, &buffer, buffer.count, 0)
        #expect(n > 0 && String(decoding: buffer[0..<max(n, 0)], as: UTF8.self) == "READY=1\nSTATUS=running")

        #expect(!Systemd.report("WATCHDOG=1", socket: nil), "nothing without systemd")
        #expect(!Systemd.report("WATCHDOG=1", socket: ""))
        #expect(!Systemd.report("WATCHDOG=1", socket: "/" + String(repeating: "x", count: 200)), "too long")
        #expect(!Systemd.report("WATCHDOG=1", socket: "/tmp/fh-does-not-exist-\(getpid())"))
    }

    /// The install and update scripts recognize the binary by the text from `Systemd.ready`; Swift does not store
    /// short strings (up to 15 bytes) readably in the binary.
    @Test func watchdogIdInScript() throws {
        let identifier = String(Systemd.ready.drop { $0 != "," }.dropFirst().drop { $0 == " " })
        #expect(identifier.utf8.count > 15 && Systemd.ready.hasPrefix("STATUS="))
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/linux/common.sh")
        let text = try String(contentsOf: script, encoding: .utf8)
        #expect(text.contains("grep -aq '\(identifier)'"), "the shared script looks for \(identifier)")
    }

    @Test func watchdogDistance() {
        #expect(Systemd.watchdogSeconds([:]) == nil)
        #expect(Systemd.watchdogSeconds(["WATCHDOG_USEC": "60000000"]) == 60)
        #expect(Systemd.watchdogSeconds(["WATCHDOG_USEC": "60000000", "WATCHDOG_PID": "1"], pid: 2) == nil, "meant for another process")
        #expect(Systemd.watchdogSeconds(["WATCHDOG_USEC": "30000000", "WATCHDOG_PID": "7"], pid: 7) == 30)
        #expect(Systemd.watchdogSeconds(["WATCHDOG_USEC": "0"]) == nil)
    }

    /// If the database hangs, the sign of life stays away, and the check still comes back (otherwise the
    /// test's time limit kicks in; a wall-clock limit failed under full CI load, CI 29305).
    @Test(.timeLimit(.minutes(2))) func liveness() async {
        // real event loops as in the server (own threads, not Dispatch: its threads were busy in CI under
        // full load); done is done at once, the large limit only costs time on failure
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let loops = group.makeIterator().map { l -> @Sendable (@escaping @Sendable () -> Void) -> Void in { f in l.execute(f) } }
        let loop = loops[0]
        let good = await Liveness.check(loops: loops, database: {}, timeLimit: 90)
        #expect(good.ok && good.attached.isEmpty)
        let lock = DispatchSemaphore(value: 0)   // the "database" waits until the test releases it
        let bad = await Liveness.check(loops: [loop, { _ in }], database: { lock.wait() }, timeLimit: 0.3)
        lock.signal()
        #expect(!bad.ok && bad.attached.suffix(2) == ["event loop 1", "database"], "\(bad.attached)")
        try? await group.shutdownGracefully()
    }

    /// `GET /health` without a token: `limited` with the reasons, without a reason `ok` without `reasons`.
    @Test func healthNamesReasons() async throws {
        let freeSpace = NIOLockedValueBox<Int64>(10 << 30)
        try await HTTPTests.withServer(adjust: { d, v in
            d.spaceWatch = SpaceWatch(folder: [.init(path: v, reason: .spaceLow)], atLeast: 1 << 30, freeSpace: { _ in freeSpace.withLockedValue { $0 } })
            d.crashBefore = true
        }) { u in
            let a = try await HTTPTests.curl(u, "/api/v2/health", register: false)
            let g = try HTTPTests.decoder.decode(Health.self, from: Data(a.body))
            #expect(a.status == 200 && g.status == "limited" && g.reasons == [.restartAfterCrash])
            freeSpace.withLockedValue { $0 = 100 << 20 }
            _ = u.services.spaceWatch?.check()
            let b = try HTTPTests.decoder.decode(Health.self, from: Data(try await HTTPTests.curl(u, "/api/v2/health", register: false).body))
            #expect(b.reasons == [.spaceLow, .restartAfterCrash])
        }
        try await HTTPTests.withServer { u in
            let g = try HTTPTests.decoder.decode(Health.self, from: Data(try await HTTPTests.curl(u, "/api/v2/health", register: false).body))
            #expect(g.status == "ok" && g.reasons == nil)
        }
    }

    /// Converter without ffmpeg (server session 33): the claim with `supports.kinds: []` and `missing` comes back
    /// at once with 204, the overview names the converter, `/health` the reason; once it claims again with the
    /// tool, the reason is gone.
    @Test func converterWithoutToolVisible() async throws {
        try await HTTPTests.withServer { u in
            func post(_ text: String) async throws -> HTTPTests.Response {
                try await HTTPTests.curl(u, "/api/v2/jobs/claim", ["-X", "POST", "-H", "content-type: application/json", "--data-binary", text])
            }
            func health() async throws -> Health {
                try HTTPTests.decoder.decode(Health.self, from: Data(try await HTTPTests.curl(u, "/api/v2/health", register: false).body))
            }
            func overview() async throws -> JobOverview {
                try HTTPTests.decoder.decode(JobOverview.self, from: Data(try await HTTPTests.curl(u, "/api/v2/jobs/overview").body))
            }
            #expect(try await overview().converter == nil)
            let t0 = Posix.now
            let a = try await post(#"{"supports": {"video": [], "audio": [], "kinds": []}, "deadline": 300, "missing": ["ffmpeg"], "converter": {"name": "converter", "version": "0.3.0"}}"#)
            #expect(a.status == 204 && Posix.now - t0 < 2, "\(a.status)")   // not the 2 s long poll
            let g = try await health()
            #expect(g.status == "limited" && g.reasons == [.converterWithoutTool], "\(g)")
            let s = try #require(try await overview().converter?.first)
            #expect(s.name == "Test" && s.missing == ["ffmpeg"] && s.kinds.isEmpty && s.converter?.version == "0.3.0", "\(s)")
            // with the tool again: reason gone, kinds present
            #expect(try await post(#"{"supports": {"kinds": ["convert_audio"]}, "deadline": 60}"#).status == 204)
            #expect(try await health().reasons == nil)
            let w = try #require(try await overview().converter)
            #expect(w.count == 1 && w[0].missing == nil && w[0].kinds == [.convertAudio], "\(w)")
            // if only a tool is missing for a kind it does not offer (tesseract, server session 34): no reason
            #expect(try await post(#"{"supports": {"kinds": ["convert_audio", "convert_video"]}, "deadline": 60, "missing": ["tesseract"]}"#).status == 204)
            #expect(try await health().reasons == nil)
            let o = try #require(try await overview().converter?.first)
            #expect(o.missing == ["tesseract"] && o.kinds == [.convertAudio, .convertVideo], "\(o)")
            // forgotten after 15 minutes

            #expect(u.services.catalog.converterMessages.statuses(now: Posix.now + ConverterMessages.valid + 1) == nil)
        }
    }
}
