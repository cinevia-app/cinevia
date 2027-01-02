import CineviaProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: Orphaned sidecars (server session 20, job 14 step 2)
//
// The owner moves disc images, the sidecar stays behind. As long as it is there, the catalog keeps the
// file with `missing` (Catalog.missingRecord): titles stay with progress and watchlist,
// `available: false`, `available_reason: disc_image_missing`. `GET /sources/{id}` shows the list,
// `POST /sources/{id}/cleanup` moves the sidecars to `.orphaned/` (never deletes) and takes the
// titles out of the catalog, unless progress or a watchlist entry is attached to one. If the file comes
// back, the scan retrieves its sidecar from `.orphaned/` (Catalog.sidecarRetrieve).

extension Catalog {
    /// Folder in the root of a source for cleaned-up sidecars (hidden, not scanned).
    static let orphanedFolder = ".orphaned"
    /// Folders of orphaned sidecars: the current one and the one older servers wrote (still searched).
    static let orphanedFolders = [orphanedFolder] + LegacyV1.orphanedFolders

    /// Source by ID (`qu-<name>`), read under the lock.
    func source(_ id: String) -> Source? { try? db.withLock { sources.first { $0.id == id } } }

    /// An orphaned sidecar with what the catalog knows about it.
    struct Orphaned {
        var path: String
        var sidecar: SidecarPerFile?
        /// Row in `file` with `missing` (nil: the file vanished before the catalog recorded it).
        var file: Int64?
        var missingSince: Int64?
        /// Titles in the catalog: ID, identity, attached (`progress`, `watchlist`), only on this file.
        var title: [(id: Int64, identity: Identity, attached: [String], onlyHere: Bool)] = []
    }

    /// The orphaned sidecars of a source (list from the last scan, checked once more now: the
    /// sidecar is there, the file is not), with the titles from sidecar and catalog. Reads the sidecars
    /// outside the lock (a few KiB each).
    func orphaned(_ q: Source) throws -> [Orphaned] {
        let paths = try db.withLock { orphanedSidecars[q.path] ?? [] }
        var r: [Orphaned] = []
        for p in paths {
            let full = q.path + "/" + p
            guard Posix.info(full) == nil, SidecarPerFile.existingPath(for: full) != nil else { continue }
            r.append(Orphaned(path: p, sidecar: try? SidecarPerFile.readFile(for: full)))
        }
        guard !r.isEmpty else { return r }
        try db.withLock {
            let d = try db.instruction("SELECT id, missing FROM file WHERE source = ? AND path = ? AND missing IS NOT NULL")
            let t = try db.instruction("""
                SELECT t.id, t.identity,
                       EXISTS (SELECT 1 FROM progress WHERE title = t.id),
                       EXISTS (SELECT 1 FROM list_item WHERE title = t.id),
                       NOT EXISTS (SELECT 1 FROM variant g WHERE g.title = t.id AND g.place <> ?)
                FROM title t WHERE t.id IN (SELECT title FROM variant WHERE place = ?) ORDER BY t.id
                """)
            for i in r.indices {
                d.reset(); d.bindTo(1, q.path); d.bindTo(2, r[i].path)
                guard try d.line() else { continue }
                let id = d.number(0)
                r[i].file = id
                r[i].missingSince = d.number(1)
                t.reset(); t.bindTo(1, id); t.bindTo(2, id)
                while try t.line() {
                    var attached: [String] = []
                    if t.number(2) == 1 { attached.append("progress") }
                    if t.number(3) == 1 { attached.append("watchlist") }
                    r[i].title.append((t.number(0), try Self.fromJSON(Identity.self, t.text(1)), attached, t.number(4) == 1))
                }
            }
        }
        return r
    }

    /// `orphaned_sidecars` for `GET /sources/{id}`.
    func orphanedInfo(_ q: Source) throws -> [OrphanedSidecar] {
        try orphaned(q).map { v in
            OrphanedSidecar(path: v.path, kind: v.sidecar?.file.kind, size: v.sidecar.map { $0.file.size },
                             missingSince: v.missingSince.map(TimeFormat.iso), title: Self.orphanedItems(v))
        }
    }

