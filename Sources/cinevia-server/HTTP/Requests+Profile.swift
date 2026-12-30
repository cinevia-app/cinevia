import CineviaProtocol
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1

/// Failed attempts when switching to a profile with a PIN: after 5 wrong PINs per device and profile, `429` for 15 minutes.
/// Lives only in memory, like the attempt limit of pairing.
final class PinLock: Sendable {
    static let attempts = 5
    static let lockSeconds: Int64 = 900
    private let snapshot = NIOLockedValueBox<[String: (failure: Int, to: Int64)]>([:])

    init() {}

    /// Per device (a token without a device: per token), so that one device cannot lock out the others.
    static func key(_ t: AccessGrant.Token, _ target: String) -> String { "\(t.device.map { "ger-\($0)" } ?? t.id)|\(target)" }

    /// Remaining seconds of the lock, otherwise nil.
    func locked(_ key: String, now: Int64) -> Int64? {
        snapshot.withLockedValue { s in
            guard let e = s[key], e.to > now else { return nil }
            return e.to - now
        }
    }

    /// Count a failed attempt; true if it is now locked.
    func failedAttempt(_ key: String, now: Int64) -> Bool {
        snapshot.withLockedValue { s in
            var e = s[key] ?? (0, 0)
            if e.to != 0, e.to <= now { e = (0, 0) }
            e.failure += 1
            if e.failure >= Self.attempts { e.to = now + Self.lockSeconds }
            s[key] = e
            return e.to > now
        }
    }

    func success(_ key: String) { snapshot.withLockedValue { _ = $0.removeValue(forKey: key) } }
}

/// `/profiles` and the profile selection (`PATCH /me`, `PATCH /devices/{id}` with `profile_id`).
extension RequestHandler {
    func profileNumber(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Int64? {
        guard let n = AccessGrant.number(id, prefix: "pro-") else {
            failure(context, k, .notFound, "not_found", Message("profile_unknown", ["profile_id": .text(id)]))
            return nil
        }
        return n
    }

    func profileResponse(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ e: ProfileResult, _ id: String, new: Bool = false) {
        switch e {
        case let .ok(p): json(context, k, new ? .created : .ok, JSON.encode(p.proto))
        case .missing: failure(context, k, .notFound, "not_found", Message("profile_unknown", ["profile_id": .text(id)]))
        case let .invalid(field, m): invalid(context, k, field, m)
        case .standard: failure(context, k, .conflict, "profile_default", Message("profile_default"))
        }
    }

    func profileList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let catalog = services.catalog
        inPool(context, k, { try catalog.profiles() }) { p in
            self.json(context, k, .ok, JSON.encode(Listing(p.map(\.proto))))
        }
    }

