import CineviaCore
import Foundation
import NIOCore
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")

/// HLS segments piecewise (HLS+Piecewise.swift, HTTP/SegmentDelivery.swift; brief 26 item 2).
// Under full test load 207 s on macOS (large M2TS), in the container over 300 s (server session 83)
@Suite("HLS segments piecewise", .timeLimit(.minutes(10)))
struct HLSPiecewiseTests {
    /// The pipe makes the build wait as long as more than `limit` bytes are not released.
    @Test func pipeHoldsTheLimit() async throws {
        let snapshot = BufferLevel()
        let pipeEnd = Conduit(limit: 1 << 20, snapshot: snapshot)
        let build = Task {
            for _ in 0..<12 { try await pipeEnd.give([UInt8](repeating: 7, count: 256 << 10)) }
            pipeEnd.closeNow(.success(()))
        }
        var taken = 0
        var highest = 0
        while true {
            highest = max(highest, pipeEnd.held)
            switch pipeEnd.take() {
            case let .piece(s):
                taken += s.count
                try await Task.sleep(nanoseconds: 2_000_000)
                pipeEnd.approve(s.count)
            case .empty:
                try await Task.sleep(nanoseconds: 1_000_000)
                continue
            case let .end(r):
                try r.get()
                #expect(taken == 12 * (256 << 10))
                // at most the limit plus the piece with which the build exceeds it
                #expect(highest <= (1 << 20) + (256 << 10), "\(highest)")
                #expect(snapshot.highest <= (1 << 20) + (256 << 10) && snapshot.current == 0)
                try await build.value
                return
            }
        }
    }

    /// If the client cancels, the build ends with an error instead of waiting on.
    @Test func pipeCancelEndsTheBuild() async throws {
        let snapshot = BufferLevel()
        let pipeEnd = Conduit(limit: 1024, snapshot: snapshot)
        let build = Task { () -> Bool in
            do {
                for _ in 0..<100 { try await pipeEnd.give([UInt8](repeating: 1, count: 1024)) }
                return false
            } catch { return true }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        pipeEnd.cancel()
        #expect(await build.value)
        #expect(snapshot.current == 0)
    }

    /// `Output` bundles small samples, splits large ones and checks the total.
    @Test func outputBundlesAndSplits() async throws {
        let pieces = Box<[Int]>()
        pieces.value = []
        var a = HLS.Output({ s in pieces.value!.append(s.count) }, expected: 100 + (600 << 10) + 50)
        try await a.give([UInt8](repeating: 0, count: 100))
        try await a.give([UInt8](repeating: 0, count: 600 << 10))
        try await a.give([UInt8](repeating: 0, count: 50))
        try await a.end()
        #expect(pieces.value!.allSatisfy { $0 <= HLS.pieceFrom } && pieces.value!.reduce(0, +) == 100 + (600 << 10) + 50)
        var b = HLS.Output({ _ in }, expected: 10)
        try await b.give([UInt8](repeating: 0, count: 5))
        await #expect(throws: HLS.PieceError.self) { try await b.end() }
    }

    /// A large M2TS (about 30 MB per segment) through the server, with a slow client: the segment arrives
    /// complete and equal to the locally built one, while the server holds only a fraction of it.
    @Test(.enabled(if: ffmpeg != nil)) func largeM2TSWithSlowClient() async throws {
        try await HTTPTests.withServer(source: { q in
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=24,noise=alls=24:allf=t+u", "-f", "lavfi",
                                   "-i", "sine=frequency=440:sample_rate=48000", "-t", "12", "-c:v", "libx264", "-preset", "ultrafast",
                                   "-b:v", "24M", "-maxrate", "24M", "-bufsize", "8M", "-g", "240", "-pix_fmt", "yuv420p", "-c:a", "ac3",
                                   "-f", "mpegts", "-mpegts_m2ts_mode", "1", q + "/Large (2024).m2ts"])
        }) { u in
            let id = try #require(u.ids["Large (2024).m2ts"])
            let l = try LocalFile(path: u.base + "/source/Large (2024).m2ts")
            let i = try await HLS.index(l)
            let local = try await HLS.segment(i, "v", 0, l)
            #expect(local.count > 16 << 20, "segment only \(local.count) bytes")
            let path = "/api/v2/files/\(id)/hls/v-0.m4s"
            let header = try await HTTPTests.curl(u, path, ["-I"])
            #expect(header.status == 200 && header.header["content-length"] == String(local.count), "\(header.status) \(header.header)")   // curl -I writes the header to the output
            let a = try await HTTPTests.curl(u, path, ["--limit-rate", "12M"])
            #expect(a.status == 200 && a.body.count == local.count)
            #expect(a.body == local)
            let s = u.services.hlsSegments
            let limit = u.services.readAhead + HLS.window + HLS.pieceFrom + (4 << 20)   // plus one large frame
            #expect(s.snapshot.highest > 0 && s.snapshot.highest <= limit, "at most \(limit), was \(s.snapshot.highest)")
            #expect(s.snapshot.highest < local.count / 2)
            print("HLS segment \(local.count) bytes, held at most \(s.snapshot.highest)")
            #expect(s.snapshot.current == 0 && s.count == 0)
            // audio likewise (small, in memory)
            let audio = try #require(i.audio.first)
            let at = try await HTTPTests.curl(u, "/api/v2/files/\(id)/hls/a\(audio.track.number)-0.m4s")
            let atLocal = try await HLS.segment(i, "a\(audio.track.number)", 0, l)
            #expect(at.status == 200 && at.body == atLocal)
            // cancel in the middle of the segment: nothing stays held
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-k", "--http1.1", "-H", "Authorization: Bearer \(u.token)", "--limit-rate", "1M", "-m", "1", "-o", "/dev/null",
                           u.url(path)]
            try await p.runLet()
            // under load (whole suite in parallel) the server notices the cancel only after a few seconds
            for _ in 0..<300 where s.count > 0 || s.snapshot.current != 0 { try await Task.sleep(nanoseconds: 100_000_000) }
            #expect(s.snapshot.current == 0 && s.count == 0, "after cancel \(s.snapshot.current) bytes, \(s.count) running")
            #expect(try await HTTPTests.curl(u, "/api/v2/server").status == 200)
            // Metric

            let m = String(decoding: try await HTTPTests.curl(u, "/api/v2/metrics").body, as: UTF8.self)
            #expect(m.contains("cinevia_memory_cache_bytes{memory=\"hls_segments\"} 0"), "\(m.split(separator: "\n").filter { $0.contains("hls_segments") })")
        }
    }
}

