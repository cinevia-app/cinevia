#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Symbolic links in the sources (server session 62, job 56 item 2).
///
/// Background: the owner moved 25 disc-image folders to a second RAID and left links in their place;
/// the server never followed folder links, so the 75 files counted as deleted. Now scanning follows links to
/// folders and files, even when the target lies outside all sources, under these conditions
/// (SECURITY.md "Files"):
///
/// - Target inside a source: always (as before for file links).
/// - Target outside: only with `afterOutside` (configuration `linksAfterOutside`, default on), never into the
///   data directory (keys, token database) or a system folder, and only if the link belongs to root, the
///   server's user or the owner of the source folder. Someone who writes into the source only through a share
///   as another user cannot lead the server out of the source this way.
/// - No loops: a folder link whose target is the folder itself or one above it is not followed.
///
/// Only what lies in a source or in a target followed during scanning is served
/// (`Catalog.allowedRoots`, checked on the open file descriptor): a link swapped after scanning
/// takes effect only after the next scan, and then under the same rules.
struct LinkRule: Sendable {
    /// Why a link is not followed (`SourceLink.reason` in `GET /sources`).
    enum Reason: String, Sendable, Codable, Equatable {
        /// Target outside all sources and `linksAfterOutside` is off.
        case outside
        /// Target is the data directory or a system folder, or lies inside one.
        case locked
        /// The link belongs neither to root nor to the server's user nor to the owner of the source folder.
        case foreignOwner = "foreign_owner"
        /// Target is the folder itself or one above it.
        case loop
        /// The target does not exist (right now): disk not mounted, folder deleted.
        case targetMissing = "target_missing"
    }

    /// The sources without links (`realpath`).
    var roots: [String]
    /// Folders no link may ever lead into (without links): the data directory.
    var locked: [String] = []
    /// Follow links out of the sources (configuration `linksAfterOutside`).
    var afterOutside = true

    /// nil: the link `link` (full path) with the target `real` (without links) in the source `source` may be followed.
    func check(link: String, real: String, source: String) -> Reason? {
        if Posix.liesWithin(real, roots) { return nil }
        guard afterOutside else { return .outside }
        if Self.systemFolder(real) || locked.contains(where: { SourceManagement.liesIn(real, $0) || SourceManagement.liesIn($0, real) }) {
            return .locked
        }
        var l = stat(), q = stat()
        guard lstat(link, &l) == 0 else { return .targetMissing }
        let ownerSource: UInt32? = stat(source, &q) == 0 ? UInt32(q.st_uid) : nil
        return Self.ownerAllowed(link: UInt32(l.st_uid), server: UInt32(geteuid()), source: ownerSource) ? nil : .foreignOwner
    }

    /// Who a link out of the sources may belong to: root, the server's user or the owner of the
    /// source folder (whoever set up the library), not just anyone who may write into the source.
    static func ownerAllowed(link: UInt32, server: UInt32, source: UInt32?) -> Bool {
        link == 0 || link == server || link == source
    }

    /// `/`, a system folder or something inside one (the same list as for sources from `POST /sources`).
    static func systemFolder(_ real: String) -> Bool {
        SourceManagement.systemFolderExact.contains(real) || SourceManagement.systemFolder.contains { SourceManagement.liesIn(real, $0) }
    }
}

/// A link in a source as the last scan saw it: folder links always, file links only if they lead out of
/// the sources or were not followed (links into another source are the normal case of a
/// library with descriptive names and appear as storage locations on the title).
struct Linked: Sendable, Codable, Equatable {
    /// Path of the link relative to the source.
    var path: String
    /// Target without links; for `target_missing` the text of the link.
    var target: String
    var folder: Bool
    /// nil: followed.
    var reason: LinkRule.Reason?
}

extension Posix {
    /// Text of a link (`readlink`), nil if `path` is not one.
    static func linkTarget(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: 4097)
        let n = readlink(path, &buffer, 4096)
        guard n > 0 else { return nil }
        buffer[n] = 0
        return String(cString: buffer)
    }
}
