import Logging

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
@preconcurrency import Glibc   // stdout/stderr sind dort veraenderliche Globale (Swift 6)
#endif

/// Log fuer journald (Server als systemd-Dienst, docs/betrieb.md): ohne eigenen Zeitstempel, den
/// setzt journald, und mit der Stufe als Praefix `<n>` nach sd-daemon(3), damit
/// `journalctl -u filmhort-server -p warning` filtert. Gilt, wenn systemd `JOURNAL_STREAM` setzt;
/// sonst bleibt der `StreamLogHandler` mit Zeitstempel.
struct JournalLogHandler: LogHandler {
    let label: String
    var logLevel: Logger.Level = .info
    var metadata: Logger.Metadata = [:]

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    /// systemd ueber stdout/stderr an journald angebunden?
    static var aktiv: Bool { getenv("JOURNAL_STREAM") != nil }

    /// Syslog-Prioritaet (RFC 5424) zur Stufe.
    static func prioritaet(_ stufe: Logger.Level) -> Int {
        switch stufe {
        case .trace, .debug: 7
        case .info: 6
        case .notice: 5
        case .warning: 4
        case .error: 3
        case .critical: 2
        }
    }

    /// Eine Zeile je Zeile der Meldung, jede mit Praefix; Metadaten sortiert hinten an.
    static func zeilen(_ stufe: Logger.Level, _ text: String, _ metadata: Logger.Metadata) -> String {
        let zusatz = metadata.isEmpty ? "" : " " + metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let p = "<\(prioritaet(stufe))>"
        return (text + zusatz).split(separator: "\n", omittingEmptySubsequences: false).map { p + $0 + "\n" }.joined()
    }

    func log(level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String,
             file: String, function: String, line: UInt) {
        var m = self.metadata
        if let metadata { m.merge(metadata) { $1 } }
        let text = Self.zeilen(level, message.description, m)
        if level >= .warning { Diagnose.merken(level.rawValue, message.description) }
        Schreibzaehler.gemeinsam.zaehlen(.log, bytes: text.utf8.count)
        fputs(text, stderr)
    }
}
