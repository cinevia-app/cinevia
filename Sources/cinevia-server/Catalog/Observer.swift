#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Logging
import NIOConcurrencyHelpers

/// Scan on changes in the sources instead of only on schedule (docs/offen.md 12 and 39).
///
/// One watch per folder of a source: inotify on Linux, kqueue on macOS (FSEvents would only be available
/// with CoreServices). When the kernel reports a folder, the observer rereads it and compares only the
/// media in it (name, size, time) and the subfolders: our own sidecars, `.new` files and
/// hidden entries trigger nothing. After `idle` seconds without further change, and if the
/// changed folders stayed the same on a recheck (a copy is no longer growing), it reports
/// the affected sources. This does not replace the schedule: folders on network drives (NFS, SMB, ...)
/// are not observed at all (`Drive`); there only the schedule applies.
final class Observer: @unchecked Sendable {
    /// At most this many folders (inotify: `max_user_watches`, kqueue: one file descriptor per folder).
    static var maxFolder: Int {
        #if canImport(Darwin)
        var r = rlimit()
        getrlimit(RLIMIT_NOFILE, &r)
        return max(16, min(2048, Int(r.rlim_cur) / 2))
        #else
        return fromWatches(Posix.readFile("/proc/sys/fs/inotify/max_user_watches", atMost: 64).map { String(decoding: $0, as: UTF8.self) })
        #endif
    }

    static var limitSource: String {
        #if canImport(Darwin)
        "RLIMIT_NOFILE"
        #else
        "fs.inotify.max_user_watches, three quarters"
        #endif
    }

    /// Limit from `max_user_watches`: the number applies to all processes of the user, hence three
    /// quarters of it (the rest for other services), at most 65536 (about 1 KB per watch in the
    /// kernel, and every folder is listed again after a scan). 8192 if no readable value.
    static func fromWatches(_ text: String?) -> Int {
        guard let t = text?.split(whereSeparator: { $0 == "\n" || $0 == " " }).first, let n = Int(t), n > 0 else { return 8192 }
        return max(16, min(65536, n * 3 / 4))
    }

    /// Last warned: more folders than the limit (one warning per new situation, not after every scan).
    private var warnedTooMany = false
    /// Folders that were not observable at the last equalize (full path), and whether their paths have already
    /// appeared in the log since startup (server session 71: before, only the count, one warning per change).
    private var notObservableStatus: Set<String>?
    private var pathsNamed = false
    /// The log names at most this many paths per line.
    static let pathsInLog = 5

    /// After every equalize: the unobservable folders per source (path of the source -> full paths), for
    /// `unreadable_folder` in `GET /sources`.
    var notObservable: @Sendable ([String: [String]]) -> Void = { _ in }

    struct Folder {
        var source: String
        var identifier: Int32
        var snapshot: [String: String]
    }

    let idle: Int64
    private let core: Int32
    private let lock = NIOLock()
    private var folder: [String: Folder] = [:]
    private var afterId: [Int32: String] = [:]
    /// Folders changed since the last report, with the state at the last look.
    private var changed: Set<String> = []
    private var lastChange: Int64?
    /// Files (full paths) whose size changed between two looks, not yet reported.
    private var growing: Set<String> = []
    /// Last look per folder (clock in seconds) and folders whose look is pending because of throttling
    /// (write events only, `IN_MODIFY`: a copy reports them constantly).
    private var lastRead: [String: Double] = [:]
    private var later: Set<String> = []
    private var lastLook: Double = 0
    /// This often it rechecks changed folders while the idle time runs, and at most this often per folder
    /// for pure write events.
    static let lookSeconds = 10.0
    static let writeSeconds = 5.0
    private var running = true
    private let logger: Logger

    /// Clock in seconds for the idle time; tests set their own (server session 30: under CI load the
    /// wall clock ran ahead of or behind the test).
    private let clock: @Sendable () -> Int64

    init?(idle: Int64, logger: Logger, clock: @escaping @Sendable () -> Int64 = { Posix.now }) {
        self.idle = max(1, idle)
        self.logger = logger
        self.clock = clock
        #if canImport(Darwin)
        core = kqueue()
        #else
        core = Inotify.create(Inotify.notBlocking | Inotify.cloexec)
        #endif
        guard core >= 0 else { return nil }
    }

