#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Freigabe-Probe (`scripts/freigabe-probe.sh`, Auftrag 29 Punkt 4): nur in einem Bau mit `-DFREIGABE_PROBE`
/// nimmt der Server Wegwerfschluessel (`FILMHORT_PROBE_SCHLUESSEL`, base64, kommagetrennt), eine andere
/// Plattform (`FILMHORT_PROBE_PLATTFORM`) und eine andere Version (`FILMHORT_PROBE_VERSION`) aus der Umgebung.
/// In jedem anderen Bau (auch `scripts/baue-linux.sh` und CI) gibt `wert` immer nil; `ProbeTests` prueft das.
enum Probe {
    #if FREIGABE_PROBE
    static let aktiv = true
    static func wert(_ name: String) -> String? {
        guard let w = getenv(name).map({ String(cString: $0) }), !w.isEmpty else { return nil }
        return w
    }
    #else
    static let aktiv = false
    @inline(__always) static func wert(_ name: String) -> String? { nil }
    #endif
}
