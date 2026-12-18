import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

private func with(_ token: String) -> [String] { ["-H", "Authorization: Bearer \(token)"] }

private func json(_ u: H.Environment, _ method: String, _ path: String, _ text: String, token: String) async throws -> H.Response {
    try await H.curl(u, path, ["-X", method, "-H", "content-type: application/json", "--data-binary", text] + with(token), register: false)
}

private func readInto<T: Decodable>(_ t: T.Type, _ a: H.Response) throws -> T { try WireProtocol.decoder.decode(t, from: Data(a.body)) }

/// Profiles per server: creation, choice with PIN, age rating, data per profile, deletion.
@Suite("Profiles") struct ProfileTests {
    /// Set the FSK of a title (like the lookup does: metadata).
    static func fsk(_ k: Catalog, _ title: String, _ value: Int?) throws {
        let n = try #require(AccessGrant.number(title, prefix: "tit-"))
        var m = MetadataRecord()
        m.fsk = value
        try k.db.withLock {
            let s = try k.db.instruction("INSERT OR REPLACE INTO metadata (title, snapshot, data, fetched) VALUES (?, ?, ?, ?)")
            s.bindTo(1, n); s.bindTo(2, "test"); s.bindTo(3, try Catalog.json(m)); s.bindTo(4, Posix.now)
            try s.done()
        }
        k.forget()
    }