    deinit { close(core) }

    func stop() { lock.withLock { running = false } }

    var count: Int { lock.withLock { folder.count } }

    // MARK: Folders

    /// Folder links (full paths) that the last scan followed (LinkRule.swift): the observer descends
    /// into them and observes the target too (inotify and kqueue follow the link when registering).
    var followed: @Sendable () -> Set<String> = { [] }

    /// Media and subfolders of a folder, as they count for the catalog. A link to a folder is listed with
    /// its target: if it appears, disappears or points elsewhere, that is a change.
    static func snapshot(_ path: String) -> [String: String] {
        var r: [String: String] = [:]
        for name in Posix.items(path) where !name.hasPrefix(".") || Posix.conversionFolders.contains(name) {
            let p = path + "/" + name
            guard let i = Posix.info(p) else { continue }
            if i.isDirectory {
                r[name] = Posix.isLink(p) ? "l|" + (Posix.realPath(p) ?? "") : "d"
            } else if i.isFile, ["video", "disc_image", "subtitles"].contains(MediaKind.kind(name)) {
                r[name] = "\(i.size)|\(i.changed)"
            }
        }
        return r
    }

    /// Folders under the sources, breadth first (if there are too many, the deepest are missing). Folders on a
    /// network drive (`network` names the type) are neither observed nor descended into: changes
    /// by other machines raise no event there, and every equalize would list the tree over the
    /// network. They are listed in `network` and stay on the schedule.
    static func folderUnder(_ sources: [Catalog.Source], atMost: Int, followed: Set<String> = [], network: (String) -> String? = { _ in nil })
        -> (folder: [(path: String, source: String)], network: [(path: String, type: String)]) {
        var r: [(String, String)] = []
        var onNetwork: [(String, String)] = []
        var row = sources.filter { Posix.info($0.path)?.isDirectory == true }.map { ($0.path, $0.path) }
        var i = 0
        while i < row.count, r.count < atMost {
            let (p, q) = row[i]
            i += 1
            if let t = network(p) { onNetwork.append((p, t)); continue }
            r.append((p, q))
            for name in Posix.items(p) where !name.hasPrefix(".") || Posix.conversionFolders.contains(name) {
                let u = p + "/" + name
                // Folder links only if the scan followed them (loops are already ruled out there)
                if Posix.info(u)?.isDirectory == true, !Posix.isLink(u) || followed.contains(u) { row.append((u, q)) }
            }
        }
        return (r, onNetwork)
    }

    /// Folders on network drives at the last equalize (path and type), for log and schedule.
    private(set) var network: [(path: String, type: String)] {
        get { lock.withLock { networkStatus } }
        set { lock.withLock { networkStatus = newValue } }
    }
    private var networkStatus: [(path: String, type: String)] = []

    /// Align the observed folders with the state of the sources (after every scan).
    func equalize(_ sources: [Catalog.Source]) {
        let limit = Self.maxFolder
        // One more than the limit shows whether some are missing
        let checker = Drive.Checker()
        let (found, onNetwork) = Self.folderUnder(sources, atMost: limit + 1, followed: followed(), network: checker.network)
        var expected = found
        let newOnNetwork = onNetwork.map(\.path) != network.map(\.path)
        network = onNetwork
        if newOnNetwork, !onNetwork.isEmpty {
            logger.notice("Observer: \(onNetwork.map { "\($0.path) (\($0.type))" }.joined(separator: ", ")) on a network drive, there only on schedule")
        }
        let tooMany = expected.count > limit
        if tooMany { expected.removeLast() }
        var failed: [(path: String, source: String)] = []
        var failure: Int32 = 0
        let expectedPaths = Set(expected.map(\.path))
        lock.withLock {
            for (p, o) in folder where !expectedPaths.contains(p) {
                removeItem(o.identifier)
                folder[p] = nil
                afterId[o.identifier] = nil
            }
            for (p, q) in expected where folder[p] == nil {
                guard let k = add(p) else { failed.append((p, q)); failure = errno; continue }
                folder[p] = Folder(source: q, identifier: k, snapshot: Self.snapshot(p))
                afterId[k] = p
            }
        }
        if tooMany, lock.withLock({ !warnedTooMany }) {
            logger.warning("Observer: more than \(limit) folders in the sources, the deepest only on schedule (limit from \(Self.limitSource))")
        }
        lock.withLock { warnedTooMany = tooMany }
        reportNotObservable(failed.map(\.path), failure: failure)
        notObservable(Dictionary(grouping: failed, by: \.source).mapValues { $0.map(\.path).sorted() })
    }

