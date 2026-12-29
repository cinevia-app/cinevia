import CineviaProtocol
import Foundation
import Logging
import NIOCore
import NIOPosix
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Access from the internet switched at runtime (AwayAccess.swift, `PATCH /away`).
@Suite("Away switch", .serialized, .timeLimit(.minutes(5)))
struct AwaySwitchTests {
    private static let json = ["-X", "PATCH", "-H", "content-type: application/json", "--data-binary"]
    private static let quiet = Logger(label: "test") { _ in SwiftLogNoOpLogHandler() }

    /// A port nobody uses right now.
    private static func freePort() async throws -> Int {
        let c = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: "127.0.0.1", port: 0).get()
        defer { c.close(promise: nil) }
        return try #require(c.localAddress?.port)
    }

    private static func withSwitch(_ work: (H.Environment) async throws -> Void) async throws {
        try await H.withServer { u in
            let material = try Certificate.load(directory: u.base + "/tls", certificate: nil, key: nil, hostname: "test")
            let context = try Server.tlsContext(material), s = u.services
            var k = Configuration()
            k.port = try #require(u.channel.localAddress?.port)
            await s.away.start(configuration: k, path: u.base + "/away.json", logger: quiet) { port, door in
                try await Server.start(address: "127.0.0.1", port: port, services: s, tls: context, group: MultiThreadedEventLoopGroup.singleton,
                                       entrance: .away, door: door)
            }
            try await work(u)
            _ = try await s.away.change(AwayChange(enabled: false))
        }
    }

    private static func patch(_ u: H.Environment, _ body: String) async throws -> (status: Int, info: AwayInfo?, text: String) {
        let r = try await H.curl(u, "/api/v2/away", json + [body])
        return (r.status, try? H.decoder.decode(AwayInfo.self, from: Data(r.body)), String(decoding: r.body, as: UTF8.self))
    }

    /// HTTP status on that port, 0 = nothing answers.
    private static func ask(_ port: Int, _ path: String, token: String) async throws -> Int {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-sk", "--max-time", "5", "-o", "/dev/null", "-w", "%{http_code}", "-H", "Authorization: Bearer \(token)", "https://127.0.0.1:\(port)\(path)"]
        p.standardOutput = out
        try p.run()
        while p.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        return Int(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) ?? 0
    }

    @Test func onOtherPortOff() async throws {
        try await Self.withSwitch { u in
            let (_, guest) = try u.services.access.create(name: "Guest", permissions: [.read, .play], away: true, now: Posix.now)
            let before = try H.decoder.decode(AwayInfo.self, from: Data(try await H.curl(u, "/api/v2/away").body))
            #expect(before.port == nil && before.suggestedPort == 48443)
            let one = try await Self.freePort()
            let on = try await Self.patch(u, #"{"enabled":true,"port":\#(one),"addresses":["home.example.org"]}"#)
            #expect(on.status == 200 && on.info?.port == one && on.info?.addresses == ["home.example.org:\(one)"], "\(on.text)")
            #expect(try await Self.ask(one, "/api/v2/titles", token: guest) == 200)
            // the switch itself does not exist there, whatever the token may do at home
            #expect(try await Self.ask(one, "/api/v2/away", token: u.token) != 200)
            #expect(try #require(Posix.fileStatus(u.base + "/away.json")).st_mode & 0o777 == 0o600)
            // nothing different: nothing happens
            #expect(try await u.services.away.change(AwayChange(enabled: true)) == false)

            // the address follows the port
            let two = try await Self.freePort()
            let moved = try await Self.patch(u, #"{"port":\#(two)}"#)
            #expect(moved.info?.addresses == ["home.example.org:\(two)"], "\(moved.text)")
            #expect(try await Self.ask(one, "/api/v2/titles", token: guest) == 0)
            #expect(try await Self.ask(two, "/api/v2/titles", token: guest) == 200)

            let off = try await Self.patch(u, #"{"enabled":false}"#)
            #expect(off.info?.port == nil && off.info?.addresses == ["home.example.org"] && off.info?.suggestedPort == two, "\(off.text)")
            #expect(try await Self.ask(two, "/api/v2/titles", token: guest) == 0)
            #expect(u.services.awayPlace == nil && u.services.awayCheck.port == nil)
        }
    }

    /// Whatever is refused leaves everything as it was.
    @Test func refused() async throws {
        try await Self.withSwitch { u in
            let port = try await Self.freePort(), home = try #require(u.channel.localAddress?.port)
            #expect(try await Self.patch(u, #"{"enabled":true,"port":\#(port)}"#).status == 200)
            let taken = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: "127.0.0.1", port: 0).get()
            let busy = try #require(taken.localAddress?.port)
            let r = try await Self.patch(u, #"{"port":\#(busy)}"#)
            #expect(r.status == 409 && r.text.contains("away_port_busy"), "\(r.text)")
            try await taken.close()
            for (body, code) in [(#"{"port":\#(home)}"#, "away_port_range"), (#"{"port":443}"#, "away_port_range"), (#"{"port":70000}"#, "away_port_range"),
                                 (#"{"addresses":["https://x.example"]}"#, "away_address"), (#"{"addresses":["a.example","b.example","c.example","d.example","e.example"]}"#, "away_address"),
                                 (#"{"addresses":["192.168.1.5"]}"#, "away_address_local"), (#"{"addresses":["nas"]}"#, "away_address_local"),
                                 (#"{"addresses":["nas.local:443"]}"#, "away_address_local"), (#"{"addresses":["nas.fritz.box"]}"#, "away_address_local"),
                                 (#"{"addresses":["[fd00::1]"]}"#, "away_address_local"), (#"{"enable":false}"#, "value_unknown_known")] {
                let r = try await Self.patch(u, body)
                #expect(r.status == 400 && r.text.contains("\"\(code)\""), "\(body): \(r.text)")
            }
            let (_, guest) = try u.services.access.create(name: "Guest", permissions: [.read, .play, .control], now: Posix.now)
            do { let r = try await H.curl(u, "/api/v2/away", ["-H", "Authorization: Bearer \(guest)"] + Self.json + [#"{"enabled":false}"#], register: false).status; #expect(r == 403) }
            do { let r = try await H.curl(u, "/api/v2/away", Self.json + [#"{"enabled":false}"#], register: false).status; #expect(r == 401) }
            #expect(u.services.away.setting == AwayAccess.Setting(enabled: true, port: port))
            #expect(try await Self.ask(port, "/api/v2/titles", token: guest) == 401)
        }
    }

    /// Switching off ends what is running, not only what comes next.
    @Test func offEndsTheMovie() async throws {
        try await Self.withSwitch { u in
            let port = try await Self.freePort(), file = try #require(u.ids["gross.m2ts"])
            #expect(try await Self.patch(u, #"{"enabled":true,"port":\#(port)}"#).status == 200)
            let (_, guest) = try u.services.access.create(name: "Guest", permissions: [.read, .play], away: true, now: Posix.now)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-sk", "--http1.1", "--limit-rate", "200k", "--max-time", "60", "-o", "/dev/null", "-H", "Authorization: Bearer \(guest)", "https://127.0.0.1:\(port)/api/v2/files/\(file)/stream"]
            try p.run()
            defer { if p.isRunning { p.terminate() } }
            try await Task.sleep(for: .seconds(1))
            #expect(p.isRunning)
            #expect(try await Self.patch(u, #"{"enabled":false}"#).status == 200)
            // curl with --limit-rate notices the end up to 5 s later
            for _ in 0..<200 where p.isRunning { try await Task.sleep(for: .milliseconds(50)) }
            #expect(!p.isRunning)
        }
    }

    /// Several at once: one port is open in the end, the one that is reported.
    @Test func atOnce() async throws {
        try await Self.withSwitch { u in
            var ports: [Int] = []
            for _ in 0..<4 { ports.append(try await Self.freePort()) }
            let away = u.services.away
            await withTaskGroup(of: Void.self) { g in
                for p in ports { g.addTask { _ = try? await away.change(AwayChange(enabled: true, port: p)) } }
            }
            var open: [Int] = []
            for p in Set(ports) where try await Self.ask(p, "/api/v2/titles", token: u.token) != 0 { open.append(p) }
            #expect(open == [away.checker.port])
        }
    }

    @Test func afterARestart() async throws {
        try await withTempDirectory { v in
            let path = v + "/away.json"
            let opened = Opened()
            let open: AwayAccess.Open = { port, _ in
                await opened.add(port)
                return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: "127.0.0.1", port: 0).get()
            }
            func start(_ k: Configuration, _ open: AwayAccess.Open?) async -> AwayAccess {
                let a = AwayAccess()
                await a.start(configuration: k, path: path, logger: Self.quiet, open: open)
                return a
            }
            var k = Configuration()
            #expect(await start(k, open).checker.port == nil)
            k.awayPort = 48444
            k.awayAddresses = ["home.example.org"]
            let fromFile = await start(k, open)
            #expect(fromFile.place?.addresses == ["home.example.org:48444"])
            // switched off in the web interface: configuration.json no longer opens it
            #expect(try await fromFile.change(AwayChange(enabled: false)))
            #expect(await start(k, open).checker.port == nil)
            #expect(try await fromFile.change(AwayChange(enabled: true, port: 50443)))
            #expect(await start(Configuration(), open).place?.addresses == ["home.example.org:50443"])
            // damaged: closed, not back to the configuration
            try Data("{".utf8).write(to: URL(fileURLWithPath: path))
            #expect(await start(k, open).checker.port == nil)
            // without TLS never
            try FileManager.default.removeItem(atPath: path)
            let plain = await start(k, nil)
            #expect(plain.checker.port == nil && plain.suggestedPort == nil)
            await #expect(throws: AwayAccess.Problem.self) { try await plain.change(AwayChange(enabled: true)) }
            #expect(await opened.all == [48444, 50443, 50443])
        }
    }

    private actor Opened { var all: [Int] = []; func add(_ p: Int) { all.append(p) } }
}
