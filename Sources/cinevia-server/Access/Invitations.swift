import CineviaProtocol
import NIOConcurrencyHelpers

/// Challenges and failed attempts of the invitations. Memory only; the invitations themselves are in `access.sqlite`
/// (`AccessGrant`), with derived keys instead of the secrets.
final class Invitations: Sendable {
    struct Challenge: Sendable, Equatable { var id: String; var nonce: String; var source: String; var validUntil: Int64 }

    /// A code is valid this long, a challenge this long (seconds).
    static let codeValidity: Int64 = 600, challengeValidity: Int64 = 60
    /// After this many wrong proofs without a link all codes are void, no matter from where the attempts came. High enough that a
    /// single stranger (10 attempts per network, `AttemptLimit`) cannot void them, and hopeless for guessing 40 bits.
    static let atMostCodeErrors = 100
    /// Open invitations with a code at the same time.
    static let atMostCodes = 8
    let atMostChallenges: Int
    let atMostPerSource: Int
    /// PBKDF2 rounds; only tests use fewer than the protocol.
    let rounds: Int
    let atMostCodeErrors: Int
    private let snapshot = NIOLockedValueBox((challenges: [Challenge](), codeErrors: 0))

    init(rounds: Int = InvitationProof.rounds, atMostChallenges: Int = 4096, atMostPerSource: Int = 5,
         atMostCodeErrors: Int = Invitations.atMostCodeErrors) {
        self.atMostCodeErrors = atMostCodeErrors
        self.rounds = rounds
        self.atMostChallenges = atMostChallenges
        self.atMostPerSource = atMostPerSource
    }

    static func random(_ n: Int) throws -> String {
        String(Base64.encode(try P256.randomBytes(n)).compactMap { z -> Character? in
            switch z { case "+": "-"; case "/": "_"; case "=": nil; default: z }
        })
    }

    /// Too many from one network or in total: the oldest one goes, nobody can block the slots for good.
    func challenge(source: String, now: Int64) throws -> Challenge {
        let c = Challenge(id: "chl-" + (try Self.random(12)), nonce: try Self.random(24), source: source, validUntil: now + Self.challengeValidity)
        snapshot.withLockedValue { s in
            s.challenges.removeAll { $0.validUntil <= now }
            if s.challenges.count(where: { $0.source == source }) >= atMostPerSource, let i = s.challenges.firstIndex(where: { $0.source == source }) {
                s.challenges.remove(at: i)
            }
            if s.challenges.count >= atMostChallenges { s.challenges.removeFirst() }
            s.challenges.append(c)
        }
        return c
    }

    /// Takes the challenge out: every one is good for a single attempt.
    func take(_ id: String, now: Int64) -> Challenge? {
        snapshot.withLockedValue { s in
            guard let i = s.challenges.firstIndex(where: { $0.id == id }) else { return nil }
            let c = s.challenges.remove(at: i)
            return c.validUntil > now ? c : nil
        }
    }

    /// Counts a wrong proof for a code; true: the codes must be withdrawn now.
    func codeError() -> Bool {
        snapshot.withLockedValue { s in
            s.codeErrors += 1
            return s.codeErrors >= atMostCodeErrors
        }
    }

    /// A new code starts with all attempts again.
    func codeCreated() { snapshot.withLockedValue { $0.codeErrors = 0 } }

    // MARK: Keys and proofs

    static func codeKey(_ code: InvitationCode, keyFingerprint: String, rounds: Int) -> [UInt8] {
        PBKDF2.sha256(password: code.secret, salt: Array(InvitationProof.codeSalt(keyFingerprint, code).utf8), rounds: rounds)
    }

    static func linkKey(secret: String, keyFingerprint: String) -> [UInt8] {
        MediaAccess.hmac(Array(secret.utf8), Array(InvitationProof.linkContext(keyFingerprint).utf8))
    }

