#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Logging
import NIOConcurrencyHelpers

/// What the server writes persistently (server session 42, docs/operations.md "what the Pi writes"): bytes and
/// operations per target since the start, for `cinevia_write_*` in `GET /metrics`. The target customer has a Pi with
/// an SD card; the numbers show what the server puts it through, when idle and during playback.
///
/// Counted is what the server itself hands to files (without file system bookkeeping and without the second
/// write of an SQLite checkpoint). The total from the kernel's point of view is in `/proc/self/io` on Linux
/// (`processBytes`).
final class WriteCounter: Sendable {
    enum Target: String, CaseIterable, Sendable {
        /// `catalog.sqlite` (catalog, progress, jobs): pages into the WAL.
        case catalog
        /// `access.sqlite` (tokens, devices).
        case access
        /// `lookup.sqlite` (responses from Wikidata and TMDB).
        case lookup
        /// `audit*.jsonl`.
        case audit
        /// Small state files in the data directory (`update/snapshot.json`, `settings.json`, crash marker).
        case snapshot
        /// On-disk caches in the data directory (`images/`, `subtitles/`).
        case store
        /// Daily backup (on an installation with a disk, it lies on the disk).
        case backup
        /// Log lines (stderr; under systemd journald writes them to the card, except with `Storage=volatile`).
        case log
        /// Into the sources (sidecars, converter results): the disk with the movies, not the card.
        case source
    }

    struct Entry: Sendable, Equatable { var bytes: UInt64 = 0; var flows: UInt64 = 0 }

    static let shared = WriteCounter()

    private let snapshot = NIOLockedValueBox<[Target: Entry]>([:])
    /// Data directory of the server (absolute), for mapping a path to a target.
    private let data = NIOLockedValueBox<String?>(nil)

    func dataDirectory(_ path: String) { data.withLockedValue { $0 = Posix.absolute(path) } }

    func count(_ target: Target, bytes: Int, flows: Int = 1) {
        guard bytes > 0 || flows > 0 else { return }
        snapshot.withLockedValue { s in
            s[target, default: Entry()].bytes &+= UInt64(max(0, bytes))
            s[target, default: Entry()].flows &+= UInt64(max(0, flows))
        }
    }

    /// A file was written; the target follows from the path.
    func file(_ path: String, bytes: Int) { count(target(forValue: path), bytes: bytes) }

    func currentSnapshot() -> [Target: Entry] { snapshot.withLockedValue { $0 } }

    /// In the data directory: `images/` and `subtitles/` are store, `backups/` backup, `audit` audit, otherwise
    /// snapshot. Outside (or without a known data directory): source.
    func target(forValue path: String) -> Target {
        guard let d = data.withLockedValue({ $0 }) else { return .source }
        let p = Posix.absolute(path)
        guard p.hasPrefix(d + "/") else { return .source }
        let rest = p.dropFirst(d.count + 1)
        if rest.hasPrefix("images/") || rest.hasPrefix("subtitles/") { return .store }
        if rest.hasPrefix("backups/") { return .backup }
        if rest.hasPrefix("audit") { return .audit }
        return .snapshot
    }

    // MARK: Process (Linux)

    /// `write_bytes` minus `cancelled_write_bytes` from `/proc/self/io`: what the kernel has handed to block devices
    /// for this process (all file systems, including the sources; without tmpfs and without sockets).
    static func processBytes() -> UInt64? {
        #if os(Linux)
        guard let b = Posix.readFile("/proc/self/io", atMost: 4096) else { return nil }
        return processBytes(io: String(decoding: b, as: UTF8.self))
        #else
        return nil
        #endif
    }

    static func processBytes(io text: String) -> UInt64? {
        var written: UInt64?, discarded: UInt64 = 0
        for line in text.split(separator: "\n") {
            let t = line.split(separator: ":", maxSplits: 1).map { String($0).withoutBorder(" \t") }
            guard t.count == 2, let n = UInt64(t[1]) else { continue }
            if t[0] == "write_bytes" { written = n }
            if t[0] == "cancelled_write_bytes" { discarded = n }
        }
        return written.map { $0 >= discarded ? $0 - discarded : 0 }
    }
}

/// Counts the bytes of the log lines of another handler (target `log`) without changing them. The length is
/// estimated: message, metadata, name and about 45 characters for time, level and source (`StreamLogHandler`).
struct CountingLogHandler: LogHandler {
    var inner: LogHandler
    let label: String

    init(_ inner: LogHandler, label: String) { self.inner = inner; self.label = label }

    var logLevel: Logger.Level {
        get { inner.logLevel }
        set { inner.logLevel = newValue }
    }
    var metadata: Logger.Metadata {
        get { inner.metadata }
        set { inner.metadata = newValue }
    }
    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { inner[metadataKey: key] }
        set { inner[metadataKey: key] = newValue }
    }

    func log(level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String,
             file: String, function: String, line: UInt) {
        WriteCounter.shared.count(.log, bytes: message.description.utf8.count + label.utf8.count + source.utf8.count + 45)
        if level >= .warning { Diagnosis.remember(level.rawValue, message.description) }
        if level >= .info { Diagnosis.rememberLine(level.rawValue, message.description) }
        inner.log(level: level, message: message, metadata: metadata, source: source, file: file, function: function, line: line)
    }
}
