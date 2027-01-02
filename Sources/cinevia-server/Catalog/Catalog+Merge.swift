import CineviaProtocol

/// Two files of the same movie (MKV in the library, disc image in the archive) as **one** title with two
/// variants (docs/offen.md, server session 3 block 4). Two movies (`kind: movie`, without `series`)
/// belong together if
/// - their file name stem is equal (name without extension, without a year in brackets, only letters and
///   digits: `Blade Runner 2049 (2017).mkv` and `blade-runner-2049/blade-runner-2049.img`), or
/// - one is confirmed and the other carries the same TMDB or Wikidata ID, or
/// - they carry the same ID and come from the same disc (`Copy.sameDisc`): the raw image and the MKV made from it.
/// In all cases year, TMDB and Wikidata ID must not contradict each other, and different editions (DVD, Blu-ray, 4K,
/// HD DVD: `differentEditions`) stay separate titles, so everyone sees each disc they have read in. Equal IDs alone
/// are not enough: the suggestions from the inventory list give the theatrical cut and the extended cut (Deadpool 2,
/// Super Duper Cut) the same ID, and a wrong suggestion would merge two movies.
///
/// `GET /review` lists such groups (same ID, different stem, none confirmed) as
/// `duplicates`; `POST /review/duplicates` merges them or records per pair in the
/// table `separated` that they are different movies (server session 4, docs/offen.md 36).
extension Catalog {
    /// Two titles, smaller number first.
    struct Pair: Hashable {
        var a: Int64, b: Int64
        init(_ x: Int64, _ y: Int64) { a = min(x, y); b = max(x, y) }
    }

    /// Stem for the comparison; empty if nothing remains.
    static func fileStem(_ path: String) -> String {
        var name = String(path.split(separator: "/").last ?? "")
        if let p = name.lastIndex(of: "."), p > name.startIndex { name = String(name[..<p]) }
        // "(2017)" and "[2017]"
        var withoutYear = ""
        var rest = Substring(name)
        while let a = rest.firstIndex(where: { $0 == "(" || $0 == "[" }) {
            let too: Character = rest[a] == "(" ? ")" : "]"
            guard let b = rest[a...].firstIndex(of: too) else { break }
            let inner = rest[rest.index(after: a)..<b]
            withoutYear += rest[..<a]
            if !(inner.count == 4 && inner.allSatisfy(\.isNumber)) { withoutYear += rest[a...b] }
            rest = rest[rest.index(after: b)...]
        }
        withoutYear += rest
        return Search.words(withoutYear).joined()
    }

    struct MovieRow {
        var id: Int64
        var identity: Identity
        var stems: Set<String>
        var progress: Int64?
        var copies: [Copy] = []
    }

    /// What tells the disc a variant comes from (originals only).
    struct Copy {
        var image = false
        var hddvd = false
        var codec: String?
        var width = 0
        var height = 0
        var duration = 0.0
        /// Known kind of HD disc: from the image, otherwise from the file name (HDDVDName)
        var hdDisc: Bool? { image || hddvd ? hddvd : nil }
        /// `codec language` per track; the core stands for DTS-HD, because the header of an MKV does not tell them apart.
        var audio: [String] = []

        /// 0 unknown, 1 DVD, 2 HD, 3 UHD
        var size: Int { width == 0 ? hddvd ? 2 : 0 : width > 2000 ? 3 : width > 1000 || height > 700 ? 2 : 1 }

        /// One is the disc image, the other the file made from it: same picture, length and audio tracks. Without tech data
        /// (encrypted image) nothing is known.
        static func sameDisc(_ a: Copy, _ b: Copy) -> Bool {
            guard a.image != b.image else { return false }
            let (image, file) = a.image ? (a, b) : (b, a)
            guard let codec = image.codec, codec == file.codec, image.width == file.width, image.height == file.height else { return false }
            return image.duration > 0 && abs(image.duration - file.duration) <= 1 && image.audio == file.audio
        }
    }

    static func sameDisc(_ a: MovieRow, _ b: MovieRow) -> Bool {
        a.copies.contains { x in b.copies.contains { Copy.sameDisc(x, $0) } }
    }

