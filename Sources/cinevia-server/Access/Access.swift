import CineviaProtocol
import NIOConcurrencyHelpers
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Permissions of a token: `Permission` from CineviaProtocol; the server accepts only the known ones.
extension Permission {
    static var allCases: [Permission] { known }

    /// Comma-separated as in the database and on the command line, in the order of the specification.
    static func list(_ text: String) -> [Permission]? {
        var r: [Permission] = []
        for t in text.split(separator: ",") {
            let x = Permission(rawValue: t.withoutBorder(" "))
            guard x.isKnown else { return nil }
            if !r.contains(x) { r.append(x) }
        }
        return ordered(r)
    }

    static func ordered(_ r: [Permission]) -> [Permission] { known.filter(r.contains) }
}

/// Devices and tokens in SQLite (`access.sqlite` in the data directory), plus the server ID.
/// Tokens are stored only as SHA-256; the secret is visible exactly once, at creation.
final class AccessGrant: @unchecked Sendable {
    struct Token: Sendable, Equatable {
        var number: Int64
        var name: String
        var device: Int64?
        var permissions: [Permission]
        var created: Int64
        var lastUsed: Int64?
        var validUntil: Int64?
        /// Also valid on the away port (AwayEntrance.swift); only if it was released for it explicitly.
        var away = false
        /// Redeemed an invitation, but the owner has not approved it yet: good for nothing until then.
        var waiting = false
        /// Access for outside of a device that is paired at home (`POST /me/away`).
        var own = false

        var id: String { "tok-\(number)" }
        func may(_ r: Permission) -> Bool { permissions.contains(r) }
        /// A converter (`read,play,convert`, docs/converter.md): it fetches movies to work on them, nobody is watching.
        /// A token that may also control or manage belongs to a person.
        var isConverter: Bool { may(.convert) && !may(.control) && !may(.manage) }
    }

    struct Device: Sendable, Equatable {
        var number: Int64
        var name: String
        var kind: String
        var platform: String
        /// `Capabilities` as JSON, from pairing or `PATCH /devices/{id}`.
        var capabilities: String? = nil
        var lastConnected: Int64? = nil
        /// Still has a valid token (not revoked, not expired). Otherwise `unpaired`:
        /// the device stays until `DELETE /devices/{id}` removes it (docs/offen.md 34).
        var paired: Bool = true
        /// Chosen profile (nil: default profile).
        var profile: Int64? = nil
        /// Its token from home has the permission `invite`.
        var mayInvite = false
        /// May fetch an access for outside (`POST /me/away`).
        var awayAllowed = false
        /// Has an access from an invitation, none from home.
        var guest = false
        var id: String { "ger-\(number)" }
    }

    /// Prefix of the secrets (as in the protocol specification), followed by 32 random bytes base64url.
    static let prefix = "mh1_"
    /// Permissions of a freshly paired device. `maintain`, `convert` and `manage` can only be granted
    /// by whoever has `manage` (`POST /tokens`) or access to the machine (command `token create`).
    /// Exception first pairing: if there is no token at all yet, the pairing is the setup (as with
    /// a new router) and additionally gets `manage` (docs/offen.md 16).
    static let permissionsAfterPairing: [Permission] = [.read, .play, .control]
    /// Permissions of the first access from `POST /setup`: everything except `convert` (that belongs to the converter).
    static let permissionsSetup: [Permission] = [.read, .play, .control, .maintain, .manage, .measure]
    /// `last_used` is written at most this often (seconds), not on every block fetch.
    static let usedPrecision: Int64 = 60
    /// `last_used` is updated in the database at most this often; in between, the in-memory value applies.
    static let usedSave: Int64 = 3600
    /// Last use per token since startup (more precise than the database).
    private let used = NIOLockedValueBox<[Int64: Int64]>([:])

    let db: Database
    let serverId: String
    /// Short-lived media URLs (`?access=`), key from meta `media_key`.
    let media: MediaAccess

