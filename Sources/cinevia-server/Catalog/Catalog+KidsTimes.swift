import CineviaProtocol
import Foundation

/// Time rules of the kids area (docs/server.md "Kids area"). `kids_day` is the account of a child for one local day,
/// `kids_watched` what of it went to which title. The time comes from the progress reports of the players.
struct KidsDay: Sendable, Equatable {
    var seconds: Double = 0
    var extraPieces = 0
    var extraMinutes = 0
    var evening = false
    var togetherUntil: Int64?
    /// Parents allowed more after the hours: open until then
    var openUntil: Int64?
    /// The minutes of the day ran out at that time
    var spentAt: Int64?
    var watched: [Int64: Watched] = [:]

    struct Watched: Sendable, Equatable {
        var seconds: Double = 0
        var duration: Double?
        var cost = 1
        var lastAt: Int64 = 0
        var lastPosition: Double = 0
    }
}

/// Pure rules, no database.
enum KidsClock {
    /// So much watching of a title is only a look
    static let look: Double = 120
    /// From the end of the time on: a natural end within this time, afterwards the server refuses the stream
    static let grace: Int64 = 15 * 60
    static let reserve: Int64 = 3 * 60
    /// Longest gap between two reports that still counts as watching (players report every 30 seconds)
    static let gap: Double = 90
    static let together: Int64 = 4 * 3600
    static let moreMinutes = 30

    struct Now: Sendable, Equatable {
        var time: Int64
        /// `yyyy-MM-dd`
        var day: String
        var weekend: Bool
        /// Seconds since local midnight by the clock on the wall
        var second: Int
    }

