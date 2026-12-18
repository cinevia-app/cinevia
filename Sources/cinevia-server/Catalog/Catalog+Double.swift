import CineviaProtocol

/// Hard links and symlinks to the same file (same `dev:ino`, column `node`): one file with
/// several locations instead of two titles (docs/offen.md, addendum e). On the Pi every DVD disc image
/// sits in the archive and as a link in the media library. The main file carries variants and tech; the
/// others point to it with `double_from` and appear as further `locations`.
extension Catalog {
    /// Before deleting files that were not seen: attach the variants of a file that goes away, but whose double
    /// stays, to the double. Title, identity and progress are kept that way. A double has the same
    /// size and time (a hard link is the same file): an equal number alone is not enough, because the
    /// file system reuses the inode number of a deleted file (server session 56: on the Pi a new
    /// 48 GB Blu-ray disc image got the four episodes of a deleted 8.1 GB DVD ISO that way).
    func doubleMove(run: Int64, source: String?) throws {
        // Target only a media file (job 52 item 4): a checksum or text file is never the double of a video,
        // not even with the same number, size and time (on the Pi `….mkv.sha256` carried seven episodes of a DVD ISO)
        // Also (server session 79, Linux finding on ext4): same media kind (video or disc image; on the Pi the link to
        // an `.img` in the archive is named `.iso`), and if the header checksum of the old file is
        // known, the new one must have the same. ext4 reuses the inode of a just-deleted file immediately; a new
        // file of the same size in the same second (`b.iso` gone, `c.mp4` new) was otherwise a "double".
        // Also (server session 80): the header checksum is missing for fresh files (it only comes in the background). A hard link
        // was already there when the old file was last seen: `first_time` of the new line at most `watched` of the
        // old one (NULL: line from before the column, as before). A file that only shows up afterwards is not a double,
        // but at most a move (`movesSearch`, via header checksum or name).
        let s = try db.instruction("""
            SELECT a.id, b.id, b.path, a.path, a.header, b.source FROM file a JOIN file b ON b.node = a.node AND b.id <> a.id
                AND b.watched = ? AND b.size = a.size AND b.changed = a.changed
                AND (b.first_time IS NULL OR b.first_time <= a.watched)
            WHERE a.watched <> ? AND a.node IS NOT NULL AND a.node <> '' \(source == nil ? "" : "AND a.source = ?")
            ORDER BY a.id, b.id
            """)
        s.bindTo(1, run); s.bindTo(2, run)
        if let source { s.bindTo(3, source) }
        var pairs: [(Int64, Int64)] = []
        while try s.line() {
            let newPath = s.text(2), oldPath = s.text(3)
            guard Self.isMedium(newPath), pairs.last?.0 != s.number(0), MediaKind.kind(newPath) == MediaKind.kind(oldPath) else { continue }
            if let header = s.textOrNil(4), !header.isEmpty, Self.headerChecksum(s.text(5) + "/" + newPath) != header {
                logger.info("File \(s.number(0)) gone, \(s.number(1)) has the same inode number but different content: not a double")
                continue
            }
            pairs.append((s.number(0), s.number(1)))
        }
        let u = try db.instruction("UPDATE variant SET place = ? WHERE place = ?")
        let t = try db.instruction("UPDATE file SET tech_status = (SELECT tech_status FROM file WHERE id = ?), double_from = NULL WHERE id = ?")
        for (old, new) in pairs {
            u.reset(); u.bindTo(1, new); u.bindTo(2, old); try u.done()
            guard db.changedLines > 0 else { continue }
            t.reset(); t.bindTo(1, old); t.bindTo(2, new); try t.done()
            logger.info("File \(old) gone, variants move to the double \(new)")
        }
    }

