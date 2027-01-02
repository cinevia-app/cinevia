import CineviaProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: Moving disc images (server session 21, job 15 step 1)
//
// If the owner moves or renames a disc image, within a source or into another one, the scan recognizes
// it by size and header checksum (SHA-256 over size, first and last MiB) and moves the
// row in `file` to the new path: ID, variants, title, progress, watchlist and converted
// variants stay, the sidecar moves along. Without this a new title appeared at the new place and the old one
// stayed `disc_image_missing` (offen.md 65 (10)) or vanished together with its progress.
//
// Hard links (same `node`) stay one title as before (Catalog+Double): a move is only recognized for a
// file whose old path is gone; a new link to a file that still exists is not a move.

extension Catalog {
    /// Bytes read at each end for the header checksum.
    static let headerBytes = 1 << 20

    /// SHA-256 over the size (decimal, line end), the first MiB and the last MiB (without overlap;
    /// small files whole). nil if the file is not readable.
    static func headerChecksum(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        let size = Int64(st.st_size)
        var h = SHA256()
        h.update(Array("\(size)\n".utf8))
        func part(_ fromPoint: Int64, _ n: Int) -> Bool {
            guard n > 0 else { return true }
            var buffer = [UInt8](repeating: 0, count: n)
            var read = 0
            while read < n {
                let r = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + read, n - read, off_t(fromPoint) + off_t(read)) }
                if r <= 0 { return false }
                read += r
            }
            h.update(buffer)
            return true
        }
        let front = Int(min(size, Int64(headerBytes)))
        guard part(0, front) else { return nil }
        let backFrom = max(Int64(front), size - Int64(headerBytes))
        guard part(backFrom, Int(size - backFrom)) else { return nil }
        return hex(h.finalize()).lowercased()
    }

    /// A recognized move.
    struct Move: Sendable, Equatable {
        var file: Int64
        var fromSource: String, fromPath: String
        var afterSource: String, afterPath: String
        var size: Int64, changed: Int64, node: String
        var header: String?
        /// `header` (size and header checksum) or `name` (old row without header checksum: size and file name)
        var over: String
        /// Only the sidecar moves along (the old row was a duplicate: a hard link that was copied to another disk)
        var onlySidecar = false
    }

    /// Before the scan: new files (video, disc image) whose size matches a vanished file with
    /// variants get their header checksum; if it matches (or, for old rows without header checksum, the
    /// file name), it is a move. Vanished means: the source of the old row is reachable and
    /// the old path is gone, or the source of the old row is no longer a source (`sources`). Each old row at most once; ambiguous hits do not count.
    func movesSearch(_ read: [(Source, [(path: String, info: Posix.FileInfo)]?)], sources: [Source]? = nil) throws -> [Move] {
        struct Old { var id: Int64; var source: String; var path: String; var header: String?; var doubleFrom: Int64? }
        let newFiles = read.flatMap { q, files in (files ?? []).map { (q, $0) } }
            .filter { ["video", "disc_image"].contains(MediaKind.kind($0.1.path)) && !$0.1.path.hasSuffix(".part") }
        guard !newFiles.isEmpty else { return [] }
        let (known, old) = try db.withLock { () throws -> (Set<String>, [Int64: [Old]]) in
            var known = Set<String>()
            let b = try db.instruction("SELECT source, path FROM file")
            while try b.line() { known.insert(b.text(0) + "\u{0}" + b.text(1)) }
            // Per size of a new file: main files with variants, plus duplicates (header checksum of the main file)
            let sizes = Set(newFiles.filter { !known.contains($0.0.path + "\u{0}" + $0.1.path) }.map { Int64($0.1.info.size) })
            var old: [Int64: [Old]] = [:]
            let s = try db.instruction("""
                SELECT d.id, d.source, d.path, coalesce(d.header, h.header), d.double_from FROM file d
                LEFT JOIN file h ON h.id = d.double_from
                WHERE d.size = ? AND (d.double_from IS NOT NULL OR EXISTS (SELECT 1 FROM variant f WHERE f.place = d.id))
                """)
            for g in sizes {
                s.reset(); s.bindTo(1, g)
                while try s.line() {
                    old[g, default: []].append(Old(id: s.number(0), source: s.text(1), path: s.text(2), header: s.textOrNil(3),
                                                   doubleFrom: s.numberOrNil(4)))
                }
            }
            return (known, old)
        }
        guard !old.isEmpty else { return [] }
        var assign = Set<Int64>()
        var r: [Move] = []
        var reachable: [String: Bool] = [:]
        let configured = sources.map { Set($0.map(\.path)) }
        func method(_ a: Old) -> Bool {
            // The source of the old row no longer exists (replaced by the new disk in the configuration): its
            // rows drop out in this run, so the file has vanished (server session 62)
            if let configured, !configured.contains(a.source) { return true }
            let present = reachable[a.source] ?? (Posix.info(a.source)?.isDirectory == true)
            reachable[a.source] = present
            // not readable is not gone
            let path = a.source + "/" + a.path
            return present && Posix.info(path, episodeLinks: false) == nil && Posix.isAbsent(Posix.statFailure(path))
        }
        for (q, d) in newFiles where !known.contains(q.path + "\u{0}" + d.path) {
            guard let candidates = old[Int64(d.info.size)] else { continue }
            let vanished = candidates.filter { !assign.contains($0.id) && method($0) }
            guard !vanished.isEmpty else { continue }
            let name = d.path.split(separator: "/").last.map(String.init) ?? d.path
            let header = Self.headerChecksum(q.path + "/" + d.path)
            var hit = vanished.filter { $0.header != nil && $0.header == header }
            var over = "header"
            if hit.isEmpty {
                hit = vanished.filter { $0.header == nil && ($0.path.split(separator: "/").last.map(String.init) ?? $0.path) == name }
                over = "name"
            }
            // Main file before duplicate; several main files with the same content: do not guess
            let main = hit.filter { $0.doubleFrom == nil }
            let choice: Old
            if main.count == 1 { choice = main[0] } else if main.isEmpty, let earliest = hit.first { choice = earliest } else {
                if main.count > 1 {
                    logger.info("\(q.name)/\(d.path): \(main.count) vanished files with the same size and header checksum, no move")
                }
                continue
            }
            assign.insert(choice.id)
            r.append(Move(file: choice.id, fromSource: choice.source, fromPath: choice.path, afterSource: q.path, afterPath: d.path,
                           size: Int64(d.info.size), changed: d.info.changed, node: d.info.node, header: header,
                           over: over, onlySidecar: choice.doubleFrom != nil))
        }
        return r
    }

    /// In the scan's transaction: move the old row to the new path (before the loop over
    /// the found files, which then sees it as known). If the tech info matched the old file, it applies
    /// to the new one (same content, only the time can change when copying).
    func movesApply(_ moves: [Move]) throws {
        let u = try db.instruction("""
            UPDATE file SET source = ?1, path = ?2,
                tech_status = CASE WHEN tech_status = (size || '-' || changed) THEN (?3 || '-' || ?4) ELSE tech_status END,
                size = ?3, changed = ?4, node = ?5, header = ?6, missing = NULL
            WHERE id = ?7
            """)
        for z in moves where !z.onlySidecar {
            u.reset()
            u.bindTo(1, z.afterSource); u.bindTo(2, z.afterPath); u.bindTo(3, z.size); u.bindTo(4, z.changed)
            u.bindTo(5, z.node); u.bindTo(6, z.header); u.bindTo(7, z.file)
            try u.done()
        }
    }

    /// After the scan, without lock: take the sidecar along, log, audit `file_moved`, event.
    /// If there is no sidecar at the new place yet, the old one is moved there; then the server rewrites
    /// it for the titles (paths). If one stays at the old place (another disk, or there already was
    /// one at the new place), it goes to `.orphaned/` of the old source: nothing is deleted.
    func movesComplete(_ moves: [Move]) {
        for z in moves {
            let from = z.fromSource + "/" + z.fromPath, after = z.afterSource + "/" + z.afterPath
            let oldSidecar = SidecarPerFile.existingPath(for: from) ?? SidecarPerFile.path(for: from), newSidecar = SidecarPerFile.path(for: after)
            var sidecar = "no sidecar"
            if sidecarsOn, Posix.info(oldSidecar)?.isFile == true {
                if Posix.info(newSidecar) == nil, (try? Posix.renameItem(oldSidecar, newSidecar)) != nil {
                    sidecar = "sidecar taken along"
                } else if Posix.info(newSidecar) == nil, let b = Posix.readFile(oldSidecar, atMost: 1 << 20),
                          (try? Posix.writeAtomic(newSidecar, b, like: after)) != nil {
                    sidecar = "sidecar copied"
                } else {
                    sidecar = "sidecar already at the target"
                }
                if Posix.info(oldSidecar) != nil {
                    let store = SidecarPerFile.path(for: z.fromSource + "/" + Self.orphanedFolder + "/" + z.fromPath)
                    if Posix.info(store) == nil, (try? Self.folderChain(z.fromSource, Self.orphanedFolder + "/" + z.fromPath)) != nil,
                       (try? Posix.renameItem(oldSidecar, store)) != nil {
                        sidecar += ", old one to \(Self.orphanedFolder)"
                    } else {
                        sidecar += ", old one stays in place"
                    }
                }
            }
            if Posix.info(oldSidecar) == nil {
                db.withLock { orphanedSidecars[z.fromSource] = orphanedSidecars[z.fromSource]?.filter { $0 != z.fromPath } }
            }
            let shortFrom = (sourceName(z.fromSource) ?? z.fromSource) + "/" + z.fromPath
            let shortAfter = (sourceName(z.afterSource) ?? z.afterSource) + "/" + z.afterPath
            let like = z.over == "header" ? "size and header checksum" : "size and name"
            if z.onlySidecar {
                logger.notice("\(shortFrom) -> \(shortAfter): link copied to another disk (\(like)), \(sidecar)")
                audit?.writeFile("file_moved", from: "server", target: nil, "\(shortFrom) -> \(shortAfter) (\(like), duplicate, \(sidecar))")
                continue
            }
            let title = (try? db.withLock { () throws -> [Int64] in
                var r: [Int64] = []
                let s = try db.instruction("SELECT DISTINCT title FROM variant WHERE place = ? ORDER BY title")
                s.bindTo(1, z.file)
                while try s.line() { r.append(s.number(0)) }
                return r
            }) ?? []
            for t in title { sidecarsWrite(title: t) }
            let ids = title.map(Self.titleId).joined(separator: ",")
            logger.notice("\(shortFrom) -> \(shortAfter): moved (\(like)), titles \(ids.isEmpty ? "-" : ids) stay, \(sidecar)")
            audit?.writeFile("file_moved", from: "server", target: ids.isEmpty ? Self.placeId(z.file) : ids,
                             "\(shortFrom) -> \(shortAfter) (\(like), \(sidecar))")
            for t in title { events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(t))]) }
        }
    }

    /// Name of the source for a path (for log and audit).
    func sourceName(_ path: String) -> String? { db.withLock { sources.first { $0.path == path }?.name } }

    /// After reading the tech info: header checksums for files that have none yet (new, changed, or from
    /// before server session 21). Reads 2 MiB per file; throttled during a stream like
    /// reading the tech info. Returns the number of newly computed ones.
    func headerChecksumsBackfill() async throws -> Int {
        let open = try db.withLock {
            try places("""
                SELECT id, source, path, size, changed FROM file
                WHERE header IS NULL AND double_from IS NULL AND missing IS NULL ORDER BY source, path
                """, nil).filter { ["video", "disc_image"].contains(MediaKind.kind($0.path)) && !$0.path.hasSuffix(".part") }
        }
        var n = 0
        let u = "UPDATE file SET header = ? WHERE id = ? AND size = ? AND changed = ?"
        for o in open {
            guard let i = Posix.info(o.fullPath), i.size == o.size, i.changed == o.changed,
                  Posix.now - i.changed >= 60 || secondLookSeconds == 0 else { continue }
            // on a low-priority thread if the throttle has some (Background.swift)
            let path = o.fullPath
            let sum: String?? = if let b = readThrottle { try? await b.inBackground { Self.headerChecksum(path) } } else { Self.headerChecksum(path) }
            guard let k = sum ?? nil else { continue }
            try db.withLock {
                let s = try db.instruction(u)
                s.bindTo(1, k); s.bindTo(2, o.id); s.bindTo(3, Int64(o.size)); s.bindTo(4, o.changed)
                try s.done()
            }
            n += 1
            // One access each at the front and the back (ReadThrottle.swift)
            let front = Int(min(o.size, UInt64(Self.headerBytes)))
            await readThrottle?.read(front, .headerChecksum)
            await readThrottle?.read(Int(o.size) - front > 0 ? min(Int(o.size) - front, Self.headerBytes) : 0, .headerChecksum)
        }
        if n > 0 { logger.info("Header checksums computed for \(n) files (move detection)") }
        return n
    }
}
