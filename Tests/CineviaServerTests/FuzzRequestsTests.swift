#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import CineviaProtocol
import Foundation
import NIOCore
import Testing
@testable import cinevia_server

/// Mutation tests of the HTTP side (server session 51, brief 45 item 2): the server sits on the home network, often
/// visible to everyone on the Wi-Fi, and has to withstand foreign or broken requests. Targets as in `FuzzReaderTests`
/// (fixed seed, `CINEVIA_FUZZ=1` long, `CINEVIA_FUZZ_SEED`, `CINEVIA_FUZZ_CASE`):
/// - `targetAndQuery`: path and query parsing (`Target(uri:)`, `Query`) with percent encoding, `..`, Unicode.
/// - `range`: Range header against arbitrary sizes; a part always lies inside the file, never an empty range.
/// - `requestsAtServer`: raw, mutated HTTP requests to a throwaway server (without TLS, 127.0.0.1) for the routes
///   added since session 43: jobs (`recognize_subtitles`, scanning a source), result from the converter, HLS with
///   warm-up, Range, content of a disc image, pairing, negotiation, MCP. Expected: every request ends with a response
///   or a close (no hang), no 5xx except 501 and 503, `/health` keeps answering, no connection stays stuck, and the
///   log grows by at most two lines per request.
/// - `backupWithBrokenStatus`: dry run of the restore (backup check) with a mutated `snapshot.json`.
@Suite("Mutation tests of the requests", .serialized, .timeLimit(.minutes(30)))
struct FuzzRequestsTests {
    /// CPU time of this thread in seconds (for synchronous calls: measures work, not waiting for a core).
    static func threadTime() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    typealias Random = FuzzReaderTests.Random
    static let lang = FuzzReaderTests.lang
    static let cases = lang ? 20000 : 300
    static let seed = FuzzReaderTests.seed
    static let onlyCase = FuzzReaderTests.onlyCase
    /// At most this long per target (`CINEVIA_FUZZ_SECONDS`); keeps the suite under 10 minutes in the long run.
    static let budget: Double = ProcessInfo.processInfo.environment["CINEVIA_FUZZ_SECONDS"].flatMap(Double.init) ?? (lang ? 120 : 60)
    /// Raw requests cost up to a few seconds per case (waiting for the rest of a body): only 80 in the short run.
    static let requestsCases = lang ? cases : 80

    static func random(_ name: String) -> Random {
        Random(s: seed ^ UInt64(truncatingIfNeeded: name.utf8.reduce(0) { $0 &* 31 &+ Int($1) }))
    }

    /// Fragments attackers like to put into paths, headers and bodies.
    static let malicious: [String] = [
        "..", "%2e%2e", "%2E%2E%2F", "..%2f..%2f", "%00", "%", "%zz", "%c0%af", "%ff%fe", "\u{00E4}", "\u{2028}", "\u{1F3AC}",
        "/", "//", "\\..\\", "?", "&", "=", "#", "*", "\r\n", "\r\nX-Evil: 1", " ", "\t", "\"", "{", "}", "[", "]",
        "-1", "0", "18446744073709551616", "99999999999999999999", "1e309", "NaN", "null", "true", "\u{FEFF}",
        "bytes=0-0,1-1,2-2,3-3,4-4", "bytes=-0", "bytes=5-1", "bytes=-18446744073709551615", "chunked", "gzip",
    ]

    // MARK: Path and query

