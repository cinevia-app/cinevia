import Logging

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
@preconcurrency import Glibc   // stdout/stderr are mutable globals there (Swift 6)
#endif

/// Log for journald (server as a systemd service, docs/operations.md): without its own timestamp, which
/// journald sets, and with the level as prefix `<n>` per sd-daemon(3), so that
/// `journalctl -u cinevia-server -p warning` filters. Applies when systemd sets `JOURNAL_STREAM`;
/// otherwise the `StreamLogHandler` with timestamp stays.
struct JournalLogHandler: LogHandler {
    let label: String
    var logLevel: Logger.Level = .info
    var metadata: Logger.Metadata = [:]

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    /// Is systemd connected to journald via stdout/stderr?
    static var active: Bool { getenv("JOURNAL_STREAM") != nil }

    /// Syslog priority (RFC 5424) for the level.
    static func priority(_ level: Logger.Level) -> Int {
        switch level {
        case .trace, .debug: 7
        case .info: 6
        case .notice: 5
        case .warning: 4
        case .error: 3
        case .critical: 2
        }
    }

    /// One line per line of the message, each with prefix; metadata sorted at the end.
    static func lines(_ level: Logger.Level, _ text: String, _ metadata: Logger.Metadata) -> String {
        let addition = metadata.isEmpty ? "" : " " + metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let p = "<\(priority(level))>"
        return (text + addition).split(separator: "\n", omittingEmptySubsequences: false).map { p + $0 + "\n" }.joined()
    }

    func log(level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String,
             file: String, function: String, line: UInt) {
        var m = self.metadata
        if let metadata { m.merge(metadata) { $1 } }
        let text = Self.lines(level, message.description, m)
        if level >= .warning { Diagnosis.remember(level.rawValue, message.description) }
        if level >= .info { Diagnosis.rememberLine(level.rawValue, message.description) }
        WriteCounter.shared.count(.log, bytes: text.utf8.count)
        fputs(text, stderr)
    }
}