    /// One main file per `node` (and size), the others point to it. The main file is the one whose title is
    /// matched furthest (confirmed before suggestion before open), then the one with progress, then
    /// the older one. The variants of the others are dropped (the caller clears away empty titles).
    /// Returns the number of files that newly became a double in this run.
    func doubleConsolidate() throws -> Int {
        let s = try db.instruction("""
            SELECT d.id, d.node, d.double_from, t.identity, (SELECT count(*) FROM progress p WHERE p.title = t.id), d.size, d.path,
                   d.watched, d.first_time
            FROM file d LEFT JOIN variant f ON f.place = d.id LEFT JOIN title t ON t.id = f.title
            WHERE d.node IN (SELECT node FROM file WHERE node IS NOT NULL AND node <> '' GROUP BY node, size HAVING count(*) > 1)
               OR d.double_from IS NOT NULL
            ORDER BY d.id
            """)
        struct Candidate {
            var id: Int64; var node: String; var doubleFrom: Int64?; var watched: Int64; var firstTime: Int64?
            var rank = 0; var progress = false
        }
        var per: [Int64: Candidate] = [:]
        while try s.line() {
            let id = s.number(0)
            // Group = node and size: hard links and links always have the same size; an equal number with a different
            // size is a reused inode number (such as the line of a missing file that stays because of its sidecar)
            // File without a media extension: no group (job 52 item 4). Otherwise an older hard link `x.txt` would become the main file
            // and the video next to it a double whose tech is never read.
            let node = Self.isMedium(s.text(6)) ? s.textOrNil(1).map { $0.isEmpty ? "" : $0 + "|" + String(s.number(5)) } ?? "" : ""
            var k = per[id] ?? Candidate(id: id, node: node, doubleFrom: s.numberOrNil(2), watched: s.number(7), firstTime: s.numberOrNil(8))
            if let j = s.textOrNil(3), let i = try? Self.fromJSON(Identity.self, j) {
                k.rank = max(k.rank, i.status == .confirmed ? 3 : i.status == .suggestion ? 2 : 1)
            }
            k.progress = k.progress || s.number(4) > 0
            per[id] = k
        }
        var groups: [String: [Candidate]] = [:]
        for k in per.values { groups[k.node, default: []].append(k) }
        let set = try db.instruction("UPDATE file SET double_from = ? WHERE id = ?")
        var new = 0
        for (node, all) in groups {
            // Only files that were present at the same time (server session 80, Linux finding on ext4): the number of a line that
            // was not seen in the last run of its source (scan of another source only) is old; ext4 may have
            // reused it for a new file in the meantime. The group is the lines seen last and those that were last
            // seen when one of them was already there (`first_time`; NULL for lines from before the column: as before).
            let latest = all.map(\.watched).max() ?? 0
            let since = all.filter { $0.watched == latest }.map { $0.firstTime ?? Int64.min }.min() ?? Int64.min
            let g = all.filter { $0.watched == latest || $0.watched >= since }
            for k in all where k.watched < since && k.doubleFrom != nil {
                try db.run("UPDATE file SET double_from = NULL, tech_status = NULL WHERE id = \(k.id)")
            }
            // Alone (the double is gone): main file again, read tech anew
            if g.count == 1 || node.isEmpty {
                for k in g where k.doubleFrom != nil {
                    try db.run("UPDATE file SET double_from = NULL, tech_status = NULL WHERE id = \(k.id)")
                }
                continue
            }
            // An existing main file stays one as long as it has variants
            let main = g.max { a, b in
                func value(_ k: Candidate) -> (Int, Int, Int, Int64) { (k.doubleFrom == nil && k.rank > 0 ? 1 : 0, k.rank, k.progress ? 1 : 0, -k.id) }
                return value(a) < value(b)
            }!
            for k in g {
                let target: Int64? = k.id == main.id ? nil : main.id
                guard k.doubleFrom != target else { continue }
                if target != nil && k.doubleFrom == nil { new += 1 }
                set.reset()
                set.bindTo(1, target)
                set.bindTo(2, k.id)
                try set.done()
            }
        }
        if new > 0 { logger.notice("\(new) files are hard links or links to another file and are kept as its location") }
        return new
    }

    /// Video or disc image by extension (like `techOpen`); only such files carry variants.
    static func isMedium(_ path: String) -> Bool {
        ["video", "disc_image"].contains(MediaKind.kind(path)) && !path.hasSuffix(".part")
    }

    // MARK: Repair of wrong doubles (server session 57; prepared, off by default)
    //
    // Before d17988e a reused inode number made a foreign file the "double" of a missing one: since then the variants
    // of the missing file hang on the foreign one (on the Pi: four episodes of a DVD ISO on a Blu-ray disc image,
    // four more on a text file), the titles count as available and cannot be played. The repair
    // reattaches them to the missing file: the titles keep progress and watchlist, `available: false`,
    // `disc_image_missing`, and can be removed via `cleanup` like any missing file. It runs once
    // (`meta` `double_repair`), only with `doubleRepair: true` in the configuration.

    static let doubleRepairMeta = "double_repair"
    static let doubleRepairStatus = "1"

