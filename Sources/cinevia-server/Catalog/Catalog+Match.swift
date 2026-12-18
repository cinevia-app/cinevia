import CineviaProtocol

/// Suggestions on reading (new titles) and once for the existing collection (titles that are still named
/// like their file and nobody has touched). See `Match`.
extension Catalog {
    /// Version of the check list: if the rule changes, old titles run through once more.
    static let matchStatus = "5"

    func hints(_ o: Place, _ erg: TechnicalReader.Outcome) -> Match.Hints {
        let parts = o.path.split(separator: "/")
        var checksum: String?
        if let b = Posix.readFile(o.fullPath + ".sha256", atMost: 4096),
           let first = String(decoding: b, as: UTF8.self).split(whereSeparator: { $0 == " " || $0.isNewline }).first,
           first.count == 64 {
            checksum = first.lowercased()
        }
        return Match.Hints(name: o.name, folder: parts.count > 1 ? String(parts[parts.count - 2]) : nil, existing: existing,
                                  disc: erg.disc, duration: erg.disc == nil ? erg.tech.duration : nil, checksum: checksum)
    }

    /// Tech of the episode pieces that are still missing (before the transaction, because asynchronous).
    func episodesTech(_ v: Match.Suggestion, _ o: Place, _ tech: inout [String?: TechnicalReader.Outcome]) async {
        for f in v.episodes where tech[f.playlist] == nil {
            tech[f.playlist] = try? await TechnicalReader.readInto(path: o.fullPath, size: o.size, playlist: f.playlist)
        }
    }

    /// Creates the titles of a suggestion (one, or one per episode) with their variants.
    func titleFromSuggestion(_ v: Match.Suggestion, place o: Place, tech: [String?: TechnicalReader.Outcome], role: FileRole,
                           now: Int64) throws -> [Int64] {
        let main = tech[nil]!
        guard !v.episodes.isEmpty else {
            let tid = try titleCreate(kind: v.kind, v.identity, now: now)
            try variantCreate(title: tid, place: o.id, playlist: main.playlist ?? "", role: role, kind: main.kind, tech: main.tech)
            return [tid]
        }
        var r: [Int64] = []
        for (n, f) in v.episodes.enumerated() {
            let erg = tech[f.playlist] ?? main
            let tid = try titleCreate(kind: .episode, Match.episodesIdentity(v, f, index: n), now: now)
            try variantCreate(title: tid, place: o.id, playlist: f.playlist, role: role, kind: erg.kind, tech: erg.tech)
            r.append(tid)
        }
        return r
    }

    /// A title may be suggested anew as long as no person has touched it: not
    /// confirmed, not locked, origin from the rules (file name, inventory, disc, lookup),
    /// no identifier for the film itself. Origin `user` or `sidecar` stays as it is.
    static func untouched(_ i: Identity, filename: String) -> Bool {
        let rule: Set<String> = ["filename", "existing", "disc", "wikidata", "tmdb"]
        return i.status != .confirmed && !i.locked && i.tmdbId == nil && i.wikidataId == nil
            && rule.contains(i.origin?.rawValue ?? "filename")
    }

    /// Once per `matchStatus` and inventory list: suggest untouched titles with exactly one variant
    /// anew; a series image is split into episodes on the way (the old title becomes the first
    /// episode, progress stays there). The user's notes stay. Returns the number of changed titles.
    @discardableResult
    func matchFollowUp(force: Bool = false) async throws -> Int {
        let snapshot = "\(Self.matchStatus):\(existing?.items.count ?? 0)"
        if !force, try db.meta("match_status") == snapshot { return 0 }
        let (changed, candidates) = try await newSuggest(only: nil)
        try db.withLock {
            try db.run("INSERT OR REPLACE INTO meta VALUES ('match_status', '\(snapshot)')")
        }
        if !changed.isEmpty { logger.info("Match: suggested \(changed.count) of \(candidates) untouched titles anew") }
        return changed.count
    }

    /// Has the move changed what the match reads from the path (name pattern, entry in the inventory list)?
    /// Moving to another folder with the same name usually changes nothing; then the title stays as it is.
    func moveChangesSuggestion(_ z: Move) -> Bool {
        func parts(_ path: String) -> (name: String, folder: String?) {
            let t = path.split(separator: "/").map(String.init)
            return (t.last ?? path, t.count > 1 ? t[t.count - 2] : nil)
        }
        let a = parts(z.fromPath), b = parts(z.afterPath)
        let sa = Match.stem(a.name), sb = Match.stem(b.name)
        if Match.pattern(sa) != Match.pattern(sb) { return true }
        guard let existing else { return false }
        return existing.item(stem: sa, folder: a.folder)?.0 != existing.item(stem: sb, folder: b.folder)?.0
    }

