#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Logging
import NIOConcurrencyHelpers

/// Was der Server dauerhaft schreibt (Server-Sitzung 42, docs/betrieb.md "Was der Pi schreibt"): Bytes und
/// Vorgaenge je Ziel seit dem Start, fuer `filmhort_schreib_*` in `GET /metrics`. Der Zielkunde hat einen Pi mit
/// SD-Karte; die Zahlen zeigen, was der Server ihr zumutet, im Leerlauf und bei Wiedergabe.
///
/// Gezaehlt wird, was der Server selbst an Dateien uebergibt (ohne Dateisystem-Verwaltung und ohne den zweiten
/// Schreibvorgang eines SQLite-Checkpoints). Die Summe aus Sicht des Kernels steht unter Linux in
/// `/proc/self/io` (`prozessBytes`).
final class Schreibzaehler: Sendable {
    enum Ziel: String, CaseIterable, Sendable {
        /// `katalog.sqlite` (Katalog, Fortschritt, Auftraege): Seiten in das WAL.
        case katalog
        /// `zugang.sqlite` (Tokens, Geraete).
        case zugang
        /// `abgleich.sqlite` (Antworten von Wikidata und TMDB).
        case abgleich
        /// `audit*.jsonl`.
        case audit
        /// Kleine Stand-Dateien im Datenverzeichnis (`aktualisierung/stand.json`, `einstellungen.json`, Absturzmarke).
        case stand
        /// Zwischenspeicher auf der Platte im Datenverzeichnis (`bilder/`, `untertitel/`).
        case ablage
        /// Taegliche Sicherung (liegt bei einer Installation mit Platte auf der Platte).
        case sicherung
        /// Logzeilen (stderr; unter systemd schreibt journald sie auf die Karte, ausser mit `Storage=volatile`).
        case log
        /// In die Quellen (Sidecars, Ergebnisse des Umwandlers): die Platte mit den Filmen, nicht die Karte.
        case quelle
    }

    struct Eintrag: Sendable, Equatable { var bytes: UInt64 = 0; var vorgaenge: UInt64 = 0 }

    static let gemeinsam = Schreibzaehler()

    private let stand = NIOLockedValueBox<[Ziel: Eintrag]>([:])
    /// Datenverzeichnis des Servers (absolut), fuer die Zuordnung eines Pfads zu einem Ziel.
    private let daten = NIOLockedValueBox<String?>(nil)

    func datenverzeichnis(_ pfad: String) { daten.withLockedValue { $0 = Posix.absolut(pfad) } }

    func zaehlen(_ ziel: Ziel, bytes: Int, vorgaenge: Int = 1) {
        guard bytes > 0 || vorgaenge > 0 else { return }
        stand.withLockedValue { s in
            s[ziel, default: Eintrag()].bytes &+= UInt64(max(0, bytes))
            s[ziel, default: Eintrag()].vorgaenge &+= UInt64(max(0, vorgaenge))
        }
    }

    /// Eine Datei wurde geschrieben; das Ziel folgt aus dem Pfad.
    func datei(_ pfad: String, bytes: Int) { zaehlen(ziel(fuer: pfad), bytes: bytes) }

    func momentaufnahme() -> [Ziel: Eintrag] { stand.withLockedValue { $0 } }

    /// Im Datenverzeichnis: `bilder/` und `untertitel/` sind Ablage, `sicherungen/` Sicherung, `audit` Audit, sonst
    /// Stand. Ausserhalb (oder ohne bekanntes Datenverzeichnis): Quelle.
    func ziel(fuer pfad: String) -> Ziel {
        guard let d = daten.withLockedValue({ $0 }) else { return .quelle }
        let p = Posix.absolut(pfad)
        guard p.hasPrefix(d + "/") else { return .quelle }
        let rest = p.dropFirst(d.count + 1)
        if rest.hasPrefix("bilder/") || rest.hasPrefix("untertitel/") { return .ablage }
        if rest.hasPrefix("sicherungen/") { return .sicherung }
        if rest.hasPrefix("audit") { return .audit }
        return .stand
    }

    // MARK: Prozess (Linux)

    /// `write_bytes` abzueglich `cancelled_write_bytes` aus `/proc/self/io`: was der Kernel fuer diesen Prozess an
    /// Blockgeraete uebergeben hat (alle Dateisysteme, auch die Quellen; ohne tmpfs und ohne Sockets).
    static func prozessBytes() -> UInt64? {
        #if os(Linux)
        guard let b = Posix.lesen("/proc/self/io", hoechstens: 4096) else { return nil }
        return prozessBytes(io: String(decoding: b, as: UTF8.self))
        #else
        return nil
        #endif
    }

    static func prozessBytes(io text: String) -> UInt64? {
        var geschrieben: UInt64?, verworfen: UInt64 = 0
        for zeile in text.split(separator: "\n") {
            let t = zeile.split(separator: ":", maxSplits: 1).map { String($0).ohneRand(" \t") }
            guard t.count == 2, let n = UInt64(t[1]) else { continue }
            if t[0] == "write_bytes" { geschrieben = n }
            if t[0] == "cancelled_write_bytes" { verworfen = n }
        }
        return geschrieben.map { $0 >= verworfen ? $0 - verworfen : 0 }
    }
}

/// Zaehlt die Bytes der Logzeilen eines anderen Handlers (Ziel `log`), ohne sie zu veraendern. Die Laenge ist
/// geschaetzt: Meldung, Metadaten, Name und rund 45 Zeichen fuer Zeit, Stufe und Quelle (`StreamLogHandler`).
struct ZaehlenderLogHandler: LogHandler {
    var innen: LogHandler
    let label: String

    init(_ innen: LogHandler, label: String) { self.innen = innen; self.label = label }

    var logLevel: Logger.Level {
        get { innen.logLevel }
        set { innen.logLevel = newValue }
    }
    var metadata: Logger.Metadata {
        get { innen.metadata }
        set { innen.metadata = newValue }
    }
    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { innen[metadataKey: key] }
        set { innen[metadataKey: key] = newValue }
    }

    func log(level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?, source: String,
             file: String, function: String, line: UInt) {
        Schreibzaehler.gemeinsam.zaehlen(.log, bytes: message.description.utf8.count + label.utf8.count + source.utf8.count + 45)
        if level >= .warning { Diagnose.merken(level.rawValue, message.description) }
        innen.log(level: level, message: message, metadata: metadata, source: source, file: file, function: function, line: line)
    }
}