    /// Variants on a foreign file and where they belong.
    struct WrongDouble: Sendable, Equatable {
        /// The foreign file the variants hang on
        var file: Int64
        var source: String, path: String
        var title: [Int64]
        /// `no_media_extension`, `other_kind` (disc image vs. video) or `sidecar_other_size`
        var reason: String
        /// The missing file: source, path and size from its sidecar
        var targetSource: String, targetPath: String, targetSize: Int64
        /// The sidecar of the missing file sits next to the foreign one (none at the old location): it moves to the target path
        /// and holds the missing file in place there.
        var anchor = false
        /// Playlist per title from the sidecar of the missing file: on the foreign file, reading the tech has
        /// changed the playlists in the meantime (on the Pi the DVD episodes showed `00804.mpls` of the Blu-ray disc image)
        var playlists: [Int64: String] = [:]
    }

    private static func dnsClass(_ kind: String) -> String {
        MediaKind.discImage.contains(kind) || kind == FileKind.bdmvFolder.rawValue || kind == FileKind.videoTsFolder.rawValue ? "disc_image" : "video"
    }

    /// Without the lock, reads sidecars. A double is wrong if the file has no media extension, if the variant
    /// has a different kind than the file (disc image vs. video), or if the orphaned sidecar of a missing file
    /// of a different size names exactly these titles. A target exists only with a sidecar: the orphaned one at the old location, else
    /// the one next to the foreign file, if it names a different size and a different path. Without a target everything
    /// stays as it is (warning in the log).
    func wrongDoubleSearch(_ orphaned: [(Source, [String])]) throws -> [WrongDouble] {
        struct ItemGroup { var id: Int64; var source: String; var path: String; var size: Int64; var title: [Int64] = []; var kinds: Set<String> = [] }
        let groups = try db.withLock { () throws -> [ItemGroup] in
            let s = try db.instruction("""
                SELECT d.id, d.source, d.path, d.size, f.title, f.kind, d.missing, f.role FROM variant f JOIN file d ON d.id = f.place
                ORDER BY d.id, f.id
                """)
            var r: [ItemGroup] = []
            var places: [Int64: Set<Int64>] = [:]
            while try s.line() {
                places[s.number(4), default: []].insert(s.number(0))
                guard s.numberOrNil(6) == nil, s.text(7) == FileRole.original.rawValue else { continue }
                if r.last?.id != s.number(0) { r.append(ItemGroup(id: s.number(0), source: s.text(1), path: s.text(2), size: s.number(3))) }
                if !r[r.count - 1].title.contains(s.number(4)) { r[r.count - 1].title.append(s.number(4)) }
                r[r.count - 1].kinds.insert(s.text(5))
            }
            // Only titles that hang on this file alone: if a title still has a variant on the missing file
            // (same movie stored anew and merged), the existing file is not a wrong double
            return r.filter { g in g.title.allSatisfy { places[$0] == [g.id] } }
        }
        guard !groups.isEmpty else { return [] }
        // Orphaned sidecars: which missing file names which titles
        struct Orphan { var source: String; var path: String; var size: Int64; var title: Set<String>; var playlists: [Int64: String] }
        func playlists(_ sc: SidecarPerFile) -> [Int64: String] {
            var r: [Int64: String] = [:]
            for t in sc.title { if let n = AccessGrant.number(t.titleId, prefix: "tit-") { r[n] = t.playlist ?? "" } }
            return r
        }
        var orphans: [Orphan] = []
        for (q, paths) in orphaned {
            for p in paths {
                let full = q.path + "/" + p
                guard Posix.info(full) == nil, let sc = try? SidecarPerFile.readFile(for: full), sc.file.size > 0, !sc.title.isEmpty else { continue }
                orphans.append(Orphan(source: q.path, path: p, size: sc.file.size, title: Set(sc.title.map(\.titleId)), playlists: playlists(sc)))
            }
        }
        var r: [WrongDouble] = []
        for g in groups {
            let ids = Set(g.title.map(Self.titleId))
            let fileClass = MediaKind.kind(g.path)
            var reason: String?
            if !["video", "disc_image"].contains(fileClass) { reason = "no_media_extension" }
            else if g.kinds.contains(where: { Self.dnsClass($0) != fileClass }) { reason = "other_kind" }
            let hit = orphans.filter { $0.size != g.size && ids.isSubset(of: $0.title) && !($0.source == g.source && $0.path == g.path) }
            if let w = hit.first, hit.count == 1 {
                r.append(WrongDouble(file: g.id, source: g.source, path: g.path, title: g.title, reason: reason ?? "sidecar_other_size",
                                        targetSource: w.source, targetPath: w.path, targetSize: w.size, playlists: w.playlists))
                continue
            }
            guard let reason else { continue }
            // No orphaned sidecar: the one next to the foreign file describes the missing one (different size, different path)
            let full = g.source + "/" + g.path
            if hit.isEmpty, let sc = try? SidecarPerFile.readFile(for: full), sc.file.size > 0, sc.file.size != g.size,
               ids.isSubset(of: Set(sc.title.map(\.titleId))),
               let old = sc.file.paths.first(where: { $0 != g.path }), let name = old.split(separator: "/").last.map(String.init) {
                let folder = g.path.split(separator: "/").dropLast().joined(separator: "/")
                let target = folder.isEmpty ? name : folder + "/" + name
                if target != g.path, Posix.info(g.source + "/" + target) == nil, Posix.info(SidecarPerFile.path(for: g.source + "/" + target)) == nil {
                    r.append(WrongDouble(file: g.id, source: g.source, path: g.path, title: g.title, reason: reason,
                                            targetSource: g.source, targetPath: target, targetSize: sc.file.size, anchor: true, playlists: playlists(sc)))
                    continue
                }
            }
            logger.warning("\(g.path): variants of \(g.title.map(Self.titleId).joined(separator: ", ")) hang on a foreign file (\(reason)); without a sidecar of the missing file it stays that way")
        }
        return r
    }