    func profileRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = profileNumber(context, k, id) else { return }
        let catalog = services.catalog
        inPool(context, k, { try catalog.profile(n) }) { p in
            self.profileResponse(context, k, p.map(ProfileResult.ok) ?? .missing, id)
        }
    }

    func profileCreate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let a = readInto(ProfileCreation.self, context, k, content) else { return }
        let catalog = services.catalog, now = Posix.now
        inPool(context, k, { try catalog.profileCreate(a, now: now) }) { e in
            if case let .ok(p) = e {
                self.services.logger.notice("Profile \(p.id) \"\(p.name)\" created (by \(t.id))")
                self.services.audit.writeFile("profile_created", from: t.id, target: p.id, p.name)
            }
            self.profileResponse(context, k, e, "", new: true)
        }
    }

    func profileChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let n = profileNumber(context, k, id), let a = readInto(ProfileChange.self, context, k, content) else { return }
        let catalog = services.catalog, now = Posix.now
        inPool(context, k, { try catalog.profileChange(n, a, now: now) }) { e in
            if case let .ok(p) = e {
                var was: [String] = []
                if a.pin != .remains { was.append(a.pin == .delete ? "PIN removed" : "PIN set") }
                if a.fsk != .remains { was.append("age rating \(p.fsk.map(String.init) ?? "none")") }
                if a.standard == true { was.append("default profile") }
                if !was.isEmpty { self.services.audit.writeFile("profile_changed", from: t.id, target: p.id, was.joined(separator: ", ")) }
            }
            self.profileResponse(context, k, e, id)
        }
    }

    func profileDelete(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = profileNumber(context, k, id) else { return }
        let d = services
        inPool(context, k, { try Self.profileRemove(n, d) }) { e, guests in self.profileDeleted(context, k, id, e, guests, t) }
    }

    /// In the pool: delete the profile and free its devices. Returns the revoked guest tokens. Devices of a deleted child
    /// go to the strictest other child, not to the default profile: they would suddenly see everything.
    static func profileRemove(_ n: Int64, _ d: Services) throws -> (ProfileResult, [Int64]) {
        let e = try d.catalog.profileDelete(n)
        guard case let .ok(p) = e else { return (e, []) }
        if p.child, try d.catalog.kidsPin() != nil, let c = try d.catalog.strictestChild() { try d.access.profileMove(from: n, to: c.number) }
        return (e, try d.access.profileForget(n))
    }

    func profileDeleted(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ e: ProfileResult, _ guests: [Int64], _ t: AccessGrant.Token) {
        guard case let .ok(p) = e else { return profileResponse(context, k, e, id) }
        for g in guests {
            services.audit.writeFile("token_revoked", from: t.id, target: "tok-\(g)", "guest of the deleted profile \(p.id)")
            services.events.closeNow(token: g)
            services.openChannels.closeNow(token: g, except: context.channel)
        }
        services.logger.notice("Profile \(p.id) \"\(p.name)\" deleted (by \(t.id))")
        services.audit.writeFile("profile_deleted", from: t.id, target: p.id, p.name)
        respond(context, k, .noContent, HTTPHeaders(), body: [])
    }

    func pinLocked(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ rest: Int64) {
        var h = HTTPHeaders()
        h.add(name: "retry-after", value: String(rest))
        failure(context, k, .tooManyRequests, "too_many_requests", Message("pin_locked", ["seconds": .whole(Int(rest))]), header: h)
    }

    // MARK: Profile selection

    func meRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let d = services, addresses = entrance == .home && !t.away ? services.awayPlace?.addresses ?? [] : []
        inPool(context, k, { () throws -> (String, AwayOffer?) in
            let active = addresses.isEmpty ? nil : try t.device.flatMap { try d.access.ownAccessActive(device: $0, now: Posix.now) }
            return (try Self.profile(t, d).id, active.map { AwayOffer(addresses: addresses, active: $0) })
        }) { profile, away in
            self.json(context, k, .ok, JSON.encode(Me(tokenId: t.id, name: t.name, permissions: t.permissions, deviceId: t.device.map { "ger-\($0)" },
                                                         validUntil: t.validUntil.map(TimeFormat.iso), profileId: profile, away: away)))
        }
    }

    /// `PATCH /me` with `ProfileSelection` (permission `control`, checked by the routing).
    func meChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let w = readInto(ProfileSelection.self, context, k, content) else { return }
        profileChange(context, k, w.profileId, pin: w.pin, from: t, device: t.device) { self.meRead(context, k, t) }
    }

    /// Switches the active profile of the device (or, without a device, of the token). `target` nil or empty:
    /// back to the default profile. A profile with a PIN needs the PIN, except for the default profile
    /// without a PIN. Leaving a child profile needs the parent PIN or an unlock (Requests+Kids.swift), unless the target
    /// is an adult profile with its own PIN. Then `next` (writes the response).
    func profileChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ target: String?, pin: String?, from t: AccessGrant.Token,
                        device: Int64?, _ next: @escaping () -> Void) {
        var selected: Int64?
        if let z = target, !z.isEmpty {
            guard let n = AccessGrant.number(z, prefix: "pro-") else { return invalid(context, k, "profile_id", Message("profile_unknown", ["profile_id": .text(z)])) }
            selected = n
        }
        let number = selected
        let d = services, catalog = services.catalog, access = services.access, lock = services.pinLock, now = Posix.now
        enum Verdict { case ok(ProfileLine), parents(ParentPin), unknown, locked(Int64), wrong(locked: Bool, ProfileLine) }
        inPool(context, k, { () throws -> Verdict in
            let p: ProfileLine
            if let number {
                guard let x = try catalog.profile(number) else { return .unknown }
                p = x
            } else {
                p = try catalog.effectiveProfile(nil)
            }
            let current = try catalog.effectiveProfile(try device.map { try access.profileNumber(device: $0) } ?? access.profileNumber(t))
            let leaves = try current.child && current.number != p.number && catalog.kidsPin() != nil
            if leaves, p.child || p.pin == nil {
                if d.kidsUnlocks.until(t.number, now: now) == nil {
                    let r = try Self.parentPin(pin, t, d, now: now)
                    guard r == .ok else { return .parents(r) }
                }
            } else if let hash = p.pin {
                let key = PinLock.key(t, p.id)
                if let rest = lock.locked(key, now: now) { return .locked(rest) }
                guard let pin, Catalog.pinMatches(pin, hash) else { return .wrong(locked: lock.failedAttempt(key, now: now), p) }
                lock.success(key)
            }
            if let device { try access.profileChoose(device: device, number) } else { try access.profileChoose(t, number) }
            if p.child, device == t.device { d.kidsUnlocks.lock(t.number) }
            return .ok(p)
        }) { a in
            switch a {
            case .unknown:
                self.invalid(context, k, "profile_id", Message("profile_unknown", ["profile_id": .text(target ?? "")]))
            case let .parents(r): self.parentPinRefused(context, k, r, t)
            case let .locked(rest): self.pinLocked(context, k, rest)
            case let .wrong(locked, p):
                self.services.logger.warning("Profile switch to \(p.id) with wrong PIN (\(t.id))\(locked ? ", profile locked for 15 minutes" : "")")
                self.services.audit.writeFile("profile_pin_wrong", from: t.id, target: p.id, locked ? "wrong PIN, locked" : "wrong PIN")
                self.failure(context, k, .forbidden, "pin_wrong", Message("pin_wrong", ["profile": .text(p.name)]))
            case let .ok(p):
                self.services.logger.info("\(device.map { "ger-\($0)" } ?? t.id) uses profile \(p.id)")
                next()
            }
        }
    }
}
