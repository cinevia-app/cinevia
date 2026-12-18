import CineviaProtocol

// MARK: Follow-up of vanished IDs (server session 63, job 57 item 2)
//
// The store (Catalog+Store) keeps ID, progress and watchlist only since the version that brought it. What left the
// catalog before that is not in it: on the Pi the 99 titles of the 25 discs that vanished on 2026-11-12 and came back
// on 11-14 under new IDs. For this case there is the one-time follow-up from an older export of the
// same server (`export`, or `export.json` from a backup of that time):
//
// - Only what vanished is considered: titles of the export whose ID no longer exists here.
// - Such a title is recognized by its original variants: header checksum, size and playlist of the file
//   (Catalog+Move); if the header checksum is missing in the export or here, file name, size and playlist. All hits must
//   belong to exactly one title of today.
// - Data is transferred only for the same name, or if a person had confirmed or locked the old title
//   (they looked at the file). A wrong duplicate from back then (Dr. House on a disc image of Breaking Bad) thus
//   passes nothing on to the correct title of today.
// - Progress only where today's title has none for the profile (today's is the newer one); watchlist and
//   offset only as additions; the identity only from confirmed or locked titles and only if today's
//   is not itself confirmed or locked.
// - Today's IDs stay. The old ones do not come back: since the reappearance clients know the
//   new ones, a second change would confuse them once more.
//
// A second run changes nothing further. `probe` computes everything in one transaction and rolls it back.

/// What a follow-up did (or would have done with `probe`).
struct FollowUpReport: Sendable, Equatable {
    /// Titles of the export whose ID no longer exists here
    var vanished = 0
    /// Of those, matched to a title of today via their files (same name or confirmed)
    var matched = 0
    /// Of those, via file name and size instead of header checksum
    var overName = 0
    var progressUpdates = 0
    /// Progress not taken over because today's title already has one for the profile
    var keep = 0
    var list = 0
    var offsets = 0
    var confirmations = 0
    /// One line per title that received something: "tit-12 (Alpha) -> tit-40: progress 1, watchlist 1"
    var transfer: [String] = []
    /// Unmatched titles that had something attached, with reason
    var open: [String] = []
    /// Unmatched titles with nothing attached (only counted, per reason)
    var withoutFinding: [String: Int] = [:]
    var probe = false
    /// Titles of today with a new identity (write sidecars)
    var changed: [Int64] = []

    var lines: [String] {
        var r = ["\(vanished) IDs of the export no longer exist here, \(matched) of them matched to a title of today (\(overName) via file name and size)",
                 "\(progressUpdates) progress entries, \(list) list entries, \(offsets) offsets, \(confirmations) confirmations transferred; \(keep) progress entries not (today's title already has one)"]
        r += transfer
        if !open.isEmpty { r.append("not matched, although something was attached (\(open.count)):") }
        r += open.map { "  " + $0 }
        if !withoutFinding.isEmpty {
            r.append("not matched, nothing attached: " + withoutFinding.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))
        }
        r.append(probe ? "dry run: nothing written" : "written")
        return r
    }
}