    /// Log about unobservable folders (usually the service lacks r or x, e.g. a 0700 folder of another
    /// user that someone is filling): the first time per start, the count and the first paths as a warning; if
    /// more are added later, a warning with the new ones; if there are fewer, only a notice with the count.
    func reportNotObservable(_ paths: [String], failure: Int32) {
        let new = Set(paths)
        let (old, named) = lock.withLock { () -> (Set<String>?, Bool) in
            let r = (notObservableStatus, pathsNamed)
            notObservableStatus = new
            if !new.isEmpty { pathsNamed = true }
            return r
        }
        func list(_ l: Set<String>) -> String {
            let s = l.sorted()
            return s.prefix(Self.pathsInLog).joined(separator: ", ") + (s.count > Self.pathsInLog ? ", ..." : "")
        }
        let reason = String(cString: strerror(failure))
        if !new.isEmpty, !named {
            logger.warning("Observer: \(new.count) folders not observable (\(reason)), only on schedule: \(list(new)) (folders need r and x for the service, see docs/operations.md on source permissions)")
        } else if !new.subtracting(old ?? []).isEmpty {
            logger.warning("Observer: \(new.count) folders not observable (\(reason)), only on schedule; new: \(list(new.subtracting(old ?? [])))")
        } else if let old, new.count < old.count {
            if new.isEmpty {
                logger.notice("Observer: all folders observable again")
            } else {
                logger.notice("Observer: still \(new.count) folders not observable (\(old.count - new.count) readable again)")
            }
        }
    }

    #if canImport(Darwin)
    private func add(_ p: String) -> Int32? {
        let fd = open(p, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var e = kevent(ident: UInt(fd), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR),
                       fflags: UInt32(NOTE_WRITE | NOTE_DELETE | NOTE_RENAME | NOTE_EXTEND), data: 0, udata: nil)
        guard kevent(core, &e, 1, nil, 0, nil) == 0 else { close(fd); return nil }
        return fd
    }

    private func removeItem(_ k: Int32) { close(k) }   // closing removes the event from the kqueue
    #else
    private func add(_ p: String) -> Int32? {
        let wd = Inotify.observe(core, p, Inotify.mask)
        return wd >= 0 ? wd : nil
    }

    private func removeItem(_ k: Int32) { _ = Inotify.removeItem(core, k) }
    #endif

    // MARK: Events

    /// A folder has changed (according to the kernel): reread it, compare media. `onlyWritten`: the
    /// event was only a write to a file; then at most every `writeSeconds` per folder.
    private func reported(_ k: Int32?, onlyWritten: Bool = false) {
        lock.withLock {
            let targets = k.map { afterId[$0].map { [$0] } ?? [] } ?? Array(folder.keys)
            let clock = RequestLimit.clock()
            for p in targets {
                if onlyWritten, let g = lastRead[p], clock - g < Self.writeSeconds { later.insert(p); continue }
                lookUp(p, clock: clock)
            }
        }
    }

    /// Under the lock: reread the folder; if changed, mark it and collect growing files.
    @discardableResult
    private func lookUp(_ p: String, clock: Double) -> Bool {
        lastRead[p] = clock
        later.remove(p)
        guard var o = folder[p] else { return false }
        let new = Self.snapshot(p)
        guard new != o.snapshot else { return false }
        for n in Self.grown(old: o.snapshot, new: new) { growing.insert(p + "/" + n) }
        o.snapshot = new
        folder[p] = o
        changed.insert(p)
        lastChange = self.clock()
        return true
    }

    /// Files present in both states whose size has changed (copy in progress).
    static func grown(old: [String: String], new: [String: String]) -> [String] {
        new.compactMap { name, w in
            guard w != "d", !w.hasPrefix("l|"), let a = old[name], a != "d", !a.hasPrefix("l|"), a != w,
                  a.split(separator: "|").first != w.split(separator: "|").first else { return nil }
            return name
        }.sorted()
    }