    @Test func targetAndQuery() {
        let base = ["/api/v2/files/dat-12/content/BDMV/STREAM/00001.m2ts", "/api/v2/files/dat%2D12/hls/v-3.m4s?w=2&p=00001",
                     "/api/v2/titles?search=Br%C3%BCcke&status=open,done&page=2", "/api/v2/jobs/job-7/result",
                     "/api/v2/sources/q-1/scan", "/api/v2/pairing/pair-1/confirm", "/web/index.html",
                     "/api/v2/files/dat-1/subtitles/3/images/17?rendering=ocr"]
        var z = Self.random("target")
        var kinds: [String: Int] = [:]
        var discoveries: [String] = []
        let end = Date().addingTimeInterval(Self.budget)
        for caseItem in 0..<(Self.cases * 5) where Date() < end {
            var s = base.randomElement(using: &z)!
            for _ in 0..<Int.random(in: 1...4, using: &z) {
                let p = s.index(s.startIndex, offsetBy: Int.random(in: 0...s.count, using: &z))
                switch Int.random(in: 0..<4, using: &z) {
                case 0: s.insert(contentsOf: Self.malicious.randomElement(using: &z)!, at: p)
                case 1: s = String(s[..<p])
                case 2: s.insert(contentsOf: String(repeating: Self.malicious.randomElement(using: &z)!, count: Int.random(in: 1...2000, using: &z)), at: p)
                default: s.insert(Character(Unicode.Scalar(UInt8.random(in: 0...255, using: &z))), at: p)
                }
            }
            if let n = Self.onlyCase, n != caseItem { continue }
            let start = Date()
            let target = Target(uri: s)
            let a = Query(s)
            _ = a.all("status"); _ = a.earliest("search")
            kinds[target.map { $0.template } ?? "nil", default: 0] += 1
            // IDs and inner paths stay text (even with `%2F` in them): the catalog looks IDs up in the database, the
            // disc image reader resolves inner paths inside the image; neither ever reaches the file system
            if let target, target.template.isEmpty { discoveries.append("Case \(caseItem): target without template") }
            let d = Date().timeIntervalSince(start)
            if d > 0.5 { discoveries.append("Case \(caseItem): \(String(format: "%.2f", d)) s for \(s.utf8.count) bytes") }
        }
        print("Fuzz target: seed \(Self.seed), \(kinds.count) templates, nil \(kinds["nil", default: 0])")
        #expect(discoveries.isEmpty, "\(discoveries.count) findings:\n\(discoveries.prefix(20).joined(separator: "\n"))")
    }

    // MARK: Range

    @Test func range() {
        var z = Self.random("range_between")
        var discoveries: [String] = []
        var kinds: [String: Int] = [:]
        let end = Date().addingTimeInterval(Self.budget)
        for caseItem in 0..<(Self.cases * 20) where Date() < end {
            let size: UInt64 = [0, 1, 2, 1000, 1 << 32, .max - 1, .max, UInt64.random(in: 0...(1 << 40), using: &z)].randomElement(using: &z)!
            var parts: [String] = []
            for _ in 0..<Int.random(in: 1...6, using: &z) {
                func number() -> String {
                    switch Int.random(in: 0..<6, using: &z) {
                    case 0: ""
                    case 1: String(UInt64.random(in: 0...2000, using: &z))
                    case 2: String(size &- UInt64.random(in: 0...2, using: &z))
                    case 3: "18446744073709551615"
                    case 4: "99999999999999999999999"
                    default: Self.malicious.randomElement(using: &z)!
                    }
                }
                parts.append("\(number())-\(number())")
            }
            var header = (Bool.random(using: &z) ? "bytes=" : ["Bytes = ", "bytes", "=", "items=", " bytes=\t"].randomElement(using: &z)!) + parts.joined(separator: [",", ", ", ",,"].randomElement(using: &z)!)
            if Int.random(in: 0..<10, using: &z) == 0 { header = "bytes=" + (0..<5000).map { "\($0 * 2)-\($0 * 2)" }.joined(separator: ",") }
            if let n = Self.onlyCase, n != caseItem { continue }
            // CPU time of the thread, not the clock: under load (CI 31044: 32 cases "slow") the call waits without
            // working; a quadratic parser needs more than 0.5 s of CPU time even so
            let start = Self.threadTime()
            let r = RangeRequest.evaluate(header, size: size)
            if Self.threadTime() - start > 0.5 { discoveries.append("Case \(caseItem): slow (\(header.utf8.count) bytes)") }
            switch r {
            case .whole: kinds["whole", default: 0] += 1
            case .unsatisfiable: kinds["416", default: 0] += 1
            case let .part(b):
                kinds["part", default: 0] += 1
                if size == 0 || b.upperBound >= size { discoveries.append("Case \(caseItem): \(b) at size \(size) from \(header.prefix(80))") }
            }
        }
        print("Fuzz range: seed \(Self.seed), \(kinds.sorted { $0.key < $1.key })")
        #expect(discoveries.isEmpty, "\(discoveries.count) findings:\n\(discoveries.prefix(20).joined(separator: "\n"))")
    }

    // MARK: Raw requests to a throwaway server

    /// 501 `not_supported` (HLS or content for a variant that cannot provide it, openapi.yaml) and 503 are protocol
    /// responses; any other 5xx is a finding.
    static let allowed5xx: Set<Int> = [501, 503]

    /// Result of a raw request: status (nil = no status line), whether the server closed, whether it got stuck.
    struct Verdict { var status: Int?; var too: Bool; var attached: Bool; var seconds: Double }

