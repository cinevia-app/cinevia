/// Compatibility layer for converter installations before 2.0.0: old German subcommand, option and value
/// names on the command line (systemd units and scripts written by older installers). Every German string
/// carries the marker comment. Remove this folder after 2.0.0.
enum LegacyV1 {
    static let commands: [[String]: [String]] = [
        ["glaetten"]: ["smooth"],   // wire-compat for app build 18, remove after 2.0.0
        ["zeigen"]: ["show"],   // wire-compat for app build 18, remove after 2.0.0
        ["pruefen"]: ["check"],   // wire-compat for app build 18, remove after 2.0.0
        ["dienen"]: ["serve"],   // wire-compat for app build 18, remove after 2.0.0
    ]

    static let options: [String: String] = [
        "bildrate": "frame-rate",   // wire-compat for app build 18, remove after 2.0.0
        "modus": "mode",   // wire-compat for app build 18, remove after 2.0.0
        "qualitaet": "quality",   // wire-compat for app build 18, remove after 2.0.0
        "sekunden": "seconds",   // wire-compat for app build 18, remove after 2.0.0
        "ueberschreiben": "overwrite",   // wire-compat for app build 18, remove after 2.0.0
        "zaehlen": "count",   // wire-compat for app build 18, remove after 2.0.0
        "token-datei": "token-file",   // wire-compat for app build 18, remove after 2.0.0
        "schluessel": "key",   // wire-compat for app build 18, remove after 2.0.0
        "quelle-mount": "source-mount",   // wire-compat for app build 18, remove after 2.0.0
        "arbeitsordner": "work-folder",   // wire-compat for app build 18, remove after 2.0.0
        "frist": "deadline",   // wire-compat for app build 18, remove after 2.0.0
        "platz-mindestens": "space-at-least",   // wire-compat for app build 18, remove after 2.0.0
        "log-groesse": "log-size",   // wire-compat for app build 18, remove after 2.0.0
        "tondatei": "audio-file",   // wire-compat for app build 18, remove after 2.0.0
        "einmal": "once",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Option values (`--mode hoheQualitaet`).
    static let values: [String: String] = [
        "hoheQualitaet": "highQuality",   // wire-compat for app build 18, remove after 2.0.0
        "niedrigeLatenz": "lowLatency",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Job parameter key for a forced subtitle track as servers before 2.0.0 send it (v2: `forced`).
    static let forcedKey = "erzwungen"   // wire-compat for app build 18, remove after 2.0.0

    static func arguments(_ a: [String]) -> [String] {
        LegacyArguments.translate(a, commands: commands, options: options).map { values[$0] ?? $0 }
    }
}

extension LegacyV1 {
    /// Job IDs before 2.0 (`auf-12`); work folder entries of older jobs are still cleaned up.
    static let jobPrefix = "auf-"   // wire-compat for app build 18, remove after 2.0.0
}
