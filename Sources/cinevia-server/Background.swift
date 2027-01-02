#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CSQLite
import Dispatch
import Foundation
import NIOConcurrencyHelpers
import NIOPosix

/// Threads for background work with low priority (server session 43, task 37 item 2,
/// docs/server.md "stream priority").
///
/// Reading technical data, header checksums, checksums and the daily backup read and compute here, not on the threads
/// of Swift concurrency: HLS segments and other requests also run there, and their priority must not
/// drop. Each thread lowers its own priority once at start:
/// - Linux: `setpriority` to nice 10 and `ioprio_set` to "best effort", level 7 (the lowest of this class),
///   both only for this thread. Not the class "idle": under constant foreign load (on the Pi: GitLab) ingest
///   would otherwise never make progress. The I/O priority only works with a scheduler that knows it (BFQ;
///   mq-deadline ignores it), nice always works.
/// - macOS: QoS `utility` (the kernel then also throttles the thread's I/O).
/// If that fails (container without permissions), the work still runs, with normal priority; the log and
/// `cinevia_background_priority_lowered` say so.
final class Background: Sendable {
    struct Priority: Sendable, Equatable {
        /// CPU time lowered (nice or QoS) on all threads.
        var cpu: Bool
        /// I/O priority lowered on all threads.
        var io: Bool
    }

    static let nice: Int32 = 10
    /// ioprio class "best effort" (2) and its lowest level (7).
    static let ioClass: Int32 = 2
    static let ioLevel: Int32 = 7

    let threads: Int
    let priority: Priority
    private let pool: NIOThreadPool

    /// For the server; started only on first use.
    static let shared = Background()

    init(threads: Int = 2, lower: Bool = true) {
        let n = max(1, threads)
        let pool = NIOThreadPool(numberOfThreads: n)
        pool.start()
        var p = Priority(cpu: lower, io: lower)
        if lower {
            // Each thread lowers its own priority: n tasks that only end once all have started
            // land on n different threads
            let started = DispatchGroup(), next = DispatchSemaphore(value: 0)
            let results = NIOLockedValueBox<[Priority]>([])
            for _ in 0..<n {
                started.enter()
                pool.submit { _ in
                    let e = Self.sinkThisThread()
                    results.withLockedValue { $0.append(e) }
                    started.leave()
                    next.wait()
                }
            }
            let done = started.wait(timeout: .now() + 5) == .success
            for _ in 0..<n { next.signal() }
            let all = results.withLockedValue { $0 }
            p = Priority(cpu: done && all.count == n && all.allSatisfy(\.cpu),
                           io: done && all.count == n && all.allSatisfy(\.io))
        }
        self.threads = n
        self.priority = p
        self.pool = pool
    }

    /// Runs blocking work on one of the background threads.
    func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await pool.runIfActive(work)
    }

    /// Lowers the priority of the calling thread (see above).
    static func sinkThisThread() -> Priority {
        #if os(Linux)
        let ok = cinevia_thread_priority_lower(nice, ioClass, ioLevel)
        return Priority(cpu: ok & 1 != 0, io: ok & 2 != 0)
        #elseif canImport(Darwin)
        let ok = pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0) == 0
        return Priority(cpu: ok, io: ok)
        #else
        return Priority(cpu: false, io: false)
        #endif
    }

    /// Priority of the calling thread, human-readable (tests): Linux "nice 10, ioprio 2/7", macOS "qos utility".
    static func thisThread() -> String {
        #if os(Linux)
        let io = cinevia_thread_ioprio()
        return "nice \(cinevia_thread_nice()), ioprio " + (io < 0 ? "-" : "\(io >> 13)/\(io & 0x1fff)")
        #elseif canImport(Darwin)
        let q = qos_class_self()
        let name = q == QOS_CLASS_UTILITY ? "utility" : q == QOS_CLASS_BACKGROUND ? "background"
            : q == QOS_CLASS_USER_INITIATED ? "user_initiated" : q == QOS_CLASS_USER_INTERACTIVE ? "user_interactive"
            : q == QOS_CLASS_DEFAULT ? "default" : "unspecified"
        return "qos \(name)"
        #else
        return "-"
        #endif
    }

    /// Line for the log at start.
    var description: String {
        #if os(Linux)
        let target = "nice \(Self.nice), I/O best effort \(Self.ioLevel)"
        #else
        let target = "QoS utility"
        #endif
        switch (priority.cpu, priority.io) {
        case (true, true): return "\(threads) threads with low priority (\(target))"
        case (true, false): return "\(threads) threads, only CPU time lowered (I/O priority cannot be set; target \(target))"
        case (false, true): return "\(threads) threads, only I/O priority lowered (nice cannot be set; target \(target))"
        case (false, false): return "\(threads) threads with normal priority (lowering not possible; target \(target))"
        }
    }
}

