import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// Time rules of the kids area (docs/server.md "Kids area"): amount per day, hours, the natural end, exceptions of the parents.
@Suite("Kids area: time rules") struct KidsTimesTests {
    private static let rule = ChildDayRule(pieces: 1, minutes: 30, from: "16:00", to: "18:30")
    private static func times(_ u: TimeUnit) -> ChildTimes {
        ChildTimes(enabled: true, unit: u, schoolDay: rule, weekend: ChildDayRule(pieces: 2, minutes: 90, from: "08:00", to: "19:00"), timeZone: "Europe/Berlin")
    }

    /// Thursday, 31 December 2026, by the clock in Berlin
    private static func at(_ h: Int, _ m: Int = 0) -> KidsClock.Now {
        KidsClock.now(1_798_671_600 + Int64(h * 3600 + m * 60), zone: "Europe/Berlin")
    }

    /// Plays from `start`, one report every 30 seconds
    private static func play(_ d: inout KidsDay, _ t: ChildTimes, title: Int64 = 1, cost: Int = 1, minutes: Int, duration: Double, from start: KidsClock.Now, position: Double = 0) {
        for i in 0...(minutes * 2) {
            var n = start
            n.time += Int64(i * 30); n.second += i * 30
            KidsClock.report(&d, t, n, title: title, cost: cost, position: position + Double(i * 30), duration: duration)
        }
    }

