import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

fileprivate typealias H = HTTPTests

/// Files in motion during playback (server session 41, brief 35 item 3, Catalog+Motion.swift):
/// renaming, moving, deleting, truncating while a range stream is running; afterwards `503
/// file_moving` until ingest, then the same ID at the new path (move) or 404.
@Suite("Files in motion", .serialized, .timeLimit(.minutes(3)))
struct MotionTests {
    /// Throttled range fetch as curl in the background: this way the server is still reading when the file moves.
    final class Fetch {
        let p = Process()
        let target: String
        fileprivate init(_ u: H.Environment, _ path: String, to: Int, rate: String = "16M") throws {
            target = u.base + "/fetch-\(UUID().uuidString)"
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "--max-time", "60",
                           "--limit-rate", rate, "-r", "0-\(to - 1)", "-o", target, "-w", "%{http_code}",
                           "-H", "Authorization: Bearer \(u.token)", u.url(path)]
            p.standardOutput = FileHandle.nullDevice
            try p.run()
        }
        var bytes: Int { (try? FileManager.default.attributesOfItem(atPath: target)[.size] as? Int) ?? 0 }
        /// Waits for the end (at most `seconds`); curl's exit code, nil on timeout.
        func end(seconds: Double = 60) async -> Int32? {
            let to = Date().addingTimeInterval(seconds)
            while p.isRunning, Date() < to { try? await Task.sleep(nanoseconds: 50_000_000) }
            if p.isRunning { p.terminate(); return nil }
            return p.terminationStatus
        }
        /// Until the server has sent the first bytes (header sent and file opened).
        func running() async -> Bool {
            for _ in 0..<400 where bytes == 0 { try? await Task.sleep(nanoseconds: 25_000_000) }
            return bytes > 0
        }
    }

    fileprivate static func observer(_ u: H.Environment, idle: Int64 = 60) throws -> (Observer, [Catalog.Source]) {
        let sources = Catalog.sources(off: [u.base + "/source"])
        let b = try #require(Observer(idle: idle, logger: .init(label: "test")))
        b.equalize(sources)
        u.services.catalog.pending = { [weak b] q, d in b?.pending(source: q, file: d) }
        return (b, sources)
    }

    fileprivate static func problem(_ a: H.Response) throws -> Problem { try WireProtocol.decoder.decode(Problem.self, from: Data(a.body)) }

    /// Rename and move into a subfolder while the stream is running: it reads to the end; afterwards 503
    /// with Retry-After until ingest; ingest recognizes the move, the same ID plays at the new path.
    @Test func renameDuringTheStreams() async throws {
        try await H.withServer { u in
            let (b, sources) = try Self.observer(u)
            defer { b.stop() }
            let q = u.base + "/source"
            let dat = try #require(u.ids["gross.m2ts"])
            let placeBefore = try #require(try u.services.catalog.place(variant: Int64(dat.dropFirst(4))!)).id
            let to = 64 << 20
            let fetch = try Fetch(u, "/api/v2/files/\(dat)/stream", to: to)
            #expect(await fetch.running())
            try FileManager.default.createDirectory(atPath: q + "/new", withIntermediateDirectories: true)
            #expect(rename(q + "/gross.m2ts", q + "/new/Gross renamed.m2ts") == 0)
            #expect(await fetch.end() == 0)
            #expect(fetch.bytes == to, "the running stream reads to the end via the open descriptor")

            // New request before ingest: 503 file_moving with Retry-After (idle time 60 s + 2)
            let a = try await H.curl(u, "/api/v2/files/\(dat)/stream", ["-r", "0-99"])
            #expect(a.status == 503)
            let f = try Self.problem(a)
            #expect(f.code.rawValue == "file_moving" && f.detailCode == "file_moving")
            let retry = Int(a.header["retry-after"] ?? "") ?? 0
            #expect((1...62).contains(retry), "Retry-After \(retry)")
            #expect(try await H.curl(u, "/api/v2/files/\(dat)/stream", ["-I"]).status == 503)
            #expect(try await H.curl(u, "/api/v2/files/\(dat)/chapters").status == 503)

            // Ingest after the idle time: move, same ID, stream at the new path
            u.services.catalog.triggered([q])
            #expect(try await H.curl(u, "/api/v2/files/\(dat)/stream", ["-r", "0-99"]).header["retry-after"] == "10")
            try await u.services.catalog.ingest(sources)
            #expect(try u.services.catalog.variantIds()["new/Gross renamed.m2ts"] == dat)
            #expect(try u.services.catalog.place(variant: Int64(dat.dropFirst(4))!)?.id == placeBefore)
            let afterwards = try await H.curl(u, "/api/v2/files/\(dat)/stream", ["-r", "0-99"])
            #expect(afterwards.status == 206 && afterwards.body.count == 100)
        }
    }

    /// Deleting during the stream: it reads to the end; 503 until ingest, then 404 (file gone).
    @Test func deleteDuringTheStreams() async throws {
        try await H.withServer { u in
            let (b, sources) = try Self.observer(u)
            defer { b.stop() }
            let q = u.base + "/source"
            let dat = try #require(u.ids["gross.m2ts"])
            let to = 64 << 20
            let fetch = try Fetch(u, "/api/v2/files/\(dat)/stream", to: to)
            #expect(await fetch.running())
            #expect(unlink(q + "/gross.m2ts") == 0)
            #expect(await fetch.end() == 0)
            #expect(fetch.bytes == to)
            #expect(try await H.curl(u, "/api/v2/files/\(dat)/stream", ["-r", "0-99"]).status == 503)
            try await u.services.catalog.ingest(sources)
            let a = try await H.curl(u, "/api/v2/files/\(dat)/stream", ["-r", "0-99"])
            #expect(a.status == 404, "after ingest the catalog knows: \(a.status)")
            #expect(a.header["retry-after"] == nil)
        }
    }

    /// Truncating during the stream (a copy overwrites the file): the response ends with the connection being dropped
    /// (the header named the full length), the client does not hang.
    @Test func truncateDuringTheStreams() async throws {
        try await H.withServer { u in
            let q = u.base + "/source"
            let dat = try #require(u.ids["gross.m2ts"])
            let fetch = try Fetch(u, "/api/v2/files/\(dat)/stream", to: 256 << 20, rate: "8M")
            #expect(await fetch.running())
            #expect(truncate(q + "/gross.m2ts", 1 << 20) == 0)
            let code = await fetch.end(seconds: 40)
            #expect(code == 18, "curl: partial file (server closed the connection), must not hang: \(String(describing: code))")
            #expect(fetch.bytes < 256 << 20)
            #expect(u.transcript.all.contains { $0.contains("got shorter") })
        }
    }

    /// Without an observer (network drive) no ingest is foreseeable: 404 `file_missing` as before.
    @Test func withoutObserverRemainsIt404() async throws {
        try await H.withServer { u in
            let q = u.base + "/source"
            let dat = try #require(u.ids["gross.m2ts"])
            #expect(rename(q + "/gross.m2ts", q + "/other.m2ts") == 0)
            let a = try await H.curl(u, "/api/v2/files/\(dat)/stream", ["-r", "0-99"])
            let f = try Self.problem(a)
            #expect(a.status == 404 && f.detailCode == "file_missing")
        }
    }

    /// The observer checks the folder itself if the kernel's event has not been picked up yet, and
    /// reports the remaining time only for the source with the change.
    @Test func pendingSeesSelfAfter() throws {
        try Self.withTemp { v in
            let a = v + "/a", c = v + "/c"
            try writeFile(a + "/sub/film.mkv", [1, 2, 3])
            try writeFile(c + "/film.mkv", [1])
            let sources = Catalog.sources(off: [a, c])
            let b = try #require(Observer(idle: 60, logger: .init(label: "test")))
            defer { b.stop() }
            b.equalize(sources)
            #expect(b.pending(source: a, file: a + "/sub/film.mkv") == nil)
            #expect(rename(a + "/sub/film.mkv", a + "/film.mkv") == 0)
            let s = try #require(b.pending(source: a, file: a + "/sub/film.mkv"))
            #expect((55...60).contains(s))
            #expect(b.pending(source: c, file: c + "/film.mkv") == nil)
            // whole folder gone: the nearest observed one above it
            try FileManager.default.removeItem(atPath: a + "/sub")
            #expect(b.pending(source: a, file: a + "/sub/deeper/x.mkv") != nil)
        }
    }

    /// SHA-256 while reading: renamed -> checksum holds (same file via the open descriptor); a different file
    /// of the same size at the path -> nil; truncated -> nil.
    @Test func checksumDuringTheMotion() async throws {
        let v = NSTemporaryDirectory() + "motion-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        let content = (0..<(3 << 20)).map { UInt8(($0 * 7) % 251) }
        try writeFile(v + "/ref.mkv", content)
        let ri = try #require(Posix.info(v + "/ref.mkv"))
        let expected = try #require(await Catalog.checksum(v + "/ref.mkv", size: ri.size, changed: ri.changed) { _ in true })

        func run(_ name: String, _ afterFirst: (String) throws -> Void) async throws -> String? {
            let p = v + "/" + name
            try writeFile(p, content)
            let i = try #require(Posix.info(p))
            var first = true
            var failure: Error?
            let r = await Catalog.checksum(p, size: i.size, changed: i.changed) { _ in
                if first { first = false; do { try afterFirst(p) } catch { failure = error } }
                return true
            }
            if let failure { throw failure }
            return r
        }
        let renamed = try await run("renamed.mkv") { p in guard rename(p, v + "/elsewhere.mkv") == 0 else { throw POSIXError(.EIO) } }
        #expect(renamed == expected)
        let deleted = try await run("deleted.mkv") { p in guard unlink(p) == 0 else { throw POSIXError(.EIO) } }
        #expect(deleted == expected)
        let replaced = try await run("replaced.mkv") { p in
            guard rename(p, v + "/old.mkv") == 0 else { throw POSIXError(.EIO) }
            try writeFile(p, content.reversed())
        }
        #expect(replaced == nil)
        let shorter = try await run("shorter.mkv") { p in guard truncate(p, 1 << 20) == 0 else { throw POSIXError(.EIO) } }
        #expect(shorter == nil)
    }

    /// Converter job for a file that is being moved: not handed out while it is missing (`waiting_on_file`),
    /// handed out again after ingest (move, same ID); once started it counts only once against the daily limit.
    @Test func jobWaitingOnTheFile() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let q = u.base + "/source"
            let sources = Catalog.sources(off: [q])
            let dat = try #require(u.ids["gross.m2ts"])
            let variant = Int64(dat.dropFirst(4))!
            let creation = #"{"kind":"convert_video","file_id":"\#(dat)","target":{"video":"h264","container":"mkv"}}"#
            let n = try k.db.withLock { () throws -> Int64 in
                let s = try k.db.instruction("INSERT INTO job (kind, status, title, variant, creation, created) VALUES ('convert_video', 'waiting', (SELECT title FROM variant WHERE id = ?1), ?1, ?2, 1700000000)")
                s.bindTo(1, variant); s.bindTo(2, creation)
                try s.done()
                return k.db.lastLine
            }
            k.conversionSet(nightWindow: nil, order: "created", concurrent: nil, perDay: 1)
            let now = Posix.now
            #expect(rename(q + "/gross.m2ts", q + "/Gross moved.m2ts") == 0)
            #expect(try SettingsTests.claim(k, now: now) == nil)
            let w = try #require(try k.job(n))
            #expect(w.status == .waiting && w.messageCode == "waiting_on_file" && w.messageValues?["file_id"] == .text(dat), "\(w)")
            try await k.ingest(sources)
            let a = try #require(try SettingsTests.claim(k, now: now))
            #expect(a.id == "job-\(n)" && a.fileId == dat && a.status == .running)
            // Converter disconnected, file gone and back again: the same job, not a second time against per_day
            _ = try k.jobReport(n, JobMessage(status: .waiting, message: "separated"), token: 1, now: now)
            #expect(try SettingsTests.claim(k, now: now)?.id == "job-\(n)")
        }
    }

    static func withTemp(_ work: (String) throws -> Void) throws {
        let v = NSTemporaryDirectory() + "motion-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        try work(v)
    }
}