/// Load on the machine from other programs (server session 43, refined in server session 44, task 38 item 2): when
/// it is high, the read throttle slows background reading more and the backup waits.
///
/// Reason: in run 39 on the Pi a foreign `shasum -c` raised the load, in run 40 GitLab ran with loadavg 4 to 16 and
/// iowait around 45 %. The first version (session 43) took the loadavg per core (on from 0.75, off below 0.5) and the
/// iowait of the whole machine. In run 41 the load was thus considered high from 13:18 until the end (one switch in
/// four hours), although iowait was at 2 to 5 %: the loadavg also counts processes waiting for I/O (GitLab, `md`
/// threads) and the server's own threads, and it lags one minute behind. So the server throttled itself because of
/// its own work and because of I/O that iowait already counts.
///
/// Now only what **other** programs do counts, measured over the time since the previous measurement:
/// - `foreignCPU`: busy processor time of all cores (`/proc/stat` without idle and iowait) minus that of the server
///   (`/proc/self/stat` utime + stime), in percent of the total CPU time. The converter counts as foreign: it is a
///   separate process and computes with low priority.
/// - `foreignIowait`: iowait in percent, times the share of disk I/O that does not come from the server
///   (`/proc/self/io` read_bytes + write_bytes against `/proc/vmstat` pgpgin + pgpgout; both count when submitting to
///   the disk, without page cache hits and without counting the copies of a RAID twice).
/// Both values are smoothed (exponentially, time constant `smoothing` seconds, weighted correctly even for irregular
/// measurements), so that a single burst does not switch anything.
///
/// "High" with hysteresis: on from `foreignIowaitOn` % foreign iowait or `foreignCPUOn` % foreign CPU, off only when
/// both are below `foreignIowaitFrom` or `foreignCPUFrom` respectively, and no earlier than `holdTime` seconds after
/// the last switch. Measured at most every `distance` seconds, when asked (read throttle, backup, `GET /metrics`);
/// no clock of its own. The loadavg remains only as information (log, metric). Linux only.
final class LoadPressure: Sendable {
    /// Thresholds, justified in docs/server.md "load pressure: own and foreign load".
    struct Thresholds: Sendable, Equatable {
        /// iowait of other programs: run 40 (GitLab) 34 to 48 %, run 41 (quiet) 0.3 to 5 %. From 25 % a quarter
        /// of the CPU time waits for the disk, which the stream shares with them.
        var foreignIowaitOn = 25.0, foreignIowaitFrom = 10.0
        /// CPU time of other programs in percent of all cores. HLS needs little on the Pi (3 % on average in run 40);
        /// it only gets tight when almost all cores are busy.
        var foreignCPUOn = 75.0, foreignCPUFrom = 50.0
        var distance = 2.0
        var smoothing = 20.0
        var holdTime = 60.0
    }

    struct MeasurementRun: Sendable {
        var loadavg1: Double?
        /// Counters from `/proc/stat` (ticks, all cores): all together, idle, iowait.
        var cpu: (total: UInt64, idle: UInt64, iowait: UInt64)?
        /// CPU time of the server (ticks, all threads).
        var ownCPU: UInt64?
        /// Bytes the server has read from and written to the disk.
        var ownIO: UInt64?
        /// Bytes all programs have read from and written to the disk.
        var systemIO: UInt64?
    }

    struct Status: Sendable, Equatable {
        var high = false
        /// How often "high" switched on or off.
        var change: UInt64 = 0
        /// Seconds with high load since the start (up to the last measurement).
        var secondsHigh: Double = 0
        var loadavg1: Double?
        /// iowait of the whole machine since the previous measurement (not smoothed).
        var iowait: Double?
        /// Smoothed: CPU time of other programs and of the server, iowait of other programs (percent).
        var foreignCPU: Double?
        var ownCPU: Double?
        var foreignIowait: Double?
        /// Share of the server in disk I/O since the previous measurement (percent).
        var ownIOFraction: Double?
        /// Since the previous measurement, not smoothed (performance check: what is going on now).
        var latest: Latest?
        struct Latest: Sendable, Equatable { var foreignCPU, ownCPU, foreignIowait: Double }
    }

