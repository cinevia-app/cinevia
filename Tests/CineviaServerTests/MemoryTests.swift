import Foundation
import Testing
import CineviaProtocol
@testable import cinevia_server

/// Caches with limits, release after idle time and `cinevia_memory_*` (server session 29).
@Suite("Memory", .serialized, .timeLimit(.minutes(3)))
struct MemoryTests {
    static func track(_ n: Int, bytes: Int) -> Subtitle.MediaTrack {
        Subtitle.MediaTrack(codecID: "S_VOBSUB", codecPrivate: nil, language: nil,
                        items: (0..<n).map { Subtitle.Entry(start: Int64($0), end: Int64($0 + 1), data: [UInt8](repeating: 1, count: bytes)) })
    }

    @Test func subtitleTracksAfterIdleEmpty() async throws {
        let a = Subtitle.Store(readFile: { _, _, _ in Self.track(100, bytes: 1000) })
        let empty = await a.savedStates(now: RequestLimit.clock())
        #expect(empty == [SavedState(name: "subtitle_tracks", items: 0, bytes: 0, limitItems: 8, limitBytes: 48 << 20, idle: nil)])
        _ = try await a.track("/x.mkv", size: 1, changed: 1, number: 3)
        let now = RequestLimit.clock()
        let s = try #require(await a.savedStates(now: now).first)
        #expect(s.items == 1 && (s.bytes ?? 0) >= 100_000 && (s.bytes ?? 0) < 120_000)
        #expect(await a.empty(afterIdle: 300, now: now + 299) == 0)
        #expect(await a.savedStates(now: now).first?.items == 1)
        #expect(await a.empty(afterIdle: 300, now: now + 301) == s.bytes)
        #expect(await a.savedStates(now: now).first?.items == 0)
        // a fetch resets the idle time
        _ = try await a.track("/x.mkv", size: 1, changed: 1, number: 3)
        #expect(await a.empty(afterIdle: 300, now: RequestLimit.clock() + 10) == 0)
    }

    @Test func subtitleTracksLimits() async throws {
        let a = Subtitle.Store(readFile: { _, n, _ in Self.track(10, bytes: n == 99 ? 3 << 20 : 100) })
        for n in 0..<10 { _ = try await a.track("/x.mkv", size: 1, changed: 1, number: n) }
        #expect(await a.savedStates(now: RequestLimit.clock()).first?.items == 8)
        // two large tracks above 48 MB: the older one goes
        _ = try await a.track("/a.mkv", size: 1, changed: 1, number: 99)
        _ = try await a.track("/b.mkv", size: 1, changed: 1, number: 99)
        let s = try #require(await a.savedStates(now: RequestLimit.clock()).first)
        #expect((s.bytes ?? 0) <= 48 << 20 && (s.bytes ?? 0) > 30 << 20)
    }

    /// Image tracks from MKV are in the store after the first read: after emptying (or a restart)
    /// the server does not read the file again. Text tracks stay in RAM only.
    @Test func videoTrackFromTheStore() async throws {
        let folder = NSTemporaryDirectory() + "cinevia-memory-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        final class Counter: @unchecked Sendable { let l = NSLock(); var n = 0; func one() { l.lock(); n += 1; l.unlock() } }
        let z = Counter()
        let readFile: Subtitle.Store.Read = { _, number, _ in
            z.one()
            var s = Self.track(5, bytes: 300)
            s.codecID = number == 1 ? "S_TEXT/UTF8" : "S_HDMV/PGS"
            s.codecPrivate = [9, 8]
            s.language = "ger"
            s.items[2].data = [1, 2, 3]
            return s
        }
        let a = Subtitle.Store(folder: folder, readFile: readFile)
        let first = try await a.track("/x.mkv", size: 7, changed: 1, number: 4)
        _ = try await a.track("/x.mkv", size: 7, changed: 1, number: 1)
        #expect(z.n == 2)
        #expect(await a.empty(afterIdle: 0, now: RequestLimit.clock() + 1) > 0)
        let second = try await a.track("/x.mkv", size: 7, changed: 1, number: 4)
        #expect(z.n == 2, "image track did not come from the store")
        #expect(second.codecID == "S_HDMV/PGS" && second.codecPrivate == [9, 8] && second.language == "ger")
        #expect(second.items.map(\.data) == first.items.map(\.data))
        #expect(second.items.map(\.start) == first.items.map(\.start) && second.items.map(\.end) == first.items.map(\.end))
        // a new server with the same store: neither
        let b = Subtitle.Store(folder: folder, readFile: readFile)
        _ = try await b.track("/x.mkv", size: 7, changed: 1, number: 4)
        #expect(z.n == 2)
        // text track and changed file: read again
        _ = try await b.track("/x.mkv", size: 7, changed: 1, number: 1)
        _ = try await b.track("/x.mkv", size: 7, changed: 2, number: 4)
        #expect(z.n == 4)
        #expect(b.stream.used() > 0)
    }