    init(path: String) throws {
        // Readable only by the server user; SQLite creates -wal and -shm with the same permissions.
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if fd >= 0 { fchmod(fd, 0o600); close(fd) }
        let db = try Database(path: path)
        try db.withLock {
            try db.run("""
                CREATE TABLE IF NOT EXISTS device (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    platform TEXT NOT NULL,
                    client TEXT NOT NULL DEFAULT '',
                    created INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS token (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    device INTEGER REFERENCES device(id),
                    permissions TEXT NOT NULL,
                    hash TEXT NOT NULL UNIQUE,
                    created INTEGER NOT NULL,
                    last_used INTEGER,
                    valid_until INTEGER
                );
                INSERT OR IGNORE INTO meta VALUES ('schema', '1');
                """)
            try db.run(Self.invitationTable)
            for (column, type) in [("capabilities", "TEXT"), ("last_connected", "INTEGER"), ("profile", "INTEGER")] {
                let s = try db.instruction("SELECT count(*) FROM pragma_table_info('device') WHERE name = ?")
                s.bindTo(1, column)
                if try s.line(), s.number(0) == 0 { try db.run("ALTER TABLE device ADD COLUMN \(column) \(type)") }
            }
            // Rotation: the old token knows its successor and must not renew a second time
            let withoutSuccessor = try { () throws -> Bool in
                let n = try db.instruction("SELECT count(*) FROM pragma_table_info('token') WHERE name = 'successor'")
                return try n.line() && n.number(0) == 0
            }()
            if withoutSuccessor { try db.run("ALTER TABLE token ADD COLUMN successor INTEGER") }
            // Profile choice of a token without a device (server session 14); with a device, device.profile applies
            let withoutProfile = try { () throws -> Bool in
                let n = try db.instruction("SELECT count(*) FROM pragma_table_info('token') WHERE name = 'profile'")
                return try n.line() && n.number(0) == 0
            }()
            if withoutProfile { try db.run("ALTER TABLE token ADD COLUMN profile INTEGER") }
            let withoutAway = try { () throws -> Bool in
                let n = try db.instruction("SELECT count(*) FROM pragma_table_info('token') WHERE name = 'away'")
                return try n.line() && n.number(0) == 0
            }()
            if withoutAway { try db.run("ALTER TABLE token ADD COLUMN away INTEGER NOT NULL DEFAULT 0") }
            for (table, column, type) in [("token", "waiting", "INTEGER NOT NULL DEFAULT 0"), ("token", "own", "INTEGER NOT NULL DEFAULT 0"),
                                          ("device", "away_allowed", "INTEGER NOT NULL DEFAULT 0"), ("invitation", "long_key", "TEXT"),
                                          ("invitation", "inviter", "TEXT"), ("invitation", "fsk", "INTEGER"), ("invitation", "without_fsk", "INTEGER")] {
                let s = try db.instruction("SELECT count(*) FROM pragma_table_info(?) WHERE name = ?")
                s.bindTo(1, table); s.bindTo(2, column)
                if try s.line(), s.number(0) == 0 { try db.run("ALTER TABLE \(table) ADD COLUMN \(column) \(type)") }
            }
            // Do not reassign IDs after deletion (protocol/reconciliation.md line 18)
            try db.transaction { for t in ["device", "token"] { try db.withAutoincrement(t) } }
        }
        self.db = db
        serverId = try db.metaOnce("server_id") { "srv-" + hex(try P256.randomBytes(6)).lowercased() }
        let ms = try db.metaOnce("media_key") { hex(try P256.randomBytes(32)).lowercased() }
        media = MediaAccess(key: Array(ms.utf8))
    }

    static func hash(_ secret: String) -> String { hex(SHA256.hash(Array(secret.utf8))).lowercased() }

    static func newSecret() throws -> String {
        let b = Base64.encode(try P256.randomBytes(32))
        return prefix + String(b.compactMap { z -> Character? in
            switch z { case "+": "-"; case "/": "_"; case "=": nil; default: z }
        })
    }

