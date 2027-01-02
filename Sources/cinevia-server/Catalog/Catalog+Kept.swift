import CineviaProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Folders whose files stay in the catalog although a scan did not see them.
///
/// A disk that is not mounted usually leaves its empty mount point behind (`nofail` in fstab, Docker): read as it is,
/// that means "everything deleted", and the titles would go with progress and watchlist. The same applies to a folder the
/// server cannot open. A scan therefore only takes files out of the catalog where it could really look:
///
/// - `empty`: the source (or the target of a followed folder link) had files and is now completely empty. That is also what
///   it looks like when the owner deleted everything; the two cannot be told apart, so the files stay until
///   `POST /sources/{id}/cleanup?kept=1`, until the source is removed, or until there are other files in it.
/// - `not_mounted`: a file system was mounted here at an earlier scan, now there is none, and none of the known
///   files is there. What lies in the folder meanwhile (something wrote into the bare mount point) is not read, otherwise the
///   next scan would take it for the content. Only a comparison with the parent folder; device numbers change on restart.
/// - `unreadable`: the folder or file exists but cannot be looked at (permissions, read error).
///
/// The files are `source_unreachable` like those of a missing source folder.
struct KeptFolder: Sendable, Codable, Equatable {
    enum Reason: String, Sendable, Codable { case notMounted = "not_mounted", empty, unreadable }
    /// Relative to the source; "" is the whole source.
    var path: String
    var reason: Reason
}

/// What the scans remember per source (`meta`, key `kept`).
struct SourceState: Sendable, Codable, Equatable {
    /// Folders with files on which a file system was mounted.
    var mounts: [String] = []
    var kept: [KeptFolder] = []
}

extension Catalog {
    static let keptMeta = "kept"

    /// On opening: the state of the last scan, so that a missing disk is not forgotten on restart.
    func keptLoad() {
        guard let text = try? db.meta(Self.keptMeta), let v = try? Self.fromJSON([String: SourceState].self, text) else { return }
        db.withLock { sourceState = v }
    }

    /// Like `liesUnder`, "" is the source itself.
    static func liesIn(_ path: String, _ folder: String) -> Bool { folder.isEmpty || liesUnder(path, folder) }

    static func full(_ source: String, _ path: String) -> String { path.isEmpty ? source : source + "/" + path }

    /// Which folders of the source this scan must not take for empty (`g`: paths relative to the source). `moves`: files
    /// that were found again elsewhere; they do not keep their old folder.
    func keptSearch(_ q: Source, _ g: Posix.Pass, subfolder: String?, moves: [Move]) throws -> SourceState {
        let old = db.withLock { sourceState[q.path] } ?? SourceState()
        func inScan(_ p: String) -> Bool { subfolder.map { Self.liesIn(p, $0) || Self.liesIn($0, p) } ?? true }
        var candidates = old.mounts.filter { inScan($0) && !Posix.isMount(Self.full(q.path, $0)) }.map { KeptFolder(path: $0, reason: .notMounted) }
        candidates += g.empty.map { KeptFolder(path: $0, reason: .empty) } + g.unreadable.map { KeptFolder(path: $0, reason: .unreadable) }
        var kept = old.kept.filter { !inScan($0.path) }
        if !candidates.isEmpty {
            var known = Set(try db.withLock { try db.texts("SELECT path FROM file WHERE source = ?", q.path) })
            for z in moves where z.fromSource == q.path && !z.onlySidecar { known.remove(z.fromPath) }
            let found = known.intersection(g.files.map(\.path)).union(moves.filter { $0.afterSource == q.path }.map(\.afterPath))
            for c in candidates where !kept.contains(where: { Self.liesIn(c.path, $0.path) }) {
                guard known.contains(where: { Self.liesIn($0, c.path) }) else { continue }
                if c.reason != .unreadable, found.contains(where: { Self.liesIn($0, c.path) }) { continue }
                kept.append(c)
            }
        }
        let mounts = Set(g.mounts.filter { m in g.files.contains { Self.liesIn($0.path, m) } })
            .union(old.mounts.filter { m in !inScan(m) || Posix.isMount(Self.full(q.path, m)) || kept.contains { Self.liesIn(m, $0.path) } })
        return SourceState(mounts: mounts.sorted(), kept: kept.sorted { $0.path < $1.path })
    }

