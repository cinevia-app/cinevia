import CineviaProtocol
import NIOCore
import NIOHTTP1
import NIOPosix

/// Under which addresses the server is reachable from outside (configuration `awayAddresses`).
struct AwayPlace: Sendable, Equatable {
    /// `host:port`, IPv6 in brackets.
    var addresses: [String] = []
    /// Web page for the link; everything secret is behind `#` and never reaches it.
    var page = InvitationLink.appPage

    /// `host`, `host:port`, `[v6]`, `[v6]:port`; nil if it is none of these. Without a port `standard` applies.
    static func parse(_ text: String, standard: Int) -> (host: String, port: Int)? {
        let t = text.withoutBorder(" ")
        guard !t.isEmpty, t.utf8.count <= 255, t.utf8.allSatisfy({ $0 > 32 && $0 < 127 && !Array(",/#@?&=%".utf8).contains($0) }) else { return nil }
        var host = Substring(t), port: Substring?
        if t.hasPrefix("[") {
            guard let e = t.firstIndex(of: "]") else { return nil }
            host = t[t.index(after: t.startIndex)..<e]
            let rest = t[t.index(after: e)...]
            guard rest.isEmpty || rest.hasPrefix(":") else { return nil }
            if !rest.isEmpty { port = rest.dropFirst() }
            guard (try? SocketAddress(ipAddress: String(host), port: 0))?.protocol == .inet6 else { return nil }
        } else {
            let p = t.split(separator: ":", omittingEmptySubsequences: false)
            guard p.count <= 2, !p[0].isEmpty else { return nil }
            host = p[0]
            if p.count == 2 { port = p[1] }
        }
        guard let port else { return (String(host), standard) }
        guard let n = Int(port), (1...65535).contains(n) else { return nil }
        return (String(host), n)
    }

    static func text(_ p: (host: String, port: Int)) -> String { (p.host.contains(":") ? "[\(p.host)]" : p.host) + ":\(p.port)" }

    /// First address a code can carry: IPv4 (names are looked up; blocks) and a port from the list.
    func forCode() -> (address: [UInt8], port: Int)? {
        for a in addresses {
            guard let (host, port) = Self.parse(a, standard: 0), InvitationCode.ports.contains(port),
                  let ip = Self.resolve(host, AF_INET).first, case let .v4(v)? = try? SocketAddress(ipAddress: ip, port: port) else { continue }
            return (withUnsafeBytes(of: v.address.sin_addr) { Array($0) }, port)
        }
        return nil
    }
}

/// Invitations: create, list, withdraw (permission `invite` or `manage`, only at home), approve (`manage`); redeem (without a token, also away).
extension RequestHandler {
    private static func info(_ i: AccessGrant.InvitationLine, now: Int64) -> Invitation {
        Invitation(id: i.id, name: i.name, status: i.status(now: now), createdAt: TimeFormat.iso(i.created), validUntil: TimeFormat.iso(i.validUntil),
                   profileId: i.profile.map { "pro-\($0)" }, deviceId: i.device.map { "ger-\($0)" }, invitedBy: i.inviter, waiting: i.waiting ? true : nil)
    }

    /// Whoever may only invite sees and withdraws just the own ones; nil: `manage`, all of them.
    private static func inviter(_ t: AccessGrant.Token) -> String? { t.may(.manage) ? nil : "ger-\(t.device ?? 0)" }

