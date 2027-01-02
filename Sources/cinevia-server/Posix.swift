import CineviaProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch

/// Thin POSIX layer: file info, directory walk, host name, home directory.
/// Deliberately without Foundation, so that the static binary stays small.
enum Posix {
    /// Ends the process (in a `ParsableCommand`, `exit` means the ArgumentParser method).
    static func end(_ status: Int32) -> Never { exit(status) }

    /// Catches SIGTERM and SIGINT: `cleanup` runs (blocking), then `exit(0)`.
    static func onEndSignal(_ cleanup: @escaping @Sendable (Int32) -> Void) -> [DispatchSourceSignal] {
        [SIGTERM, SIGINT].map { s in
            signal(s, SIG_IGN)
            let q = DispatchSource.makeSignalSource(signal: s, queue: .global())
            q.setEventHandler {
                cleanup(s)
                exit(0)
            }
            q.resume()
            return q
        }
    }

    struct FileInfo: Sendable, Equatable {
        var size: UInt64
        /// Unix seconds of the last modification.
        var changed: Int64
        var isDirectory: Bool
        var isFile: Bool
        /// Device and inode (`dev:ino`): equal for hard links and for symlinks to the same file.
        var node: String = ""
    }

    /// Free bytes for non-root users on the file system of `path` (statvfs); nil on error.
    @Sendable static func freeSpace(_ path: String) -> Int64? {
        var s = statvfs()
        guard statvfs(path, &s) == 0 else { return nil }
        return Int64(s.f_bavail) * Int64(s.f_frsize)
    }

    static func info(_ path: String, episodeLinks: Bool = true) -> FileInfo? {
        var st = stat()
        let r = episodeLinks ? stat(path, &st) : lstat(path, &st)
        guard r == 0 else { return nil }
        return info(st)
    }

    static func info(_ st: stat) -> FileInfo {
        #if canImport(Darwin)
        let mtime = Int64(st.st_mtimespec.tv_sec)
        #else
        let mtime = Int64(st.st_mtim.tv_sec)
        #endif
        let kind = st.st_mode & S_IFMT
        return FileInfo(size: UInt64(st.st_size), changed: mtime,
                         isDirectory: kind == S_IFDIR, isFile: kind == S_IFREG, node: "\(st.st_dev):\(st.st_ino)")
    }

