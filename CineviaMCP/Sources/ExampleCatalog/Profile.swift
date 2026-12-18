import CineviaMCP
import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Profiles as on the server (openapi.yaml `/profiles`, `PATCH /me`), only in memory. Two demo profiles:
/// `pro-1` Family (default) and `pro-2` Kids (up to FSK 12, without PIN). The choice applies per device,
/// otherwise per token; watch list and title list follow the active profile. Simplification compared to the
/// server: progress and offset stay shared, the PIN is kept in plain text in memory.
struct ProfileInventory: Sendable {
    var profiles: [Profile]
    var pins: [String: String] = [:]
    /// Account (`ger-<n>` / `tok-<n>`) -> profile ID
    var choice: [String: String] = [:]
    var counter: Int
    var failedAttempts: [String: Int] = [:]

    static let now = "2026-11-09T10:00:00Z"
    static let demo = ProfileInventory(profiles: [
        Profile(id: "pro-1", name: "Family", color: "#3366CC", symbol: "house", pinSet: false, standard: true, createdAt: now),
        Profile(id: "pro-2", name: "Kids", color: "#33AA55", symbol: "star", fsk: 12, pinSet: false, standard: false, createdAt: now),
    ], counter: 2)

    var standard: Profile { profiles.first(where: \.standard) ?? profiles[0] }
    func active(_ account: String) -> Profile { choice[account].flatMap { id in profiles.first { $0.id == id } } ?? standard }
}

extension ExampleRest {
    /// Account for the choice and the watch list: the device, otherwise the token.
    static func chooser(_ z: AccessGrant) -> String { Lists.account(deviceId: z.deviceId, tokenId: z.tokenId) }

    /// The watch list belongs to the active profile.
    func account(_ z: AccessGrant) -> String { profileInventory.active(Self.chooser(z)).id }

    func activeProfile(_ z: AccessGrant?) -> Profile? { z.map { profileInventory.active(Self.chooser($0)) } }

    /// 403 if the profile cannot see the title (age rating).
    func locked(_ title: Title, _ z: AccessGrant?) -> HTTPResponse? {
        guard let p = activeProfile(z), !p.sees(fsk: title.metadata?.fsk) else { return nil }
        return Self.problem(403, .ageRating, "Title \(title.id) is locked for this profile (age rating).",
                            detailCode: "age_rating_title", detailValues: ["title_id": .text(title.id)])
    }

    /// Media lock as on the server: file, stream, content, chapters and images of a title that the active
    /// profile cannot see return `403 age_rating`. A file is locked if every title with it is locked.
    /// Unknown IDs pass through (404 in the handler); `?access=` without a token has no profile.
    func mediaLocked(_ target: Target, _ z: AccessGrant?) async -> HTTPResponse? {
        guard let p = activeProfile(z) else { return nil }
        let fsk: [Int?]
        switch target {
        case let .file(id), let .stream(id), let .content(id, _), let .chapters(id):
            fsk = await catalog.fskToFile(id)
        case let .poster(id), let .backdrop(id):
            guard let f = await catalog.fsk(title: id) else { return nil }
            fsk = [f]
        default: return nil
        }
        guard !fsk.isEmpty, !fsk.contains(where: { p.sees(fsk: $0) }) else { return nil }
        return Self.problem(403, .ageRating, "Locked for the profile \(p.name) (age rating).",
                            detailCode: "age_rating", detailValues: ["profile": .text(p.name)])
    }

    static func profileMissing(_ id: String) -> HTTPResponse {
        problem(404, .notFound, "Profile \(id) does not exist.", detailCode: "profile_unknown", detailValues: ["profile_id": .text(id)])
    }

    static func profileField(_ field: String, _ text: String) -> HTTPResponse {
        problem(400, .invalidRequest, "\(field): \(text)", detailCode: "field_invalid", detailValues: ["field": .text(field)])
    }

