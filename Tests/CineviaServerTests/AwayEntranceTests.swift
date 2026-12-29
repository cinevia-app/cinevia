import CineviaProtocol
import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP1
import NIOPosix
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// The port for access from the internet (HTTP/AwayEntrance.swift).
@Suite("Away entrance", .serialized, .timeLimit(.minutes(5)))
struct AwayEntranceTests {
    /// The test server plus an away port; `away` is the environment that talks to it.
    static func withAway(adjust: ((inout Services) -> Void)? = nil, _ work: (_ home: HTTPTests.Environment, _ away: HTTPTests.Environment) async throws -> Void) async throws {
        try await H.withServer(adjust: { s, _ in
            s.invitations = Invitations(rounds: 2)
            s.awayPlace = AwayPlace(addresses: ["203.0.113.7:48443"])
            adjust?(&s)
        }) { u in
            let material = try Certificate.load(directory: u.base + "/tls", certificate: nil, key: nil, hostname: "test")
            var s = u.services
            s.connections = .awayDefault()
            let channel = try await Server.start(address: "127.0.0.1", port: 0, services: s, tls: try Server.tlsContext(material),
                                                 group: MultiThreadedEventLoopGroup.singleton, entrance: .away)
            let (_, secret) = try u.services.access.create(name: "Guest", permissions: Permission.allCases, away: true, now: Posix.now)
            let a = H.Environment(base: u.base, channel: channel, pin: u.pin, ids: u.ids, services: s, token: secret, transcript: u.transcript)
            do { try await work(u, a) } catch { try? await channel.close(); throw error }
            try await channel.close()
        }
    }

    private static let open: Set<String> = [
        "GET /server", "GET /titles", "GET /genres", "GET /series", "GET /series/{series_id}/episodes",
        "GET /series/{series_id}/images/{image_kind}", "GET /titles/{title_id}", "GET /titles/{title_id}/variants",
        "GET /titles/{title_id}/images/{image_kind}", "GET /files/{file_id}", "GET /files/{file_id}/stream",
        "GET /files/{file_id}/hls/{hls_path}", "GET /files/{file_id}/content/{inner_path}", "GET /files/{file_id}/title-stream",
        "GET /files/{file_id}/chapters", "GET /files/{file_id}/offset", "GET /files/{file_id}/subtitles",
        "GET /files/{file_id}/subtitles/{track}", "GET /files/{file_id}/subtitles/{track}/images/{number}",
        "GET /progress", "GET /progress/{title_id}", "PUT /progress/{title_id}", "DELETE /progress/{title_id}",
        "GET /lists/{list}", "GET /lists/{list}/{title_id}", "PUT /lists/{list}/{title_id}", "DELETE /lists/{list}/{title_id}",
        "GET /me", "POST /me/renew", "POST /playback/negotiate",
        "POST /invitations/challenge", "POST /invitations/redeem",
    ]

    /// Every operation of the specification: a new route is closed until somebody adds it to this list on purpose.
    @Test func onlyTheseRoutesExist() throws {
        var found: Set<String> = []
        let operations = try PermissionMatrixTests.operations().keys
        for op in operations {
            let p = op.split(separator: " ", maxSplits: 1).map(String.init)
            let path = p[1].split(separator: "/").map { $0.hasPrefix("{") ? "x" : String($0) }.joined(separator: "/")
            guard let t = Target(uri: "/api/v2/" + path) else { continue }
            if t.reachableAway(HTTPMethod(rawValue: p[0])) { found.insert(op) }
        }
        found = found.filter { !$0.hasPrefix("HEAD ") }
        #expect(found.subtracting(Self.open).sorted() == [], "open, but not expected")
        #expect(Self.open.subtracting(found).sorted() == [], "expected, but closed")
    }

