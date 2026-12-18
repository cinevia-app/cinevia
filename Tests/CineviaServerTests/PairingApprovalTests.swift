import Foundation
import Testing
import CineviaProtocol
@testable import cinevia_server

/// Make pairing at the server easy (server session 86): approval at the server (`POST /pairing/{id}/approve`), identifier,
/// command-line key (`place.key`), `pairing` and `web-link`, hint in `diagnose`.
struct PairingApprovalTests {
    static func json(_ s: String) -> [String] { ["-H", "Content-Type: application/json", "--data", s] }
    static let request = #"{"device_name":"Living Room","device_kind":"tv","platform":"tvos"}"#

    @Test func approveOnlyWaitingAndId() throws {
        let k = Pairings()
        let v = try #require(try k.requests(deviceName: "TV", deviceKind: "tv", platform: "tvos", client: "", now: 1000))
        #expect(v.identifier == String(v.id.suffix(4)).uppercased() && v.identifier.count == 4)
        #expect(k.approve("pair-doesnotexist", now: 1000) == .unknown)
        guard case let .approved(f) = k.approve(v.id, now: 1001) else { Issue.record("not approved"); return }
        #expect(f.approved && k.flow(v.id, now: 1001)?.approved == true)
        // paired: finished
        #expect(k.confirm(v.id, code: v.code, now: 1002) == .correct(f.withStatus(.paired)))
        #expect(k.approve(v.id, now: 1003) == .finished(.paired))
        // no longer after expiry
        let w = try #require(try k.requests(deviceName: "TV2", deviceKind: "tv", platform: "tvos", client: "", now: 1000))
        #expect(k.approve(w.id, now: 1000 + k.validity) == .finished(.expired))
    }

