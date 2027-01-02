import CineviaProtocol

/// Remember and report links in the sources (server session 62, job 56 item 2; rules in LinkRule.swift).
extension Catalog {
    static let linkedMeta = "linked"

    /// On opening: the links of the last read from `meta`, so that files behind followed links are served before the
    /// first read and the observer knows the linked folders.
    func linkedLoad() {
        guard let text = try? db.meta(Self.linkedMeta),
              let v = try? Self.fromJSON([String: [Linked]].self, text) else { return }
        db.withLock { linked = v }
    }

    /// After the pass over the sources: remember the links found per source (nil: source not reachable, its status
    /// stays), for a subfolder replace only those in it. Writes `meta` and the log only if something
    /// changed (a run without changes writes nothing, server session 42).
    func linksRemember(_ discoveries: [(Source, [Linked]?)], subfolder: String?, all: [Source]? = nil) throws {
        let (old, new) = db.withLock { () -> ([String: [Linked]], [String: [Linked]]) in
            let old = linked
            var new = old
            for (q, links) in discoveries {
                guard let links else { continue }
                if let u = subfolder {
                    new[q.path] = ((old[q.path] ?? []).filter { !Self.liesUnder($0.path, u) } + links).sorted { $0.path < $1.path }
                } else {
                    new[q.path] = links.sorted { $0.path < $1.path }
                }
                if new[q.path]?.isEmpty == true { new[q.path] = nil }
            }
            // Sources that no longer exist (only known on a full run)
            if let all { for k in new.keys where !all.contains(where: { $0.path == k }) { new[k] = nil } }
            linked = new
            if old != new { titleMemory = nil }   // availability of the titles behind a link
            return (old, new)
        }
        guard old != new else { return }
        let json = try Self.json(new)
        try db.withLock {
            let s = try db.instruction("INSERT OR REPLACE INTO meta VALUES (?, ?)")
            s.bindTo(1, Self.linkedMeta); s.bindTo(2, json)
            try s.done()
        }
        for (q, links) in discoveries {
            guard links != nil else { continue }
            let before = Set((old[q.path] ?? []).map { "\($0.path)|\($0.target)|\($0.reason?.rawValue ?? "")" })
            let fresh = (new[q.path] ?? []).filter { !before.contains("\($0.path)|\($0.target)|\($0.reason?.rawValue ?? "")") }
            let followed = fresh.filter { $0.reason == nil }
            if !followed.isEmpty {
                logger.notice("Source \(q.name): followed \(followed.count) links: \(followed.prefix(5).map { "\($0.path) -> \($0.target)" }.joined(separator: ", "))\(followed.count > 5 ? ", ..." : "")")
            }
            for (reason, l) in Dictionary(grouping: fresh.filter { $0.reason != nil }, by: { $0.reason! }).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                logger.warning("Source \(q.name): \(l.count) links not followed (\(Self.linkReasonText(reason))): \(l.prefix(5).map { "\($0.path) -> \($0.target)" }.joined(separator: ", "))\(l.count > 5 ? ", ..." : "")")
            }
        }
    }

    static func linkReasonText(_ g: LinkRule.Reason) -> String {
        switch g {
        case .outside: "target outside the sources, linksAfterOutside is off"
        case .locked: "target is the data folder or a system folder"
        case .foreignOwner: "link belongs neither to root nor to the server nor to the owner of the source"
        case .loop: "loop"
        case .targetMissing: "target missing; files behind it stay in the catalog"
        }
    }

    /// Full paths of the folder links the last read followed (for observer, content, scan).
    var followedFolder: Set<String> {
        Set(db.withLock { linked }.flatMap { q, links in links.filter { $0.folder && $0.reason == nil }.map { q + "/" + $0.path } })
    }

    /// Does the file `path` (relative) of the source `source` lie behind a link whose target was missing at the last
    /// read, or in a folder that scan could not look into (Catalog+Kept)? Without lock (caller holds it or only reads).
    func behindLinkWithoutTarget(source: String, path: String) -> Bool {
        (linked[source] ?? []).contains { $0.reason == .targetMissing && path != $0.path && Self.liesUnder(path, $0.path) }
            || inKeptFolder(source: source, path: path)
    }

    /// Is the file's source there, and, if the file lies behind a folder link, its target too (checked
    /// now, not the status of the last read)? Otherwise delivery answers 503
    /// `source_unreachable` instead of 404: the disk behind the link is just not mounted right now.
    func sourceReachable(_ o: Place) -> Bool {
        guard Posix.info(o.sourcePath)?.isDirectory == true, !sourceAway(o.sourcePath) else { return false }
        if Posix.info(o.fullPath) == nil {
            // A disk that went away since the last scan leaves an empty folder; in a kept folder the file is only not there now
            if Posix.nothingVisible(Posix.items(o.sourcePath)) || db.withLock({ inKeptFolder(source: o.sourcePath, path: o.path) }) { return false }
        }
        let l = db.withLock { linked[o.sourcePath] } ?? []
        return !l.contains { $0.folder && o.path != $0.path && Self.liesUnder(o.path, $0.path) && Posix.info(o.sourcePath + "/" + $0.path) == nil }
    }

    /// `Source.links` for `GET /sources`: `target` only with `withTarget` (like `root`).
    func linksInfo(_ q: Source, withTarget: Bool) -> [SourceLink]? {
        let l = db.withLock { linked[q.path] } ?? []
        guard !l.isEmpty else { return nil }
        return l.map { SourceLink(path: $0.path, target: withTarget ? $0.target : nil, kind: $0.folder ? .folder : .file, tracked: $0.reason == nil,
                                 reason: ($0.reason?.rawValue).map(SourceLinkReason.init(rawValue:))) }
    }
}
