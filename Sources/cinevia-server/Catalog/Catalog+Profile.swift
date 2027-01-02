import CineviaProtocol
import Foundation

/// Profiles per server (server session 14, docs/server.md "Profiles"): table `profile`; progress,
/// offset and lists belong to the profile (`progress.profile`, `offset.profile`, `list_item.account`
/// = `pro-<n>`). Exactly one profile is the default profile; the first start with this version creates it
/// (named "Familie") and moves the existing states over to it. Which profile a device or token
/// is currently using is stored in access (`device.profile`, `token.profile`).
struct ProfileLine: Sendable, Equatable {
    var number: Int64
    var name: String
    var color: String?
    var symbol: String?
    var fsk: Int?
    var showWithoutFsk: Bool
    /// `salt:hash` (hex), nil without a PIN.
    var pin: String?
    var standard: Bool
    var created: Int64
    var changed: Int64?
    /// Child of the kids area (Catalog+Kids.swift), its age and what the parents decided.
    var child = false
    var age: Int? = nil
    var onlyReleased = false
    var rules = ReleaseRules()
    var times: ChildTimes? = nil

    var id: String { "pro-\(number)" }
    /// Account identifier for `list_item`.
    var account: String { id }

    var proto: Profile {
        Profile(id: id, name: name, color: color, symbol: symbol, fsk: fsk, showWithoutFsk: fsk == nil ? nil : showWithoutFsk,
               pinSet: pin != nil, standard: standard, createdAt: TimeFormat.iso(created), changedAt: changed.map(TimeFormat.iso),
               child: child ? true : nil, age: child ? age : nil, onlyReleased: child ? onlyReleased : nil,
               times: child ? times ?? .suggestion(age: age ?? 6) : nil)
    }
}

enum ProfileResult: Sendable, Equatable {
    case ok(ProfileLine)
    case missing
    case invalid(field: String, Message)
    /// The default profile cannot be deleted.
    case standard
}

extension Catalog {
    static let standardProfileName = "Familie"   // language-check: german-data (default name; v1 golden responses expect it)
    /// Rounds of the PIN hash (SHA-256 over salt and PIN, repeated): a 4-digit PIN stays
    /// guessable for whoever has the database; against guessing over the network the attempt limit helps.
    static let pinRound = 20_000

    /// In the catalog's init (under the lock): table, default profile, migration of old states.
    func profileTable() throws {
        try db.run("""
            CREATE TABLE IF NOT EXISTS profile (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                color TEXT,
                symbol TEXT,
                fsk INTEGER,
                show_without_fsk INTEGER NOT NULL DEFAULT 0,
                pin TEXT,
                standard INTEGER NOT NULL DEFAULT 0,
                created INTEGER NOT NULL,
                changed INTEGER
            )
            """)
        let std = try standardNumberRaw() ?? {
            let s = try db.instruction("INSERT INTO profile (name, standard, created) VALUES (?, 1, ?)")
            s.bindTo(1, Self.standardProfileName); s.bindTo(2, Posix.now)
            try s.done()
            return db.lastLine
        }()
        // progress and offset: key (profile, title) and (profile, variant) respectively
        if try !columnPresent("progress", "profile") {
            try db.transaction {
                try db.run("""
                    CREATE TABLE progress_new (
                        profile INTEGER NOT NULL,
                        title INTEGER NOT NULL,
                        variant INTEGER,
                        position REAL NOT NULL,
                        duration REAL,
                        watched INTEGER NOT NULL,
                        changed INTEGER NOT NULL,
                        device INTEGER,
                        PRIMARY KEY (profile, title)
                    );
                    INSERT INTO progress_new SELECT \(std), title, variant, position, duration, watched, changed, device FROM progress;
                    DROP TABLE progress;
                    ALTER TABLE progress_new RENAME TO progress;
                    CREATE INDEX IF NOT EXISTS progress_title ON progress (title);
                    """)
            }
        }
        if try !columnPresent("offset", "profile") {
            try db.transaction {
                try db.run("""
                    CREATE TABLE offset_new (
                        profile INTEGER NOT NULL,
                        variant INTEGER NOT NULL,
                        audio_ms INTEGER NOT NULL,
                        subtitle_ms INTEGER NOT NULL,
                        changed INTEGER NOT NULL,
                        device INTEGER,
                        PRIMARY KEY (profile, variant)
                    );
                    INSERT INTO offset_new SELECT \(std), variant, audio_ms, subtitle_ms, changed, device FROM offset;
                    DROP TABLE offset;
                    ALTER TABLE offset_new RENAME TO offset;
                    """)
            }
        }
        // lists of devices and tokens (ger-<n>, tok-<n>) go to the default profile; the same title
        // on two lists keeps the older timestamp.
        try db.transaction {
            try db.run("""
                INSERT OR IGNORE INTO list_item (list, account, title, added)
                  SELECT list, 'pro-\(std)', title, min(added) FROM list_item WHERE account NOT LIKE 'pro-%' GROUP BY list, title;
                DELETE FROM list_item WHERE account NOT LIKE 'pro-%';
                """)
        }
    }

