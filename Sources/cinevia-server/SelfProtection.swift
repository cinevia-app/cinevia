import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import NIOPosix

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// Self-protection in continuous operation (server session 31, task 25 item 3): space, watchdog, crash.
// docs/server.md "Self-protection", docs/operations.md.

/// Space in the data folder and for the backups. Below `atLeast` free bytes the server does not
/// ingest, does not back up and accepts no results, instead of failing on a full disk in the middle of
/// writing; `GET /health` names the reason. Checked periodically (`check`) and before every result.
final class SpaceWatch: Sendable {
    struct Folder: Sendable { let path: String; let reason: HealthReason }
    /// Change for the log: space became low (with free bytes) or is sufficient again.
    struct Change: Sendable, Equatable { let path: String; let reason: HealthReason; let freeSpace: Int64; let tight: Bool }
    /// Too little space for a result (upload): message `space_low`.
    struct Defect: Error { let message: Message }

    let folder: [Folder]
    let atLeast: Int64
    let freeSpace: @Sendable (String) -> Int64?
    private let tight = NIOLockedValueBox<[String: Int64]>([:])   // reason -> free
    /// Different path per reason since startup (`backup_folder` via the API, server session 59).
    private let redirected = NIOLockedValueBox<[String: String]>([:])

    func redirect(_ reason: HealthReason, after path: String) {
        redirected.withLockedValue { $0[reason.rawValue] = path }
    }

    func path(_ o: Folder) -> String { redirected.withLockedValue { $0[o.reason.rawValue] } ?? o.path }

    init(folder: [Folder], atLeast: Int64, freeSpace: @escaping @Sendable (String) -> Int64? = SpaceWatch.freeToPresent) {
        self.folder = folder
        self.atLeast = atLeast
        self.freeSpace = freeSpace
    }

    /// Free bytes of the folder or, as long as it does not exist (backups before the first one), of the nearest
    /// existing parent folder.
    @Sendable static func freeToPresent(_ path: String) -> Int64? {
        var p = path
        while true {
            if let f = Posix.freeSpace(p) { return f }
            guard let i = p.lastIndex(of: "/"), p != "/" else { return nil }
            p = i == p.startIndex ? "/" : String(p[..<i])
        }
    }

    /// Checks all folders; returns what has changed since the last time.
    @discardableResult
    func check() -> [Change] {
        var change: [Change] = []
        for o in folder {
            let path = path(o)
            guard let f = freeSpace(path) else { continue }
            let nowTight = f < atLeast
            tight.withLockedValue { k in
                let before = k[o.reason.rawValue] != nil
                if nowTight { k[o.reason.rawValue] = f } else { k[o.reason.rawValue] = nil }
                if nowTight != before { change.append(Change(path: path, reason: o.reason, freeSpace: f, tight: nowTight)) }
            }
        }
        return change
    }

    func isTight(_ reason: HealthReason) -> Bool { tight.withLockedValue { $0[reason.rawValue] != nil } }

    /// `space_low` with the numbers if there is too little space for `reason`, otherwise nil.
    func shortage(_ reason: HealthReason) -> Message? {
        guard let f = tight.withLockedValue({ $0[reason.rawValue] }), let o = folder.first(where: { $0.reason == reason }) else { return nil }
        return Self.message(path(o), f, atLeast: atLeast)
    }

    /// Low-space reasons in the order of the folders.
    var reasons: [HealthReason] {
        let k = tight.withLockedValue { $0 }
        return folder.map(\.reason).filter { k[$0.rawValue] != nil }
    }

    /// Is there enough space in `path` for `bytes` and then still `atLeast`? Otherwise `Defect`.
    func suffices(_ path: String, bytes: Int64) throws(Defect) {
        guard let f = freeSpace(path), f - bytes < atLeast else { return }
        throw Defect(message: Self.message(path, f, atLeast: atLeast))
    }

    static func message(_ path: String, _ freeSpace: Int64, atLeast: Int64) -> Message {
        Message("space_low", ["folder": .text(path), "free_gb": .number((Double(freeSpace) / 1e8).rounded() / 10),
                                "at_least_gb": .number((Double(atLeast) / 1e8).rounded() / 10)])
    }

    func message(_ w: Change) -> String {
        if w.tight {
            let was = w.reason == .backupSpaceLow ? "the daily backup is skipped" : "not ingesting and not accepting results"
            return Self.message(w.path, w.freeSpace, atLeast: atLeast).text + "; \(was) until there is space again"
        }
        return "Enough space again in \(w.path) (\(String(String((Double(w.freeSpace) / 1e8).rounded() / 10).map { $0 == "." ? "," : $0 })) GB free)"
    }
}

/// Marker in the data folder while the server is running. If it is still there at startup, the previous
/// run ended without a clean shutdown (crash, watchdog, power loss): event in `/audit`.
enum CrashMarker {
    static let file = "running"

