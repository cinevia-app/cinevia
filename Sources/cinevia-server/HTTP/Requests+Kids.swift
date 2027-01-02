import CineviaProtocol
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1

/// Unlocks after the parent PIN (`POST /kids/unlock`), per token and only in memory: a restart locks again.
final class KidsUnlocks: Sendable {
    static let seconds: Int64 = 900
    private let snapshot = NIOLockedValueBox<[Int64: Int64]>([:])

    init() {}

    /// End of the unlock, nil if locked.
    func until(_ token: Int64, now: Int64) -> Int64? {
        snapshot.withLockedValue { s in s[token].flatMap { $0 > now ? $0 : nil } }
    }

    func unlock(_ token: Int64, now: Int64) {
        snapshot.withLockedValue { s in
            s = s.filter { $0.value > now }
            s[token] = now + Self.seconds
        }
    }

    func lock(_ token: Int64) { snapshot.withLockedValue { _ = $0.removeValue(forKey: token) } }
    func lockAll() { snapshot.withLockedValue { $0 = [:] } }
}

extension AccessGrant.Token {
    /// What is left to a device in a child profile; `control` stays for the profile switch.
    static let permissionsChild: [Permission] = [.read, .play, .control]

    /// The token as it applies now: with the kids area on and a child profile chosen, without any administration.
    func inKidsArea(_ d: Services) throws -> AccessGrant.Token {
        guard !permissions.allSatisfy(Self.permissionsChild.contains), !isConverter, try d.catalog.kidsPin() != nil,
              try d.catalog.effectiveProfile(try d.access.profileNumber(self)).child else { return self }
        var t = self
        t.permissions = permissions.filter(Self.permissionsChild.contains)
        return t
    }
}

/// `/kids…`: parent PIN, children and what they may see. Everything except reading the state, the first PIN and
/// the unlock itself needs an unlock.
extension RequestHandler {
    private enum Gate<T: Sendable>: Sendable { case off, locked, open(T) }

    /// Runs `work` in the pool if the kids area is on and this token is unlocked; otherwise writes the response.
    private func unlocked<T: Sendable>(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token,
                                       _ work: @escaping @Sendable () throws -> T, _ next: @escaping (T) -> Void) {
        let d = services, now = Posix.now
        inPool(context, k, { () throws -> Gate<T> in
            guard try d.catalog.kidsPin() != nil else { return .off }
            guard d.kidsUnlocks.until(t.number, now: now) != nil else { return .locked }
            return .open(try work())
        }) { g in
            switch g {
            case .off: self.failure(context, k, .conflict, "kids_area_off", Message("kids_area_off"))
            case .locked: self.failure(context, k, .forbidden, "parent_pin_needed", Message("parent_pin_needed"))
            case let .open(x): next(x)
            }
        }
    }

    private static func kidsState(_ d: Services, _ t: AccessGrant.Token, now: Int64) throws -> KidsArea {
        let on = try d.catalog.kidsPin() != nil
        return KidsArea(enabled: on, unlockedUntil: on ? d.kidsUnlocks.until(t.number, now: now).map(TimeFormat.iso) : nil)
    }

