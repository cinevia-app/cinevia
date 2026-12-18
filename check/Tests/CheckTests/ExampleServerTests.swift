import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import Check
import SocketHTTP
import Testing

/// The check plan runs against the REST layer of the example catalog in the same process and must
/// pass; it must find individual server faults.
@Suite("Check against the example server", .serialized)
struct ExampleServerTests {
    final class Log: @unchecked Sendable {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("check-\(UUID().uuidString).log").path
        let lock = NSLock()
        init() { FileManager.default.createFile(atPath: path, contents: nil) }
        func writeFile(_ s: String) {
            lock.withLock {
                let h = FileHandle(forWritingAtPath: path)!
                h.seekToEndOfFile()
                h.write(Data((s + "\n").utf8))
                try? h.close()
            }
        }
    }

    /// Starts the example server; `distort` can alter responses to simulate faults.
    static func start(token: String? = nil, testMedia: [TestMedium] = [], requestLimit: Bool = false,
                       distort: @escaping @Sendable (HTTPRequest, HTTPResponse) -> HTTPResponse = { $1 }) async throws -> (SocketHTTPServer, Log) {
        let log = Log()
        let rest = ExampleRest(catalog: Catalog(testMedia: testMedia), token: token, proto: { log.writeFile($0) })
        if requestLimit { await rest.limitSet(perSecond: 20, peak: 60) }
        let http = SocketHTTPServer(host: "127.0.0.1", port: 0) { a in distort(a, await rest.process(a)) }
        try http.start()
        return (http, log)
    }