    @Test func approvalAtServerGivesTheDeviceTheCode() async throws {
        try await HTTPTests.withServer { u in
            let p = try await HTTPTests.curl(u, "/api/v2/pairing", Self.json(Self.request), register: false)
            let v = try HTTPTests.decoder.decode(PairingProcess.self, from: Data(p.body))
            #expect(v.identifier == String(v.id.suffix(4)).uppercased() && v.code == nil && v.approved == nil)
            // before approval no code in the state
            let before = try HTTPTests.decoder.decode(PairingProcess.self, from: Data(try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)", register: false).body))
            #expect(before.code == nil && before.approved == nil)
            // not without a token and not without manage
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)/approve", ["-X", "POST"], register: false).status == 401)
            let (_, reader) = try u.services.access.create(name: "Reader", permissions: [.read], now: Posix.now)
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)/approve", ["-X", "POST", "-H", "Authorization: Bearer \(reader)"], register: false).status == 403)
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing/pair-doesnotexist/approve", ["-X", "POST"]).status == 404)
            let f = try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)/approve", ["-X", "POST"])
            #expect(f.status == 200)
            let w = try HTTPTests.decoder.decode(PairingWaiting.self, from: Data(f.body))
            #expect(w.approved == true && w.identifier == v.identifier)
            // the device polls: approved with code, confirms itself
            let snapshot = try HTTPTests.decoder.decode(PairingProcess.self, from: Data(try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)", register: false).body))
            #expect(snapshot.approved == true && snapshot.code == w.code && snapshot.status == .waiting)
            let b = try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)/confirm", Self.json(#"{"code":"\#(w.code)"}"#), register: false)
            #expect(b.status == 200)
            // afterwards no code in the state any more, and no second time
            let end = try HTTPTests.decoder.decode(PairingProcess.self, from: Data(try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)", register: false).body))
            #expect(end.status == .paired && end.code == nil)
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing/\(v.id)/approve", ["-X", "POST"]).status == 410)
            #expect(u.services.audit.items(limit: 50).contains { $0.kind == "pairing_approved" && $0.target == v.id })
            let server = try HTTPTests.decoder.decode(ServerDetails.self, from: Data(try await HTTPTests.curl(u, "/api/v2/server", register: false).body))
            #expect(server.extensions.contains(.pairingApproval))
        }
    }

    @Test func placeKeyOnlyFromMachineAndOnlyForPairings() async throws {
        try await HTTPTests.withServer(adjust: { d, v in
            d.placeKey = try PlaceKey.create(v, address: "https://127.0.0.1:1")
        }) { u in
            let s = try #require(u.services.placeKey)
            let read = try #require(PlaceKey.readFile(u.base))
            #expect(read.key == s && read.address == "https://127.0.0.1:1")
            #expect(Posix.fileStatus(u.base + "/" + PlaceKey.filename).map { $0.st_mode & 0o777 } == 0o600)
            let with = ["-H", "Authorization: Bearer \(s)"]
            _ = try await HTTPTests.curl(u, "/api/v2/pairing", Self.json(Self.request), register: false)
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing", with, register: false).status == 200)
            // not other endpoints, not a wrong key, not behind a proxy
            #expect(try await HTTPTests.curl(u, "/api/v2/titles", with, register: false).status == 401)
            #expect(try await HTTPTests.curl(u, "/api/v2/tokens", with, register: false).status == 401)
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing", ["-H", "Authorization: Bearer \(PlaceKey.prefix)\(String(repeating: "0", count: 64))"], register: false).status == 401)
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing", with + ["-H", "X-Forwarded-For: 192.0.2.7"], register: false).status == 401)
            #expect(try await HTTPTests.curl(u, "/api/v2/pairing", with + ["-H", "Forwarded: for=192.0.2.7"], register: false).status == 401)
            #expect(PlaceKey.fromSameMachine(peer: "127.0.0.1", own: "192.168.1.2"))
            #expect(PlaceKey.fromSameMachine(peer: "::1", own: "::1"))
            #expect(PlaceKey.fromSameMachine(peer: "192.168.1.2", own: "192.168.1.2"))
            #expect(!PlaceKey.fromSameMachine(peer: "192.168.1.3", own: "192.168.1.2"))
            #expect(!PlaceKey.fromSameMachine(peer: nil, own: "192.168.1.2"))
        }
    }

    /// What `pairing`, `pairing confirm` and `web-link` do with the running server (without starting the process).
    @Test func commandLineListsApprovesAndCreatesOneTimeLink() async throws {
        try await HTTPTests.withServer(adjust: { d, v in d.placeKey = try PlaceKey.create(v, address: "") }) { u in
            let port = try #require(u.channel.localAddress?.port)
            let s = LocalServer(base: "https://127.0.0.1:\(port)/api/v2", key: try #require(u.services.placeKey), tls: true, port: port)
            #expect(try await s.waiting().isEmpty)
            #expect(PairingCommand.text([], now: Posix.now).contains("pairing --wait"))
            _ = try await HTTPTests.curl(u, "/api/v2/pairing", Self.json(Self.request), register: false)
            let l = try await s.waiting()
            #expect(l.count == 1 && l[0].deviceName == "Living Room")
            let text = PairingCommand.text(l, now: Posix.now)
            #expect(text.contains("\"Living Room\" (TV, tvos)"))
            #expect(text.contains("Code:       \(PairingCommand.code(l[0].code))"))
            #expect(text.contains("Identifier: \(l[0].identifier ?? "?")"))
            #expect(text.contains("5 minutes left") && text.contains("pairing confirm \(l[0].code)"))
            // approve like `pairing confirm`
            let f = try await s.request("/pairing/\(l[0].id)/approve", method: .POST, body: [])
            #expect(f.status == 200)
            #expect(try await s.waiting().first?.approved == true)
            // One-time link: token valid for 15 minutes; in the audit under the command line
            let t = try await s.request("/tokens", method: .POST, body: JSON.encode(
                TokenCreation(name: "One-time link (web-link)", permissions: AccessGrant.permissionsSetup, validUntil: TimeFormat.iso(Posix.now + 900))))
            #expect(t.status == 201)
            let new = try JSON.decode(NewToken.self, t.body)
            #expect(new.validUntil != nil && new.permissions.contains(.manage))
            #expect(u.services.audit.items(limit: 50).contains { $0.kind == "token_created" && $0.from == "tok-0" })
        }
    }

    /// Route A: `pending_pairings` off by default (tool error with the way to turn it on), on with code and audit.
    @Test func mcpPairingsWaiting() async throws {
        try await HTTPTests.withServer { u in
            let off = try await MCPTests.call(u, "pending_pairings")
            #expect(off["isError"] as? Bool == true && MCPTests.text(off).contains("mcpPairing"))
        }
        try await HTTPTests.withServer(adjust: { d, _ in
            d.mcp = MCPIntegration.transport(catalog: d.catalog, access: d.access, pool: d.pool, events: d.events, logger: d.logger,
                                           audit: d.audit, pairings: d.pairings, fingerprint: d.fingerprint)
        }) { u in
            let empty = try await MCPTests.call(u, "pending_pairings")
            #expect(empty["isError"] as? Bool == false && MCPTests.text(empty).contains("No device"))
            _ = try await HTTPTests.curl(u, "/api/v2/pairing", Self.json(Self.request), register: false)
            let r = try await MCPTests.call(u, "pending_pairings")
            let e = try #require((MCPTests.structure(r)["items"] as? [[String: Any]])?.first)
            let v = try #require(u.services.pairings.waiting(now: Posix.now).first)
            #expect(e["code"] as? String == v.code && e["identifier"] as? String == v.identifier && e["device_name"] as? String == "Living Room")
            #expect(MCPTests.text(r).contains("code \(v.code), identifier \(v.identifier)"))
            #expect(u.services.audit.items(limit: 50).contains { $0.kind == "pairings_read_mcp" && $0.text.contains(v.identifier) })
            // not without manage
            let (_, reader) = try u.services.access.create(name: "Reader", permissions: [.read], now: Posix.now)
            #expect(try await MCPTests.call(u, "pending_pairings", token: reader)["isError"] as? Bool == true)
        }
    }

    @Test func diagnosisNamesWaitingPairingWithoutCode() {
        var situation = Diagnosis.Situation(dataDirectory: "/tmp/x", configuration: Configuration(), configurationFile: "/tmp/x/k.json",
                                 sources: [], backupFolder: nil)
        #expect(Diagnosis.raise(situation).points.first { $0.name == "pairing" } == nil)
        situation.pairings = [.init(device: "\"Living Room\" (TV, tvos)", rest: 240)]
        let p = try? #require(Diagnosis.raise(situation).points.first { $0.name == "pairing" })
        #expect(p?.state == .hint && p?.text.contains("Living Room") == true && p?.text.contains("4 minutes") == true)
        #expect(p?.nextStep?.contains("-server pairing") == true)
    }

    @Test func remainingTimeAndCode() {
        #expect(PairingCommand.code("381204") == "381 204")
        #expect(PairingCommand.remainingTime(299) == "5 minutes" && PairingCommand.remainingTime(61) == "1 minute" && PairingCommand.remainingTime(12) == "12 seconds")
    }
}

extension Pairings.Flow {
    func withStatus(_ s: Pairings.Status) -> Self { var v = self; v.status = s; return v }
}
