import CineviaProtocol

/// Logos per TMDB entry (server session 73): `logo` holds, per film (`movie`) and series (`tv`), the address of the logotype
/// or NULL (TMDB has none), with the time of the check. Filled after every lookup (`logosCatchUp`) and on the
/// first request of `GET /titles/{id}/images/logo`; lists only read the table. An episode shows the logo of its series.
extension Catalog {
    /// After this many days the server checks an entry without a logo again (like the data in the cache).
    static let logoNewDays: Int64 = 30

    /// Without lock. (kind, TMDB ID) of the title: a film its own, an episode that of its series.
    func logoKey(_ n: Int64) throws -> (kind: String, id: Int)? {
        guard let (i, _, _) = try titleRaw(n) else { return nil }
        if let s = i.series { return s.tmdbId.map { ("tv", $0) } }
        return i.tmdbId.map { ("movie", $0) }
    }

    /// Without lock. Entry of the table: `nil` = unchecked, `.some(nil)` = no logo.
    func logoItem(_ kind: String, _ id: Int) throws -> String?? {
        let s = try db.instruction("SELECT address FROM logo WHERE kind = ? AND tmdb = ?")
        s.bindTo(1, kind); s.bindTo(2, Int64(id))
        guard try s.line() else { return nil }
        return .some(s.textOrNil(0))
    }

    func logoRemember(_ kind: String, _ id: Int, address: String?, language: String?, now: Int64) throws {
        try db.withLock {
            let s = try db.instruction("INSERT OR REPLACE INTO logo (kind, tmdb, address, language, checked) VALUES (?, ?, ?, ?, ?)")
            s.bindTo(1, kind); s.bindTo(2, Int64(id)); s.bindTo(3, address); s.bindTo(4, language); s.bindTo(5, now)
            try s.done()
        }
    }

    /// Address of a title's logo (known ones only; `GET .../images/logo` asks `logoCheck` first).
    func logoAddress(_ n: Int64) throws -> String? {
        try db.withLock { try logoKey(n).flatMap { try logoItem($0.kind, $0.id) ?? nil } }
    }

    /// Series `ser-<tmdb>`: its logo.
    func seriesLogoAddress(_ identifier: String) throws -> String? {
        guard identifier.hasPrefix("ser-"), let id = Int(identifier.dropFirst(4)) else { return nil }
        return try db.withLock { try logoItem("tv", id) ?? nil }
    }

    /// Without lock. All known logos: (kind, TMDB ID).
    func logoKnown() throws -> Set<String> {
        var r = Set<String>()
        let s = try db.instruction("SELECT kind, tmdb FROM logo WHERE address IS NOT NULL")
        while try s.line() { r.insert("\(s.text(0)):\(s.number(1))") }
        return r
    }

    /// Look up an unchecked logo of a title or a series at TMDB now (when the image is requested).
    func logoCheck(_ lookup: Lookup, kind: String, id: Int, now: Int64) async throws {
        guard lookup.tmdbKey != nil, try db.withLock({ try logoItem(kind, id) }) == nil else { return }
        let l = try await lookup.tmdbLogo(id, series: kind == "tv")
        try logoRemember(kind, id, address: l?.address, language: l?.language, now: now)
        if l != nil { db.withLock { titleMemory = nil } }
    }

    /// After the lookup: look up at TMDB up to `atMost` TMDB entries of the titles without a check (or without a logo for `logoNewDays`).
    /// Without a key nothing. Returns the number of new logos.
    @discardableResult
    func logosCatchUp(_ lookup: Lookup, atMost: Int = 200, now: Int64 = Posix.now) async -> Int {
        guard lookup.tmdbKey != nil else { return 0 }
        let open: [(String, Int)]
        do {
            open = try db.withLock { () throws -> [(String, Int)] in
                var checked = Set<String>()
                let s = try db.instruction("SELECT kind, tmdb FROM logo WHERE address IS NOT NULL OR checked >= ?")
                s.bindTo(1, now - Self.logoNewDays * 86400)
                while try s.line() { checked.insert("\(s.text(0)):\(s.number(1))") }
                var r: [(String, Int)] = [], watched = Set<String>()
                for z in try lines() {
                    let k: (String, Int)? = z.identity.series.map { s in s.tmdbId.map { ("tv", $0) } } ?? z.identity.tmdbId.map { ("movie", $0) }
                    guard let k, !checked.contains("\(k.0):\(k.1)"), watched.insert("\(k.0):\(k.1)").inserted else { continue }
                    r.append(k)
                    if r.count >= atMost { break }
                }
                return r
            }
        } catch { return 0 }
        var new = 0
        for (kind, id) in open {
            guard let l = try? await lookup.tmdbLogo(id, series: kind == "tv") as (address: String, language: String?)?? else { continue }
            if (try? logoRemember(kind, id, address: l?.address, language: l?.language, now: now)) != nil, l != nil { new += 1 }
        }
        if new > 0 { db.withLock { titleMemory = nil } }
        return new
    }
}