    func kidsRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let d = services, now = Posix.now
        inPool(context, k, { try Self.kidsState(d, t, now: now) }) { self.json(context, k, .ok, JSON.encode($0)) }
    }

    func kidsChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let a = readInto(KidsAreaChange.self, context, k, content) else { return }
        guard a.pin != nil || a.enabled == false else { return invalid(context, k, "pin", Message("profile_pin")) }
        if let p = a.pin, a.enabled == false || !Catalog.checkPin(p) { return invalid(context, k, "pin", Message("profile_pin")) }
        let d = services, now = Posix.now
        inPool(context, k, { () throws -> KidsArea? in
            // The first PIN is free; later the PIN itself (unlock) or whoever manages the server (forgotten PIN)
            guard try d.catalog.kidsPin() == nil || d.kidsUnlocks.until(t.number, now: now) != nil || t.may(.manage) else { return nil }
            try d.catalog.kidsPinSet(a.pin, now: now)
            d.kidsUnlocks.lockAll()
            if a.pin != nil { d.kidsUnlocks.unlock(t.number, now: now) } else {
                // Nobody could leave a child profile any more, and nothing would show why the device is limited
                for c in try d.catalog.children() { try d.access.profileMove(from: c.number, to: nil) }
            }
            return try Self.kidsState(d, t, now: now)
        }) { s in
            guard let s else { return self.failure(context, k, .forbidden, "parent_pin_needed", Message("parent_pin_needed")) }
            self.services.audit.writeFile("kids_area", from: t.id, a.pin == nil ? "switched off" : "parent PIN set")
            self.json(context, k, .ok, JSON.encode(s))
        }
    }

    func kidsUnlock(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let a = readInto(KidsUnlock.self, context, k, content) else { return }
        let d = services, now = Posix.now
        inPool(context, k, { () throws -> (ParentPin, KidsArea) in
            let r = try Self.parentPin(a.pin, t, d, now: now)
            if case .ok = r { d.kidsUnlocks.unlock(t.number, now: now) }
            return (r, try Self.kidsState(d, t, now: now))
        }) { r, s in
            guard r == .ok else { return self.parentPinRefused(context, k, r, t) }
            self.json(context, k, .ok, JSON.encode(s))
        }
    }

    func kidsLock(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        services.kidsUnlocks.lock(t.number)
        respond(context, k, .noContent, HTTPHeaders(), body: [])
    }

    enum ParentPin: Sendable, Equatable { case ok, off, missing, wrong(locked: Bool), locked(Int64) }

    /// In the pool. Attempts count per device, so a child cannot lock the parents out on their own phone.
    static func parentPin(_ pin: String?, _ t: AccessGrant.Token, _ d: Services, now: Int64) throws -> ParentPin {
        guard let hash = try d.catalog.kidsPin() else { return .off }
        guard let pin else { return .missing }
        let key = PinLock.key(t, "parents")
        if let rest = d.pinLock.locked(key, now: now) { return .locked(rest) }
        guard Catalog.pinMatches(pin, hash) else { return .wrong(locked: d.pinLock.failedAttempt(key, now: now)) }
        d.pinLock.success(key)
        return .ok
    }

    func parentPinRefused(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ r: ParentPin, _ t: AccessGrant.Token) {
        switch r {
        case .ok, .off: failure(context, k, .conflict, "kids_area_off", Message("kids_area_off"))
        case .missing: failure(context, k, .forbidden, "parent_pin_needed", Message("parent_pin_needed"))
        case let .locked(rest): pinLocked(context, k, rest)
        case let .wrong(locked):
            services.logger.warning("Wrong parent PIN (\(t.id))\(locked ? ", locked for 15 minutes" : "")")
            services.audit.writeFile("parent_pin_wrong", from: t.id, locked ? "wrong PIN, locked" : "wrong PIN")
            failure(context, k, .forbidden, "pin_wrong", Message("parent_pin_wrong"))
        }
    }

    // MARK: Children

    func childCreate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let a = readInto(ChildCreation.self, context, k, content) else { return }
        let catalog = services.catalog, now = Posix.now
        unlocked(context, k, t, { try catalog.childCreate(a, now: now) }) { e in
            if case let .ok(p) = e { self.services.audit.writeFile("profile_created", from: t.id, target: p.id, "child, age rating \(p.fsk ?? 0)") }
            self.profileResponse(context, k, e, "", new: true)
        }
    }

    func childChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let n = profileNumber(context, k, id), let a = readInto(ChildChange.self, context, k, content) else { return }
        let catalog = services.catalog, now = Posix.now
        unlocked(context, k, t, { try catalog.childChange(n, a, now: now) }) { e in
            if case let .ok(p) = e, a.age != nil || a.fsk != nil || a.onlyReleased != nil || a.times != nil {
                self.services.audit.writeFile("profile_changed", from: t.id, target: p.id,
                                              "age rating \(p.fsk.map(String.init) ?? "none")\(p.onlyReleased ? ", only released titles" : "")")
            }
            self.profileResponse(context, k, e, id)
        }
    }

    func childDelete(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = profileNumber(context, k, id) else { return }
        let d = services
        unlocked(context, k, t, { () throws -> (ProfileResult, [Int64]) in
            guard try d.catalog.profile(n)?.child == true else { return (.missing, []) }
            return try Self.profileRemove(n, d)
        }) { e, guests in self.profileDeleted(context, k, id, e, guests, t) }
    }

    // MARK: Time rules

    /// `403 kids_time_over` with the reason as a sentence, also for apps that do not know the rules.
    func kidsTimeOver(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ p: ProfileLine, _ r: Catalog.KidsRefusal) {
        let n = KidsClock.now(Posix.now, zone: p.times?.timeZone), rule = p.times.map { KidsClock.rule($0, n) }
        failure(context, k, .forbidden, "kids_time_over", r.reason == .hours && rule != nil
            ? Message("kids_over_hours", ["from": .text(rule!.from), "to": .text(rule!.to)]) : Message(r.tooMuch ? "kids_over_film" : "kids_over_amount"))
    }

    /// The day of whoever uses this device; the child may know what is left.
    func kidsToday(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let d = services, now = Posix.now
        inPool(context, k, { try d.catalog.kidsToday(try Self.profile(t, d), now: now) }) { self.json(context, k, .ok, JSON.encode($0)) }
    }

    func childTodayRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = profileNumber(context, k, id) else { return }
        let catalog = services.catalog, now = Posix.now
        unlocked(context, k, t, { () throws -> ChildToday? in
            guard let p = try catalog.profile(n), p.child else { return nil }
            return try catalog.kidsToday(p, now: now)
        }) { s in
            guard let s else { return self.profileResponse(context, k, .missing, id) }
            self.json(context, k, .ok, JSON.encode(s))
        }
    }

    func childTodayChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let n = profileNumber(context, k, id), let a = readInto(ChildTodayChange.self, context, k, content) else { return }
        let catalog = services.catalog, now = Posix.now
        unlocked(context, k, t, { () throws -> (found: Bool, today: ChildToday?) in
            guard let p = try catalog.profile(n), p.child else { return (false, nil) }
            return (true, try catalog.kidsTodayChange(p, a, now: now))
        }) { r in
            guard r.found else { return self.profileResponse(context, k, .missing, id) }
            guard let s = r.today else { return self.failure(context, k, .conflict, "kids_times_off", Message("kids_times_off")) }
            self.json(context, k, .ok, JSON.encode(s))
        }
    }

    // MARK: Decisions

    private func releaseItem(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, series: Bool) -> Catalog.ReleaseItem? {
        if series { return .series(id) }
        guard let n = AccessGrant.number(id, prefix: "tit-") else {
            failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)]))
            return nil
        }
        return .title(n)
    }

    private func releaseResponse(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, series: Bool, _ r: Catalog.ReleaseResult) {
        switch r {
        case let .ok(l): json(context, k, .ok, JSON.encode(Listing(l)))
        case .itemMissing:
            failure(context, k, .notFound, "not_found", series ? Message("series_unknown", ["series_id": .text(id)]) : Message("title_unknown", ["title_id": .text(id)]))
        case let .profileMissing(p): invalid(context, k, "profile_ids", Message("profile_unknown", ["profile_id": .text(p)]))
        }
    }

    func releaseRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, series: Bool, _ t: AccessGrant.Token) {
        guard let item = releaseItem(context, k, id, series: series) else { return }
        let catalog = services.catalog
        unlocked(context, k, t, { try catalog.releases(item) }) { self.releaseResponse(context, k, id, series: series, $0) }
    }

    func releaseChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, series: Bool, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let item = releaseItem(context, k, id, series: series), let a = readInto(ReleaseChange.self, context, k, content) else { return }
        if let r = a.rule, !r.isKnown { return invalid(context, k, "rule", Message("release_rule")) }
        let catalog = services.catalog, now = Posix.now
        unlocked(context, k, t, { try catalog.releaseSet(item, released: a.rule.map { $0 == .released }, profiles: a.profileIds, now: now) }) {
            self.releaseResponse(context, k, id, series: series, $0)
        }
    }

    func childReleases(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = profileNumber(context, k, id) else { return }
        let catalog = services.catalog
        unlocked(context, k, t, { try catalog.releaseEntries(n) }) { l in
            guard let l else { return self.profileResponse(context, k, .missing, id) }
            self.json(context, k, .ok, JSON.encode(Listing(l)))
        }
    }

    func kidsUnrated(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let catalog = services.catalog
        unlocked(context, k, t, { try catalog.unrated() }) { self.json(context, k, .ok, JSON.encode(Listing($0))) }
    }
}