    /// Sends bytes over a new connection and reads until the response is complete (Content-Length or last chunk) or
    /// the server closes. If nothing arrives after `waitFor`, the client closes its sending side (like a client that
    /// gives up); if the connection then stays open for another `afterwards` seconds, it hangs.
    static func raw(port: Int, _ data: [UInt8], waitFor: Double = 1.5, afterwards: Double = 6) -> Verdict {
        let start = Date()
        let fd = socket(AF_INET, tcpSocketType, 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(port).bigEndian)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard r == 0 else { return Verdict(status: nil, too: true, attached: false, seconds: 0) }
        var t = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        #if canImport(Darwin)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        _ = one
        var sent = 0
        while sent < data.count {
            let n = data[sent...].withUnsafeBytes { send(fd, $0.baseAddress, $0.count, Self.withoutSignal) }
            if n <= 0 { break }   // server no longer reads (closed or limit): counted below
            sent += n
        }
        var response: [UInt8] = []
        var b = [UInt8](repeating: 0, count: 65536)
        var givenUp = false
        var last = Date()
        while true {
            let n = recv(fd, &b, b.count, 0)
            if n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                return Verdict(status: status(response), too: true, attached: false, seconds: Date().timeIntervalSince(start))
            }
            if n > 0 {
                response += b[0..<n]
                last = Date()
                if done(response) || response.count > 32 << 20 {
                    return Verdict(status: status(response), too: false, attached: false, seconds: Date().timeIntervalSince(start))
                }
                continue
            }
            let still = Date().timeIntervalSince(last)
            if !givenUp, still > waitFor {
                shutdown(fd, Int32(SHUT_WR))
                givenUp = true
                last = Date()
            } else if givenUp, still > afterwards {
                return Verdict(status: status(response), too: false, attached: true, seconds: Date().timeIntervalSince(start))
            }
        }
    }

    #if canImport(Darwin)
    static let withoutSignal: Int32 = 0
    #else
    static let withoutSignal = Int32(MSG_NOSIGNAL)
    #endif

    static func status(_ a: [UInt8]) -> Int? {
        guard a.count >= 12, a.starts(with: Array("HTTP/1.1 ".utf8)) else { return nil }
        return Int(String(decoding: a[9..<12], as: UTF8.self))
    }

    /// Response complete: header present and body per Content-Length, chunk end, or no body (204, 304, HEAD).
    static func done(_ a: [UInt8]) -> Bool {
        guard let end = a.indices.dropLast(3).first(where: { a[$0] == 13 && a[$0 + 1] == 10 && a[$0 + 2] == 13 && a[$0 + 3] == 10 }) else { return false }
        let header = String(decoding: a[..<end], as: UTF8.self).lowercased()
        let rest = a.count - end - 4
        if let z = header.split(separator: "\r\n").first(where: { $0.hasPrefix("content-length:") }) {
            return rest >= Int(z.dropFirst(15).withoutBorder(" ")) ?? 0
        }
        if header.contains("transfer-encoding: chunked") {
            return a.count >= 5 && Array(a.suffix(5)) == Array("0\r\n\r\n".utf8)
        }
        return [204, 304].contains(status(a) ?? 0)
    }

    /// Seed requests; `T` is the token, `D`/`A`/`Q` a file, a disc image and the source.
    static func outcome(_ u: HTTPTests.Environment, source: String) -> [String] {
        let d = u.ids["klein.mkv"]!, g = u.ids["gross.m2ts"]! // language-check: german-data
        func json(_ m: String, _ p: String, _ k: String, token: Bool = true) -> String {
            "\(m) \(p) HTTP/1.1\r\nHost: x\r\n\(token ? "Authorization: Bearer \(u.token)\r\n" : "")Content-Type: application/json\r\nContent-Length: \(k.utf8.count)\r\n\r\n\(k)"
        }
        func get(_ p: String, _ header: String = "") -> String {
            "GET \(p) HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(u.token)\r\n\(header)\r\n"
        }
        return [
            get("/api/v2/titles?search=klein&status=open,done&count=5"), // language-check: german-data
            get("/api/v2/files/\(g)/stream", "Range: bytes=4500000000-4500000099\r\n"),
            get("/api/v2/files/\(d)/stream", "Range: bytes=-100, 5-7\r\n"),
            get("/api/v2/files/\(d)/hls/master.m3u8"),
            get("/api/v2/files/\(d)/hls/v-1.m4s?w=1", "Range: bytes=0-10\r\n"),
            get("/api/v2/files/\(g)/content/BDMV/index.bdmv"),
            get("/api/v2/files/\(d)/subtitles/2/images/1?rendering=ocr"),
            json("POST", "/api/v2/jobs", #"{"kind": "recognize_subtitles", "file_id": "\#(d)", "parameter": {"track": 2, "format": "srt", "tesseract_language": "deu"}}"#),
            json("POST", "/api/v2/jobs", #"{"kind": "convert_audio", "file_id": "\#(g)", "parameter": {"tracks": [1, 2], "target": {"frame_rate": 25}}}"#),
            json("POST", "/api/v2/sources/\(source)/scan", "{}"),
            json("PUT", "/api/v2/jobs/job-1/result", #"{"file": "klein.de.srt", "track": {"language": "de"}}"#),
            json("POST", "/api/v2/jobs/job-1/progress", #"{"fraction": 0.5, "message": "x"}"#),
            json("POST", "/api/v2/pairing", #"{"device_name": "Fuzz", "device_kind": "tv", "platform": "tvos", "client": {"name": "f", "version": "1"}}"#, token: false),
            json("POST", "/api/v2/pairing/pair-0123456789abcdef/confirm", #"{"code": "123456"}"#, token: false),
            json("POST", "/api/v2/playback/negotiate", #"{"file_id": "\#(d)", "capabilities": {"container": ["mp4"], "video": ["h264"], "audio": ["aac"]}}"#),
            json("POST", "/mcp", #"{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "search_titles", "arguments": {"search": "klein"}}}"#),
            json("POST", "/api/v2/jobs/batch", #"{"kind": "convert_audio", "title_ids": ["tit-1"], "parameter": {}}"#),
            "GET /api/v2/health HTTP/1.1\r\nHost: x\r\n\r\n",
        ]
    }

    /// Mutation of a request: bytes as for the readers, plus malicious fragments, copies of lines, wrong lengths,
    /// long header lines and pipelining.
    static func mutated(_ z: inout Random, _ s: String) -> [UInt8] {
        var b = Array(s.utf8)
        for _ in 0..<Int.random(in: 1...3, using: &z) {
            let p = Int.random(in: 0...b.count, using: &z)
            switch Int.random(in: 0..<9, using: &z) {
            case 0, 1: b = FuzzReaderTests.mutated(&z, b)
            case 2: b.insert(contentsOf: Array(Self.malicious.randomElement(using: &z)!.utf8), at: p)
            case 3: b.insert(contentsOf: Array("Content-Length: \(["0", "1", "-1", "99999", "18446744073709551616", " 5", "5, 5"].randomElement(using: &z)!)\r\n".utf8), at: min(p, b.count))
            case 4: b.insert(contentsOf: Array("X-Long: \(String(repeating: "a", count: Int.random(in: 1000...70000, using: &z)))\r\n".utf8), at: min(p, b.count))
            case 5:   // duplicate a line
                let lines = String(decoding: b, as: UTF8.self).components(separatedBy: "\r\n")
                if lines.count > 2 {
                    var n = lines
                    let i = Int.random(in: 1..<(lines.count - 1), using: &z)
                    n.insert(lines[i], at: i)
                    b = Array(n.joined(separator: "\r\n").utf8)
                }
            case 6: b += b   // pipelining of the same request
            case 7: b.insert(contentsOf: Array("Transfer-Encoding: chunked\r\n".utf8), at: min(p, b.count))
            default: b = Array(b.prefix(p))
            }
        }
        return b
    }

    @Test func requestsAtServer() async throws {
        try await HTTPTests.withServer(tls: false, pairings: Pairings()) { u in
            let port = u.channel.localAddress!.port!
            let source = try u.services.catalog.sourcesInfo().first?.id ?? "q-1"
            let outcome = Self.outcome(u, source: source)
            // The seed requests themselves: response without 5xx
            // This is about "no 5xx", not about hangs: 10 s of time. With 1.5 s a response failed to arrive under Linux
            // at full test load (the client closed its sending side, the server the connection).
            for a in outcome {
                let r = Self.raw(port: port, Array(a.utf8), waitFor: 10)
                #expect(r.status.map { $0 < 500 || Self.allowed5xx.contains($0) } == true, "\(a.prefix(70)): \(String(describing: r.status))")
            }
            let before = u.transcript.all.count
            var z = Self.random("requests")
            var discoveries: [String] = []
            var kinds: [String: Int] = [:]
            let end = Date().addingTimeInterval(Self.budget)
            var n = 0
            for caseItem in 0..<Self.requestsCases where Date() < end {
                let i = Int.random(in: 0..<outcome.count, using: &z)
                let m = Self.mutated(&z, outcome[i])
                if let nf = Self.onlyCase {
                    guard caseItem == nf else { continue }
                    print("Case \(nf): \(String(decoding: m.prefix(2000), as: UTF8.self).debugDescription)")
                }
                n += 1
                let r = Self.raw(port: port, m)
                kinds[r.status.map(String.init) ?? (r.too ? "too" : "open"), default: 0] += 1
                if r.attached { discoveries.append("Case \(caseItem) (seed \(i)): hangs after \(String(format: "%.1f", r.seconds)) s") }
                if let s = r.status, s >= 500, !Self.allowed5xx.contains(s) { discoveries.append("Case \(caseItem) (seed \(i)): \(s)") }
                if caseItem % 50 == 49 {
                    let g = Self.raw(port: port, Array(outcome.last!.utf8), waitFor: 5)
                    if g.status != 200 { discoveries.append("Case \(caseItem): /health \(String(describing: g.status))") }
                }
            }
            // No connection stays open (all clients have closed)
            let to = Date().addingTimeInterval(10)
            while u.services.connections.open > 0, Date() < to { try await Task.sleep(for: .milliseconds(100)) }
            if u.services.connections.open > 0 { discoveries.append("\(u.services.connections.open) connections stay open") }
            let lines = u.transcript.all.count - before
            if lines > 2 * n + 50 { discoveries.append("\(lines) log lines for \(n) requests") }
            print("Fuzz requests: \(n) cases, seed \(Self.seed), \(lines) log lines, \(kinds.sorted { $0.key < $1.key })")
            #expect(discoveries.isEmpty, "\(discoveries.count) findings:\n\(discoveries.prefix(20).joined(separator: "\n"))")
        }
    }

    // MARK: Backup check

    @Test func backupWithBrokenStatus() async throws {
        try await withTempDirectory { v in
            let data = v + "/data"
            try FileManager.default.createDirectory(atPath: data + "/tls", withIntermediateDirectories: true)
            _ = try Catalog(path: data + "/catalog.sqlite")
            let access = try AccessGrant(path: data + "/access.sqlite")
            _ = try access.create(name: "Phone", permissions: [.read], now: 1_700_000_000)
            try Data("-----BEGIN PRIVATE KEY-----\nabc\n".utf8).write(to: URL(fileURLWithPath: data + "/tls/key.pem"))
            let (folder, _) = try Backup.save(data: data, after: v + "/backups", now: 1_762_745_400)
            let statusPath = folder + "/snapshot.json"
            let clean = try String(contentsOfFile: statusPath, encoding: .utf8)
            #expect(Backup.dryRun(folder).0.result == BackupChecked.ok)
            var z = Self.random("backup")
            var discoveries: [String] = []
            var kinds: [String: Int] = [:]
            let end = Date().addingTimeInterval(Self.budget)
            let outside = v + "/outside"
            for caseItem in 0..<(Self.cases / 3) where Date() < end {
                var m = clean
                // Swap file names for malicious names or change bytes
                if Bool.random(using: &z), let r = m.range(of: "\"name\" *: *\"[^\"]*\"", options: .regularExpression) {
                    m.replaceSubrange(r, with: "\"name\":\"\(["../outside/x", "/etc/passwd", "tls/../../outside", "", ".", "a\\u0000b", "catalog.sqlite"].randomElement(using: &z)!)\"")
                } else {
                    m = String(decoding: FuzzReaderTests.mutated(&z, Array(m.utf8)), as: UTF8.self)
                }
                if let nf = Self.onlyCase, nf != caseItem { continue }
                try Data(m.utf8).write(to: URL(fileURLWithPath: statusPath))
                // CPU time of the thread instead of the clock: the dry run is synchronous, and on a busy runner it waits
                // longer than 5 s for disk and core without being slow itself (CI 34119, "case 2: slow").
                let start = Self.threadTime()
                let (g, _) = Backup.dryRun(folder)
                kinds[g.findingCode ?? g.result, default: 0] += 1
                if Self.threadTime() - start > 5 { discoveries.append("Case \(caseItem): slow") }
                if FileManager.default.fileExists(atPath: outside) { discoveries.append("Case \(caseItem): wrote outside") }
                let remainders = try FileManager.default.contentsOfDirectory(atPath: v + "/backups").filter { $0.hasPrefix(Backup.checkPrefix) }
                if !remainders.isEmpty { discoveries.append("Case \(caseItem): throwaway directory remains (\(remainders))") }
            }
            print("Fuzz backup: seed \(Self.seed), \(kinds.sorted { $0.key < $1.key })")
            #expect(discoveries.isEmpty, "\(discoveries.count) findings:\n\(discoveries.prefix(20).joined(separator: "\n"))")
        }
    }
}