    @Test func profileAndAgeRating() async throws {
        try await H.withServer { u in
            let z = u.services.access, k = u.services.catalog
            let tv = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: Posix.now)
            let (_, tvToken, _) = try z.createAfterPairing(name: "TV", device: tv.number, now: Posix.now)
            let all = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items
            try #require(all.count >= 3)
            let from18 = all[0].id, from6 = all[1].id, without = all[2].id
            try Self.fsk(k, from18, 18)
            try Self.fsk(k, from6, 6)

            // At the start only the default profile
            let start = try readInto(Listing<Profile>.self, try await H.curl(u, "/api/v2/profiles")).items
            #expect(start.count == 1 && start[0].standard && start[0].name == Catalog.standardProfileName)
            let std = start[0]
            #expect(try readInto(Me.self, try await H.curl(u, "/api/v2/me", with(tvToken), register: false)).profileId == std.id)

            // Creation with field validation; the PIN is never in the response
            let wrong = try await json(u, "POST", "/api/v2/profiles", #"{"name": "Kids", "color": "red"}"#, token: u.token)
            #expect(try wrong.status == 400 && (readInto(Problem.self, wrong)).detailValues?["field"]?.text == "color")
            #expect(try await json(u, "POST", "/api/v2/profiles", #"{"name": "Kids", "pin": "12"}"#, token: u.token).status == 400)
            #expect(try await json(u, "POST", "/api/v2/profiles", #"{"name": "Kids", "fsk": 7}"#, token: u.token).status == 400)
            #expect(try await json(u, "POST", "/api/v2/profiles", #"{"name": "Kids"}"#, token: tvToken).status == 403)   // maintain is missing
            let a = try await json(u, "POST", "/api/v2/profiles", ##"{"name": "Kids", "color": "#33AA55", "symbol": "star", "fsk": 12, "pin": "1234"}"##, token: u.token)
            #expect(a.status == 201 && !String(decoding: a.body, as: UTF8.self).contains("1234"))
            let children = try readInto(Profile.self, a)
            #expect(children.pinSet && children.fsk == 12 && !children.standard)

            // Switching: without or with a wrong PIN 403, with the PIN 200
            let withoutPin = try await json(u, "PATCH", "/api/v2/me", #"{"profile_id": "\#(children.id)"}"#, token: tvToken)
            #expect(try withoutPin.status == 403 && (readInto(Problem.self, withoutPin)).code == "pin_wrong")
            #expect(try await json(u, "PATCH", "/api/v2/me", #"{"profile_id": "pro-999"}"#, token: tvToken).status == 400)
            let switched = try await json(u, "PATCH", "/api/v2/me", #"{"profile_id": "\#(children.id)", "pin": "1234"}"#, token: tvToken)
            #expect(try switched.status == 200 && (readInto(Me.self, switched)).profileId == children.id)
            #expect(try readInto(Device.self, try await H.curl(u, "/api/v2/devices/\(tv.id)")).profileId == children.id)

            // Age rating: list, detail, variants, negotiation, media
            let view = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles?limit=200", with(tvToken), register: false)).items.map(\.id)
            #expect(view.contains(from6) && !view.contains(from18) && !view.contains(without))
            #expect(try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles?limit=200")).items.contains { $0.id == from18 })
            let detail = try await H.curl(u, "/api/v2/titles/\(from18)", with(tvToken), register: false)
            #expect(try detail.status == 403 && (readInto(Problem.self, detail)).code == "age_rating")
            #expect(try await H.curl(u, "/api/v2/titles/\(from18)/variants", with(tvToken), register: false).status == 403)
            #expect(try await H.curl(u, "/api/v2/titles/\(from6)", with(tvToken), register: false).status == 200)
            let variants = try JSONSerialization.jsonObject(with: Data(try await H.curl(u, "/api/v2/titles/\(from18)/variants").body)) as? [String: Any]
            let file = try #require(((variants?["items"] as? [[String: Any]])?.first)?["id"] as? String)
            let stream = try await H.curl(u, "/api/v2/files/\(file)/stream", ["-r", "0-15"] + with(tvToken), register: false)
            #expect(try stream.status == 403 && (readInto(Problem.self, stream)).code == "age_rating")
            #expect(try await H.curl(u, "/api/v2/files/\(file)/stream", ["-r", "0-15"]).status == 206)
            let negotiate = try await json(u, "POST", "/api/v2/playback/negotiate",
                                            #"{"title_id": "\#(from18)", "capabilities": {"container": ["mkv"], "video": ["h264"], "audio": ["aac"]}}"#, token: tvToken)
            #expect(try negotiate.status == 403 && (readInto(Problem.self, negotiate)).detailCode == "age_rating_title")
            let reviewList = String(decoding: try await H.curl(u, "/api/v2/review?limit=200", with(tvToken), register: false).body, as: UTF8.self)
            #expect(!reviewList.contains("\"\(from18)\""))

            // Progress and watchlist per profile
            #expect(try await json(u, "PUT", "/api/v2/progress/\(from6)", #"{"position": 60, "changed_at": "2026-11-09T10:00:00Z"}"#, token: tvToken).status == 200)
            #expect(try await H.curl(u, "/api/v2/progress/\(from6)", with(tvToken), register: false).status == 200)
            #expect(try await H.curl(u, "/api/v2/progress/\(from6)").status == 404)
            #expect(try await json(u, "PUT", "/api/v2/lists/watchlist/\(from6)", "", token: tvToken).status == 201)
            #expect(try readInto(Listing<ListItem>.self, try await H.curl(u, "/api/v2/lists/watchlist")).items.isEmpty)
            #expect(try k.listTitle("watchlist", account: children.id).count == 1)

            // Change: rating up, PIN removed; standard false is not allowed
            let changed = try await json(u, "PATCH", "/api/v2/profiles/\(children.id)", #"{"fsk": 18, "pin": null}"#, token: u.token)
            #expect(try changed.status == 200 && (readInto(Profile.self, changed)).fsk == 18 && !(readInto(Profile.self, changed)).pinSet)
            #expect(try await H.curl(u, "/api/v2/titles/\(from18)", with(tvToken), register: false).status == 200)
            #expect(try await json(u, "PATCH", "/api/v2/profiles/\(children.id)", #"{"standard": false}"#, token: u.token).status == 400)

            // Delete: not the default, otherwise together with its data; the device then uses the default profile
            let stdDelete = try await H.curl(u, "/api/v2/profiles/\(std.id)", ["-X", "DELETE"])
            #expect(try stdDelete.status == 409 && (readInto(Problem.self, stdDelete)).code == "profile_default")
            #expect(try await H.curl(u, "/api/v2/profiles/\(children.id)", ["-X", "DELETE"]).status == 204)
            #expect(try await H.curl(u, "/api/v2/profiles/\(children.id)").status == 404)
            #expect(try readInto(Me.self, try await H.curl(u, "/api/v2/me", with(tvToken), register: false)).profileId == std.id)
            #expect(try k.listTitle("watchlist", account: children.id).isEmpty)
            #expect(try k.progress(title: try #require(AccessGrant.number(from6, prefix: "tit-")), profile: try #require(AccessGrant.number(children.id, prefix: "pro-"))) == nil)
        }
    }

    @Test func pinLock() async throws {
        try await H.withServer { u in
            let a = try await json(u, "POST", "/api/v2/profiles", #"{"name": "Guest", "pin": "4711"}"#, token: u.token)
            let guest = try readInto(Profile.self, a)
            for _ in 1..<PinLock.attempts {
                #expect(try await json(u, "PATCH", "/api/v2/me", #"{"profile_id": "\#(guest.id)", "pin": "0000"}"#, token: u.token).status == 403)
            }
            #expect(try await json(u, "PATCH", "/api/v2/me", #"{"profile_id": "\#(guest.id)", "pin": "0000"}"#, token: u.token).status == 403)
            // locked, even with the right PIN
            let locked = try await json(u, "PATCH", "/api/v2/me", #"{"profile_id": "\#(guest.id)", "pin": "4711"}"#, token: u.token)
            #expect(locked.status == 429 && locked.header["retry-after"] != nil)
            // Going back to the default profile always works (without a PIN)
            #expect(try await json(u, "PATCH", "/api/v2/me", #"{"profile_id": null}"#, token: u.token).status == 200)
            // Audit: wrong PINs are recorded
            #expect(u.services.audit.items(limit: 50).contains { $0.kind == "profile_pin_wrong" })
        }
    }

    /// The media lock reads the FSK from an index of the title list; it follows every change.
    @Test func mediaLockFollowsChange() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let title = try #require(try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items.first?.id)
            let n = try #require(AccessGrant.number(title, prefix: "tit-"))
            let variant = try #require(try k.db.withLock { () throws -> Int64? in
                let s = try k.db.instruction("SELECT id FROM variant WHERE title = ?")
                s.bindTo(1, n)
                return try s.line() ? s.number(0) : nil
            })
            guard case let .ok(p) = try k.profileCreate(ProfileCreation(name: "Twelve", fsk: 12), now: Posix.now) else {
                Issue.record("profile"); return
            }
            #expect(try !k.sees(p, variant: variant) && !k.sees(p, title: n))   // hidden without FSK
            try Self.fsk(k, title, 6)
            #expect(try k.sees(p, variant: variant) && k.sees(p, title: n))
            try Self.fsk(k, title, 16)
            #expect(try !k.sees(p, variant: variant))
            k.forget(title: [n])   // refresh the row instead of a rebuild
            #expect(try !k.sees(p, variant: variant))
            #expect(try k.sees(p, variant: 999_999) && k.sees(p, title: 999_999))   // unknown: 404 from the handler
        }
    }

    /// Images and episode list of a series: 403 if the profile sees none of its episodes (list 15 item 4).
    @Test func seriesLocked() async throws {
        try await H.withServer { u in
            let z = u.services.access, k = u.services.catalog
            let all = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items
            try #require(all.count >= 2)
            for (i, t) in all.prefix(2).enumerated() {
                let n = try #require(AccessGrant.number(t.id, prefix: "tit-"))
                guard case .changed = try k.identityChange(n, IdentityChange(kind: .episode, series: .set(SeriesReference(tmdbId: 1408, title: "Dr. House", season: 1, episode: i + 1))),
                                                                ifEqual: nil, from: "test", now: 1) else { Issue.record("episode"); return }
            }
            let tv = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: Posix.now)
            let (tvT, tvToken, _) = try z.createAfterPairing(name: "TV", device: tv.number, now: Posix.now)
            guard case let .ok(p) = try k.profileCreate(ProfileCreation(name: "Kids", fsk: 12), now: Posix.now) else { Issue.record("profile"); return }
            try z.profileChoose(tvT, p.number)
            // Episodes without FSK: the profile sees none
            for path in ["/api/v2/series/ser-1408/images/poster", "/api/v2/series/ser-1408/images/backdrop", "/api/v2/series/ser-1408/episodes"] {
                let a = try await H.curl(u, path, with(tvToken), register: false)
                #expect(try a.status == 403 && readInto(Problem.self, a).code == "age_rating", "\(path)")
                #expect(try await H.curl(u, path).status != 403, "\(path) without profile")
            }
            #expect(try await H.curl(u, "/api/v2/series/ser-doesnotexist/images/poster", with(tvToken), register: false).status == 404)
            // One episode rated 6: series visible, image missing (404 instead of 403), episode list 200

            try Self.fsk(k, all[1].id, 6)
            #expect(try await H.curl(u, "/api/v2/series/ser-1408/images/poster", with(tvToken), register: false).status == 404)
            let f = try await H.curl(u, "/api/v2/series/ser-1408/episodes", with(tvToken), register: false)
            #expect(try f.status == 200 && readInto(SearchResult.self, f).items.map(\.id) == [all[1].id])
        }
    }
}
