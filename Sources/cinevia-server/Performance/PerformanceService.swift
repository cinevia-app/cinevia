import CineviaProtocol
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix

/// Performance check on the server's side: one check at a time, disk probe, state of the machine.
final class PerformanceService: Sendable {
    enum Refusal: Equatable { case busy, playing }
    struct Slot: Sendable, Equatable { var id: String; var token: Int64; var until: Double; var probing = false }

    /// The place is free again this long after the last request of a check (app closed, network gone).
    static let expires: Double = 45

    let watch: MachineWatch
    let limits: DiskProbing.Limits
    private let clock: @Sendable () -> Double
    private let slot = NIOLockedValueBox<Slot?>(nil)
    /// Own thread: a disk that hangs (NFS server gone) must not hold up playback or the catalog.
    private let thread = NIOThreadPool(numberOfThreads: 1)

    init(watch: MachineWatch = MachineWatch(), limits: DiskProbing.Limits = DiskProbing.Limits(),
         clock: @escaping @Sendable () -> Double = { RequestLimit.clock() }) {
        self.watch = watch
        self.limits = limits
        self.clock = clock
        thread.start()
    }

    /// `playing`: somebody is watching. The same device may start again (its previous check broke off).
    func begin(token: Int64, playing: Bool) -> Result<Slot, RefusalError> {
        let now = clock()
        return slot.withLockedValue { s in
            if let b = s, b.probing || (b.until > now && b.token != token) { return .failure(RefusalError(reason: .busy)) }
            if playing { return .failure(RefusalError(reason: .playing)) }
            let new = Slot(id: "pr-" + String(UInt64.random(in: .min ... .max), radix: 36), token: token, until: now + Self.expires)
            s = new
            return .success(new)
        }
    }

    struct RefusalError: Error { let reason: Refusal }

    /// Is this the running check? Every request of it keeps the place.
    func touch(_ id: String, token: Int64) -> Bool {
        let now = clock()
        return slot.withLockedValue { s in
            guard var b = s, b.id == id, b.token == token, b.until > now || b.probing else { return false }
            b.until = now + Self.expires
            s = b
            return true
        }
    }

    func end(_ id: String, token: Int64) {
        slot.withLockedValue { s in
            guard var b = s, b.id == id, b.token == token else { return }
            // While a probe still reads, the place stays taken until it notices
            if b.probing { b.until = 0; s = b } else { s = nil }
        }
    }

    private func wanted(_ id: String) -> Bool { let now = clock(); return slot.withLockedValue { $0?.id == id && $0!.until > now } }

    /// Reads from every source, one after another; nil if a probe is already running.
    func probe(_ id: String, sources: [(source: Catalog.Source, files: [(path: String, size: UInt64)])], roots: [String]) async throws -> [DiskProbe]? {
        let free = slot.withLockedValue { s -> Bool in
            guard var b = s, b.id == id, !b.probing else { return false }
            b.probing = true
            s = b
            return true
        }
        guard free else { return nil }
        let clock = self.clock, limits = self.limits
        return try await thread.runIfActive {
            defer {
                self.slot.withLockedValue { s in
                    guard var b = s, b.id == id else { return }
                    b.probing = false
                    // Given back meanwhile
                    if b.until <= 0 { s = nil } else { b.until = clock() + Self.expires; s = b }
                }
            }
            var r: [DiskProbe] = []
            for q in sources {
                // The probe of several sources may outlast the time limit of the place
                self.slot.withLockedValue { s in if var b = s, b.id == id, b.until > 0 { b.until = clock() + Self.expires; s = b } }
                r.append(DiskProbing.run(q.source, files: q.files, roots: roots, limits: limits, cancelled: { !self.wanted(id) }))
            }
            return r
        }
    }
}

extension Catalog {
    /// Video files per source, for the disk probe and the measurement with a film.
    /// `seenBy`: only files of titles this profile sees (age rating); nil = all, for reading without handing anything out.
    func filesBySource(seenBy profile: ProfileLine? = nil) throws -> [(source: Source, files: [(path: String, size: UInt64)])] {
        // Missing files and further names of the same file say nothing about the disk
        let all = try db.withLock { () throws -> [Place] in
            let all = try places("SELECT id, source, path, size, changed FROM file WHERE missing IS NULL AND double_from IS NULL", nil)
            guard let profile, !profile.seesEverything else { return all }
            let locked = try lockedTitleWithoutLock(profile)
            var visible: Set<Int64> = []
            let s = try db.instruction("SELECT place, title FROM variant")
            while try s.line() { if !locked.contains(s.number(1)) { visible.insert(s.number(0)) } }
            return all.filter { visible.contains($0.id) }
        }
        return sources.map { q in (q, all.filter { $0.sourcePath == q.path && $0.size > 0 && !Self.isSmallKind($0.path) }.map { ($0.fullPath, $0.size) }) }
    }