    let cores: Int
    let thresholds: Thresholds
    private let measure: @Sendable () -> MeasurementRun
    private let clock: @Sendable () -> Double
    private let report: @Sendable (Status) -> Void
    private struct State {
        var snapshot = Status()
        var measured = -1e18
        var before: MeasurementRun?
        var since = 0.0
        var switched = -1e18
    }
    private let state = NIOLockedValueBox(State())

    init(cores: Int, thresholds: Thresholds = Thresholds(), measure: @escaping @Sendable () -> MeasurementRun,
         clock: @escaping @Sendable () -> Double = { RequestLimit.clock() }, report: @escaping @Sendable (Status) -> Void = { _ in }) {
        self.cores = max(1, cores)
        self.thresholds = thresholds
        self.measure = measure
        self.clock = clock
        self.report = report
    }

    /// For the server on Linux; nil if `/proc/stat` is missing (macOS).
    static func linux(cores: Int, report: @escaping @Sendable (Status) -> Void) -> LoadPressure? {
        guard LoadStatus.cpuCounter() != nil else { return nil }
        return LoadPressure(cores: cores, measure: {
            var la = [Double](repeating: 0, count: 3)
            let n = la.withUnsafeMutableBufferPointer { getloadavg($0.baseAddress!, 3) }
            return MeasurementRun(loadavg1: n >= 1 ? la[0] : nil, cpu: cpuCounter(Self.readInto("/proc/stat")),
                           ownCPU: ownTicks(Self.readInto("/proc/self/stat")), ownIO: ownBytes(Self.readInto("/proc/self/io")),
                           systemIO: systemBytes(Self.readInto("/proc/vmstat")))
        }, report: report)
    }

    private static func readInto(_ path: String) -> String? { Posix.text(path) }

    /// First line of `/proc/stat`: user nice system idle iowait irq softirq steal.
    static func cpuCounter(_ text: String?) -> (total: UInt64, idle: UInt64, iowait: UInt64)? {
        guard let line = text?.split(separator: "\n").first, line.hasPrefix("cpu ") else { return nil }
        let z = line.split(separator: " ").dropFirst().compactMap { UInt64($0) }
        guard z.count >= 5 else { return nil }
        return (z.prefix(8).reduce(0, +), z[3], z[4])
    }

    /// utime + stime from `/proc/self/stat` (fields 14 and 15; the name in parentheses may contain spaces).
    static func ownTicks(_ text: String?) -> UInt64? {
        guard let text, let too = text.lastIndex(of: ")") else { return nil }
        let f = text[text.index(after: too)...].split(separator: " ")
        // after ")": field 3 (state) is f[0], utime (14) f[11], stime (15) f[12]
        guard f.count > 12, let u = UInt64(f[11]), let s = UInt64(f[12]) else { return nil }
        return u + s
    }

    /// read_bytes + write_bytes from `/proc/self/io`.
    static func ownBytes(_ text: String?) -> UInt64? {
        guard let text else { return nil }
        var sum: UInt64 = 0, found = 0
        for line in text.split(separator: "\n") {
            let t = line.split(separator: ":", maxSplits: 1)
            guard t.count == 2, t[0] == "read_bytes" || t[0] == "write_bytes" else { continue }
            guard let w = UInt64(t[1].filter { $0 != " " }) else { return nil }
            sum &+= w; found += 1
        }
        return found == 2 ? sum : nil
    }

    /// pgpgin + pgpgout from `/proc/vmstat` (KiB) in bytes.
    static func systemBytes(_ text: String?) -> UInt64? {
        guard let text else { return nil }
        var sum: UInt64 = 0, found = 0
        for line in text.split(separator: "\n") {
            let t = line.split(separator: " ")
            guard t.count == 2, t[0] == "pgpgin" || t[0] == "pgpgout", let w = UInt64(t[1]) else { continue }
            sum &+= w &* 1024; found += 1
        }
        return found == 2 ? sum : nil
    }

