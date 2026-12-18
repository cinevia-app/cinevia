#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers

/// Operating data for `GET /metrics` (Prometheus) and `GET /health` (server session 24).
/// Counters run since the start; `GET /metrics` reads everything else when fetched.
final class MeasuredValues: Sendable {
    struct LookupKey: Hashable, Sendable, Comparable {
        var route: String
        var method: String
        var status: UInt

        static func < (a: Self, b: Self) -> Bool { (a.route, a.method, a.status) < (b.route, b.method, b.status) }
    }

    struct Status: Sendable {
        var requests: [LookupKey: UInt64] = [:]
        var bytes: UInt64 = 0
        var streams = 0
        var refused: UInt64 = 0
        var catalogReady = false
    }

    private let snapshot = NIOLockedValueBox(Status())
    /// Start (monotonic clock) for the runtime.
    let start: Double

    init(start: Double = RequestLimit.clock()) { self.start = start }

    /// One response (header written). `route` is the path template from `Target.template`.
    func request(route: String, method: String, status: UInt) {
        snapshot.withLockedValue { $0.requests[LookupKey(route: route, method: method, status: status), default: 0] += 1 }
    }

    /// Bytes of a response body or of a delivered block.
    func sent(_ n: Int) { if n > 0 { snapshot.withLockedValue { $0.bytes &+= UInt64(n) } } }

    /// Delivery of a file (stream, title stream, content) begins or ends (also canceled).
    func streamBegins() { snapshot.withLockedValue { $0.streams += 1 } }
    func streamEnds() { snapshot.withLockedValue { $0.streams = max(0, $0.streams - 1) } }

    /// The request limit refused (429).
    func refused() { snapshot.withLockedValue { $0.refused &+= 1 } }

    /// First ingest since the start is done.
    func catalogIsReady() { snapshot.withLockedValue { $0.catalogReady = true } }

    var catalogReady: Bool { snapshot.withLockedValue { $0.catalogReady } }

    func runtime(now: Double = RequestLimit.clock()) -> Int { max(0, Int(now - start)) }

    func currentSnapshot() -> Status { snapshot.withLockedValue { $0 } }

    // MARK: Prometheus text format 0.0.4

    static let contentType = "text/plain; version=0.0.4; charset=utf-8"

    /// What else `GET /metrics` reads when fetched.
    struct Fetch: Sendable {
        var version: String
        var runtime: Int
        var metrics: Metrics?
        var loadavg: [Double]?
        var iowait: Double?
        var catalogMs: Int?
        var rss: UInt64?
        /// Caches in memory (Memory.swift).
        var memory: [SavedState] = []
        var process = Memory.ProcessEntry()
        /// On-disk store of the subtitles from the stream and its limit.
        var subtitleStore: (bytes: UInt64, limit: UInt64)?
        /// Ingest runs and background reading (server session 36, docs/server.md, section on gentle ingest).
        var ingest: Catalog.IngestState?
        var backdrop: ReadThrottle.Status?
        /// Warmup of the HLS streams (HLS/HLS+Warmup.swift).
        var warmup: Warmup.Status?
        /// High load of the computer and threads with low priority (server session 43, Background.swift).
        var loadPressure: LoadPressure.Status?
        var backgroundThreads: (threads: Int, priority: Background.Priority)?
        /// What the server writes persistently, per target (write counter and SQLite), plus the kernel's total (Linux).
        var writeFile: [WriteCounter.Target: WriteCounter.Entry] = [:]
        var writeProcess: UInt64?
        /// Audit log on disk and its limits.
        var audit: (items: Int, bytes: Int64, sections: Int, limitBytes: Int64, limitDays: Int)?
        /// Playback positions: pending, reported, write runs.
        var progress: (pending: Int, reported: UInt64, runs: UInt64)?
        /// Jobs set back to `waiting` immediately, per reason (server session 52).
        var reassigned: [ReceiptConfirmation.Reason: UInt64]?
        var now: Double = RequestLimit.clock()
    }

