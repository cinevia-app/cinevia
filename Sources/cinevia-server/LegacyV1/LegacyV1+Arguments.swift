import ArgumentParser
import Foundation

extension LegacyV1 {
    /// Subcommand paths of servers before 2.0.0, mapped to the current ones (longest path first wins).
    static let commands: [[String]: [String]] = [
        ["starten"]: ["start"],   // wire-compat for app build 18, remove after 2.0.0
        ["token", "anlegen"]: ["token", "create"],   // wire-compat for app build 18, remove after 2.0.0
        ["token", "liste"]: ["token", "list"],   // wire-compat for app build 18, remove after 2.0.0
        ["token", "widerrufen"]: ["token", "revoke"],   // wire-compat for app build 18, remove after 2.0.0
        ["exportieren"]: ["export"],   // wire-compat for app build 18, remove after 2.0.0
        ["importieren"]: ["import"],   // wire-compat for app build 18, remove after 2.0.0
        ["nachzug"]: ["follow-up"],   // wire-compat for app build 18, remove after 2.0.0
        ["sichern"]: ["backup"],   // wire-compat for app build 18, remove after 2.0.0
        ["wiederherstellen"]: ["restore"],   // wire-compat for app build 18, remove after 2.0.0
        ["abbild"]: ["disc-image"],   // wire-compat for app build 18, remove after 2.0.0
        ["messen"]: ["measure"],   // wire-compat for app build 18, remove after 2.0.0
        ["hls-messen"]: ["hls-measure"],   // wire-compat for app build 18, remove after 2.0.0
        ["gesundheit"]: ["health"],   // wire-compat for app build 18, remove after 2.0.0
        ["aktualisierung"]: ["update"],   // wire-compat for app build 18, remove after 2.0.0
        ["aktualisierung", "pruefen"]: ["update", "check"],   // wire-compat for app build 18, remove after 2.0.0
        ["aktualisierung", "schluessel"]: ["update", "key"],   // wire-compat for app build 18, remove after 2.0.0
        ["aktualisierung", "liste"]: ["update", "list"],   // wire-compat for app build 18, remove after 2.0.0
        ["untertitel"]: ["subtitles"],   // wire-compat for app build 18, remove after 2.0.0
        ["untertitel", "nachziehen"]: ["subtitles", "follow-up"],   // wire-compat for app build 18, remove after 2.0.0
        ["kopplung"]: ["pairing"],   // wire-compat for app build 18, remove after 2.0.0
        ["kopplung", "zeigen"]: ["pairing", "show"],   // wire-compat for app build 18, remove after 2.0.0
        ["kopplung", "bestaetigen"]: ["pairing", "confirm"],   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Long options of servers before 2.0.0, mapped to the current ones.
    static let options: [String: String] = [
        "quelle": "source",   // wire-compat for app build 18, remove after 2.0.0
        "quelle-von": "source-from",   // wire-compat for app build 18, remove after 2.0.0
        "von": "from",   // wire-compat for app build 18, remove after 2.0.0
        "sicherung": "backup",   // wire-compat for app build 18, remove after 2.0.0
        "adresse": "address",   // wire-compat for app build 18, remove after 2.0.0
        "daten": "data",   // wire-compat for app build 18, remove after 2.0.0
        "konfiguration": "configuration",   // wire-compat for app build 18, remove after 2.0.0
        "ohne-tls": "without-tls",   // wire-compat for app build 18, remove after 2.0.0
        "ohne-bonjour": "without-bonjour",   // wire-compat for app build 18, remove after 2.0.0
        "zertifikat": "certificate",   // wire-compat for app build 18, remove after 2.0.0
        "schluessel": "key",   // wire-compat for app build 18, remove after 2.0.0
        "vorauslesen-mib": "read-ahead-mib",   // wire-compat for app build 18, remove after 2.0.0
        "log-stufe": "log-level",   // wire-compat for app build 18, remove after 2.0.0
        "rechte": "permissions",   // wire-compat for app build 18, remove after 2.0.0
        "gueltig-bis": "valid-until",   // wire-compat for app build 18, remove after 2.0.0
        "pfad": "path",   // wire-compat for app build 18, remove after 2.0.0
        "abschnitte": "sections",   // wire-compat for app build 18, remove after 2.0.0
        "strikt": "strict",   // wire-compat for app build 18, remove after 2.0.0
        "sekunden": "seconds",   // wire-compat for app build 18, remove after 2.0.0
        "ausfuehren": "run",   // wire-compat for app build 18, remove after 2.0.0
        "alle": "all",   // wire-compat for app build 18, remove after 2.0.0
        "hoechstens-mib": "at-most-mib",   // wire-compat for app build 18, remove after 2.0.0
        "ohne-hash": "without-hash",   // wire-compat for app build 18, remove after 2.0.0
        "datei": "file",   // wire-compat for app build 18, remove after 2.0.0
        "mit-tokens": "with-tokens",   // wire-compat for app build 18, remove after 2.0.0
        "mit-fortschritt": "with-progress",   // wire-compat for app build 18, remove after 2.0.0
        "nach": "after",   // wire-compat for app build 18, remove after 2.0.0
        "behalten": "keep",   // wire-compat for app build 18, remove after 2.0.0
        "ohne-konfiguration": "without-configuration",   // wire-compat for app build 18, remove after 2.0.0
        "bericht": "report",   // wire-compat for app build 18, remove after 2.0.0
        "beschreibung": "description",   // wire-compat for app build 18, remove after 2.0.0
        "ab": "from",   // wire-compat for app build 18, remove after 2.0.0
        "segmente": "segments",   // wire-compat for app build 18, remove after 2.0.0
        "ton": "audio",   // wire-compat for app build 18, remove after 2.0.0
        "echtzeit": "real-time",   // wire-compat for app build 18, remove after 2.0.0
        "warten": "wait",   // wire-compat for app build 18, remove after 2.0.0
        "auftrag": "job",   // wire-compat for app build 18, remove after 2.0.0
        "archiv": "archive",   // wire-compat for app build 18, remove after 2.0.0
        "nur-version": "only-version",   // wire-compat for app build 18, remove after 2.0.0
        "ausgabe": "output",   // wire-compat for app build 18, remove after 2.0.0
        "url-basis": "url-base",   // wire-compat for app build 18, remove after 2.0.0
        "hinweis": "hint",   // wire-compat for app build 18, remove after 2.0.0
        "datum": "date",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Command line with old subcommand and option names replaced by the current ones.
    static func arguments(_ a: [String]) -> [String] {
        LegacyArguments.translate(a, commands: commands, options: options)
    }
}