    /// On each loop tick: catch up on throttled folders and, while the idle time runs, recheck the
    /// changed ones every `lookSeconds` (under kqueue a copy reports no growth).
    private func tick() -> Set<String> {
        lock.withLock {
            let clock = RequestLimit.clock()
            for p in later where clock - (lastRead[p] ?? 0) >= Self.writeSeconds { lookUp(p, clock: clock) }
            if clock - lastLook >= Self.lookSeconds {
                lastLook = clock
                for p in changed { lookUp(p, clock: clock) }
            }
            let w = growing
            growing = []
            return w
        }
    }

    /// For tests: like a kernel event for all folders (on Linux `IN_MODIFY` on overwrite).
    func reportedForTest(onlyWritten: Bool = false) { reported(nil, onlyWritten: onlyWritten) }

    /// For tests: run one tick as if `lookSeconds` had passed.
    func tickForTest() -> Set<String> {
        lock.withLock { lastLook = 0; for p in later { lastRead[p] = 0 } }
        return tick()
    }

    /// Reads events until `stop`; on its own thread.
    /// `growing`: files whose size changed between two looks (full paths).
    func start(report: @escaping @Sendable (Set<String>) -> Void, growing: @escaping @Sendable (Set<String>) -> Void = { _ in }) {
        DispatchQueue(label: "observer").async { [self] in
            while lock.withLock({ running }) {
                waitOnEvents()
                let w = tick()
                if !w.isEmpty { growing(w) }
                if let sources = due() { report(sources) }
            }
        }
    }

    #if canImport(Darwin)
    private func waitOnEvents() {
        let empty = kevent(ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: nil)
        var events: [kevent] = Array(repeating: empty, count: 64)
        var deadline = timespec(tv_sec: 1, tv_nsec: 0)
        let n = kevent(core, nil, 0, &events, Int32(events.count), &deadline)
        guard n > 0 else { return }
        for e in events.prefix(Int(n)) { reported(Int32(e.ident)) }
    }
    #else
    private func waitOnEvents() {
        var p = pollfd(fd: core, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 1000) > 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let n = buffer.withUnsafeMutableBytes { read(core, $0.baseAddress, $0.count) }
        guard n > 0 else { return }
        var i = 0, ids = Set<Int32>(), written = Set<Int32>(), overflow = false
        while i + 16 <= n {
            // struct inotify_event { int wd; uint32_t mask; uint32_t cookie; uint32_t len; char name[]; }
            let wd = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: Int32.self) }
            let mask = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i + 4, as: UInt32.self) }
            let length = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i + 12, as: UInt32.self) }
            if mask & Inotify.overflow != 0 { overflow = true }
            else if mask & Inotify.method != 0 { }
            else if mask & ~(Inotify.written | Inotify.isFolder) == 0 { written.insert(wd) }
            else { ids.insert(wd) }
            i += 16 + Int(length)
        }
        if overflow { reported(nil) }
        for k in ids { reported(k) }
        for k in written.subtracting(ids) { reported(k, onlyWritten: true) }
    }
    #endif

    /// Sources whose changes are `idle` seconds old and stayed the same on a recheck.
    private func due(now: Int64? = nil) -> Set<String>? {
        let now = now ?? clock()
        return lock.withLock {
            guard let l = lastChange, now - l >= idle else { return nil }
            // Is something still growing (kqueue does not report a file growing)? Then keep waiting.
            var still = true
            for p in changed {
                guard var o = folder[p] else { continue }
                let new = Self.snapshot(p)
                if new != o.snapshot {
                    for n in Self.grown(old: o.snapshot, new: new) { growing.insert(p + "/" + n) }
                    o.snapshot = new; folder[p] = o; still = false
                }
            }
            if !still {
                lastChange = now
                return nil
            }
            let sources = Set(changed.compactMap { folder[$0]?.source })
            changed = []
            lastChange = nil
            return sources.isEmpty ? nil : sources
        }
    }

    /// Is a scan pending for the source `source` (path) after the idle time because something changed in one of
    /// its folders? Seconds until the end of the idle time, otherwise nil (server session 41: a file is missing at
    /// its path while it is being played). First rechecks the folder of `file` (full path) itself,
    /// so that a kernel event the loop has not picked up yet already counts; if the folder is gone
    /// (whole folder moved), the next observed one above it.
    func pending(source: String, file: String) -> Int64? {
        lock.withLock {
            var p = String(file[..<(file.lastIndex(of: "/") ?? file.endIndex)])
            while folder[p] == nil, p.count > source.count, let i = p.lastIndex(of: "/") { p = String(p[..<i]) }
            if folder[p] != nil { lookUp(p, clock: RequestLimit.clock()) }
            guard let l = lastChange, changed.contains(where: { folder[$0]?.source == source }) else { return nil }
            return max(0, idle - (clock() - l))
        }
    }

    /// For tests: pretend `idle` seconds have passed.
    func dueForTest(after seconds: Int64) -> Set<String>? { due(now: clock() + seconds) }
    /// A change is recorded (waiting for the idle time) without picking it up.
    var bookmarkedForTest: Bool { lock.withLock { lastChange != nil } }
}

