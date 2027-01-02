import CineviaProtocol

/// Kids area (docs/server.md "Kids area"): off until a parent PIN is set. Table `kids_area` holds the hash
/// of that PIN (at most one row), `kids_title` and `kids_series` what the parents decided per child.
///
/// Order of the decisions: title, then series, then the profile (`only_released`, age rating).
struct ReleaseRules: Sendable, Equatable {
    /// true: released, false: hidden
    var title: [Int64: Bool] = [:]
    /// Key: `SeriesReference.id`
    var series: [String: Bool] = [:]
}

/// What decides whether a profile sees a title.
struct TitleAccess: Sendable, Equatable {
    var fsk: Int?
    var series: String?
}

extension ProfileLine {
    func sees(title: Int64, fsk titleFsk: Int?, series: @autoclosure () -> String?) -> Bool {
        if let r = rules.title[title] { return r }
        if !rules.series.isEmpty, let s = series(), let r = rules.series[s] { return r }
        if onlyReleased { return false }
        guard let limit = fsk else { return true }
        guard let f = titleFsk else { return showWithoutFsk }
        return f <= limit
    }

    func sees(_ z: TitleLine) -> Bool { sees(title: z.id, fsk: z.fsk, series: z.identity.series?.id) }

    /// Sees everything (most profiles; saves the filtering).
    var seesEverything: Bool { fsk == nil && !onlyReleased && rules == ReleaseRules() }
}

extension Catalog {
    /// In the catalog's init (under the lock), after `profileTable`.
    func kidsTable() throws {
        for (column, type) in [("child", "INTEGER NOT NULL DEFAULT 0"), ("age", "INTEGER"), ("only_released", "INTEGER NOT NULL DEFAULT 0")]
        where try !columnPresent("profile", column) {
            try db.run("ALTER TABLE profile ADD COLUMN \(column) \(type)")
        }
        // Rows of removed titles stay: numbers are never assigned twice, and a title that comes back (Catalog+Store)
        // must not lose the decision of the parents
        try db.run("""
            CREATE TABLE IF NOT EXISTS kids_area (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                pin TEXT NOT NULL,
                changed INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS kids_title (
                profile INTEGER NOT NULL,
                title INTEGER NOT NULL,
                released INTEGER NOT NULL,
                changed INTEGER NOT NULL,
                PRIMARY KEY (profile, title)
            );
            CREATE INDEX IF NOT EXISTS kids_title_title ON kids_title (title);
            CREATE TABLE IF NOT EXISTS kids_series (
                profile INTEGER NOT NULL,
                series TEXT NOT NULL,
                released INTEGER NOT NULL,
                changed INTEGER NOT NULL,
                PRIMARY KEY (profile, series)
            );
            """)
    }

    // MARK: Parent PIN

    /// Without lock. Hash of the parent PIN; nil: the kids area is off.
    func kidsPinRaw() throws -> String? {
        if let m = kidsPinMemory { return m }
        let s = try db.instruction("SELECT pin FROM kids_area")
        let p = try s.line() ? s.text(0) : nil
        kidsPinMemory = .some(p)
        return p
    }

    func kidsPin() throws -> String? { try db.withLock { try kidsPinRaw() } }

    /// nil switches the kids area off; children and decisions stay for the next time.
    func kidsPinSet(_ pin: String?, now: Int64) throws {
        let hash = try pin.map(Self.newPinHash)
        try db.withLock { try kidsPinStore(hash, now: now) }
    }

    /// Without lock.
    func kidsPinStore(_ hash: String?, now: Int64) throws {
        kidsPinMemory = nil
        if let hash {
            let s = try db.instruction("INSERT OR REPLACE INTO kids_area (id, pin, changed) VALUES (1, ?, ?)")
            s.bindTo(1, hash); s.bindTo(2, now)
            try s.done()
        } else {
            try db.run("DELETE FROM kids_area")
        }
    }

    // MARK: Children

    func children() throws -> [ProfileLine] { try db.withLock { try childrenRaw() } }

    private func childrenRaw() throws -> [ProfileLine] { try profileRaw().filter(\.child) }

