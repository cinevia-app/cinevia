#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
@preconcurrency import Glibc   // stdout/stderr are mutable globals there (Swift 6)
#endif

/// Rename to Cinevia (server session 77, owner 14.12.2026): a server that has no state yet in its default folder
/// (`/var/lib/cinevia` or `~/.cinevia`) takes over the state from the old one on first start (`/var/lib/` or `~/.`
/// plus `LegacyV1.productId`). The package and install.sh already do this as root beforehand (including the user and
/// /etc); this path is for manual starts, Docker volumes and the case that the script could not do it.
///
/// Items are moved one by one with rename(2): only on the same disk, nothing is copied, and it is all
/// or nothing (if one rename fails, the ones already moved go back). Afterwards the old folder contains
/// `Move.hintFile` with the new location. If a running old server holds the lock of the old folder, nothing happens.
enum Move {
    enum Outcome: Equatable {
        /// Nothing to do: no old state, or the new folder already has one.
        case nothing
        case adopted(from: String, items: [String])
        /// There is an old state, but it could not be taken over (reason for the log; nothing changed).
        case notPossible(from: String, reason: String)
    }

    /// Files by which a state can be recognized (like `install-server.sh --data-from`).
    static let statusFiles = ["catalog.sqlite", "access.sqlite"] + LegacyV1.dataFiles.filter { $0.1 == "catalog.sqlite" || $0.1 == "access.sqlite" }.map(\.0)
    static let hintFile = "UMGEZOGEN.txt"   // language-check: german-data (file name on disk in old installations)

    /// Old folder for a default folder, otherwise nil (an explicitly different `--data` never moves).
    static func alterFolder(forValue new: String) -> String? {
        switch new {
        case Configuration.systemDirectory: "/var/lib/" + LegacyV1.productId
        case Configuration.homeDirectory: Posix.homeland + "/." + LegacyV1.productId
        default: nil
        }
    }

    /// For the commands: move into the default folder if it is one. Returns a line for the log.
    static func beforeStart(_ new: String) -> String? {
        let lines = [adoptOld(new)].compactMap { $0 } + LegacyV1.migrateDataFolder(new)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func adoptOld(_ new: String) -> String? {
        guard let old = alterFolder(forValue: new) else { return nil }
        switch adopt(from: old, after: new) {
        case .nothing: return nil
        case let .adopted(from, e):
            return "Move: state taken over from \(from) to \(new) (\(e.count) items; note in \(from)/\(hintFile))"
        case let .notPossible(from, reason):
            return "Move: \(from) holds a state of \(LegacyV1.productId), but it stays there: \(reason). By hand: "
                + "stop the server, move the contents to \(new) (or --data \(from))"
        }
    }

    /// For commands without a logger (token, export, backup ...): move as at start, line on stderr. Throws while a server
    /// before 2.0 runs there: the command would create empty databases under the new names next to the old ones.
    static func report(_ new: String) throws {
        guard !LegacyV1.oldServerRuns(new) else {
            throw Backup.Problem.no("A server before 2.0 is still running with \(new) (lock \(LegacyV1.lockFile)): stop it first, or use its own program")
        }
        if let u = beforeStart(new) { fputs(u + "\n", stderr) }
    }

    static func hasStatus(_ folder: String) -> Bool {
        statusFiles.contains { Posix.info(folder + "/" + $0) != nil }
    }

    static func adopt(from old: String, after new: String) -> Outcome {
        guard old != new, let ia = Posix.info(old, episodeLinks: false), ia.isDirectory, hasStatus(old) else { return .nothing }
        guard !hasStatus(new) else { return .nothing }
        if Posix.info(new) == nil {
            guard mkdir(new, 0o750) == 0 else { return .notPossible(from: old, reason: "\(new) cannot be created (errno \(errno))") }
        }
        guard Posix.writable(old), Posix.writable(new) else {
            return .notPossible(from: old, reason: "no write permission in \(old) or \(new)")
        }
        var sa = stat(), sn = stat()
        guard stat(old, &sa) == 0, stat(new, &sn) == 0 else { return .notPossible(from: old, reason: "stat (errno \(errno))") }
        guard sa.st_dev == sn.st_dev else { return .notPossible(from: old, reason: "\(old) and \(new) are on different disks") }
        // If an old server is still running there, it holds the lock; then do not move away from under it.
        guard let fd = Backup.lock(old) else {
            return .notPossible(from: old, reason: "a server is still running with \(old) (lock \(Backup.lockFile))")
        }
        defer { close(fd) }

        var names: [String] = []
        if let d = opendir(old) {
            while let e = readdir(d) {
                let n = withUnsafePointer(to: e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) } }
                if n != "." && n != ".." && n != Backup.lockFile && n != hintFile { names.append(n) }
            }
            closedir(d)
        }
        names.sort()
        // Whatever already lies in the new folder (e.g. web/ from the package, an empty lock) stays; so does the old item.
        let move = names.filter { Posix.info(new + "/" + $0, episodeLinks: false) == nil }
        var pulled: [String] = []
        for n in move {
            if rename(old + "/" + n, new + "/" + n) != 0 {
                let failure = errno
                for g in pulled.reversed() { _ = rename(new + "/" + g, old + "/" + g) }
                return .notPossible(from: old, reason: "\(n) could not be moved (errno \(failure)); nothing changed")
            }
            pulled.append(n)
        }
        let text = "Since the rename to \(Product.name), the data of this server lies in \(new).\n"
            + "This folder can be removed once the server runs there (check titles, pairings, progress).\n"
        let h = open(old + "/" + hintFile, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        if h >= 0 { _ = text.utf8CString.withUnsafeBufferPointer { write(h, $0.baseAddress, $0.count - 1) }; close(h) }
        return .adopted(from: old, items: pulled)
    }
}