    /// Finding 8 (run 26): even the very first fetch of an MKV image track does not wait until reading is done but
    /// gets `beingRead` with progress after `waitFor`; the reading continues into the store in the background.
    /// Deterministic: the reader reports its start and only reads on once the test allows it.
    @Test func videoTrackFromMKVFirstFetchBeingRead() async throws {
        let folder = NSTemporaryDirectory() + "cinevia-memory-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let (started, beginning) = AsyncStream<Void>.makeStream()
        let (freeSpace, approve) = AsyncStream<Void>.makeStream()
        final class Counter: @unchecked Sendable { let l = NSLock(); var n = 0; func one() { l.lock(); n += 1; l.unlock() } }
        let z = Counter()
        let readFile: Subtitle.Store.Read = { _, number, snapshot in
            z.one()
            snapshot?.set(40, 100)
            beginning.yield()
            for await _ in freeSpace { break }
            var s = Self.track(3, bytes: 50)
            s.codecID = number == 1 ? "S_TEXT/UTF8" : "S_HDMV/PGS"
            return s
        }
        let a = Subtitle.Store(folder: folder, waitFor: .milliseconds(50), readFile: readFile)
        let tech = Tech(container: .mkv, subtitles: [SubtitleTrack(track: 1, format: .srt), SubtitleTrack(track: 2, format: .pgs)])
        func fetch() async throws -> Subtitle.MediaTrack { try await a.track("/x.mkv", size: 7, changed: 1, number: 2, tech: tech) }
        await #expect(throws: StreamSubtitle.Problem.self) { try await fetch() }
        for await _ in started { break }
        // now the reading is definitely running: the reader's progress, nothing before
        await #expect(throws: StreamSubtitle.Problem.beingRead(fraction: 0.4, before: 0)) { try await fetch() }
        #expect(z.n == 1, "second fetch started a second read")
        approve.yield()
        var done: Subtitle.MediaTrack?
        let end = ContinuousClock.now + .seconds(60)
        while done == nil, ContinuousClock.now < end {
            do { done = try await fetch() } catch StreamSubtitle.Problem.beingRead { continue }
        }
        let s = try #require(done)
        #expect(s.codecID == "S_HDMV/PGS" && s.items.count == 3 && z.n == 1)
        #expect(a.stream.stored("/x.mkv|7|1||2", identifier: 2) != nil, "track not in the store")
        // text track of the same file: still read directly, without 503
        approve.yield()
        #expect(try await a.track("/x.mkv", size: 7, changed: 1, number: 1, tech: tech).codecID == "S_TEXT/UTF8")
        #expect(z.n == 2)
    }

    @Test func imagesAfterIdleEmpty() async {
        let b = BitmapSubtitle.Images()
        _ = await b.png("a") { [UInt8](repeating: 0, count: 3000) }
        _ = await b.png("b") { [UInt8](repeating: 0, count: 2000) }
        let now = RequestLimit.clock()
        let s = await b.savedStates(now: now)
        #expect(s.first?.name == "subtitle_images" && s.first?.items == 2 && s.first?.limitBytes == 4 << 20)
        #expect((s.first?.bytes ?? 0) >= 5000)
        #expect(await b.empty(afterIdle: 300, now: now + 1) == 0)
        #expect(await b.empty(afterIdle: 300, now: now + 300) >= 5000)
        #expect(await b.savedStates(now: now).first?.items == 0)
    }

    @Test func emptyStoresReport() async {
        let now = RequestLimit.clock()
        let h = await HLS.Store().savedStates(now: now)
        #expect(h == [SavedState(name: "hls_index", items: 0, bytes: 0, limitItems: 8, idle: nil)])
        let a = DiscImageStore()
        #expect(a.savedStates(now: now).map(\.name) == ["disc_images", "title_streams"])
        #expect(a.empty(afterIdle: 300, now: now + 1000) == 0)
    }

