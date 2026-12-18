#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CSQLite
import Foundation

/// State of an in-memory cache for `GET /metrics` (`cinevia_memory_*`,
/// server session 29, docs/server.md "memory").
struct SavedState: Sendable, Equatable {
    var name: String
    var items: Int
    /// Estimated: payload plus overhead per item; nil where the server does not count it (file systems).
    var bytes: Int?
    var limitItems: Int?
    var limitBytes: Int?
    /// Seconds since the last read; nil if empty.
    var idle: Double?
}

/// A cache that the server empties after idling. Whatever it holds can be read again at any time;
/// emptying thus only costs the time of the next fetch.
protocol Clipboard: Sendable {
    func savedStates(now: Double) async -> [SavedState]
    /// Empties whatever has not been read for at least `seconds`; returns the estimated bytes.
    func empty(afterIdle seconds: Double, now: Double) async -> Int
}

enum Memory {
    /// After this many seconds without a fetch the server frees a cache (task 23: 5 min).
    static let idleSeconds: Double = 300
    /// This is how often it checks.
    static let checkTick: Int64 = 60

    /// Overhead per item of a list (array header, key), roughly.
    static let perItem = 64

    /// What the process holds from the operating system, beyond RSS (Linux: `/proc/self/smaps_rollup`).
    struct ProcessEntry: Sendable, Equatable {
        /// Anonymous pages (heap, stack), without the program file.
        var anonymous: UInt64?
        /// Freed with `MADV_FREE`, still counts toward RSS, the kernel reclaims it when needed.
        var lazyFree: UInt64?
        /// macOS: live bytes in the allocator (RSS there mostly shows its cache).
        var heap: UInt64?
        /// Linux: highest RSS since the start (`VmHWM`).
        var rssPeak: UInt64?
        /// SQLite: page cache and statements of all connections.
        var sqlite: UInt64?
    }

    static func process() -> ProcessEntry {
        var p = ProcessEntry()
        #if canImport(Darwin)
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        p.heap = UInt64(s.size_in_use)
        #else
        let r = smaps(Posix.text("/proc/self/smaps_rollup"))
        p.anonymous = r.anonymous
        p.lazyFree = r.lazyFree
        p.rssPeak = vmHWM(Posix.text("/proc/self/status"))
        #endif
        let m = sqlite3_memory_used()
        p.sqlite = m > 0 ? UInt64(m) : nil
        return p
    }

    /// `VmHWM:` (kB) from `/proc/self/status`: highest RSS since the start.
    static func vmHWM(_ text: String?) -> UInt64? {
        for line in (text ?? "").split(separator: "\n") where line.hasPrefix("VmHWM:") {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if f.count >= 2, let kb = UInt64(f[1]) { return kb * 1024 }
        }
        return nil
    }

    /// `Anonymous:` and `LazyFree:` (kB) from `smaps_rollup`.
    static func smaps(_ text: String?) -> (anonymous: UInt64?, lazyFree: UInt64?) {
        var anonymous: UInt64?, lazy: UInt64?
        for line in (text ?? "").split(separator: "\n") {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count >= 2, let kb = UInt64(f[1]) else { continue }
            if f[0] == "Anonymous:" { anonymous = kb * 1024 }
            if f[0] == "LazyFree:" { lazy = kb * 1024 }
        }
        return (anonymous, lazy)
    }
}

extension Services {
    /// All in-memory caches (order as in docs/server.md "memory").
    var clipboards: [any Clipboard] { [subtitles, subtitleImages, hls, hlsSegments, discImages, subtitleFiles] }

    func savedStates(now: Double = RequestLimit.clock()) async -> [SavedState] {
        var r: [SavedState] = []
        for z in clipboards { r += await z.savedStates(now: now) }
        return r
    }

    /// Empties whatever has not been read for `Memory.idleSeconds`; bytes per cache.
    @discardableResult
    func idleApprove(now: Double = RequestLimit.clock(), seconds: Double = Memory.idleSeconds) async -> Int {
        var sum = 0
        for z in clipboards { sum += await z.empty(afterIdle: seconds, now: now) }
        return sum
    }
}
