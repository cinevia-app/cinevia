/// Profiles per server (server session 14): one server serves a family, one device (Apple TV)
/// several people. Progress, continue watching, watchlist and offset belong to the profile; a device
/// or a token without a device selects its active profile (`PATCH /devices/{id}`, `PATCH /me`); without
/// a selection the default profile applies. An age rating (`fsk`) hides titles above the level and
/// blocks their streams (`403 age_rating`).
public struct Profile: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    /// `#RRGGBB`
    public var color: String?
    /// Name of a symbol the client shows (free-form, e.g. `star`, `cat`).
    public var symbol: String?
    /// Highest age rating (0, 6, 12, 16, 18); missing: no limit.
    public var fsk: Int?
    /// With `fsk`: show titles without a known rating anyway (default false: hidden).
    public var showWithoutFsk: Bool?
    /// Switching to this profile requires the PIN (the server stores only a hash).
    public var pinSet: Bool
    /// Exactly one profile is the default profile; it cannot be deleted.
    public var standard: Bool
    public var createdAt: Timestamp
    public var changedAt: Timestamp?
    /// Child profile of the kids area (Kids.swift); missing: an ordinary profile.
    public var child: Bool?
    /// Age in years, only with `child`.
    public var age: Int?
    /// Only with `child`: sees only released titles, regardless of the age rating.
    public var onlyReleased: Bool?
    /// Only with `child`: time rules; a server that names them also knows `/kids/today`.
    public var times: ChildTimes?

    public init(id: String, name: String, color: String? = nil, symbol: String? = nil, fsk: Int? = nil, showWithoutFsk: Bool? = nil,
                pinSet: Bool = false, standard: Bool = false, createdAt: Timestamp, changedAt: Timestamp? = nil,
                child: Bool? = nil, age: Int? = nil, onlyReleased: Bool? = nil, times: ChildTimes? = nil) {
        self.times = times
        self.id = id
        self.name = name
        self.color = color
        self.symbol = symbol
        self.fsk = fsk
        self.showWithoutFsk = showWithoutFsk
        self.pinSet = pinSet
        self.standard = standard
        self.createdAt = createdAt
        self.changedAt = changedAt
        self.child = child
        self.age = age
        self.onlyReleased = onlyReleased
    }

    /// Does this profile see a title with this FSK rating (nil: unknown)? For a child profile only the server knows
    /// the full answer, because releases per title and series count too.
    public func sees(fsk titleFsk: Int?) -> Bool {
        guard let limit = fsk else { return true }
        guard let f = titleFsk else { return showWithoutFsk == true }
        return f <= limit
    }

    /// Levels for `fsk`.
    public static let fskLevels = [0, 6, 12, 16, 18]
    /// Length of the PIN (digits).
    public static let pinLengths = 4...8

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, color, symbol, fsk, showWithoutFsk = "show_without_fsk", pinSet = "pin_set", standard
        case createdAt = "created_at", changedAt = "changed_at"
        case child, age, onlyReleased = "only_released", times
    }
}

/// Field of a change (PATCH): missing (remains), `null` (delete) or a value.
public enum FieldChange<T: Codable & Sendable & Equatable>: Sendable, Equatable {
    case remains
    case delete
    case set(T)

    public var value: T? { if case let .set(w) = self { return w }; return nil }
}

extension KeyedDecodingContainer {
    public func field<T>(_ type: T.Type, _ k: Key) throws -> FieldChange<T> {
        guard contains(k) else { return .remains }
        if try decodeNil(forKey: k) { return .delete }
        return .set(try decode(T.self, forKey: k))
    }
}

extension KeyedEncodingContainer {
    public mutating func field<T>(_ f: FieldChange<T>, _ k: Key) throws {
        switch f {
        case .remains: break
        case .delete: try encodeNil(forKey: k)
        case let .set(w): try encode(w, forKey: k)
        }
    }
}