    /// Under the lock: which of these titles (IDs) have a variant on a missing file whose size is not
    /// `size`.
    func titleOnMissingFile(_ ids: [String], otherSizeAs size: UInt64) throws -> [String] {
        let s = try db.instruction("""
            SELECT 1 FROM variant f JOIN file d ON d.id = f.place WHERE f.title = ? AND d.missing IS NOT NULL AND d.size <> ? LIMIT 1
            """)
        return try ids.filter { k in
            guard let n = AccessGrant.number(k, prefix: "tit-") else { return false }
            s.reset(); s.bindTo(1, n); s.bindTo(2, Int64(size))
            return try s.line()
        }
    }

    /// Dry run (`doubleRepairProbe`): one line per finding with what the repair would do; changes nothing.
    func wrongDoubleProbe(_ r: [WrongDouble]) {
        for f in r {
            let ids = f.title.map(Self.titleId).sorted()
            var sidecar = "no sidecar next to it"
            if let sc = try? SidecarPerFile.readFile(for: f.source + "/" + f.path) {
                let names = sc.title.contains { ids.contains($0.titleId) }
                sidecar = f.anchor ? "its sidecar (\(sc.file.size) bytes) would move as anchor to \(f.targetPath)"
                    : names ? "its sidecar (\(sc.file.size) bytes) names the titles and would go to \(Self.orphanedFolder)/"
                    : "its sidecar names other titles and stays"
                if f.anchor && !sidecarsOn { sidecar += " (sidecars off: this file would stay as it is)" }
                else if names && !f.anchor && !sidecarsOn { sidecar += " (sidecars off: would stay in place)" }
            }
            logger.notice("Repair probe: \(f.path): \(ids.joined(separator: ", ")) (\(f.reason)) would go back to the missing \((sourceName(f.targetSource) ?? f.targetSource) + "/" + f.targetPath) (\(f.targetSize) bytes); \(sidecar)")
        }
        logger.notice("Repair probe: \(r.count) foreign files, \(r.reduce(0) { $0 + $1.title.count }) titles; nothing changed (doubleRepairProbe)")
    }

    /// Without the lock, before the transaction: move the sidecar next to the foreign file to the target path (`anchor`). If
    /// that fails (source read-only, sidecars off), the repair of this file is skipped.
    func wrongDoublePrepare(_ r: [WrongDouble]) -> [WrongDouble] {
        r.filter { f in
            guard f.anchor else { return true }
            guard sidecarsOn, (try? Posix.renameItem(SidecarPerFile.existingPath(for: f.source + "/" + f.path) ?? SidecarPerFile.path(for: f.source + "/" + f.path),
                                                     SidecarPerFile.path(for: f.targetSource + "/" + f.targetPath))) != nil else {
                logger.warning("\(f.path): sidecar cannot be placed at \(f.targetPath), variants stay on the foreign file")
                return false
            }
            return true
        }
    }

