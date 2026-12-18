/// Lists per profile (`/lists/{list}/{title_id}`): first the watchlist, more can be added.
/// Since server session 14 the account is the token's active profile (`pro-<n>`, `GET /me`
/// `profile_id`); before that the device or token. Two people on the same Apple TV thus each have a list.
public enum Lists {
    public static let watchlist = "watchlist"
    /// Lists every server knows at least.
    public static let known = [watchlist]

    /// Account identifier before profiles: `ger-<n>` for a paired device, otherwise `tok-<n>`.
    /// Today the account is the profile ID; the function stays for migrating old data.
    public static func account(deviceId: String?, tokenId: String) -> String { deviceId ?? tokenId }
}

/// An item of a list (`GET /lists/{list}`, `PUT /lists/{list}/{title_id}`).
public struct ListItem: Codable, Sendable, Equatable {
    public var titleId: String
    public var list: String
    public var addedAt: Timestamp
    /// Short form of the title, only in `GET /lists/{list}`.
    public var title: TitleSummary?

    public init(titleId: String, list: String, addedAt: Timestamp, title: TitleSummary? = nil) {
        self.titleId = titleId
        self.list = list
        self.addedAt = addedAt
        self.title = title
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", list, addedAt = "added_at", title }
}

/// `data` of the event `list.changed`.
public struct ListChanged: Codable, Sendable, Equatable {
    public var list: String
    public var titleId: String
    /// true: added, false: removed.
    public var contained: Bool
    /// Profile ID (`pro-<n>`, like `GET /me` `profile_id`).
    public var account: String

    public init(list: String, titleId: String, contained: Bool, account: String) {
        self.list = list
        self.titleId = titleId
        self.contained = contained
        self.account = account
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case list, titleId = "title_id", contained, account }
}
