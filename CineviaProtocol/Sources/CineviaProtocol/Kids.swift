/// Kids area: off by default. It is on as soon as a parent PIN is set. Then a device that uses a child
/// profile (`Profile.child`) can only leave it with that PIN, and it loses every permission except
/// `read`, `play` and `control`. Changing the rules needs a short unlock (`POST /kids/unlock`).
public struct KidsArea: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// This token may change the rules until then; missing: locked.
    public var unlockedUntil: Timestamp?

    public init(enabled: Bool, unlockedUntil: Timestamp? = nil) {
        self.enabled = enabled
        self.unlockedUntil = unlockedUntil
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case enabled, unlockedUntil = "unlocked_until" }
}

/// `PATCH /kids`: `pin` switches the kids area on or replaces the parent PIN, `enabled: false` switches it off.
/// The first PIN needs no unlock; afterwards an unlock or the permission `manage` (forgotten PIN).
public struct KidsAreaChange: Codable, Sendable, Equatable {
    public var pin: String?
    public var enabled: Bool?

    public init(pin: String? = nil, enabled: Bool? = nil) {
        self.pin = pin
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case pin, enabled }
}

/// `POST /kids/unlock`.
public struct KidsUnlock: Codable, Sendable, Equatable {
    public var pin: String

    public init(pin: String) { self.pin = pin }

    enum CodingKeys: String, CodingKey, CaseIterable { case pin }
}

/// `POST /kids/profiles`: a child. The age rating follows from the age.
public struct ChildCreation: Codable, Sendable, Equatable {
    public var name: String
    /// Years; only the age is stored, no date of birth.
    public var age: Int
    public var color: String?
    public var symbol: String?

    public init(name: String, age: Int, color: String? = nil, symbol: String? = nil) {
        self.name = name
        self.age = age
        self.color = color
        self.symbol = symbol
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, age, color, symbol }
}

/// `PATCH /kids/profiles/{id}`: missing fields remain. A new `age` also sets the age rating, unless `fsk` is given.
public struct ChildChange: Codable, Sendable, Equatable {
    public var name: String?
    public var age: Int?
    public var fsk: Int?
    /// true: the child sees only what was released for it, regardless of the age rating.
    public var onlyReleased: Bool?
    public var color: String?
    public var symbol: String?
    /// Replaces the time rules completely.
    public var times: ChildTimes?

    public init(name: String? = nil, age: Int? = nil, fsk: Int? = nil, onlyReleased: Bool? = nil, color: String? = nil, symbol: String? = nil,
                times: ChildTimes? = nil) {
        self.times = times
        self.name = name
        self.age = age
        self.fsk = fsk
        self.onlyReleased = onlyReleased
        self.color = color
        self.symbol = symbol
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, age, fsk, onlyReleased = "only_released", color, symbol, times }
}

/// Decision of the parents about one title or one series.
public struct ReleaseRule: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let released: Self = "released"
    public static let hidden: Self = "hidden"

    public static let known: [Self] = [.released, .hidden]
}

/// What a child sees of a title or series (`GET /kids/releases/…`), one per child.
public struct ChildRelease: Codable, Sendable, Equatable {
    public var profileId: String
    public var name: String
    /// Result of rule, age rating and mode.
    public var visible: Bool
    /// Missing: no decision, the age rating or `only_released` applies.
    public var rule: ReleaseRule?

    public init(profileId: String, name: String, visible: Bool, rule: ReleaseRule? = nil) {
        self.profileId = profileId
        self.name = name
        self.visible = visible
        self.rule = rule
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case profileId = "profile_id", name, visible, rule }
}

/// `PUT /kids/releases/…`: `rule` missing or `null` takes the decision back; `profile_ids` missing: all children.
public struct ReleaseChange: Codable, Sendable, Equatable {
    public var rule: ReleaseRule?
    public var profileIds: [String]?

    public init(rule: ReleaseRule?, profileIds: [String]? = nil) {
        self.rule = rule
        self.profileIds = profileIds
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case rule, profileIds = "profile_ids" }
}

/// One decision of a child (`GET /kids/profiles/{id}/releases`), newest first.
public struct ReleaseEntry: Codable, Sendable, Equatable {
    /// Exactly one of the two is set.
    public var titleId: String?
    public var seriesId: String?
    public var name: String
    public var rule: ReleaseRule

    public init(titleId: String? = nil, seriesId: String? = nil, name: String, rule: ReleaseRule) {
        self.titleId = titleId
        self.seriesId = seriesId
        self.name = name
        self.rule = rule
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", seriesId = "series_id", name, rule }
}

/// A film or series without a known age rating (`GET /kids/unrated`): hidden from children until released.
public struct UnratedEntry: Codable, Sendable, Equatable {
    /// Exactly one of the two is set.
    public var titleId: String?
    public var seriesId: String?
    public var name: String
    public var year: Int?
    public var poster: String?
    /// Episodes without a rating (series only).
    public var episodes: Int?

    public init(titleId: String? = nil, seriesId: String? = nil, name: String, year: Int? = nil, poster: String? = nil, episodes: Int? = nil) {
        self.titleId = titleId
        self.seriesId = seriesId
        self.name = name
        self.year = year
        self.poster = poster
        self.episodes = episodes
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", seriesId = "series_id", name, year, poster, episodes }
}

extension Profile {
    /// Ages a child profile can have.
    public static let childAges = 0...17

    /// Age rating that belongs to an age: the highest level the child has reached, at most 16.
    public static func fskLevel(age: Int) -> Int { fskLevels.last { $0 <= min(age, 16) } ?? 0 }
}
