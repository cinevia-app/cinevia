import CineviaProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: Catching up on sidecars and unreadable files (server session 65, run 59)
//
// On the Pi the first start ran under systemd before the service user was in the sources' group: 364 sidecars did
// not reach the disk ("Permission denied"), and after the group was added the server did not write them again.
// Since then the catalog remembers the titles whose sidecar failed and tries again after every full read
// (without warning again per file). Rewriting all sidecars once is deliberately not built: next to
// a wrong double (Catalog+Double) that would write the foreign titles next to the foreign file, i.e. exactly the state
// the repair is meant to resolve. What failed before this version only comes with the next change of the title.
//
// In the same run 143 disc images were not readable for the service user (0600 of another user). Reading
// did not notice it because it already knew the tech; only stream and HLS failed with 500. After every full
// read the server therefore checks read permission for every existing file (`access`, reads nothing), reports the
// count per source in `GET /sources` (`unreadable`) and writes a warning to the log on a change.

extension Catalog {
    static let sidecarOpenMeta = "sidecar_open"

    /// Remembers whether a title's sidecar is written (from `sidecarsWrite`).
    func sidecarResult(title n: Int64, failed: Bool) {
        db.withLock {
            if sidecarOpen == nil { sidecarOpen = Self.sidecarOpenRead(db) }
            if failed { sidecarOpen?.insert(n) } else { sidecarOpen?.remove(n) }
        }
    }

    /// Without lock (caller holds it).
    private static func sidecarOpenRead(_ db: Database) -> Set<Int64> {
        guard let s = try? db.instruction("SELECT value FROM meta WHERE key = ?") else { return [] }
        s.bindTo(1, sidecarOpenMeta)
        guard (try? s.line()) == true, let l = try? fromJSON([Int64].self, s.text(0)) else { return [] }
        return Set(l)
    }

    /// After a full read: write failed sidecars once more, status in `meta`.
    /// Returns (written, titles still open).
    @discardableResult
    func sidecarsCatchUp() -> (written: Int, open: Int) {
        guard sidecarsOn else { return (0, 0) }
        let before: Set<Int64> = db.withLock {
            if sidecarOpen == nil { sidecarOpen = Self.sidecarOpenRead(db) }
            return sidecarOpen ?? []
        }
        var written = 0
        for t in before.sorted() { written += sidecarsWrite(title: t, quiet: true) }
        let after: Set<Int64> = db.withLock { sidecarOpen ?? [] }
        let saved = (try? db.meta(Self.sidecarOpenMeta)).flatMap { try? Self.fromJSON([Int64].self, $0) }.map(Set.init) ?? []
        if after != saved {
            do {
                try db.withLock {
                    let s = try db.instruction("INSERT OR REPLACE INTO meta VALUES (?, ?)")
                    s.bindTo(1, Self.sidecarOpenMeta); s.bindTo(2, try Self.json(after.sorted()))
                    try s.done()
                }
            } catch {
                logger.warning("Sidecars: open titles not saved: \(error)")
            }
        }
        if !before.isEmpty, before != after {
            logger.info("Sidecars caught up: \(written) written, \(after.count) titles still not writable")
        }
        return (written, after.count)
    }

    /// After a full read: existing files per reachable source that the server is not allowed to read.
    func readabilityCheck(_ sources: [Source]) {
        let reachable = reachability()
        var new: [String: [String]] = [:]
        for q in sources where reachable[q.path] == true {
            let paths: [String] = (try? db.withLock { () throws -> [String] in
                var r: [String] = []
                let s = try db.instruction("SELECT path FROM file WHERE source = ? AND missing IS NULL ORDER BY path")
                s.bindTo(1, q.path)
                while try s.line() { r.append(s.text(0)) }
                return r
            }) ?? []
            let method = paths.filter { access(q.path + "/" + $0, R_OK) != 0 && errno == EACCES }
            if !method.isEmpty { new[q.path] = method }
        }
        let old: [String: [String]] = db.withLock { let a = unreadable; unreadable = new; return a }
        for q in sources where old[q.path] != new[q.path] {
            if let l = new[q.path] {
                logger.warning("Source \(q.name): \(l.count) files not readable for the server (read permission missing): \(l.prefix(3).joined(separator: ", "))\(l.count > 3 ? ", ..." : ""); stream and HLS fail there, remedy in docs/operations.md (permissions of the sources)")
            } else if old[q.path] != nil {
                logger.notice("Source \(q.name): all files readable again")
            }
        }
    }
}