    func invitationsList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let access = services.access, now = Posix.now, inviter = Self.inviter(t)
        inPool(context, k, { try access.invitations(now: now).filter { inviter == nil || $0.inviter == inviter } }) { l in
            self.json(context, k, .ok, JSON.encode(Listing(l.map { Self.info($0, now: now) })))
        }
    }

    func invitationCreate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let place = services.awayPlace, !place.addresses.isEmpty, let fingerprint = services.keyFingerprint else {
            return failure(context, k, .conflict, "invalid_request", Message("away_off"))
        }
        guard let a = readInto(InvitationCreation.self, context, k, content) else { return }
        let name = a.name.withoutBorder(" ")
        guard !name.isEmpty, name.count <= 64 else { return invalid(context, k, "name", Message("length", ["from": .whole(1), "to": .whole(64)])) }
        let inviter = Self.inviter(t)
        // The remote of a TV lies on the table: a day, no choice of a profile, and never more than the inviting device may see itself
        guard inviter == nil || (a.profileId == nil && a.validDays ?? 1 == 1) else {
            return failure(context, k, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text("manage")]))
        }
        let days = a.validDays ?? (inviter == nil ? 7 : 1)
        guard (1...30).contains(days) else { return invalid(context, k, "valid_days", Message("range_between", ["from": .whole(1), "to": .whole(30)])) }
        var profile: Int64?
        if let p = a.profileId {
            guard let n = AccessGrant.number(p, prefix: "pro-") else { return failure(context, k, .notFound, "not_found", Message("profile_unknown", ["profile_id": .text(p)])) }
            profile = n
        }
        let access = services.access, catalog = services.catalog, invitations = services.invitations, serverName = services.name
        enum Verdict { case ok(NewInvitation), unknownProfile, full, notAllowed }
        let d = services
        inPool(context, k, { [profile] () throws -> Verdict in
            if let profile, try catalog.profile(profile) == nil { return .unknownProfile }
            let rating = inviter == nil ? nil : try { let p = try Self.profile(t, d); return AccessGrant.Rating(fsk: p.fsk, showWithoutFsk: p.showWithoutFsk) }()
            let now = Posix.now
            let secret = try Invitations.random(32)
            var code: InvitationCode?, long: InvitationCode?
            let place4 = place.forCode()
            if let z = place4 { long = InvitationCode(address: z.address, secret: try P256.randomBytes(InvitationCode.longSecretLength), port: z.port) }
            if inviter == nil, try access.invitations(now: now).count(where: { $0.codeKey != nil && $0.codeUntil ?? 0 > now }) < Invitations.atMostCodes, let z = place4 {
                code = InvitationCode(address: z.address, secret: try P256.randomBytes(InvitationCode.secretLength), port: z.port)
            }
            let i: AccessGrant.InvitationLine
            do { i = try access.invitationCreate(name: name, profile: profile, validUntil: now + Int64(days) * 86400,
                                                linkKey: Invitations.linkKey(secret: secret, keyFingerprint: fingerprint),
                                                codeKey: code.map { Invitations.codeKey($0, keyFingerprint: fingerprint, rounds: invitations.rounds) },
                                                codeUntil: code.map { _ in now + Invitations.codeValidity },
                                                longKey: long.map { Invitations.codeKey($0, keyFingerprint: fingerprint, rounds: invitations.rounds) },
                                                inviter: inviter, rating: rating, now: now)
            } catch is AccessGrant.InvitationsFull { return .full } catch is AccessGrant.InviterGone { return .notAllowed }
            if code != nil { invitations.codeCreated() }
            let link = InvitationLink(addresses: place.addresses, keyFingerprint: fingerprint, id: i.id, secret: secret, name: serverName, code: long?.text)
            return .ok(NewInvitation(invitation: Self.info(i, now: now), link: link.url(page: place.page), code: code?.text,
                                 codeValidUntil: i.codeUntil.map(TimeFormat.iso), longCode: long?.text))
        }) { r in
            let e: NewInvitation
            switch r {
            case let .ok(new): e = new
            case .unknownProfile: return self.failure(context, k, .notFound, "not_found", Message("profile_unknown", ["profile_id": .text(a.profileId ?? "")]))
            case .notAllowed: return self.failure(context, k, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text("invite")]))
            case .full: return self.failure(context, k, .conflict, "invalid_request", Message("invitations_full", ["count": .whole(AccessGrant.atMostInvited)]))
            }
            self.services.logger.notice("Invitation \(e.invitation.id) \"\(name)\" created by \(t.id), valid until \(e.invitation.validUntil)")
            self.services.audit.writeFile("invitation_created", from: t.id, target: e.invitation.id, "\"\(name)\", valid until \(e.invitation.validUntil)")
            var h = HTTPHeaders()
            h.add(name: "cache-control", value: "no-store")
            self.json(context, k, .created, JSON.encode(e), header: h)
        }
    }

    func invitationRemove(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        let access = services.access, inviter = Self.inviter(t)
        let n = AccessGrant.number(id, prefix: "inv-") ?? -1
        inPool(context, k, { try access.invitationRemove(n, inviter: inviter) }) { gave in
            guard gave else { return self.failure(context, k, .notFound, "not_found", Message("invitation_unknown", ["invitation_id": .text(id)])) }
            self.services.audit.writeFile("invitation_withdrawn", from: t.id, target: id, "withdrawn")
            self.respond(context, k, .noContent, HTTPHeaders(), body: [])
        }
    }

    /// `POST /invitations/{id}/approve`: the waiting device may start.
    func invitationApprove(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        let access = services.access, runtime = services.tokenRuntime
        let n = AccessGrant.number(id, prefix: "inv-") ?? -1
        inPool(context, k, { let now = Posix.now; return try access.invitationApprove(n, validUntil: runtime.map { now + $0 }, now: now) }) { done in
            guard done else { return self.failure(context, k, .notFound, "not_found", Message("invitation_not_waiting", ["invitation_id": .text(id)])) }
            self.services.logger.notice("Invitation \(id): device approved by \(t.id)")
            self.services.audit.writeFile("invitation_approved", from: t.id, target: id, "approved")
            self.respond(context, k, .noContent, HTTPHeaders(), body: [])
        }
    }

    /// `POST /me/away`: a device paired at home and released for it gets its access for outside, without an invitation.
    func ownAccess(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        guard let place = services.awayPlace, !place.addresses.isEmpty else { return failure(context, k, .conflict, "invalid_request", Message("away_off")) }
        let access = services.access, runtime = services.tokenRuntime
        inPool(context, k, { let now = Posix.now; return try access.ownAccess(t, validUntil: runtime.map { now + $0 }, now: now) }) { r in
            guard let (new, secret, revoked) = r, let device = new.device else {
                return self.failure(context, k, .forbidden, "permission_missing", Message("device_not_released"))
            }
            self.accessEnded(revoked, except: context.channel)
            self.services.logger.notice("Device ger-\(device) got an access for outside: \(new.id)")
            self.services.audit.writeFile("away_access", from: t.id, target: "ger-\(device)", new.id)
            var h = HTTPHeaders()
            h.add(name: "cache-control", value: "no-store")
            self.json(context, k, .created, JSON.encode(AwayPass(deviceId: "ger-\(device)", token: secret, addresses: place.addresses)), header: h)
        }
    }

    /// Ends whatever runs with these tokens right now.
    func accessEnded(_ tokens: [Int64], except: any Channel) {
        for g in tokens {
            services.events.closeNow(token: g)
            services.openChannels.closeNow(token: g, except: except)
        }
    }

    /// Network the request came from: IPv6 per /64, so that one line does not have unlimited attempts.
    private func network(_ context: ChannelHandlerContext) -> String { Connections.network(context.remoteAddress) }

    func invitationChallenge(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let source = network(context)
        if locked(context, k, source) { return }
        do {
            let c = try services.invitations.challenge(source: source, now: Posix.now)
            json(context, k, .ok, JSON.encode(InvitationChallenge(id: c.id, nonce: c.nonce)))
        } catch { failure(context, k, .internalServerError, "internal", Message("no_random_source")) }
    }

    /// Wrong, expired, already redeemed and unknown get the same answer.
    func invitationRedeem(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) {
        let source = network(context)
        if locked(context, k, source) { return }
        guard let a = readInto(InvitationRedemption.self, context, k, content) else { return }
        let deviceName = a.deviceName.withoutBorder(" ")
        guard !deviceName.isEmpty, deviceName.count <= 64 else { return invalid(context, k, "device_name", Message("length", ["from": .whole(1), "to": .whole(64)])) }
        guard a.deviceKind.isKnown else {
            return invalid(context, k, "device_kind", Message("one_of", ["values": .list(PairingRequest.deviceKinds.sorted().map { .text($0) })]))
        }
        guard !a.platform.isEmpty, a.platform.count <= 32 else { return invalid(context, k, "platform", Message("length", ["from": .whole(1), "to": .whole(32)])) }
        guard (16...128).contains(a.clientNonce.utf8.count) else { return invalid(context, k, "client_nonce", Message("length", ["from": .whole(16), "to": .whole(128)])) }
        let now = Posix.now
        guard let c = services.invitations.take(a.challengeId, now: now) else { return refuse(context, k, source, nil) }
        let access = services.access, catalog = services.catalog, invitations = services.invitations, runtime = services.tokenRuntime
        let capabilities = a.capabilities.map { String(decoding: JSON.encode($0), as: UTF8.self) }
        let approval = services.away.setting.approval == true
        typealias Done = (invitation: AccessGrant.InvitationLine, key: [UInt8], device: Int64, token: AccessGrant.Token, secret: String)
        inPool(context, k, { () throws -> Done? in
            let message = InvitationProof.clientMessage(challenge: c.id, nonce: c.nonce, clientNonce: a.clientNonce)
            let fits: ([UInt8]) -> Bool = { Pairings.equal(Invitations.proof($0, message), a.proof) }
            let open = try access.invitations(now: now).filter { $0.status(now: now) == .open }
            var hit: (AccessGrant.InvitationLine, [UInt8])?
            if let id = a.invitationId {
                hit = open.first { $0.id == id && fits($0.linkKey) }.map { ($0, $0.linkKey) }
            } else {
                for i in open { if let z = i.codeKey, i.codeUntil ?? 0 > now, fits(z) { hit = (i, z) } else if let z = i.longKey, fits(z) { hit = (i, z) } }
                if hit == nil, invitations.codeError() { try access.invitationCodesWithdraw() }
            }
            guard var (i, key) = hit else { return nil }
            // Nobody chose a profile: a new one, so that the guest neither sees nor changes what others have watched
            let own = i.profile == nil ? try catalog.guestProfile(i.name, rating: i.rating, now: now) : nil
            i.profile = i.profile ?? own
            do {
                if let r = try access.invitationRedeem(i, deviceName: deviceName, kind: a.deviceKind.rawValue, platform: a.platform,
                                                       capabilities: capabilities, validUntil: runtime.map { now + $0 }, approval: approval, now: now) {
                    return (i, key, r.device, r.token, r.secret)
                }
            } catch {
                if let own { _ = try? catalog.profileDelete(own) }
                throw error
            }
            if let own { _ = try catalog.profileDelete(own) }
            return nil
        }) { r in
            guard let r else { return self.refuse(context, k, source, a.invitationId) }
            self.services.logger.notice("Invitation \(r.invitation.id) \"\(r.invitation.name)\" redeemed by \"\(deviceName)\" (\(a.platform)) from \(source): ger-\(r.device), \(r.token.id)")
            self.services.audit.writeFile("invitation_redeemed", from: "address:" + source, target: "ger-\(r.device)",
                                          "\(r.invitation.id) \"\(r.invitation.name)\" by \"\(deviceName)\" (\(a.platform)), \(r.token.id)\(r.token.waiting ? ", waits for approval" : "")")
            let message = InvitationProof.serverMessage(challenge: c.id, nonce: c.nonce, clientNonce: a.clientNonce, token: r.secret)
            var h = HTTPHeaders()
            h.add(name: "cache-control", value: "no-store")
            self.json(context, k, .ok, JSON.encode(InvitationResult(
                deviceId: "ger-\(r.device)", token: r.secret, tokenId: r.token.id, permissions: r.token.permissions,
                serverProof: Invitations.proof(r.key, message), serverId: self.services.access.serverId, serverName: self.services.name,
                addresses: self.services.awayPlace?.addresses ?? [], waiting: r.token.waiting ? true : nil)), header: h)
        }
    }

    private func refuse(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ source: String, _ id: String?) {
        services.audit.writeFile("invitation_refused", from: "address:" + source, target: id.flatMap { AccessGrant.number($0, prefix: "inv-") }.map { "inv-\($0)" }, "wrong, expired or already redeemed")
        if services.attemptLimit.failure(source, now: Posix.now) { return lock(context, k, source, "too many wrong invitations") }
        failure(context, k, .forbidden, "code_wrong", Message("invitation_invalid"))
    }
}