    /// The child that sees least; a device without a decision of the parents starts there.
    func strictestChild(without: Int64? = nil) throws -> ProfileLine? {
        try children().filter { $0.number != without }
            .min { ($0.onlyReleased ? 0 : 1, $0.fsk ?? 99, $0.number) < ($1.onlyReleased ? 0 : 1, $1.fsk ?? 99, $1.number) }
    }

    func childCreate(_ a: ChildCreation, now: Int64) throws -> ProfileResult {
        guard Profile.childAges.contains(a.age) else { return .invalid(field: "age", Self.ageMessage) }
        return try profileCreate(ProfileCreation(name: a.name, color: a.color, symbol: a.symbol, fsk: Profile.fskLevel(age: a.age)), childAge: a.age, now: now)
    }

    func childChange(_ number: Int64, _ a: ChildChange, now: Int64) throws -> ProfileResult {
        if let age = a.age, !Profile.childAges.contains(age) { return .invalid(field: "age", Self.ageMessage) }
        if let t = a.times, let x = KidsClock.invalid(t) { return .invalid(field: x.field, x.1) }
        guard try profile(number)?.child == true else { return .missing }
        let fsk = a.fsk ?? a.age.map(Profile.fskLevel(age:))
        return try profileChange(number, ProfileChange(name: a.name, color: a.color.map { .set($0) } ?? .remains, symbol: a.symbol.map { .set($0) } ?? .remains,
                                                       fsk: fsk.map { .set($0) } ?? .remains), age: a.age, onlyReleased: a.onlyReleased, times: a.times, now: now)
    }

    private static var ageMessage: Message {
        Message("range_between", ["from": .whole(Profile.childAges.lowerBound), "to": .whole(Profile.childAges.upperBound)])
    }

    // MARK: Decisions

    /// Without lock: decisions of all children, for `profileRaw`.
    func releaseRules() throws -> [Int64: ReleaseRules] {
        var r: [Int64: ReleaseRules] = [:]
        let t = try db.instruction("SELECT profile, title, released FROM kids_title")
        while try t.line() { r[t.number(0), default: ReleaseRules()].title[t.number(1)] = t.number(2) != 0 }
        let s = try db.instruction("SELECT profile, series, released FROM kids_series")
        while try s.line() { r[s.number(0), default: ReleaseRules()].series[s.text(1)] = s.number(2) != 0 }
        return r
    }

    enum ReleaseItem: Sendable, Equatable {
        case title(Int64)
        case series(String)
    }

    enum ReleaseResult: Sendable, Equatable {
        case ok([ChildRelease])
        case itemMissing
        case profileMissing(String)
    }

    /// Without lock: the titles behind the item; empty: unknown.
    private func releaseLines(_ item: ReleaseItem) throws -> [TitleLine] {
        try lines().filter { z in
            switch item {
            case let .title(n): z.id == n
            case let .series(id): z.identity.series?.id == id
            }
        }
    }

    /// Without lock.
    private func releaseState(_ item: ReleaseItem, _ l: [TitleLine]) throws -> [ChildRelease] {
        try childrenRaw().map { p in
            let rule: Bool? = switch item { case let .title(n): p.rules.title[n]; case let .series(id): p.rules.series[id] }
            return ChildRelease(profileId: p.id, name: p.name, visible: l.contains(where: p.sees), rule: rule.map { $0 ? .released : .hidden })
        }
    }

    func releases(_ item: ReleaseItem) throws -> ReleaseResult {
        try db.withLock {
            let l = try releaseLines(item)
            return l.isEmpty ? .itemMissing : .ok(try releaseState(item, l))
        }
    }

    /// `released` nil takes the decision back. `profiles` nil: all children.
    func releaseSet(_ item: ReleaseItem, released: Bool?, profiles: [String]?, now: Int64) throws -> ReleaseResult {
        var changed: [ProfileLine] = []
        let r: ReleaseResult = try db.withLock {
            let l = try releaseLines(item)
            guard !l.isEmpty else { return .itemMissing }
            let all = try childrenRaw()
            var who = all
            if let profiles {
                if let x = profiles.first(where: { id in !all.contains { $0.id == id } }) { return .profileMissing(x) }
                who = all.filter { profiles.contains($0.id) }
            }
            try db.transaction { for p in who { try releaseStore(item, released, profile: p.number, now: now) } }
            profileMemory = nil
            changed = try childrenRaw().filter { p in who.contains { $0.number == p.number } }
            return .ok(try releaseState(item, l))
        }
        for p in changed { profileReported(p.id, .changed, p) }
        return r
    }

