import CineviaCore
import CineviaProtocol
import NIOConcurrencyHelpers

/// Damaged files: places a disc could not be read (docs/server.md, "Damaged files").
///
/// The server reads every original variant once from start to end (`StreamIntegrity` in the core) and remembers what it
/// found together with size and modification time of the file. A replaced file no longer matches and is checked again, so a
/// damaged title clears itself after the disc was read once more.
///
/// - Newest files first: a disc is checked right after it was ingested, the existing library afterwards.
/// - Playback: while someone is watching, reading stops completely (`playback`). A converter that fetches a movie is not
///   playback: the check continues next to it at the rate for external load (`ReadThrottle.rateWithoutStream`).
/// - A file that cannot be opened or read is skipped until the next start; it is not reported as damaged.
/// - Switched off with `integrityCheck: false` in the configuration.
extension Catalog {
    /// Raise when the check finds more than before: every variant is then checked again.
    static let integrityVersion: Int64 = 1
    /// How often (seconds) a paused check looks whether the stream has ended.
    static let integrityWaitTick = 5.0

    /// What the check is doing right now, for `GET /jobs/overview`.
    struct IntegrityRun: Sendable, Equatable {
        var active = false
        var variant: Int64?
        var done: UInt64 = 0
        var total: UInt64 = 0
        var paused = false
        /// Skipped until the next start, with the state (`size-changed`) of the attempt.
        var skipped: [Int64: String] = [:]
    }

    struct IntegrityCandidate: Sendable, Equatable {
        var variant: Int64
        var title: Int64
        var path: String
        var size: Int64
        var changed: Int64
        var tech: Tech
        var state: String { "\(size)-\(changed)" }
    }

    private struct FileChanged: Error {}

    func integrityTable() throws {
        try db.run("""
            CREATE TABLE IF NOT EXISTS integrity (
                variant INTEGER PRIMARY KEY,
                size INTEGER NOT NULL,
                changed INTEGER NOT NULL,
                version INTEGER NOT NULL,
                lost INTEGER NOT NULL,
                damage TEXT NOT NULL,
                checked INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS integrity_damaged ON integrity (variant) WHERE damage <> '[]'
            """)
    }

    /// Disc images with a playlist, Matroska and M2TS files (inside the lock).
    private static let integrityCheckable = """
        FROM variant f JOIN file d ON d.id = f.place
        LEFT JOIN integrity i ON i.variant = f.id AND i.size = d.size AND i.changed = d.changed AND i.version = \(integrityVersion)
        WHERE f.role = 'original' AND d.missing IS NULL AND d.double_from IS NULL
          AND (json_extract(f.tech, '$.container') IN ('mkv', 'm2ts')
               OR json_extract(f.tech, '$.container') IN ('iso', 'img') AND json_extract(f.tech, '$.playlist.name') IS NOT NULL)
        """

    /// Result for a variant whose file is still the one that was checked (inside the lock).
    func integrityResult(_ variant: Int64, size: Int64, changed: Int64) throws -> FileIntegrity? {
        let s = try db.instruction("SELECT damage, lost, checked FROM integrity WHERE variant = ? AND size = ? AND changed = ?")
        s.bindTo(1, variant); s.bindTo(2, size); s.bindTo(3, changed)
        guard try s.line() else { return nil }
        let damage = try Self.fromJSON([FileIntegrity.Damage].self, s.text(0))
        return FileIntegrity(state: damage.isEmpty ? .intact : .damaged, checkedAt: TimeFormat.iso(s.number(2)),
                             lostBytes: damage.isEmpty ? nil : s.number(1), damage: damage.isEmpty ? nil : damage)
    }

    /// Titles with a damaged variant (inside the lock); `title` limits it to one.
    func integrityDamaged(title: Int64? = nil) throws -> Set<Int64> {
        let s = try db.instruction("""
            SELECT DISTINCT f.title FROM integrity i JOIN variant f ON f.id = i.variant JOIN file d ON d.id = f.place
            WHERE i.damage <> '[]' AND i.size = d.size AND i.changed = d.changed AND d.missing IS NULL AND f.role = 'original'
            \(title == nil ? "" : "AND f.title = ?")
            """)
        if let title { s.bindTo(1, title) }
        return Set(try s.allNumbers())
    }

    func integrityNext() throws -> IntegrityCandidate? {
        let skipped = integrityRun.withLockedValue { $0.skipped }
        return try db.withLock {
            let s = try db.instruction("""
                SELECT f.id, f.title, d.source, d.path, d.size, d.changed, f.tech, d.id \(Self.integrityCheckable) AND i.variant IS NULL
                ORDER BY d.id DESC, f.id
                """)
            while try s.line() {
                guard !beingCopied.contains(s.number(7)), !behindLinkWithoutTarget(source: s.text(2), path: s.text(3)),
                      let tech = try? Self.fromJSON(Tech.self, s.text(6)) else { continue }
                let k = IntegrityCandidate(variant: s.number(0), title: s.number(1), path: s.text(2) + "/" + s.text(3),
                                           size: s.number(4), changed: s.number(5), tech: tech)
                if skipped[k.variant] != k.state { return k }
            }
            return nil
        }
    }

