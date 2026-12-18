import CineviaProtocol
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSL
import Testing
@testable import cinevia_server

/// Small HTTP server for the tests: fixed responses per path, optionally cut off after n bytes.
final class SmallServer: Sendable {
    struct Response: Sendable {
        var status = 200
        var body: [UInt8]
        var cancelAfter: Int? = nil
    }

    let responses = NIOLockedValueBox<[String: Response]>([:])
    let fetches = NIOLockedValueBox<[String]>([])
    let channel: Channel
    let withTLS: Bool
    var url: String { "\(withTLS ? "https" : "http")://127.0.0.1:\(channel.localAddress!.port!)" }

    private init(_ k: Channel, tls: Bool) { channel = k; withTLS = tls }

    /// With `tls` (server session 53, channel trust): HTTPS with this context, e.g. a throwaway certificate.
    static func start(tls: NIOSSLContext? = nil) async throws -> SmallServer {
        let box = NIOLockedValueBox<SmallServer?>(nil)
        let k = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    if let tls { try ch.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls)) }
                    try ch.pipeline.syncOperations.addHandler(Handler(box.withLockedValue { $0! }))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let s = SmallServer(k, tls: tls != nil)
        box.withLockedValue { $0 = s }
        return s
    }

    func stop() async { try? await channel.close() }

    final class Handler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer
        let server: SmallServer
        var read: [UInt8] = []
        var done = false
        init(_ s: SmallServer) { server = s }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var b = unwrapInboundIn(data)
            read += b.readBytes(length: b.readableBytes) ?? []
            let text = String(decoding: read, as: UTF8.self)
            guard !done, text.contains("\r\n\r\n") else { return }
            done = true
            let path = text.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            server.fetches.withLockedValue { $0.append(path) }
            let a = server.responses.withLockedValue { $0[path] } ?? Response(status: 404, body: Array("missing".utf8))
            var header = Array("HTTP/1.1 \(a.status) X\r\nContent-Length: \(a.body.count)\r\nConnection: close\r\n\r\n".utf8)
            header += a.cancelAfter.map { Array(a.body.prefix($0)) } ?? a.body
            context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(bytes: header))).whenComplete { _ in context.close(promise: nil) }
        }
    }
}

@Suite("Self-update", .timeLimit(.minutes(3)))
struct UpdateTests {
    static let seed = [UInt8](repeating: 42, count: 32)
    static var key: [UInt8] { Ed25519.isPublic(seed: seed) }
    static let pl = ApprovalList.platform
    static let logger = Logger(label: "test.update")

    /// `detail` goes to clients: without source paths from NIO errors (server session 37, seen on a local server).
    @Test func detailWithoutPaths() {
        let raw = "handshakeFailed(NIOSSL.BoringSSLError.sslError([Error: 268435581 error:1000007d:SSL routines:OPENSSL_internal:CERTIFICATE_VERIFY_FAILED at /Users/x/cinevia/.build/checkouts/swift-nio-ssl/Sources/CNIOBoringSSL/ssl/handshake.cc:320]))"
        let d = Updater.withoutPaths(raw)
        #expect(d == "handshakeFailed(NIOSSL.BoringSSLError.sslError([Error: 268435581 error:1000007d:SSL routines:OPENSSL_internal:CERTIFICATE_VERIFY_FAILED]))")
        #expect(Updater.withoutPaths("connectTimeout(NIOCore.TimeAmount(nanoseconds: 10000000000))") == "connectTimeout(NIOCore.TimeAmount(nanoseconds: 10000000000))")
    }

    @Test func versions() {
        #expect(Version.new("0.3.1", asValue: "0.3.0"))
        #expect(Version.new("0.10.0", asValue: "0.9.9"))
        #expect(Version.new("0.4.0", asValue: "0.4.0-rc.1"))
        #expect(!Version.new("0.4.0-rc.1", asValue: "0.4.0"))
        #expect(Version.new("0.4.0-rc.10", asValue: "0.4.0-rc.9"))
        #expect(Version.new("0.4.0-rc.1", asValue: "0.4.0-beta.2"))
        #expect(Version.new("1.0.0-rc.1", asValue: "0.3.0"))
        #expect(!Version.new("0.3.0", asValue: "0.3.0"))
        #expect(!Version.new("0.2.9", asValue: "0.3.0"))
        #expect(!Version.valid("0.3") && !Version.valid("v0.3.0") && !Version.valid("0.3.0-") && Version.valid("0.3.0-rc.1"))
    }

