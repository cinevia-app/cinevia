import CineviaProtocol
import Foundation
import NIOCore
import NIOPosix
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Invitations (HTTP/Requests+Invitations.swift): created at home, redeemed on the away port.
@Suite("Invitations", .serialized, .timeLimit(.minutes(5)))
struct InvitationServerTests {
    static let json = ["-H", "Content-Type: application/json"]

    private static func create(_ home: H.Environment, _ body: String = #"{"name":"Anna"}"#) async throws -> NewInvitation {
        let r = try await H.curl(home, "/api/v2/invitations", json + ["--data", body])
        #expect(r.status == 201, "\(String(decoding: r.body, as: UTF8.self))")
        #expect(r.header["cache-control"] == "no-store")
        return try H.decoder.decode(NewInvitation.self, from: Data(r.body))
    }

    /// What a client does; `seenKey` is the server key it sees in TLS.
    private static func redeem(_ e: H.Environment, id: String?, key: [UInt8], challenge reuse: InvitationChallenge? = nil) async throws -> (H.Response, InvitationChallenge, nonce: String) {
        let c: InvitationChallenge
        if let reuse { c = reuse } else {
            let r = try await H.curl(e, "/api/v2/invitations/challenge", ["-X", "POST"], register: false)
            #expect(r.status == 200)
            c = try H.decoder.decode(InvitationChallenge.self, from: Data(r.body))
        }
        let nonce = "0123456789abcdef0123"
        let proof = Invitations.proof(key, InvitationProof.clientMessage(challenge: c.id, nonce: c.nonce, clientNonce: nonce))
        let a = InvitationRedemption(challengeId: c.id, clientNonce: nonce, proof: proof, invitationId: id, deviceName: "Living room", deviceKind: .tv, platform: "tvos")
        let r = try await H.curl(e, "/api/v2/invitations/redeem", json + ["--data", String(decoding: JSON.encode(a), as: UTF8.self)], register: false)
        return (r, c, nonce)
    }