    /// Without the lock, in the scan transaction (after the found files, before deleting): find or create the line of the
    /// missing file (`missing`), move the variants there; if it already has a variant of the same
    /// playlist, the one on the foreign file is dropped. The foreign file is read anew. Returns the number of repaired
    /// files.
    func wrongDoubleApply(_ repairs: [WrongDouble], run: Int64) throws -> Int {
        guard !repairs.isEmpty else { return 0 }
        let now = Posix.now
        let search = try db.instruction("SELECT id FROM file WHERE source = ? AND path = ?")
        let new = try db.instruction("INSERT INTO file (source, path, size, changed, watched, missing) VALUES (?, ?, ?, 0, ?, ?)")
        let hold = try db.instruction("UPDATE file SET watched = ?, missing = coalesce(missing, ?), double_from = NULL WHERE id = ?")
        let duplicate = try db.instruction("DELETE FROM variant WHERE place = ?1 AND playlist IN (SELECT playlist FROM variant WHERE place = ?2)")
        let move = try db.instruction("UPDATE variant SET place = ?2 WHERE place = ?1")
        let foreign = try db.instruction("UPDATE file SET tech_status = NULL WHERE id = ?")
        let atTarget = try db.instruction("SELECT id, title FROM variant WHERE place = ? ORDER BY id")
        let set = try db.instruction("UPDATE variant SET playlist = ? WHERE id = ?")
        var n = 0
        for f in repairs {
            search.reset(); search.bindTo(1, f.targetSource); search.bindTo(2, f.targetPath)
            var target: Int64
            if try search.line() {
                target = search.number(0)
                guard target != f.file else { continue }
                hold.reset(); hold.bindTo(1, run); hold.bindTo(2, now); hold.bindTo(3, target); try hold.done()
            } else {
                new.reset(); new.bindTo(1, f.targetSource); new.bindTo(2, f.targetPath); new.bindTo(3, f.targetSize); new.bindTo(4, run); new.bindTo(5, now)
                try new.done()
                search.reset(); search.bindTo(1, f.targetSource); search.bindTo(2, f.targetPath)
                guard try search.line() else { continue }
                target = search.number(0)
            }
            duplicate.reset(); duplicate.bindTo(1, f.file); duplicate.bindTo(2, target); try duplicate.done()
            let pulled = try db.texts("SELECT id FROM variant WHERE place = ?", String(f.file)).compactMap { Int64($0) }
            move.reset(); move.bindTo(1, f.file); move.bindTo(2, target); try move.done()
            try foreignTechForget(variants: pulled)
            // Playlists as in the sidecar of the missing file, if they are unique per title (first to an
            // intermediate value: `place` and `playlist` are unique together)
            var at: [(id: Int64, title: Int64)] = []
            atTarget.reset(); atTarget.bindTo(1, target)
            while try atTarget.line() { at.append((atTarget.number(0), atTarget.number(1))) }
            let expected = at.compactMap { z in f.playlists[z.title].map { (z.id, $0) } }
            if expected.count == at.count, Set(expected.map(\.1)).count == expected.count, Set(at.map(\.title)).count == at.count {
                for (id, _) in expected { set.reset(); set.bindTo(1, "repair-\(id)"); set.bindTo(2, id); try set.done() }
                for (id, p) in expected { set.reset(); set.bindTo(1, p); set.bindTo(2, id); try set.done() }
            }
            foreign.reset(); foreign.bindTo(1, f.file); try foreign.done()
            techFailedAttempt[f.file] = nil   // even if its header was last unreadable: now without the foreign playlists
            n += 1
        }
        return n
    }