    static func archive(_ v: String, _ url: String, _ content: [UInt8], seed: [UInt8] = seed, platform: String = pl) -> ApprovalList.Archive {
        var a = ApprovalList.Archive(platform: platform, url: url, sha256: hex(SHA256.hash(content)).lowercased(), size: content.count, signature: "")
        ApprovalList.sign(&a, version: v, seed: seed)
        return a
    }

    static func list(_ e: [ApprovalList.Entry]) -> [UInt8] { Array(try! JSONEncoder().encode(ApprovalList.Listing(format: 1, approvals: e))) }

    @Test func listChoosesTheNewestForThePlatform() throws {
        let x = [UInt8](repeating: 1, count: 10)
        let l = Self.list([
            .init(version: "0.3.1", archive: [Self.archive("0.3.1", "http://a/1", x)]),
            .init(version: "0.5.0", archive: [Self.archive("0.5.0", "http://a/5", x, platform: "other-platform")]),
            .init(version: "0.4.0", date: "2026-12-01", hint: "new", archive: [Self.archive("0.4.0", "http://a/4", x)]),
            .init(version: "0.2.0", archive: [Self.archive("0.2.0", "http://a/2", x)]),
        ])
        let n = try #require(try ApprovalList.newest(l, current: "0.3.0", platform: Self.pl))
        #expect(n.0.version == "0.4.0" && n.1.url == "http://a/4")
        #expect(ApprovalList.signatureValid(n.1, version: "0.4.0", key: [Self.key]))
        // passed off as another version: signature does not match
        #expect(!ApprovalList.signatureValid(n.1, version: "0.4.1", key: [Self.key]))
        #expect(!ApprovalList.signatureValid(n.1, version: "0.4.0", key: ApprovalList.key))
        #expect(try ApprovalList.newest(l, current: "0.4.0", platform: Self.pl) == nil)
        #expect(throws: ApprovalList.Problem.self) { try ApprovalList.newest(Array("{\"format\":2,\"approvals\":[]}".utf8), current: "0.3.0", platform: Self.pl) }
        #expect(throws: ApprovalList.Problem.self) { try ApprovalList.newest(Array("<html>".utf8), current: "0.3.0", platform: Self.pl) }
    }

    /// An archive like scripts/build-linux.sh: folder `cinevia-<v>-<platform>` with binaries, `.sha256` and `web/`.
    /// The "binaries" are shell scripts that print `reports` as their version.
    /// `identifier`: archives from before the rename (server session 77) are named `filmhort-...`.  // language-check: german-data (old product name)
    static func buildArchive(_ v: String, in folder: String, reports: String? = nil, wrongSum: Bool = false,
                           identifier: String = Product.identifier) throws -> [UInt8] {
        let up = folder + "/build/\(identifier)-\(v)-\(pl)"
        try FileManager.default.createDirectory(atPath: up + "/web", withIntermediateDirectories: true)
        for name in ["server", "converter"] {
            let file = up + "/\(identifier)-\(name)-\(pl)"
            let content = Array("#!/bin/sh\necho \(reports ?? v)\n".utf8)
            try Posix.writeAtomic(file, content)
            chmod(file, 0o755)
            let sum = wrongSum ? String(repeating: "0", count: 64) : hex(SHA256.hash(content)).lowercased()
            try Posix.writeAtomic(file + ".sha256", Array("\(sum)  \(identifier)-\(name)-\(pl)\n".utf8))
        }
        try Posix.writeAtomic(up + "/web/index.html", Array("new \(v)".utf8))
        let target = folder + "/archive.tar.gz"
        let t = try Updater.run("/usr/bin/tar", ["-czf", target, "-C", folder + "/build", "\(identifier)-\(v)-\(pl)"])
        #expect(t.status == 0, "\(t.output)")
        return try #require(Posix.readFile(target, atMost: 1 << 24))
    }