    private static func isSmallKind(_ path: String) -> Bool { !["video", "disc_image"].contains(MediaKind.kind(path)) }

    /// What the films of the library need: per class the 90th percentile of average and peak, so that one odd file does not
    /// decide. Classes without films get the typical values.
    func demands() throws -> [Demand] {
        var found: [Demand.Class: [(average: Double, peak: Double)]] = [:]
        try db.withLock {
            let s = try db.instruction("SELECT tech FROM variant WHERE role <> 'companion_audio'")
            while try s.line() {
                guard let t = try? Self.fromJSON(Tech.self, s.text(0)), let k = Self.demandClass(t), let b = t.bitrate, b > 0 else { continue }
                let average = Double(b) / 1_000_000
                found[k, default: []].append((average, max(average, Double(t.bitratePeak ?? 0) / 1_000_000)))
            }
        }
        return Demand.typical.map { d in
            guard let all = found[d.kind], !all.isEmpty else { return d }
            func high(_ v: [Double]) -> Double { let s = v.sorted(); return s[min(s.count - 1, s.count * 9 / 10)] }
            let average = high(all.map(\.average)), known = all.filter { $0.peak > $0.average }.map(\.peak)
            // Files without a known peak: the class's usual distance between average and peak
            let peak = known.isEmpty ? average * d.peakMbit / d.averageMbit : high(known)
            return Demand(kind: d.kind, averageMbit: MachineWatch.round(average), peakMbit: MachineWatch.round(max(average, peak)), films: all.count)
        }
    }

    static func demandClass(_ t: Tech) -> Demand.Class? { Demand.kind(width: t.video?.width, height: t.video?.height) }

    // MARK: Reports

    static let performanceReportDays: Int64 = 30, performanceReportsKept = 1000

    func performanceReportTable() throws {
        try db.run("""
            CREATE TABLE IF NOT EXISTS performance_report (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                token INTEGER NOT NULL,
                device_name TEXT NOT NULL,
                kind TEXT NOT NULL,
                created INTEGER NOT NULL,
                report TEXT NOT NULL
            )
            """)
        try db.run("CREATE INDEX IF NOT EXISTS performance_report_created ON performance_report (created)")
    }

    func performanceReportAdd(_ intake: PerformanceReport, token: Int64, device: String, now: Int64 = Posix.now) throws -> PerformanceReport {
        try db.withLock {
            try db.transaction {
                var r = intake
                r.id = nil; r.createdAt = nil; r.deviceName = nil
                let s = try db.instruction("INSERT INTO performance_report (token, device_name, kind, created, report) VALUES (?, ?, ?, ?, ?)")
                s.bindTo(1, token); s.bindTo(2, device); s.bindTo(3, r.kind.rawValue); s.bindTo(4, now); s.bindTo(5, try Self.json(r))
                try s.done()
                r.id = "pf-\(db.lastLine)"; r.createdAt = TimeFormat.iso(now); r.deviceName = device
                try db.run("DELETE FROM performance_report WHERE created < \(now - Self.performanceReportDays * 86400)")
                try db.run("DELETE FROM performance_report WHERE id <= (SELECT MAX(id) FROM performance_report) - \(Self.performanceReportsKept)")
                return r
            }
        }
    }

    /// Newest first; `token` nil: of all devices.
    func performanceReports(token: Int64?, kind: PerformanceReport.Kind?, limit: Int, now: Int64 = Posix.now) throws -> [PerformanceReport] {
        try db.withLock {
            let s = try db.instruction("""
                SELECT id, device_name, created, report FROM performance_report
                WHERE created >= ?1 AND (?2 IS NULL OR token = ?2) AND (?3 IS NULL OR kind = ?3) ORDER BY id DESC LIMIT ?4
                """)
            s.bindTo(1, now - Self.performanceReportDays * 86400); s.bindTo(2, token); s.bindTo(3, kind?.rawValue); s.bindTo(4, Int64(limit))
            var r: [PerformanceReport] = []
            while try s.line() {
                // A report a later version wrote differently is left out, it must not hide the others
                guard var b = try? Self.fromJSON(PerformanceReport.self, s.text(3)) else { continue }
                b.id = "pf-\(s.number(0))"; b.deviceName = s.text(1); b.createdAt = TimeFormat.iso(s.number(2))
                r.append(b)
            }
            return r
        }
    }

    func performanceReportsRemove(token: Int64?) throws {
        try db.withLock {
            let s = try db.instruction("DELETE FROM performance_report WHERE ?1 IS NULL OR token = ?1")
            s.bindTo(1, token)
            try s.done()
        }
    }
}