    static func proof(_ key: [UInt8], _ message: String) -> String { Base64.encode(MediaAccess.hmac(key, Array(message.utf8))) }
}

extension AccessGrant {
    struct InvitationLine: Sendable, Equatable {
        var number: Int64
        var name: String
        var profile: Int64?
        var created: Int64
        var validUntil: Int64
        var redeemed: Int64?
        var device: Int64?
        /// Derived keys, never the secrets.
        var linkKey: [UInt8]
        var codeKey: [UInt8]?
        var codeUntil: Int64?
        /// Key of the long code; valid as long as the link.
        var longKey: [UInt8]?
        /// `ger-…` that created it with the permission `invite`.
        var inviter: String?
        /// Age rating for the guest's new profile, that of the inviting device; nil: like the default profile.
        var rating: Rating?
        /// The device has it, but waits for approval.
        var waiting = false

        var id: String { "inv-\(number)" }
        func status(now: Int64) -> InvitationStatus { redeemed != nil ? .redeemed : validUntil <= now ? .expired : .open }
    }

    struct Rating: Sendable, Equatable { var fsk: Int?; var showWithoutFsk: Bool }

    /// Open invitations of one inviter with the permission `invite`.
    static let atMostInvited = 5
    /// A device nobody approves loses its access after this time (seconds).
    static let approvalWithin: Int64 = 7 * 86400

    static let invitationTable = """
        CREATE TABLE IF NOT EXISTS invitation (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            profile INTEGER,
            created INTEGER NOT NULL,
            valid_until INTEGER NOT NULL,
            redeemed INTEGER,
            device INTEGER,
            link_key TEXT NOT NULL,
            code_key TEXT,
            code_until INTEGER
        );
        """

    private static let invitationColumns = """
        id, name, profile, created, valid_until, redeemed, device, link_key, code_key, code_until, long_key, inviter, fsk, without_fsk,
        (SELECT count(*) FROM token t WHERE t.device = invitation.device AND t.waiting = 1 AND t.valid_until > CAST(strftime('%s','now') AS INTEGER))
        """

    private static func invitation(_ s: Instruction) -> InvitationLine {
        InvitationLine(number: s.number(0), name: s.text(1), profile: s.numberOrNil(2), created: s.number(3), validUntil: s.number(4),
                       redeemed: s.numberOrNil(5), device: s.numberOrNil(6), linkKey: Base64.decode(s.text(7)) ?? [],
                       codeKey: s.textOrNil(8).flatMap(Base64.decode), codeUntil: s.numberOrNil(9),
                       longKey: s.textOrNil(10).flatMap(Base64.decode), inviter: s.textOrNil(11),
                       rating: s.numberOrNil(13).map { Rating(fsk: s.numberOrNil(12).map(Int.init), showWithoutFsk: $0 != 0) },
                       waiting: s.number(14) > 0)
    }

