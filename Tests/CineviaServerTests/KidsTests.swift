import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Kids area (docs/server.md "Kids area"): parent PIN, children, decisions per title and series, leaving a child profile.
@Suite("Kids area") struct KidsTests {
    /// A paired device with its token and short forms for requests.
    private struct Client {
        let u: H.Environment
        let token: String
        var number: Int64 = 0

        func send(_ method: String, _ path: String, _ text: String? = nil) async throws -> H.Response {
            var a = ["-X", method, "-H", "Authorization: Bearer \(token)"]
            if let text { a += ["-H", "content-type: application/json", "--data-binary", text] }
            return try await H.curl(u, "/api/v2" + path, a, register: false)
        }

        func get<T: Decodable>(_ t: T.Type, _ path: String) async throws -> T {
            try WireProtocol.decoder.decode(t, from: Data(try await send("GET", path).body))
        }

        func titles() async throws -> Set<String> { Set(try await get(SearchResult.self, "/titles?limit=200").items.map(\.id)) }
        func choose(_ id: String?, pin: String? = nil) async throws -> H.Response {
            try await send("PATCH", "/me", "{\"profile_id\": \(id.map { "\"\($0)\"" } ?? "null")\(pin.map { ", \"pin\": \"\($0)\"" } ?? "")}")
        }
    }

    private static func pair(_ u: H.Environment, _ name: String) throws -> Client {
        let z = u.services.access
        let g = try z.deviceCreate(name: name, kind: "tv", platform: "tvos", client: "", now: Posix.now)
        return Client(u: u, token: try z.createAfterPairing(name: name, device: g.number, now: Posix.now).secret, number: g.number)
    }

    private static func code(_ a: H.Response) throws -> String? { try WireProtocol.decoder.decode(Problem.self, from: Data(a.body)).code.rawValue }

    /// Kids area on (PIN 2468), one child.
    private static func child(_ c: Client, age: Int = 6, name: String = "Mia") async throws -> Profile {
        if try await !c.get(KidsArea.self, "/kids").enabled { #expect(try await c.send("PATCH", "/kids", #"{"pin": "2468"}"#).status == 200) }
        let a = try await c.send("POST", "/kids/profiles", #"{"name": "\#(name)", "age": \#(age)}"#)
        #expect(a.status == 201)
        return try WireProtocol.decoder.decode(Profile.self, from: Data(a.body))
    }

    @Test func offByDefault() async throws {
        try await H.withServer { u in
            let tv = try Self.pair(u, "TV")
            #expect(try await tv.get(KidsArea.self, "/kids") == KidsArea(enabled: false))
            for (m, p) in [("POST", "/kids/profiles"), ("PUT", "/kids/releases/titles/tit-1")] {
                let a = try await tv.send(m, p, #"{"name": "Mia", "age": 6}"#)
                #expect(try a.status == 409 && Self.code(a) == "kids_area_off", "\(m) \(p)")
            }
            #expect(try await tv.send("POST", "/kids/unlock", #"{"pin": "1234"}"#).status == 409)
            #expect(try await tv.send("PATCH", "/kids", #"{"pin": "12"}"#).status == 400)
            #expect(try await tv.send("PATCH", "/kids", "{}").status == 400)
        }
    }

    @Test func ageLevels() {
        #expect([0, 5, 6, 11, 12, 15, 16, 17].map(Profile.fskLevel(age:)) == [0, 0, 6, 6, 12, 12, 16, 16])
    }

    @Test func releaseAndHide() async throws {
        try await H.withServer { u in
            let phone = try Self.pair(u, "Phone"), tv = try Self.pair(u, "TV"), k = u.services.catalog
            let all = try await phone.get(SearchResult.self, "/titles?limit=200").items
            try #require(all.count >= 3)
            let from18 = all[0].id, from6 = all[1].id, without = all[2].id
            try ProfileTests.fsk(k, from18, 18)
            try ProfileTests.fsk(k, from6, 6)
            let mia = try await Self.child(phone)
            #expect(mia.child == true && mia.age == 6 && mia.fsk == 6 && mia.onlyReleased == false && !mia.pinSet)
            #expect(try await tv.choose(mia.id).status == 200)
            #expect(try await tv.titles() == [from6])
            #expect(try await phone.get(Listing<UnratedEntry>.self, "/kids/unrated").items.contains { $0.titleId == without || $0.seriesId != nil })

            // Release above the age rating and without a rating, hide below it
            for (t, rule) in [(from18, "released"), (without, "released"), (from6, "hidden")] {
                #expect(try await phone.send("PUT", "/kids/releases/titles/\(t)", #"{"rule": "\#(rule)"}"#).status == 200)
            }
            #expect(try await tv.titles() == [from18, without])
            #expect(try await tv.send("GET", "/titles/\(from18)").status == 200)
            #expect(try await tv.send("GET", "/titles/\(from6)").status == 403)
            let file = try #require(try await phone.get(Listing<File>.self, "/titles/\(from6)/variants").items.first).id
            #expect(try await tv.send("GET", "/files/\(file)/stream").status == 403)
            #expect(try await phone.get(Listing<ReleaseEntry>.self, "/kids/profiles/\(mia.id)/releases").items.count == 3)
            #expect(try await phone.get(Listing<ChildRelease>.self, "/kids/releases/titles/\(from18)").items
                == [ChildRelease(profileId: mia.id, name: "Mia", visible: true, rule: .released)])

            // Take back; only released titles
            #expect(try await phone.send("PUT", "/kids/releases/titles/\(from6)", #"{"rule": null}"#).status == 200)
            #expect(try await tv.titles() == [from18, without, from6])
            #expect(try await phone.send("PATCH", "/kids/profiles/\(mia.id)", #"{"only_released": true}"#).status == 200)
            #expect(try await tv.titles() == [from18, without])
            // A new age sets the rating, the mode stays
            let older = try WireProtocol.decoder.decode(Profile.self, from: Data(try await phone.send("PATCH", "/kids/profiles/\(mia.id)", #"{"age": 12}"#).body))
            #expect(older.age == 12 && older.fsk == 12 && older.onlyReleased == true)

            #expect(try await phone.send("PUT", "/kids/releases/titles/tit-9999", #"{"rule": "released"}"#).status == 404)
            #expect(try await phone.send("PUT", "/kids/releases/titles/\(from6)", #"{"rule": "maybe"}"#).status == 400)
            #expect(try await phone.send("PUT", "/kids/releases/titles/\(from6)", #"{"rule": "released", "profile_ids": ["pro-999"]}"#).status == 400)
            #expect(try await phone.send("PATCH", "/kids/profiles/\(mia.id)", #"{"age": 40}"#).status == 400)
        }
    }

    /// The ID of a locked title is no way to its name: not over the identity, the check reports, the assistant or a device that plays it.
    @Test func lockedTitleLeaksNoIdentity() async throws {
        try await H.withServer { u in
            let phone = try Self.pair(u, "Phone"), tv = try Self.pair(u, "TV"), living = try Self.pair(u, "Living room")
            let t = try #require(try await phone.get(SearchResult.self, "/titles?limit=200").items.first { $0.title == "gross" })   // language-check: german-data (fixture name)
            try ProfileTests.fsk(u.services.catalog, t.id, 18)
            #expect(try await tv.choose(try await Self.child(phone).id).status == 200)
            for path in ["/titles/\(t.id)/identity", "/titles/\(t.id)/check-reports"] {
                let r = try await tv.send("GET", path)
                #expect(r.status == 403 && !String(decoding: r.body, as: UTF8.self).contains("gross"), "\(path) \(r.status)")   // language-check: german-data
                if r.status == 403 { #expect(try Self.code(r) == "age_rating") }
                #expect(try await phone.send("GET", path).status == 200, "\(path)")
            }
            // Somebody watches it in the living room
            let stream = try MediaStream(u, token: living.token, seconds: 60)
            #expect(await stream.waitFor { u.services.events.connected(living.number) })
            u.services.control.report(living.number, PlaybackState(status: .playing, titleId: t.id, position: 60, duration: 5400, time: "2026-12-29T15:00:00Z"))
            for (tool, a) in [("get_check_reports", ["title_id": t.id]), ("start_playback", ["title_id": t.id, "device": "ger-\(living.number)"])] {
                let r = try await MCPTests.call(u, tool, a, token: tv.token)
                #expect(r["isError"] as? Bool == true && MCPTests.text(r).contains("locked") && !"\(r)".contains("gross"), "\(tool): \(r)")   // language-check: german-data
            }
            let start = try await tv.send("POST", "/devices/ger-\(living.number)/playback", #"{"title_id": "\#(t.id)"}"#)
            #expect(try start.status == 403 && Self.code(start) == "age_rating")
            let seen = try await MCPTests.call(u, "list_devices", token: tv.token), named = try await MCPTests.call(u, "list_devices", token: phone.token)
            #expect("\(seen)".contains(t.id) && !"\(seen)".contains("gross") && "\(named)".contains("gross"), "\(seen)")   // language-check: german-data
            #expect(try await MCPTests.call(u, "get_check_reports", ["title_id": t.id], token: phone.token)["isError"] as? Bool == false)
            // A parent sends it to the child's TV: refused as before, now without the name
            let other = try MediaStream(u, token: tv.token, seconds: 60)
            #expect(await other.waitFor { u.services.events.connected(tv.number) })
            let sent = try await MCPTests.call(u, "start_playback", ["title_id": t.id, "device": "ger-\(tv.number)"], token: phone.token)
            #expect(sent["isError"] as? Bool == true && MCPTests.text(sent).contains("Mia"), "\(sent)")
            await other.closeHandle()
            await stream.closeHandle()
        }
    }

    /// Order of the decisions, without the network.
    @Test func order() {
        var p = ProfileLine(number: 2, name: "Mia", fsk: 6, showWithoutFsk: false, standard: false, created: 0, child: true)
        #expect(p.sees(title: 1, fsk: 6, series: nil) && !p.sees(title: 1, fsk: 12, series: "a") && !p.sees(title: 1, fsk: nil, series: "a"))
        p.rules.series["a"] = true
        #expect(p.sees(title: 1, fsk: 12, series: "a") && !p.sees(title: 1, fsk: 12, series: "b"))
        p.rules.title[1] = false
        #expect(!p.sees(title: 1, fsk: 0, series: "a") && p.sees(title: 2, fsk: 18, series: "a"))
        p.onlyReleased = true
        #expect(!p.sees(title: 3, fsk: 0, series: nil) && p.sees(title: 2, fsk: 18, series: "a"))
    }

    @Test func leavingNeedsThePin() async throws {
        try await H.withServer { u in
            let phone = try Self.pair(u, "Phone"), tv = try Self.pair(u, "TV")
            let mia = try await Self.child(phone), ben = try await Self.child(phone, age: 12, name: "Ben")
            #expect(try await tv.choose(mia.id).status == 200)
            for target in [nil, ben.id] {
                let a = try await tv.choose(target)
                #expect(try a.status == 403 && Self.code(a) == "parent_pin_needed")
            }
            #expect(try await tv.choose(mia.id).status == 200)   // staying is no leaving
            // the same through the device, also from another device
            #expect(try await tv.send("PATCH", "/devices/ger-\(tv.number)", #"{"profile_id": "\#(ben.id)"}"#).status == 403)
            let wrong = try await tv.choose(nil, pin: "1111")
            #expect(try wrong.status == 403 && Self.code(wrong) == "pin_wrong")
            // Wrong PINs lock this device only
            for _ in 1..<PinLock.attempts { _ = try await tv.choose(nil, pin: "1111") }
            #expect(try await tv.choose(nil, pin: "2468").status == 429)
            #expect(try await phone.send("POST", "/kids/unlock", #"{"pin": "2468"}"#).status == 200)

            let other = try Self.pair(u, "Bedroom")
            #expect(try await other.choose(mia.id).status == 200)
            #expect(try await other.choose(nil, pin: "2468").status == 200)
            #expect(try await other.get(Me.self, "/me").profileId != mia.id)
        }
    }

    /// A child must not administer, even on the device that manages the server.
    @Test func childHasNoAdministration() async throws {
        try await H.withServer { u in
            let phone = try Self.pair(u, "Phone")
            let mia = try await Self.child(phone)
            let admin = Client(u: u, token: u.token)
            #expect(try await admin.get(Me.self, "/me").permissions.contains(.manage))
            #expect(try await admin.choose(mia.id).status == 200)
            #expect(try await admin.get(Me.self, "/me").permissions.allSatisfy([.read, .play, .control].contains))
            for (m, p, t) in [("GET", "/settings", nil), ("PATCH", "/profiles/\(mia.id)", #"{"fsk": 18}"#), ("POST", "/profiles", #"{"name": "X"}"#),
                              ("PATCH", "/kids", #"{"pin": "0000"}"#), ("PATCH", "/kids", #"{"enabled": false}"#), ("GET", "/kids/unrated", nil),
                              ("PATCH", "/kids/profiles/\(mia.id)", #"{"age": 17}"#)] as [(String, String, String?)] {
                #expect(try await admin.send(m, p, t).status == 403, "\(m) \(p)")
            }
            #expect(try await admin.choose(nil, pin: "2468").status == 200)
            #expect(try await admin.send("GET", "/settings").status == 200)
            // Forgotten PIN: whoever manages sets a new one; earlier unlocks end
            #expect(try await admin.send("PATCH", "/kids", #"{"pin": "9753"}"#).status == 200)
            #expect(try await phone.send("GET", "/kids/unrated").status == 403)
            #expect(try await phone.send("POST", "/kids/unlock", #"{"pin": "2468"}"#).status == 403)
            #expect(try await phone.send("POST", "/kids/unlock", #"{"pin": "9753"}"#).status == 200)
        }
    }

    @Test func unlockEnds() async throws {
        let l = KidsUnlocks()
        l.unlock(1, now: 100)
        #expect(l.until(1, now: 100) == 100 + KidsUnlocks.seconds && l.until(1, now: 100 + KidsUnlocks.seconds) == nil && l.until(2, now: 100) == nil)
        try await H.withServer { u in
            let tv = try Self.pair(u, "TV")
            let mia = try await Self.child(tv)
            #expect(try await tv.choose(mia.id).status == 200)   // into the child profile: locked again
            #expect(try await tv.get(KidsArea.self, "/kids").unlockedUntil == nil)
            #expect(try await tv.choose(nil).status == 403)
            #expect(try await tv.send("POST", "/kids/unlock", #"{"pin": "2468"}"#).status == 200)
            #expect(try await tv.send("DELETE", "/kids/unlock").status == 204)
            #expect(try await tv.choose(nil).status == 403)
        }
    }

    /// Neither deleting a child nor its data leaves a device behind that sees everything.
    @Test func devicesOfDeletedChild() async throws {
        try await H.withServer { u in
            let phone = try Self.pair(u, "Phone"), tv = try Self.pair(u, "TV")
            let ben = try await Self.child(phone, age: 12, name: "Ben"), mia = try await Self.child(phone)
            #expect(try await tv.choose(ben.id).status == 200)
            #expect(try await phone.send("DELETE", "/kids/profiles/\(ben.id)").status == 204)
            #expect(try await tv.get(Me.self, "/me").profileId == mia.id)
            #expect(try u.services.catalog.strictestChild()?.id == mia.id)
            // An ordinary profile is not a child
            let std = try u.services.catalog.effectiveProfile(nil).id
            #expect(try await phone.send("DELETE", "/kids/profiles/\(std)").status == 404)
            #expect(try await phone.send("PATCH", "/kids/profiles/\(std)", #"{"age": 5}"#).status == 404)
            // Switching off frees the devices and keeps the child
            #expect(try await phone.send("PATCH", "/kids", #"{"enabled": false}"#).status == 200)
            #expect(try await tv.get(Me.self, "/me").profileId == std)
            #expect(try await phone.get(Listing<Profile>.self, "/profiles").items.contains { $0.id == mia.id })
        }
    }

    /// The access for outside belongs to the device: a child's own tablet with one is no guest and moves along as well.
    @Test func ownDeviceAwayOfDeletedChild() async throws {
        try await H.withServer { u in
            let phone = try Self.pair(u, "Phone"), tablet = try Self.pair(u, "Tablet"), access = u.services.access, now = Posix.now
            let ben = try await Self.child(phone, age: 12, name: "Ben"), mia = try await Self.child(phone)
            #expect(try await tablet.choose(ben.id).status == 200)
            _ = try access.deviceRelease(number: tablet.number, mayInvite: nil, awayAllowed: true, now: now)
            let home = try #require(try access.check(tablet.token, now: now))
            let own = try #require(try access.ownAccess(home, validUntil: nil, now: now))
            #expect(try access.profileNumber(own.0) == access.profileNumber(home))
            #expect(try await phone.send("DELETE", "/kids/profiles/\(ben.id)").status == 204)
            #expect(try await tablet.get(Me.self, "/me").profileId == mia.id)
            #expect(try access.check(own.secret, now: now) != nil)
            #expect(try await phone.send("PATCH", "/kids", #"{"enabled": false}"#).status == 200)
            #expect(try await tablet.get(Me.self, "/me").profileId == u.services.catalog.effectiveProfile(nil).id)
        }
    }

    @Test func newDeviceStartsAsStrictestChild() async throws {
        try await H.withServer { u in
            func pairing() async throws -> Client {
                let r = try await PairingHTTPTests.post(u, "/api/v2/pairing", #"{"device_name": "New", "device_kind": "tv", "platform": "tvos", "client": {"name": "Test", "version": "1.0"}}"#)
                let id = try H.decoder.decode(PairingProcess.self, from: Data(r.body)).id
                let code = try PairingHTTPTests.code(u, id)
                let ok = try await PairingHTTPTests.post(u, "/api/v2/pairing/\(id)/confirm", #"{"code": "\#(code)"}"#)
                return Client(u: u, token: try H.decoder.decode(PairingResult.self, from: Data(ok.body)).token)
            }
            let std = try u.services.catalog.effectiveProfile(nil).id
            #expect(try await pairing().get(Me.self, "/me").profileId == std)   // off: nothing changes
            let phone = try Self.pair(u, "Phone")
            _ = try await Self.child(phone, age: 12, name: "Ben")
            let mia = try await Self.child(phone)
            let new = try await pairing()
            #expect(try await new.get(Me.self, "/me").profileId == mia.id)
            #expect(try await new.choose(std).status == 403)
            #expect(try await new.choose(std, pin: "2468").status == 200)
        }
    }

    @Test func childIsNeverDefault() async throws {
        try await H.withServer { u in
            let mia = try await Self.child(try Self.pair(u, "Phone"))
            #expect(try await Client(u: u, token: u.token).send("PATCH", "/profiles/\(mia.id)", #"{"standard": true}"#).status == 400)
        }
    }

    @Test func mergeKeepsHidden() async throws {
        try await H.withServer { u in
            let phone = try Self.pair(u, "Phone"), k = u.services.catalog
            let mia = try await Self.child(phone)
            let n = try #require(AccessGrant.number(mia.id, prefix: "pro-"))
            try k.db.withLock {
                try k.releaseStore(.title(1), true, profile: n, now: 1)
                try k.releaseStore(.title(2), false, profile: n, now: 1)
                try k.releasesMove(from: 2, to: 1)
            }
            #expect(try k.profile(n)?.rules.title == [1: false])
        }
    }

    @Test func exportCarriesDecisions() async throws {
        try await H.withServer { u in
            let phone = try Self.pair(u, "Phone"), k = u.services.catalog
            let mia = try await Self.child(phone)
            let t = try #require(try await phone.titles().sorted().first ?? "tit-1")
            #expect(try await phone.send("PUT", "/kids/releases/titles/\(t)", #"{"rule": "hidden"}"#).status == 200)
            let e = try CatalogExport.off(try k.export(access: nil, now: Posix.now).text())
            let c = try #require(e.profiles?.first { "pro-\($0.nr)" == mia.id }?.child)
            let n = try #require(AccessGrant.number(t, prefix: "tit-")), pin = try k.kidsPin()
            #expect(c.age == 6 && c.titles == [n: false])
            #expect(pin != nil && e.kidsPin == pin)
        }
    }
}