    /// Installation in its own folder: `bin/cinevia-server`, `bin/cinevia-converter` (report 0.3.0), `web/`.
    static func installation(_ v: String) throws -> (program: String, web: String) {
        let bin = v + "/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: v + "/web", withIntermediateDirectories: true)
        for name in ["server", "converter"] {
            try Posix.writeAtomic(bin + "/\(Product.identifier)-\(name)", Array("#!/bin/sh\necho 0.3.0\n".utf8))
            chmod(bin + "/\(Product.identifier)-\(name)", 0o755)
        }
        try Posix.writeAtomic(v + "/web/index.html", Array("old".utf8))
        return (bin + "/\(Product.identifier)-server", v + "/web")
    }

    struct Run {
        var server: SmallServer
        var a: Updater
        var program: String
        var web: String
        var folder: String
        var events: NIOLockedValueBox<[Update]>
        var audit: NIOLockedValueBox<[String]>
    }

    /// Server with list (`/list.json`) and archive (`/archive.tar.gz`), updater with method `itself`.
    static func withRun(archive: (String) throws -> [UInt8], item: ((String, [UInt8]) -> ApprovalList.Archive)? = nil,
                        cancelAfter: Int? = nil, adjust: (inout Updater.Environment) -> Void = { _ in },
                        _ work: (Run) async throws -> Void) async throws {
        try await withTempDirectory { v in
            let s = try await SmallServer.start()
            defer { Task { await s.stop() } }
            let content = try archive(v)
            let url = s.url + "/archive.tar.gz"
            let ar = item?(url, content) ?? Self.archive("0.9.0", url, content)
            s.responses.withLockedValue {
                $0["/list.json"] = .init(body: Self.list([.init(version: "0.9.0", hint: "Test", archive: [ar])]))
                $0["/archive.tar.gz"] = .init(body: content, cancelAfter: cancelAfter)
            }
            let (program, web) = try Self.installation(v + "/inst")
            var u = Updater.Environment(channel: s.url + "/list.json", folder: v + "/data/update", version: "0.3.0",
                                           key: [Self.key], program: program, webFolder: web)
            u.underSystemd = false
            u.helperUnit = v + "/none.path"
            u.sleepFor = { _ in }   // do not really wait for the announcement before the restart (UpdateStreamTests)
            adjust(&u)
            let events = NIOLockedValueBox<[Update]>([]), audit = NIOLockedValueBox<[String]>([])
            let a = Updater(u, logger: Self.logger, report: { e in events.withLockedValue { $0.append(e) } },
                                  proto: { kind, _, _ in audit.withLockedValue { $0.append(kind) } })
            try await work(Run(server: s, a: a, program: program, web: web, folder: u.folder, events: events, audit: audit))
        }
    }

    static func text(_ p: String) -> String { String(decoding: Posix.readFile(p, atMost: 1 << 20) ?? [], as: UTF8.self) }