    /// DVD, HD and UHD, or an HD DVD (image, or named so) and the image of another HD disc. Without tech data nothing is known, then `false`.
    static func differentEditions(_ a: MovieRow, _ b: MovieRow) -> Bool {
        let x = Set(a.copies.map(\.size)).subtracting([0]), y = Set(b.copies.map(\.size)).subtracting([0])
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x.isDisjoint(with: y) { return true }
        let f = Set(a.copies.compactMap(\.hdDisc)), g = Set(b.copies.compactMap(\.hdDisc))
        return !f.isEmpty && !g.isEmpty && f.isDisjoint(with: g)
    }

    /// Do the details fit together (no contradiction in year, TMDB, Wikidata)?
    static func compatible(_ a: Identity, _ b: Identity) -> Bool {
        func equal<T: Equatable>(_ x: T?, _ y: T?) -> Bool { x == nil || y == nil || x == y }
        return equal(a.year, b.year) && equal(a.tmdbId, b.tmdbId) && equal(a.wikidataId, b.wikidataId)
    }

    static func sameID(_ a: Identity, _ b: Identity) -> Bool {
        (a.tmdbId != nil && b.tmdbId == a.tmdbId) || (a.wikidataId != nil && b.wikidataId == a.wikidataId)
    }

    /// Union-find over title numbers; a union only if the whole group stays compatible
    /// and no pair in it is recorded as `separated`.
    struct Grouping {
        let movies: [MovieRow]
        let separated: Set<Pair>
        var parent: [Int64: Int64]

        init(_ movies: [MovieRow], separated: Set<Pair>) {
            self.movies = movies
            self.separated = separated
            parent = Dictionary(uniqueKeysWithValues: movies.map { ($0.id, $0.id) })
        }

        func root(_ x: Int64) -> Int64 { var x = x; while let p = parent[x], p != x { x = p }; return x }

        mutating func combine(_ a: MovieRow, _ b: MovieRow) {
            guard a.id != b.id, compatible(a.identity, b.identity), !differentEditions(a, b) else { return }
            let x = root(a.id), y = root(b.id)
            guard x != y else { return }
            let gx = movies.filter { root($0.id) == x }, gy = movies.filter { root($0.id) == y }
            guard gx.allSatisfy({ p in gy.allSatisfy { compatible(p.identity, $0.identity) && !separated.contains(Pair(p.id, $0.id))
                && !differentEditions(p, $0) } })
            else { return }
            parent[max(x, y)] = min(x, y)
        }

        /// Groups with more than one title, in each group first the one that stays.
        func groups() -> [[MovieRow]] {
            var g: [Int64: [MovieRow]] = [:]
            for f in movies { g[root(f.id), default: []].append(f) }
            return g.values.filter { $0.count > 1 }.map { $0.sorted { Catalog.rank($0) > Catalog.rank($1) } }
                .sorted { $0[0].id < $1[0].id }
        }
    }

    static func rank(_ f: MovieRow) -> (Int, Int, Int, Int64) {
        let s = f.identity.status
        return (f.identity.locked ? 1 : 0, s == .confirmed ? 3 : s == .suggestion ? 2 : 1, f.progress == nil ? 0 : 1, -f.id)
    }

    /// Groups of titles that are one movie; in each group first the one that stays.
    static func duplicates(_ movies: [MovieRow], separated: Set<Pair> = []) -> [[MovieRow]] {
        var u = Grouping(movies, separated: separated)
        var perStem: [String: [MovieRow]] = [:]
        for f in movies { for s in f.stems where !s.isEmpty { perStem[s, default: []].append(f) } }
        for g in perStem.values { for b in g.dropFirst() { u.combine(g[0], b) } }
        for a in movies where a.identity.status == .confirmed {
            for b in movies where sameID(a.identity, b.identity) { u.combine(a, b) }
        }
        for g in perID(movies) { for (i, a) in g.enumerated() { for b in g[(i + 1)...] where sameDisc(a, b) { u.combine(a, b) } } }
        return u.groups()
    }

