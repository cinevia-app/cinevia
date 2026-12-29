import CineviaProtocol
import Foundation
import Logging
import NIOCore
import NIOPosix
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Check from outside whether the router lets the away port through (HTTP/Requests+Away.swift).
@Suite("Away check", .serialized, .timeLimit(.minutes(5)))
struct AwayCheckTests {
    static let key = "7ERbAYFCrst4BrZBx/zn0vTQBdaKg2WYep/dCaAL/Do="

    private func run(_ json: String, status: Int = 200, addresses: [String] = ["203.0.113.7:48443"]) async -> AwayCheck {
        let c = AwayChecker(port: 48443, url: "https://check.example/v1/check", fetch: { _, _ in Fetch.Response(status: status, body: Array(json.utf8)) })
        return await c.run(url: c.url!, port: 48443, addresses: addresses, ownKey: Self.key)
    }

    private func answer(_ result: String, address: String = "203.0.113.7", port: Int = 48443, key: String? = nil) -> String {
        #"{"address":"\#(address)","port":\#(port),"result":"\#(result)"\#(key.map { #","key":"\#($0)""# } ?? "")}"#
    }

    @Test func results() async {
        #expect(await run(answer("answer", key: Self.key)) == AwayCheck(status: .reachable, address: "203.0.113.7", port: 48443))
        #expect(await run(answer("answer", key: "AAAA")).status == .otherDevice)
        #expect(await run(answer("no_tls")).status == .otherDevice)
        for r in ["refused", "timeout", "unreachable"] { #expect(await run(answer(r)).status == .closed) }
        // reachable, but the invitation would lead elsewhere: other address, other port, nothing configured
        for a in [["203.0.113.8:48443"], ["203.0.113.7:443"], []] {
            #expect(await run(answer("answer", key: Self.key), addresses: a).status == .otherAddress)
        }
        #expect(await run(answer("answer", address: "2001:db8::7", key: Self.key), addresses: ["[2001:db8:0::7]:48443"]).status == .reachable)
    }

    /// The service's answer is foreign input: nothing of it gets through that is not an address.
    @Test func unusableAnswers() async {
        for j in ["", "[]", "{}", answer("answer"), answer("else"), answer("answer", port: 1, key: Self.key), answer("answer", address: "<b>x</b>", key: Self.key),
                  answer("answer", address: "example.org", key: Self.key)] {
            #expect(await run(j) == AwayCheck(status: .unavailable, port: 48443), "\(j)")
        }
        #expect(await run("{}", status: 429).status == .tooMany)
        #expect(await run(answer("answer", key: Self.key), status: 503).status == .unavailable)
    }

    @Test func portFromTheAddress() {
        var c = AwayChecker(port: 48443)
        #expect(c.outside([]) == 48443 && c.outside(["home.example:443"]) == 443 && c.outside(["home.example"]) == 48443)
        c.port = nil
        #expect(c.outside([]) == nil)
    }

    @Test func familyIsChosen() {
        #expect(AwayPlace.resolve("203.0.113.7", AF_INET) == ["203.0.113.7"])
        #expect(AwayPlace.resolve("203.0.113.7", AF_INET6).isEmpty)
        #expect(AwayPlace.resolve("localhost", AF_INET).contains("127.0.0.1"))
        // a name with both families still gets a code
        #expect(AwayPlace(addresses: ["localhost:48443"]).forCode()?.address == [127, 0, 0, 1])
    }

    @Test func routes() async throws {
        let sent = Sent()
        try await H.withServer(adjust: { s, _ in
            s.awayPlace = AwayPlace(addresses: ["203.0.113.7:443"])
            let key = s.keyFingerprint ?? ""
            s.awayCheck = AwayChecker(port: 48443, url: "https://check.example/v1/check", fetch: { url, body in
                await sent.add(url + " " + String(decoding: body, as: UTF8.self))
                return Fetch.Response(status: 200, body: Array(#"{"address":"203.0.113.7","port":443,"result":"answer","key":"\#(key)"}"#.utf8))
            })
        }) { u in
            let info = try H.decoder.decode(AwayInfo.self, from: Data(try await H.curl(u, "/api/v2/away").body))
            #expect(info == AwayInfo(port: 48443, addresses: ["203.0.113.7:443"], checkService: "check.example", approval: false))
            #expect(await sent.all.isEmpty)
            do { let r = try await H.curl(u, "/api/v2/away/check", ["-X", "POST"], register: false).status; #expect(r == 401) }
            let (_, guest) = try u.services.access.create(name: "Guest", permissions: [.read, .play, .control], now: Posix.now)
            do { let r = try await H.curl(u, "/api/v2/away/check", ["-X", "POST", "-H", "Authorization: Bearer \(guest)"], register: false).status; #expect(r == 403) }
            #expect(await sent.all.isEmpty)
            let r = try await H.curl(u, "/api/v2/away/check", ["-X", "POST"])
            let c = try H.decoder.decode(AwayCheck.self, from: Data(r.body))
            #expect(c == AwayCheck(status: .reachable, address: "203.0.113.7", port: 443))
            // exactly this leaves the house, nothing else
            #expect(await sent.all == [#"https://check.example/v1/check {"port":443}"#])
        }
    }

    @Test func defaultServiceAndOff() throws {
        #expect(Configuration().awayCheck == "https://reach.juergenkoller.software/v1/check")
        try Configuration().check()
        var k = Configuration()
        k.awayCheck = ""
        try k.check()
    }

    /// The configured service reaches the checker, an empty entry leaves none; neither asks anything by itself.
    @Test func fromConfiguration() async {
        for (entry, expected) in [(Configuration().awayCheck, Optional(Configuration().awayCheck)), ("", nil)] {
            var k = Configuration()
            k.awayCheck = entry
            let away = AwayAccess()
            await away.start(configuration: k, path: nil, logger: Logger(label: "test"), open: nil)
            #expect(away.checker.url == expected)
        }
    }

    @Test func offWithoutAwayPort() async throws {
        try await H.withServer { u in
            let r = try await H.curl(u, "/api/v2/away/check", ["-X", "POST"])
            #expect(r.status == 409)
            let info = try H.decoder.decode(AwayInfo.self, from: Data(try await H.curl(u, "/api/v2/away").body))
            #expect(info == AwayInfo(approval: false))
        }
    }

    @Test func onlyHTTPS() throws {
        var k = Configuration()
        k.awayPort = 48443
        k.awayCheck = "http://check.example/v1/check"
        #expect(throws: ConfigurationError.self) { try k.check() }
        k.awayCheck = "https://check.example/v1/check"
        try k.check()
    }

    private actor Sent { var all: [String] = []; func add(_ s: String) { all.append(s) } }
}