    /// Field check as on the server; nil if everything is fine.
    static func profileCheck(name: String?, color: String?, symbol: String?, fsk: Int?, pin: String?) -> HTTPResponse? {
        if let n = name, n.isEmpty || n.count > 40 { return profileField("name", "1 to 40 characters") }
        if let f = color, f.count != 7 || !f.hasPrefix("#") || !f.dropFirst().allSatisfy(\.isHexDigit) { return profileField("color", "#RRGGBB") }
        if let s = symbol, s.isEmpty || s.count > 32 || !s.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_" || $0 == "-") }) {
            return profileField("symbol", "a-z, 0-9, _ and -")
        }
        if let f = fsk, !Profile.fskLevels.contains(f) { return profileField("fsk", "0, 6, 12, 16 or 18") }
        if let p = pin, !Profile.pinLengths.contains(p.count) || !p.allSatisfy(\.isNumber) { return profileField("pin", "4 to 8 digits") }
        return nil
    }

    func profileRequest(_ a: HTTPRequest) -> HTTPResponse {
        if a.method == "GET" { return Self.json(200, Listing(profileInventory.profiles.sorted { ($0.standard ? 0 : 1, $0.id.count, $0.id) < ($1.standard ? 0 : 1, $1.id.count, $1.id) })) }
        guard let n = Self.readInto(ProfileCreation.self, a) else { return Self.problem(400, .invalidRequest, "Body is not a ProfileCreation (name)") }
        if let f = Self.profileCheck(name: n.name, color: n.color, symbol: n.symbol, fsk: n.fsk, pin: n.pin) { return f }
        profileInventory.counter += 1
        let id = "pro-\(profileInventory.counter)"
        let p = Profile(id: id, name: n.name, color: n.color, symbol: n.symbol, fsk: n.fsk, showWithoutFsk: n.showWithoutFsk, pinSet: n.pin != nil,
                       standard: n.standard == true, createdAt: ProfileInventory.now)
        if p.standard { for i in profileInventory.profiles.indices { profileInventory.profiles[i].standard = false } }
        profileInventory.profiles.append(p)
        profileInventory.pins[id] = n.pin
        proto("Profile \(id) \"\(p.name)\" created")
        return Self.json(201, p)
    }

    func profileRequest(_ id: String, _ a: HTTPRequest) -> HTTPResponse {
        guard let i = profileInventory.profiles.firstIndex(where: { $0.id == id }) else { return Self.profileMissing(id) }
        switch a.method {
        case "GET": return Self.json(200, profileInventory.profiles[i])
        case "DELETE":
            guard !profileInventory.profiles[i].standard else {
                return Self.problem(409, .profileStandard, "The default profile cannot be deleted; make another one the default first.",
                                    detailCode: "profile_default")
            }
            profileInventory.profiles.remove(at: i)
            profileInventory.pins[id] = nil
            profileInventory.choice = profileInventory.choice.filter { $0.value != id }
            return HTTPResponse(status: 204, header: [], content: .data(Data()))
        default:
            guard let x = Self.readInto(ProfileChange.self, a) else { return Self.problem(400, .invalidRequest, "Body is not a ProfileChange") }
            if let f = Self.profileCheck(name: x.name, color: x.color.value, symbol: x.symbol.value, fsk: x.fsk.value, pin: x.pin.value) { return f }
            if x.standard == false { return Self.profileField("standard", "make another profile the default") }
            var p = profileInventory.profiles[i]
            if let n = x.name { p.name = n }
            func apply<T>(_ f: FieldChange<T>, _ target: inout T?) {
                switch f { case .remains: break; case .delete: target = nil; case let .set(w): target = w }
            }
            apply(x.color, &p.color)
            apply(x.symbol, &p.symbol)
            apply(x.fsk, &p.fsk)
            if let o = x.showWithoutFsk { p.showWithoutFsk = o }
            var pin = profileInventory.pins[id]
            apply(x.pin, &pin)
            profileInventory.pins[id] = pin
            p.pinSet = pin != nil
            if x.standard == true { for j in profileInventory.profiles.indices { profileInventory.profiles[j].standard = false }; p.standard = true }
            p.changedAt = ProfileInventory.now
            profileInventory.profiles[i] = p
            return Self.json(200, p)
        }
    }

    func me(_ z: AccessGrant) -> Me {
        Me(tokenId: z.tokenId, name: z.name, permissions: z.permissions, deviceId: z.deviceId, profileId: account(z))
    }

    /// `PATCH /me` (and `profile_id` in `PATCH /devices/{id}`): choice with PIN, 5 failed attempts, then 429.
    func profileChoose(_ target: String?, pin: String?, forValue chooser: String) -> HTTPResponse? {
        guard let target, !target.isEmpty else { profileInventory.choice[chooser] = nil; return nil }
        guard let p = profileInventory.profiles.first(where: { $0.id == target }) else {
            return Self.problem(400, .invalidRequest, "Profile \(target) does not exist.", detailCode: "profile_unknown", detailValues: ["profile_id": .text(target)])
        }
        if let expected = profileInventory.pins[p.id] {
            if profileInventory.failedAttempts[p.id, default: 0] >= 5 {
                return Self.problem(429, .tooManyRequests, "Too many wrong PINs; try again in 900 seconds.", header: [("Retry-After", "900")],
                                    detailCode: "pin_locked", detailValues: ["seconds": .whole(900)])
            }
            guard pin == expected else {
                profileInventory.failedAttempts[p.id, default: 0] += 1
                return Self.problem(403, .pinWrong, "Wrong PIN for the profile \(p.name).", detailCode: "pin_wrong", detailValues: ["profile": .text(p.name)])
            }
            profileInventory.failedAttempts[p.id] = nil
        }
        profileInventory.choice[chooser] = p.id
        return nil
    }

    func meChange(_ a: HTTPRequest, _ z: AccessGrant) -> HTTPResponse {
        guard z.permissions.contains(.control) else { return Self.problem(403, .permissionMissing, Message("permission_needed", ["permission": .text("control")])) }
        guard let w = Self.readInto(ProfileSelection.self, a) else { return Self.problem(400, .invalidRequest, "Body is not a ProfileSelection (profile_id, pin)") }
        if let f = profileChoose(w.profileId, pin: w.pin, forValue: Self.chooser(z)) { return f }
        return Self.json(200, me(z))
    }
}