    // MARK: Devices

    func deviceCreate(name: String, kind: String, platform: String, client: String, capabilities: String? = nil,
                       now: Int64) throws -> Device {
        try db.withLock {
            let s = try db.instruction("INSERT INTO device (name, kind, platform, client, created, capabilities) VALUES (?, ?, ?, ?, ?, ?)")
            s.bindTo(1, name); s.bindTo(2, kind); s.bindTo(3, platform); s.bindTo(4, client); s.bindTo(5, now); s.bindTo(6, capabilities)
            try s.done()
            return Device(number: db.lastLine, name: name, kind: kind, platform: platform, capabilities: capabilities)
        }
    }

    /// The last column counts the valid tokens; `?1` is the time (seconds, `Posix.now`).
    private static let devicesColumns = """
        id, name, kind, platform, capabilities, last_connected, profile,
        (SELECT count(*) FROM token t WHERE t.device = device.id AND (t.valid_until IS NULL OR t.valid_until > ?1)),
        (SELECT count(*) FROM token t WHERE t.device = device.id AND t.away = 0 AND (t.valid_until IS NULL OR t.valid_until > ?1)
            AND (',' || t.permissions || ',') LIKE '%,invite,%'),
        away_allowed,
        (SELECT count(*) FROM token t WHERE t.device = device.id AND t.away = 1 AND t.own = 0 AND (t.valid_until IS NULL OR t.valid_until > ?1))
        """

    private static func device(_ s: Instruction) -> Device {
        Device(number: s.number(0), name: s.text(1), kind: s.text(2), platform: s.text(3), capabilities: s.textOrNil(4),
               lastConnected: s.numberOrNil(5), paired: s.number(7) > 0, profile: s.numberOrNil(6),
               mayInvite: s.number(8) > 0, awayAllowed: s.number(9) != 0, guest: s.number(10) > 0)
    }

    func devices() throws -> [Device] {
        try db.withLock {
            let s = try db.instruction("SELECT \(Self.devicesColumns) FROM device ORDER BY id")
            s.bindTo(1, Posix.now)
            var r: [Device] = []
            while try s.line() { r.append(Self.device(s)) }
            return r
        }
    }

    func device(number: Int64) throws -> Device? {
        try db.withLock {
            let s = try db.instruction("SELECT \(Self.devicesColumns) FROM device WHERE id = ?2")
            s.bindTo(1, Posix.now); s.bindTo(2, number)
            return try s.line() ? Self.device(s) : nil
        }
    }

    /// `PATCH /devices/{id}`: nil fields stay unchanged. nil if the device does not exist.
    func deviceChange(number: Int64, name: String?, capabilities: String?) throws -> Device? {
        try db.withLock {
            let s = try db.instruction("UPDATE device SET name = coalesce(?, name), capabilities = coalesce(?, capabilities) WHERE id = ?")
            s.bindTo(1, name); s.bindTo(2, capabilities); s.bindTo(3, number)
            try s.done()
            guard db.changedLines > 0 else { return nil }
            let l = try db.instruction("SELECT \(Self.devicesColumns) FROM device WHERE id = ?2")
            l.bindTo(1, Posix.now); l.bindTo(2, number)
            return try l.line() ? Self.device(l) : nil
        }
    }

    func deviceConnected(number: Int64, now: Int64) throws {
        try db.withLock {
            let s = try db.instruction("UPDATE device SET last_connected = ? WHERE id = ?")
            s.bindTo(1, now); s.bindTo(2, number)
            try s.done()
        }
    }