    func standardNumberRaw() throws -> Int64? {
        let s = try db.instruction("SELECT id FROM profile WHERE standard = 1 ORDER BY id LIMIT 1")
        return try s.line() ? s.number(0) : nil
    }

    private static let profileColumns = "id, name, color, symbol, fsk, show_without_fsk, pin, standard, created, changed, child, age, only_released, times"

    private static func profileLine(_ s: Instruction) -> ProfileLine {
        ProfileLine(number: s.number(0), name: s.text(1), color: s.textOrNil(2), symbol: s.textOrNil(3),
                    fsk: s.numberOrNil(4).map(Int.init), showWithoutFsk: s.number(5) != 0, pin: s.textOrNil(6),
                    standard: s.number(7) != 0, created: s.number(8), changed: s.numberOrNil(9),
                    child: s.number(10) != 0, age: s.numberOrNil(11).map(Int.init), onlyReleased: s.number(12) != 0,
                    times: s.textOrNil(13).flatMap(timesRead))
    }

    static func timesText(_ t: ChildTimes) -> String { String(decoding: JSON.encode(t), as: UTF8.self) }
    private static func timesRead(_ s: String) -> ChildTimes? { try? WireProtocol.decoder.decode(ChildTimes.self, from: Data(s.utf8)) }

    func profileRaw() throws -> [ProfileLine] {
        if let p = profileMemory { return p }
        let s = try db.instruction("SELECT \(Self.profileColumns) FROM profile ORDER BY id")
        var r: [ProfileLine] = []
        while try s.line() { r.append(Self.profileLine(s)) }
        let rules = try releaseRules()
        for i in r.indices where r[i].child { r[i].rules = rules[r[i].number] ?? ReleaseRules() }
        profileMemory = r
        return r
    }

    /// All profiles, the default profile first, otherwise in order of creation.
    func profiles() throws -> [ProfileLine] {
        try db.withLock { try profileRaw().sorted { ($0.standard ? 0 : 1, $0.number) < ($1.standard ? 0 : 1, $1.number) } }
    }

    func profile(_ number: Int64) throws -> ProfileLine? {
        try db.withLock { try profileRaw().first { $0.number == number } }
    }

    /// The profile with this number, otherwise (nil, deleted) the default profile.
    func effectiveProfile(_ number: Int64?) throws -> ProfileLine {
        try db.withLock {
            let all = try profileRaw()
            if let n = number, let p = all.first(where: { $0.number == n }) { return p }
            guard let s = all.first(where: \.standard) ?? all.first else { throw CatalogError.sqlite("no profile") }
            return s
        }
    }

    // MARK: Checking the fields

    private static func checkName(_ n: String) -> String? {
        let t = n.withoutBorder(" ")
        return t.isEmpty || t.count > 40 ? nil : t
    }

    private static func checkColor(_ f: String) -> Bool {
        f.utf8.count == 7 && f.first == "#" && f.dropFirst().allSatisfy(\.isHexDigit)
    }

