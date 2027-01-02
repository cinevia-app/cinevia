#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol
import NIOConcurrencyHelpers

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Sources at runtime (server session 31, setup in the browser): those from the configuration stay
/// fixed, plus folders from `POST /sources`, remembered in `<data>/sources.json`. Every change
/// reports `onChange` with the new list (set the catalog, trigger an ingest).
final class SourceManagement: Sendable {
    enum Problem: Error, Equatable {
        /// Field `path` invalid: message for `field_invalid`.
        case field(Message)
        /// Already a source, lies inside one or contains one (409 `source_overlap`).
        case overlap(path: String, source: String)
        /// From the configuration (409 `source_fixed`).
        case fixed(String)
        case unknown(String)
    }

    struct Status: Sendable {
        var configured: [String]
        var api: [String]
        var all: [String] { configured + api.filter { !configured.contains($0) } }
    }

    static let filename = "sources.json"
    let file: String
    private let snapshot: NIOLockedValueBox<Status>
    /// `sources.json` is there but not readable; until the next change it stays as it is.
    let damaged: Bool
    private let changedBox = NIOLockedValueBox<Callback<@Sendable ([Catalog.Source], _ new: String?) -> Void>?>(nil)

    /// Folders that may neither be a source nor contain one (links resolved): the data directory (keys,
    /// token database). In addition `/` and the system folders in `systemFolder` apply (SECURITY.md "Files").
    let locked: [String]
    static let systemFolder = ["/proc", "/sys", "/dev", "/run", "/etc", "/boot", "/root", "/usr", "/bin", "/sbin", "/lib", "/private/etc", "/System"]
    /// Only exactly these (a source may lie below them, e.g. `/var/lib/media`).
    static let systemFolderExact = ["/", "/var", "/var/lib", "/private", "/private/var", "/home", "/Users", "/mnt", "/media"]

    init(configured: [String], dataDirectory: String) {
        file = dataDirectory + "/" + Self.filename
        locked = [Posix.realPath(dataDirectory) ?? Posix.absolute(dataDirectory)]
        let read = Self.load(file)
        damaged = read == nil
        snapshot = NIOLockedValueBox(Status(configured: configured, api: read ?? []))
    }

    /// After a damaged `sources.json`: the sources whose files the catalog knows count again, otherwise the next ingest would
    /// remove their titles. Returns the recovered paths; the file is only written at the next change (`save`).
    @discardableResult
    func recover(_ known: [String]) -> [String] {
        guard damaged else { return [] }
        return snapshot.withLockedValue { s in
            let new = known.filter { k in k.hasPrefix("/") && !locked(k) && !s.all.contains { Self.liesIn(k, $0) || Self.liesIn($0, k) } }
            s.api += new
            return new
        }
    }

    /// Called after every change with all sources and the added or removed path.
    func onChange(_ f: @escaping @Sendable ([Catalog.Source], _ path: String?) -> Void) {
        changedBox.withLockedValue { $0 = Callback(f) }
    }

    var paths: [String] { snapshot.withLockedValue { $0.all } }
    var sources: [Catalog.Source] { Catalog.sources(off: paths) }
    /// From `POST /sources` (in `sources.json`), therefore removable.
    func removable(_ path: String) -> Bool { snapshot.withLockedValue { !$0.configured.contains(path) && $0.api.contains(path) } }

    /// Does `path` lie in a source (or is it one)?
    func isSource(_ path: String) -> Bool {
        paths.contains { Self.liesIn(path, $0) }
    }

    static func liesIn(_ path: String, _ folder: String) -> Bool {
        path == folder || folder == "/" || path.hasPrefix(folder + "/")
    }