    /// Unpair: removes the device and all its tokens. Returns the revoked tokens, nil without a device.
    func deviceRemove(number: Int64) throws -> [Int64]? {
        try db.withLock {
            try db.transaction {
                let t = try db.instruction("SELECT id FROM token WHERE device = ?")
                t.bindTo(1, number)
                var tokens: [Int64] = []
                while try t.line() { tokens.append(t.number(0)) }
                let d = try db.instruction("DELETE FROM device WHERE id = ?")
                d.bindTo(1, number)
                try d.done()
                guard db.changedLines > 0 else { return nil }
                let w = try db.instruction("DELETE FROM token WHERE device = ?")
                w.bindTo(1, number)
                try w.done()
                let i = try db.instruction("DELETE FROM invitation WHERE device = ?1 OR (inviter = ?2 AND redeemed IS NULL)")
                i.bindTo(1, number); i.bindTo(2, "ger-\(number)")
                try i.done()
                return tokens
            }
        }
    }

    // MARK: Tokens

    /// Creates a token and returns it with the secret (in plain text only here).
    func create(name: String, permissions: [Permission], device: Int64? = nil, validUntil: Int64? = nil,
                 away: Bool = false, now: Int64) throws -> (Token, secret: String) {
        let secret = try Self.newSecret()
        let permissions = Permission.ordered(permissions)
        return try db.withLock {
            let s = try db.instruction("INSERT INTO token (name, device, permissions, hash, created, valid_until, away) VALUES (?, ?, ?, ?, ?, ?, ?)")
            s.bindTo(1, name); s.bindTo(2, device); s.bindTo(3, permissions.map(\.rawValue).joined(separator: ","))
            s.bindTo(4, Self.hash(secret)); s.bindTo(5, now); s.bindTo(6, validUntil); s.bindTo(7, away ? 1 : 0)
            try s.done()
            return (Token(number: db.lastLine, name: name, device: device, permissions: permissions, created: now,
                          lastUsed: nil, validUntil: validUntil, away: away), secret)
        }
    }

    /// Condition for "set up": a valid token with `manage` (server session 31). A token only
    /// for the converter (from the installation script) does not count.
    private static let withManage = "SELECT count(*) FROM token WHERE (',' || permissions || ',') LIKE '%,manage,%' AND (valid_until IS NULL OR valid_until > ?)"

    /// `GET /server` and `/health`: `setup` is `done` as soon as a token with `manage` exists.
    func setUp(now: Int64) throws -> Bool {
        try db.withLock {
            let z = try db.instruction(Self.withManage)
            z.bindTo(1, now)
            return try z.line() && z.number(0) > 0
        }
    }

    /// `POST /setup`: the first token with `manage`, only while there is none (otherwise nil). Check
    /// and create under one lock, so that two concurrent requests do not both get one.
    func setUp(name: String, now: Int64) throws -> (Token, secret: String)? {
        let secret = try Self.newSecret()
        let permissions = Permission.ordered(Self.permissionsSetup)
        return try db.withLock {
            try db.transaction { () throws -> (Token, secret: String)? in
                let z = try db.instruction(Self.withManage)
                z.bindTo(1, now)
                guard try z.line(), z.number(0) == 0 else { return nil }
                let s = try db.instruction("INSERT INTO token (name, device, permissions, hash, created, valid_until) VALUES (?, NULL, ?, ?, ?, NULL)")
                s.bindTo(1, name); s.bindTo(2, permissions.map(\.rawValue).joined(separator: ","))
                s.bindTo(3, Self.hash(secret)); s.bindTo(4, now)
                try s.done()
                return (Token(number: db.lastLine, name: name, device: nil, permissions: permissions, created: now,
                              lastUsed: nil, validUntil: nil), secret)
            }
        }
    }

