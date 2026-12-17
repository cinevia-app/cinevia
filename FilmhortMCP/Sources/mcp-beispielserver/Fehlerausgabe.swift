// Absichtlich ohne Foundation: Foundation(Essentials) holt unter Linux Glibc ohne @preconcurrency herein, dann ist
// `stderr` (dort eine veraenderliche Globale) im Swift-6-Modus ein Fehler (Linux-Befund Server-Sitzung 79).
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
@preconcurrency import Glibc
#endif

/// Eine Zeile auf stderr.
func fehlerausgabe(_ zeile: String) {
    fputs(zeile, stderr)
}