    static func now(_ time: Int64, zone: String?) -> Now {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
        let p = c.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: Date(timeIntervalSince1970: Double(time)))
        func two(_ n: Int?) -> String { (n ?? 0) < 10 ? "0\(n ?? 0)" : "\(n ?? 0)" }
        return Now(time: time, day: "\(p.year ?? 0)-\(two(p.month))-\(two(p.day))", weekend: p.weekday == 1 || p.weekday == 7,
                   second: (p.hour ?? 0) * 3600 + (p.minute ?? 0) * 60 + (p.second ?? 0))
    }

    /// Seconds since midnight of `HH:MM`, nil if invalid.
    static func second(_ s: String) -> Int? {
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        guard s.utf8.count == 5, p.count == 2, p.allSatisfy({ $0.utf8.count == 2 && $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }),
              let h = Int(p[0]), let m = Int(p[1]), m < 60, h < 24 || (h == 24 && m == 0) else { return nil }
        return h * 3600 + m * 60
    }

    static func rule(_ t: ChildTimes, _ n: Now) -> ChildDayRule { n.weekend ? t.weekend : t.schoolDay }

    /// How often a title counts: once from two minutes on, once more for every further run through it.
    static func runs(_ w: KidsDay.Watched) -> Int {
        guard w.seconds >= look else { return 0 }
        guard let d = w.duration, d > 0 else { return 1 }
        return 1 + Int((w.seconds - look) / max(d, look))
    }

    static func piecesUsed(_ d: KidsDay) -> Int { d.watched.values.reduce(0) { $0 + runs($1) * $1.cost } }

    private static func closesAt(_ r: ChildDayRule, _ d: KidsDay, _ n: Now) -> Int64 {
        max(n.time + Int64((second(r.to) ?? 86400) - n.second), d.openUntil ?? 0)
    }

    static func today(_ t: ChildTimes?, _ d: KidsDay, _ n: Now) -> ChildToday {
        let together = d.togetherUntil.flatMap { $0 > n.time ? $0 : nil }
        guard let t, t.enabled else { return ChildToday(limited: false) }
        let r = rule(t, n)
        guard !d.evening, together == nil else {
            return ChildToday(limited: false, from: r.from, to: r.to, evening: d.evening, togetherUntil: together.map(TimeFormat.iso))
        }
        let closes = closesAt(r, d, n), open = closes > n.time && (n.second >= second(r.from) ?? 0 || (d.openUntil ?? 0) > n.time)
        var minutes = max(0, Int((closes - n.time) / 60)), pieces: Int?, spent = false
        if t.unit == .minutes {
            let left = Double((r.minutes + d.extraMinutes) * 60) - d.seconds
            spent = left <= 0
            minutes = min(minutes, max(0, Int((left / 60).rounded(.up))))
        } else {
            let left = max(0, r.pieces + d.extraPieces - piecesUsed(d))
            pieces = left
            spent = left == 0
        }
        // By pieces what is playing has been counted and runs to its end; only the hours end it
        var over: Int64?
        if closes <= n.time { over = closes }
        if t.unit == .minutes, spent { over = min(over ?? .max, d.spentAt ?? n.time) }
        return ChildToday(limited: true, reason: !open ? .hours : spent ? .amount : nil, piecesLeft: pieces, minutesLeft: open ? minutes : 0,
                          stopBy: over.map { TimeFormat.iso($0 + grace) }, from: r.from, to: r.to)
    }

    /// nil: may be started. A title that is already running today may go on.
    static func refusesStart(_ t: ChildTimes?, _ d: KidsDay, _ n: Now, title: Int64, cost: Int) -> TimeReason? {
        let s = today(t, d, n)
        guard s.limited else { return nil }
        if s.reason == .hours { return .hours }
        guard let left = s.piecesLeft else { return s.reason }
        // Paid for and not through yet
        if let w = d.watched[title], runs(w) > 0, let l = w.duration, w.seconds < (Double(runs(w)) - 0.08) * l { return nil }
        return left >= cost ? nil : .amount
    }

    /// A running stream ends only after the grace; without a report today it is a new start.
    static func refusesStream(_ t: ChildTimes?, _ d: KidsDay, _ n: Now, title: Int64, cost: Int) -> TimeReason? {
        guard let reason = refusesStart(t, d, n, title: title, cost: cost) else { return nil }
        guard let w = d.watched[title], w.lastAt > n.time - 2 * 3600 else { return reason }
        let s = today(t, d, n)
        // Pieces used up by this very title
        guard let by = s.stopBy.flatMap(TimeFormat.fromISO) else { return s.piecesLeft != nil && w.lastAt > n.time - 600 ? nil : reason }
        return n.time <= by + reserve ? nil : reason
    }

    /// Takes a progress report into the account.
    static func report(_ d: inout KidsDay, _ t: ChildTimes, _ n: Now, title: Int64, cost: Int, position: Double, duration: Double?) {
        var w = d.watched[title] ?? KidsDay.Watched()
        w.cost = cost
        w.duration = duration ?? w.duration
        let wall = Double(n.time - w.lastAt), way = position - w.lastPosition
        // Jumps count as long as they took; a pause is not watching
        let new = w.lastAt == 0 || wall <= 0 || wall > gap || way == 0 ? 0 : way > 0 ? min(wall, max(way, 0)) : min(wall, 30)
        w.lastAt = n.time
        w.lastPosition = position
        let free = d.evening || (d.togetherUntil ?? 0) > n.time
        if !free {
            w.seconds += new
            d.seconds += new
        }
        d.watched[title] = w
        if !free, d.spentAt == nil, d.seconds >= Double((rule(t, n).minutes + d.extraMinutes) * 60) { d.spentAt = n.time }
    }

    static func change(_ d: inout KidsDay, _ t: ChildTimes, _ n: Now, _ a: ChildTodayChange) {
        if a.more == true {
            let r = rule(t, n)
            // From what was really used: whoever ran over gets the full amount on top
            if t.unit == .minutes {
                d.extraMinutes = max(d.extraMinutes, Int((d.seconds / 60).rounded(.up)) - r.minutes) + moreMinutes
            } else {
                d.extraPieces = max(d.extraPieces, piecesUsed(d) - r.pieces) + 1
            }
            d.spentAt = nil
            let until = n.time + Int64((t.unit == .minutes ? moreMinutes : 60) * 60)
            if n.second < second(r.from) ?? 0 || closesAt(r, d, n) < until { d.openUntil = until }
        }
        if let e = a.evening { d.evening = e }
        if let g = a.together { d.togetherUntil = g ? n.time + together : nil }
    }

    /// Field and message of the first invalid value.
    static func invalid(_ t: ChildTimes) -> (field: String, Message)? {
        guard t.unit.isKnown else { return ("times.unit", Message("not_one_of", ["values": .list(TimeUnit.known.map { .text($0.rawValue) }), "value": .text(t.unit.rawValue)])) }
        for (name, r) in [("school_day", t.schoolDay), ("weekend", t.weekend)] {
            guard (1...20).contains(r.pieces) else { return ("times.\(name).pieces", Message("range_between", ["from": .whole(1), "to": .whole(20)])) }
            guard (5...1440).contains(r.minutes) else { return ("times.\(name).minutes", Message("range_between", ["from": .whole(5), "to": .whole(1440)])) }
            guard let a = second(r.from), let b = second(r.to), a < b else { return ("times.\(name)", Message("child_hours")) }
        }
        if let z = t.timeZone, TimeZone(identifier: z) == nil { return ("times.time_zone", Message("time_zone_unknown", ["value": .text(z)])) }
        return nil
    }
}