    /// Token for a freshly paired device. Checks and creates under one lock, so that of two
    /// concurrent first pairings only one gets `manage`. Since server session 31, first pairing
    /// means: there is no token with `manage` yet (previously: none at all; otherwise the converter's
    /// token from the installation script took management away from the first device).
    func createAfterPairing(name: String, device: Int64, validUntil: Int64? = nil, now: Int64) throws -> (Token, secret: String, firstPairing: Bool) {
        let secret = try Self.newSecret()
        return try db.withLock {
            try db.transaction {
                let z = try db.instruction(Self.withManage)
                z.bindTo(1, now)
                let first = try z.line() && z.number(0) == 0
                let permissions = Permission.ordered(Self.permissionsAfterPairing + (first ? [.manage] : []))
                let s = try db.instruction("INSERT INTO token (name, device, permissions, hash, created, valid_until) VALUES (?, ?, ?, ?, ?, ?)")
                s.bindTo(1, name); s.bindTo(2, device); s.bindTo(3, permissions.map(\.rawValue).joined(separator: ","))
                s.bindTo(4, Self.hash(secret)); s.bindTo(5, now); s.bindTo(6, validUntil)
                try s.done()
                return (Token(number: db.lastLine, name: name, device: device, permissions: permissions, created: now,
                              lastUsed: nil, validUntil: validUntil), secret, first)
            }
        }
    }

    /// Rotation (`POST /me/renew`): new token with the name, permissions and device of the old one; the old one
    /// stays valid for `tail` more seconds (running requests, switching over in the client), at most until it expires.
    /// A token that was already renewed does not renew again: nil (otherwise an intercepted old token
    /// could create any number of new ones with full lifetime during its tail).
    func renew(_ old: Token, validUntil: Int64?, tail: Int64 = 600, now: Int64) throws -> (Token, secret: String)? {
        let secret = try Self.newSecret()
        return try db.withLock {
            try db.transaction {
                let open = try { () throws -> Bool in
                    let v = try db.instruction("SELECT successor FROM token WHERE id = ?")
                    v.bindTo(1, old.number)
                    return try v.line() && v.numberOrNil(0) == nil
                }()
                guard open else { return nil }
                // the profile choice of a token without a device carries over, likewise the release for the away port;
                // the permissions come from the database: on the away port `old` only carries the reduced ones
                let s = try db.instruction("INSERT INTO token (name, device, permissions, hash, created, valid_until, profile, away, own) SELECT ?, ?, permissions, ?, ?, ?, profile, away, own FROM token WHERE id = ?")
                s.bindTo(1, old.name); s.bindTo(2, old.device); s.bindTo(3, Self.hash(secret))
                s.bindTo(4, now); s.bindTo(5, validUntil); s.bindTo(6, old.number)
                try s.done()
                let new = Token(number: db.lastLine, name: old.name, device: old.device, permissions: old.permissions, created: now,
                                lastUsed: nil, validUntil: validUntil, away: old.away, own: old.own)
                let end = min(old.validUntil ?? Int64.max, now + tail)
                let u = try db.instruction("UPDATE token SET valid_until = ?, successor = ? WHERE id = ?")
                u.bindTo(1, end); u.bindTo(2, new.number); u.bindTo(3, old.number)
                try u.done()
                return (new, secret)
            }
        }
    }

    /// Checks a presented secret. Unknown, revoked or expired: nil.
    func check(_ secret: String, now: Int64) throws -> Token? {
        guard secret.hasPrefix(Self.prefix), secret.utf8.count < 200 else { return nil }
        return try db.withLock {
            let s = try db.instruction("SELECT \(Self.columns) FROM token WHERE hash = ?")
            s.bindTo(1, Self.hash(secret))
            guard try s.line() else { return nil }
            var t = Self.token(s)
            if let to = t.validUntil, to <= now { return nil }
            // In memory accurate to the minute, on disk at most once per hour and token (to spare the
            // SD card, server session 42: a converter polls around the clock, that was one write per minute)
            let watchlisted = used.withLockedValue { $0[t.number] }
            if let watchlisted, watchlisted > (t.lastUsed ?? 0) { t.lastUsed = watchlisted }
            if (t.lastUsed ?? 0) <= now - Self.usedPrecision {
                let onDisk = Self.token(s).lastUsed
                // Finish the query before writing: if it still sits on its row, SQLite silently skips the
                // automatic checkpoint after the UPDATE, and because this is almost the only write in
                // access.sqlite, the WAL grew without bound (run 63 on the Pi: 10.7 MB next to a 36 KB database).
                s.reset()
                if onDisk.map({ $0 <= now - Self.usedSave }) ?? true {
                    let a = try db.instruction("UPDATE token SET last_used = ? WHERE id = ?")
                    a.bindTo(1, now); a.bindTo(2, t.number)
                    try a.done()
                }
                used.withLockedValue { $0[t.number] = now }
                t.lastUsed = now
            }
            return t
        }
    }

