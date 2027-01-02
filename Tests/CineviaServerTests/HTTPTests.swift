import Foundation
import Logging
import NIOCore
import NIOPosix
import Testing
import CineviaProtocol
@testable import cinevia_server

/// End to end: real server with TLS on 127.0.0.1, curl as the client with SPKI pinning.
@Suite("HTTP end to end", .serialized, .timeLimit(.minutes(3)))
struct HTTPTests {
    static let large: UInt64 = 5 * (1 << 30) + 12345
    static let patternStart: UInt64 = 4_500_000_000 - 333
    static let patternLength = 40 * 1024 * 1024 + 77

    static func pattern(_ i: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: i &* 2654435761 >> 7) }

    struct Environment {
        let base: String
        let channel: Channel
        let pin: String
        let ids: [String: String]
        let services: Services
        /// Token with all permissions; `curl` sends it, except with `register: false`.
        let token: String
        let transcript: Transcript
        func url(_ p: String) -> String { "https://127.0.0.1:\(channel.localAddress!.port!)\(p)" }
    }

    static func withServer(tls: Bool = true, pairingOpen: Bool = true, pairings: Pairings = Pairings(), sourceFolder: String = "source",
                          source prepare: ((String) async throws -> Void)? = nil,
                          adjust: ((inout Services, String) throws -> Void)? = nil,
                          _ work: (Environment) async throws -> Void) async throws {
        try await withTempDirectory { v in
            let q = v + "/" + sourceFolder
            try writeFile(q + "/klein.mkv", (0..<1000).map { UInt8($0 % 256) })
            try writeFile(q + "/leer.mkv", [])
            // Sparse file over 5 GB, with a pattern from just under 4.5 GB.
            let fd = open(q + "/gross.m2ts", O_CREAT | O_RDWR, 0o644)
            #expect(ftruncate(fd, off_t(large)) == 0)
            let m = (0..<UInt64(patternLength)).map { pattern(patternStart + $0) }
            #expect(m.withUnsafeBytes { pwrite(fd, $0.baseAddress, m.count, off_t(patternStart)) } == m.count)
            close(fd)

            try await prepare?(q)
            let catalog = try Catalog(path: v + "/catalog.sqlite")
            let events = Events()
            catalog.events = events
            try await catalog.ingest(Catalog.sources(off: [q]))
            let ids = try catalog.variantIds()
            let access = try AccessGrant(path: v + "/access.sqlite")
            let (_, token) = try access.create(name: "Test", permissions: Permission.allCases, now: Posix.now)
            let material = try Certificate.load(directory: v + "/tls", certificate: nil, key: nil, hostname: "test")
            let pool = NIOThreadPool(numberOfThreads: 4)
            pool.start()
            let transcript = Transcript()
            let logger = Logger(label: "test") { _ in TranscriptHandler(transcript: transcript) }
            var services = Services(catalog: catalog, access: access, pairings: pairings, pool: pool, logger: logger,
                                  blockSize: 256 * 1024, readAhead: 4 * 1024 * 1024, name: "Testserver",
                                  fingerprint: tls ? material.fingerprint : nil,
                                  keyFingerprint: tls ? material.keyId : nil, pairingOpen: pairingOpen,
                                  events: events, claimWait: 2, heartbeatSeconds: 1)
            services.settings = SettingsStore(configuration: Configuration(), fromFile: [], path: v + "/settings.json", catalog: catalog)
            let started = Posix.now
            services.mcp = MCPIntegration.transport(catalog: catalog, access: access, pool: pool, events: events, logger: logger,
                                                 settings: services.settings, diagnosisSituation: {
                Diagnosis.Situation(dataDirectory: v, configuration: Configuration(), configurationFile: v + "/configuration.json",
                              sources: [q], backupFolder: v, runningSince: started, setUp: true)
            }, control: services.control, machine: { [services] in services.machineStatus(address: nil) })
            try adjust?(&services, v)
            let channel = try await Server.start(address: "127.0.0.1", port: 0, services: services,
                                                 tls: tls ? try Server.tlsContext(material) : nil,
                                                 group: MultiThreadedEventLoopGroup.singleton)
            do {
                try await work(Environment(base: v, channel: channel, pin: material.keyId, ids: ids, services: services,
                                          token: token, transcript: transcript))
            } catch {
                try? await channel.close()
                try? await pool.shutdownGracefully()
                throw error
            }
            try await channel.close()
            try await pool.shutdownGracefully()
        }
    }

    struct Response { var status: Int; var header: [String: String]; var body: [UInt8] }

    /// curl with a pinned key (like a paired client).
    /// `body: false`: the body goes to /dev/null (status and headers only). Otherwise it ends up entirely in memory; a
    /// stream without Range with `--max-time 10` was 5 GB on Linux (cross-check 4, server session 81: OOM).
    static func curl(_ u: Environment, _ path: String, _ arguments: [String] = [], register: Bool = true,
                     body: Bool = true) async throws -> Response {
        let file = u.base + "/response-\(UUID().uuidString)"
        let target = body ? file : "/dev/null"
        let headerFile = file + ".head"
        defer { if body { try? FileManager.default.removeItem(atPath: file) }; try? FileManager.default.removeItem(atPath: headerFile) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "-D", headerFile, "-o", target]
            + (register ? ["-H", "Authorization: Bearer \(u.token)"] : []) + arguments + [u.url(path)]
        try await p.runLet()
        // 28 = --max-time expired (event stream); the content up to then counts.
        guard p.terminationStatus == 0 || (p.terminationStatus == 28 && arguments.contains("--max-time")) else {
            throw DiscImageTestError.curl(p.terminationStatus)
        }
        let headerText = try String(contentsOfFile: headerFile, encoding: .utf8)
        var header: [String: String] = [:]
        var status = 0
        for line in headerText.components(separatedBy: "\r\n") {
            if line.hasPrefix("HTTP/") { status = Int(line.split(separator: " ")[1]) ?? 0; header = [:]; continue }
            if let d = line.firstIndex(of: ":") {
                header[line[..<d].lowercased()] = line[line.index(after: d)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let content = body ? (try? Data(contentsOf: URL(fileURLWithPath: file))).map { Array($0) } ?? [] : []
        return Response(status: status, header: header, body: content)
    }

    enum DiscImageTestError: Error { case curl(Int32) }

    static var decoder: JSONDecoder {
        WireProtocol.decoder
    }

    @Test func serverInfoAndList() async throws {
        try await Self.withServer { u in
            let g = try await Self.curl(u, "/api/v2/server", register: false)
            #expect(g.status == 200)
            #expect(g.header["content-type"] == "application/json; charset=utf-8")
            let text = String(decoding: g.body, as: UTF8.self)
            #expect(text.contains("\"server_id\"") && text.contains("\"protocol_versions\"") && text.contains("mcp_path"))
            let a = try Self.decoder.decode(ServerDetails.self, from: Data(g.body))
            #expect(a.mcpPath == "/mcp")
            #expect(a.name == "Testserver" && a.protocolVersion == WireProtocol.version && a.protocolVersions == [LegacyV1.protocolVersion, WireProtocol.version])
            #expect(a.software == .init(name: "\(Product.identifier)-server", version: Product.version))
            #expect(a.serverId.hasPrefix("srv-") && a.serverId == u.services.access.serverId)
            #expect(a.fingerprint?.split(separator: ":").count == 32 && a.pairingOpen == true && a.extensions == [.hlsRemux, .discImageContent, .subtitleImages] + Extension.since020 + [.kidsArea])
            #expect(text.contains("\"key_fingerprint\":\"\(u.pin)\""))   // the same value curl pins

            // The file list outside the protocol was dropped together with the titles.
            #expect(try await Self.curl(u, "/api/v2/files").status == 404)
            let l = try await Self.curl(u, "/api/v2/titles")
            let d = try Self.decoder.decode(SearchResult.self, from: Data(l.body))
            #expect(d.items.map(\.title) == ["gross", "klein", "leer"] && d.next == nil && d.total == 3)   // language-check: german-data (fixture names, also in Golden/v1-legacy.json)
            #expect(d.items.allSatisfy { $0.status == .open && $0.available && $0.kind == .movie })
            let large = try #require(d.items.first { $0.title == "gross" })
            let f = try Self.decoder.decode(Listing<File>.self, from: Data(try await Self.curl(u, "/api/v2/titles/\(large.id)/variants").body))
            #expect(f.items.count == 1 && f.items[0].id == u.ids["gross.m2ts"] && f.items[0].size == Int64(Self.large))
            #expect(f.items[0].locations.first?.sourceId == "qu-source" && f.items[0].tech.container == .m2ts)

            let missing = try await Self.curl(u, "/api/v2/unknown")
            #expect(missing.status == 404 && missing.header["content-type"] == "application/problem+json")
            let problem = try Self.decoder.decode(Problem.self, from: Data(missing.body))
            #expect(problem.code == "not_found" && problem.status == 404 && problem.title == "Not Found")
            #expect(try await Self.curl(u, "/api/v2/healthstatus").status == 404)
            #expect(try await Self.curl(u, "/api/v3/server").status == 404)
            #expect(try await Self.curl(u, "/api/v2/files/dat-999/stream").status == 404)
            let bare = String(large.id.dropFirst(4))   // old form without prefix
            #expect(try await Self.curl(u, "/api/v2/files/\(bare)/stream").status == 404)
            #expect(try await Self.curl(u, "/api/v2/files/dat-+\(bare)/stream").status == 404)
            let post = try await Self.curl(u, "/api/v2/titles", ["-X", "POST"])
            #expect(post.status == 405 && post.header["allow"] == "GET, HEAD")
            let del = try await Self.curl(u, "/api/v2/pairing", ["-X", "DELETE"])
            #expect(del.status == 405 && del.header["allow"] == "GET, HEAD, POST")
        }
    }

    @Test func rangeOver4GB() async throws {
        try await Self.withServer { u in
            let path = "/api/v2/files/\(u.ids["gross.m2ts"]!)/stream"
            // Range across many read blocks, start and end not aligned.
            let from = Self.patternStart + 1000, to = Self.patternStart + UInt64(Self.patternLength) - 500
            let r = try await Self.curl(u, path, ["-r", "\(from)-\(to)"])
            #expect(r.status == 206)
            #expect(r.header["content-range"] == "bytes \(from)-\(to)/\(Self.large)")
            #expect(r.header["content-length"] == String(to - from + 1))
            #expect(r.header["accept-ranges"] == "bytes")
            #expect(r.header["content-type"] == "video/mp2t")
            #expect(r.body.count == Int(to - from + 1))
            var deviation: Int?
            for (i, b) in r.body.enumerated() where b != Self.pattern(from + UInt64(i)) { deviation = i; break }
            #expect(deviation == nil, "first deviation at \(deviation ?? -1)")

            // suffix: last MiB (sparse, so zeros)
            let s = try await Self.curl(u, path, ["-r", "-1048576"])
            #expect(s.status == 206 && s.body.count == 1_048_576 && s.body.allSatisfy { $0 == 0 })
            #expect(s.header["content-range"] == "bytes \(Self.large - 1_048_576)-\(Self.large - 1)/\(Self.large)")

            // HEAD without Range: size without body
            let h = try await Self.curl(u, path, ["-I"])
            #expect(h.status == 200); #expect(h.header["content-length"] == String(Self.large)); #expect(String(decoding: h.body, as: UTF8.self).hasPrefix("HTTP/1.1 200"))  // curl -I also writes the headers to -o

            // unsatisfiable
            let x = try await Self.curl(u, path, ["-r", "\(Self.large)-"])
            #expect(x.status == 416 && x.header["content-range"] == "bytes */\(Self.large)")
        }
    }

    @Test func wholeFileIfRangeAndKeepAlive() async throws {
        try await Self.withServer { u in
            let path = "/api/v2/files/\(u.ids["klein.mkv"]!)/stream"
            let g = try await Self.curl(u, path)
            #expect(g.status == 200 && g.body == (0..<1000).map { UInt8($0 % 256) })
            let etag = try #require(g.header["etag"])
            #expect(g.header["last-modified"] != nil)

            let matches = try await Self.curl(u, path, ["-r", "10-19", "-H", "If-Range: \(etag)"])
            #expect(matches.status == 206 && matches.body == (10..<20).map { UInt8($0) })
            let old = try await Self.curl(u, path, ["-r", "10-19", "-H", "If-Range: \"0-0\""])
            #expect(old.status == 200 && old.body.count == 1000)

            let multiple = try await Self.curl(u, path, ["-r", "0-9,500-509"])
            #expect(multiple.status == 206 && multiple.body == (0..<10).map { UInt8($0) })
            #expect(multiple.header["content-range"] == "bytes 0-9/1000")

            let empty = try await Self.curl(u, "/api/v2/files/\(u.ids["leer.mkv"]!)/stream")
            #expect(empty.status == 200 && empty.body.isEmpty)

            // two requests on one connection (curl reuses it)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-k", "--http1.1", "-H", "Authorization: Bearer \(u.token)", "-o", "/dev/null", "-o", "/dev/null", "-w", "%{num_connects} ",
                           u.url(path), u.url("/api/v2/server")]
            let pipe = Pipe(); p.standardOutput = pipe
            try await p.runLet()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(text.trimmingCharacters(in: .whitespaces) == "1 0")
        }
    }

    /// Backpressure: slow clients must not make the server hold more than `readAhead` per stream
    /// (previously with TLS everything available ran into the handler at once, Pi: 830 MB).
    @Test func backpressureOnSlowClients() async throws {
        try await Self.withServer { u in
            let path = "/api/v2/files/\(u.ids["gross.m2ts"]!)/stream"
            let runs = (0..<3).map { i -> Process in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                let from = Self.patternStart + UInt64(i) * 1_000_000
                p.arguments = ["-s", "-k", "--http1.1", "-H", "Authorization: Bearer \(u.token)", "--limit-rate", "8M", "-o", "/dev/null",
                               "-r", "\(from)-\(from + 24 * 1024 * 1024 - 1)", u.url(path)]
                return p
            }
            for p in runs { try p.run() }
            for p in runs { await p.finished(); #expect(p.terminationStatus == 0) }
            let limit = 3 * u.services.readAhead
            #expect(u.services.bufferLevel.highest > 0)
            #expect(u.services.bufferLevel.highest <= limit, "at most \(limit), was \(u.services.bufferLevel.highest)")
            #expect(u.services.bufferLevel.current == 0)
        }
    }

    @Test func cancelMidInStream() async throws {
        try await Self.withServer { u in
            let path = "/api/v2/files/\(u.ids["gross.m2ts"]!)/stream"
            // curl aborts after 2 MB; the server must keep running.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-k", "--http1.1", "-H", "Authorization: Bearer \(u.token)", "--max-filesize", "1", "-o", "/dev/null", "-r", "0-", "--limit-rate", "50M", "-m", "1", u.url(path)]
            try await p.runLet()
            #expect(try await Self.curl(u, "/api/v2/server").status == 200)
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(u.services.bufferLevel.current == 0, "after abort still \(u.services.bufferLevel.current) bytes held")
        }
    }

    /// Source gone (mount missing): 503, the client retries later. File gone: 404 with `file_missing`
    /// (open issue 65 (8), previously 500 `file_unreadable` per reconciliation.md 7).
    @Test func sourceOrFileMissing() async throws {
        try await Self.withServer { u in
            let q = u.base + "/source"
            try FileManager.default.removeItem(atPath: q + "/leer.mkv")
            let file = try await Self.curl(u, "/api/v2/files/\(u.ids["leer.mkv"]!)/stream")
            let f = try Self.decoder.decode(Problem.self, from: Data(file.body))
            #expect(file.status == 404 && f.code == "not_found" && f.detailCode == "file_missing")

            try FileManager.default.moveItem(atPath: q, toPath: q + "-gone")
            let source = try await Self.curl(u, "/api/v2/files/\(u.ids["klein.mkv"]!)/stream")
            #expect(source.status == 503 && source.header["retry-after"] == "60")
            #expect(try Self.decoder.decode(Problem.self, from: Data(source.body)).code == "source_unreachable")
            try FileManager.default.moveItem(atPath: q + "-gone", toPath: q)
            #expect(try await Self.curl(u, "/api/v2/files/\(u.ids["klein.mkv"]!)/stream").status == 200)
        }
    }

    @Test func withoutTLSAndWrongPin() async throws {
        try await Self.withServer { u in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-k", "--pinnedpubkey", "sha256//AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", "-o", "/dev/null", u.url("/api/v2/server")]
            try await p.runLet()
            #expect(p.terminationStatus == 90)  // CURLE_SSL_PINNEDPUBKEYNOTMATCH
        }
    }
}