    func invitationCreate(name: String, profile: Int64?, validUntil: Int64, linkKey: [UInt8], codeKey: [UInt8]?, codeUntil: Int64?,
                          longKey: [UInt8]? = nil, inviter: String? = nil, rating: Rating? = nil, now: Int64) throws -> InvitationLine {
        try db.withLock {
            // Counted under the same lock: several requests at once must not get past the limit
            // The permission again as well: it may have been taken back while the keys were computed
            if let inviter {
                guard try mayInvite(inviter, now: now) else { throw InviterGone() }
                guard try openInvitations(of: inviter, now: now) < Self.atMostInvited else { throw InvitationsFull() }
            }
            let s = try db.instruction("""
                INSERT INTO invitation (name, profile, created, valid_until, link_key, code_key, code_until, long_key, inviter, fsk, without_fsk)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
            s.bindTo(1, name); s.bindTo(2, profile); s.bindTo(3, now); s.bindTo(4, validUntil); s.bindTo(5, Base64.encode(linkKey))
            s.bindTo(6, codeKey.map { Base64.encode($0) }); s.bindTo(7, codeUntil)
            s.bindTo(8, longKey.map { Base64.encode($0) }); s.bindTo(9, inviter)
            s.bindTo(10, rating?.fsk.map(Int64.init)); s.bindTo(11, rating.map { Int64($0.showWithoutFsk ? 1 : 0) })
            try s.done()
            return InvitationLine(number: db.lastLine, name: name, profile: profile, created: now, validUntil: validUntil,
                                  linkKey: linkKey, codeKey: codeKey, codeUntil: codeUntil,
                                  longKey: longKey, inviter: inviter, rating: rating)
        }
    }

    struct InvitationsFull: Error {}
    struct InviterGone: Error {}

    /// Only under the lock.
    private func mayInvite(_ inviter: String, now: Int64) throws -> Bool {
        guard let device = Self.number(inviter, prefix: "ger-") else { return false }
        let s = try db.instruction("SELECT permissions FROM token WHERE device = ? AND away = 0 AND (valid_until IS NULL OR valid_until > ?)")
        s.bindTo(1, device); s.bindTo(2, now)
        defer { s.reset() }
        while try s.line() { if Permission.list(s.text(0))?.contains(.invite) == true { return true } }
        return false
    }

    /// Only under the lock.
    private func openInvitations(of inviter: String, now: Int64) throws -> Int64 {
        let s = try db.instruction("SELECT count(*) FROM invitation WHERE inviter = ? AND redeemed IS NULL AND valid_until > ?")
        s.bindTo(1, inviter); s.bindTo(2, now)
        defer { s.reset() }
        return try s.line() ? s.number(0) : 0
    }

    /// Newest first; finished ones disappear 30 days after their end.
    func invitations(now: Int64) throws -> [InvitationLine] {
        try db.withLock {
            let d = try db.instruction("DELETE FROM invitation WHERE coalesce(redeemed, valid_until) < ?")
            d.bindTo(1, now - 30 * 86400)
            try d.done()
            let s = try db.instruction("SELECT \(Self.invitationColumns) FROM invitation ORDER BY id DESC")
            var r: [InvitationLine] = []
            while try s.line() { r.append(Self.invitation(s)) }
            return r
        }
    }

    /// Withdraw; an access that came from it stays (`DELETE /devices/{id}`).
    /// With `inviter` only one of theirs that nobody has redeemed: the owner should still see who came from whom.
    func invitationRemove(_ number: Int64, inviter: String? = nil) throws -> Bool {
        try db.withLock {
            let s = try db.instruction("DELETE FROM invitation WHERE id = ?1 AND (?2 IS NULL OR (inviter = ?2 AND redeemed IS NULL))")
            s.bindTo(1, number); s.bindTo(2, inviter)
            try s.done()
            return db.changedLines > 0
        }
    }

    /// All codes void (too many wrong attempts); the links stay valid, their secret cannot be guessed.
    /// The long codes stay as well: 60 bits cannot be guessed, and a stranger must not be able to void them.
    func invitationCodesWithdraw() throws {
        try db.withLock { try db.run("UPDATE invitation SET code_key = NULL, code_until = NULL") }
    }

    /// Redeems exactly once: marks the invitation, creates device and token in one transaction. nil if it was too late.
    func invitationRedeem(_ i: InvitationLine, deviceName: String, kind: String, platform: String, capabilities: String?,
                          validUntil: Int64?, approval: Bool = false, now: Int64) throws -> (device: Int64, token: Token, secret: String)? {
        let secret = try Self.newSecret()
        let permissions = Permission.ordered(Token.permissionsAway)
        let validUntil = approval ? min(validUntil ?? .max, now + Self.approvalWithin) : validUntil
        return try db.withLock {
            try db.transaction { () throws -> (device: Int64, token: Token, secret: String)? in
                let u = try db.instruction("UPDATE invitation SET redeemed = ?1, code_key = NULL, code_until = NULL, long_key = NULL WHERE id = ?2 AND redeemed IS NULL AND valid_until > ?1")
                u.bindTo(1, now); u.bindTo(2, i.number)
                try u.done()
                guard db.changedLines > 0 else { return nil }
                let d = try db.instruction("INSERT INTO device (name, kind, platform, client, created, capabilities, profile) VALUES (?, ?, ?, '', ?, ?, ?)")
                d.bindTo(1, deviceName); d.bindTo(2, kind); d.bindTo(3, platform); d.bindTo(4, now); d.bindTo(5, capabilities); d.bindTo(6, i.profile)
                try d.done()
                let device = db.lastLine
                let t = try db.instruction("INSERT INTO token (name, device, permissions, hash, created, valid_until, away, waiting) VALUES (?, ?, ?, ?, ?, ?, 1, ?)")
                t.bindTo(1, i.name); t.bindTo(2, device); t.bindTo(3, permissions.map(\.rawValue).joined(separator: ","))
                t.bindTo(4, Self.hash(secret)); t.bindTo(5, now); t.bindTo(6, validUntil)
                t.bindTo(7, approval ? 1 : 0)
                try t.done()
                let number = db.lastLine
                let l = try db.instruction("UPDATE invitation SET device = ?, profile = ? WHERE id = ?")
                l.bindTo(1, device); l.bindTo(2, i.profile); l.bindTo(3, i.number)
                try l.done()
                return (device, Token(number: number, name: i.name, device: device, permissions: permissions, created: now,
                                      lastUsed: nil, validUntil: validUntil, away: true, waiting: approval), secret)
            }
        }
    }

    /// Lets a waiting device in. false: there is none, or it waited too long.
    func invitationApprove(_ number: Int64, validUntil: Int64?, now: Int64) throws -> Bool {
        try db.withLock {
            let s = try db.instruction("""
                UPDATE token SET waiting = 0, valid_until = ?1
                WHERE waiting = 1 AND valid_until > ?2 AND device = (SELECT device FROM invitation WHERE id = ?3)
                """)
            s.bindTo(1, validUntil); s.bindTo(2, now); s.bindTo(3, number)
            try s.done()
            return db.changedLines > 0
        }
    }

    // MARK: Own devices

    enum Release: Sendable { case unknown, guest, ok(revoked: [Int64]) }

    /// `may_invite` and `away_allowed` of a device paired at home. Taking one away also ends what came from it: open invitations, the
    /// access for outside.
    func deviceRelease(number: Int64, mayInvite: Bool?, awayAllowed: Bool?, now: Int64) throws -> Release {
        try db.withLock { try db.transaction { () throws -> Release in
            let d = try db.instruction("SELECT count(*) FROM device WHERE id = ?")
            d.bindTo(1, number)
            guard try d.line(), d.number(0) > 0 else { return .unknown }
            var home: [(Int64, [Permission])] = []
            let t = try db.instruction("SELECT id, permissions FROM token WHERE device = ? AND away = 0 AND (valid_until IS NULL OR valid_until > ?)")
            t.bindTo(1, number); t.bindTo(2, now)
            while try t.line() { home.append((t.number(0), Permission.list(t.text(1)) ?? [])) }
            guard !home.isEmpty || (mayInvite != true && awayAllowed != true) else { return .guest }
            if let mayInvite {
                for (id, permissions) in home {
                    let u = try db.instruction("UPDATE token SET permissions = ? WHERE id = ?")
                    let new = permissions.filter { $0 != .invite } + (mayInvite ? [.invite] : [])
                    u.bindTo(1, Permission.ordered(new).map(\.rawValue).joined(separator: ",")); u.bindTo(2, id)
                    try u.done()
                }
                if !mayInvite {
                    try db.invitationsEnd(device: number)
                }
            }
            guard let awayAllowed else { return .ok(revoked: []) }
            let a = try db.instruction("UPDATE device SET away_allowed = ? WHERE id = ?")
            a.bindTo(1, awayAllowed ? 1 : 0); a.bindTo(2, number)
            try a.done()
            return .ok(revoked: awayAllowed ? [] : try db.ownAccessEnd(device: number))
        } }
    }

    /// `POST /me/away`: nil if the device is not released for it. The previous access ends.
    func ownAccess(_ t: Token, validUntil: Int64?, now: Int64) throws -> (Token, secret: String, revoked: [Int64])? {
        guard let device = t.device, !t.away else { return nil }
        let secret = try Self.newSecret(), permissions = Permission.ordered(Token.permissionsAway)
        return try db.withLock { try db.transaction { () throws -> (Token, secret: String, revoked: [Int64])? in
            // The token again as well: it may have been revoked since it was checked
            let d = try db.instruction("SELECT name FROM device WHERE id = ?1 AND away_allowed = 1 AND EXISTS (SELECT 1 FROM token WHERE id = ?2)")
            d.bindTo(1, device); d.bindTo(2, t.number)
            guard try d.line() else { return nil }
            let name = d.text(0)
            d.reset()
            let revoked = try db.ownAccessEnd(device: device)
            let s = try db.instruction("INSERT INTO token (name, device, permissions, hash, created, valid_until, away, own) VALUES (?, ?, ?, ?, ?, ?, 1, 1)")
            s.bindTo(1, name); s.bindTo(2, device); s.bindTo(3, permissions.map(\.rawValue).joined(separator: ","))
            s.bindTo(4, Self.hash(secret)); s.bindTo(5, now); s.bindTo(6, validUntil)
            try s.done()
            return (Token(number: db.lastLine, name: name, device: device, permissions: permissions, created: now, lastUsed: nil,
                          validUntil: validUntil, away: true, own: true), secret, revoked)
        } }
    }

    /// For `GET /me`: nil if the device is not released, otherwise whether it has a valid access for outside.
    func ownAccessActive(device: Int64, now: Int64) throws -> Bool? {
        try db.withLock {
            let s = try db.instruction("""
                SELECT (SELECT count(*) FROM token t WHERE t.device = device.id AND t.own = 1 AND (t.valid_until IS NULL OR t.valid_until > ?1))
                FROM device WHERE id = ?2 AND away_allowed = 1
                """)
            s.bindTo(1, now); s.bindTo(2, device)
            return try s.line() ? s.number(0) > 0 : nil
        }
    }
}

extension Database {
    /// Deletes the accesses for outside of a paired device, only inside a transaction. `unlessPaired`: only if nothing from home is left,
    /// then its open invitations go as well.
    func ownAccessEnd(device: Int64, unlessPaired: Bool) throws -> [Int64] {
        if unlessPaired {
            let h = try instruction("SELECT count(*) FROM token WHERE device = ? AND away = 0")
            h.bindTo(1, device)
            defer { h.reset() }
            if try h.line(), h.number(0) > 0 { return [] }
            try invitationsEnd(device: device)
        }
        return try ownAccessEnd(device: device)
    }

    /// Open invitations of a device that may no longer invite.
    func invitationsEnd(device: Int64) throws {
        let i = try instruction("DELETE FROM invitation WHERE inviter = ? AND redeemed IS NULL")
        i.bindTo(1, "ger-\(device)")
        try i.done()
    }

    func ownAccessEnd(device: Int64) throws -> [Int64] {
        let s = try instruction("SELECT id FROM token WHERE device = ? AND own = 1")
        s.bindTo(1, device)
        var gone: [Int64] = []
        while try s.line() { gone.append(s.number(0)) }
        let d = try instruction("DELETE FROM token WHERE device = ? AND own = 1")
        d.bindTo(1, device)
        try d.done()
        return gone
    }
}