    func tokens() throws -> [Token] {
        try db.withLock {
            let s = try db.instruction("SELECT \(Self.columns) FROM token ORDER BY id")
            var r: [Token] = []
            let watchlisted = used.withLockedValue { $0 }
            while try s.line() {
                var t = Self.token(s)
                if let g = watchlisted[t.number], g > (t.lastUsed ?? 0) { t.lastUsed = g }
                r.append(t)
            }
            return r
        }
    }

    func token(number: Int64) throws -> Token? {
        try db.withLock {
            let s = try db.instruction("SELECT \(Self.columns) FROM token WHERE id = ?")
            s.bindTo(1, number)
            guard try s.line() else { return nil }
            var t = Self.token(s)
            if let g = used.withLockedValue({ $0[number] }), g > (t.lastUsed ?? 0) { t.lastUsed = g }
            return t
        }
    }

    /// true if the token existed.
    @discardableResult
    func revoke(number: Int64) throws -> Bool { try !revokeChain(number: number).isEmpty }

    /// Revokes the token with all predecessors and successors of its rotation: whoever revokes one of them wants to lock the
    /// device out, not leave it ten more minutes with the old token or for good with the new one. Returns all that are gone;
    /// each of them can have a running connection. Empty if the token did not exist.
    func revokeChain(number: Int64) throws -> [Int64] {
        try db.withLock { try db.transaction {
            let d = try db.instruction("SELECT device FROM token WHERE id = ? AND away = 0")
            d.bindTo(1, number)
            let device = try d.line() ? d.numberOrNil(0) : nil
            d.reset()
            var successor: [Int64: Int64] = [:], existing: Set<Int64> = []
            let s = try db.instruction("SELECT id, successor FROM token")
            while try s.line() { existing.insert(s.number(0)); successor[s.number(0)] = s.numberOrNil(1) }
            guard existing.contains(number) else { return [] }
            var chain: Set<Int64> = [number], before = 0
            while chain.count > before {
                before = chain.count
                for (old, new) in successor where chain.contains(old) || chain.contains(new) { chain.formUnion([old, new]) }
            }
            let gone = chain.intersection(existing).sorted()
            for n in gone {
                let r = try db.instruction("DELETE FROM token WHERE id = ?")
                r.bindTo(1, n)
                try r.done()
            }
            // Locked out at home means locked out: the second access for outside must not survive the first one
            return try gone + (device.map { try db.ownAccessEnd(device: $0, unlessPaired: true) } ?? [])
        } }
    }

    /// Those of `numbers` that still exist, also expired ones.
    func existing(_ numbers: Set<Int64>) throws -> Set<Int64> {
        try db.withLock {
            let s = try db.instruction("SELECT id FROM token")
            var r: Set<Int64> = []
            while try s.line() { if numbers.contains(s.number(0)) { r.insert(s.number(0)) } }
            return r
        }
    }

    // MARK: Profile choice

    /// Chosen profile (number) for a token: the device's, otherwise the token's; nil without a choice.
    /// Whether the profile still exists is checked by the catalog (`effectiveProfile`).
    func profileNumber(_ t: Token) throws -> Int64? {
        try db.withLock {
            let s = try db.instruction(t.device == nil ? "SELECT profile FROM token WHERE id = ?" : "SELECT profile FROM device WHERE id = ?")
            s.bindTo(1, t.device ?? t.number)
            return try s.line() ? s.numberOrNil(0) : nil
        }
    }

