import Foundation
import Logging
import Testing
import CineviaProtocol
@testable import cinevia_server

/// Collects log messages so that tests can read the pairing code from the log (like a human).
final class Transcript: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func new(_ z: String) { lock.lock(); lines.append(z); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

struct TranscriptHandler: LogHandler {
    let transcript: Transcript
    var logLevel: Logger.Level = .info
    var metadata: Logger.Metadata = [:]
    var metadataProvider: Logger.MetadataProvider?
    subscript(metadataKey k: String) -> Logger.Metadata.Value? {
        get { metadata[k] }
        set { metadata[k] = newValue }
    }
    func log(event: LogEvent) { transcript.new("\(event.level): \(event.message)") }
}

@Suite("Access: tokens, pairing, time format", .timeLimit(.minutes(3)))
struct AccessTests {
    /// Reconciliation line 18 / P10: after deleting the highest row no ID is issued twice, also in
    /// databases that were created without AUTOINCREMENT.
    @Test func idsNotReassigned() async throws {
        try await withTempDirectory { v in
            let path = v + "/access.sqlite"
            do {
                // old form as before the schema with AUTOINCREMENT, with one token tok-1 and tok-2 (deleted)
                let db = try Database(path: path)
                try db.withLock {
                    try db.run("""
                        CREATE TABLE device (id INTEGER PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, platform TEXT NOT NULL,
                            client TEXT NOT NULL DEFAULT '', created INTEGER NOT NULL);
                        CREATE TABLE token (id INTEGER PRIMARY KEY, name TEXT NOT NULL, device INTEGER REFERENCES device(id),
                            permissions TEXT NOT NULL, hash TEXT NOT NULL UNIQUE, created INTEGER NOT NULL, last_used INTEGER, valid_until INTEGER);
                        INSERT INTO token VALUES (1, 'old', NULL, 'read', 'h1', 1, NULL, NULL);
                        INSERT INTO token VALUES (2, 'gone', NULL, 'read', 'h2', 1, NULL, NULL);
                        DELETE FROM token WHERE id = 2;
                        """)
                }
            }
            let z = try AccessGrant(path: path)
            #expect(try z.tokens().map(\.id) == ["tok-1"])
            let (a, _) = try z.create(name: "new", permissions: [.read], now: 1)
            #expect(a.id == "tok-2")   // 2 was already free before the migration; that cannot be made up for
            try z.revoke(number: a.number)
            let (b, _) = try z.create(name: "after", permissions: [.read], now: 1)
            #expect(b.id == "tok-3")
            let g = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: 1)
            #expect(g.id == "ger-1")
            // second open: already migrated, nothing happens
            let z2 = try AccessGrant(path: path)
            #expect(try z2.tokens().map(\.id) == ["tok-1", "tok-3"])
        }
    }

