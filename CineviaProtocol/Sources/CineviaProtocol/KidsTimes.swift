/// What a child's daily amount is counted in.
public struct TimeUnit: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// An episode counts 1, a film 2.
    public static let pieces: Self = "pieces"
    public static let minutes: Self = "minutes"

    public static let known: [Self] = [.pieces, .minutes]
}

/// Rule for one kind of day. Both amounts are kept, `ChildTimes.unit` says which one counts.
public struct ChildDayRule: Codable, Sendable, Equatable {
    /// An episode counts 1, a film 2.
    public var pieces: Int
    public var minutes: Int
    /// `HH:MM`, local time in `ChildTimes.timeZone`.
    public var from: String
    /// `HH:MM`, later than `from`; `24:00` is the end of the day.
    public var to: String

    public init(pieces: Int, minutes: Int, from: String, to: String) {
        self.pieces = pieces
        self.minutes = minutes
        self.from = from
        self.to = to
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case pieces, minutes, from, to }
}

/// Time rules of a child, off by default. They count over all devices, because the server keeps the account.
public struct ChildTimes: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var unit: TimeUnit
    /// Monday to Friday.
    public var schoolDay: ChildDayRule
    /// Saturday and Sunday.
    public var weekend: ChildDayRule
    /// IANA name, e.g. `Europe/Berlin`; missing: that of the server.
    public var timeZone: String?

    public init(enabled: Bool, unit: TimeUnit = .pieces, schoolDay: ChildDayRule, weekend: ChildDayRule, timeZone: String? = nil) {
        self.enabled = enabled
        self.unit = unit
        self.schoolDay = schoolDay
        self.weekend = weekend
        self.timeZone = timeZone
    }

    /// What a child starts with when the rules are switched on.
    public static func suggestion(age: Int) -> ChildTimes {
        let m = age < 6 ? 30 : age < 10 ? 45 : 60
        return ChildTimes(enabled: false, schoolDay: ChildDayRule(pieces: 1, minutes: m, from: "16:00", to: age < 10 ? "18:30" : "20:00"),
                          weekend: ChildDayRule(pieces: 2, minutes: m * 2, from: "08:00", to: age < 10 ? "19:00" : "20:00"))
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case enabled, unit, schoolDay = "school_day", weekend, timeZone = "time_zone" }
}

/// Why a child cannot start anything at the moment.
public struct TimeReason: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// The amount of the day is used up.
    public static let amount: Self = "amount"
    /// Outside the allowed hours.
    public static let hours: Self = "hours"

    public static let known: [Self] = [.amount, .hours]
}

/// How the day of a child stands (`GET /kids/today`, `GET`/`PATCH /kids/profiles/{id}/today`).
public struct ChildToday: Codable, Sendable, Equatable {
    /// false: no time rules apply right now (none set, film evening, watching together).
    public var limited: Bool
    /// Set: nothing new can be started.
    public var reason: TimeReason?
    /// Only while limited by pieces: what is left, an episode counts 1, a film 2.
    public var piecesLeft: Int?
    /// Only while limited: minutes until the amount is used up or the hours end, whichever comes first.
    public var minutesLeft: Int?
    /// What is playing may run to a natural end until then; afterwards the server ends it.
    public var stopBy: Timestamp?
    /// Begin of the allowed hours of this day, `HH:MM`.
    public var from: String?
    public var to: String?
    /// No limits until the end of the day.
    public var evening: Bool
    /// Watching together with the parents: does not count until then.
    public var togetherUntil: Timestamp?

    public init(limited: Bool, reason: TimeReason? = nil, piecesLeft: Int? = nil, minutesLeft: Int? = nil, stopBy: Timestamp? = nil,
                from: String? = nil, to: String? = nil, evening: Bool = false, togetherUntil: Timestamp? = nil) {
        self.limited = limited
        self.reason = reason
        self.piecesLeft = piecesLeft
        self.minutesLeft = minutesLeft
        self.stopBy = stopBy
        self.from = from
        self.to = to
        self.evening = evening
        self.togetherUntil = togetherUntil
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case limited, reason, piecesLeft = "pieces_left", minutesLeft = "minutes_left", stopBy = "stop_by", from, to, evening, togetherUntil = "together_until"
    }
}

/// `PATCH /kids/profiles/{id}/today`: exceptions for today, the rules stay.
public struct ChildTodayChange: Codable, Sendable, Equatable {
    /// true: one more episode or 30 more minutes, also after the allowed hours.
    public var more: Bool?
    public var evening: Bool?
    /// true: what is watched in the next 4 hours does not count; false: ends that.
    public var together: Bool?

    public init(more: Bool? = nil, evening: Bool? = nil, together: Bool? = nil) {
        self.more = more
        self.evening = evening
        self.together = together
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case more, evening, together }
}