    /// Chosen profile of a device (nil without a choice).
    func profileNumber(device: Int64) throws -> Int64? {
        try db.withLock {
            let s = try db.instruction("SELECT profile FROM device WHERE id = ?")
            s.bindTo(1, device)
            return try s.line() ? s.numberOrNil(0) : nil
        }
    }

    /// Choose a profile for a device (nil: back to the default profile).
    func profileChoose(device: Int64, _ profile: Int64?) throws {
        try db.withLock {
            let s = try db.instruction("UPDATE device SET profile = ? WHERE id = ?")
            s.bindTo(1, profile); s.bindTo(2, device)
            try s.done()
        }
    }

    /// Choose a profile for the token; a device token chooses for its device.
    func profileChoose(_ t: Token, _ profile: Int64?) throws {
        if let g = t.device { return try profileChoose(device: g, profile) }
        try db.withLock {
            let s = try db.instruction("UPDATE token SET profile = ? WHERE id = ?")
            s.bindTo(1, profile); s.bindTo(2, t.number)
            try s.done()
        }
    }

    /// Devices and tokens at home move from one profile to another (nil: the default profile). Not those of guests
    /// (`away`): they keep the age rating they were invited with.
    func profileMove(from: Int64, to: Int64?) throws {
        try db.withLock { try db.transaction {
            for sql in ["UPDATE device SET profile = ?1 WHERE profile = ?2 AND id NOT IN (SELECT device FROM token WHERE away = 1 AND own = 0 AND device IS NOT NULL)",
                        "UPDATE token SET profile = ?1 WHERE profile = ?2 AND away = 0"] {
                let s = try db.instruction(sql)
                s.bindTo(1, to); s.bindTo(2, from)
                try s.done()
            }
        } }
    }

    /// Deleted profile: devices and tokens fall back to the default profile. Not those of guests (invitation, `away`): they
    /// would lose the age rating they were invited with, so their access ends. Returns the revoked tokens.
    @discardableResult
    func profileForget(_ profile: Int64) throws -> [Int64] {
        try db.withLock { try db.transaction {
            let g = try db.instruction("""
                SELECT t.id FROM token t LEFT JOIN device d ON d.id = t.device
                WHERE t.away = 1 AND (t.profile = ?1 OR d.profile = ?1)
                """)
            g.bindTo(1, profile)
            var guests: [Int64] = []
            while try g.line() { guests.append(g.number(0)) }
            for n in guests {
                let r = try db.instruction("DELETE FROM token WHERE id = ?")
                r.bindTo(1, n)
                try r.done()
            }
            // An open invitation would otherwise give access without the age rating it was meant for
            let d = try db.instruction("DELETE FROM invitation WHERE profile = ? AND redeemed IS NULL")
            d.bindTo(1, profile)
            try d.done()
            for t in ["device", "token", "invitation"] {
                let s = try db.instruction("UPDATE \(t) SET profile = NULL WHERE profile = ?")
                s.bindTo(1, profile)
                try s.done()
            }
            return guests
        } }
    }

    /// `tok-12` -> 12; anything else nil.
    static func number(_ id: String, prefix: String) -> Int64? {
        guard id.hasPrefix(prefix), let n = Int64(id.dropFirst(prefix.count)), n > 0,
              id.dropFirst(prefix.count).first != "+" else { return nil }
        return n
    }

    private static let columns = "id, name, device, permissions, created, last_used, valid_until, away, waiting, own"

    private static func token(_ s: Instruction) -> Token {
        Token(number: s.number(0), name: s.text(1), device: s.numberOrNil(2), permissions: Permission.list(s.text(3)) ?? [],
              created: s.number(4), lastUsed: s.numberOrNil(5), validUntil: s.numberOrNil(6), away: s.number(7) != 0,
              waiting: s.number(8) != 0, own: s.number(9) != 0)
    }
}