    /// Run 63 on the Pi: `access.sqlite-wal` 10.7 MB next to a 36 KB database, because `check` wrote while its
    /// query was still open (no automatic checkpoint). After 2500 writes the WAL must stay at about 1000
    /// pages (SQLite's threshold), and the database itself must hold the state.
    @Test func walGrowsNotWithoutEnd() async throws {
        try await withTempDirectory { v in
            let path = v + "/access.sqlite"
            let z = try AccessGrant(path: path)
            let (_, secret) = try z.create(name: "Converter", permissions: [.read], now: 1000)
            for i in 1...2500 { #expect(try z.check(secret, now: 1000 + Int64(i) * (AccessGrant.usedSave + 1)) != nil) }
            let wal = (try FileManager.default.attributesOfItem(atPath: path + "-wal")[.size] as? Int) ?? 0
            #expect(wal > 0 && wal < 1300 * 4200, "WAL \(wal) bytes after 2500 writes")
            // the server's hourly checkpoint takes care of the rest
            let c = try #require(z.db.walAdopt())
            #expect(c.records == c.adopted)
            #expect(try z.token(number: 1)?.lastUsed == 1000 + 2500 * (AccessGrant.usedSave + 1))
        }
    }

    @Test func tokensInSQLite() async throws {
        try await withTempDirectory { v in
            let z = try AccessGrant(path: v + "/access.sqlite")
            #expect(z.serverId.hasPrefix("srv-") && z.serverId.count == 16)
            let (t, secret) = try z.create(name: "Script", permissions: [.manage, .read, .read], now: 1000)
            #expect(t.id == "tok-1" && t.permissions == [.read, .manage])
            #expect(secret.hasPrefix("mh1_") && secret.count == 4 + 43 && !secret.contains("+") && !secret.contains("/"))
            #expect(try z.check(secret, now: 1000)?.number == 1)
            #expect(try z.check(secret + "x", now: 1000) == nil)
            #expect(try z.check("Bearer", now: 1000) == nil)

            // last_used only roughly (do not write on every block request)
            #expect(try z.token(number: 1)?.lastUsed == 1000)
            _ = try z.check(secret, now: 1030)
            #expect(try z.token(number: 1)?.lastUsed == 1000)
            _ = try z.check(secret, now: 1061)
            #expect(try z.token(number: 1)?.lastUsed == 1061)

            let (b, short) = try z.create(name: "Limited", permissions: [.read], validUntil: 2000, now: 1000)
            #expect(try z.check(short, now: 1999) != nil)
            #expect(try z.check(short, now: 2000) == nil)
            #expect(try z.tokens().map(\.id) == ["tok-1", b.id])

            // Only the hash is in the file, not the secret.
            let raw = try Data(contentsOf: URL(fileURLWithPath: v + "/access.sqlite"))
                + ((try? Data(contentsOf: URL(fileURLWithPath: v + "/access.sqlite-wal"))) ?? Data())
            #expect(raw.range(of: Data(secret.utf8)) == nil)
            #expect(raw.range(of: Data(AccessGrant.hash(secret).utf8)) != nil)

            #expect(try z.revoke(number: 1))
            #expect(try !z.revoke(number: 1))
            #expect(try z.check(secret, now: 1100) == nil)

            // server ID persists across restarts
            let again = try AccessGrant(path: v + "/access.sqlite")
            #expect(again.serverId == z.serverId)
        }
    }

    /// First pairing = setup: only as long as there is no valid token with `manage` does the pairing get `manage`.
    @Test func firstPairingGetsManage() async throws {
        try await withTempDirectory { v in
            let z = try AccessGrant(path: v + "/access.sqlite")
            let g = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: 1)
            let (first, _, isFirst) = try z.createAfterPairing(name: "TV", device: g.number, now: 1)
            #expect(isFirst && first.permissions == [.read, .play, .control, .manage])
            let (second, _, isSecond) = try z.createAfterPairing(name: "TV", device: g.number, now: 2)
            #expect(!isSecond && second.permissions == [.read, .play, .control])
            // If the only token with `manage` is revoked, the server is open again (the second one has no `manage`).
            try z.revoke(number: first.number)
            #expect(try !z.setUp(now: 3))
            #expect(try z.createAfterPairing(name: "TV", device: g.number, now: 3).firstPairing)
            #expect(try !z.createAfterPairing(name: "TV", device: g.number, now: 4).firstPairing)
        }
        try await withTempDirectory { v in
            // Token on the machine first: the pairing afterwards is not a setup.
            let z = try AccessGrant(path: v + "/access.sqlite")
            _ = try z.create(name: "Admin", permissions: [.manage], now: 1)
            let g = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: 1)
            #expect(try z.createAfterPairing(name: "TV", device: g.number, now: 2).0.permissions == [.read, .play, .control])
        }
    }

    @Test func pairingFlowAndFailedAttempts() throws {
        let k = Pairings(validity: 300, atMostWaiting: 2, atMostAttempts: 3)
        let a = try #require(try k.requests(deviceName: "TV", deviceKind: "tv", platform: "tvos", client: "", now: 0))
        #expect(a.code.count == 6 && a.code.allSatisfy(\.isNumber) && a.validUntil == 300 && a.id.hasPrefix("pair-"))
        let wrong = a.code == "000000" ? "000001" : "000000"
        #expect(k.confirm(a.id, code: wrong, now: 10) == .wrong(remaining: 2))
        #expect(k.confirm(a.id, code: wrong, now: 11) == .wrong(remaining: 1))
        #expect(k.confirm(a.id, code: wrong, now: 12) == .finished(.discarded))
        #expect(k.confirm(a.id, code: a.code, now: 13) == .finished(.discarded))

        let b = try #require(try k.requests(deviceName: "TV", deviceKind: "tv", platform: "tvos", client: "", now: 0))
        let c = try #require(try k.requests(deviceName: "TV", deviceKind: "tv", platform: "tvos", client: "", now: 0))
        #expect(try k.requests(deviceName: "TV", deviceKind: "tv", platform: "tvos", client: "", now: 0) == nil)  // 2 waiting
        guard case let .correct(v) = k.confirm(b.id, code: b.code, now: 299) else { Issue.record("b"); return }
        #expect(v.status == .paired)
        #expect(k.confirm(b.id, code: b.code, now: 299) == .finished(.paired))   // only once
        #expect(k.flow(c.id, now: 300)?.status == .expired)
        #expect(k.confirm(c.id, code: c.code, now: 300) == .finished(.expired))
        #expect(k.confirm("pair-doesnotexist", code: "123456", now: 300) == .unknown)
        #expect(k.flow(c.id, now: 300 + 3600) == nil)   // forgotten later
    }

    /// A single device does not take all slots (server session 51, bad_requests.py: 8 requests from one address
    /// blocked pairing for everyone for 5 minutes): at most 3 wait per address, a further one displaces the oldest
    /// of the same address; other addresses keep their slots.
    @Test func pairingPerAddressLimited() throws {
        let k = Pairings(validity: 300, atMostWaiting: 8, atMostAttempts: 3)
        func new(_ q: String?, _ t: Int64) throws -> Pairings.Flow? {
            try k.requests(deviceName: "TV", deviceKind: "tv", platform: "tvos", client: "", source: q, now: t)
        }
        let foreign = try (0..<20).map { try #require(try new("10.0.0.66", Int64($0))) }
        #expect(k.waiting(now: 20).map(\.id) == foreign.suffix(3).reversed().map(\.id))
        #expect(k.flow(foreign[0].id, now: 20)?.status == .discarded)
        #expect(k.confirm(foreign[0].id, code: foreign[0].code, now: 20) == .finished(.discarded))
        // Other devices can still pair, several of them too
        let tv = try #require(try new("10.0.0.5", 21))
        let phone = try #require(try new("10.0.0.6", 22))
        #expect(try new("10.0.0.66", 23) != nil)
        #expect(k.waiting(now: 23).count == 5)
        guard case .correct = k.confirm(tv.id, code: tv.code, now: 30) else { Issue.record("tv"); return }
        #expect(k.flow(phone.id, now: 30)?.status == .waiting)
        // Without an address (caller without a peer) only the overall limit applies
        for t in 0..<4 { #expect(try new(nil, 40 + Int64(t)) != nil) }
        #expect(try new(nil, 50) == nil)   // 8 waiting: 3 + 1 + 4
    }

    @Test func randomCodeUniform() throws {
        var digits = [Int](repeating: 0, count: 10)
        for _ in 0..<2000 { for z in try Pairings.randomCode() { digits[Int(String(z))!] += 1 } }
        #expect(digits.allSatisfy { $0 > 1000 && $0 < 1400 }, "\(digits)")
        #expect(Pairings.equal("123456", "123456") && !Pairings.equal("123456", "123457") && !Pairings.equal("1", "12"))
    }

    @Test func rfc3339() {
        #expect(TimeFormat.fromISO("1970-01-01T00:00:00Z") == 0)
        #expect(TimeFormat.fromISO("2026-11-08T15:00:00Z") == 1_794_150_000)
        #expect(TimeFormat.fromISO(TimeFormat.iso(1_794_150_000)) == 1_794_150_000)
        #expect(TimeFormat.fromISO("2026-11-08T16:00:00+01:00") == 1_794_150_000)
        #expect(TimeFormat.fromISO("2026-11-08T14:30:00.123-00:30") == 1_794_150_000)
        #expect(TimeFormat.fromISO("2000-02-29T00:00:00Z") == 951_782_400)
        #expect(TimeFormat.fromISO("2026-11-08 15:00:00Z") == nil)
        #expect(TimeFormat.fromISO("2026-11-08T15:00:00") == nil)
        #expect(TimeFormat.fromISO("2026-13-08T15:00:00Z") == nil)
        #expect(TimeFormat.fromISO("2026-11-08T15:00:00Zx") == nil)
        #expect(TimeFormat.fromISO("tomorrow") == nil)
    }

    @Test func permissionsAndBearer() {
        #expect(Permission.list("manage, read,read") == [.read, .manage])
        #expect(Permission.list("read,everything") == nil)
        #expect(AccessGrant.number("tok-12", prefix: "tok-") == 12)
        #expect(AccessGrant.number("tok-0", prefix: "tok-") == nil)
        #expect(AccessGrant.number("tok-+1", prefix: "tok-") == nil)
        #expect(AccessGrant.number("12", prefix: "tok-") == nil)
        var h = HTTPHeadersForTest.with("Authorization", "Bearer mh1_abc")
        #expect(RequestHandler.bearer(h) == "mh1_abc")
        h = HTTPHeadersForTest.with("authorization", "  bearer   mh1_abc ")
        #expect(RequestHandler.bearer(h) == "mh1_abc")
        #expect(RequestHandler.bearer(HTTPHeadersForTest.with("Authorization", "Basic eDp5")) == nil)
        #expect(RequestHandler.bearer(HTTPHeadersForTest.with("Authorization", "Bearer ")) == nil)
    }
}

import NIOHTTP1
enum HTTPHeadersForTest {
    static func with(_ n: String, _ w: String) -> HTTPHeaders { HTTPHeaders([(n, w)]) }
}

/// Pairing and tokens over HTTPS like a third-party client.
@Suite("Pairing and tokens end to end", .serialized, .timeLimit(.minutes(3)))
struct PairingHTTPTests {
    typealias H = HTTPTests

    static func post(_ u: H.Environment, _ path: String, _ json: String, token: String? = nil) async throws -> H.Response {
        var a = ["-X", "POST", "-H", "content-type: application/json", "--data-binary", json]
        if let token { a += ["-H", "Authorization: Bearer \(token)"] }
        return try await H.curl(u, path, a, register: false)
    }

    static func code(_ u: H.Environment, _ id: String) throws -> String {
        let line = try #require(u.transcript.all.last { $0.contains("Pairing \(id)") && $0.contains("Code ") })
        let after = try #require(line.range(of: "Code "))
        return String(line[after.upperBound...].prefix(6))
    }

    @Test func registrationNeeded() async throws {
        try await H.withServer { u in
            let stream = "/api/v2/files/\(u.ids["klein.mkv"]!)/stream"
            for path in ["/api/v2/titles", stream, "/api/v2/tokens"] {
                let r = try await H.curl(u, path, register: false)
                #expect(r.status == 401 && r.header["www-authenticate"] == "Bearer", "\(path)")
                #expect(try H.decoder.decode(Problem.self, from: Data(r.body)).code == "not_authenticated")
            }
            #expect(try await H.curl(u, stream, ["-H", "Authorization: Bearer mh1_wrong"], register: false).status == 401)
            #expect(try await H.curl(u, stream, ["-H", "Authorization: Basic eDp5"], register: false).status == 401)
            // HEAD without token: 401 without body
            #expect(try await H.curl(u, stream, ["-I"], register: false).status == 401)

            // Only `read`: list yes, stream no
            let (_, readFile) = try u.services.access.create(name: "Read only", permissions: [.read], now: Posix.now)
            #expect(try await H.curl(u, "/api/v2/titles", ["-H", "Authorization: Bearer \(readFile)"], register: false).status == 200)
            let r = try await H.curl(u, stream, ["-H", "Authorization: Bearer \(readFile)"], register: false)
            #expect(r.status == 403)
            let p = try H.decoder.decode(Problem.self, from: Data(r.body))
            #expect(p.code == "permission_missing" && p.detail == "This action requires the permission 'play'.")
            #expect(try await H.curl(u, "/api/v2/tokens", ["-H", "Authorization: Bearer \(readFile)"], register: false).status == 403)
        }
    }

    @Test func pairAndPlay() async throws {
        try await H.withServer { u in
            let request = #"{"device_name": "Living Room", "device_kind": "tv", "platform": "tvos", "client": {"name": "Test-Client", "version": "1.0"}, "unknown": 1}"#
            let r = try await Self.post(u, "/api/v2/pairing", request)
            #expect(r.status == 201)
            let v = try H.decoder.decode(PairingProcess.self, from: Data(r.body))
            #expect(v.status == "waiting" && v.codeLength == 6 && v.deviceName == "Living Room")
            #expect(v.fingerprint == u.services.fingerprint && r.header["location"] == "/api/v2/pairing/\(v.id)")
            #expect(!String(decoding: r.body, as: UTF8.self).contains("code\":"))   // code never in the response

            let code = try Self.code(u, v.id)
            #expect(u.transcript.all.contains { $0.hasPrefix("notice:") && $0.contains("Living Room") && $0.contains("Test-Client 1.0") })
            let wrong = code == "000000" ? "000001" : "000000"
            let f = try await Self.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"code": "\#(wrong)"}"#)
            #expect(try f.status == 400 && (try H.decoder.decode(Problem.self, from: Data(f.body)).code) == "code_wrong")
            #expect(try await Self.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"code": "12345"}"#).status == 400)
            #expect(try await Self.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"kode": "123456"}"#).status == 400)
            #expect(try await Self.post(u, "/api/v2/pairing/pair-unknown/confirm", #"{"code": "123456"}"#).status == 404)

            let ok = try await Self.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"code": "\#(code)"}"#)
            #expect(ok.status == 200)
            let e = try H.decoder.decode(PairingResult.self, from: Data(ok.body))
            #expect(e.permissions == [.read, .play, .control] && e.deviceId.hasPrefix("ger-") && e.tokenId.hasPrefix("tok-"))
            #expect(e.token.hasPrefix("mh1_") && e.fingerprint == u.services.fingerprint)
            #expect(!u.transcript.all.contains { $0.contains(e.token) })   // secret never in the log

            // Second time: over
            let again = try await Self.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"code": "\#(code)"}"#)
            #expect(try again.status == 410 && (try H.decoder.decode(Problem.self, from: Data(again.body)).code) == "pairing_expired")
            let snapshot = try await H.curl(u, "/api/v2/pairing/\(v.id)", register: false)
            #expect(try snapshot.status == 200 && (try H.decoder.decode(PairingProcess.self, from: Data(snapshot.body)).status) == "paired")

            // Play with the new token, but do not manage tokens
            let with = ["-H", "Authorization: Bearer \(e.token)"]
            let s = try await H.curl(u, "/api/v2/files/\(u.ids["klein.mkv"]!)/stream", with + ["-r", "0-9"], register: false)
            #expect(s.status == 206 && s.body == Array(0..<10))
            #expect(try await H.curl(u, "/api/v2/tokens", with, register: false).status == 403)

            // Revoking one's own token works without `manage`; afterwards it is invalid.
            let foreign = try await H.curl(u, "/api/v2/tokens/tok-1", with + ["-X", "DELETE"], register: false)
            #expect(foreign.status == 403)
            let method = try await H.curl(u, "/api/v2/tokens/\(e.tokenId)", with + ["-X", "DELETE"], register: false)
            #expect(method.status == 204 && method.header["content-length"] == nil)
            #expect(try await H.curl(u, "/api/v2/titles", with, register: false).status == 401)
        }
    }

    @Test func pairingChecks() async throws {
        try await H.withServer(pairings: Pairings(atMostWaiting: 1, atMostAttempts: 2)) { u in
            #expect(try await Self.post(u, "/api/v2/pairing", "").status == 400)
            #expect(try await Self.post(u, "/api/v2/pairing", "{broken").status == 400)
            let kind = try await Self.post(u, "/api/v2/pairing", #"{"device_name": "X", "device_kind": "toaster", "platform": "linux"}"#)
            #expect(try kind.status == 400 && (H.decoder.decode(Problem.self, from: Data(kind.body))).detail?.contains("device_kind") == true)
            let missing = try await Self.post(u, "/api/v2/pairing", #"{"device_kind": "tv", "platform": "linux"}"#)
            #expect(try H.decoder.decode(Problem.self, from: Data(missing.body)).detail == "field device_name missing")
            let large = "{\"device_name\": \"" + String(repeating: "x", count: 70_000) + "\"}"
            #expect(try await Self.post(u, "/api/v2/pairing", large).status == 413)

            let good = #"{"device_name": "Phone", "device_kind": "phone", "platform": "ios"}"#
            let r = try await Self.post(u, "/api/v2/pairing", good)
            #expect(r.status == 201)
            let tooMuch = try await Self.post(u, "/api/v2/pairing", good)
            #expect(tooMuch.status == 429 && tooMuch.header["retry-after"] == "60")

            // Two wrong codes: discarded, then even the correct one no longer counts
            let v = try H.decoder.decode(PairingProcess.self, from: Data(r.body))
            let code = try Self.code(u, v.id)
            let wrong = code == "000000" ? "000001" : "000000"
            #expect(try await Self.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"code": "\#(wrong)"}"#).status == 400)
            #expect(try await Self.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"code": "\#(wrong)"}"#).status == 410)
            #expect(try await Self.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"code": "\#(code)"}"#).status == 410)
        }
        try await H.withServer(pairingOpen: false) { u in
            let r = try await Self.post(u, "/api/v2/pairing", #"{"device_name": "X", "device_kind": "tv", "platform": "linux"}"#)
            #expect(r.status == 403)
            let a = try H.decoder.decode(ServerDetails.self, from: Data(try await H.curl(u, "/api/v2/server", register: false).body))
            #expect(a.pairingOpen == false)
        }
    }

    @Test func tokensManage() async throws {
        try await H.withServer { u in
            let new = try await Self.post(u, "/api/v2/tokens", #"{"name": "Claude Code", "permissions": ["control", "read", "maintain"], "valid_until": "2099-01-01T00:00:00Z"}"#, token: u.token)
            #expect(new.status == 201)
            let t = try H.decoder.decode(NewToken.self, from: Data(new.body))
            #expect(t.name == "Claude Code" && t.permissions == [.read, .control, .maintain] && t.validUntil == "2099-01-01T00:00:00Z")
            let secret = t.token
            #expect(try await H.curl(u, "/api/v2/titles", ["-H", "Authorization: Bearer \(secret)"], register: false).status == 200)

            #expect(try await Self.post(u, "/api/v2/tokens", #"{"name": "X", "permissions": ["everything"]}"#, token: u.token).status == 400)
            #expect(try await Self.post(u, "/api/v2/tokens", #"{"name": "X", "permissions": []}"#, token: u.token).status == 400)
            #expect(try await Self.post(u, "/api/v2/tokens", #"{"name": "X", "permissions": ["read"], "valid_until": "2001-01-01T00:00:00Z"}"#, token: u.token).status == 400)
            #expect(try await Self.post(u, "/api/v2/tokens", #"{"name": "X", "permissions": ["read"]}"#, token: secret).status == 403)

            let list = try await H.curl(u, "/api/v2/tokens")
            #expect(list.status == 200)
            #expect(!String(decoding: list.body, as: UTF8.self).contains("mh1_"))
            let l = try H.decoder.decode(Listing<Token>.self, from: Data(list.body))
            #expect(l.items.map(\.name) == ["Test", "Claude Code"] && l.items[0].lastUsed != nil)

            // Revoke another token with `manage`
            #expect(try await H.curl(u, "/api/v2/tokens/\(t.id)", ["-X", "DELETE"]).status == 204)
            #expect(try await H.curl(u, "/api/v2/tokens/\(t.id)", ["-X", "DELETE"]).status == 404)
            #expect(try await H.curl(u, "/api/v2/tokens/xyz", ["-X", "DELETE"]).status == 404)
            #expect(try await H.curl(u, "/api/v2/titles", ["-H", "Authorization: Bearer \(secret)"], register: false).status == 401)
            let get = try await H.curl(u, "/api/v2/tokens/tok-1")
            #expect(get.status == 405 && get.header["allow"] == "DELETE")
        }
    }
}