    /// Unix seconds of the last status change (`ctime`): when the file arrived at its place (installation; `dpkg`
    /// keeps the `mtime` from the package, but not the `ctime`).
    static func statusChanged(_ path: String) -> Int64? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        #if canImport(Darwin)
        return Int64(st.st_ctimespec.tv_sec)
        #else
        return Int64(st.st_ctim.tv_sec)
        #endif
    }

    /// `stat` (following links); nil on error.
    static func fileStatus(_ path: String) -> stat? {
        var st = stat()
        return stat(path, &st) == 0 ? st : nil
    }

    static func isLink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFLNK
    }

    /// Path without links (`realpath`); nil if it does not exist.
    static func realPath(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    /// Does `real` (without links) lie within one of the `roots` (also without links)?
    static func liesWithin(_ real: String, _ roots: [String]) -> Bool {
        roots.contains { w in w == "/" || real == w || real.hasPrefix(w + "/") }
    }

    /// Where the open file really lies (Linux: `/proc/self/fd`, macOS: `F_GETPATH`); nil if unknown.
    /// Checks after the `open`, without a window between check and open (link swapped after ingest).
    static func path(fd: CInt) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        return String(cString: buffer)
        #else
        var buffer = [CChar](repeating: 0, count: 4097)
        let n = readlink("/proc/self/fd/\(fd)", &buffer, 4096)
        guard n > 0 else { return nil }
        buffer[n] = 0
        return String(cString: buffer)
        #endif
    }

    /// Opens a media file (read-only) and checks that it really lies within one of the `roots`: a link in
    /// a source that points to a foreign file (data directory, keys) after ingest is
    /// not served (`EACCES`). `roots` without links (`realPath`); empty: no check.
    static func openWithin(_ path: String, _ roots: [String]) -> (fd: CInt, failure: CInt) {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return (-1, errno) }
        guard !roots.isEmpty else { return (fd, 0) }
        guard let real = Posix.path(fd: fd), liesWithin(real, roots) else {
            close(fd)
            return (-1, EACCES)
        }
        return (fd, 0)
    }

    /// Names in a directory, without "." and ".."; empty if it cannot be read (`list` tells the difference).
    static func items(_ path: String) -> [String] { list(path).names }

    /// Like `items`, plus the `errno` of `opendir` or `readdir` (0: read completely; otherwise `names` is incomplete).
    static func list(_ path: String) -> (names: [String], failure: CInt) {
        guard let d = opendir(path) else { return ([], errno) }
        defer { closedir(d) }
        var names: [String] = []
        var failure: CInt = 0
        while true {
            errno = 0   // `readdir` returns NULL at the end and on an error
            guard let e = readdir(d) else { failure = errno; break }
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return (names.sorted(), failure)
    }

    /// Does this `errno` say that there is nothing at the path? Everything else (permissions, read error, network
    /// drive gone) says nothing about whether the file still exists.
    static func isAbsent(_ failure: CInt) -> Bool { [ENOENT, ENOTDIR, ELOOP].contains(failure) }

    /// `errno` of `stat` (following links), 0 if it works.
    static func statFailure(_ path: String) -> CInt {
        var st = stat()
        return stat(path, &st) == 0 ? 0 : errno
    }

    /// Is a file system mounted at `path` (followed through links)? The folder then lies on another device than its parent.
    static func isMount(_ path: String) -> Bool {
        realPath(path).map(isMount(real:)) ?? false
    }

    static func isMount(real: String) -> Bool {
        guard real != "/", let i = real.lastIndex(of: "/"),
              let a = fileStatus(real), let b = fileStatus(i == real.startIndex ? "/" : String(real[..<i])) else { return false }
        return a.st_dev != b.st_dev
    }

    /// Nothing in these names that somebody put there: hidden items and what the file system creates itself do not count.
    static func nothingVisible(_ names: [String]) -> Bool {
        names.allSatisfy { $0.hasPrefix(".") || ["lost+found", "System Volume Information", "$RECYCLE.BIN"].contains($0) }
    }

    /// All regular files under `root`, paths relative. Hidden items (".") and
    /// directory links are skipped (no loops), file links are followed.
    static func files(under root: String) -> [(path: String, info: FileInfo)] { filesAndOrphaned(under: root).files }

    /// Like `files(under:)`, plus the paths (relative, without the sidecar extension) whose sidecar lies in the folder
    /// but not the file itself (moved or deleted; server session 19).
    static func filesAndOrphaned(under root: String) -> (files: [(path: String, info: FileInfo)], orphaned: [String]) {
        let r = pass(under: root, rule: nil, source: root)
        return (r.files, r.orphaned)
    }

    /// Walk of a source (or of a subfolder `root` in it). Without `rule` like `files(under:)`: folder links
    /// skipped, file links followed. With `rule` (LinkRule.swift) it follows links to folders and files if
    /// the rule allows it, and lists in `links` every folder link as well as the file links that lead out of the
    /// sources or were not followed (paths relative to `root`). Loops: a folder link whose target is
    /// the folder itself or one above it (on the path the walk came along) is not followed.
    static func pass(under root: String, rule: LinkRule?, source: String) -> Pass {
        var result: [(path: String, info: FileInfo)] = []
        var unreadable: [String] = [], empty: [String] = [], mounts: [String] = []
        var orphaned: [String] = []
        var links: [Linked] = []
        /// `realHere`: the folder without links; `chain`: the folders without links through which the walk came
        /// at each followed link (including the root).
        func run(_ rel: String, _ realHere: String, _ chain: [String]) {
            let full = rel.isEmpty ? root : root + "/" + rel
            let (all, failure) = list(full)
            guard failure == 0 || isAbsent(failure) else { unreadable.append(rel); return }
            // The root and the target of a followed link can be mount points whose disk is missing
            if rel.isEmpty || isLink(full), nothingVisible(all) { empty.append(rel) }
            if isMount(real: realHere) { mounts.append(rel) }
            let names = Set(all)
            for name in all where !name.hasPrefix(".") {
                guard let file = SidecarPerFile.fileName(of: name) else { continue }
                if !file.isEmpty, !names.contains(file) { orphaned.append(rel.isEmpty ? file : rel + "/" + file) }
            }
            // File links without target in this folder: their sidecar counts as orphaned (the file is missing); inserted after
            // the orphaned ones of this folder, before those of the subfolders
            let spot = orphaned.count
            var withoutTarget: [String] = []
            defer {
                let extra = withoutTarget.filter { n in SidecarPerFile.suffixes.contains { names.contains(n + $0) } }.map { rel.isEmpty ? $0 : rel + "/" + $0 }
                if !extra.isEmpty { orphaned.insert(contentsOf: extra, at: spot) }
            }
            // No hidden items, except the conversions folder in the root of the source.
            for name in all where !name.hasPrefix(".") || (rel.isEmpty && conversionFolders.contains(name)) {
                let r = rel.isEmpty ? name : rel + "/" + name
                let p = root + "/" + r
                let link = isLink(p)
                guard let i = info(p) else {
                    let failure = statFailure(p)
                    if failure != 0, !isAbsent(failure) { unreadable.append(r) }
                    // Link without target (disk not mounted): report it so that the files below stay in the catalog
                    if link, rule != nil {
                        // Whether folder or file cannot be seen without a target: go by the extension
                        let medium = ["video", "disc_image"].contains(MediaKind.kind(name))
                        links.append(Linked(path: r, target: linkTarget(p) ?? "", folder: !medium, reason: .targetMissing))
                        if medium { withoutTarget.append(name) }
                    }
                    continue
                }
                // Sidecars and half-uploaded results are not catalog files.
                let counts = i.isFile && SidecarPerFile.fileName(of: name) == nil && !name.hasSuffix(".part")
                guard link else {
                    if i.isDirectory { run(r, realHere + "/" + name, chain) } else if counts { result.append((r, i)) }
                    continue
                }
                guard let rule else {
                    if counts { result.append((r, i)) }
                    continue
                }
                guard i.isDirectory || counts else { continue }
                guard let real = realPath(p) else {
                    links.append(Linked(path: r, target: linkTarget(p) ?? "", folder: i.isDirectory, reason: .targetMissing))
                    continue
                }
                var reason = rule.check(link: p, real: real, source: source)
                if i.isDirectory {
                    if reason == nil, (chain + [realHere]).contains(where: { $0 == real || real == "/" || $0.hasPrefix(real + "/") }) { reason = .loop }
                    links.append(Linked(path: r, target: real, folder: true, reason: reason))
                    if reason == nil { run(r, real, chain + [realHere]) }
                } else {
                    if reason != nil || !liesWithin(real, rule.roots) { links.append(Linked(path: r, target: real, folder: false, reason: reason)) }
                    if reason == nil { result.append((r, i)) }
                }
            }
        }
        let realRoot = realPath(root) ?? root
        run("", realRoot, [])
        return Pass(files: result, orphaned: orphaned, links: links, unreadable: unreadable, empty: empty, mounts: mounts)
    }

    /// Result of `pass`, all paths relative to its root ("" is the root itself).
    struct Pass {
        var files: [(path: String, info: FileInfo)]
        var orphaned: [String]
        var links: [Linked]
        /// Folders and files that exist but could not be looked at (permissions, read error): not "gone".
        var unreadable: [String]
        /// The root and targets of followed links in which nothing visible lies.
        var empty: [String]
        /// Folders on which a file system is mounted.
        var mounts: [String]
    }

    /// Converter results lie here, relative to the root of the source of the original.
    static let conversionFolder = ".conversions"
    /// Conversion folders in the root of a source: the current one and the one older servers wrote.
    static let conversionFolders = [conversionFolder] + LegacyV1.conversionFolders
    /// Is `path` (relative to its source) a converter result in one of the conversion folders?
    static func isConversion(_ path: String) -> Bool { conversionFolders.contains { path.hasPrefix($0 + "/") } }

    /// Whole file, at most `atMost` bytes; nil if not readable or too large.
    /// File as text, with open/read until EOF (for /proc and /sys: there `stat` reports size 0, and Foundation
    /// on Linux reads them wrongly: `String(contentsOfFile:)` throws, `FileManager.contents(atPath:)` returned buffer
    /// leftovers; final probe, server session 83).
    static func text(_ path: String, atMost: Int = 4 << 20) -> String? {
        readFile(path, atMost: atMost).map { String(decoding: $0, as: UTF8.self) }
    }

    static func readFile(_ path: String, atMost: Int) -> [UInt8]? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var r: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, 65536) }
            if n < 0 { return nil }
            if n == 0 { return r }
            r += buffer[0..<n]
            if r.count > atMost { return nil }
        }
    }

    /// Writes `<path>.new` and renames it; permissions 0644.
    /// With `like` (the media file next to it) group and read permissions as there (`permissionsLike`).
    static func writeAtomic(_ path: String, _ b: [UInt8], like: String? = nil) throws {
        let tmp = path + ".new"
        // Never follow a link: next to media files (sidecars) a stranger can create `<file>.new` as a link to a
        // file of the server; O_TRUNC would empty it. So first remove, then create exclusively.
        unlink(tmp)
        var fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        if fd < 0, errno == EEXIST {
            unlink(tmp)
            fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        }
        guard fd >= 0 else { throw PosixError.file(tmp, errno) }
        permissionsLike(fd, like)
        let n = b.withUnsafeBytes { write(fd, $0.baseAddress, b.count) }
        let e = errno
        close(fd)
        guard n == b.count else { unlink(tmp); throw PosixError.file(tmp, e) }
        guard rename(tmp, path) == 0 else { let e = errno; unlink(tmp); throw PosixError.file(path, e) }
        WriteCounter.shared.file(path, bytes: b.count)
    }

    /// Creates `path` anew and writes `b`, never over an existing file or following a link: first `<path>.new`, then
    /// `link` (fails if the name already exists); if the file system cannot do hard links (exFAT, FAT), `rename`
    /// after a check. For files the server puts into a source (`recognize_subtitles`).
    static func writeNew(_ path: String, _ b: [UInt8], like: String? = nil) throws {
        guard info(path, episodeLinks: false) == nil else { throw PosixError.file(path, EEXIST) }
        let tmp = path + ".new"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw PosixError.file(tmp, errno) }
        permissionsLike(fd, like)
        let n = b.withUnsafeBytes { write(fd, $0.baseAddress, b.count) }
        let e = errno
        close(fd)
        guard n == b.count else { unlink(tmp); throw PosixError.file(tmp, e) }
        defer { unlink(tmp) }
        if link(tmp, path) != 0 {
            let e = errno
            guard e != EEXIST, info(path, episodeLinks: false) == nil, rename(tmp, path) == 0 else { throw PosixError.file(path, e) }
        }
        WriteCounter.shared.file(path, bytes: b.count)
    }

    /// Group and read permissions like `like` (media file next to a sidecar or recognized subtitles): under systemd
    /// (`UMask=0027`) they were otherwise created as `cinevia:cinevia 0640`, which the owner of the movies cannot read
    /// (run 60 on the Pi). Only the service may write; the group only if the service is in it. Errors do not count.
    static func permissionsLike(_ fd: Int32, _ like: String?) {
        guard let like else { return }
        var st = stat()
        guard stat(like, &st) == 0 else { return }
        _ = fchown(fd, uid_t.max, st.st_gid)
        _ = fchmod(fd, (st.st_mode & 0o044) | 0o600)
    }

    static func folderCreate(_ path: String, permissions: mode_t = 0o755) throws {
        if info(path)?.isDirectory == true { return }
        guard mkdir(path, permissions) == 0 || errno == EEXIST else { throw PosixError.file(path, errno) }
    }

    /// May this process create a file in `folder`? nil = yes, otherwise errno (EROFS under ProtectSystem,
    /// EACCES from file permissions). The probe file disappears right away.
    static func writeProbe(_ folder: String) -> Int32? {
        let probe = folder + "/.cinevia-write-probe-\(getpid())"
        let fd = open(probe, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return errno }
        close(fd)
        unlink(probe)
        return nil
    }

    static func renameItem(_ from: String, _ after: String) throws {
        guard rename(from, after) == 0 else { throw PosixError.file(after, errno) }
    }

    static func delete(_ path: String) { unlink(path) }

    /// Last component of a path (without NSString, Linux: FoundationEssentials).
    static func filename(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// Folder of a path: `/a/b` -> `/a`, `/a` -> `/`, `a` -> `.`.
    static func parentFolder(_ path: String) -> String {
        var p = Substring(path)
        while p.count > 1, p.hasSuffix("/") { p = p.dropLast() }
        guard let i = p.lastIndex(of: "/") else { return "." }
        return i == p.startIndex ? "/" : String(p[..<i])
    }

    /// Like `delete`, but with an error (a missing file is not one).
    static func deleteCheck(_ path: String) throws {
        guard unlink(path) == 0 || errno == ENOENT else { throw PosixError.file(path, errno) }
    }

    static var homeland: String {
        if let h = getenv("HOME") { return String(cString: h) }
        if let pw = getpwuid(getuid()), let d = pw.pointee.pw_dir { return String(cString: d) }
        return "/tmp"
    }

    static var hostname: String {
        var b = [CChar](repeating: 0, count: 256)
        guard gethostname(&b, b.count) == 0 else { return "server" }
        let n = string(b)
        return n.split(separator: ".").first.map(String.init) ?? n
    }

    /// C string from a buffer up to the first null.
    static func string(_ b: [CChar]) -> String {
        String(decoding: b.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static var isRoot: Bool { getuid() == 0 }

    static func writable(_ path: String) -> Bool { access(path, W_OK) == 0 }

    static var now: Int64 { Int64(time(nil)) }

    /// Absolute path without a trailing slash.
    static func absolute(_ path: String) -> String {
        var p = path
        if p.hasPrefix("~/") { p = homeland + p.dropFirst(1) }
        if !p.hasPrefix("/") {
            var b = [CChar](repeating: 0, count: Int(PATH_MAX))
            if getcwd(&b, b.count) != nil { p = string(b) + "/" + p }
        }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

/// Time formats for HTTP and JSON without Foundation.
enum TimeFormat {
    /// RFC 3339, e.g. 2026-11-08T15:00:00Z
    static func iso(_ seconds: Int64) -> String {
        let (j, mo, t, h, mi, s) = DER.calendar(seconds)
        return "\(z(j, 4))-\(z(mo, 2))-\(z(t, 2))T\(z(h, 2)):\(z(mi, 2)):\(z(s, 2))Z"
    }

    /// IMF-fixdate (RFC 9110 5.6.7), e.g. Sun, 08 Nov 2026 15:00:00 GMT
    static func http(_ seconds: Int64) -> String {
        let (j, mo, t, h, mi, s) = DER.calendar(seconds)
        let days = ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"]
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let day = Int(((seconds / 86400) % 7 + 7) % 7)
        return "\(days[day]), \(z(t, 2)) \(months[mo - 1]) \(j) \(z(h, 2)):\(z(mi, 2)):\(z(s, 2)) GMT"
    }

    /// Parses RFC 3339: `2026-11-08T15:00:00Z`, with fraction and offset (`+01:00`); otherwise nil.
    static func fromISO(_ text: String) -> Int64? {
        let b = Array(text.utf8)
        func digits(_ from: Int, _ n: Int) -> Int? {
            guard from + n <= b.count else { return nil }
            var v = 0
            for c in b[from..<from + n] { guard c >= 0x30, c <= 0x39 else { return nil }; v = v * 10 + Int(c - 0x30) }
            return v
        }
        guard b.count >= 20, b[4] == 0x2D, b[7] == 0x2D, b[10] == 0x54 || b[10] == 0x74, b[13] == 0x3A, b[16] == 0x3A,
              let j = digits(0, 4), let mo = digits(5, 2), let t = digits(8, 2),
              let h = digits(11, 2), let mi = digits(14, 2), let s = digits(17, 2),
              (1...12).contains(mo), (1...31).contains(t), h < 24, mi < 60, s < 61 else { return nil }
        var i = 19
        if b[i] == 0x2E {   // fraction, truncated
            i += 1
            let start = i
            while i < b.count, b[i] >= 0x30, b[i] <= 0x39 { i += 1 }
            guard i > start else { return nil }
        }
        guard i < b.count else { return nil }
        var offset = 0
        if b[i] == 0x5A || b[i] == 0x7A { i += 1 } else {
            guard b[i] == 0x2B || b[i] == 0x2D, b.count == i + 6, b[i + 3] == 0x3A,
                  let vh = digits(i + 1, 2), let vm = digits(i + 4, 2), vh < 24, vm < 60 else { return nil }
            offset = (vh * 3600 + vm * 60) * (b[i] == 0x2B ? 1 : -1)
            i += 6
        }
        guard i == b.count else { return nil }
        // days_from_civil (H. Hinnant)
        let y = mo <= 2 ? j - 1 : j
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (mo > 2 ? mo - 3 : mo + 9) + 2) / 5 + t - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        return Int64(days) * 86400 + Int64(h * 3600 + mi * 60 + min(s, 59)) - Int64(offset)
    }

    static func z(_ v: Int, _ n: Int) -> String {
        let s = String(v)
        return String(repeating: "0", count: max(0, n - s.count)) + s
    }
}

enum PosixError: Error, CustomStringConvertible {
    case file(String, Int32)
    var description: String {
        switch self { case let .file(p, e): "\(p): \(String(cString: strerror(e))) (errno \(e))" }
    }
}