    /// Checks and remembers the folder; returns the new source.
    func add(_ input: String) throws(Problem) -> Catalog.Source {
        let raw = input.withoutBorder(" ")
        guard raw.hasPrefix("/"), !raw.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else {
            throw .field(Message("path_absolute"))
        }
        let path = Posix.absolute(raw)
        guard Posix.info(path)?.isDirectory == true else { throw .field(Message("no_folder", ["path": .text(path)])) }
        guard access(path, R_OK | X_OK) == 0 else { throw .field(Message("unreadable", ["path": .text(path)])) }
        guard !locked(path) else { throw .field(Message("source_locked", ["path": .text(path)])) }
        let result: Result<[Catalog.Source], Problem> = snapshot.withLockedValue { s in
            let all = Catalog.sources(off: s.all)
            if let q = all.first(where: { Self.liesIn(path, $0.path) || Self.liesIn($0.path, path) }) {
                return .failure(.overlap(path: path, source: q.id))
            }
            var new = s
            new.api.append(path)
            do { try save(new.api) } catch { return .failure(.field(Message("unreadable", ["path": .text(file)]))) }
            s = new
            return .success(Catalog.sources(off: new.all))
        }
        let all = try result.get()
        changedBox.withLockedValue { $0 }?.call(all, path)
        return all.first { $0.path == path }!
    }

    /// `/`, a system folder (or one inside it), or a folder that contains the data directory or lies inside it;
    /// resolved through links. With such a source, links to keys and the token database would be "in a source".
    func locked(_ path: String) -> Bool {
        let real = Posix.realPath(path) ?? path
        if Self.systemFolderExact.contains(real) || Self.systemFolder.contains(where: { Self.liesIn(real, $0) }) { return true }
        return locked.contains { Self.liesIn(real, $0) || Self.liesIn($0, real) }
    }

    /// Forgets a source that was added with `add`.
    func removeItem(id: String) throws(Problem) -> Catalog.Source {
        let result: Result<(Catalog.Source, [Catalog.Source]), Problem> = snapshot.withLockedValue { s in
            guard let q = Catalog.sources(off: s.all).first(where: { $0.id == id }) else { return .failure(.unknown(id)) }
            guard !s.configured.contains(q.path) else { return .failure(.fixed(id)) }
            var new = s
            new.api.removeAll { $0 == q.path }
            do { try save(new.api) } catch { return .failure(.field(Message("unreadable", ["path": .text(file)]))) }
            s = new
            return .success((q, Catalog.sources(off: new.all)))
        }
        let (q, all) = try result.get()
        changedBox.withLockedValue { $0 }?.call(all, q.path)
        return q
    }

    private struct File: Codable { var sources: [String] }

    static func readFile(_ path: String) -> [String] { load(path) ?? [] }

    /// Empty without a file, nil if it is there but cannot be read (cut off, no permission).
    static func load(_ path: String) -> [String]? {
        let path = LegacyV1.readPath(path)
        guard let b = Posix.readFile(path, atMost: 1 << 20), let d = try? JSONDecoder().decode(File.self, from: LegacyV1.camelData(Data(b))) else {
            return Posix.isAbsent(Posix.statFailure(path)) ? [] : nil
        }
        return d.sources.filter { $0.hasPrefix("/") }.map(Posix.absolute)
    }

    /// Keeps a damaged file as `sources.json.damaged` before it is replaced for the first time.
    private func save(_ sources: [String]) throws {
        if damaged, Self.load(file) == nil {
            // A copy, so that there is never no file at all: that would mean "no sources"
            let old = LegacyV1.readPath(file), copy = file + ".damaged"
            if let b = Posix.readFile(old, atMost: 16 << 20) { try Posix.writeAtomic(copy, b) }
            else if rename(old, copy) != 0 { throw PosixError.file(old, errno) }
        }
        try Self.writeFile(file, sources)
    }

    static func writeFile(_ path: String, _ sources: [String]) throws {
        let e = JSONEncoder()
        // readable for whoever opens the file: paths without \/
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try Posix.writeAtomic(path, Array(try e.encode(File(sources: sources))))
    }
}
