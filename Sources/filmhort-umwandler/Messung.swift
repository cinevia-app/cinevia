import Foundation

/// Wand- und CPU-Zeit des eigenen Prozesses, fuer die Messwerte in docs/umwandler.md.
struct Messung {
    let start = Date()
    let startCPU = Messung.cpuSekunden()

    var wandSekunden: Double { Date().timeIntervalSince(start) }
    var cpuSekunden: Double { Messung.cpuSekunden() - startCPU }
    /// Mittlere Zahl ausgelasteter Kerne (CPU-Zeit je Wandzeit).
    var kerne: Double { wandSekunden > 0 ? cpuSekunden / wandSekunden : 0 }

    static func cpuSekunden() -> Double {
        var r = rusage()
        #if canImport(Glibc)
        getrusage(Int32(RUSAGE_SELF.rawValue), &r)   // Glibc: Enum __rusage_who
        #else
        getrusage(RUSAGE_SELF, &r)
        #endif
        return Double(r.ru_utime.tv_sec) + Double(r.ru_utime.tv_usec) / 1e6
            + Double(r.ru_stime.tv_sec) + Double(r.ru_stime.tv_usec) / 1e6
    }

    static func groesse(_ bytes: Int) -> String {
        let mib = Double(bytes) / 1_048_576
        return mib >= 1024 ? String(format: "%.2f GiB", mib / 1024) : String(format: "%.1f MiB", mib)
    }
}