    /// Titles of an orphaned sidecar: first those in the catalog, then those only from the sidecar.
    static func orphanedItems(_ v: Orphaned) -> [OrphanedSidecar.Entry] {
        var items = v.title.map { t in
            OrphanedSidecar.Entry(id: titleId(t.id), title: t.identity.title, year: t.identity.year,
                                     series: t.identity.series, inCatalog: true, attached: t.attached.isEmpty ? nil : t.attached)
        }
        let inCatalog = Set(items.map(\.id))
        for t in v.sidecar?.title ?? [] where !inCatalog.contains(t.titleId) {
            items.append(OrphanedSidecar.Entry(id: t.titleId, title: t.identity.title, year: t.identity.year,
                                                      series: t.identity.series, inCatalog: false))
        }
        return items
    }

    /// `GET /sources/{id}/findings` (server session 34, job 28 item 3): one finding per orphaned sidecar with
    /// reason, titles, a candidate for the missing file and a suggestion. Read-only: the server
    /// moves, computes and writes nothing here. Candidates come from the catalog (all sources, only
    /// files that are not missing) and are checked on disk; equal size only counts from 1 MiB,
    /// so that small files do not match by chance.
    func findings(_ q: Source, now: Int64 = Posix.now) throws -> SourceFindings {
        let all = try orphaned(q)
        typealias Row = (id: Int64, source: String, path: String, size: Int64, main: Int64)
        let (lines, ids) = try db.withLock { () throws -> ([Row], [String: String]) in
            let s = try db.instruction("SELECT id, source, path, size, coalesce(double_from, id), missing FROM file")
            var r: [Row] = []
            while try s.line() {
                if s.numberOrNil(5) == nil { r.append((s.number(0), s.text(1), s.text(2), s.number(3), s.number(4))) }
            }
            return (r, Dictionary(sources.map { ($0.path, $0.id) }, uniquingKeysWith: { a, _ in a }))
        }
        func name(_ p: String) -> String { p.split(separator: "/").last.map(String.init) ?? p }
        var afterName: [String: [Row]] = [:], afterSize: [Int64: [Row]] = [:]
        for z in lines {
            afterName[name(z.path), default: []].append(z)
            if z.size >= 1 << 20 { afterSize[z.size, default: []].append(z) }
        }
        var findings: [SourceFinding] = []
        for v in all {
            let items = Self.orphanedItems(v)
            let size = v.sidecar?.file.size
            // Candidates: same name (with same size first), then same size; each file once
            var watched = Set<Int64>()
            var hit: [(Row, String)] = []
            for z in afterName[name(v.path)] ?? [] where watched.insert(z.id).inserted {
                hit.append((z, z.size == size ? "name_and_size" : "name"))
            }
            if let size, size >= 1 << 20 {
                for z in afterSize[size] ?? [] where watched.insert(z.id).inserted { hit.append((z, "size")) }
            }
            // only what is still on disk like this now
            hit = hit.filter { z, _ in Posix.info(z.source + "/" + z.path).map { $0.isFile && Int64($0.size) == z.size } ?? false }
            let rank = ["name_and_size": 0, "name": 1, "size": 2]
            hit.sort { (rank[$0.1]!, ids[$0.0.source] ?? $0.0.source, $0.0.path) < (rank[$1.1]!, ids[$1.0.source] ?? $1.0.source, $1.0.path) }
            var candidate: SourceFinding.Candidate?
            if let (z, matches) = hit.first {
                let variants = try db.withLock { () throws -> [Int64] in
                    let f = try db.instruction("SELECT id FROM variant WHERE place = ? ORDER BY id")
                    f.bindTo(1, z.main)
                    var r: [Int64] = []
                    while try f.line() { r.append(f.number(0)) }
                    return r
                }
                candidate = .init(sourceId: ids[z.source] ?? z.source, path: z.path, size: z.size, matches: matches,
                                 fileIds: variants.isEmpty ? nil : variants.map(Self.fileId))
            }
            let hang = v.title.filter { !$0.attached.isEmpty }
            let suggestion: String, m: Message
            if let k = candidate {
                let location: JSONValue = .text(k.sourceId + ":" + k.path)
                if k.matches == "name_and_size" {
                    (suggestion, m) = ("move", Message("finding_move", ["candidate": location, "path": .text(v.path)]))
                } else {
                    (suggestion, m) = ("recompute", Message("finding_recompute", ["candidate": location, "matches": .text(k.matches)]))
                }
            } else if !hang.isEmpty {
                let was = Array(Set(hang.flatMap(\.attached))).sorted()
                (suggestion, m) = ("keep", Message("finding_keep", [
                    "title_ids": .text(hang.map { Self.titleId($0.id) }.joined(separator: ", ")), "attached": .text(was.joined(separator: ", "))]))
            } else {
                (suggestion, m) = ("sidecar_orphan", Message("finding_sidecar_orphan", ["target": .text(Self.orphanedFolder)]))
            }
            findings.append(SourceFinding(path: v.path, reason: v.title.isEmpty ? "sidecar_orphaned" : "disc_image_missing", kind: v.sidecar?.file.kind,
                                         size: size, missingSince: v.missingSince.map(TimeFormat.iso), title: items,
                                         candidate: candidate, candidates: hit.count, suggestion: suggestion, message: m))
        }
        // Audio files that no longer match their original (server job 70): only report, never delete
        for v in try companionAudioOrphaned() where v.source == q.path {
            let info = Posix.info(q.path + "/" + v.path)
            findings.append(SourceFinding(path: v.path, reason: "companion_audio_orphaned", kind: .mka, size: info.map { Int64($0.size) },
                                         title: [], suggestion: "keep",
                                         message: Message("finding_companion_audio_orphaned", ["file_id": .text(v.variant ?? v.identifier), "reason": .text(v.reason)])))
        }
        findings.sort { $0.path < $1.path }
        return SourceFindings(sourceId: q.id, readAt: TimeFormat.iso(now), findings: findings)
    }

