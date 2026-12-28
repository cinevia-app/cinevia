#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import NIOConcurrencyHelpers

/// Request limit per token and per connection for catalog routes (finding on the Pi 09.11.2026: a client
/// in an endless loop sent `GET /titles?limit=200` for two hours).
///
/// Bucket with `peak` tokens that refills with `perSecond` tokens per second. A request costs
/// its weight (lists with a large `limit` more, `weight(limit:)`); if the bucket is not enough, the
/// server answers `429` with `Retry-After`. Media (stream, HLS, title stream, content, chapters, subtitles,
/// images), the event stream and the converter's routes do not count (`Target.withoutRequestLimit`).
final class RequestLimit: Sendable {
    let perSecond: Double
    let peak: Double
    /// After this many seconds without a refusal, a new overrun counts as new (audit, log).
    let reportDistance: Double
    /// Clock in seconds; tests set one that only advances on command (under load, six curl calls
    /// would otherwise take longer than the bucket needs to refill).
    let clock: @Sendable () -> Double

    private struct Bucket { var markers: Double; var snapshot: Double; var reportedTo: Double = 0; var refused = 0 }
    private let bucket = NIOLockedValueBox<[String: Bucket]>([:])

    init(perSecond: Int, peak: Int, reportDistance: Double = 60, clock: @escaping @Sendable () -> Double = RequestLimit.clock) {
        self.clock = clock
        self.perSecond = Double(max(1, perSecond))
        self.peak = Double(max(1, peak, perSecond))
        self.reportDistance = reportDistance
    }

    enum Outcome: Equatable {
        case freeSpace
        /// `waitFor` seconds until the next request (at least 1); `report` on the first
        /// refusal of an overrun, with the number of refusals of the previous one.
        case refused(waitFor: Int, report: Bool, previously: Int)
    }

    /// Cost of a list: `limit` up to 50 one token, one more for each further 50 (`limit=200`: 4).
    static func weight(limit: Int?) -> Double {
        guard let limit, limit > 50 else { return 1 }
        // Computed before anybody checked the number: a huge one must not overflow (it ended the whole process)
        return Double((min(limit, 1000) + 49) / 50)
    }

    func check(_ key: String, weight: Double = 1, now: Double? = nil) -> Outcome {
        let now = now ?? clock()
        return bucket.withLockedValue { all in
            // forget old keys (closed connections, fully refilled buckets)
            if all.count > 4096 {
                all = all.filter { now - $0.value.snapshot < (peak / perSecond) || $0.value.reportedTo > now }
            }
            var e = all[key] ?? Bucket(markers: peak, snapshot: now)
            e.markers = min(peak, e.markers + max(0, now - e.snapshot) * perSecond)
            e.snapshot = now
            let g = min(weight, peak)
            if e.markers >= g {
                e.markers -= g
                all[key] = e
                return .freeSpace
            }
            let waitFor = max(1, Int(((g - e.markers) / perSecond).rounded(.up)))
            let report = now >= e.reportedTo
            let previously = report ? e.refused : 0
            if report { e.refused = 0 }
            e.refused += 1
            e.reportedTo = now + reportDistance
            all[key] = e
            return .refused(waitFor: waitFor, report: report, previously: previously)
        }
    }

    func forget(_ key: String) { _ = bucket.withLockedValue { $0.removeValue(forKey: key) } }

    static func clock() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_MONOTONIC, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }
}

/// Load of the computer for `GET /server` (`load`): loadavg, iowait and the duration of the last
/// catalog query, plus whether a stream is running right now (for throttling ingest).
final class LoadStatus: Sendable {
    private struct Status {
        var catalogMs: Int?
        var cpu: (total: UInt64, iowait: UInt64)?
        var cpuTime: Double = 0
        var iowait: Double?
        var mediaLast: Double = -1_000_000
        var mediaWho: String?
        var playbackLast: Double = -1_000_000
    }
    private let snapshot = NIOLockedValueBox(Status())

    /// A stream counts as running for this long after the last media request or the last delivered block.
    static let streamTail: Double = 20

    func catalogQuery(seconds: Double) {
        snapshot.withLockedValue { $0.catalogMs = Int((seconds * 1000).rounded()) }
    }

    /// Media request or delivered block.
    /// `who`: method, path template, file and address of the request, for the backup log ("waiting: a stream
    /// is running"): in the week of 17 to 24.11. on the Pi, the journal did not show what it was waiting for.
    func media(now: Double = RequestLimit.clock(), who: String? = nil) {
        snapshot.withLockedValue { $0.mediaLast = now; if let who { $0.mediaWho = who } }
    }

    /// Media request of a player, not of a converter.
    func playback(now: Double = RequestLimit.clock()) { snapshot.withLockedValue { $0.playbackLast = now } }

    func playbackRunning(now: Double = RequestLimit.clock()) -> Bool {
        snapshot.withLockedValue { now - $0.playbackLast < Self.streamTail }
    }

    /// The last media request, if it still counts as a stream.
    func streamWho(now: Double = RequestLimit.clock()) -> String? {
        snapshot.withLockedValue { now - $0.mediaLast < Self.streamTail ? $0.mediaWho : nil }
    }

    func streamRunning(now: Double = RequestLimit.clock()) -> Bool {
        snapshot.withLockedValue { now - $0.mediaLast < Self.streamTail }
    }

    /// One value for the info. iowait is the share since the previous call (at least 1 s
    /// back, otherwise the previous value); on the first call, since the computer started. Linux only.
    func info(now: Double = RequestLimit.clock()) -> (loadavg: [Double]?, iowait: Double?, catalogMs: Int?) {
        var la = [Double](repeating: 0, count: 3)
        let n = la.withUnsafeMutableBufferPointer { getloadavg($0.baseAddress!, 3) }
        let loadavg = n == 3 ? la.map { ($0 * 100).rounded() / 100 } : nil
        let cpu = Self.cpuCounter()
        return snapshot.withLockedValue { s in
            if let cpu, s.cpu == nil || now - s.cpuTime >= 1 {
                let (g0, w0) = s.cpu ?? (0, 0)
                if cpu.total > g0 {
                    s.iowait = (Double(cpu.iowait &- w0) / Double(cpu.total - g0) * 1000).rounded() / 10
                }
                s.cpu = cpu; s.cpuTime = now
            }
            return (loadavg, s.iowait, s.catalogMs)
        }
    }

    /// First line of `/proc/stat`: user nice system idle iowait irq softirq steal (in ticks).
    static func cpuCounter(_ text: String? = Posix.text("/proc/stat")) -> (total: UInt64, iowait: UInt64)? {
        guard let line = text?.split(separator: "\n").first, line.hasPrefix("cpu ") else { return nil }
        let z = line.split(separator: " ").dropFirst().compactMap { UInt64($0) }
        guard z.count >= 5 else { return nil }
        return (z.prefix(8).reduce(0, +), z[4])
    }
}
