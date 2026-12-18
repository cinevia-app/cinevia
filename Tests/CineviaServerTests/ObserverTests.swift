import Foundation
import Logging
import NIOConcurrencyHelpers
import Testing
@testable import cinevia_server

/// Scanning on changes: the observer reports the source only after the idle time, and only for media
/// (not for sidecars the server writes itself).
@Suite(.timeLimit(.minutes(3))) struct ObserverTests {
    static func source() throws -> Catalog.Source {
        let p = NSTemporaryDirectory() + "observer-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: p + "/Series", withIntermediateDirectories: true)
        return Catalog.Source(name: "q", path: p)
    }

    /// Waits up to `seconds` for a report.
    static func message(_ b: Observer, seconds: Double, _ work: () throws -> Void) async throws -> Set<String>? {
        let box = NIOLockedValueBox<Set<String>?>(nil)
        b.start { q in box.withLockedValue { $0 = ($0 ?? []).union(q) } }
        defer { b.stop() }
        try work()
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let r = box.withLockedValue({ $0 }) { return r }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// Deterministic (server session 30): a separate clock stands still until the kernel event has been noted;
    /// only then does the idle time run out. The test waits only for events (kernel, report), never for a fixed
    /// time (previously wall clock: under CI load 8, 20 and once 60 s were not enough).
    /// Server session 71 (Pi 11-25: "38 folders not observable", without paths, one warning per change):
    /// the paths the first time, new ones with a warning, fewer only as a notice; the count per source for `GET /sources`.
    @Test func notObservableFolderWithPaths() throws {
        guard getuid() != 0 else { return }   // chmod has no effect as root
        let q = try Self.source()
        defer { try? FileManager.default.removeItem(atPath: q.path) }
        let a = q.path + "/Film A", b = q.path + "/Film B"
        try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
        chmod(a, 0)
        defer { chmod(a, 0o755); chmod(b, 0o755) }
        let transcript = Transcript()
        let logger = Logger(label: "test.observer") { _ in TranscriptHandler(transcript: transcript) }
        let b0 = try #require(Observer(idle: 30, logger: logger))
        let snapshot = NIOLockedValueBox<[String: [String]]>([:])
        b0.notObservable = { l in snapshot.withLockedValue { $0 = l } }
        func lines() -> [String] { transcript.all.filter { $0.contains("observable") } }

        b0.equalize([q])
        #expect(lines().count == 1)
        #expect(lines().last?.hasPrefix("warning: Observer: 1 folders not observable (") == true)
        #expect(lines().last?.contains(": \(a) (folders need r and x") == true)
        #expect(snapshot.withLockedValue { $0 } == [q.path: [a]])
        // same situation: nothing new in the log
        b0.equalize([q])
        #expect(lines().count == 1)
        // a new placeholder without permissions (as on the Pi when archiving): warning with the new one
        try FileManager.default.createDirectory(atPath: b, withIntermediateDirectories: true)
        chmod(b, 0)
        b0.equalize([q])
        #expect(lines().count == 2 && lines().last?.hasPrefix("warning: Observer: 2 folders") == true && lines().last?.hasSuffix("new: \(b)") == true)
        // one readable again: only a notice
        chmod(a, 0o755)
        b0.equalize([q])
        #expect(lines().last == "notice: Observer: still 1 folders not observable (1 readable again)")
        #expect(snapshot.withLockedValue { $0 } == [q.path: [b]])
        chmod(b, 0o755)
        b0.equalize([q])
        #expect(lines().last == "notice: Observer: all folders observable again" && lines().count == 4)
        #expect(snapshot.withLockedValue { $0 }.isEmpty)
    }

    @Test func atMostFivePathsInLog() throws {
        let transcript = Transcript()
        let b0 = try #require(Observer(idle: 30, logger: Logger(label: "test.observer5") { _ in TranscriptHandler(transcript: transcript) }))
        b0.reportNotObservable((1...7).map { "/q/o\($0)" }, failure: EACCES)
        let z = try #require(transcript.all.last)
        #expect(z.contains("7 folders not observable") && z.contains("/q/o5, ...") && !z.contains("/q/o6"))
    }

    @Test func newMediumIsAfterTheIdleReported() async throws {
        let q = try Self.source()
        defer { try? FileManager.default.removeItem(atPath: q.path) }
        let time = NIOLockedValueBox<Int64>(1_000)
        let clock: @Sendable () -> Int64 = { time.withLockedValue { $0 } }
        let b = try #require(Observer(idle: 30, logger: Logger(label: "test"), clock: clock))
        b.equalize([q])
        #expect(b.count == 2)
        let box = NIOLockedValueBox<Set<String>?>(nil)
        b.start { q in box.withLockedValue { $0 = ($0 ?? []).union(q) } }
        defer { b.stop() }
        try Data(count: 10).write(to: URL(fileURLWithPath: q.path + "/Series/S01E01.mkv"))
        while !b.bookmarkedForTest { try await Task.sleep(for: .milliseconds(20)) }
        // the clock stands still: before the idle time it reports nothing, however often the loop runs
        try await Task.sleep(for: .milliseconds(1500))   // at least one tick of the loop (1 s)
        #expect(box.withLockedValue { $0 } == nil)
        time.withLockedValue { $0 += 30 }
        while box.withLockedValue({ $0 }) == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(box.withLockedValue { $0 } == [q.path])
    }

    @Test func sidecarAloneReportsNothing() async throws {
        let q = try Self.source()
        defer { try? FileManager.default.removeItem(atPath: q.path) }
        let b = try #require(Observer(idle: 1, logger: Logger(label: "test")))
        b.equalize([q])
        let r = try await Self.message(b, seconds: 3) {
            try Data("{}".utf8).write(to: URL(fileURLWithPath: q.path + "/Series/S01E01.mkv.cinevia.json"))
        }
        #expect(r == nil)
    }

    @Test func idleTimeIsAwaited() async throws {
        let q = try Self.source()
        defer { try? FileManager.default.removeItem(atPath: q.path) }
        // Separate clock that stands still (server session 30): with the wall clock, in the full run the loop picked
        // up the report itself after 30 real seconds, before the test looked
        let time = NIOLockedValueBox<Int64>(1_000)
        let clock: @Sendable () -> Int64 = { time.withLockedValue { $0 } }
        let b = try #require(Observer(idle: 30, logger: Logger(label: "test"), clock: clock))
        b.equalize([q])
        try Data(count: 10).write(to: URL(fileURLWithPath: q.path + "/film.mp4"))
        b.start { _ in }
        defer { b.stop() }
        // until the event has arrived (event only, no fixed deadline; the suite has its time limit)
        while !b.bookmarkedForTest { try await Task.sleep(for: .milliseconds(20)) }
        #expect(b.dueForTest(after: 0) == nil)
        #expect(b.dueForTest(after: 31) == [q.path])
    }

    @Test func triggerCollectsMessages() async {
        let a = Trigger()
        await a.report(["/a"])
        await a.report(["/b"])
        #expect(await a.waitFor(seconds: 5) == ["/a", "/b"])
        #expect(await a.waitFor(seconds: 1) == nil)
    }

    /// Network drives (offen.md 50): type from mountinfo (Linux), longest mount point wins.
    @Test func networkDriveFromMountinfo() {
        let text = """
        22 1 179:2 / / rw,noatime shared:1 - ext4 /dev/root rw
        30 22 0:26 / /media rw,relatime shared:5 - ext4 /dev/sda1 rw
        41 30 0:44 / /media/nas rw,relatime shared:9 - nfs4 192.168.178.10:/movies rw,vers=4.2
        42 30 0:45 / /media/with\\040space rw,relatime - cifs //nas/movies rw
        43 22 0:46 / /home/pi/remote rw - fuse.sshfs pi@nas: rw
        """
        let e = Drive.mountinfo(text)
        #expect(e.map(\.point) == ["/", "/media", "/media/nas", "/media/with space", "/home/pi/remote"])
        #expect(Drive.type("/media/nas/Movies/x.mkv", e) == "nfs4")
        #expect(Drive.type("/media/nasa", e) == "ext4")
        #expect(Drive.type("/media/with space", e) == "cifs")
        #expect(Drive.type("/srv", e) == "ext4")
        #expect(Drive.type("/home/pi/remote/a", e).map(Drive.networkTypes.contains) == true)
        #expect(Drive.networkTypes.isDisjoint(with: ["ext4", "btrfs", "xfs", "apfs", "hfs", "fuseblk", "zfs"]))
        // local: the temporary directory
        #expect(Drive.Checker().network(FileManager.default.temporaryDirectory.path) == nil)
    }

    @Test func networkFolderAreNotObserved() throws {
        let o = try Self.source().path
        defer { try? FileManager.default.removeItem(atPath: o) }
        for u in ["local/a", "nas/b/c"] { try FileManager.default.createDirectory(atPath: o + "/" + u, withIntermediateDirectories: true) }
        let q = Catalog.Source(name: "t", path: o)
        let (folder, network) = Observer.folderUnder([q], atMost: 100, network: { $0.hasSuffix("/nas") ? "nfs4" : nil })
        #expect(Set(folder.map(\.path)) == [o, o + "/Series", o + "/local", o + "/local/a"])
        #expect(network.map(\.path) == [o + "/nas"] && network.first?.type == "nfs4")
    }

    @Test func limitFromMaxUserWatches() {
        #expect(Observer.fromWatches("8192\n") == 6144)
        #expect(Observer.fromWatches("1048576\n") == 65536)
        #expect(Observer.fromWatches("10") == 16)
        #expect(Observer.fromWatches(nil) == 8192 && Observer.fromWatches("x") == 8192)
    }
}