    private static func codeKey(_ code: String, _ fingerprint: String) throws -> [UInt8] {
        Invitations.codeKey(try #require(InvitationCode(code)), keyFingerprint: fingerprint, rounds: 2)
    }

    /// RFC 7914 section 11 and the well-known 4096 rounds vector.
    @Test func pbkdf2Vectors() {
        #expect(hex(PBKDF2.sha256(password: Array("passwd".utf8), salt: Array("salt".utf8), rounds: 1)) == "55AC046E56E3089FEC1691C22544B605F94185216DDE0465E68B9D57C20DACBC")
        #expect(hex(PBKDF2.sha256(password: Array("password".utf8), salt: Array("salt".utf8), rounds: 4096)) == "C5E478D59288C841AA530DB6845C4C8D962893A001CE4E11A4963873AA98134A")
        #expect(InvitationProof.rounds == 600_000 && Invitations().rounds == InvitationProof.rounds)
    }

    @Test func linkSetsUpOneDevice() async throws {
        try await AwayEntranceTests.withAway { home, away in
            let n = try await Self.create(home)
            let l = try #require(InvitationLink(url: n.link))
            #expect(l.keyFingerprint == home.pin && l.addresses == ["203.0.113.7:48443"] && l.id == n.invitation.id)
            let key = Invitations.linkKey(secret: l.secret, keyFingerprint: home.pin)
            let (r, c, nonce) = try await Self.redeem(away, id: l.id, key: key)
            #expect(r.status == 200)
            let e = try H.decoder.decode(InvitationResult.self, from: Data(r.body))
            #expect(e.permissions == [.read, .play] && e.addresses == l.addresses)
            #expect(e.serverProof == Invitations.proof(key, InvitationProof.serverMessage(challenge: c.id, nonce: c.nonce, clientNonce: nonce, token: e.token)))
            let titles = try await H.curl(away, "/api/v2/titles", ["-H", "Authorization: Bearer \(e.token)"], register: false)
            #expect(titles.status == 200)
            // exactly one device; neither the same challenge nor a new one works again
            let same = try await Self.redeem(away, id: l.id, key: key, challenge: c).0, again = try await Self.redeem(away, id: l.id, key: key).0
            #expect(same.status == 403 && again.status == 403)
            // the list names device and state, but no secrets
            let list = String(decoding: try await H.curl(home, "/api/v2/invitations").body, as: UTF8.self)
            #expect(list.contains("redeemed") && list.contains(e.deviceId) && !list.contains(l.secret) && !list.contains("link"))
            // neither does the database
            let raw = try Data(contentsOf: URL(fileURLWithPath: home.base + "/access.sqlite")) + ((try? Data(contentsOf: URL(fileURLWithPath: home.base + "/access.sqlite-wal"))) ?? Data())
            #expect(raw.range(of: Data(l.secret.utf8)) == nil && raw.range(of: Data(e.token.utf8)) == nil)
        }
    }

    @Test func codeSetsUpOneDevice() async throws {
        try await AwayEntranceTests.withAway { home, away in
            let n = try await Self.create(home)
            let code = try #require(n.code)
            #expect(InvitationCode(code)?.host == "203.0.113.7" && InvitationCode(code)?.port == 48443)
            let ok = try await Self.redeem(away, id: nil, key: try Self.codeKey(code, home.pin)).0
            #expect(ok.status == 200)
            // code and link belong to the same invitation: both are used up
            let l = try #require(InvitationLink(url: n.link))
            let link = try await Self.redeem(away, id: l.id, key: Invitations.linkKey(secret: l.secret, keyFingerprint: home.pin)).0
            #expect(link.status == 403)
        }
    }

    /// The long code travels in the link, sets up the same single device and is not affected by guessing at the short one.
    @Test func longCodeLastsAsLongAsTheLink() async throws {
        try await AwayEntranceTests.withAway(adjust: { $0.invitations = Invitations(rounds: 2, atMostCodeErrors: 3) }) { home, away in
            let n = try await Self.create(home)
            let text = try #require(n.longCode), code = try #require(InvitationCode(text))
            #expect(code.isLong && text.count == 24 && InvitationLink(url: n.link)?.code == text)
            #expect(code.host == "203.0.113.7" && code.port == 48443 && text != n.code)
            for i in 0..<3 {
                let r = try await Self.redeem(away, id: nil, key: [UInt8(i)]).0
                #expect(r.status == 403)
            }
            let short = try await Self.redeem(away, id: nil, key: try Self.codeKey(try #require(n.code), home.pin)).0
            let long = try await Self.redeem(away, id: nil, key: try Self.codeKey(text, home.pin)).0
            #expect(short.status == 403 && long.status == 200)
            let l = try #require(InvitationLink(url: n.link))
            let link = try await Self.redeem(away, id: l.id, key: Invitations.linkKey(secret: l.secret, keyFingerprint: home.pin)).0
            #expect(link.status == 403)
        }
    }

    // MARK: Inviting from a device, approval, own devices

    private static func bearer(_ secret: String) -> [String] { ["-H", "Authorization: Bearer \(secret)"] }
    private static func patch(_ e: H.Environment, _ path: String, _ body: String, as secret: String? = nil) async throws -> H.Response {
        try await H.curl(e, "/api/v2" + path, json + (secret.map(bearer) ?? []) + ["-X", "PATCH", "--data", body], register: secret == nil)
    }
    private static func paired(_ e: H.Environment, _ name: String = "Living room") throws -> (id: String, secret: String) {
        let a = e.services.access, g = try a.deviceCreate(name: name, kind: "tv", platform: "tvos", client: "", now: Posix.now)
        return (g.id, try a.create(name: name, permissions: AccessGrant.permissionsAfterPairing, device: g.number, now: Posix.now).secret)
    }
    private static func text(_ r: H.Response) -> String { String(decoding: r.body, as: UTF8.self) }

    /// The narrow permission: off at first, only the owner grants it, one day, five at most, only the own ones, same age rating.
    @Test func deviceMayInvite() async throws {
        try await AwayEntranceTests.withAway { home, away in
            let tv = try Self.paired(home)
            func invite(_ body: String = #"{"name":"Ben"}"#) async throws -> H.Response {
                try await H.curl(home, "/api/v2/invitations", Self.json + Self.bearer(tv.secret) + ["--data", body], register: false)
            }
            let before = try await invite(), itself = try await Self.patch(home, "/devices/\(tv.id)", #"{"may_invite":true}"#, as: tv.secret)
            #expect(before.status == 403 && itself.status == 403)
            let granted = try await Self.patch(home, "/devices/\(tv.id)", #"{"may_invite":true}"#)
            #expect(granted.status == 200 && Self.text(granted).contains(#""may_invite":true"#))
            // still nothing else of the management
            for p in ["/tokens", "/settings", "/away", "/audit", "/pairing"] {
                let r = try await H.curl(home, "/api/v2" + p, Self.bearer(tv.secret), register: false)
                #expect(r.status == 403, "\(p)")
            }
            // the inviting device is limited to 12: so is whoever it invites
            guard case let .ok(child) = try home.services.catalog.profileCreate(ProfileCreation(name: "Child", fsk: 12, showWithoutFsk: false), now: Posix.now) else { return #expect(Bool(false)) }
            try home.services.access.profileChoose(device: try #require(AccessGrant.number(tv.id, prefix: "ger-")), child.number)
            for bad in [#"{"name":"Ben","profile_id":"pro-1"}"#, #"{"name":"Ben","valid_days":7}"#] {
                let r = try await invite(bad)
                #expect(r.status == 403)
            }
            let r = try await invite()
            #expect(r.status == 201)
            let n = try H.decoder.decode(NewInvitation.self, from: Data(r.body))
            #expect(n.code == nil && n.longCode != nil && n.invitation.invitedBy == tv.id)
            let days = try #require(try home.services.access.invitations(now: Posix.now).first).validUntil - Posix.now
            #expect(days <= 86400 && days > 86000)
            let foreign = try await Self.create(home)
            let list = Self.text(try await H.curl(home, "/api/v2/invitations", Self.bearer(tv.secret), register: false))
            #expect(list.contains(n.invitation.id) && !list.contains(foreign.invitation.id))
            let notMine = try await H.curl(home, "/api/v2/invitations/\(foreign.invitation.id)", Self.bearer(tv.secret) + ["-X", "DELETE"], register: false)
            #expect(notMine.status == 404)
            for _ in 0..<4 { let r = try await invite(); #expect(r.status == 201) }
            let full = try await invite()
            #expect(full.status == 409 && Self.text(full).contains("invitations_full"))

            let l = try #require(InvitationLink(url: n.link))
            let e = try H.decoder.decode(InvitationResult.self, from: Data(try await Self.redeem(away, id: l.id, key: Invitations.linkKey(secret: l.secret, keyFingerprint: home.pin)).0.body))
            let guest = try #require(try home.services.access.check(e.token, now: Posix.now))
            let p = try home.services.catalog.effectiveProfile(try home.services.access.profileNumber(guest))
            #expect(p.fsk == 12 && !p.showWithoutFsk && p.number != child.number)
            // a guest never gets either permission, at home or away
            for body in [#"{"may_invite":true}"#, #"{"away_allowed":true}"#] {
                let r = try await Self.patch(home, "/devices/\(e.deviceId)", body)
                #expect(r.status == 409)
            }
            // taken back: the open ones are void, the guest stays until the owner ends that access
            let back = try await Self.patch(home, "/devices/\(tv.id)", #"{"may_invite":false}"#)
            #expect(back.status == 200 && !Self.text(back).contains("may_invite"))
            let rest = try home.services.access.invitations(now: Posix.now)
            #expect(Set(rest.map(\.id)) == [n.invitation.id, foreign.invitation.id])
            let after = try await invite()
            #expect(after.status == 403)

            // Locked out at home: the open invitations are void too, and none can slip in while its keys are computed
            _ = try await Self.patch(home, "/devices/\(tv.id)", #"{"may_invite":true}"#)
            let last = try H.decoder.decode(NewInvitation.self, from: Data(try await invite().body))
            let access = home.services.access, t = try #require(try access.check(tv.secret, now: Posix.now))
            try access.revoke(number: t.number)
            #expect(try !access.invitations(now: Posix.now).contains { $0.id == last.invitation.id })
            #expect(throws: AccessGrant.InviterGone.self) {
                try access.invitationCreate(name: "x", profile: nil, validUntil: Posix.now + 60, linkKey: [1], codeKey: nil, codeUntil: nil, inviter: tv.id, now: Posix.now)
            }
            // a token without a device cannot use the permission
            let loose = try access.create(name: "loose", permissions: [.read, .invite], now: Posix.now).secret
            let r2 = try await H.curl(home, "/api/v2/invitations", Self.bearer(loose), register: false)
            #expect(r2.status == 403)
        }
    }

    @Test func approval() async throws {
        try await AwayEntranceTests.withAway(adjust: { $0.away.approvalForTests = true }) { home, away in
            func guest(_ byCode: Bool) async throws -> (InvitationResult, String) {
                let n = try await Self.create(home), l = try #require(InvitationLink(url: n.link))
                let r = byCode ? try await Self.redeem(away, id: nil, key: try Self.codeKey(try #require(n.longCode), home.pin)).0
                    : try await Self.redeem(away, id: l.id, key: Invitations.linkKey(secret: l.secret, keyFingerprint: home.pin)).0
                #expect(r.status == 200)
                return (try H.decoder.decode(InvitationResult.self, from: Data(r.body)), n.invitation.id)
            }
            func status(_ e: InvitationResult, _ path: String, _ more: [String] = [], at: H.Environment? = nil) async throws -> H.Response {
                try await H.curl(at ?? away, "/api/v2" + path, Self.bearer(e.token) + more, register: false)
            }
            let (e, id) = try await guest(false)
            #expect(e.waiting == true)
            for (p, m) in [("/titles", "GET"), ("/me", "GET"), ("/server", "GET"), ("/me/renew", "POST")] {
                let r = try await status(e, p, ["-X", m])
                #expect(r.status == 403 && Self.text(r).contains("approval_pending"), "\(p)")
            }
            let atHome = try await status(e, "/titles", at: home)
            #expect(atHome.status == 403)
            let mcp = try await H.curl(home, "/mcp", Self.json + Self.bearer(e.token) + ["--data", #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#], register: false)
            #expect(mcp.status == 403 && Self.text(mcp).contains("approval_pending"))
            // a move to another machine must not let it in
            let guestDevice = try #require(AccessGrant.number(e.deviceId, prefix: "ger-"))
            #expect(try !home.services.access.export().tokens.contains { $0.device == guestDevice })
            let list = Self.text(try await H.curl(home, "/api/v2/invitations"))
            #expect(list.contains(#""waiting":true"#))
            let t = try #require(try home.services.access.check(e.token, now: Posix.now))
            #expect(try #require(t.validUntil) <= Posix.now + 7 * 86400)
            let ok = try await H.curl(home, "/api/v2/invitations/\(id)/approve", ["-X", "POST"]), again = try await H.curl(home, "/api/v2/invitations/\(id)/approve", ["-X", "POST"])
            #expect(ok.status == 204 && again.status == 404)
            let titles = try await status(e, "/titles")
            #expect(titles.status == 200)
            #expect(try home.services.access.export().tokens.first { $0.device == guestDevice }?.away == true)
            // refused: the device is gone for good
            let (f, _) = try await guest(true)
            _ = try await H.curl(home, "/api/v2/devices/\(f.deviceId)", ["-X", "DELETE"])
            let gone = try await status(f, "/titles")
            #expect(gone.status == 401)
        }
    }

    /// The owner's own device: released once, then it fetches its access for outside by itself.
    @Test func ownDevice() async throws {
        try await AwayEntranceTests.withAway { home, away in
            let access = home.services.access, tv = try Self.paired(home)
            func fetch(_ secret: String) async throws -> H.Response { try await H.curl(home, "/api/v2/me/away", Self.bearer(secret) + ["-X", "POST"], register: false) }
            func me(_ secret: String, _ e: H.Environment) async throws -> Me {
                try H.decoder.decode(Me.self, from: Data(try await H.curl(e, "/api/v2/me", Self.bearer(secret), register: false).body))
            }
            func titles(_ secret: String, _ e: H.Environment) async throws -> Int { try await H.curl(e, "/api/v2/titles", Self.bearer(secret), register: false).status }
            let before = try await fetch(tv.secret), offer = try await me(tv.secret, home).away
            #expect(before.status == 403 && offer == nil)
            let released = try await Self.patch(home, "/devices/\(tv.id)", #"{"away_allowed":true}"#)
            #expect(released.status == 200 && Self.text(released).contains(#""away_allowed":true"#))
            #expect(try await me(tv.secret, home).away == AwayOffer(addresses: ["203.0.113.7:48443"], active: false))
            let first = try H.decoder.decode(AwayPass.self, from: Data(try await fetch(tv.secret).body))
            let r = try await fetch(tv.secret), second = try H.decoder.decode(AwayPass.self, from: Data(r.body))
            #expect(r.status == 201 && r.header["cache-control"] == "no-store" && second.deviceId == tv.id)
            #expect(try await titles(first.token, away) == 401)
            #expect(try await titles(second.token, away) == 200)
            // the token from home still does not count away, and the new one cannot fetch another
            #expect(try await titles(tv.secret, away) == 401)
            let chain = try await fetch(second.token)
            #expect(chain.status == 403)
            let there = try await me(second.token, away), here = try await me(tv.secret, home)
            #expect(there.permissions == [.read, .play] && there.away == nil && there.profileId == here.profileId && here.away?.active == true)
            // renewing outside keeps it an access of this device
            let renewed = try #require((try JSONSerialization.jsonObject(with: Data(try await H.curl(away, "/api/v2/me/renew", Self.bearer(second.token) + ["-X", "POST"], register: false).body)) as? [String: Any])?["token"] as? String)
            #expect(try #require(try access.check(renewed, now: Posix.now)).own)
            // release taken back: ends at once, the pairing at home stays
            _ = try await Self.patch(home, "/devices/\(tv.id)", #"{"away_allowed":false}"#)
            #expect(try await titles(renewed, away) == 401)
            #expect(try await titles(second.token, away) == 401)
            #expect(try await titles(tv.secret, home) == 200)
            // locked out at home: locked out away as well
            _ = try await Self.patch(home, "/devices/\(tv.id)", #"{"away_allowed":true}"#)
            let third = try H.decoder.decode(AwayPass.self, from: Data(try await fetch(tv.secret).body))
            let token = try #require(try access.check(tv.secret, now: Posix.now))
            let revoke = try await H.curl(home, "/api/v2/tokens/\(token.id)", ["-X", "DELETE"])
            #expect(revoke.status == 204)
            #expect(try await titles(third.token, away) == 401)
        }
    }

    /// Someone in the middle shows the device a different key; the proof made for it is worthless at the server.
    @Test func proofForAnotherServerKey() async throws {
        try await AwayEntranceTests.withAway { home, away in
            let n = try await Self.create(home)
            let foreign = Base64.encode([UInt8](repeating: 7, count: 32))
            let l = try #require(InvitationLink(url: n.link))
            let code = try await Self.redeem(away, id: nil, key: try Self.codeKey(try #require(n.code), foreign)).0
            let link = try await Self.redeem(away, id: l.id, key: Invitations.linkKey(secret: l.secret, keyFingerprint: foreign)).0
            #expect(code.status == 403 && link.status == 403)
        }
    }

    /// Too many wrong codes in total, then no code works any more, from no address; the link still does.
    @Test func guessingVoidsTheCodes() async throws {
        try await AwayEntranceTests.withAway(adjust: { $0.invitations = Invitations(rounds: 2, atMostCodeErrors: 5) }) { home, away in
            let n = try await Self.create(home)
            for i in 0..<5 {
                let r = try await Self.redeem(away, id: nil, key: [UInt8(i)]).0
                #expect(r.status == 403)
            }
            let right = try await Self.redeem(away, id: nil, key: try Self.codeKey(try #require(n.code), home.pin)).0
            #expect(right.status == 403)
            let l = try #require(InvitationLink(url: n.link))
            let link = try await Self.redeem(away, id: l.id, key: Invitations.linkKey(secret: l.secret, keyFingerprint: home.pin)).0
            #expect(link.status == 200)
        }
    }

    @Test func manyWrongAttemptsLockTheNetwork() async throws {
        try await AwayEntranceTests.withAway { _, away in
            var last = 0
            for _ in 0..<11 { last = try await Self.redeem11(away) }
            #expect(last == 429)
        }
    }

    private static func redeem11(_ e: H.Environment) async throws -> Int {
        let a = InvitationRedemption(challengeId: "chl-x", clientNonce: "0123456789abcdef", proof: "x", deviceName: "x", deviceKind: .tv, platform: "x")
        return try await H.curl(e, "/api/v2/invitations/redeem", json + ["--data", String(decoding: JSON.encode(a), as: UTF8.self)], register: false).status
    }

    @Test func expiredWithdrawnAndConcurrent() throws {
        let v = NSTemporaryDirectory() + "invitation-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        let z = try AccessGrant(path: v + "/access.sqlite")
        func new() throws -> AccessGrant.InvitationLine { try z.invitationCreate(name: "x", profile: nil, validUntil: 200, linkKey: [1], codeKey: nil, codeUntil: nil, now: 100) }
        func redeem(_ i: AccessGrant.InvitationLine, now: Int64) throws -> Bool {
            try z.invitationRedeem(i, deviceName: "d", kind: "tv", platform: "p", capabilities: nil, validUntil: nil, now: now) != nil
        }
        let a = try new(), b = try new(), c = try new()
        #expect(try !redeem(a, now: 200))
        #expect(try z.invitationRemove(b.number))
        #expect(try !redeem(b, now: 150))
        // a guest whose profile is deleted loses the access instead of the age rating; a removed device takes its invitation along
        let guest = try z.invitationCreate(name: "guest", profile: 8, validUntil: 200, linkKey: [1], codeKey: nil, codeUntil: nil, now: 100)
        let access = try #require(try z.invitationRedeem(guest, deviceName: "d", kind: "tv", platform: "p", capabilities: nil, validUntil: nil, now: 150))
        #expect(try z.profileForget(8) == [access.token.number])
        #expect(try z.tokens().isEmpty)
        #expect(try z.deviceRemove(number: access.device) != nil)
        #expect(try !z.invitations(now: 150).contains { $0.id == guest.id })
        // two requests that both found it open: only the first one gets a token
        #expect(try redeem(c, now: 150))
        #expect(try !redeem(c, now: 150))
        #expect(try z.tokens().count == 1)
        // profile deleted: its open invitation must not fall back to the default profile
        let child = try z.invitationCreate(name: "child", profile: 7, validUntil: 200, linkKey: [1], codeKey: nil, codeUntil: nil, now: 100)
        try z.profileForget(7)
        #expect(try !redeem(child, now: 150))
        #expect(try z.devices().count == 1)
        #expect(try z.invitations(now: 200 + 31 * 86400).isEmpty)
    }

    @Test func challengesCannotBeBlocked() throws {
        let i = Invitations(rounds: 1, atMostChallenges: 4, atMostPerSource: 2)
        let a = try i.challenge(source: "a", now: 0)
        _ = try i.challenge(source: "a", now: 0); _ = try i.challenge(source: "a", now: 0)
        #expect(i.take(a.id, now: 1) == nil)
        let b = try i.challenge(source: "b", now: 0)
        #expect(i.take(b.id, now: 1) == b && i.take(b.id, now: 1) == nil)
        let c = try i.challenge(source: "c", now: 0)
        #expect(i.take(c.id, now: 60) == nil)
    }

    /// Nobody chose a profile: the guest gets one of their own and sees nothing of what others have watched.
    @Test func guestHasAnOwnProfile() async throws {
        try await AwayEntranceTests.withAway { home, away in
            let before = try home.services.catalog.profiles().count
            let n = try await Self.create(home)
            #expect(try home.services.catalog.profiles().count == before)
            let l = try #require(InvitationLink(url: n.link))
            let key = Invitations.linkKey(secret: l.secret, keyFingerprint: home.pin)
            let r = try await Self.redeem(away, id: l.id, key: key).0
            let e = try H.decoder.decode(InvitationResult.self, from: Data(r.body))
            _ = try await Self.redeem(away, id: l.id, key: key)   // refused: must not leave a profile behind
            let all = try home.services.catalog.profiles()
            #expect(all.count == before + 1)
            let t = try #require(try home.services.access.check(e.token, now: Posix.now))
            let chosen = try #require(try home.services.access.profileNumber(t))
            let p = try #require(all.first { $0.number == chosen })
            #expect(!p.standard && p.name == "Anna")
        }
    }

    /// The old token still carries the movie when the new one is revoked, and the other way round; also from the command line.
    @Test func revokingAfterRenewalEndsTheMovie() async throws {
        for (viaServer, revokeOld) in [(true, false), (true, true), (false, false)] {
            try await AwayEntranceTests.withAway { home, away in
                let access = home.services.access
                let old = try #require(try access.check(away.token, now: Posix.now))
                let file = try #require(away.ids["gross.m2ts"])
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                p.arguments = ["-sk", "--http1.1", "--limit-rate", "2M", "--max-time", "60", "-o", "/dev/null", "-H", "Authorization: Bearer \(away.token)", away.url("/api/v2/files/\(file)/stream")]
                try p.run()
                defer { if p.isRunning { p.terminate() } }
                for _ in 0..<100 where home.services.openChannels.count == 0 { try await Task.sleep(for: .milliseconds(50)) }
                let new = try #require(try access.renew(old, validUntil: nil, now: Posix.now)).0
                try home.services.openChannels.closeRevoked { try access.existing($0) }
                try await Task.sleep(for: .milliseconds(300))
                #expect(p.isRunning)
                if viaServer {
                    let r = try await H.curl(home, "/api/v2/tokens/tok-\(revokeOld ? old.number : new.number)", ["-X", "DELETE"])
                    #expect(r.status == 204)
                } else {
                    try access.revoke(number: new.number)
                    try home.services.openChannels.closeRevoked { try access.existing($0) }
                }
                #expect(try access.existing([old.number, new.number]).isEmpty)
                for _ in 0..<100 where p.isRunning { try await Task.sleep(for: .milliseconds(50)) }
                #expect(!p.isRunning)
            }
        }
    }

    /// Unpairing ends the running movie, not only the next request. The slow client had megabytes in the buffers: with a normal
    /// close they still arrived for 23 seconds.
    @Test func revocationEndsTheMovie() async throws {
        try await AwayEntranceTests.withAway { home, away in
            let n = try await Self.create(home)
            let l = try #require(InvitationLink(url: n.link))
            let r = try await Self.redeem(away, id: l.id, key: Invitations.linkKey(secret: l.secret, keyFingerprint: home.pin)).0
            let e = try H.decoder.decode(InvitationResult.self, from: Data(r.body))
            let file = try #require(away.ids["gross.m2ts"])
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-sk", "--http1.1", "--limit-rate", "200k", "--max-time", "60", "-o", "/dev/null", "-H", "Authorization: Bearer \(e.token)", away.url("/api/v2/files/\(file)/stream")]
            try p.run()
            for _ in 0..<100 where home.services.openChannels.count == 0 { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(500))
            #expect(p.isRunning)
            let gone = try await H.curl(home, "/api/v2/devices/\(e.deviceId)", ["-X", "DELETE"])
            #expect(gone.status == 204)
            // curl with --limit-rate notices the end up to 5 s later
            for _ in 0..<200 where p.isRunning { try await Task.sleep(for: .milliseconds(50)) }
            #expect(!p.isRunning)
            if p.isRunning { p.terminate() }
        }
    }

    @Test func notSetUp() async throws {
        try await H.withServer { u in
            let r = try await H.curl(u, "/api/v2/invitations", Self.json + ["--data", #"{"name":"Anna"}"#])
            #expect(r.status == 409 && String(decoding: r.body, as: UTF8.self).contains("away_off"))
        }
    }

    @Test func addresses() {
        func t(_ s: String) -> String? { AwayPlace.parse(s, standard: 48443).map(AwayPlace.text) }
        #expect(t("home.example.net") == "home.example.net:48443" && t("1.2.3.4:443") == "1.2.3.4:443")
        #expect(t("[2001:db8::1]") == "[2001:db8::1]:48443" && t("[2001:db8::1]:443") == "[2001:db8::1]:443")
        for bad in ["", "a b", "https://x", "x/y", "x:0", "x:70000", "2001:db8::1", "[x]", "a,b", ":443"] { #expect(t(bad) == nil, "\(bad)") }
        // a port the code cannot name, and IPv6 only: link without code
        #expect(AwayPlace(addresses: ["203.0.113.7:1234", "[2001:db8::1]:48443"]).forCode() == nil)
    }

    // MARK: Upload limit

    @Test func slots() {
        let l = UploadLimit(mbits: 8)   // 1 MB per second
        #expect(l.reserve(500_000, now: 100) == 0)
        let second = l.reserve(500_000, now: 100), third = l.reserve(500_000, now: 100)
        #expect(abs(second - 0.25) < 0.001 && abs(third - 0.75) < 0.001)
        #expect(l.reserve(1, now: 200) == 0)
    }

    /// 3 MB at 16 Mbit/s take about 1.5 s and arrive unchanged; two together share the limit.
    @Test func throttled() async throws {
        try await AwayEntranceTests.withAway { home, away in
            let material = try Certificate.load(directory: home.base + "/tls", certificate: nil, key: nil, hostname: "test")
            var s = away.services
            s.uploadLimit = UploadLimit(mbits: 16)
            let channel = try await Server.start(address: "127.0.0.1", port: 0, services: s, tls: try Server.tlsContext(material),
                                                 group: MultiThreadedEventLoopGroup.singleton, entrance: .away)
            let slow = H.Environment(base: away.base, channel: channel, pin: away.pin, ids: away.ids, services: s, token: away.token, transcript: away.transcript)
            let file = try #require(away.ids["gross.m2ts"])
            let range = ["-r", "\(H.patternStart)-\(H.patternStart + 1_499_999)"]
            let start = RequestLimit.clock()
            async let a = H.curl(slow, "/api/v2/files/\(file)/stream", range)
            async let b = H.curl(slow, "/api/v2/files/\(file)/stream", range)
            let (x, y) = try await (a, b)
            let duration = RequestLimit.clock() - start
            #expect(duration > 1.1 && duration < 6, "\(duration) s")
            let plain = try await H.curl(home, "/api/v2/files/\(file)/stream", range)
            #expect(x.body == plain.body && y.body == plain.body && x.body.count == 1_500_000)
            try await channel.close()
        }
    }
}