    /// Sets the marker; returns the content of the old one if it was still there (`start=<iso> pid=<n>`).
    static func set(_ data: String, now: Int64) -> String? {
        let path = data + "/" + file
        let old = Posix.readFile(path, atMost: 4096).map { String(decoding: $0, as: UTF8.self) }
        try? Posix.writeAtomic(path, Array("start=\(TimeFormat.iso(now)) pid=\(getpid())\n".utf8))
        return old.map { $0.withoutBorder(" \n\t") }
    }

    /// On a clean exit (SIGTERM, SIGINT).
    static func removeItem(_ data: String) { Posix.delete(data + "/" + file) }
}

/// Notifications to systemd (sd_notify, without libsystemd): `READY=1` after startup, `WATCHDOG=1` periodically,
/// `STOPPING=1` at exit. Without `NOTIFY_SOCKET` (no systemd, `Type=simple`) nothing happens.
enum Systemd {
    /// Stored as text in the binary (longer than 15 bytes, so not hidden as a short string in the code).
    /// The install and update scripts look for it to tell that the binary serves the watchdog, and only
    /// then write the drop-in with `Type=notify`; the scripts (e.g. scripts/linux/gemeinsam.sh) grep for
    /// the exact text, so it stays German. Appears in `systemctl status`.
    static let ready = "STATUS=running, reports to the watchdog (sd_notify)"
    /// One notification to the socket from `NOTIFY_SOCKET` (path, or abstract with `@`); true if sent.
    @discardableResult
    static func report(_ text: String, socket target: String? = ProcessInfo.processInfo.environment["NOTIFY_SOCKET"]) -> Bool {
        guard let target, !target.isEmpty else { return false }
        var name = Array(target.utf8)
        if name.first == UInt8(ascii: "@") { name[0] = 0 }
        var address = sockaddr_un()
        let space = MemoryLayout.size(ofValue: address.sun_path)
        guard name.count < space, let offset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
        let length = offset + name.count + (name.first == 0 ? 0 : 1)
        #if canImport(Darwin)
        address.sun_len = UInt8(length)
        let type = SOCK_DGRAM
        #elseif canImport(Glibc)
        let type = Int32(SOCK_DGRAM.rawValue)
        #else
        let type = SOCK_DGRAM
        #endif
        let fd = socket(AF_UNIX, type, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let data = Array(text.utf8)
        let n = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { a in
                data.withUnsafeBytes { sendto(fd, $0.baseAddress, data.count, 0, a, socklen_t(length)) }
            }
        }
        return n == data.count
    }

    /// Watchdog interval in seconds from `WATCHDOG_USEC` (and `WATCHDOG_PID`, if set, equal to this
    /// process); nil without a watchdog.
    static func watchdogSeconds(_ environment: [String: String] = ProcessInfo.processInfo.environment, pid: Int32 = getpid()) -> Double? {
        guard let us = environment["WATCHDOG_USEC"].flatMap({ Double($0) }), us > 0 else { return nil }
        if let p = environment["WATCHDOG_PID"].flatMap({ Int32($0) }), p != pid { return nil }
        return us / 1_000_000
    }
}

/// Sign of life for the watchdog: do all event loops respond and can the database lock be acquired,
/// each within `timeLimit`? If one hangs, `WATCHDOG=1` is not sent and systemd restarts the
/// service. The check itself never hangs: it only waits for flags.
enum Liveness {
    /// Dedicated thread for the database probe, outside of Dispatch: its threads (global as well as
    /// serial queues) share a limited number, and when they are all busy the sign of life would be
    /// missing although nothing hangs (happened several times in CI under full load). If the database
    /// hangs, further probes wait behind it here; until systemd restarts, that is at most three.
    static let probe: NIOThreadPool = {
        let p = NIOThreadPool(numberOfThreads: 1)
        p.start()
        return p
    }()

    static func check(loops: [@Sendable (@escaping @Sendable () -> Void) -> Void], database: @escaping @Sendable () -> Void,
                        timeLimit: Double) async -> (ok: Bool, attached: [String]) {
        let done = NIOLockedValueBox<Set<Int>>([])
        for (i, s) in loops.enumerated() { s { _ = done.withLockedValue { $0.insert(i) } } }
        let db = loops.count
        probe.submit { _ in database(); _ = done.withLockedValue { $0.insert(db) } }
        let end = Date().addingTimeInterval(timeLimit)
        while Date() < end {
            if done.withLockedValue({ $0.count }) == loops.count + 1 { return (true, []) }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        let f = done.withLockedValue { $0 }
        var attached = (0..<loops.count).filter { !f.contains($0) }.map { "event loop \($0)" }
        if !f.contains(db) { attached.append("database") }
        return (attached.isEmpty, attached)
    }
}