    /// Possibly the same movie: same TMDB or Wikidata ID, compatible, not recorded as
    /// `separated`. After `duplicates` (the scan has already merged the certain ones).
    static func possibleDuplicates(_ movies: [MovieRow], separated: Set<Pair>) -> [[MovieRow]] {
        var u = Grouping(movies, separated: separated)
        // every pair, not only with the first: that one may be another edition
        for g in perID(movies) { for (i, a) in g.enumerated() { for b in g[(i + 1)...] { u.combine(a, b) } } }
        return u.groups()
    }

    /// Movies with a shared TMDB or Wikidata ID.
    private static func perID(_ movies: [MovieRow]) -> [[MovieRow]] {
        var r: [String: [MovieRow]] = [:]
        for f in movies {
            if let t = f.identity.tmdbId { r["t\(t)", default: []].append(f) }
            if let w = f.identity.wikidataId { r["w\(w)", default: []].append(f) }
        }
        return r.values.filter { $0.count > 1 }.sorted { $0[0].id < $1[0].id }
    }

    /// Without lock: per title the copies of its originals.
    private func copies() throws -> [Int64: [Copy]] {
        var r: [Int64: [Copy]] = [:]
        let s = try db.instruction("""
            SELECT f.title, f.kind, json_extract(f.tech, '$.disc_format'), json_extract(f.tech, '$.video.codec'),
                   json_extract(f.tech, '$.video.width'), json_extract(f.tech, '$.video.height'),
                   json_extract(f.tech, '$.duration') * 1000, json_extract(f.tech, '$.audio'), d.path
            FROM variant f JOIN file d ON d.id = f.place WHERE f.role = 'original'
            """)
        while try s.line() {
            let audio = try s.textOrNil(7).map { try Self.fromJSON([AudioTrack].self, $0) } ?? []
            r[s.number(0), default: []].append(Copy(
                image: ["iso", "img"].contains(s.text(1)), hddvd: s.text(2) == DiscFormat.hddvd.rawValue
                    || HDDVDName.isHDDVD(path: s.text(8), width: Int(s.number(4)), height: Int(s.number(5))), codec: s.textOrNil(3),
                width: Int(s.number(4)), height: Int(s.number(5)), duration: Double(s.number(6)) / 1000,
                audio: audio.map { "\($0.codec == .dtshd ? "dts" : $0.codec.rawValue) \($0.language ?? "")" }))
        }
        return r
    }

    /// Without lock (the caller holds it): all movies without series with file stems and progress.
    /// `fromMemory`: identities from the current title list (only read paths such as /review;
    /// scan and decide read the table, in the middle of a transaction the list is not valid).
    func movieRows(fromMemory: Bool = false) throws -> [MovieRow] {
        var snapshot: [Int64: Int64] = [:]
        let p = try db.instruction("SELECT title, max(changed) FROM progress GROUP BY title")
        while try p.line() { snapshot[p.number(0)] = p.number(1) }
        var stems: [Int64: Set<String>] = [:]
        let d = try db.instruction("SELECT f.title, d.path FROM variant f JOIN file d ON d.id = f.place")
        while try d.line() { stems[d.number(0), default: []].insert(Self.fileStem(d.text(1))) }
        let copies = try copies()
        var movies: [MovieRow] = []
        // Identities from the title list if it is currently valid (every change discards it); otherwise
        // from the table. Saves /review the second read of all identities (offen.md 56).
        if fromMemory, let z = titleMemory {
            for x in z where x.kind == .movie && x.identity.series == nil {
                movies.append(MovieRow(id: x.id, identity: x.identity, stems: stems[x.id] ?? [], progress: snapshot[x.id], copies: copies[x.id] ?? []))
            }
            return movies.sorted { $0.id < $1.id }
        }
        let t = try db.instruction("SELECT id, identity FROM title WHERE kind = 'movie' ORDER BY id")
        while try t.line() {
            let i = try Self.fromJSON(Identity.self, t.text(1))
            guard i.series == nil else { continue }
            movies.append(MovieRow(id: t.number(0), identity: i, stems: stems[t.number(0)] ?? [], progress: snapshot[t.number(0)],
                                   copies: copies[t.number(0)] ?? []))
        }
        return movies
    }

    /// Without lock (the caller holds it).
    func separatePairs() throws -> Set<Pair> {
        var r = Set<Pair>()
        let s = try db.instruction("SELECT a, b FROM separated")
        while try s.line() { r.insert(Pair(s.number(0), s.number(1))) }
        return r
    }

