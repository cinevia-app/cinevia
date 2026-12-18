import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests
private typealias Z = PairingHTTPTests

/// Pairing and tokens (server session 13): attempt limit per source, rotation via `/me/renew`,
/// token lifetime, audit log as a ring buffer and `GET /audit`.
@Suite("Security", .serialized, .timeLimit(.minutes(3)))
struct SecurityTests {
    /// The label in the name of a result stays one part of the file name (kind of audio from an import).
    @Test func fileNamePartWithoutSlash() {
        #expect(Catalog.fileNamePart("Audio E-AC-3") == "Audio E-AC-3")
        #expect(Catalog.fileNamePart("Audio x/../../etc/y") == "Audio x_.._.._etc_y")
        #expect(!Catalog.fileNamePart("a\0b/c").contains("/") && !Catalog.fileNamePart("a\0b").contains("\0"))
    }

    /// Mutations of a JPEG header (thumbnail from the converter): `jpegDimensions` does not crash and returns
    /// only positive dimensions. fuzz:long covers CineviaCore, not this reader in the server.
    @Test func jpegDimensionsMutations() {
        var image: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array("JFIF\0".utf8) + [1, 1, 0, 0, 1, 0, 1, 0, 0]
        image += [0xFF, 0xDB, 0x00, 0x04, 0x00, 0x01]
        image += [0xFF, 0xC0, 0x00, 0x11, 0x08, 0x04, 0x38, 0x07, 0x80, 0x03, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1]
        image += [0xFF, 0xDA, 0x00, 0x08, 1, 1, 0, 0, 0x3F, 0, 0xFF, 0xD9]
        #expect(Catalog.jpegDimensions(image).map { [$0.width, $0.height] } == [1920, 1080])
        var z: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random(_ n: Int) -> Int { z ^= z << 13; z ^= z >> 7; z ^= z << 17; return Int(z % UInt64(n)) }
        var ok = 0
        for _ in 0..<20_000 {
            var m = image
            for _ in 0...random(4) {
                switch random(3) {
                case 0: m[random(m.count)] = UInt8(random(256))
                case 1: m = Array(m.prefix(random(m.count + 1)))
                default: m.insert(UInt8(random(256)), at: random(m.count + 1))
                }
                if m.isEmpty { break }
            }
            if let r = Catalog.jpegDimensions(m) { #expect(r.width > 0 && r.height > 0); ok += 1 }
        }
        #expect(ok > 0)
    }

    @Test func attemptLimit() {
        let g = AttemptLimit(window: 100, atMostError: 3, atMostRequests: 4, lock: 50)
        #expect(!g.failure("a", now: 0) && !g.failure("a", now: 10))
        #expect(g.locked("a", now: 10) == nil)
        #expect(g.failure("a", now: 20))                 // third failure: lock
        #expect(g.locked("a", now: 30) == 40)
        #expect(g.locked("b", now: 30) == nil)        // another source stays free
        #expect(g.locked("a", now: 70) == nil)        // lock over, counter reset
        #expect(!g.failure("a", now: 71))
        // failures outside the window do not count
        #expect(!g.failure("c", now: 0) && !g.failure("c", now: 1) && !g.failure("c", now: 200))
        // requests: the fifth in the window locks
        for t in 0..<4 { #expect(!g.request("d", now: Int64(t))) }
        #expect(g.request("d", now: 5))
    }

    /// The newest `keep` in memory; the file is only appended to, never rewritten (server session 42,
    /// limits in WriteTests). `page` reads older entries from the file.
    @Test func auditRingBuffer() async throws {
        try await withTempDirectory { v in
            let path = v + "/audit.jsonl"
            let a = Audit(path: path, keep: 3)
            let base = Posix.now - 100   // current times: entries from 1970 would fall under the retention period at the next start
            for i in 1...7 { a.writeFile("token_created", from: "tok-1", target: "tok-\(i)", "number \(i)", now: base + Int64(i)) }
            let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
            #expect(lines.count == 7)
            #expect(a.items(limit: 10).map(\.target) == ["tok-7", "tok-6", "tok-5", "tok-4", "tok-3", "tok-2", "tok-1"])
            let b = Audit(path: path, keep: 3)
            #expect(b.items(limit: 2).map(\.target) == ["tok-7", "tok-6"])
            #expect(b.items(limit: 1).first?.time == TimeFormat.iso(base + 7))
            let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(permissions == 0o600)
        }
    }

    /// `GET /audit` pages with `after` (protocol 1.0.0-rc.1): new entries do not shift the pages.
    @Test func auditPages() async throws {
        let a = Audit(keep: 5)
        for i in 1...8 { a.writeFile("token_created", from: "tok-1", target: "tok-\(i)", "number \(i)", now: Int64(i)) }
        let s1 = a.page(limit: 2, before: nil)
        #expect(s1.items.map(\.target) == ["tok-8", "tok-7"] && s1.next == 6)
        a.writeFile("token_created", from: "tok-1", target: "tok-9", "number 9", now: 9)
        let s2 = a.page(limit: 2, before: s1.next)
        // tok-4 has already left the ring buffer (5 kept: tok-5 to tok-9), so no further page
        #expect(s2.items.map(\.target) == ["tok-6", "tok-5"] && s2.next == nil)
        #expect(a.page(limit: 2, before: 2).items.isEmpty)
        try await H.withServer { u in
            for i in 1...3 { u.services.audit.writeFile("token_created", from: "tok-1", target: "tok-x\(i)", "x", now: Int64(i)) }
            let r1 = try await H.curl(u, "/api/v2/audit?limit=2")
            let l1 = try H.decoder.decode(Listing<AuditItem>.self, from: Data(r1.body))
            #expect(r1.status == 200 && l1.items.count == 2 && l1.next != nil)
            let r2 = try await H.curl(u, "/api/v2/audit?limit=2&after=\(l1.next ?? "")")
            let l2 = try H.decoder.decode(Listing<AuditItem>.self, from: Data(r2.body))
            #expect(r2.status == 200 && !l2.items.isEmpty && Set(l2.items.map(\.target)).isDisjoint(with: l1.items.map(\.target)))
            #expect(try await H.curl(u, "/api/v2/audit?after=x1").status == 400)
            #expect(try await H.curl(u, "/api/v2/audit?next=a1").status == 400)
        }
    }

    /// Wrong codes across several pairings: after 10 the server locks the source with 429,
    /// also for new pairing requests; log line and audit entry.
    @Test func lockAfterFailedAttempts() async throws {
        try await H.withServer { u in
            var watched: [Int] = []
            for _ in 0..<3 {
                let r = try await Z.post(u, "/api/v2/pairing", #"{"device_name": "Guesser", "device_kind": "tv", "platform": "tvos"}"#)
                guard r.status == 201 else { watched.append(r.status); break }
                let v = try H.decoder.decode(PairingProcess.self, from: Data(r.body))
                let code = try Z.code(u, v.id)
                for i in 0..<5 {
                    let wrong = String(format: "%06d", (Int(code)! + 1 + i) % 1_000_000)
                    watched.append(try await Z.post(u, "/api/v2/pairing/\(v.id)/confirm", #"{"code": "\#(wrong)"}"#).status)
                }
            }
            // 4 x 400 and 410 (the fifth discards), 4 x 400, then the tenth failure: 429
            #expect(watched.prefix(10) == [400, 400, 400, 400, 410, 400, 400, 400, 400, 429], "\(watched)")
            let new = try await Z.post(u, "/api/v2/pairing", #"{"device_name": "Guesser", "device_kind": "tv", "platform": "tvos"}"#)
            #expect(new.status == 429)
            #expect(Int(new.header["retry-after"] ?? "") ?? 0 > 800)
            #expect(u.transcript.all.contains { $0.hasPrefix("warning:") && $0.contains("127.0.0.1 locked for 900 s") })
            let audit = try await H.curl(u, "/api/v2/audit?limit=50")
            #expect(audit.status == 200)
            let e = try H.decoder.decode(Listing<AuditItem>.self, from: Data(audit.body)).items
            #expect(e.first?.kind == "pairing_locked" && e.first?.from == "address:127.0.0.1")  // language-check: german-data (audit source prefix the server writes)
            #expect(e.filter { $0.kind == "pairing_code_wrong" }.count == 10)
            #expect(try await H.curl(u, "/api/v2/audit?limit=0").status == 400)
        }
    }

    /// Rotation: new token with the same permissions, the old one expires after 10 minutes; with
    /// `tokenRuntime`, pairing and renewing get an expiry.
    @Test func renew() async throws {
        try await H.withServer(adjust: { d, _ in d.tokenRuntime = 30 * 86400 }) { u in
            let z = u.services.access
            let (old, hidden) = try z.create(name: "Living room", permissions: [.read, .play], now: Posix.now)
            let r = try await Z.post(u, "/api/v2/me/renew", "{}", token: hidden)
            #expect(r.status == 201)
            let new = try H.decoder.decode(NewToken.self, from: Data(r.body))
            #expect(new.name == "Living room" && new.permissions == [.read, .play] && new.id != old.id)
            let to = try #require(new.validUntil.flatMap(TimeFormat.fromISO))
            #expect(abs(to - (Posix.now + 30 * 86400)) < 60)
            // new token is valid, the old one for at most 10 more minutes
            let me = try await H.curl(u, "/api/v2/me", ["-H", "Authorization: Bearer \(new.token)"], register: false)
            #expect(me.status == 200)
            let oldNow = try #require(try z.tokens().first { $0.number == old.number })
            #expect((oldNow.validUntil ?? .max) <= Posix.now + 600)
            #expect(try z.check(hidden, now: Posix.now + 601) == nil)
            #expect(try z.check(new.token, now: Posix.now + 601) != nil)
            // not without a token
            #expect(try await Z.post(u, "/api/v2/me/renew", "{}", token: "mh1_wrong").status == 401)
            let e = u.services.audit.items(limit: 5)
            #expect(e.first?.kind == "token_renewed" && e.first?.from == old.id && e.first?.target == new.id)
            // the old one in its grace period does not renew a second time (Pi finding session 14: otherwise endless new tokens)
            let second = try await Z.post(u, "/api/v2/me/renew", "{}", token: hidden)
            #expect(second.status == 409 && String(decoding: second.body, as: UTF8.self).contains("token_renewed"))
            #expect(u.services.audit.items(limit: 1).first?.kind == "token_renewed_rejected")
            #expect(try z.tokens().filter { $0.name == "Living room" }.count == 2)
            // the new one keeps renewing; revoking the newest one locks out the whole chain at once
            let third = try await Z.post(u, "/api/v2/me/renew", "{}", token: new.token)
            #expect(third.status == 201)
            let new2 = try H.decoder.decode(NewToken.self, from: Data(third.body))
            let number = try #require(AccessGrant.number(new2.id, prefix: "tok-"))
            #expect(try z.revoke(number: number))
            #expect(try z.check(hidden, now: Posix.now) == nil)
            #expect(try z.check(new.token, now: Posix.now) == nil)
            #expect(try z.tokens().filter { $0.name == "Living room" }.isEmpty)
            #expect(try z.revoke(number: number) == false)
        }
    }
}