    /// Without lock.
    func releaseStore(_ item: ReleaseItem, _ released: Bool?, profile: Int64, now: Int64) throws {
        let (table, column) = switch item { case .title: ("kids_title", "title"); case .series: ("kids_series", "series") }
        let s = try db.instruction(released == nil ? "DELETE FROM \(table) WHERE profile = ? AND \(column) = ?"
            : "INSERT OR REPLACE INTO \(table) (profile, \(column), released, changed) VALUES (?, ?, ?, ?)")
        s.bindTo(1, profile)
        switch item { case let .title(n): s.bindTo(2, n); case let .series(id): s.bindTo(2, id) }
        if let released { s.bindTo(3, Int64(released ? 1 : 0)); s.bindTo(4, now) }
        try s.done()
    }

    /// Decisions of a child, newest first; without those whose title or series is not in the catalog at the moment.
    func releaseEntries(_ number: Int64) throws -> [ReleaseEntry]? {
        try db.withLock {
            guard try profileRaw().contains(where: { $0.number == number && $0.child }) else { return nil }
            let all = try lines()
            let titles = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let series = Dictionary(all.compactMap { z in z.identity.series.map { ($0.id, $0.title) } }, uniquingKeysWith: { a, _ in a })
            var r: [(time: Int64, entry: ReleaseEntry)] = []
            func rule(_ n: Int64) -> ReleaseRule { n != 0 ? .released : .hidden }
            let t = try db.instruction("SELECT title, released, changed FROM kids_title WHERE profile = ?")
            t.bindTo(1, number)
            while try t.line() {
                guard let z = titles[t.number(0)] else { continue }
                r.append((t.number(2), ReleaseEntry(titleId: Self.titleId(z.id), name: z.identity.title, rule: rule(t.number(1)))))
            }
            let s = try db.instruction("SELECT series, released, changed FROM kids_series WHERE profile = ?")
            s.bindTo(1, number)
            while try s.line() {
                guard let name = series[s.text(0)] else { continue }
                r.append((s.number(2), ReleaseEntry(seriesId: s.text(0), name: name, rule: rule(s.number(1)))))
            }
            return r.sorted { ($1.time, $0.entry.name) < ($0.time, $1.entry.name) }.map(\.entry)
        }
    }

    /// Films and series without a known age rating that at least one child has no decision for, by name.
    func unrated() throws -> [UnratedEntry] {
        try db.withLock {
            let kids = try childrenRaw()
            guard !kids.isEmpty else { return [] }
            var movies: [TitleLine] = [], groups: [String: [TitleLine]] = [:]
            for z in try lines() where z.fsk == nil {
                let series = z.identity.series?.id
                guard kids.contains(where: { p in p.rules.title[z.id] == nil && series.flatMap { p.rules.series[$0] } == nil }) else { continue }
                if let series { groups[series, default: []].append(z) } else { movies.append(z) }
            }
            let posters = try seriesPoster()
            var r = movies.map { z in
                (Search.sort(z.identity.title), UnratedEntry(titleId: Self.titleId(z.id), name: z.identity.title, year: z.year, poster: z.poster ? Self.posterPath(z.id) : nil))
            }
            r += groups.map { id, l in
                let name = l[0].identity.series?.title ?? ""
                return (Search.sort(name), UnratedEntry(seriesId: id, name: name, poster: posters[id] == nil ? nil : Self.seriesPosterPath(id), episodes: l.count))
            }
            return r.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Without lock, when titles are merged: the decision moves along; if both have one, "hidden" wins.
    func releasesMove(from: Int64, to: Int64) throws {
        let s = try db.instruction("""
            INSERT INTO kids_title (profile, title, released, changed)
            SELECT profile, ?, released, changed FROM kids_title WHERE title = ?
            ON CONFLICT (profile, title) DO UPDATE SET released = min(released, excluded.released)
            """)
        s.bindTo(1, to); s.bindTo(2, from)
        try s.done()
        let d = try db.instruction("DELETE FROM kids_title WHERE title = ?")
        d.bindTo(1, from)
        try d.done()
        profileMemory = nil
    }
}