    /// `duplicates` of the review list (`GET /review`, MCP `open_matches`); with `onlyTitle`
    /// only groups that contain one of them.
    /// `profile`: without the titles its age rating locks; a group needs two that are left.
    func duplicatesList(onlyTitle: Set<String> = [], profile: ProfileLine? = nil) throws -> [Duplicates] {
        let lines = Dictionary(try db.withLock { try self.lines() }.filter { l in profile.map { $0.sees(l) } ?? true }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let reachable = reachability()
        return try duplicatesSuggestions().compactMap { g -> Duplicates? in
            let short = g.title.compactMap { lines[$0].map { Self.short($0, reachable: reachable) } }
            guard short.count > 1, onlyTitle.isEmpty || short.contains(where: { onlyTitle.contains($0.id) }) else { return nil }
            let ids = [g.tmdbId.map { "TMDB-ID \($0)" }, g.wikidataId.map { "Wikidata \($0)" }].compactMap { $0 }
            let m = Message("same_id_other_name", ["ids": .list(ids.map { .text($0) })])
            return Duplicates(title: short, tmdbId: g.tmdbId, wikidataId: g.wikidataId, reason: m.text, reasonCode: m.code, reasonValues: m.valuesOrNil)
        }
    }

    /// For `GET /review`: groups with a shared ID, first the title that would stay.
    func duplicatesSuggestions() throws -> [(title: [Int64], tmdbId: Int?, wikidataId: String?)] {
        try db.withLock {
            _ = try lines()
            let groups = Self.possibleDuplicates(try movieRows(fromMemory: true), separated: try separatePairs())
            return groups.map { g in
                func shared<T: Hashable>(_ f: (Identity) -> T?) -> T? {
                    let w = Set(g.compactMap { f($0.identity) })
                    return w.count == 1 && g.allSatisfy({ f($0.identity) != nil }) ? w.first : nil
                }
                return (g.map(\.id), shared(\.tmdbId) ?? g.compactMap(\.identity.tmdbId).first,
                        shared(\.wikidataId) ?? g.compactMap(\.identity.wikidataId).first)
            }
        }
    }

    enum DuplicatesResponse {
        case notFound(Int64)
        case notCompatible(Message)
        case consolidated(remains: Int64, method: [Int64])
        case separated
    }

    /// `POST /review/duplicates`.
    func duplicatesDecide(_ title: [Int64], consolidate: Bool) throws -> DuplicatesResponse {
        let r = try db.withLock {
            let r = try db.transaction { () throws -> DuplicatesResponse in
                let movies = try movieRows()
                var g: [MovieRow] = []
                for n in title {
                    guard let f = movies.first(where: { $0.id == n }) else {
                        if try titleRaw(n) == nil { return .notFound(n) }
                        return .notCompatible(Message("no_movie_without_series", ["title_id": .text(Self.titleId(n))]))
                    }
                    g.append(f)
                }
                if !consolidate {
                    let s = try db.instruction("INSERT OR IGNORE INTO separated (a, b) VALUES (?, ?)")
                    for (i, x) in g.enumerated() { for y in g[(i + 1)...] {
                        let p = Pair(x.id, y.id)
                        s.reset(); s.bindTo(1, p.a); s.bindTo(2, p.b); try s.done()
                    } }
                    logger.notice("Titles \(g.map { Self.titleId($0.id) }.joined(separator: ", ")) recorded as different movies")
                    return .separated
                }
                for (i, x) in g.enumerated() { for y in g[(i + 1)...] where !Self.compatible(x.identity, y.identity) {
                    let a = x.identity, b = y.identity
                    let (code, wa, wb) = a.tmdbId != b.tmdbId ? ("different_tmdb", a.tmdbId.map(String.init) ?? "-", b.tmdbId.map(String.init) ?? "-")
                        : a.wikidataId != b.wikidataId ? ("different_wikidata", a.wikidataId ?? "-", b.wikidataId ?? "-")
                        : ("different_years", a.year.map(String.init) ?? "-", b.year.map(String.init) ?? "-")
                    return .notCompatible(Message(code, ["title_a": .text(Self.titleId(x.id)), "title_b": .text(Self.titleId(y.id)),
                                                             "value_a": .text(wa), "value_b": .text(wb)]))
                } }
                let sorted = g.sorted { Self.rank($0) > Self.rank($1) }
                let method = try createTogether(sorted)
                // An earlier "separated" between them no longer applies
                try db.run("DELETE FROM separated WHERE a NOT IN (SELECT id FROM title) OR b NOT IN (SELECT id FROM title)")
                return .consolidated(remains: sorted[0].id, method: method)
            }
            // after the COMMIT, still under the lock: only the affected rows of the title list
            if case let .consolidated(remains, method) = r { forgetWithoutLock(title: [remains] + method) }
            return r
        }
        if case let .consolidated(remains, method) = r {
            for t in method { events?.sendMessage(.titleRemoved, ["title_id": .text(Self.titleId(t))]) }
            events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(remains))])
            sidecarsWrite(title: remains)
        }
        return r
    }

    /// Without lock, in a transaction: the variants of the others go to the first. Returns the dropped ones.
    private func createTogether(_ g: [MovieRow]) throws -> [Int64] {
        let variant = try db.instruction("UPDATE variant SET title = ? WHERE title = ?")
        let report = try db.instruction("UPDATE check_report SET title = ? WHERE title = ?")
        // Progress per profile: the more recent state wins (profiles, server session 14)
        let progress = try db.instruction("""
            INSERT OR REPLACE INTO progress (profile, title, variant, position, duration, watched, changed, device)
            SELECT f.profile, ?1, f.variant, f.position, f.duration, f.watched, f.changed, f.device FROM progress f
            WHERE f.title = ?2 AND f.changed > coalesce((SELECT g.changed FROM progress g WHERE g.profile = f.profile AND g.title = ?1), -1)
            """)
        let delete = try db.instruction("DELETE FROM title WHERE id = ?")
        // Lists: the entry moves to the remaining title (if it is already there, the earlier time stays)
        let list = try db.instruction("""
            INSERT INTO list_item (list, account, title, added)
            SELECT list, account, ?, added FROM list_item WHERE title = ?
            ON CONFLICT (list, account, title) DO UPDATE SET added = min(added, excluded.added)
            """)
        let target = g[0]
        var method: [Int64] = []
        for x in g.dropFirst() {
            variant.reset(); variant.bindTo(1, target.id); variant.bindTo(2, x.id); try variant.done()
            report.reset(); report.bindTo(1, target.id); report.bindTo(2, x.id); try report.done()
            list.reset(); list.bindTo(1, target.id); list.bindTo(2, x.id); try list.done()
            progress.reset(); progress.bindTo(1, target.id); progress.bindTo(2, x.id); try progress.done()
            try releasesMove(from: x.id, to: target.id)
            delete.reset(); delete.bindTo(1, x.id); try delete.done()
            method.append(x.id)
        }
        logger.notice("Title \(Self.titleId(target.id)) (\(target.identity.title)) takes over the variants of \(method.map { Self.titleId($0) }.joined(separator: ", "))")
        if !method.isEmpty {
            try db.run("DELETE FROM progress WHERE title NOT IN (SELECT id FROM title)")
            try db.run("DELETE FROM list_item WHERE title NOT IN (SELECT id FROM title)")
            try db.run("DELETE FROM lookup WHERE title NOT IN (SELECT id FROM title)")
            try db.run("DELETE FROM metadata WHERE title NOT IN (SELECT id FROM title)")
        }
        return method
    }

    /// After the scan: merge duplicate movies. Returns the dropped and the remaining titles.
    func duplicatesMerge() throws -> (method: [Int64], remains: [Int64]) {
        try db.withLock {
            let r = try db.transaction { () throws -> ([Int64], [Int64]) in
                var method: [Int64] = [], remains: [Int64] = []
                for g in Self.duplicates(try movieRows(), separated: try separatePairs()) {
                    method += try createTogether(g)
                    remains.append(g[0].id)
                }
                return (method, remains)
            }
            forgetWithoutLock(title: r.0 + r.1)
            return r
        }
    }
}
