import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Damaged files (docs/server.md, "Damaged files"): check, storage per file state, title list and filter.
@Suite("Damaged files", .serialized, .timeLimit(.minutes(2)))
struct IntegrityTests {
    static func e(_ id: [UInt8], _ c: [UInt8]) -> [UInt8] {
        let n = c.count
        return id + [0x10 | UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + c
    }

    /// Matroska file, one cluster per second with ten MPEG-2 frames; the seconds in `without` are missing.
    static func mkv(_ seconds: Int, without: Range<Int> = 0..<0) -> [UInt8] {
        let video = e([0xE0], e([0xB0], [7, 128]) + e([0xBA], [4, 56]))
        let track = e([0xAE], e([0xD7], [1]) + e([0x73, 0xC5], [1]) + e([0x83], [1]) + e([0x86], Array("V_MPEG2".utf8)) + video)
        var s = e([0x15, 0x49, 0xA9, 0x66], e([0x44, 0x89], withUnsafeBytes(of: Double(seconds * 1000).bitPattern.bigEndian, Array.init)))
        s += e([0x16, 0x54, 0xAE, 0x6B], track)
        for k in 0..<seconds where !without.contains(k) {
            let ms = k * 1000
            var c = e([0xE7], [UInt8(ms >> 16 & 0xFF), UInt8(ms >> 8 & 0xFF), UInt8(ms & 0xFF)])
            for f in 0..<10 { c += e([0xA3], [0x81, UInt8((f * 100) >> 8), UInt8((f * 100) & 0xFF), 0] + [UInt8](repeating: 7, count: 50)) }
            s += e([0x1F, 0x43, 0xB6, 0x75], c)
        }
        return e([0x1A, 0x45, 0xDF, 0xA3], e([0x42, 0x82], Array("matroska".utf8))) + e([0x18, 0x53, 0x80, 0x67], s)
    }

    private func titles(_ k: Catalog, damaged: Bool?) throws -> [TitleSummary] {
        var f = TitleFilter()
        f.damaged = damaged
        return try k.titleSearch(search: nil, status: [], kind: nil, series: nil, filter: f, limit: 50, fromPoint: 0, reachable: k.reachability()).items
    }

    @Test func checkStoresAndClearsItself() async throws {
        try await withTempDirectory { v in
            let q = v + "/source"
            let bad = q + "/Broken Movie (2001).mkv"
            try writeFile(bad, Self.mkv(60, without: 20..<30))
            try writeFile(q + "/Whole Movie (2002).mkv", Self.mkv(60))
            let k = try Catalog(path: v + "/catalog.sqlite")
            _ = try await k.ingest(Catalog.sources(off: [q]))
            #expect(try titles(k, damaged: true).isEmpty)
            #expect(try k.db.withLock { try k.integrityStatus() } == .init(checked: 0, total: 2, damaged: 0))

            await k.integrityRunAll()
            #expect(try k.db.withLock { try k.integrityStatus() } == .init(checked: 2, total: 2, damaged: 1))
            let t = try #require(try titles(k, damaged: true).first)
            #expect(t.title == "Broken Movie" && t.damaged == true)
            #expect(try titles(k, damaged: false).map(\.title) == ["Whole Movie"] && titles(k, damaged: nil).count == 2)
            let n = try #require(AccessGrant.number(t.id, prefix: "tit-"))
            let i = try #require(try k.variants(title: n, reachable: k.reachability())?.first?.integrity)
            #expect(i.state == .damaged && i.damage == [.init(from: 19.9, to: 30, bytes: 0)] && i.lostBytes == 0, "\(i)")
            // Rebuilt from the database (restart): the same
            k.forget()
            #expect(try titles(k, damaged: true).map(\.id) == [t.id])
            #expect(try k.integrityNext() == nil)

            // Disc read again: the finding is gone at once, the new file is checked
            try writeFile(bad, Self.mkv(61))
            _ = try await k.ingest(Catalog.sources(off: [q]))
            #expect(try titles(k, damaged: true).isEmpty)
            #expect(try k.integrityNext()?.path.hasSuffix("Broken Movie (2001).mkv") == true)
            await k.integrityRunAll()
            #expect(try k.variants(title: n, reachable: k.reachability())?.first?.integrity?.state == .intact)
            #expect(try k.db.withLock { try k.integrityStatus() } == .init(checked: 2, total: 2, damaged: 0))
        }
    }

    @Test func waitsForPlaybackAndSkipsTheUnreadable() async throws {
        try await withTempDirectory { v in
            let q = v + "/source"
            try writeFile(q + "/Movie One (2001).mkv", Self.mkv(20))
            let k = try Catalog(path: v + "/catalog.sqlite")
            _ = try await k.ingest(Catalog.sources(off: [q]))
            k.someoneWatching = { true }
            await k.integrityRunAll()
            #expect(try k.integrityNext() != nil)
            // A converter that fetches a movie is a stream, but nobody is watching
            k.playbackRunning = { true }
            k.someoneWatching = { false }
            // Gone before it was read: skipped, not damaged
            try FileManager.default.removeItem(atPath: q + "/Movie One (2001).mkv")
            await k.integrityRunAll()
            #expect(try k.integrityNext() == nil)
            #expect(try k.db.withLock { try k.integrityStatus() } == .init(checked: 0, total: 1, damaged: 0))
        }
    }

    @Test func converterIsNotPlayback() async throws {
        try await H.withServer { u in
            let access = u.services.access
            let (c, converter) = try access.create(name: "Converter", permissions: [.read, .play, .convert], now: Posix.now)
            let (p, player) = try access.create(name: "TV", permissions: [.read, .play, .maintain], now: Posix.now)
            #expect(c.isConverter && !p.isConverter)
            let path = "/api/v2/files/\(u.ids["gross.m2ts"]!)/stream"
            func fetch(_ token: String) async throws {
                let r = Process()
                r.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                r.arguments = ["-s", "-f", "-k", "--http1.1", "-H", "Authorization: Bearer \(token)", "-o", "/dev/null", "-r", "0-1000000", u.url(path)]
                try await r.runLet()
                #expect(r.terminationStatus == 0)
            }
            #expect(!u.services.streamRunning() && !u.services.playbackRunning())
            try await fetch(converter)
            #expect(u.services.streamRunning() && !u.services.playbackRunning())
            try await fetch(player)
            #expect(u.services.last.playbackRunning() && RequestLimit.clock() - u.services.bufferLevel.playback < 20)
            #expect(u.services.playbackRunning())
        }
    }

    /// Next to a converter the check reads at the rate for external load, next to a player at the rate for streams.
    @Test func rateNextToTheConverter() async {
        let watching = NIOLockedValueBox(false)
        func waited(_ kind: ReadThrottle.Kind) async -> Double {
            let t = ReadThrottle(rate: 1000, rateOnLast: 250, rateWithoutStream: 2000, searchCost: 0, leadIn: 0, streamRunning: { true },
                                 clock: { 100 }, sleepFor: { _ in })
            t.playbackRunning { watching.withLockedValue { $0 } }
            return await t.read(4000, kind)
        }
        #expect(await waited(.integrity) == 2)
        #expect(await waited(.checksum) == 4)
        watching.withLockedValue { $0 = true }
        #expect(await waited(.integrity) == 4)
    }

    @Test func overHTTP() async throws {
        try await H.withServer { u in
            #expect(try await H.curl(u, "/api/v2/titles?damaged=maybe").status == 400)
            let a = try await H.curl(u, "/api/v2/titles?damaged=true")
            #expect(a.status == 200)
            #expect(try WireProtocol.decoder.decode(SearchResult.self, from: Data(a.body)).items.isEmpty)
            let o = try await H.curl(u, "/api/v2/jobs/overview")
            #expect(String(decoding: o.body, as: UTF8.self).contains(#""integrity":{"#))
        }
    }
}