    @Test func managementDoesNotExistAway() async throws {
        try await Self.withAway { home, away in
            // the token has every permission; at home these answer, away they do not exist
            do { let r = try await H.curl(home, "/api/v2/tokens").status; #expect(r == 200) }
            for p in ["/api/v2/tokens", "/api/v2/settings", "/api/v2/audit", "/api/v2/sources", "/api/v2/health", "/api/v2/metrics",
                      "/api/v2/pairing", "/api/v2/invitations", "/api/v2/invitations/inv-1", "/api/v2/devices", "/api/v2/jobs", "/api/v2/events", "/api/v2/export", "/api/v2/profiles",
                      "/api/v2/%74okens", "/api/v2//tokens", "/api/v1/titles", "/web/", "/mcp", "/"] {
                do { let r = try await H.curl(away, p).status; #expect(r == 404, "\(p)") }
            }
            for p in ["/api/v2/setup", "/api/v2/pairing", "/api/v2/tokens", "/mcp"] {
                do { let r = try await H.curl(away, p, ["-H", "Content-Type: application/json", "--data", "{}"], register: false).status; #expect(r == 404, "\(p)") }
            }
            // the upload is recognized before the router
            do { let r = try await H.curl(away, "/api/v2/jobs/job-1/result", ["-X", "PUT", "--data-binary", "abc", "-H", "Content-Type: video/mp4"]).status; #expect(r == 404) }
        }
    }

    @Test func onlyReleasedTokens() async throws {
        try await Self.withAway { home, away in
            do { let r = try await H.curl(away, "/api/v2/server", register: false).status; #expect(r == 401) }
            do { let r = try await H.curl(away, "/api/v2/titles", register: false).status; #expect(r == 401) }
            // a token from home, even with all permissions, does not count
            do { let r = try await H.curl(away, "/api/v2/titles", ["-H", "Authorization: Bearer \(home.token)"], register: false).status; #expect(r == 401) }
            do { let r = try await H.curl(away, "/api/v2/titles").status; #expect(r == 200) }
            do { let r = try await H.curl(away, "/api/v2/server").status; #expect(r == 200) }
            let me = String(decoding: try await H.curl(away, "/api/v2/me").body, as: UTF8.self)
            #expect(me.contains("read") && me.contains("play") && !me.contains("manage") && !me.contains("control"), "\(me)")
            let file = try #require(away.ids["klein.mkv"])
            do { let r = try await H.curl(away, "/api/v2/files/\(file)/stream").body.count; #expect(r == 1000) }
            // short-lived media access: only from a released token
            let access = away.services.access
            let number = try #require(AccessGrant.number(file, prefix: "dat-"))
            let ofHome = try #require(try access.check(home.token, now: Posix.now)), ofAway = try #require(try access.check(away.token, now: Posix.now))
            for (t, status) in [(ofHome, 401), (ofAway, 200)] {
                let z = access.media.issue(file: number, token: t.number, now: Posix.now)
                do { let r = try await H.curl(away, "/api/v2/files/\(file)/stream?access=\(z)", register: false).status; #expect(r == status) }
            }
        }
    }

    /// Numbers at the edge of what fits, in every place a stranger or a guest can put one: the server must answer each request.
    /// `limit=9223372036854775807` ended the whole process, without any token.
    @Test func hugeNumbersDoNotEndTheServer() async throws {
        try await Self.withAway { home, away in
            let file = try #require(away.ids["klein.mkv"]), big = try #require(away.ids["gross.m2ts"])
            let numbers = ["9223372036854775807", "9223372036854775808", "-9223372036854775808", "18446744073709551615", "1e308", "nan", "4294967296"]
            for n in numbers {
                for e in [home, away] {
                    _ = try await H.curl(e, "/api/v2/server?limit=\(n)", register: false)
                    _ = try await H.curl(e, "/api/v2/invitations/challenge?limit=\(n)", ["-X", "POST"], register: false)
                }
                for p in ["/titles?limit=\(n)", "/titles?after=s\(n)", "/titles?series=\(n)", "/titles?year=\(n)&year_from=\(n)&year_to=\(n)", "/progress?after=s\(n)", "/progress?limit=\(n)",
                          "/lists/watchlist?after=s\(n)", "/series?after=s\(n)", "/series?limit=\(n)", "/series/ser-\(n)/episodes?season=\(n)", "/series/ser-\(n)/images/poster?width=\(n)",
                          "/genres?limit=\(n)", "/titles/tit-\(n)", "/titles/tit-\(n)/variants", "/titles/tit-1/images/poster?width=\(n)&height=\(n)", "/progress/tit-\(n)", "/files/dat-\(n)",
                          "/files/dat-\(n)/stream"] + [file, big].flatMap({ f in
                              ["/files/\(f)/stream?location=\(n)", "/files/\(f)/title-stream?title=\(n)&start=\(n)&playlist=\(n)&angle=\(n)", "/files/\(f)/hls/index.m3u8?angle=\(n)&title=\(n)&start=\(n)",
                               "/files/\(f)/hls/video-\(n).m4s", "/files/\(f)/hls/v-\(n).m4s", "/files/\(f)/hls/a\(n)-\(n).m4s", "/files/\(f)/chapters?title=\(n)", "/files/\(f)/offset?track=\(n)&title=\(n)",
                               "/files/\(f)/subtitles/\(n)", "/files/\(f)/subtitles/\(n)?from=\(n)&to=\(n)&offset=\(n)", "/files/\(f)/subtitles/1/images/\(n)"] }) {
                    let r = try await H.curl(away, "/api/v2" + p)
                    #expect(r.status != 0, "\(p)")
                }
                for range in ["\(n)-", "0-\(n)", "\(n)-\(n)", "-\(n)"] { _ = try await H.curl(away, "/api/v2/files/\(file)/stream", ["-H", "Range: bytes=\(range)"]) }
                let json = ["-H", "Content-Type: application/json"]
                _ = try await H.curl(away, "/api/v2/progress/tit-1", json + ["-X", "PUT", "--data", #"{"position":\#(n),"duration":\#(n),"changed_at":"9999-12-31T23:59:59Z"}"#])
                _ = try await H.curl(away, "/api/v2/progress/tit-1", json + ["-X", "PUT", "--data", #"{"position":1e300,"duration":1e300,"changed_at":"\#(n)-01-01T00:00:00Z"}"#])
                _ = try await H.curl(away, "/api/v2/playback/negotiate", json + ["--data", #"{"title_id":"tit-1","position":\#(n),"capabilities":{"max_width":\#(n),"max_height":\#(n),"max_bitrate":\#(n),"max_fps":\#(n),"video":["hevc"],"audio":["aac"]}}"#])
            }
            for p in ["/progress", "/titles", "/titles/tit-1", "/progress/tit-1"] { _ = try await H.curl(away, "/api/v2" + p) }
            let alive = try await H.curl(away, "/api/v2/server")
            #expect(alive.status == 200)
        }
    }

    /// Whoever has no token cannot hold a place by sending a byte now and then, and does not push out who has one.
    @Test func strangersDoNotKeepPlaces() async throws {
        let c = Connections(perClient: 100, total: 100, idle: nil, strangers: (atMost: 2, time: .milliseconds(200)))
        let all = (0..<4).map { _ in EmbeddedChannel() }
        for x in all { try x.connect(to: SocketAddress(ipAddress: "192.0.2.1", port: 1)).wait() }
        c.stranger(all[0])
        #expect(c.known(all[0]) && !c.known(all[0]))
        for x in all.dropFirst() { c.stranger(x) }
        for x in all { x.embeddedEventLoop.run() }
        #expect(all.map(\.isActive) == [true, false, true, true])
        for x in all { x.embeddedEventLoop.advanceTime(by: .milliseconds(250)) }
        #expect(all.map(\.isActive) == [true, false, false, false])
    }

    @Test func strangersDoNotFillTheLog() {
        let l = StrangerLog()
        #expect(l.due(now: 0) == 0 && l.due(now: 1) == nil && l.due(now: 59) == nil && l.due(now: 60) == 2 && l.due(now: 61) == nil)
    }

    @Test func foldersStayAtHome() async throws {
        try await Self.withAway { home, away in
            let file = try #require(away.ids["klein.mkv"])
            func location(_ e: H.Environment) async throws -> Location { try #require(try H.decoder.decode(File.self, from: Data(try await H.curl(e, "/api/v2/files/\(file)").body)).locations.first) }
            let h = try await location(home), a = try await location(away)
            #expect(h.path.hasSuffix("klein.mkv") && a.path == "klein.mkv" && a.lastSeen == nil && a.reachable == h.reachable)
            let s = try H.decoder.decode(ServerDetails.self, from: Data(try await H.curl(away, "/api/v2/server").body))
            #expect(s.last == nil && s.mcpPath == nil && s.backupChecked == nil)
        }
    }

    /// Renewing away keeps the release and must not reduce what the token may do at home.
    @Test func renewKeepsPermissionsAndRelease() async throws {
        try await Self.withAway { home, away in
            let r = try await H.curl(away, "/api/v2/me/renew", ["-X", "POST"])
            #expect(r.status == 201)
            let secret = try #require((try JSONSerialization.jsonObject(with: Data(r.body)) as? [String: Any])?["token"] as? String)
            let t = try #require(try home.services.access.check(secret, now: Posix.now))
            #expect(t.away && t.permissions == Permission.ordered(Permission.allCases))
            // revoked: gone at once
            #expect(try home.services.access.revoke(number: t.number))
            do { let r = try await H.curl(away, "/api/v2/titles", ["-H", "Authorization: Bearer \(secret)"], register: false).status; #expect(r == 401) }
        }
    }

    @Test func connectionsCountPerNetwork() throws {
        let c = Connections.awayDefault()
        let a = try SocketAddress(ipAddress: "2001:db8:1:2::5", port: 1), b = try SocketAddress(ipAddress: "2001:db8:1:2:ffff::9", port: 2)
        let d = try SocketAddress(ipAddress: "2001:db8:1:3::5", port: 1)
        #expect(c.client(a) == c.client(b) && c.client(a) != c.client(d))
        let mapped = try SocketAddress(ipAddress: "::ffff:198.51.100.7", port: 1)
        #expect(c.client(mapped) == "198.51.100.7")
        #expect(Connections().client(a) == "2001:db8:1:2::5")
    }

    @Test func configuration() throws {
        var k = Configuration()
        #expect(k.awayPort == nil)
        k.awayPort = k.port
        #expect(throws: ConfigurationError.self) { try k.check() }
        k.awayPort = 48443
        try k.check()
        k.tls = false
        #expect(throws: ConfigurationError.self) { try k.check() }
    }
}
