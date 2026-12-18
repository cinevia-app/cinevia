import Foundation

/// Wall-clock and CPU time of the current process, for the measurements in docs/converter.md.
struct MeasurementRun {
    let start = Date()
    let startCPU = MeasurementRun.cpuSeconds()

    var wallSeconds: Double { Date().timeIntervalSince(start) }
    var cpuSeconds: Double { MeasurementRun.cpuSeconds() - startCPU }
    /// Average number of busy cores (CPU time per wall-clock time).
    var cores: Double { wallSeconds > 0 ? cpuSeconds / wallSeconds : 0 }

    static func cpuSeconds() -> Double {
        var r = rusage()
        #if canImport(Glibc)
        getrusage(Int32(RUSAGE_SELF.rawValue), &r)   // Glibc: Enum __rusage_who
        #else
        getrusage(RUSAGE_SELF, &r)
        #endif
        return Double(r.ru_utime.tv_sec) + Double(r.ru_utime.tv_usec) / 1e6
            + Double(r.ru_stime.tv_sec) + Double(r.ru_stime.tv_usec) / 1e6
    }

    static func size(_ bytes: Int) -> String {
        let mib = Double(bytes) / 1_048_576
        return mib >= 1024 ? String(format: "%.2f GiB", mib / 1024) : String(format: "%.1f MiB", mib)
    }
}
