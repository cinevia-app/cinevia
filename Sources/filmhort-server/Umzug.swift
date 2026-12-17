#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
@preconcurrency import Glibc   // stdout/stderr sind dort veraenderliche Globale (Swift 6)
#endif

/// Umbenennung Filmhort -> Cinevia (Server-Sitzung 77, Owner 14.12.2026): ein Server, der in seinem Standardordner
/// (`/var/lib/cinevia` bzw. `~/.cinevia`) noch keinen Stand hat, uebernimmt beim ersten Start den Stand aus dem alten
/// (`/var/lib/filmhort` bzw. `~/.filmhort`). Das Paket und install.sh erledigen das als root schon vorher (samt Nutzer und
/// /etc); dieser Weg gilt fuer Handstarts, Docker-Volumes und den Fall, dass das Skript es nicht konnte.
///
/// Verschoben wird Eintrag fuer Eintrag mit rename(2): nur auf derselben Platte, nichts wird kopiert, und es geht ganz
/// oder gar nicht (scheitert ein rename, wandern die schon verschobenen zurueck). Danach liegt im alten Ordner
/// `UMGEZOGEN.txt` mit dem neuen Ort. Haelt ein laufender alter Server die Sperre des alten Ordners, geschieht nichts.
enum Umzug {
    enum Ergebnis: Equatable {
        /// Nichts zu tun: kein alter Stand, oder der neue Ordner hat schon einen.
        case nichts
        case uebernommen(von: String, eintraege: [String])
        /// Es gibt einen alten Stand, aber er liess sich nicht uebernehmen (Grund fuer das Log; nichts geaendert).
        case nichtMoeglich(von: String, grund: String)
    }

    /// Dateien, an denen ein Stand zu erkennen ist (wie `installieren.sh --daten-von`).
    static let standDateien = ["katalog.sqlite", "zugang.sqlite"]
    static let hinweisdatei = "UMGEZOGEN.txt"

    /// Alter Ordner zu einem Standardordner, sonst nil (ein ausdruecklich anderer `--daten` zieht nie um).
    static func alterOrdner(fuer neu: String) -> String? {
        switch neu {
        case Konfiguration.systemverzeichnis: "/var/lib/" + Produkt.alteKennung
        case Konfiguration.benutzerverzeichnis: Posix.heimat + "/." + Produkt.alteKennung
        default: nil
        }
    }

    /// Fuer die Befehle: Umzug in den Standardordner, wenn er einer ist. Gibt eine Zeile fuer das Log zurueck.
    static func vorStart(_ neu: String) -> String? {
        guard let alt = alterOrdner(fuer: neu) else { return nil }
        switch uebernehmen(von: alt, nach: neu) {
        case .nichts: return nil
        case let .uebernommen(von, e):
            return "Umzug: Stand aus \(von) nach \(neu) uebernommen (\(e.count) Eintraege; Hinweis in \(von)/\(hinweisdatei))"
        case let .nichtMoeglich(von, grund):
            return "Umzug: in \(von) liegt ein Stand von \(Produkt.alteKennung), aber er bleibt dort: \(grund). Von Hand: "
                + "Server stoppen, Inhalt nach \(neu) verschieben (oder --daten \(von))"
        }
    }

    /// Fuer Befehle ohne Logger (token, exportieren, sichern ...): Umzug wie beim Start, Zeile auf stderr.
    static func melden(_ neu: String) {
        if let u = vorStart(neu) { fputs(u + "\n", stderr) }
    }

    static func hatStand(_ ordner: String) -> Bool {
        standDateien.contains { Posix.info(ordner + "/" + $0) != nil }
    }

    static func uebernehmen(von alt: String, nach neu: String) -> Ergebnis {
        guard alt != neu, let ia = Posix.info(alt, folgeLinks: false), ia.istVerzeichnis, hatStand(alt) else { return .nichts }
        guard !hatStand(neu) else { return .nichts }
        if Posix.info(neu) == nil {
            guard mkdir(neu, 0o750) == 0 else { return .nichtMoeglich(von: alt, grund: "\(neu) laesst sich nicht anlegen (errno \(errno))") }
        }
        guard Posix.beschreibbar(alt), Posix.beschreibbar(neu) else {
            return .nichtMoeglich(von: alt, grund: "kein Schreibrecht in \(alt) oder \(neu)")
        }
        var sa = stat(), sn = stat()
        guard stat(alt, &sa) == 0, stat(neu, &sn) == 0 else { return .nichtMoeglich(von: alt, grund: "stat (errno \(errno))") }
        guard sa.st_dev == sn.st_dev else { return .nichtMoeglich(von: alt, grund: "\(alt) und \(neu) liegen auf verschiedenen Platten") }
        // Laeuft dort noch ein alter Server, haelt er die Sperre; dann nicht unter ihm wegziehen.
        guard let fd = Sicherung.sperren(alt) else {
            return .nichtMoeglich(von: alt, grund: "ein Server laeuft noch mit \(alt) (Sperre \(Sicherung.sperrdatei))")
        }
        defer { close(fd) }

        var namen: [String] = []
        if let d = opendir(alt) {
            while let e = readdir(d) {
                let n = withUnsafePointer(to: e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) } }
                if n != "." && n != ".." && n != Sicherung.sperrdatei && n != hinweisdatei { namen.append(n) }
            }
            closedir(d)
        }
        namen.sort()
        // Was im neuen Ordner schon liegt (etwa web/ aus dem Paket, eine leere Sperre), bleibt; der alte Eintrag auch.
        let ziehen = namen.filter { Posix.info(neu + "/" + $0, folgeLinks: false) == nil }
        var gezogen: [String] = []
        for n in ziehen {
            if rename(alt + "/" + n, neu + "/" + n) != 0 {
                let fehler = errno
                for g in gezogen.reversed() { _ = rename(neu + "/" + g, alt + "/" + g) }
                return .nichtMoeglich(von: alt, grund: "\(n) liess sich nicht verschieben (errno \(fehler)); nichts geaendert")
            }
            gezogen.append(n)
        }
        let text = "Die Daten dieses Servers liegen seit der Umbenennung in \(Produkt.name) in \(neu).\n"
            + "Dieser Ordner kann weg, wenn der Server dort laeuft (Titel, Kopplungen, Fortschritt pruefen).\n"
        let h = open(alt + "/" + hinweisdatei, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        if h >= 0 { _ = text.utf8CString.withUnsafeBufferPointer { write(h, $0.baseAddress, $0.count - 1) }; close(h) }
        return .uebernommen(von: alt, eintraege: gezogen)
    }
}