extension Catalog {
    /// In the catalog's init (under the lock), after `kidsTable`.
    func kidsTimesTable() throws {
        if try !columnPresent("profile", "times") { try db.run("ALTER TABLE profile ADD COLUMN times TEXT") }
        try db.run("""
            CREATE TABLE IF NOT EXISTS kids_day (
                profile INTEGER NOT NULL,
                day TEXT NOT NULL,
                seconds REAL NOT NULL,
                extra_pieces INTEGER NOT NULL,
                extra_minutes INTEGER NOT NULL,
                evening INTEGER NOT NULL,
                together_until INTEGER,
                open_until INTEGER,
                spent_at INTEGER,
                PRIMARY KEY (profile, day)
            );
            CREATE TABLE IF NOT EXISTS kids_watched (
                profile INTEGER NOT NULL,
                day TEXT NOT NULL,
                title INTEGER NOT NULL,
                seconds REAL NOT NULL,
                duration REAL,
                cost INTEGER NOT NULL,
                last_at INTEGER NOT NULL,
                last_position REAL NOT NULL,
                PRIMARY KEY (profile, day, title)
            );
            """)
    }

    /// Without lock.
    private func kidsDay(_ profile: Int64, _ day: String) throws -> KidsDay {
        var d = KidsDay()
        let s = try db.instruction("SELECT seconds, extra_pieces, extra_minutes, evening, together_until, open_until, spent_at FROM kids_day WHERE profile = ? AND day = ?")
        s.bindTo(1, profile); s.bindTo(2, day)
        if try s.line() {
            d = KidsDay(seconds: s.decimalOrNil(0) ?? 0, extraPieces: Int(s.number(1)), extraMinutes: Int(s.number(2)), evening: s.number(3) != 0,
                        togetherUntil: s.numberOrNil(4), openUntil: s.numberOrNil(5), spentAt: s.numberOrNil(6))
        }
        let w = try db.instruction("SELECT title, seconds, duration, cost, last_at, last_position FROM kids_watched WHERE profile = ? AND day = ?")
        w.bindTo(1, profile); w.bindTo(2, day)
        while try w.line() {
            d.watched[w.number(0)] = .init(seconds: w.decimalOrNil(1) ?? 0, duration: w.decimalOrNil(2), cost: Int(w.number(3)), lastAt: w.number(4),
                                           lastPosition: w.decimalOrNil(5) ?? 0)
        }
        return d
    }