    /// `POST /sources/{id}/cleanup`. With `probe` only count. Otherwise, per orphaned sidecar whose
    /// titles have neither progress nor watchlist attached: move the sidecar to `.orphaned/<path>`,
    /// take the recorded file with its variants out of the catalog, remove titles without another variant
    /// (event `title.removed`). Sidecars with progress or watchlist stay in place. With `kept` also the files of folders
    /// that are empty or not mounted (`keptGiveUp`).
    func cleanup(_ q: Source, probe: Bool, kept: Bool = false) throws -> Cleanup {
        let all = try orphaned(q)
        var remains: [Cleanup.Remains] = []
        var method: [Orphaned] = []
        for v in all {
            let hang = v.title.filter { !$0.attached.isEmpty }
            if hang.isEmpty { method.append(v); continue }
            let was = Array(Set(hang.flatMap(\.attached))).sorted()
            let ids = hang.map { Self.titleId($0.id) }
            remains.append(Cleanup.Remains(path: v.path, titleIds: ids, reason: Message("cleanup_attached", [
                "title_ids": .text(ids.joined(separator: ", ")), "attached": .text(was.joined(separator: ", "))])))
        }
        var moved: [String] = [], failure: [String] = []
        var removed: [Int64] = []
        if probe {
            moved = method.map(\.path)
            removed = method.flatMap { $0.title.filter(\.onlyHere).map(\.id) }
        } else {
            var files: [Int64] = []
            for v in method {
                let from = SidecarPerFile.existingPath(for: q.path + "/" + v.path) ?? SidecarPerFile.path(for: q.path + "/" + v.path)
                let after = SidecarPerFile.path(for: q.path + "/" + Self.orphanedFolder + "/" + v.path)
                do {
                    guard Posix.info(after) == nil else { throw PosixError.file(after, EEXIST) }
                    try Self.folderChain(q.path, Self.orphanedFolder + "/" + v.path)
                    try Posix.renameItem(from, after)
                    moved.append(v.path)
                    if let d = v.file { files.append(d) }
                } catch {
                    logger.warning("Cleanup \(q.name)/\(v.path): sidecar not moved (\(error))")
                    failure.append(v.path)
                }
            }
            removed = try db.withLock { () throws -> [Int64] in
                let r = try db.transaction { () throws -> [Int64] in
                    guard !files.isEmpty else { return [] }
                    let d = try db.instruction("DELETE FROM file WHERE id = ? AND missing IS NOT NULL")
                    for id in files { d.reset(); d.bindTo(1, id); try d.done() }
                    return try afterFilesClear()
                }
                let already = Set(moved)
                orphanedSidecars[q.path] = (orphanedSidecars[q.path] ?? []).filter { !already.contains($0) }
                if !files.isEmpty { titleMemory = nil }
                return r
            }
            for t in removed { events?.sendMessage(.titleRemoved, ["title_id": .text(Self.titleId(t))]) }
        }
        if kept { removed += try keptGiveUp(q, probe: probe).filter { !removed.contains($0) } }
        let values: [String: JSONValue] = ["moved": .whole(moved.count), "target": .text(Self.orphanedFolder),
                                         "title": .whole(removed.count), "remains": .whole(remains.count)]
        return Cleanup(probe: probe, sourceId: q.id, target: Self.orphanedFolder, moved: moved,
                          titleRemoved: removed.map(Self.titleId), remains: remains, failure: failure.isEmpty ? nil : failure,
                          message: Message(probe ? "cleanup_dry_run" : "cleanup", values))
    }