    private static func checkSymbol(_ s: String) -> Bool {
        (1...32).contains(s.utf8.count) && s.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x5F }
    }

    static func checkPin(_ p: String) -> Bool {
        Profile.pinLengths.contains(p.utf8.count) && p.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    static func pinHash(_ pin: String, salt: [UInt8]) -> String {
        var h = SHA256.hash(salt + Array(pin.utf8))
        for _ in 1..<pinRound { h = SHA256.hash(h + salt) }
        return hex(salt).lowercased() + ":" + hex(h).lowercased()
    }

    static func newPinHash(_ pin: String) throws -> String { pinHash(pin, salt: try P256.randomBytes(16)) }

    /// Constant-time comparison (do not stop at the first wrong character).
    static func pinMatches(_ pin: String, _ saved: String) -> Bool {
        let parts = saved.split(separator: ":")
        guard parts.count == 2, let salt = fromHex(String(parts[0])) else { return false }
        let a = Array(pinHash(pin, salt: salt).utf8), b = Array(saved.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func fromHex(_ s: String) -> [UInt8]? {
        let z = Array(s.utf8)
        guard z.count % 2 == 0 else { return nil }
        var r: [UInt8] = []
        var i = 0
        while i < z.count {
            guard let w = UInt8(String(decoding: z[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            r.append(w); i += 2
        }
        return r
    }

    private static func fskInvalid(_ f: Int) -> ProfileResult? {
        Profile.fskLevels.contains(f) ? nil : .invalid(field: "fsk", Message("fsk_level", ["tiers": .text("0, 6, 12, 16, 18")]))
    }

    // MARK: Create, change, delete

    /// `childAge`: a child of the kids area with this age.
    func profileCreate(_ a: ProfileCreation, childAge: Int? = nil, now: Int64) throws -> ProfileResult {
        guard let name = Self.checkName(a.name) else { return .invalid(field: "name", Message("profile_name")) }
        if let f = a.color, !Self.checkColor(f) { return .invalid(field: "color", Message("profile_color")) }
        if let s = a.symbol, !Self.checkSymbol(s) { return .invalid(field: "symbol", Message("profile_symbol")) }
        if let f = a.fsk, let u = Self.fskInvalid(f) { return u }
        if let p = a.pin, !Self.checkPin(p) { return .invalid(field: "pin", Message("profile_pin")) }
        let hash = try a.pin.map(Self.newPinHash)
        let p: ProfileLine = try db.withLock {
            try db.transaction {
                if a.standard == true { try db.run("UPDATE profile SET standard = 0") }
                let s = try db.instruction("INSERT INTO profile (name, color, symbol, fsk, show_without_fsk, pin, standard, created, child, age) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
                s.bindTo(1, name); s.bindTo(2, a.color); s.bindTo(3, a.symbol); s.bindTo(4, a.fsk.map(Int64.init))
                s.bindTo(5, Int64(a.showWithoutFsk == true ? 1 : 0)); s.bindTo(6, hash); s.bindTo(7, Int64(a.standard == true ? 1 : 0)); s.bindTo(8, now)
                s.bindTo(9, Int64(childAge == nil ? 0 : 1)); s.bindTo(10, childAge.map(Int64.init))
                try s.done()
                let n = db.lastLine
                profileMemory = nil
                guard let p = try profileRaw().first(where: { $0.number == n }) else { throw CatalogError.sqlite("profile \(n) missing") }
                return p
            }
        }
        profileReported(p.id, .created, p)
        return .ok(p)
    }

    /// New profile for a guest, with the age rating of the default profile.
    func guestProfile(_ name: String, rating: AccessGrant.Rating? = nil, now: Int64) throws -> Int64 {
        let standard = try effectiveProfile(nil)
        let a = ProfileCreation(name: String(name.prefix(40)), fsk: rating.map(\.fsk) ?? standard.fsk, showWithoutFsk: rating?.showWithoutFsk ?? standard.showWithoutFsk)
        guard case let .ok(p) = try profileCreate(a, now: now) else { throw CatalogError.sqlite("guest profile not created") }
        return p.number
    }

    func profileChange(_ number: Int64, _ a: ProfileChange, age: Int? = nil, onlyReleased: Bool? = nil, times: ChildTimes? = nil, now: Int64) throws -> ProfileResult {
        var name: String?
        if let n = a.name { guard let t = Self.checkName(n) else { return .invalid(field: "name", Message("profile_name")) }; name = t }
        if let f = a.color.value, !Self.checkColor(f) { return .invalid(field: "color", Message("profile_color")) }
        if let s = a.symbol.value, !Self.checkSymbol(s) { return .invalid(field: "symbol", Message("profile_symbol")) }
        if let f = a.fsk.value, let u = Self.fskInvalid(f) { return u }
        if let p = a.pin.value, !Self.checkPin(p) { return .invalid(field: "pin", Message("profile_pin")) }
        if a.standard == false { return .invalid(field: "standard", Message("profile_default_switch")) }
        // The default profile is what every new or orphaned device uses
        if a.standard == true, try profile(number)?.child == true { return .invalid(field: "standard", Message("child_not_default")) }
        let pinNew: String?? = switch a.pin { case .remains: .none; case .delete: .some(nil); case let .set(p): .some(try Self.newPinHash(p)) }
        let p: ProfileLine? = try db.withLock {
            try db.transaction {
                guard var p = try profileRaw().first(where: { $0.number == number }) else { return nil }
                if let name { p.name = name }
                switch a.color { case .remains: break; case .delete: p.color = nil; case let .set(f): p.color = f }
                switch a.symbol { case .remains: break; case .delete: p.symbol = nil; case let .set(s): p.symbol = s }
                switch a.fsk { case .remains: break; case .delete: p.fsk = nil; case let .set(f): p.fsk = f }
                if let o = a.showWithoutFsk { p.showWithoutFsk = o }
                if let new = pinNew { p.pin = new }
                if let age { p.age = age }
                if let onlyReleased { p.onlyReleased = onlyReleased }
                if let times { p.times = times }
                if a.standard == true, !p.standard {
                    try db.run("UPDATE profile SET standard = 0")
                    p.standard = true
                }
                p.changed = now
                let s = try db.instruction("UPDATE profile SET name = ?, color = ?, symbol = ?, fsk = ?, show_without_fsk = ?, pin = ?, standard = ?, changed = ?, age = ?, only_released = ?, times = ? WHERE id = ?")
                s.bindTo(1, p.name); s.bindTo(2, p.color); s.bindTo(3, p.symbol); s.bindTo(4, p.fsk.map(Int64.init))
                s.bindTo(5, Int64(p.showWithoutFsk ? 1 : 0)); s.bindTo(6, p.pin); s.bindTo(7, Int64(p.standard ? 1 : 0)); s.bindTo(8, now)
                s.bindTo(9, p.age.map(Int64.init)); s.bindTo(10, Int64(p.onlyReleased ? 1 : 0)); s.bindTo(11, p.times.map(Self.timesText)); s.bindTo(12, number)
                try s.done()
                profileMemory = nil
                return p
            }
        }
        guard let p else { return .missing }
        profileReported(p.id, .changed, p)
        return .ok(p)
    }

    /// Deletes the profile with its progress, offset and lists. Devices and tokens that had chosen it
    /// fall back to the default profile (`effectiveProfile`).
    func profileDelete(_ number: Int64) throws -> ProfileResult {
        let p: ProfileResult = try db.withLock {
            try db.transaction {
                guard let p = try profileRaw().first(where: { $0.number == number }) else { return .missing }
                guard !p.standard else { return .standard }
                let s = try db.instruction("DELETE FROM profile WHERE id = ?")
                s.bindTo(1, number); try s.done()
                for t in ["progress", "offset", "kids_title", "kids_series", "kids_day", "kids_watched"] {
                    let d = try db.instruction("DELETE FROM \(t) WHERE profile = ?")
                    d.bindTo(1, number); try d.done()
                }
                let l = try db.instruction("DELETE FROM list_item WHERE account = ?")
                l.bindTo(1, p.account); try l.done()
                profileMemory = nil
                return .ok(p)
            }
        }
        if case let .ok(z) = p { profileReported(z.id, .removed, nil) }
        return p
    }

    func profileReported(_ id: String, _ kind: ProfileChanged.Kind, _ p: ProfileLine?) {
        if let d = try? JSONValue.off(ProfileChanged(profileId: id, kind: kind, profile: p?.proto)).object {
            events?.sendMessage(.profileChanged, d)
        }
    }

    // MARK: Age rating

    /// Without lock. Title numbers this profile does not see (empty without an age rating limit).
    func lockedTitleWithoutLock(_ p: ProfileLine) throws -> Set<Int64> {
        guard !p.seesEverything else { return [] }
        return Set(try lines().filter { !p.sees($0) }.map(\.id))
    }

    func lockedTitle(_ p: ProfileLine) throws -> Set<Int64> {
        guard !p.seesEverything else { return [] }
        return try db.withLock { try lockedTitleWithoutLock(p) }
    }

    /// Under the lock. Age rating and series per title (from the title list, built once per state).
    func accessPerTitle() throws -> [Int64: TitleAccess] {
        if let f = fskMemory, titleMemory != nil { return f }
        let z = try lines()
        var f: [Int64: TitleAccess] = [:]
        f.reserveCapacity(z.count)
        for line in z { f[line.id] = TitleAccess(fsk: line.fsk, series: line.identity.series?.id) }
        fskMemory = f
        return f
    }

    /// Does the profile see the title? Unknown titles: true (the caller answers 404).
    func sees(_ p: ProfileLine, title: Int64) throws -> Bool {
        guard !p.seesEverything else { return true }
        return try db.withLock {
            guard let f = try accessPerTitle()[title] else { return true }
            return p.sees(title: title, fsk: f.fsk, series: f.series)
        }
    }

    /// Like `sees(_:title:)`, but a title that is no longer in the catalog counts as locked: for texts about a title (jobs,
    /// messages of devices) that outlive it.
    func seesKnown(_ p: ProfileLine, title: Int64) throws -> Bool {
        guard !p.seesEverything else { return true }
        return try db.withLock { try seesKnownWithoutLock(p, title: title) }
    }

    func seesKnownWithoutLock(_ p: ProfileLine, title: Int64) throws -> Bool {
        try accessPerTitle()[title].map { p.sees(title: title, fsk: $0.fsk, series: $0.series) } ?? false
    }

    /// What `p` gets of the state of a device. The message is free text from the app and may name the film or its file: only
    /// with a title the profile sees. The IDs stay, they lead nowhere without the title.
    func shown(_ z: PlaybackState, for p: ProfileLine) throws -> PlaybackState {
        guard z.message != nil, !p.seesEverything else { return z }
        if let n = z.titleId.flatMap({ AccessGrant.number($0, prefix: "tit-") }), try seesKnown(p, title: n) { return z }
        var z = z
        z.message = nil
        return z
    }

    /// Does the profile see a series? Locked if it sees none of its episodes (images and episode list,
    /// list 15 item 4). Unknown series: true (the caller answers 404).
    func sees(_ p: ProfileLine, series identifier: String) throws -> Bool {
        guard !p.seesEverything else { return true }
        return try db.withLock {
            var known = false
            for z in try lines() {
                guard let s = z.identity.series, Self.seriesId(s) == identifier else { continue }
                if p.sees(z) { return true }
                known = true
            }
            return !known
        }
    }

    /// Does the profile see a variant? It is locked if every title it belongs to is locked.
    /// Unknown variants: true (the caller answers 404).
    func sees(_ p: ProfileLine, variant: Int64) throws -> Bool {
        guard !p.seesEverything else { return true }
        return try db.withLock {
            // Companion audio has an ID of its own and belongs to the title of its original; without the original nobody can say whose it is
            let companion = Self.isCompanionAudio(variant)
            var variant = variant
            if companion {
                let s = try db.instruction("SELECT variant FROM companion_audio WHERE id = ?")
                s.bindTo(1, variant - Self.companionAudioBase)
                guard try s.line() else { return true }
                variant = s.number(0)
            }
            let title: [Int64] = try {
                let s = try db.instruction("SELECT title FROM variant WHERE id = ? OR place = (SELECT place FROM variant WHERE id = ?)")
                s.bindTo(1, variant); s.bindTo(2, variant)
                var r: [Int64] = []
                while try s.line() { r.append(s.number(0)) }
                return r
            }()
            guard !title.isEmpty else { return !companion }
            // look up only these titles instead of the set of all locked ones (list 15 item 3)
            let all = try accessPerTitle()
            return title.contains { n in all[n].map { p.sees(title: n, fsk: $0.fsk, series: $0.series) } ?? true }   // without a row: do not lock
        }
    }
}