    @Test func smapsRead() {
        let t = "55d0 rw-p 00000000 00:00 0 [rollup]\nRss:              202320 kB\nAnonymous:        185600 kB\nLazyFree:          20480 kB\n"
        let r = Memory.smaps(t)
        #expect(r.anonymous == 185600 * 1024 && r.lazyFree == 20480 * 1024)
        #expect(Memory.smaps(nil).anonymous == nil && Memory.smaps("broken").lazyFree == nil)
        #expect(Memory.vmHWM("Name:\tx\nVmPeak:\t  900 kB\nVmHWM:\t  204000 kB\nVmRSS:\t 1 kB\n") == 204000 * 1024)
        #expect(Memory.vmHWM("VmRSS: 5 kB") == nil)
        let p = Memory.process()
        #if canImport(Darwin)
        #expect(p.heap ?? 0 > 0 && p.anonymous == nil && p.rssPeak == nil)
        #endif
        #expect(p.sqlite == nil || p.sqlite! > 0)
    }

    @Test func textFormat() {
        var a = MeasuredValues.Fetch(version: "0.3.0", runtime: 1)
        a.memory = [SavedState(name: "subtitle_tracks", items: 2, bytes: 1000, limitItems: 8, limitBytes: 96 << 20, idle: 12.7),
                      SavedState(name: "disc_images", items: 1, limitItems: 8, idle: nil)]
        a.process = Memory.ProcessEntry(anonymous: 5, lazyFree: 6, heap: nil, sqlite: 7)
        a.subtitleStore = (123, 512 << 20)
        let w = MetricsTests.values(MeasuredValues.text(MeasuredValues.Status(), a))
        #expect(w["cinevia_memory_cache_items{memory=\"subtitle_tracks\"}"] == 2)
        #expect(w["cinevia_memory_cache_items{memory=\"disc_images\"}"] == 1)
        #expect(w["cinevia_memory_cache_bytes{memory=\"subtitle_tracks\"}"] == 1000)
        #expect(w["cinevia_memory_cache_bytes{memory=\"disc_images\"}"] == nil)
        #expect(w["cinevia_memory_cache_limit_bytes{memory=\"subtitle_tracks\"}"] == Double(96 << 20))
        #expect(w["cinevia_memory_cache_limit_items{memory=\"disc_images\"}"] == 8)
        #expect(w["cinevia_memory_cache_idle_seconds{memory=\"subtitle_tracks\"}"] == 12)
        #expect(w["cinevia_memory_cache_idle_seconds{memory=\"disc_images\"}"] == nil)
        #expect(w["cinevia_memory_anonymous_bytes"] == 5 && w["cinevia_memory_lazyfree_bytes"] == 6 && w["cinevia_memory_sqlite_bytes"] == 7)
        #expect(w["cinevia_memory_heap_bytes"] == nil)
        #expect(w["cinevia_memory_store_bytes{store=\"subtitles\"}"] == 123)
        #expect(w["cinevia_memory_store_limit_bytes{store=\"subtitles\"}"] == Double(512 << 20))
    }

    /// Over HTTP: `/metrics` names all caches; after idle time the server empties the subtitle track.
    @Test func overHTTP() async throws {
        try await HTTPTests.withServer { u in
            let (_, measure) = try u.services.access.create(name: "Prometheus", permissions: [.measure], now: Posix.now)
            func metrics() async throws -> [String: Double] {
                let m = try await HTTPTests.curl(u, "/api/v2/metrics", ["-H", "Authorization: Bearer \(measure)"], register: false)
                #expect(m.status == 200)
                return MetricsTests.values(String(decoding: m.body, as: UTF8.self))
            }
            let w = try await metrics()
            for n in ["subtitle_tracks", "subtitle_images", "hls_index", "disc_images", "title_streams"] {
                #expect(w["cinevia_memory_cache_items{memory=\"\(n)\"}"] == 0, "\(n)")
            }
            #expect(w["cinevia_memory_store_limit_bytes{store=\"subtitles\"}"] == Double(512 << 20))
            #expect(w["cinevia_memory_cache_items{memory=\"title\"}"] == w["cinevia_catalog_title"])
            #if canImport(Darwin)
            #expect(w["cinevia_memory_heap_bytes"] ?? 0 > 0)
            #endif
            #expect(await u.services.idleApprove(now: RequestLimit.clock() + 1000) == 0)
        }
    }
}