    /// Is the load from other programs high right now? Measures when the last measurement was `distance` seconds ago.
    func high() -> Bool {
        let now = clock()
        let (h, switched) = state.withLockedValue { z -> (Bool, Status?) in
            guard now - z.measured >= thresholds.distance else { return (z.snapshot.high, nil) }
            let dt = z.measured < -1e17 ? nil : now - z.measured
            z.measured = now
            let m = measure()
            defer { z.before = m }
            z.snapshot.loadavg1 = m.loadavg1
            if z.snapshot.high { z.snapshot.secondsHigh += now - z.since; z.since = now }
            guard let dt, let c = m.cpu, let v = z.before?.cpu, c.total > v.total else { return (z.snapshot.high, nil) }
            let g = Double(c.total - v.total)
            let iowait = Double(c.iowait &- v.iowait) / g * 100
            let used = Double((c.total - v.total) &- (c.idle &- v.idle) &- (c.iowait &- v.iowait)) / g * 100
            var own = 0.0
            if let e = m.ownCPU, let ev = z.before?.ownCPU, e >= ev { own = min(used, Double(e - ev) / g * 100) }
            var fraction = 0.0
            if let e = m.ownIO, let ev = z.before?.ownIO, let s = m.systemIO, let sv = z.before?.systemIO, e >= ev, s > sv {
                fraction = min(1, Double(e - ev) / Double(s - sv))
            }
            // Smoothing: weight of the new measurement by the elapsed time (the first measurement counts fully)
            let a = 1 - exp(-dt / max(0.001, thresholds.smoothing))
            func smooth(_ old: Double?, _ new: Double) -> Double { old.map { $0 + a * (new - $0) } ?? new }
            z.snapshot.iowait = Self.round(iowait)
            z.snapshot.ownIOFraction = Self.round(fraction * 100)
            z.snapshot.latest = .init(foreignCPU: max(0, used - own), ownCPU: own, foreignIowait: iowait * (1 - fraction))
            z.snapshot.foreignIowait = smooth(z.snapshot.foreignIowait, iowait * (1 - fraction))
            z.snapshot.foreignCPU = smooth(z.snapshot.foreignCPU, max(0, used - own))
            z.snapshot.ownCPU = smooth(z.snapshot.ownCPU, own)
            let fio = z.snapshot.foreignIowait ?? 0, fcpu = z.snapshot.foreignCPU ?? 0
            let before = z.snapshot.high
            if !before, fio >= thresholds.foreignIowaitOn || fcpu >= thresholds.foreignCPUOn {
                z.snapshot.high = true
                z.since = now
            } else if before, fio < thresholds.foreignIowaitFrom, fcpu < thresholds.foreignCPUFrom, now - z.switched >= thresholds.holdTime {
                z.snapshot.high = false
            }
            guard z.snapshot.high != before else { return (z.snapshot.high, nil) }
            z.switched = now
            z.snapshot.change &+= 1
            return (z.snapshot.high, z.snapshot)
        }
        if let switched { report(switched) }
        return h
    }

    private static func round(_ w: Double) -> Double { (w * 10).rounded() / 10 }

    /// Number for the log with one decimal place (decimal comma), "-" without a value.
    static func text(_ w: Double?) -> String {
        guard let w else { return "-" }
        let z = Int((w * 10).rounded())
        return "\(z / 10),\(abs(z % 10))"
    }

    /// Values for the log: "CPU others 12,3 %, own 1,0 %, iowait others 30,1 % (own 5,0 % of I/O), loadavg 4,2 on 4 cores".
    static func text(_ s: Status, cores: Int) -> String {
        "CPU others \(text(s.foreignCPU)) %, own \(text(s.ownCPU)) %, iowait others \(text(s.foreignIowait)) % (own \(text(s.ownIOFraction)) % of I/O), loadavg \(text(s.loadavg1)) on \(cores) cores"
    }

    /// Snapshot for `GET /metrics`: measures when due (otherwise "high" would stay set as long as nobody asks).
    func currentSnapshot() -> Status {
        _ = high()
        let now = clock()
        return state.withLockedValue { z in
            var s = z.snapshot
            if s.high { s.secondsHigh += now - z.since }
            return s
        }
    }
}