#if !canImport(Darwin)
/// inotify(7) without a header: the three calls and the constants from `<sys/inotify.h>` (stable ABI,
/// the same in glibc and musl); this way the static musl binary needs no C module of its own.
@_silgen_name("inotify_init1") private func c_inotify_init1(_ flags: Int32) -> Int32
@_silgen_name("inotify_add_watch") private func c_inotify_add_watch(_ fd: Int32, _ path: UnsafePointer<CChar>, _ mask: UInt32) -> Int32
@_silgen_name("inotify_rm_watch") private func c_inotify_rm_watch(_ fd: Int32, _ wd: Int32) -> Int32

enum Inotify {
    static func create(_ flags: Int32) -> Int32 { c_inotify_init1(flags) }
    static func observe(_ fd: Int32, _ path: String, _ mask: UInt32) -> Int32 { c_inotify_add_watch(fd, path, mask) }
    static func removeItem(_ fd: Int32, _ wd: Int32) -> Int32 { c_inotify_rm_watch(fd, wd) }

    static let notBlocking: Int32 = 0o4000
    static let cloexec: Int32 = 0o2000000
    // IN_MODIFY, IN_CLOSE_WRITE, IN_MOVED_FROM, IN_MOVED_TO, IN_CREATE, IN_DELETE, IN_DELETE_SELF, IN_MOVE_SELF,
    // IN_ONLYDIR. IN_MODIFY (server session 22): a copy over a file the catalog knows reports
    // nothing else until the end; throttled (`writeSeconds`).
    static let mask: UInt32 = 0x2 | 0x8 | 0x40 | 0x80 | 0x100 | 0x200 | 0x400 | 0x800 | 0x0100_0000
    static let written: UInt32 = 0x2
    /// IN_ISDIR: the event concerns a subfolder.
    static let isFolder: UInt32 = 0x4000_0000
    static let overflow: UInt32 = 0x4000
    /// IN_IGNORED: watch removed (folder gone); the next equalize cleans up.
    static let method: UInt32 = 0x8000
}
#endif

/// Wakes the scan loop: after `seconds` (schedule, `nil`) or as soon as the observer reports sources
/// (their paths). Reports during a run accumulate for the next one.
actor Trigger {
    private var open: Set<String> = []
    private var waiting: (number: Int, continuation: CheckedContinuation<Set<String>?, Never>)?
    private var number = 0

    func report(_ sources: Set<String>) {
        open.formUnion(sources)
        guard let w = waiting else { return }
        waiting = nil
        let r = open
        open = []
        w.continuation.resume(returning: r)
    }

    /// `seconds` 0: wait for reports only.
    func waitFor(seconds: Int) async -> Set<String>? {
        if !open.isEmpty {
            let r = open
            open = []
            return r
        }
        number += 1
        let n = number
        return await withCheckedContinuation { c in
            waiting = (n, c)
            if seconds > 0 {
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                    self.expired(n)
                }
            }
        }
    }

    private func expired(_ n: Int) {
        guard let w = waiting, w.number == n else { return }
        waiting = nil
        w.continuation.resume(returning: nil)
    }
}
