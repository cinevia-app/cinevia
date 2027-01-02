import CineviaProtocol

/// What counts as a time in a film. Real players send values a little off (a position past the end, a duration of 0), but none
/// beyond 30 years; such a number is refused at the entrance, and one already stored is limited when it is read.
enum PlaybackSeconds {
    static let atMost = 1_000_000_000
    static func plausible(_ s: Double) -> Bool { abs(s) <= Double(atMost) }
    static func limited(_ s: Double) -> Double { min(max(s, 0), Double(atMost)) }
    static var message: Message { Message("range_seconds", ["from": .whole(0), "to": .whole(atMost)]) }
}

/// Playback position per profile and title, across devices (`/progress`). It belongs to the title,
/// not to the variant; `changed` is the device's clock time (seconds), at most the server's; the newer position wins.
extension Catalog {
    /// From this share of the duration on, a title counts as watched if the client says nothing.
    static let watchedFrom = 0.92
    /// A report at most this many seconds old comes from someone watching now, not from a device that was offline.
    static let progressNow: Int64 = 120

    enum ProgressSet: Sendable, Equatable {
        case saved(PlaybackProgress)
        /// The stored position is newer; it stays.
        case stale(PlaybackProgress)
        case titleMissing
    }

    private static let progressColumns = "title, variant, position, duration, watched, changed, device"

    private static func progress(_ s: Instruction, profile: Int64) -> PlaybackProgress {
        PlaybackProgress(titleId: titleId(s.number(0)), fileId: s.numberOrNil(1).map { "dat-\($0)" },
                    position: PlaybackSeconds.limited(s.decimalOrNil(2) ?? 0), duration: s.decimalOrNil(3).map(PlaybackSeconds.limited), watched: s.number(4) != 0,
                    changedAt: TimeFormat.iso(s.number(5)), deviceId: s.numberOrNil(6).map { "ger-\($0)" }, profileId: "pro-\(profile)")
    }

    func progress(title: Int64, profile: Int64) throws -> PlaybackProgress? {
        try db.withLock {
            if let e = progressOpen.statuses[.init(profile: profile, title: title)] { return e.progress(title: title, profile: profile) }
            let s = try db.instruction("SELECT \(Self.progressColumns) FROM progress WHERE title = ? AND profile = ?", withoutPrework: true)
            s.bindTo(1, title); s.bindTo(2, profile)
            return try s.line() ? Self.progress(s, profile: profile) : nil
        }
    }

    /// Most recently changed first; `total` across all pages. `without`: titles the profile does not see.
    func progressUpdates(watched: Bool?, profile: Int64, without: Set<Int64> = [], limit: Int, fromPoint: Int) throws -> (items: [PlaybackProgress], total: Int) {
        try db.withLock {
            let location = "WHERE profile = \(profile)" + (watched.map { " AND watched = \($0 ? 1 : 0)" } ?? "")
            guard without.isEmpty else {
                // with an age rating: few positions, filter in memory
                let s = try db.instruction("SELECT \(Self.progressColumns) FROM progress \(location) ORDER BY changed DESC, title DESC")
                var r: [PlaybackProgress] = []
                while try s.line() { if !without.contains(s.number(0)) { r.append(Self.progress(s, profile: profile)) } }
                return (Array(r.dropFirst(fromPoint).prefix(limit)), r.count)
            }
            let z = try db.instruction("SELECT count(*) FROM progress \(location)")
            let total = try z.line() ? Int(z.number(0)) : 0
            let s = try db.instruction("SELECT \(Self.progressColumns) FROM progress \(location) ORDER BY changed DESC, title DESC LIMIT ? OFFSET ?")
            s.bindTo(1, Int64(limit)); s.bindTo(2, Int64(fromPoint))
            var r: [PlaybackProgress] = []
            while try s.line() { r.append(Self.progress(s, profile: profile)) }
            return (r, total)
        }
    }