    /// The server still installs an archive under the old name (filmhort-0.9.0-..., before server session 77).  // language-check: german-data (old product name)
    @Test func archiveWithOldNames() async throws {
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0, identifier: LegacyV1.productId) }) { l in
            _ = await l.a.check()
            let (_, t) = try l.a.install(version: "0.9.0", from: "tok-1")
            await t.value
            #expect(l.a.snapshot.state == .done && l.a.snapshot.reason == nil, "\(l.a.snapshot)")
            #expect(Self.text(l.program).contains("echo 0.9.0"))
        }
    }

    @Test func selfSwapsWithFallbackFile() async throws {
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0) }) { l in
            #expect(l.a.method == .itself)
            #expect(l.a.snapshot.state == .none && l.a.available == nil)
            let s = await l.a.check()
            #expect(s.state == .available && s.available?.version == "0.9.0" && s.available?.hint == "Test" && s.lastChecked != nil)
            #expect(l.a.available == "0.9.0")
            #expect(throws: Updater.Rejection.none) { try l.a.install(version: "0.8.0", from: "tok-1") }
            let (running, t) = try l.a.install(version: "0.9.0", from: "tok-1")
            #expect(running.state == .running && running.step == "load")
            #expect(throws: Updater.Rejection.running) { try l.a.install(version: nil, from: "tok-1") }
            await t.value
            let e = l.a.snapshot
            #expect(e.state == .done && e.restartNeeded == true && e.reason == nil, "\(e)")
            #expect(e.hint?.contains("0.9.0") == true)
            #expect(Self.text(l.program).contains("echo 0.9.0") && Self.text(l.program + ".old").contains("echo 0.3.0"))
            let converter = (l.program as NSString).deletingLastPathComponent + "/\(Product.identifier)-converter"
            #expect(Self.text(converter).contains("echo 0.9.0") && Self.text(converter + ".old").contains("echo 0.3.0"))
            #expect(Self.text(l.web + "/index.html") == "new 0.9.0" && Self.text(l.web + ".old/index.html") == "old")
            #expect(FileManager.default.isExecutableFile(atPath: l.program))
            // cleaned up: no archive, nothing unpacked
            #expect(Posix.items(l.folder).sorted() == ["snapshot.json"], "\(Posix.items(l.folder))")
            #expect(l.audit.withLockedValue { $0 } == ["update", "update_done"])
            let steps = l.events.withLockedValue { $0.map { "\($0.state.rawValue)/\($0.step ?? "-")" } }
            #expect(steps.first == "available/-" && steps.contains("running/check") && steps.contains("running/install") && steps.last == "done/-", "\(steps)")
            // Start with the old version (not restarted yet): restart still needed
            let old = Updater(l.a.environment, logger: Self.logger)
            #expect(old.snapshot.state == .done && old.snapshot.restartNeeded == true)
            // new start with the new version: done, no restart needed anymore
            var u = l.a.environment
            u.version = "0.9.0"
            let new = Updater(u, logger: Self.logger)
            #expect(new.snapshot.state == .done && new.snapshot.restartNeeded == nil && new.snapshot.hint == nil && new.available == nil, "\(new.snapshot)")
        }
    }

    @Test func underSystemdRestart() async throws {
        let restart = NIOLockedValueBox(0)
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0) }, adjust: { u in
            u.underSystemd = true
            u.restart = { restart.withLockedValue { $0 += 1 } }
        }) { l in
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(restart.withLockedValue { $0 } == 1)
            #expect(l.a.snapshot.state == .running && l.a.snapshot.step == "restart")
            var u = l.a.environment
            u.version = "0.9.0"
            #expect(Updater(u, logger: Self.logger).snapshot.state == .done)
        }
    }

    @Test func wrongChecksum() async throws {
        // Signature valid, but over a different checksum: the downloaded archive does not match
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0) },
                               item: { url, content in Self.archive("0.9.0", url, content + [0]) }) { l in
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            let s = l.a.snapshot
            #expect(s.state == .failed && s.reason == .checksumWrong, "\(s)")
            #expect(Self.text(l.program).contains("echo 0.3.0") && !FileManager.default.fileExists(atPath: l.program + ".old"))
            #expect(Posix.items(l.folder) == ["snapshot.json"])
            #expect(l.a.available == "0.9.0")
            #expect(l.audit.withLockedValue { $0 } == ["update", "update_failed"])
        }
    }

    @Test func wrongSumOneBinariesInArchive() async throws {
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0, wrongSum: true) }) { l in
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(l.a.snapshot.reason == .checksumWrong && Self.text(l.program).contains("echo 0.3.0"))
        }
    }

    @Test func wrongSignatureLoadsNot() async throws {
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0) },
                               item: { url, content in Self.archive("0.9.0", url, content, seed: [UInt8](repeating: 9, count: 32)) }) { l in
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(l.a.snapshot.state == .failed && l.a.snapshot.reason == .signatureWrong)
            #expect(!l.server.fetches.withLockedValue { $0 }.contains("/archive.tar.gz"))
            #expect(Self.text(l.program).contains("echo 0.3.0"))
        }
    }

    @Test func cancelOnLoad() async throws {
        try await Self.withRun(archive: { _ in (0..<(3 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 7) } }, cancelAfter: 1 << 20) { l in
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            let s = l.a.snapshot
            #expect(s.state == .failed && s.reason == .loadCanceled, "\(s)")
            #expect(Posix.items(l.folder) == ["snapshot.json"])
            // retrying works (nothing hangs)
            l.server.responses.withLockedValue { $0["/archive.tar.gz"]?.cancelAfter = nil }
            await (try l.a.install(version: "0.9.0", from: "tok-1")).1.value
            #expect(l.a.snapshot.reason == .approvalInvalid, "no tar.gz: \(l.a.snapshot)")
        }
    }

    @Test func newVersionFailsToStart() async throws {
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0, reports: "broken") }) { l in
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(l.a.snapshot.reason == .newVersionFailsToStart && Self.text(l.program).contains("echo 0.3.0"))
            #expect(Self.text(l.web + "/index.html") == "old")
        }
    }

    /// As root `/usr/bin/true` is writable, the method is then `itself` (final probe in the container, server session 83).
    @Test(.enabled(if: !Posix.isRoot)) func manualNamesDenCommand() async throws {
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0) }, adjust: { u in u.program = "/usr/bin/true" }) { l in
            #expect(l.a.method == .manual)
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            let s = l.a.snapshot
            #expect(s.state == .failed && s.reason == .installNotPossible)
            #expect(s.hint?.contains("update.sh --from") == true && s.hint?.contains(l.folder) == true, "\(s.hint ?? "-")")
            #expect(Posix.items(l.folder).contains("\(Product.identifier)-0.9.0-\(Self.pl).tar.gz"))
        }
    }

    @Test func automaticOverDenHelper() async throws {
        try await Self.withRun(archive: { try Self.buildArchive("0.9.0", in: $0) }, adjust: { u in
            u.underSystemd = true
            u.helperUnit = u.folder + "/../helper.path"
            try? FileManager.default.createDirectory(atPath: u.folder, withIntermediateDirectories: true)
            try? Posix.writeAtomic(u.helperUnit, Array("[Path]\nPathExists=\(u.folder)/job.json\n".utf8))
        }) { l in
            #expect(l.a.method == .automatic)
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(l.a.snapshot.state == .running && l.a.snapshot.step == "install")
            let job = try JSONDecoder().decode(Updater.Job.self, from: Data(try #require(Posix.readFile(l.folder + "/job.json", atMost: 4096))))
            #expect(job.version == "0.9.0" && job.platform == Self.pl && Posix.info(job.archive) != nil)
            #expect(Self.text(l.program).contains("echo 0.3.0"))
            // Helper reports an error (rollback): failed with its reason
            try Posix.writeAtomic(l.folder + "/result.json", Array(#"{"version":"0.9.0","ok":false,"reason":"new_version_fails_to_start","detail":"health 503"}"#.utf8))
            await l.a.tick(hour: 12)
            #expect(l.a.snapshot.state == .failed && l.a.snapshot.reason == .newVersionFailsToStart && l.a.snapshot.detail == "health 503")
            #expect(Posix.info(l.folder + "/result.json") == nil && Posix.info(job.archive) == nil)
            // no result after the wait time: failed
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            l.a.helperResultCheck(now: Posix.now + l.a.environment.helperWait + 1)
            #expect(l.a.snapshot.state == .failed && l.a.snapshot.reason == .installFailed)
            #expect(Posix.info(l.folder + "/job.json") == nil)
            // third run; the helper starts the new version, which reports done
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            var u = l.a.environment
            u.version = "0.9.0"
            let new = Updater(u, logger: Self.logger)
            #expect(new.snapshot.state == .done && new.snapshot.version == "0.9.0")
        }
    }

    @Test func channelUnreachableAndTick() async throws {
        try await withTempDirectory { v in
            let counter = NIOLockedValueBox(0)
            var u = Updater.Environment(channel: "http://127.0.0.1:9/list.json", folder: v + "/a", version: "0.3.0", program: "")
            u.fetch = { _, _ in counter.withLockedValue { $0 += 1 }; throw Fetch.Problem.canceled }
            let a = Updater(u, logger: Self.logger)
            await a.tick(hour: 12)
            #expect(counter.withLockedValue { $0 } == 0)
            await a.tick(hour: 3)
            #expect(counter.withLockedValue { $0 } == 1)
            #expect(a.snapshot.state == .none && a.snapshot.reason == .channelUnreachable && a.snapshot.lastChecked == nil)
            await a.tick(hour: 4)
            #expect(counter.withLockedValue { $0 } == 1, "at most once a day")
            await a.tick(now: Posix.now + 21 * 3600, hour: 3)
            #expect(counter.withLockedValue { $0 } == 2)
            // Channel off: nothing
            var off = u
            off.channel = ""
            let b = Updater(off, logger: Self.logger)
            await b.tick(hour: 3)
            #expect(b.snapshot.channel == nil && counter.withLockedValue { $0 } == 2)
            #expect(throws: Updater.Rejection.channelFrom) { try b.install(version: nil, from: "t") }
        }
    }

    /// Brief 64 item 1: as long as there has never been an approval list, a 404 from the channel is not a fault (on the Pi
    /// the only warning of the week, the same every night): once per start as `notice`, quiet afterwards. Everything else
    /// and a 404 after a list was already read stay `warning`; the snapshot names the reason in every case.
    @Test func stillNoApprovalOnlyOnceAndQuiet() async throws {
        try await withTempDirectory { v in
            let s = try await SmallServer.start()
            defer { Task { await s.stop() } }
            let transcript = Transcript()
            let logger = Logger(label: "test.update.404") { _ in TranscriptHandler(transcript: transcript) }
            let u = Updater.Environment(channel: s.url + "/list.json", folder: v + "/a", version: "0.3.0", key: [Self.key], program: "")
            func lines(_ level: String) -> [String] { transcript.all.filter { $0.hasPrefix(level + ":") && $0.contains("Update:") } }

            // 1. never read a list, 404 (real fetch via `standardFetch`): one notice, no warning
            let a = Updater(u, logger: logger)
            for _ in 0..<3 { await a.check() }
            #expect(lines("notice").count == 1 && lines("notice").first?.contains("no approval published yet") == true, "\(transcript.all)")
            #expect(lines("warning").isEmpty, "\(transcript.all)")
            // the snapshot keeps saying so (GET /update, /settings)
            #expect(a.snapshot.state == .none && a.snapshot.reason == .channelUnreachable && a.snapshot.lastChecked == nil)
            #expect(a.snapshot.detail?.hasSuffix("/list.json: HTTP 404") == true, "\(a.snapshot.detail ?? "-")")

            // 2. after a restart exactly once again
            let b = Updater(u, logger: logger)
            await b.check(); await b.check()
            #expect(lines("notice").count == 2 && lines("warning").isEmpty, "\(transcript.all)")

            // 3. other responses stay warnings, even without a list ever read: 503, broken content
            s.responses.withLockedValue { $0["/list.json"] = .init(status: 503, body: Array("later".utf8)) }
            await b.check()
            #expect(lines("warning").count == 1 && lines("warning").last?.contains("HTTP 503") == true, "\(transcript.all)")
            s.responses.withLockedValue { $0["/list.json"] = .init(body: Array("<html>".utf8)) }
            await b.check()
            #expect(lines("warning").count == 2 && b.snapshot.reason == .approvalInvalid, "\(transcript.all)")

            // 4. a list read (empty: nothing new), then 404: warning, every time, also after a restart
            s.responses.withLockedValue { $0["/list.json"] = .init(body: Self.list([])) }
            await b.check()
            #expect(b.snapshot.lastChecked != nil && b.snapshot.reason == nil && lines("warning").count == 2)
            s.responses.withLockedValue { $0["/list.json"] = nil }
            await b.check(); await b.check()
            #expect(lines("warning").count == 4 && lines("warning").last?.contains("HTTP 404") == true, "\(transcript.all)")
            let c = Updater(u, logger: logger)
            await c.check()
            #expect(lines("warning").count == 5 && lines("notice").count == 2, "\(transcript.all)")
        }
    }

    @Test func http() async throws {
        try await HTTPTests.withServer { u in
            #expect(try await HTTPTests.curl(u, "/api/v2/update", register: false).status == 401)
            let g = try await HTTPTests.curl(u, "/api/v2/update")
            #expect(g.status == 200)
            let s = try JSON.decode(Update.self, g.body)
            #expect(s.version == Product.version && s.channel == nil)
            let e = try await HTTPTests.curl(u, "/api/v2/update/install", ["-X", "POST", "-d", #"{"version":"0.0.0-check"}"#])
            #expect(e.status == 409 && String(decoding: e.body, as: UTF8.self).contains("no_update"))
            #expect(try await HTTPTests.curl(u, "/api/v2/update/check", ["-X", "POST"]).status == 200)
            #expect(try await HTTPTests.curl(u, "/api/v2/update", ["-X", "DELETE"]).status == 405)
        }
    }
}