    /// Checks one variant and stores the result; nil if the file changed in the meantime.
    func integrityCheck(_ k: IntegrityCandidate, now: @Sendable () -> Int64 = { Posix.now }) async throws -> StreamIntegrity.Report? {
        func same() -> Bool {
            guard let i = Posix.info(k.path) else { return false }
            return Int64(i.size) == k.size && i.changed == k.changed
        }
        guard same() else { return nil }
        let base = try LocalFile(path: k.path)
        let reader: any RangeReader = readThrottle.map { ThrottledReader(base, throttle: $0, kind: .integrity) } ?? base
        let run = integrityRun, playback = someoneWatching
        let step: StreamIntegrity.Step = { n in
            run.withLockedValue { $0.done += UInt64(n) }
            while playback?() == true {
                run.withLockedValue { $0.paused = true }
                try await Task.sleep(for: .seconds(Self.integrityWaitTick))
            }
            run.withLockedValue { $0.paused = false }
            try Task.checkCancellation()
        }
        let report: StreamIntegrity.Report
        switch k.tech.container {
        case .mkv:
            run.withLockedValue { $0.total = base.size }
            report = try await StreamIntegrity.matroska(reader, step: step)
        case .m2ts:
            run.withLockedValue { $0.total = base.size }
            report = try await StreamIntegrity.m2ts(reader, duration: k.tech.duration ?? 0, step: step)
        default:
            guard let playlist = k.tech.playlist else { throw TitleStream.Problem.notPossible(.playlistEmpty) }
            // Own store: the shared one belongs to playback
            let stream = try await DiscImageStore().titleStream(k.path, snapshot: k.state, playlist: playlist)
            run.withLockedValue { $0.total = stream.size }
            report = try await StreamIntegrity.check(stream, reader, step: step)
        }
        guard same() else { return nil }
        let damage = report.damage.map { FileIntegrity.Damage(from: ($0.from * 10).rounded() / 10, to: ($0.to * 10).rounded() / 10, bytes: Int64($0.bytes)) }
        let changed = try db.withLock { () throws -> Bool in
            try db.transaction {
                let before = try integrityDamaged(title: k.title)
                let s = try db.instruction("INSERT OR REPLACE INTO integrity (variant, size, changed, version, lost, damage, checked) VALUES (?, ?, ?, ?, ?, ?, ?)")
                s.bindTo(1, k.variant); s.bindTo(2, k.size); s.bindTo(3, k.changed); s.bindTo(4, Self.integrityVersion)
                s.bindTo(5, Int64(report.lost)); s.bindTo(6, try Self.json(damage)); s.bindTo(7, now())
                try s.done()
                let v = try db.instruction("UPDATE title SET version = version + 1, changed = ? WHERE id = ?")
                v.bindTo(1, now()); v.bindTo(2, k.title)
                try v.done()
                return try integrityDamaged(title: k.title) != before
            }
        }
        // An intact file is the normal case: only a change in the title list is worth an event
        if changed || !damage.isEmpty {
            forget(title: [k.title])
            events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(k.title))])
        }
        return report
    }

    /// Checks everything that is still open, one variant after another. Does nothing if a run is already active.
    func integrityRunAll() async {
        guard integrityRun.withLockedValue({ r in defer { r.active = true }; return !r.active }) else { return }
        defer { integrityRun.withLockedValue { $0 = IntegrityRun(skipped: $0.skipped) } }
        while !Task.isCancelled {
            if someoneWatching?() == true { return }
            guard let k = try? integrityNext() else { return }
            integrityRun.withLockedValue { $0.variant = k.variant; $0.done = 0; $0.total = 0; $0.paused = false }
            do {
                let r = try await integrityCheck(k)
                if let r, !r.damage.isEmpty {
                    logger.warning("Damaged: \(Self.fileId(k.variant)) \(k.path): \(r.lost) bytes lost in \(r.damage.count) places")
                } else if r != nil { logger.info("Checked, intact: \(Self.fileId(k.variant)) \(k.path)") }
                if r == nil { integrityRun.withLockedValue { $0.skipped[k.variant] = k.state } }
            } catch is CancellationError { return } catch {
                integrityRun.withLockedValue { $0.skipped[k.variant] = k.state }
                logger.notice("Not checked for damage: \(Self.fileId(k.variant)) \(k.path): \(error)")
            }
        }
    }

    /// Status for `GET /jobs/overview` (inside the lock).
    func integrityStatus() throws -> JobOverview.IntegrityStatus {
        let s = try db.instruction("SELECT count(*), count(i.variant), coalesce(sum(i.damage <> '[]'), 0) \(Self.integrityCheckable)")
        _ = try s.line()
        let r = integrityRun.withLockedValue { $0 }
        return .init(checked: Int(s.number(1)), total: Int(s.number(0)), damaged: Int(s.number(2)), automatic: integrityOn,
                     fileId: r.variant.map(Self.fileId),
                     progress: r.variant != nil && r.total > 0 ? min(1, Double(r.done) / Double(r.total)) : nil,
                     paused: !integrityOn ? "off" : r.paused ? "playback" : nil)
    }
}