    static func text(_ s: Status, _ a: Fetch) -> String {
        var t = ""
        func metric(_ name: String, _ type: String, _ help: String, _ values: [(labels: [(String, String)], value: String)]) {
            t += "# HELP \(name) \(help)\n# TYPE \(name) \(type)\n"
            for w in values {
                let l = w.labels.isEmpty ? "" : "{" + w.labels.map { "\($0.0)=\"\(label($0.1))\"" }.joined(separator: ",") + "}"
                t += "\(name)\(l) \(w.value)\n"
            }
        }
        func one(_ name: String, _ type: String, _ help: String, _ value: String) { metric(name, type, help, [([], value)]) }

        metric("cinevia_info", "gauge", "Version of the server software.", [([("version", a.version)], "1")])
        one("cinevia_runtime_seconds", "gauge", "Seconds since the start.", String(a.runtime))
        one("cinevia_catalog_ready", "gauge", "1 if the first ingest since the start is done.", s.catalogReady ? "1" : "0")
        metric("cinevia_requests_total", "counter", "Answered requests per route (path template), method and status.",
               s.requests.sorted { $0.key < $1.key }.map { ([("route", $0.key.route), ("method", $0.key.method), ("status", String($0.key.status))], String($0.value)) })
        one("cinevia_sent_bytes_total", "counter", "Bytes sent in response bodies (without headers and TLS).", String(s.bytes))
        one("cinevia_streams_running", "gauge", "Files being delivered right now (stream, title stream, content).", String(s.streams))
        one("cinevia_request_limit_refused_total", "counter", "Requests refused by the request limit (429).", String(s.refused))
        if let e = a.ingest {
            one("cinevia_ingest_runs_total", "counter", "Finished ingest runs (start, watcher, schedule, scan).", String(e.runs))
            one("cinevia_ingest_seconds_total", "counter", "Duration of all finished ingest runs.", number(e.secondsTotal))
            one("cinevia_ingest_tech_files_total", "counter", "Files whose technical data the ingest has read.", String(e.techTotal))
            if let d = e.lastSeconds {
                one("cinevia_ingest_last_run_seconds", "gauge", "Duration of the last finished ingest run.", number(d))
                one("cinevia_ingest_last_run_tech_files", "gauge", "Files with technical data read in the last run.", String(e.lastTech))
                one("cinevia_ingest_last_run_throttled_files", "gauge", "Of those, throttled because a stream was running.", String(e.lastThrottled))
            }
            one("cinevia_ingest_running_seconds", "gauge", "How long the current ingest has been running; 0 if none is running.",
                 number(e.runningSince.map { max(0, a.now - $0) } ?? 0))
        }
        if let h = a.backdrop {
            metric("cinevia_background_read_bytes_total", "counter", "Bytes read in the background per kind (technical data, header hash, checksum).",
                   ReadThrottle.Kind.allCases.map { ([("kind", $0.rawValue)], String(h.bytes[$0] ?? 0)) })
            metric("cinevia_background_reads_total", "counter", "Background reads per kind.",
                   ReadThrottle.Kind.allCases.map { ([("kind", $0.rawValue)], String(h.reads[$0] ?? 0)) })
            one("cinevia_background_waited_seconds_total", "counter", "How long background reading has given way to a stream or high load.",
                 number(h.waited))
            one("cinevia_background_waited_last_seconds_total", "counter", "Of that, under high load of the computer (with or without a stream).",
                 number(h.waitedLast))
            one("cinevia_background_reads_last_total", "counter", "Background reads under high load of the computer.", String(h.readsLast))
            one("cinevia_background_waited_warmup_seconds_total", "counter", "Of that, fully paused because an HLS stream was warming up.", number(h.waitedWarmup))
        }
        if let n = a.warmup {
            one("cinevia_hls_warmup_total", "counter", "Started warmups of HLS streams (first request after a pause, or a seek).", String(n.warmups))
            one("cinevia_hls_warmup_measured_total", "counter", "Warmups up to the first delivered video and audio segment.", String(n.measured))
            one("cinevia_hls_warmup_ms_sum", "counter", "Sum of these times in milliseconds (with `_measured_total`, the mean).", String(n.sumMs))
            if let l = n.lastMs { one("cinevia_hls_warmup_ms", "gauge", "Last warmup: milliseconds to the first video and audio segment.", String(l)) }
            one("cinevia_hls_warmup_ms_at_most", "gauge", "Longest warmup since the start in milliseconds.", String(n.maxMs))
            one("cinevia_hls_warmup_slow_total", "counter", "Warmups over 2 s (each one is in the log).", String(n.slow))
            one("cinevia_hls_warmup_running", "gauge", "HLS streams warming up right now.", String(n.active))
            one("cinevia_hls_precedence_waited_seconds_total", "counter", "How long segments of running streams have given way to one that is warming up.",
                 number(n.precedenceWaited))
        }
        if let t = a.backgroundThreads {
            one("cinevia_background_threads", "gauge", "Threads for background work (technical data, checksums, backup).", String(t.threads))
            metric("cinevia_background_priority_lowered", "gauge",
                   "1 if these threads run with low priority: cpu = nice or QoS, io = I/O priority.",
                   [([("kind", "cpu")], t.priority.cpu ? "1" : "0"), ([("kind", "io")], t.priority.io ? "1" : "0")])
        }
        if let l = a.loadPressure {
            one("cinevia_load_high", "gauge", "1 if other programs put a heavy load on the computer (iowait or CPU time without the server, with hysteresis).",
                 l.high ? "1" : "0")
            if let w = l.foreignCPU { one("cinevia_load_foreign_cpu_percent", "gauge", "CPU time of other programs in percent of all cores, smoothed.", number(w)) }
            if let w = l.ownCPU { one("cinevia_load_own_cpu_percent", "gauge", "CPU time of the server in percent of all cores, smoothed.", number(w)) }
            if let w = l.foreignIowait { one("cinevia_load_foreign_iowait_percent", "gauge", "iowait without the server's share of disk I/O, smoothed.", number(w)) }
            if let w = l.ownIOFraction { one("cinevia_load_own_io_fraction_percent", "gauge", "Server's share of disk I/O since the previous measurement.", number(w)) }
            one("cinevia_load_high_seconds_total", "counter", "Seconds with high load since the start.", number(l.secondsHigh))
            one("cinevia_load_high_change_total", "counter", "How often high load switched on or off.", String(l.change))
        }
        if let k = a.metrics {
            var jobs: [([(String, String)], String)] = []
            let kinds = JobKind.known.map(\.rawValue) + k.jobs.keys.filter { !JobKind(rawValue: $0).isKnown }.sorted()
            for kind in kinds {
                let per = k.jobs[kind] ?? [:]
                let statuses = JobStatus.known.map(\.rawValue) + per.keys.filter { !JobStatus(rawValue: $0).isKnown }.sorted()
                for st in statuses { jobs.append(([("kind", kind), ("status", st)], String(per[st] ?? 0))) }
            }
            metric("cinevia_jobs", "gauge", "Jobs per kind and status.", jobs)
            if let n = a.reassigned {
                metric("cinevia_jobs_reassigned_total", "counter",
                       "Just-assigned jobs that are waiting again immediately: receipt not confirmed or connection already closed.",
                       ReceiptConfirmation.Reason.allCases.map { ([("reason", $0.rawValue)], String(n[$0] ?? 0)) })
            }
            one("cinevia_catalog_title", "gauge", "Titles in the catalog.", String(k.title))
            metric("cinevia_catalog_files", "gauge", "Files in the catalog; missing = only the sidecar is still there.",
                   [([("state", "present")], String(k.filesPresent)), ([("state", "missing")], String(k.filesMissing))])
            metric("cinevia_catalog_title_not_available", "gauge", "Unavailable titles per reason.",
                   k.notAvailable.sorted { $0.key < $1.key }.map { ([("reason", $0.key)], String($0.value)) })
        }
        if let l = a.loadavg, l.count == 3 {
            metric("cinevia_load_loadavg", "gauge", "Average load of the computer over 1, 5 and 15 minutes.",
                   zip(["1", "5", "15"], l).map { ([("minutes", $0.0)], number($0.1)) })
        }
        if let w = a.iowait { one("cinevia_load_iowait_percent", "gauge", "Share of processor time waiting for input and output (Linux).", number(w)) }
        if let m = a.catalogMs { one("cinevia_catalog_query_seconds", "gauge", "Duration of the last catalog query.", number(Double(m) / 1000)) }
        if let r = a.rss { one("cinevia_memory_rss_bytes", "gauge", "Memory used by the server (RSS).", String(r)) }
        let p = a.process
        if let v = p.anonymous { one("cinevia_memory_anonymous_bytes", "gauge", "Anonymous pages of the server (heap, stack; Linux, smaps_rollup).", String(v)) }
        if let v = p.lazyFree {
            one("cinevia_memory_lazyfree_bytes", "gauge", "Freed, but still in RSS; the kernel reclaims it when needed (Linux, smaps_rollup).", String(v))
        }
        if let v = p.rssPeak { one("cinevia_memory_rss_peak_bytes", "gauge", "Highest RSS since the start (Linux, VmHWM).", String(v)) }
        if let v = p.heap { one("cinevia_memory_heap_bytes", "gauge", "Live bytes in the allocator (macOS).", String(v)) }
        if let v = p.sqlite { one("cinevia_memory_sqlite_bytes", "gauge", "Memory of SQLite (page cache, statements).", String(v)) }
        if !a.memory.isEmpty {
            func per(_ value: (SavedState) -> Int?) -> [([(String, String)], String)] {
                a.memory.compactMap { s in value(s).map { ([("memory", s.name)], String($0)) } }
            }
            metric("cinevia_memory_cache_items", "gauge", "Items per in-memory cache.", per { $0.items })
            metric("cinevia_memory_cache_bytes", "gauge", "Estimated bytes per cache (without the file systems of the disc images).", per(\.bytes))
            metric("cinevia_memory_cache_limit_items", "gauge", "At most this many items per cache.", per(\.limitItems))
            metric("cinevia_memory_cache_limit_bytes", "gauge", "At most this many bytes per cache.", per(\.limitBytes))
            metric("cinevia_memory_cache_idle_seconds", "gauge",
                   "Seconds since the last access; after \(Int(Memory.idleSeconds)) s the server empties it.",
                   per { $0.idle.map { Int($0) } })
        }
        if !a.writeFile.isEmpty {
            let targets = WriteCounter.Target.allCases
            metric("cinevia_write_bytes_total", "counter",
                   "Bytes written persistently by the server per target since the start (catalog, access, lookup: pages into the WAL; source: the disk with the movies, not the SD card).",
                   targets.map { ([("target", $0.rawValue)], String(a.writeFile[$0]?.bytes ?? 0)) })
            metric("cinevia_write_flows_total", "counter", "Write operations per target since the start (files, lines, pages).",
                   targets.map { ([("target", $0.rawValue)], String(a.writeFile[$0]?.flows ?? 0)) })
        }
        if let v = a.writeProcess {
            one("cinevia_write_process_bytes_total", "counter",
                 "Bytes passed to block devices by the kernel for the server (Linux, /proc/self/io write_bytes minus cancelled_write_bytes; all file systems).", String(v))
        }
        if let f = a.progress {
            one("cinevia_write_progress_reported_total", "counter", "Reported playback positions (PUT /progress) since the start.", String(f.reported))
            one("cinevia_write_progress_runs_total", "counter", "Write runs in which the playback positions went into the database in a batch.", String(f.runs))
            one("cinevia_write_progress_pending", "gauge", "Playback positions not yet in the database.", String(f.pending))
        }
        if let au = a.audit {
            one("cinevia_audit_items", "gauge", "Items of the audit log on disk.", String(au.items))
            one("cinevia_audit_bytes", "gauge", "Bytes of the audit log on disk (all sections).", String(au.bytes))
            one("cinevia_audit_sections", "gauge", "Files of the audit log (audit.jsonl and closed sections).", String(au.sections))
            one("cinevia_audit_limit_bytes", "gauge", "At most this many bytes of audit log are kept (auditMegabyte; 0 = no limit).", String(au.limitBytes))
            one("cinevia_audit_limit_days", "gauge", "Older items of the audit log are dropped (auditDays; 0 = no deadline).", String(au.limitDays))
        }
        if let u = a.subtitleStore {
            metric("cinevia_memory_store_bytes", "gauge", "Used on disk per store (subtitles from the stream).", [([("store", "subtitles")], String(u.bytes))])
            metric("cinevia_memory_store_limit_bytes", "gauge", "At most this much per store on disk.", [([("store", "subtitles")], String(u.limit))])
        }
        return t
    }

    /// Label value: backslash, quotation mark and line break escaped.
    static func label(_ s: String) -> String {
        var r = ""
        for c in s {
            switch c {
            case "\\": r += "\\\\"
            case "\"": r += "\\\""
            case "\n": r += "\\n"
            default: r.append(c)
            }
        }
        return r
    }

    static func number(_ d: Double) -> String {
        d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
    }

    /// Resident set size of the own process in bytes; nil where not readable.
    static func rss() -> UInt64? {
        #if canImport(Darwin)
        var info = rusage_info_v0()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V0, $0) }
        }
        return r == 0 ? info.ri_resident_size : nil
        #else
        return rss(statm: Posix.text("/proc/self/statm"), page: UInt64(sysconf(Int32(_SC_PAGESIZE))))
        #endif
    }

    /// Second field of `/proc/self/statm` (resident pages) times page size.
    static func rss(statm: String?, page: UInt64) -> UInt64? {
        guard let f = statm?.split(separator: " "), f.count >= 2, let n = UInt64(f[1]) else { return nil }
        return n * page
    }
}