extension Catalog {
    /// Transfers progress, watchlist, offset and confirmations of vanished IDs from an older
    /// export of the same server to today's titles of the same files. Rules above.
    func idsFollowUp(_ e: CatalogExport, probe: Bool = false, now: Int64 = Posix.now) throws -> FollowUpReport {
        guard CatalogExport.formats.contains(e.format), e.version <= CatalogExport.currentVersion else {
            throw ImportError.format("\(e.format) \(e.version)")
        }
        var r = FollowUpReport(probe: probe)
        func file(_ path: String) -> Substring { path.split(separator: "/").last ?? "" }
        do {
            try db.withLock {
                try db.transaction {
                    var present = Set<Int64>()
                    let t = try db.instruction("SELECT id FROM title")
                    while try t.line() { present.insert(t.number(0)) }
                    // Today's original variants by header checksum and by file name, each with size and playlist
                    var afterHeader: [String: [(variant: Int64, title: Int64)]] = [:]
                    var afterName: [String: [(variant: Int64, title: Int64)]] = [:]
                    /// Like `afterName`, only files whose header checksum the catalog does not know (yet)
                    var afterNameWithoutHeader: [String: [(variant: Int64, title: Int64)]] = [:]
                    let f = try db.instruction("SELECT f.id, f.title, f.playlist, d.path, d.size, d.header FROM variant f JOIN file d ON d.id = f.place WHERE f.role = ? ORDER BY f.id")
                    f.bindTo(1, FileRole.original.rawValue)
                    while try f.line() {
                        let x = (variant: f.number(0), title: f.number(1))
                        if let k = f.textOrNil(5) { afterHeader["\(k)|\(f.number(4))|\(f.text(2))", default: []].append(x) }
                        let name = "\(file(f.text(3)))|\(f.number(4))|\(f.text(2))"
                        afterName[name, default: []].append(x)
                        if f.textOrNil(5) == nil { afterNameWithoutHeader[name, default: []].append(x) }
                    }
                    // Profiles: the same number with the same name as in the export, otherwise it is not the same profile
                    let here = Dictionary(try profileRaw().map { ($0.number, $0.name) }, uniquingKeysWith: { a, _ in a })
                    let there = Dictionary((e.profiles ?? []).map { ($0.nr, $0.name) }, uniquingKeysWith: { a, _ in a })
                    func profile(_ n: Int64?) -> Int64? {
                        guard let n, let name = here[n], there[n] == nil || there[n] == name else { return nil }
                        return n
                    }
                    func confirmed(_ i: Identity) -> Bool { i.status == .confirmed || i.locked }

                    for old in e.title where !present.contains(old.nr) {
                        r.vanished += 1
                        let progressUpdates = old.progressUpdates ?? old.progress.map { [$0] } ?? []
                        let attached = !progressUpdates.isEmpty || !(old.list ?? []).isEmpty || !old.offset.isEmpty || confirmed(old.identity)
                        let identifier = "\(Self.titleId(old.nr)) (\(old.identity.title))"
                        func not(_ reason: String, _ addition: String = "") {
                            if attached { r.open.append("\(identifier): \(reason)\(addition)") } else { r.withoutFinding[reason, default: 0] += 1 }
                        }
                        // Original variants of the old title: with header checksum (version 4), otherwise only the place
                        var originals: [(place: CatalogExport.Place, header: String?)] = (old.variants ?? [])
                            .filter { $0.role == FileRole.original.rawValue }.map { ($0.place, $0.header) }
                        if originals.isEmpty { originals = old.places.map { ($0, nil) } }
                        var hit: [CatalogExport.Place: Int64] = [:]
                        var targets = Set<Int64>()
                        var overName = false
                        for o in originals {
                            var l = o.header.flatMap { afterHeader["\($0)|\(o.place.size)|\(o.place.playlist)"] } ?? []
                            if l.isEmpty {
                                // If both sides know a header checksum and it does not match, it is a different file
                                l = (o.header == nil ? afterName : afterNameWithoutHeader)["\(file(o.place.path))|\(o.place.size)|\(o.place.playlist)"] ?? []
                                if !l.isEmpty { overName = true }
                            }
                            for x in l { targets.insert(x.title) }
                            if let x = l.first { hit[o.place.withoutSource] = x.variant }
                        }
                        guard !targets.isEmpty else { not("file or playlist not in the catalog"); continue }
                        guard targets.count == 1, let new = targets.first, let (today, _, _) = try titleRaw(new) else {
                            not("several titles of today", " (\(targets.sorted().map(Self.titleId).joined(separator: ", ")))")
                            continue
                        }
                        guard today.title == old.identity.title || confirmed(old.identity) else {
                            not("different name", " (today \(Self.titleId(new)) \(today.title))")
                            continue
                        }
                        r.matched += 1
                        if overName { r.overName += 1 }
                        var parts: [String] = []

                        var n = 0, keep = 0
                        for x in progressUpdates {
                            guard let p = profile(x.profile) else { continue }
                            let s = try db.instruction("""
                                INSERT OR IGNORE INTO progress (profile, title, variant, position, duration, watched, changed, device) VALUES (?, ?, NULL, ?, ?, ?, ?, ?)
                                """)
                            s.bindTo(1, p); s.bindTo(2, new); s.bindTo(3, x.position); s.bindTo(4, x.duration); s.bindTo(5, Int64(x.watched ? 1 : 0))
                            s.bindTo(6, x.changed); s.bindTo(7, x.device)
                            try s.done()
                            if db.changedLines > 0 { n += 1 } else { keep += 1 }
                        }
                        r.progressUpdates += n; r.keep += keep
                        if n > 0 { parts.append("progress \(n)") }
                        if keep > 0 { parts.append("progress on today's title stays (\(keep))") }

                        n = 0
                        for x in old.list ?? [] {
                            if x.account.hasPrefix("pro-"), profile(AccessGrant.number(x.account, prefix: "pro-")) == nil { continue }
                            let s = try db.instruction("INSERT OR IGNORE INTO list_item (list, account, title, added) VALUES (?, ?, ?, ?)")
                            s.bindTo(1, x.list); s.bindTo(2, x.account); s.bindTo(3, new); s.bindTo(4, x.added)
                            try s.done()
                            n += db.changedLines
                        }
                        r.list += n
                        if n > 0 { parts.append("watchlist \(n)") }

                        n = 0
                        for x in old.offset {
                            guard let variant = hit[x.place.withoutSource], let p = profile(x.profile) else { continue }
                            let s = try db.instruction("INSERT OR IGNORE INTO offset (profile, variant, audio_ms, subtitle_ms, changed, device) VALUES (?, ?, ?, ?, ?, ?)")
                            s.bindTo(1, p); s.bindTo(2, variant); s.bindTo(3, x.audioMs); s.bindTo(4, x.subtitleMs); s.bindTo(5, x.changed); s.bindTo(6, x.device)
                            try s.done()
                            n += db.changedLines
                        }
                        r.offsets += n
                        if n > 0 { parts.append("offset \(n)") }

                        if confirmed(old.identity), !confirmed(today), today != old.identity {
                            let s = try db.instruction("UPDATE title SET identity = ?, kind = ?, version = version + 1, changed = ? WHERE id = ?")
                            s.bindTo(1, try Self.json(old.identity)); s.bindTo(2, old.kind); s.bindTo(3, now); s.bindTo(4, new)
                            try s.done()
                            r.confirmations += 1
                            r.changed.append(new)
                            parts.append("confirmation")
                        }
                        if !parts.isEmpty { r.transfer.append("\(identifier) -> \(Self.titleId(new)): " + parts.joined(separator: ", ")) }
                    }
                    if probe { throw ImportProbe() }
                }
            }
        } catch is ImportProbe {
            return r
        }
        forget()
        for n in r.changed { sidecarsWrite(title: n, now: now) }
        if r.progressUpdates + r.list + r.offsets + r.confirmations > 0 {
            logger.notice("Follow-up: \(r.matched) vanished IDs matched, \(r.progressUpdates) progress entries, \(r.list) list entries, \(r.offsets) offsets, \(r.confirmations) confirmations transferred")
        }
        return r
    }
}