    /// Without lock. Only the current day is kept: the account is no log of what the child watched.
    private func kidsDayStore(_ profile: Int64, _ day: String, _ d: KidsDay, title: Int64? = nil) throws {
        try db.transaction {
            for t in ["kids_day", "kids_watched"] {
                let o = try db.instruction("DELETE FROM \(t) WHERE profile = ? AND day <> ?")
                o.bindTo(1, profile); o.bindTo(2, day)
                try o.done()
            }
            let s = try db.instruction("INSERT OR REPLACE INTO kids_day (profile, day, seconds, extra_pieces, extra_minutes, evening, together_until, open_until, spent_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
            s.bindTo(1, profile); s.bindTo(2, day); s.bindTo(3, d.seconds); s.bindTo(4, Int64(d.extraPieces)); s.bindTo(5, Int64(d.extraMinutes))
            s.bindTo(6, Int64(d.evening ? 1 : 0)); s.bindTo(7, d.togetherUntil); s.bindTo(8, d.openUntil); s.bindTo(9, d.spentAt)
            try s.done()
            if let title, let w = d.watched[title] {
                let x = try db.instruction("INSERT OR REPLACE INTO kids_watched (profile, day, title, seconds, duration, cost, last_at, last_position) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
                x.bindTo(1, profile); x.bindTo(2, day); x.bindTo(3, title); x.bindTo(4, w.seconds); x.bindTo(5, w.duration); x.bindTo(6, Int64(w.cost))
                x.bindTo(7, w.lastAt); x.bindTo(8, w.lastPosition)
                try x.done()
            }
        }
    }

    /// Without lock: a film counts twice an episode.
    private func kidsCost(_ title: Int64) throws -> Int { try accessPerTitle()[title]?.series == nil ? 2 : 1 }

    /// The time rules apply only in a child profile while the kids area is on.
    private func timesRaw(_ p: ProfileLine) throws -> ChildTimes? {
        guard p.child, let t = p.times, t.enabled, try kidsPinRaw() != nil else { return nil }
        return t
    }

    func kidsToday(_ p: ProfileLine, now: Int64) throws -> ChildToday {
        try db.withLock {
            guard let t = try timesRaw(p) else { return ChildToday(limited: false) }
            let n = KidsClock.now(now, zone: t.timeZone)
            return KidsClock.today(t, try kidsDay(p.number, n.day), n)
        }
    }

    /// Exceptions of the parents for today; nil: no time rules are on.
    func kidsTodayChange(_ p: ProfileLine, _ a: ChildTodayChange, now: Int64) throws -> ChildToday? {
        let r: ChildToday? = try db.withLock {
            guard let t = try timesRaw(p) else { return nil }
            let n = KidsClock.now(now, zone: t.timeZone)
            var d = try kidsDay(p.number, n.day)
            KidsClock.change(&d, t, n, a)
            try kidsDayStore(p.number, n.day, d)
            return KidsClock.today(t, d, n)
        }
        // The child's device shows it at once
        if r != nil { profileReported(p.id, .changed, p) }
        return r
    }

    /// A player reported its position. Positions reported later (no connection) are not watching time of now; a time in
    /// the future can only be a clock that is ahead (see `progressSet`) and counts.
    func kidsReport(_ p: ProfileLine, title: Int64, position: Double, duration: Double?, changed: Int64, now: Int64) throws {
        guard p.child, now - changed <= Self.progressNow else { return }
        try db.withLock {
            guard let t = try timesRaw(p) else { return }
            let n = KidsClock.now(now, zone: t.timeZone)
            var d = try kidsDay(p.number, n.day)
            KidsClock.report(&d, t, n, title: title, cost: try kidsCost(title), position: position, duration: duration)
            try kidsDayStore(p.number, n.day, d, title: title)
        }
    }

    enum KidsStart: Sendable { case start(title: Int64), stream(variant: Int64) }

    struct KidsRefusal: Sendable, Equatable {
        var reason: TimeReason
        /// A film is worth more than what is left, an episode would still fit
        var tooMuch = false
    }

    /// Why this child may not play that now; nil: it may.
    func kidsRefuses(_ p: ProfileLine, _ what: KidsStart, now: Int64) throws -> KidsRefusal? {
        guard p.child else { return nil }
        return try db.withLock {
            guard let t = try timesRaw(p) else { return nil }
            let n = KidsClock.now(now, zone: t.timeZone), d = try kidsDay(p.number, n.day)
            func refusal(_ r: TimeReason?) -> KidsRefusal? {
                r.map { KidsRefusal(reason: $0, tooMuch: $0 == .amount && (KidsClock.today(t, d, n).piecesLeft ?? 0) > 0) }
            }
            switch what {
            case let .start(title): return refusal(KidsClock.refusesStart(t, d, n, title: title, cost: try kidsCost(title)))
            case let .stream(variant):
                let s = try db.instruction("SELECT title FROM variant WHERE id = ?")
                s.bindTo(1, variant)
                guard try s.line() else { return nil }
                let title = s.number(0)
                return refusal(KidsClock.refusesStream(t, d, n, title: title, cost: try kidsCost(title)))
            }
        }
    }
}