    @Test func clock() {
        let n = Self.at(17, 5)
        #expect(n.day == "2026-12-31" && !n.weekend && n.second == 17 * 3600 + 300)
        #expect(KidsClock.now(n.time + 2 * 86400, zone: "Europe/Berlin").weekend)
        // The day of the family, not that of the server
        #expect(KidsClock.now(n.time, zone: "Asia/Tokyo").day == "2027-01-01")
        #expect(KidsClock.second("08:30") == 30600 && KidsClock.second("24:00") == 86400)
        for s in ["8:30", "24:01", "12:60", "ab:cd", "", "12:30:00"] { #expect(KidsClock.second(s) == nil, "\(s)") }
    }

    @Test func pieces() {
        let t = Self.times(.pieces)
        var d = KidsDay()
        #expect(KidsClock.today(t, d, Self.at(16)).piecesLeft == 1)
        #expect(KidsClock.refusesStart(t, d, Self.at(16), title: 1, cost: 1) == nil)
        #expect(KidsClock.refusesStart(t, d, Self.at(16), title: 9, cost: 2) == .amount, "a film is worth two episodes")
        // A look does not count
        Self.play(&d, t, title: 5, minutes: 1, duration: 1500, from: Self.at(16))
        #expect(KidsClock.today(t, d, Self.at(16, 2)).piecesLeft == 1)
        // The episode counts, runs on, and may be continued after a break; another one may not start
        Self.play(&d, t, minutes: 10, duration: 1500, from: Self.at(16, 5))
        let s = KidsClock.today(t, d, Self.at(16, 15))
        #expect(s.piecesLeft == 0 && s.reason == .amount && s.stopBy == nil)
        #expect(KidsClock.refusesStart(t, d, Self.at(17), title: 1, cost: 1) == nil)
        #expect(KidsClock.refusesStart(t, d, Self.at(17), title: 2, cost: 1) == .amount)
        // Seen to the end: the same episode again is a new one
        Self.play(&d, t, minutes: 15, duration: 1500, from: Self.at(16, 20), position: 600)
        #expect(KidsClock.refusesStart(t, d, Self.at(17), title: 1, cost: 1) == .amount)
        #expect(KidsClock.refusesStream(t, d, Self.at(16, 36), title: 1, cost: 1) == nil, "the end credits still load")
        KidsClock.change(&d, t, Self.at(17), ChildTodayChange(more: true))
        #expect(KidsClock.today(t, d, Self.at(17)).piecesLeft == 1)
    }

    @Test func minutesAndNaturalEnd() {
        let t = Self.times(.minutes)
        var d = KidsDay()
        Self.play(&d, t, cost: 2, minutes: 20, duration: 5400, from: Self.at(16))
        #expect(KidsClock.today(t, d, Self.at(16, 20)).minutesLeft == 10)
        Self.play(&d, t, cost: 2, minutes: 12, duration: 5400, from: Self.at(16, 20), position: 1200)
        let s = KidsClock.today(t, d, Self.at(16, 32))
        #expect(s.reason == .amount && s.minutesLeft == 0)
        // 30 minutes were full at 16:30, the natural end is until 16:45, then the server refuses
        #expect(s.stopBy.flatMap(TimeFormat.fromISO) == Self.at(16, 45).time)
        #expect(KidsClock.refusesStart(t, d, Self.at(16, 33), title: 1, cost: 2) == .amount)
        #expect(KidsClock.refusesStream(t, d, Self.at(16, 47), title: 1, cost: 2) == nil)
        #expect(KidsClock.refusesStream(t, d, Self.at(16, 49), title: 1, cost: 2) == .amount)
        #expect(KidsClock.refusesStream(t, d, Self.at(16, 33), title: 2, cost: 2) == .amount, "nothing new")
        KidsClock.change(&d, t, Self.at(16, 50), ChildTodayChange(more: true))
        #expect(KidsClock.today(t, d, Self.at(16, 50)).minutesLeft == 30, "30 minutes from now, although 2 were over")
        #expect(KidsClock.refusesStream(t, d, Self.at(16, 50), title: 1, cost: 2) == nil)
    }

    @Test func pausesAndJumpsAreNotWatching() {
        let t = Self.times(.minutes)
        var d = KidsDay()
        KidsClock.report(&d, t, Self.at(16), title: 1, cost: 2, position: 100, duration: 5400)
        KidsClock.report(&d, t, Self.at(16, 1), title: 1, cost: 2, position: 100, duration: 5400)   // paused
        KidsClock.report(&d, t, Self.at(16, 20), title: 1, cost: 2, position: 110, duration: 5400)   // long gap
        #expect(d.seconds == 0)
        KidsClock.report(&d, t, Self.at(16, 21), title: 1, cost: 2, position: 4000, duration: 5400)  // jump
        #expect(d.seconds == 60)
    }

    @Test func hours() {
        let t = Self.times(.pieces)
        var d = KidsDay()
        #expect(KidsClock.today(t, d, Self.at(15, 59)).reason == .hours)
        #expect(KidsClock.today(t, d, Self.at(18, 10)).minutesLeft == 20)
        #expect(KidsClock.refusesStart(t, d, Self.at(18, 30), title: 1, cost: 1) == .hours)
        Self.play(&d, t, minutes: 10, duration: 2700, from: Self.at(18, 25))
        #expect(KidsClock.refusesStream(t, d, Self.at(18, 40), title: 1, cost: 1) == nil)
        #expect(KidsClock.refusesStream(t, d, Self.at(18, 50), title: 1, cost: 1) == .hours)
        KidsClock.change(&d, t, Self.at(18, 50), ChildTodayChange(more: true))
        #expect(KidsClock.today(t, d, Self.at(19)).reason == nil)
        #expect(KidsClock.today(t, d, Self.at(19, 51)).reason == .hours)
    }

    @Test func eveningAndTogether() {
        let t = Self.times(.minutes)
        var d = KidsDay()
        KidsClock.change(&d, t, Self.at(17), ChildTodayChange(together: true))
        Self.play(&d, t, cost: 2, minutes: 60, duration: 5400, from: Self.at(17))
        #expect(d.seconds == 0 && !KidsClock.today(t, d, Self.at(20)).limited && KidsClock.today(t, d, Self.at(21, 1)).limited)
        KidsClock.change(&d, t, Self.at(18), ChildTodayChange(evening: true, together: false))
        #expect(KidsClock.today(t, d, Self.at(23)).evening && KidsClock.refusesStart(t, d, Self.at(23), title: 3, cost: 2) == nil)
        KidsClock.change(&d, t, Self.at(18), ChildTodayChange(evening: false))
        #expect(KidsClock.today(t, d, Self.at(23)).reason == .hours)
    }

    @Test func invalidRules() {
        #expect(KidsClock.invalid(Self.times(.pieces)) == nil && KidsClock.invalid(.suggestion(age: 4)) == nil)
        var t = Self.times(.pieces); t.schoolDay.to = "16:00"
        #expect(KidsClock.invalid(t)?.field == "times.school_day")
        t = Self.times(.pieces); t.timeZone = "Mars/Base"
        #expect(KidsClock.invalid(t)?.field == "times.time_zone")
        t = Self.times(.minutes); t.weekend.minutes = 0
        #expect(KidsClock.invalid(t)?.field == "times.weekend.minutes")
    }

    // MARK: Against the server

    private static func device(_ u: H.Environment, _ name: String) throws -> String {
        let z = u.services.access
        let g = try z.deviceCreate(name: name, kind: "tv", platform: "tvos", client: "", now: Posix.now)
        return try z.createAfterPairing(name: name, device: g.number, now: Posix.now).secret
    }

    private static func send(_ u: H.Environment, _ token: String, _ method: String, _ path: String, _ text: String? = nil) async throws -> H.Response {
        var a = ["-X", method, "-H", "Authorization: Bearer \(token)"]
        if let text { a += ["-H", "content-type: application/json", "--data-binary", text] }
        return try await H.curl(u, "/api/v2" + path, a, register: false)
    }

    private static func read<T: Decodable>(_ t: T.Type, _ a: H.Response) throws -> T { try WireProtocol.decoder.decode(t, from: Data(a.body)) }

    @Test func endToEnd() async throws {
        try await H.withServer { u in
            let phone = try Self.device(u, "Phone"), tv = try Self.device(u, "TV"), k = u.services.catalog
            let title = try #require(try Self.read(SearchResult.self, try await Self.send(u, phone, "GET", "/titles?limit=200")).items.first)
            let file = try #require(try Self.read(Listing<File>.self, try await Self.send(u, phone, "GET", "/titles/\(title.id)/variants")).items.first).id
            try ProfileTests.fsk(k, title.id, 0)
            #expect(try await Self.send(u, phone, "PATCH", "/kids", #"{"pin": "2468"}"#).status == 200)
            let mia = try Self.read(Profile.self, try await Self.send(u, phone, "POST", "/kids/profiles", #"{"name": "Mia", "age": 6}"#))
            #expect(mia.times == .suggestion(age: 6) && mia.times?.enabled == false)
            #expect(try await Self.send(u, tv, "PATCH", "/me", "{\"profile_id\": \"\(mia.id)\"}").status == 200)
            #expect(try Self.read(ChildToday.self, try await Self.send(u, tv, "GET", "/kids/today")) == ChildToday(limited: false))
            #expect(try await Self.send(u, tv, "GET", "/files/\(file)/stream").status == 200)
            // Exceptions need rules
            #expect(try await Self.send(u, phone, "PATCH", "/kids/profiles/\(mia.id)/today", #"{"more": true}"#).status == 409)

            // All day, 1 episode; used up by another title
            let day = #"{"pieces": 2, "minutes": 30, "from": "00:00", "to": "24:00"}"#
            let on = "{\"times\": {\"enabled\": true, \"unit\": \"pieces\", \"school_day\": \(day), \"weekend\": \(day), \"time_zone\": \"Europe/Berlin\"}}"
            #expect(try await Self.send(u, tv, "PATCH", "/kids/profiles/\(mia.id)", on).status == 403, "not with the child's device alone")
            #expect(try Self.read(Profile.self, try await Self.send(u, phone, "PATCH", "/kids/profiles/\(mia.id)", on)).times?.enabled == true)
            #expect(try Self.read(ChildToday.self, try await Self.send(u, tv, "GET", "/kids/today")).piecesLeft == 2)
            let p = try #require(try k.children().first), now = Posix.now
            for i in 0...10 { try k.kidsReport(p, title: 9999, position: Double(i * 30), duration: 1500, changed: now - 300 + Int64(i * 30), now: now - 300 + Int64(i * 30)) }
            #expect(try Self.read(ChildToday.self, try await Self.send(u, tv, "GET", "/kids/today")).reason == .amount)
            let negotiate = "{\"title_id\": \"\(title.id)\", \"capabilities\": {\"container\": [\"matroska\", \"mp4\"], \"video\": [], \"audio\": []}}"
            for a in [try await Self.send(u, tv, "GET", "/files/\(file)/stream"), try await Self.send(u, tv, "POST", "/playback/negotiate", negotiate)] {
                #expect(a.status == 403 && String(decoding: a.body, as: UTF8.self).contains("kids_time_over"), "\(a.status) \(String(decoding: a.body, as: UTF8.self))")
            }
            // The page itself stays readable, adults are not concerned
            #expect(try await Self.send(u, tv, "GET", "/titles/\(title.id)").status == 200)
            #expect(try await Self.send(u, phone, "GET", "/files/\(file)/stream").status == 200)

            // At the TV with the PIN
            #expect(try await Self.send(u, tv, "PATCH", "/kids/profiles/\(mia.id)/today", #"{"evening": true}"#).status == 403)
            #expect(try await Self.send(u, tv, "POST", "/kids/unlock", #"{"pin": "2468"}"#).status == 200)
            #expect(try Self.read(ChildToday.self, try await Self.send(u, tv, "PATCH", "/kids/profiles/\(mia.id)/today", #"{"evening": true}"#)).evening)
            #expect(try await Self.send(u, tv, "GET", "/files/\(file)/stream").status == 200)
            #expect(try await Self.send(u, tv, "PATCH", "/kids/profiles/\(mia.id)/today", #"{"evening": false, "together": true}"#).status == 200)
            #expect(try Self.read(ChildToday.self, try await Self.send(u, tv, "GET", "/kids/today")).togetherUntil != nil)

            // Off: the rules stay, nothing is limited
            let bad = on.replacingOccurrences(of: "Europe/Berlin", with: "Mars/Base")
            #expect(try await Self.send(u, phone, "PATCH", "/kids/profiles/\(mia.id)", bad).status == 400)
            #expect(try k.children().first?.times?.timeZone == "Europe/Berlin")
        }
    }

    /// A time zone in which it is about noon: no change of day during a test.
    private static func noon() -> String {
        let offset = 12 - Int(Posix.now % 86400 / 3600)
        // POSIX sign: Etc/GMT-5 is five hours ahead
        return offset == 0 ? "Etc/GMT" : "Etc/GMT\(offset > 0 ? "-" : "+")\(abs(offset))"
    }

    /// The progress reports of the player use up the minutes: 21 reports 30 seconds apart are 10 of 30 minutes.
    @Test func reportsCount() async throws {
        try await H.withServer { u in
            let phone = try Self.device(u, "Phone"), k = u.services.catalog
            let title = try #require(try Self.read(SearchResult.self, try await Self.send(u, phone, "GET", "/titles?limit=1")).items.first).id
            try ProfileTests.fsk(k, title, 0)
            _ = try await Self.send(u, phone, "PATCH", "/kids", #"{"pin": "2468"}"#)
            guard case let .ok(p) = try k.childCreate(ChildCreation(name: "Mia", age: 6), now: Posix.now) else { Issue.record("no child"); return }
            var t = Self.times(.minutes)
            t.schoolDay = ChildDayRule(pieces: 1, minutes: 30, from: "00:00", to: "24:00"); t.weekend = t.schoolDay
            t.timeZone = Self.noon()
            #expect(try k.childChange(p.number, ChildChange(times: t), now: Posix.now) != .missing)
            _ = try await Self.send(u, phone, "PATCH", "/me", "{\"profile_id\": \"\(p.id)\"}")
            func left() async throws -> Int? { try Self.read(ChildToday.self, try await Self.send(u, phone, "GET", "/kids/today")).minutesLeft }
            #expect(try await left() == 30)
            for i in 0...20 {
                // 30 seconds pass between two reports
                try k.db.withLock { try k.db.run("UPDATE kids_watched SET last_at = last_at - 30") }
                #expect(try await Self.send(u, phone, "PUT", "/progress/\(title)", "{\"position\": \(10 + i * 30), \"duration\": 3000, \"changed_at\": \"\(TimeFormat.iso(Posix.now))\"}").status == 200)
            }
            #expect(try await left() == 20)
        }
    }

    /// A device whose clock is ahead uses up the minutes like any other: a time in the future can only be a wrong clock.
    @Test func reportsFromAFastClockCount() async throws {
        try await H.withServer { u in
            let phone = try Self.device(u, "Phone"), k = u.services.catalog
            let title = try #require(try Self.read(SearchResult.self, try await Self.send(u, phone, "GET", "/titles?limit=1")).items.first).id
            try ProfileTests.fsk(k, title, 0)
            _ = try await Self.send(u, phone, "PATCH", "/kids", #"{"pin": "2468"}"#)
            guard case let .ok(p) = try k.childCreate(ChildCreation(name: "Mia", age: 6), now: Posix.now) else { Issue.record("no child"); return }
            var t = Self.times(.minutes)
            t.schoolDay = ChildDayRule(pieces: 1, minutes: 30, from: "00:00", to: "24:00"); t.weekend = t.schoolDay
            t.timeZone = Self.noon()
            #expect(try k.childChange(p.number, ChildChange(times: t), now: Posix.now) != .missing)
            _ = try await Self.send(u, phone, "PATCH", "/me", "{\"profile_id\": \"\(p.id)\"}")
            for i in 0...20 {
                try k.db.withLock { try k.db.run("UPDATE kids_watched SET last_at = last_at - 30") }
                #expect(try await Self.send(u, phone, "PUT", "/progress/\(title)", "{\"position\": \(10 + i * 30), \"duration\": 3000, \"changed_at\": \"\(TimeFormat.iso(Posix.now + 3600))\"}").status == 200)
            }
            #expect(try Self.read(ChildToday.self, try await Self.send(u, phone, "GET", "/kids/today")).minutesLeft == 20)
        }
    }
}
