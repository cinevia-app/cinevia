#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Approval probe (`scripts/approval-probe.sh`, task 29 item 4): only in a build with `-DAPPROVAL_PROBE`
/// does the server take throwaway keys (`CINEVIA_PROBE_KEY`, base64, comma-separated), a different
/// platform (`CINEVIA_PROBE_PLATFORM`) and a different version (`CINEVIA_PROBE_VERSION`) from the environment.
/// In every other build (including `scripts/build-linux.sh` and CI) `value` always returns nil; `ProbeTests` checks that.
enum Probe {
    #if APPROVAL_PROBE
    static let active = true
    static func value(_ name: String) -> String? {
        guard let w = getenv(name).map({ String(cString: $0) }), !w.isEmpty else { return nil }
        return w
    }
    #else
    static let active = false
    @inline(__always) static func value(_ name: String) -> String? { nil }
    #endif
}
