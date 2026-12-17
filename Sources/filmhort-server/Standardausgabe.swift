// Absichtlich ohne `import Foundation`: Foundation holt unter Linux Glibc ohne @preconcurrency herein, dann ist
// jeder Zugriff auf `stdout` (dort eine veraenderliche Globale) im Swift-6-Modus ein Fehler. In einer Datei, die
// Glibc nur mit @preconcurrency importiert, geht es (wie in Journal.swift; Linux-Befund Server-Sitzung 78).
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
@preconcurrency import Glibc
#endif

enum Standardausgabe {
    /// stdout zeilenweise puffern, auch in eine Datei oder an journald (sonst haengt der Fingerabdruck im Puffer).
    static func zeilenweise() {
        setvbuf(stdout, nil, _IOLBF, 0)
    }
}
