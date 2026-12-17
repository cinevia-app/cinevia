#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Symbolische Links in den Quellen (Server-Sitzung 62, Auftrag 56 Punkt 2).
///
/// Anlass: der Owner hat 25 Abbild-Ordner auf ein zweites RAID verschoben und an ihrer Stelle Links gelassen;
/// der Server folgte Ordner-Links nie, die 75 Dateien galten als geloescht. Jetzt folgt das Einlesen Links auf
/// Ordner und Dateien, auch wenn das Ziel ausserhalb aller Quellen liegt, unter diesen Bedingungen
/// (SECURITY.md "Files"):
///
/// - Ziel in einer Quelle: immer (wie bisher bei Datei-Links).
/// - Ziel ausserhalb: nur mit `nachAussen` (Konfiguration `linksNachAussen`, Standard an), nie in das
///   Datenverzeichnis (Schluessel, Token-Datenbank) oder einen Systemordner, und nur, wenn der Link root, dem
///   Benutzer des Servers oder dem Eigentuemer des Quellordners gehoert. Wer nur ueber eine Freigabe unter
///   anderem Benutzer in die Quelle schreibt, kann den Server so nicht aus der Quelle hinausfuehren.
/// - Keine Schleifen: ein Ordner-Link, dessen Ziel der Ordner selbst oder einer darueber ist, wird nicht verfolgt.
///
/// Ausgeliefert wird weiter nur, was in einer Quelle oder in einem beim Einlesen verfolgten Ziel liegt
/// (`Katalog.erlaubteWurzeln`, geprueft am offenen Dateideskriptor): ein nach dem Einlesen getauschter Link
/// gilt erst nach dem naechsten Einlesen, und dann nach denselben Regeln.
struct Linkregel: Sendable {
    /// Warum ein Link nicht verfolgt wird (`Quellenlink.grund` in `GET /quellen`).
    enum Grund: String, Sendable, Codable, Equatable {
        /// Ziel ausserhalb aller Quellen und `linksNachAussen` ist aus.
        case ausserhalb
        /// Ziel ist das Datenverzeichnis, ein Systemordner oder liegt darin.
        case gesperrt
        /// Der Link gehoert weder root noch dem Benutzer des Servers noch dem Eigentuemer des Quellordners.
        case fremderEigentuemer = "fremder_eigentuemer"
        /// Ziel ist der Ordner selbst oder einer darueber.
        case schleife
        /// Das Ziel gibt es (gerade) nicht: Platte nicht eingehaengt, Ordner geloescht.
        case zielFehlt = "ziel_fehlt"
    }

    /// Die Quellen ohne Links (`realpath`).
    var wurzeln: [String]
    /// Ordner, in die nie ein Link fuehren darf (ohne Links): das Datenverzeichnis.
    var gesperrt: [String] = []
    /// Links aus den Quellen heraus verfolgen (Konfiguration `linksNachAussen`).
    var nachAussen = true

    /// nil: der Link `link` (voller Pfad) mit dem Ziel `echt` (ohne Links) in der Quelle `quelle` darf verfolgt werden.
    func pruefen(link: String, echt: String, quelle: String) -> Grund? {
        if Posix.liegtInnerhalb(echt, wurzeln) { return nil }
        guard nachAussen else { return .ausserhalb }
        if Self.systemordner(echt) || gesperrt.contains(where: { Quellenverwaltung.liegtIn(echt, $0) || Quellenverwaltung.liegtIn($0, echt) }) {
            return .gesperrt
        }
        var l = stat(), q = stat()
        guard lstat(link, &l) == 0 else { return .zielFehlt }
        let eigentuemerQuelle: UInt32? = stat(quelle, &q) == 0 ? UInt32(q.st_uid) : nil
        return Self.eigentuemerErlaubt(link: UInt32(l.st_uid), server: UInt32(geteuid()), quelle: eigentuemerQuelle) ? nil : .fremderEigentuemer
    }

    /// Wem ein Link aus den Quellen heraus gehoeren darf: root, dem Benutzer des Servers oder dem Eigentuemer des
    /// Quellordners (wer die Mediathek eingerichtet hat), nicht irgendwem, der in die Quelle schreiben darf.
    static func eigentuemerErlaubt(link: UInt32, server: UInt32, quelle: UInt32?) -> Bool {
        link == 0 || link == server || link == quelle
    }

    /// `/`, ein Systemordner oder etwas darin (dieselbe Liste wie fuer Quellen aus `POST /quellen`).
    static func systemordner(_ echt: String) -> Bool {
        Quellenverwaltung.systemordnerGenau.contains(echt) || Quellenverwaltung.systemordner.contains { Quellenverwaltung.liegtIn(echt, $0) }
    }
}

/// Ein Link in einer Quelle, wie das letzte Einlesen ihn sah: Ordner-Links immer, Datei-Links nur, wenn sie aus
/// den Quellen herausfuehren oder nicht verfolgt wurden (Links in eine andere Quelle sind der Normalfall einer
/// Mediathek mit sprechenden Namen und stehen als Speicherorte am Titel).
struct Verlinkt: Sendable, Codable, Equatable {
    /// Pfad des Links relativ zur Quelle.
    var pfad: String
    /// Ziel ohne Links; bei `ziel_fehlt` der Text des Links.
    var ziel: String
    var ordner: Bool
    /// nil: verfolgt.
    var grund: Linkregel.Grund?
}

extension Posix {
    /// Text eines Links (`readlink`), nil, wenn `pfad` keiner ist.
    static func linkziel(_ pfad: String) -> String? {
        var puffer = [CChar](repeating: 0, count: 4097)
        let n = readlink(pfad, &puffer, 4096)
        guard n > 0 else { return nil }
        puffer[n] = 0
        return String(cString: puffer)
    }
}