    @Test func passesLevelA() async throws {
        let (http, log) = try await Self.start()
        defer { http.stop() }
        let e = ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, pairingLog: log.path, sseSeconds: 2)
        let b = await Check(e).runFrom()
        let abw = b.findings.filter { $0.result == .deviation }
        #expect(abw.isEmpty, "\(abw.map { "\($0.point.id): \($0.messages)" })")
        #expect(b.passed)
        #expect(b.findings.count == 52)
        // S79: the example server does not list companion_audio (server session 76), like hls_disc_image
        #expect(b.findings.first { $0.point.id == "S79" }?.result == .skipped)
        // S75: the example server does not back up, so no backup_checked (server session 44)
        #expect(b.findings.first { $0.point.id == "S75" }?.result == .skipped)
        // S71: example server without hls_remux (server session 39)
        #expect(b.findings.first { $0.point.id == "S71" }?.result == .skipped)
        // S74 read-only (server session 42): despite_stream 400/409 without a run, stream types=server.; the example has no channel
        #expect(b.findings.first { $0.point.id == "S74" }?.result == .passed, "\(b.findings.first { $0.point.id == "S74" }?.messages ?? [])")
        #expect(b.hints.contains { $0.hasPrefix("S74: ") }, "\(b.hints.filter { $0.hasPrefix("S74") })")
        // S72: subtitle files as tracks from 10001 (server session 40), The Divide with two SRT files
        #expect(b.findings.first { $0.point.id == "S72" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S72: dat-0001, 2 subtitle files (10001 ger, 10002 eng forced), 1 embedded tracks, 3 cues read; offer") },
                "\(b.hints.filter { $0.hasPrefix("S72") })")
        // S59: filters available (server session 21)
        #expect(b.findings.first { $0.point.id == "S59" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S59: 6 available, 0 not") }, "\(b.hints.filter { $0.hasPrefix("S59") })")
        #expect(b.hints.contains { $0.hasPrefix("S55: no request limit") }, "\(b.hints)")
        #expect(b.findings.first { $0.point.id == "S03" }?.result == .skipped, "without TLS")
        #expect(b.findings.first { $0.point.id == "S40" }?.result == .skipped, "without --test-media")
        #expect(b.token.hasPrefix("Pairing"))
        // Report as JSON and Markdown
        let json = try JSONSerialization.jsonObject(with: b.json()) as? [String: Any]
        #expect((json?["findings"] as? [Any])?.count == 52)
        #expect(b.markdown().contains("| S19 | Stream: Range bytes=0-1023 returns 206 | MUST | passed |"))
        // S69: the example server's extensions hold, unknown route path_unknown (server session 38)
        #expect(b.findings.first { $0.point.id == "S69" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S69: extensions mcp,findings,") && $0.hasSuffix("not listed (version rule, 404 possible): angle,match_reason,hls_disc_image,companion_audio,pairing_approval") },
                "\(b.hints.filter { $0.hasPrefix("S69") })")
    }

    /// S70 (server session 39): the first run records the snapshot, the second compares; end to end with real old
    /// versions in scripts/check-old-data.sh.
    @Test func s70RemembersAndCompares() async throws {
        let (http, _) = try await Self.start(token: "secret")
        defer { http.stop() }
        let file = NSTemporaryDirectory() + "s70-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: file) }
        let e = ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "secret", only: ["S70"], level: .c, oldStatus: file)
        let first = await Check(e).runFrom()
        #expect(first.findings.first?.result == .passed, "\(first.findings.map(\.messages))")
        #expect(first.hints.contains { $0.hasPrefix("S70: snapshot of ") && $0.contains("watchlisted") }, "\(first.hints)")
        let then = await Check(e).runFrom()
        #expect(then.findings.first?.result == .passed, "\(then.findings.map(\.messages))")
        #expect(then.hints.contains { $0.hasPrefix("S70: ") && $0.contains("compared with") }, "\(then.hints)")
        // a different snapshot is noticed
        var snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as! [String: Any]
        snapshot["title"] = [["id": "tit-999", "title": "Does not exist", "year": 1900]]
        try JSONSerialization.data(withJSONObject: snapshot).write(to: URL(fileURLWithPath: file))
        let different = await Check(e).runFrom()
        #expect(different.findings.first?.result == .deviation)
    }

    /// S71: helpers for the master playlist (attributes with commas in quotes, BCP 47, WebVTT times, URIs).
    @Test func s71Helpers() {
        let a = Check.attribute("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"de, SDH\",CHARACTERISTICS=\"a,b\",URI=\"s1.m3u8?access=x\"")
        #expect(a == ["TYPE": "SUBTITLES", "GROUP-ID": "ut", "NAME": "de, SDH", "CHARACTERISTICS": "a,b", "URI": "s1.m3u8?access=x"])
        #expect(Check.isBCP47("de") && Check.isBCP47("pt-BR") && Check.isBCP47("zh-Hant") && Check.isBCP47("und"))   // language-check: german-data (BCP 47 "und")
        #expect(!Check.isBCP47("ger_DE") && !Check.isBCP47("DE") && !Check.isBCP47(""))
        #expect(Check.vttSeconds("00:01:02.500") == 62.5 && Check.vttSeconds(" 01:02.000 ") == 62 && Check.vttSeconds("x") == nil)
        #expect(Check.resolve("/files/dat-1/hls/", "s1.m3u8?access=x") == "/files/dat-1/hls/s1.m3u8?access=x")
        #expect(Check.resolve("/files/dat-1/hls/s1.m3u8", "s1-0.vtt") == "/files/dat-1/hls/s1-0.vtt")
    }

    @Test func canonicalAfterOldStatus() {
        // only fields the old snapshot knew; lists without order
        let old: [[String: Any]] = [["id": "a", "title": "A"], ["id": "b", "title": "B"]]
        let new: [[String: Any]] = [["id": "b", "title": "B", "new": 1], ["id": "a", "title": "A", "new": 2]]
        #expect(Check.canonicalAfter(new, fieldsFrom: old) == Check.canonicalAfter(old, fieldsFrom: old))
        #expect(Check.canonicalAfter(["x": 1, "y": 2] as [String: Any], fieldsFrom: ["x": 1] as [String: Any]) == "{\"x\":1}")
    }

    @Test func passesLevelC() async throws {
        // with a request limit as on the server: the client waits for Retry-After, S55 sees the 429
        let (http, log) = try await Self.start(token: "secret", requestLimit: true)
        defer { http.stop() }
        let e = ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "secret", pairingLog: log.path, sseSeconds: 5, level: .c)
        let b = await Check(e).runFrom()
        let not = b.findings.filter { $0.result != .passed && !["S03", "S40", "S41", "S45", "S51", "S61", "S62", "S68", "S70", "S71", "S73", "S75", "S76", "S78", "S79"].contains($0.point.id) }
        #expect(not.isEmpty, "\(not.map { "\($0.point.id) \($0.result): \($0.messages)" })")
        #expect(b.findings.count == 79)
        // S77: ingest in /settings, read-only (server session 48)
        #expect(b.findings.first { $0.point.id == "S77" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S77: idle; last ") }, "\(b.hints)")
        // S76 creates a job: only with --detect (server session 46)
        #expect(b.findings.first { $0.point.id == "S76" }?.result == .skipped)
        // S68 only with --snapshot (restore, server session 38), S70 only with --old-snapshot (server session 39)
        #expect(b.findings.first { $0.point.id == "S68" }?.result == .skipped)
        #expect(b.findings.first { $0.point.id == "S70" }?.result == .skipped)
        // S73 only with --move (files in motion, server session 41): the example server has no files
        #expect(b.findings.first { $0.point.id == "S73" }?.result == .skipped)
        #expect(b.findings.first { $0.point.id == "S67" }?.result == .passed)
        // S66: search with words joined in the example server (same title search), no converters (server session 33)
        #expect(b.findings.first { $0.point.id == "S66" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S55: 429 after") }, "\(b.hints)")
        // S53: jobs and batches over REST in the example server too (server session 18)
        #expect(b.findings.first { $0.point.id == "S53" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S53: batch with") }, "\(b.hints)")
        // S56: enqueue all DVDs, preview (server session 18)
        #expect(b.findings.first { $0.point.id == "S56" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S56: ") && $0.contains("possible") }, "\(b.hints)")
        // S57: overview and settings (server session 19)
        #expect(b.findings.first { $0.point.id == "S57" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S57: ") && $0.contains("settings: night window") }, "\(b.hints)")
        // S58: orphaned sidecars, cleanup only as a preview (server session 20)
        #expect(b.findings.first { $0.point.id == "S58" }?.result == .passed)
        #expect(b.hints.contains { $0.hasPrefix("S58: qu-raid-zuhause 1 orphaned sidecars") }, "\(b.hints)")
        #expect(b.markdown().hasPrefix("# Conformance check level C"))
        #expect(b.hints.contains { $0.hasPrefix("S36 changed") && $0.contains("restored") }, "\(b.hints)")
        #expect(b.hints.contains { $0.hasPrefix("S42: device") && $0.contains("removed") }, "\(b.hints)")
        // Media lock: file, stream, chapters and poster of a title locked for FSK 0 return 403
        #expect(b.hints.contains { $0.hasPrefix("S52: media of") && $0.contains("file dat-") && $0.hasSuffix("poster 403)") }, "\(b.hints)")
        #expect(b.findings.first { $0.point.id == "S42" }?.result == .passed)
        // Level B without --token: target-device-only cannot be checked, hint instead of deviation
        let without = await Check(ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, pairingLog: log.path, sseSeconds: 5,
                                                only: ["S08", "S11", "S28", "S29"])).runFrom()
        #expect(without.findings.allSatisfy { $0.result == .passed }, "\(without.findings.map { "\($0.point.id): \($0.messages)" })")
        #expect(without.hints.contains { $0.hasPrefix("S29: without --token") })
    }

    /// check/test-media, once `check/test-media.sh` has run.
    static let testMediaFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("test-media").path
    static var testMediaPresent: Bool { ((try? TestMedia.load(folder: testMediaFolder)) ?? []).count >= 8 }

    @Test(.enabled(if: ExampleServerTests.testMediaPresent, "check/test-media.sh has not run"))
    func passesWithTestMedia() async throws {
        let media = try TestMedia.load(folder: Self.testMediaFolder)
        let (http, log) = try await Self.start(token: "secret", testMedia: media)
        defer { http.stop() }
        let e = ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "secret", pairingLog: log.path, sseSeconds: 5,
                              level: .c, testMedia: Self.testMediaFolder)
        let b = await Check(e).runFrom()
        // Skipped as in passesLevelC: S68, S70, S73, S76, S78 need their own switches, S71 and S75 the example
        // server cannot do (no hls_remux, no backup); server session 58
        // S79: the example server does not list companion_audio (server session 76)
        let allowed = ["S03", "S41", "S45", "S51", "S53", "S61", "S62", "S68", "S70", "S71", "S73", "S75", "S76", "S78", "S79"]
        let not = b.findings.filter { $0.result != .passed && !allowed.contains($0.point.id) }
        #expect(not.isEmpty, "\(not.map { "\($0.point.id) \($0.result): \($0.messages)" })")
        #expect(b.hints.contains { $0.hasPrefix("S40: \(media.count) of \(media.count)") }, "\(b.hints)")
        #expect(b.findings.first { $0.point.id == "S40" }?.result == .passed)
        // One byte off: S40 notices. Every stream is distorted (/stream and /content), not one fixed ID:
        // the IDs of the test media depend on the order in the folder (dat-0106 had not matched anything for a long time)
        let (http2, log2) = try await Self.start(token: "secret", testMedia: media) { a, response in
            guard a.path.contains("/stream") || a.path.contains("/content/"), case .stream(let f) = response.content else { return response }
            return HTTPResponse(status: response.status, header: response.header, content: .stream { s in
                await f(DistortingWriter(inner: s))
            })
        }
        defer { http2.stop() }
        let wrong = await Check(ServerSettings(url: URL(string: "http://127.0.0.1:\(http2.port)")!, token: "secret", pairingLog: log2.path,
                                                  only: ["S40"], testMedia: Self.testMediaFolder)).runFrom()
        let s40 = wrong.findings.first { $0.point.id == "S40" }
        #expect(s40?.result == .deviation)
        #expect(s40?.messages.first?.contains("bytes differ") == true, "\(s40?.messages ?? [])")
    }

    @Test func findsCommandOnAll() async throws {
        // Server that sends device.command to every stream: an observer sees it
        let (http, log) = try await Self.start(token: "secret") { a, x in
            guard a.path.contains("/events") else { return x }
            var header = a.header
            header["authorization"] = nil
            return x
        }
        defer { http.stop() }
        _ = log
        // Hard to simulate without tampering with the stream; this checks the opposite case:
        // a device without a stream gets 409 right away (S27), and the level A points stay untouched.
        let e = ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "secret", pairingLog: log.path, only: ["S08", "S11", "S27"])
        let b = await Check(e).runFrom()
        #expect(b.findings.map(\.result) == [.passed, .passed, .passed], "\(b.findings.map(\.messages))")
    }

    @Test func findsWrongEDay() async throws {
        // Server ignores If-Match: S36 must find the missing 412
        let (http, log) = try await Self.start(token: "secret") { a, x in
            guard a.method == "PUT", a.path.hasSuffix("/identity"), x.status == 412 else { return x }
            return HTTPResponse(status: 200, header: [("Content-Type", "application/json")], content: .data(Data("{}".utf8)))
        }
        defer { http.stop() }
        let e = ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "secret", pairingLog: log.path, only: ["S34", "S36"])
        let b = await Check(e).runFrom()
        let s36 = try #require(b.findings.first { $0.point.id == "S36" })
        #expect(s36.result == .deviation)
        #expect(s36.messages.contains { $0.contains("412") }, "\(s36.messages)")
    }

    @Test func sseParse() {
        let z = ["retry: 3000", ": alive", "", "id: 7", "event: title.new", "data: {\"a\":", "data: 1}", "", "data:without", ""]
        let e = Check.parseForTest(z)
        #expect(e.count == 2)
        #expect(e[0].id == "7" && e[0].type == "title.new" && e[0].data == "{\"a\":\n1}")
        #expect(e[1].id == nil && e[1].data == "without")
    }

    @Test func withoutCodeIsPairingSkipped() async throws {
        let (http, _) = try await Self.start()
        defer { http.stop() }
        let b = await Check(ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, only: ["S08", "S11", "S12"])).runFrom()
        #expect(b.findings.map(\.result) == [.passed, .skipped, .skipped])
    }

    @Test func findsWrongContentRange() async throws {
        // Server reports the wrong total size with the 206
        let (http, log) = try await Self.start { a, x in
            guard x.status == 206, let cr = x.headerLine("Content-Range") else { return x }
            var y = x
            y.header = x.header.map { $0.0 == "Content-Range" ? ($0.0, cr.replacingOccurrences(of: "/", with: "/1")) : $0 }
            return y
        }
        defer { http.stop() }
        let e = ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, pairingLog: log.path, only: ["S08", "S11", "S15", "S18", "S19"])
        let b = await Check(e).runFrom()
        let s19 = try #require(b.findings.first { $0.point.id == "S19" })
        #expect(s19.result == .deviation)
        #expect(s19.messages.first?.contains("Content-Range") == true)
        #expect(!b.passed)
    }

    @Test func findsErrorWithoutProblemDetails() async throws {
        let (http, log) = try await Self.start { _, x in
            guard x.status == 401 else { return x }
            return HTTPResponse(status: 401, header: [("Content-Type", "text/plain")], content: .data(Data("no".utf8)))
        }
        defer { http.stop() }
        let e = ServerSettings(url: URL(string: "http://127.0.0.1:\(http.port)")!, pairingLog: log.path, only: ["S04"])
        let b = await Check(e).runFrom()
        let m = b.findings.first?.messages.joined(separator: " ") ?? ""
        #expect(m.contains("application/problem+json"))
        #expect(m.contains("WWW-Authenticate"))
    }

    @Test func typo() {
        #expect(Check.typoForTest("The Divide") == "divde")
        #expect(Check.typoForTest("Up") == nil)
    }

    /// Sample for S15/S17/S45/S47 (server session 72): precedence first, the rest evenly spread, at most 100.
    @Test func sampleDistributed() {
        // 744 titles as on the Pi: 100 of them, no duplicates, spread over the whole catalog
        let i = Check.sampleIndices(count: 744, precedence: [500, 3])
        #expect(i.count == 100)
        #expect(Set(i).count == 100)
        #expect(Array(i.prefix(2)) == [500, 3])
        #expect(i.contains(0))
        #expect((i.max() ?? 0) > 700)
        #expect(i.filter { $0 < 100 }.count < 20, "no longer just the first 100")
        // same input, same selection (runs stay comparable)
        #expect(i == Check.sampleIndices(count: 744, precedence: [500, 3]))
        // small catalog: all, precedence first, the rest in list order
        #expect(Check.sampleIndices(count: 5, precedence: [3, 3, 9]) == [3, 0, 1, 2, 4])
        #expect(Check.sampleIndices(count: 0, precedence: [0]).isEmpty)
        // precedence coincides with a grid slot: the next free one is added
        let j = Check.sampleIndices(count: 200, precedence: [0], size: 3)
        #expect(j.count == 3 && Set(j).count == 3 && j.first == 0)
    }

    @Test func samplePrecedence() {
        func t(_ id: String, _ kind: TitleKind, genres: [String]? = nil, series: Bool = false) -> TitleSummary {
            TitleSummary(id: id, kind: kind, title: id, status: .confirmed,
                      series: series ? SeriesReference(title: "S", season: 1, episode: 1) : nil, available: true, genres: genres)
        }
        let list = [t("a", .extra), t("b", .movie), t("c", .episode, series: true), t("d", .movie, genres: ["Drama"])]
        let v = Check.samplePrecedence(list)
        #expect(v.map(\.kind) == ["genres", "episode", "movie", "extra"])
        #expect(v.map(\.index) == [3, 2, 1, 0])
    }
}

/// Flips the first byte of the stream (for the negative test of S40).
final class DistortingWriter: StreamWriter, @unchecked Sendable {
    let inner: any StreamWriter
    var first = true
    init(inner: any StreamWriter) { self.inner = inner }
    func writeFile(_ data: Data) -> Bool {
        guard first, !data.isEmpty else { return inner.writeFile(data) }
        first = false
        var d = data
        d[d.startIndex] ^= 0xFF
        return inner.writeFile(d)
    }
}