    /// After a move (Catalog+Move; server session 57): if the file now has a different name, an untouched title is
    /// suggested anew from the new name, as `matchFollowUp` does for all of them. Before, the title kept the
    /// old name until `matchStatus` changed (on the Pi: "Sol Levante (2020) SDR" without a year, unchanged after renaming
    /// to "Sol Levante (2020) - SDR"). Confirmed, locked and manually set titles stay.
    /// Returns the changed titles.
    @discardableResult
    func matchAfterMove(_ moves: [Move]) async throws -> [Int64] {
        let places = Set(moves.filter { !$0.onlySidecar && moveChangesSuggestion($0) }.map(\.file))
        guard !places.isEmpty else { return [] }
        let (changed, _) = try await newSuggest(only: places)
        if !changed.isEmpty {
            logger.info("Match: suggested \(changed.count) titles anew after renaming (\(changed.map(Self.titleId).joined(separator: ", ")))")
        }
        return changed
    }

    /// Suggest untouched titles with exactly one variant (among the files `only`, without it all) anew.
    /// Returns the changed titles and the number checked.
    private func newSuggest(only: Set<Int64>?) async throws -> (changed: [Int64], candidates: Int) {
        struct Candidate { var title: Int64; var variant: Int64; var playlist: String; var place: Place; var identity: Identity }
        let candidates: [Candidate] = try db.withLock {
            let s = try db.instruction("""
                SELECT t.id, t.identity, f.id, f.playlist, f.place FROM title t JOIN variant f ON f.title = t.id
                WHERE (SELECT count(*) FROM variant x WHERE x.title = t.id) = 1
                  AND (SELECT count(*) FROM variant y WHERE y.place = f.place) = 1 ORDER BY t.id
                """)
            var raw: [(Int64, Identity, Int64, String, Int64)] = []
            while try s.line() { raw.append((s.number(0), try Self.fromJSON(Identity.self, s.text(1)), s.number(2), s.text(3), s.number(4))) }
            var r: [Candidate] = []
            for (t, i, f, p, o) in raw where only?.contains(o) ?? true {
                guard let place = try places("SELECT id, source, path, size, changed FROM file WHERE id = ?", o).first,
                      Self.untouched(i, filename: place.name) else { continue }
                r.append(Candidate(title: t, variant: f, playlist: p, place: place, identity: i))
            }
            return r
        }
        var changed: [Int64] = []
        for k in candidates {
            let kind = TechnicalReader.fileKind(k.place.path)
            var tech: [String?: TechnicalReader.Outcome] = [:]
            guard let t = try variantTech(k.variant) else { continue }
            tech[nil] = TechnicalReader.Outcome(tech: t, kind: kind, playlist: k.playlist.isEmpty ? nil : k.playlist)
            if kind == .iso || kind == .img, let erg = try? await TechnicalReader.readInto(path: k.place.fullPath, size: k.place.size) {
                // Disc hints are not in the stored tech: read the header again.
                tech[nil] = erg
            }
            var v = Match.suggestion(hints(k.place, tech[nil]!))
            let notes = k.identity.evidence.filter { $0.source == .user }
            v.identity.evidence += notes
            if v.episodes.isEmpty, v.identity == k.identity, v.kind == .movie { continue }
            await episodesTech(v, k.place, &tech)
            let now = Posix.now
            let newOnes: [Int64] = try db.withLock {
                try db.transaction {
                    var newOnes: [Int64] = []
                    let first = v.episodes.first
                    var i = first.map { Match.episodesIdentity(v, $0, index: 0) } ?? v.identity
                    if first != nil { i.evidence += notes.filter { !i.evidence.contains($0) } }
                    let s = try db.instruction("UPDATE title SET identity = ?, kind = ?, version = version + 1, changed = ? WHERE id = ?")
                    s.bindTo(1, try Self.json(i)); s.bindTo(2, (first == nil ? v.kind : .episode).rawValue); s.bindTo(3, now); s.bindTo(4, k.title)
                    try s.done()
                    if let first {
                        let erg = tech[first.playlist] ?? tech[nil]!
                        let u = try db.instruction("UPDATE variant SET playlist = ?, tech = ?, kind = ? WHERE id = ?")
                        u.bindTo(1, first.playlist); u.bindTo(2, try Self.json(erg.tech)); u.bindTo(3, erg.kind.rawValue); u.bindTo(4, k.variant)
                        try u.done()
                        for (n, f) in v.episodes.enumerated().dropFirst() {
                            let e = tech[f.playlist] ?? tech[nil]!
                            let tid = try titleCreate(kind: .episode, Match.episodesIdentity(v, f, index: n), now: now)
                            try variantCreate(title: tid, place: k.place.id, playlist: f.playlist, role: .original, kind: e.kind, tech: e.tech)
                            newOnes.append(tid)
                        }
                    }
                    return newOnes
                }
            }
            forget(title: [k.title] + newOnes)
            changed.append(k.title)
            events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(k.title))])
            for t in newOnes { events?.sendMessage(.titleNew, ["title_id": .text(Self.titleId(t))]) }
            sidecarsWrite(title: k.title)
        }
        return (changed, candidates.count)
    }

    func variantTech(_ f: Int64) throws -> Tech? {
        try db.withLock {
            let s = try db.instruction("SELECT tech FROM variant WHERE id = ?")
            s.bindTo(1, f)
            return try s.line() ? try Self.fromJSON(Tech.self, s.text(0)) : nil
        }
    }
}