    /// Remember the state (`all`: on a full scan the sources there are) and tell the owner once what is kept and why.
    func keptRemember(_ new: [(Source, SourceState)], all: [Source]? = nil) throws {
        let (old, now) = db.withLock { () -> ([String: SourceState], [String: SourceState]) in
            let old = sourceState
            for (q, s) in new { sourceState[q.path] = s == SourceState() ? nil : s }
            if let all { sourceState = sourceState.filter { k, _ in all.contains { $0.path == k } } }
            if old.mapValues(\.kept) != sourceState.mapValues(\.kept) { titleMemory = nil }   // availability
            return (old, sourceState)
        }
        guard old != now else { return }
        let json = try Self.json(now)
        try db.withLock {
            let s = try db.instruction("INSERT OR REPLACE INTO meta VALUES (?, ?)")
            s.bindTo(1, Self.keptMeta); s.bindTo(2, json)
            try s.done()
        }
        for (q, s) in new {
            let before = old[q.path]?.kept ?? []
            for k in s.kept where !before.contains(k) {
                let place = Self.full(q.path, k.path)
                switch k.reason {
                case .empty: logger.error("Source \(q.name): \(place) had files and is now empty; is the disk connected? Its titles stay, unavailable. If everything was really deleted: Sources, Clean up, or POST /sources/\(q.id)/cleanup?kept=1")
                case .notMounted: logger.error("Source \(q.name): the disk at \(place) is not mounted; its titles stay, unavailable. If it will not come back: Sources, Clean up, or POST /sources/\(q.id)/cleanup?kept=1")
                case .unreadable: logger.error("Source \(q.name): \(place) is not readable for the server (permissions or read error); its titles stay, unavailable (docs/operations.md, permissions of the sources)")
                }
            }
            for k in before where !s.kept.contains(where: { $0.path == k.path }) { logger.notice("Source \(q.name): \(Self.full(q.path, k.path)) is read again") }
        }
    }

    /// Is the whole source kept at the last scan and still not there (checked now, so that it counts again as soon as the
    /// disk is back)?
    func sourceAway(_ path: String) -> Bool {
        guard let k = db.withLock({ sourceState[path] })?.kept.first(where: { $0.path.isEmpty }) else { return false }
        switch k.reason {
        case .notMounted: return !Posix.isMount(path)
        case .empty: return Posix.nothingVisible(Posix.items(path))
        case .unreadable: return Posix.list(path).failure != 0 || access(path, X_OK) != 0
        }
    }

    /// Without lock (caller holds it). Does the file lie in a kept folder below the source?
    func inKeptFolder(source: String, path: String) -> Bool {
        sourceState[source]?.kept.contains { !$0.path.isEmpty && Self.liesUnder(path, $0.path) } ?? false
    }

    /// `Source.kept_folders`: with the number of files; folders without files any more are missing.
    func keptInfo(_ q: Source) throws -> [KeptFiles]? {
        guard let kept = db.withLock({ sourceState[q.path] })?.kept, !kept.isEmpty else { return nil }
        let paths = try db.withLock { try db.texts("SELECT path FROM file WHERE source = ? AND missing IS NULL", q.path) }
        let r = kept.compactMap { k -> KeptFiles? in
            let n = paths.reduce(0) { $0 + (Self.liesIn($1, k.path) ? 1 : 0) }
            return n == 0 ? nil : KeptFiles(path: k.path, reason: KeptFilesReason(rawValue: k.reason.rawValue), files: n)
        }
        return r.isEmpty ? nil : r
    }

    /// `POST /sources/{id}/cleanup?kept=1`: the owner says that an empty or no longer mounted folder is right as it is. Its
    /// files go like deleted ones: variants move to a double elsewhere, otherwise the titles go with progress and watchlist
    /// (into the store, Catalog+Store). Not for unreadable folders: their files exist. With `probe` nothing changes.
    func keptGiveUp(_ q: Source, probe: Bool) throws -> [Int64] {
        struct Preview: Error { var removed: [Int64] }
        let folders = (db.withLock { sourceState[q.path] } ?? SourceState()).kept.filter { $0.reason != .unreadable }.map(\.path)
        guard !folders.isEmpty else { return [] }
        let removed: [Int64]
        do {
            removed = try db.withLock {
                try db.transaction {
                    let s = try db.instruction("SELECT id, path FROM file WHERE source = ?")
                    s.bindTo(1, q.path)
                    var gone = Set<Int64>()
                    while try s.line() {
                        let path = s.text(1)
                        // back in the meantime: stays, the next scan reads it
                        if folders.contains(where: { Self.liesIn(path, $0) }), Posix.isAbsent(Posix.statFailure(q.path + "/" + path)) { gone.insert(s.number(0)) }
                    }
                    let d = try db.instruction("SELECT id FROM file WHERE double_from = ? ORDER BY id")
                    for old in gone.sorted() {
                        d.reset(); d.bindTo(1, old)
                        if let new = try d.allNumbers().first(where: { !gone.contains($0) }) {
                            try db.run("""
                                UPDATE variant SET place = \(new) WHERE place = \(old);
                                UPDATE file SET tech_status = (SELECT tech_status FROM file WHERE id = \(old)), double_from = NULL WHERE id = \(new);
                                UPDATE file SET double_from = \(new) WHERE double_from = \(old)
                                """)
                        }
                        try db.run("DELETE FROM file WHERE id = \(old)")
                    }
                    let r = try afterFilesClear()
                    if probe { throw Preview(removed: r) }
                    return r
                }
            }
        } catch let p as Preview { return p.removed }
        var s = db.withLock { () -> SourceState in titleMemory = nil; return sourceState[q.path] ?? SourceState() }
        s.kept.removeAll { folders.contains($0.path) }
        s.mounts.removeAll { m in folders.contains { Self.liesIn(m, $0) } }
        try keptRemember([(q, s)])
        for t in removed { events?.sendMessage(.titleRemoved, ["title_id": .text(Self.titleId(t))]) }
        return removed
    }
}