    /// The position applies immediately (reading, event); it goes into the database in batches: at the latest after
    /// `progressSaveSeconds`, immediately when `watched` changes (a power failure should no longer take away the end of a
    /// film), and before any other access to the table (`Database.prework`). A viewer reports
    /// every ten seconds; without batching that would be a transaction on the card each time (server session 42).
    ///
    /// A time in the future can only be a wrong clock: it counts as `now`, otherwise this position would win against every
    /// other device until then. Same for a stored one (from before this limit, or the server's clock was ahead).
    func progressSet(title: Int64, profile: Int64, _ m: ProgressMessage, changed: Int64, variant: Int64?, device: Int64?,
                           clock: Double = RequestLimit.clock(), now: Int64 = Posix.now) throws -> ProgressSet {
        var changed = min(changed, now)
        let result: ProgressSet = try db.withLock {
            let t = try db.instruction("SELECT 1 FROM title WHERE id = ?")
            t.bindTo(1, title)
            guard try t.line() else { return .titleMissing }
            let key = ProgressOpen.LookupKey(profile: profile, title: title)
            var old = progressOpen.statuses[key]
            if old == nil {
                let a = try db.instruction("SELECT \(Self.progressColumns) FROM progress WHERE title = ? AND profile = ?", withoutPrework: true)
                a.bindTo(1, title); a.bindTo(2, profile)
                if try a.line() {
                    old = .init(variant: a.numberOrNil(1), position: a.decimalOrNil(2) ?? 0, duration: a.decimalOrNil(3),
                                watched: a.number(4) != 0, changed: a.number(5), device: a.numberOrNil(6))
                }
            }
            if let o = old, o.changed > now {
                // When it really was is unknown: whoever is watching now replaces it, a late report does not. The time
                // is corrected in any case, so that a device with a slow clock gets past it as well.
                let s = try db.instruction("UPDATE progress SET changed = ?1 WHERE title = ?2 AND profile = ?3 AND changed > ?1", withoutPrework: true)
                s.bindTo(1, now); s.bindTo(2, title); s.bindTo(3, profile)
                try s.done()
                progressOpen.statuses[key]?.changed = now
                old?.changed = now
                if changed >= now - Self.progressNow { changed = now }
            }
            if let old, old.changed > changed { return .stale(old.progress(title: title, profile: profile)) }
            let watched = m.watched ?? m.duration.map { $0 > 0 && m.position >= $0 * Self.watchedFrom } ?? false
            let new = ProgressOpen.Status(variant: variant, position: m.position, duration: m.duration, watched: watched, changed: changed, device: device)
            progressOpen.statuses[key] = new
            progressOpen.since = progressOpen.since ?? clock
            progressOpen.reported &+= 1
            if progressSaveSeconds <= 0 || watched != (old?.watched ?? false) || clock - (progressOpen.since ?? clock) >= progressSaveSeconds {
                try progressSaveInLock()
            }
            return .saved(new.progress(title: title, profile: profile))
        }
        if case let .saved(f) = result, let data = try? JSONValue.off(f).object {
            events?.sendMessage(.progressChanged, data)
        }
        return result
    }

    /// Pending playback positions into the database in one go. `ifDue`: only if the oldest one has been waiting
    /// as long as `progressSaveSeconds` (timer in the server). Returns how many were written.
    @discardableResult
    func progressSave(ifDue: Bool = false, clock: Double = RequestLimit.clock()) throws -> Int {
        try db.withLock {
            if ifDue, let since = progressOpen.since, clock - since < progressSaveSeconds { return 0 }
            return try progressSaveInLock()
        }
    }

    /// Under `db.withLock`; inside a running transaction without its own.
    @discardableResult
    func progressSaveInLock() throws -> Int {
        let open = progressOpen.statuses
        guard !open.isEmpty else { return 0 }
        func writeFile() throws {
            // only for titles that still exist (one may have been removed or merged in the meantime)
            let s = try db.instruction("""
                INSERT OR REPLACE INTO progress (\(Self.progressColumns), profile)
                SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8 WHERE EXISTS (SELECT 1 FROM title WHERE id = ?1)
                  AND coalesce((SELECT changed FROM progress WHERE title = ?1 AND profile = ?8), -1) <= ?6
                """, withoutPrework: true)
            for (k, e) in open {
                s.reset()
                s.bindTo(1, k.title); s.bindTo(2, e.variant); s.bindTo(3, e.position); s.bindTo(4, e.duration)
                s.bindTo(5, Int64(e.watched ? 1 : 0)); s.bindTo(6, e.changed); s.bindTo(7, e.device); s.bindTo(8, k.profile)
                try s.done()
            }
        }
        if db.inTransaction { try writeFile() } else { try db.transaction(writeFile) }
        progressOpen.statuses = [:]
        progressOpen.since = nil
        progressOpen.runs &+= 1
        return open.count
    }

    /// For `GET /metrics`: pending positions, reports and write runs since the start.
    var progressStatus: (pending: Int, reported: UInt64, runs: UInt64) {
        db.withLock { (progressOpen.statuses.count, progressOpen.reported, progressOpen.runs) }
    }

    /// true if there was a position.
    func progressDelete(title: Int64, profile: Int64) throws -> Bool {
        try db.withLock {
            let open = progressOpen.statuses.removeValue(forKey: .init(profile: profile, title: title)) != nil
            if progressOpen.statuses.isEmpty { progressOpen.since = nil }
            let s = try db.instruction("DELETE FROM progress WHERE title = ? AND profile = ?", withoutPrework: true)
            s.bindTo(1, title); s.bindTo(2, profile)
            try s.done()
            return db.changedLines > 0 || open
        }
    }
}

/// Playback positions the catalog has not written yet (the newest per profile and title).
struct ProgressOpen {
    struct LookupKey: Hashable { var profile: Int64; var title: Int64 }
    struct Status: Equatable {
        var variant: Int64?
        var position: Double
        var duration: Double?
        var watched: Bool
        var changed: Int64
        var device: Int64?

        func progress(title: Int64, profile: Int64) -> PlaybackProgress {
            PlaybackProgress(titleId: Catalog.titleId(title), fileId: variant.map { "dat-\($0)" }, position: position, duration: duration,
                        watched: watched, changedAt: TimeFormat.iso(changed), deviceId: device.map { "ger-\($0)" }, profileId: "pro-\(profile)")
        }
    }

    var statuses: [LookupKey: Status] = [:]
    /// Monotonic clock time since the oldest pending one has been waiting.
    var since: Double?
    /// Reports and write runs since the start.
    var reported: UInt64 = 0
    var runs: UInt64 = 0
}