    /// Tech and runtime of the variants that hung on a foreign file come from that file (run 60 on the Pi: Fight
    /// Club with 52 min and the tracks of a Pacific episode, hence still `suggestion_mismatched`; the sidecar next to the
    /// missing ISO got them too). The missing file cannot be read: what remains is kind and container by
    /// its extension (run 61: the kind was still that of the foreign file, Sex and the City `mkv` on an `.iso`), and the
    /// disc's runtime evidence is dropped. If the file comes back, the scan reads it anew.
    /// Without the lock, in the caller's transaction; returns the titles in which something changed.
    @discardableResult
    func foreignTechForget(variants: [Int64]) throws -> Set<Int64> {
        let readFile = try db.instruction("SELECT f.title, f.kind, f.tech, d.path FROM variant f JOIN file d ON d.id = f.place WHERE f.id = ?")
        let writeFile = try db.instruction("UPDATE variant SET kind = ?, tech = ? WHERE id = ?")
        var title = Set<Int64>(), changed = Set<Int64>()
        for id in variants {
            readFile.reset(); readFile.bindTo(1, id)
            guard try readFile.line() else { continue }
            let n = readFile.number(0)
            title.insert(n)
            let kind = TechnicalReader.fileKind(readFile.text(3))
            let empty = try Self.json(Tech(container: TechnicalReader.container(kind)))
            guard kind.rawValue != readFile.text(1) || empty != readFile.text(2) else { continue }
            writeFile.reset(); writeFile.bindTo(1, kind.rawValue); writeFile.bindTo(2, empty); writeFile.bindTo(3, id); try writeFile.done()
            changed.insert(n)
        }
        let set = try db.instruction("UPDATE title SET identity = ?, version = version + 1, changed = ? WHERE id = ?")
        for n in title {
            guard let (i, _, _) = try titleRaw(n) else { continue }
            var new = i
            new.evidence.removeAll { $0.field == .runtime && $0.source == .disc }
            guard new != i || changed.contains(n) else { continue }
            set.reset(); set.bindTo(1, try Self.json(new)); set.bindTo(2, Posix.now); set.bindTo(3, n); try set.done()
            changed.insert(n)
        }
        return changed
    }

    static let doubleTechMeta = "double_repair_tech"
    /// Follow-up level: "1" tech and runtime (server session 66), "2" additionally the kind by extension (67).
    static let doubleTechStatus = "2"

    /// Once per level, where the repair already ran with an older level (on the Pi since 2026-11-16): its
    /// lines are missing files with `changed = 0` (only the repair creates lines like that). Takes the lock;
    /// returns the titles in which something changed.
    @discardableResult
    func foreignTechFollowUp() throws -> Set<Int64> {
        let title = try db.withLock { () throws -> Set<Int64> in
            let value = { (k: String) throws -> String? in try self.db.texts("SELECT value FROM meta WHERE key = ?", k).first }
            guard try value(Self.doubleRepairMeta) != nil, try value(Self.doubleTechMeta) != Self.doubleTechStatus else { return [] }
            return try db.transaction {
                let ids = try db.texts("SELECT f.id FROM variant f JOIN file d ON d.id = f.place WHERE d.missing IS NOT NULL AND d.changed = ? ORDER BY f.id", "0")
                    .compactMap { Int64($0) }
                let title = try foreignTechForget(variants: ids)
                try db.run("INSERT OR REPLACE INTO meta VALUES ('\(Self.doubleTechMeta)', '\(Self.doubleTechStatus)')")
                return title
            }
        }
        if !title.isEmpty {
            logger.notice("Repair of wrong doubles: kind, tech and runtime of the foreign files reset for \(title.count) titles (the files are missing)")
        }
        return title
    }

    /// After the scan, without the lock, before reading the tech: log, events; the sidecar with the foreign titles
    /// next to the foreign file goes to `.orphaned/` (nothing is deleted), so that nobody adopts it there anymore.
    func wrongDoubleComplete(_ repairs: [WrongDouble]) {
        for f in repairs {
            var sidecar = ""
            let beside = SidecarPerFile.existingPath(for: f.source + "/" + f.path) ?? SidecarPerFile.path(for: f.source + "/" + f.path)
            let ids = Set(f.title.map(Self.titleId))
            if sidecarsOn, !f.anchor, let sc = try? SidecarPerFile.readFile(for: f.source + "/" + f.path),
               sc.title.contains(where: { ids.contains($0.titleId) }) {
                let store = SidecarPerFile.path(for: f.source + "/" + Self.orphanedFolder + "/" + f.path)
                if Posix.info(store) == nil, (try? Self.folderChain(f.source, Self.orphanedFolder + "/" + f.path)) != nil,
                   (try? Posix.renameItem(beside, store)) != nil {
                    sidecar = ", its sidecar to \(Self.orphanedFolder)"
                }
            }
            logger.notice("\(f.path): variants of \(ids.sorted().joined(separator: ", ")) hung on this foreign file (\(f.reason)); back to the missing \((sourceName(f.targetSource) ?? f.targetSource) + "/" + f.targetPath), titles unavailable\(sidecar)")
            forget(title: f.title)
            for t in f.title { events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(t))]) }
        }
    }
}