/// `POST /profiles` (permission `maintain`).
public struct ProfileCreation: Codable, Sendable, Equatable {
    public var name: String
    public var color: String?
    public var symbol: String?
    public var fsk: Int?
    public var showWithoutFsk: Bool?
    /// 4 to 8 digits; the server stores only a hash.
    public var pin: String?
    /// true: becomes the new default profile.
    public var standard: Bool?

    public init(name: String, color: String? = nil, symbol: String? = nil, fsk: Int? = nil, showWithoutFsk: Bool? = nil,
                pin: String? = nil, standard: Bool? = nil) {
        self.name = name
        self.color = color
        self.symbol = symbol
        self.fsk = fsk
        self.showWithoutFsk = showWithoutFsk
        self.pin = pin
        self.standard = standard
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, color, symbol, fsk, showWithoutFsk = "show_without_fsk", pin, standard
    }
}

/// `PATCH /profiles/{id}` (permission `maintain`): missing fields remain, `null` deletes (`color`,
/// `symbol`, `fsk`, `pin`). `standard: true` makes the profile the default profile.
public struct ProfileChange: Codable, Sendable, Equatable {
    public var name: String?
    public var color: FieldChange<String>
    public var symbol: FieldChange<String>
    public var fsk: FieldChange<Int>
    public var showWithoutFsk: Bool?
    public var pin: FieldChange<String>
    public var standard: Bool?

    public init(name: String? = nil, color: FieldChange<String> = .remains, symbol: FieldChange<String> = .remains,
                fsk: FieldChange<Int> = .remains, showWithoutFsk: Bool? = nil, pin: FieldChange<String> = .remains, standard: Bool? = nil) {
        self.name = name
        self.color = color
        self.symbol = symbol
        self.fsk = fsk
        self.showWithoutFsk = showWithoutFsk
        self.pin = pin
        self.standard = standard
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        color = try c.field(String.self, .color)
        symbol = try c.field(String.self, .symbol)
        fsk = try c.field(Int.self, .fsk)
        showWithoutFsk = try c.decodeIfPresent(Bool.self, forKey: .showWithoutFsk)
        pin = try c.field(String.self, .pin)
        standard = try c.decodeIfPresent(Bool.self, forKey: .standard)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.field(color, .color)
        try c.field(symbol, .symbol)
        try c.field(fsk, .fsk)
        try c.encodeIfPresent(showWithoutFsk, forKey: .showWithoutFsk)
        try c.field(pin, .pin)
        try c.encodeIfPresent(standard, forKey: .standard)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, color, symbol, fsk, showWithoutFsk = "show_without_fsk", pin, standard
    }
}

/// `PATCH /me` (permission `control`): select the token's active profile; for a device token the
/// selection applies to the device. `profile_id: null` resets to the default profile. If the profile has a
/// PIN, `pin` must match (otherwise `403 pin_wrong`, after 5 failed attempts `429` for 15 minutes).
/// Leaving a child profile needs the parent PIN of the kids area, or an unlock (Kids.swift).
public struct ProfileSelection: Codable, Sendable, Equatable {
    public var profileId: String?
    public var pin: String?

    public init(profileId: String?, pin: String? = nil) {
        self.profileId = profileId
        self.pin = pin
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case profileId = "profile_id", pin }
}

/// `data` of the event `profile.changed`.
public struct ProfileChanged: Codable, Sendable, Equatable {
    /// `ProfileChanged.kind` (open like the other enumerations).
    public struct Kind: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let created: Self = "created"
        public static let changed: Self = "changed"
        public static let removed: Self = "removed"

        public static let known: [Self] = [.created, .changed, .removed]
    }
    public var profileId: String
    public var kind: Kind
    /// State after the change; missing for `removed`.
    public var profile: Profile?

    public init(profileId: String, kind: Kind, profile: Profile? = nil) {
        self.profileId = profileId
        self.kind = kind
        self.profile = profile
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case profileId = "profile_id", kind, profile }
}