    /// Creates the folders of `relative` (without the last part) under `root`.
    /// A symlink in the chain (such as `.orphaned` pointing to a folder
    /// outside the source) is an error: the source's pass does not follow folder links, so
    /// the cleanup must not write outside either (security review server session 24).
    static func folderChain(_ root: String, _ relative: String) throws {
        var p = root
        for part in relative.split(separator: "/").dropLast() {
            p += "/" + part
            if Posix.isLink(p) { throw PosixError.file(p, ELOOP) }
            try Posix.folderCreate(p)
        }
    }

    /// A file is there (again) and has no sidecar next to it: if its sidecar is in `.orphaned/` (same
    /// path, otherwise same name exactly once) and the size matches, it comes back next to the file.
    /// Returns true if one was retrieved.
    @discardableResult
    func sidecarRetrieve(_ o: Place) -> Bool {
        guard SidecarPerFile.existingPath(for: o.fullPath) == nil else { return false }
        for f in Self.orphanedFolders where sidecarRetrieve(o, from: o.sourcePath + "/" + f) { return true }
        return false
    }

    private func sidecarRetrieve(_ o: Place, from folder: String) -> Bool {
        guard !Posix.isLink(folder), Posix.info(folder)?.isDirectory == true else { return false }
        var candidate: String? = folder + "/" + o.path
        if SidecarPerFile.existingPath(for: candidate!) == nil {
            let equal = Self.sidecarsUnder(folder).filter { ($0.split(separator: "/").last.map(String.init) ?? $0) == o.name }
            candidate = equal.count == 1 ? folder + "/" + equal[0] : nil
        }
        guard let k = candidate, let s = try? SidecarPerFile.readFile(for: k) else { return false }
        guard s.file.size == Int64(o.size) else {
            logger.info("\(o.path): sidecar in \(Self.orphanedFolder) has size \(s.file.size), the file \(o.size); stays there")
            return false
        }
        do {
            try Posix.renameItem(SidecarPerFile.existingPath(for: k) ?? SidecarPerFile.path(for: k), SidecarPerFile.path(for: o.fullPath))
            logger.notice("\(o.path) is back: sidecar retrieved from \(Self.orphanedFolder) (\(s.title.count) titles)")
            return true
        } catch {
            logger.warning("\(o.path): sidecar not retrieved from \(Self.orphanedFolder) (\(error))")
            return false
        }
    }

    /// Files (without the sidecar extension) of all sidecars under `folder`, relative.
    static func sidecarsUnder(_ folder: String) -> [String] {
        var r: [String] = []
        func run(_ rel: String) {
            let full = rel.isEmpty ? folder : folder + "/" + rel
            for name in Posix.items(full) {
                let n = rel.isEmpty ? name : rel + "/" + name
                if SidecarPerFile.fileName(of: name) != nil {
                    r.append(SidecarPerFile.fileName(of: n) ?? n)
                } else if Posix.info(folder + "/" + n)?.isDirectory == true, !Posix.isLink(folder + "/" + n) {
                    run(n)
                }
            }
        }
        run("")
        return r
    }
}
