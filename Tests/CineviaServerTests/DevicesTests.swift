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

/// Event stream as curl in the background; `events` reads what has arrived so far. Also used in TitleTests: wait for an
/// event instead of `curl --max-time 2` (that was too short under load, CI 28680 and 29530).
final class MediaStream {
    let p = Process()
    let file: String

    init(_ u: HTTPTests.Environment, token: String, path: String = "/api/v2/events", header: [String] = [], seconds: Int = 15) throws {
        file = u.base + "/stream-\(UUID().uuidString).txt"
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "-N", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "--max-time", String(seconds),
                       "-D", file + ".head", "-o", file] + with(token) + header.flatMap { ["-H", $0] } + [u.url(path)]
        try p.run()
    }

    /// The server has sent the headers; the subscription already exists then (it is created right after).
    var connected: Bool { ((try? String(contentsOfFile: file + ".head", encoding: .utf8)) ?? "").contains(" 200") }

    static func text(_ file: String) -> String { (try? String(contentsOfFile: file, encoding: .utf8)) ?? "" }
    var text: String { (try? String(contentsOfFile: file, encoding: .utf8)) ?? "" }

    /// (id, event, data) per block.
    var events: [(id: String?, type: String?, data: [String: Any])] { Self.events(text) }

    static func events(_ text: String) -> [(id: String?, type: String?, data: [String: Any])] {
        text.components(separatedBy: "\n\n").compactMap { block in
            var id: String?, type: String?, data: [String: Any] = [:]
            for z in block.split(separator: "\n") {
                if z.hasPrefix("id: ") { id = String(z.dropFirst(4)) }
                if z.hasPrefix("event: ") { type = String(z.dropFirst(7)) }
                if z.hasPrefix("data: "), let d = try? JSONSerialization.jsonObject(with: Data(z.dropFirst(6).utf8)) as? [String: Any] {
                    data = d["data"] as? [String: Any] ?? [:]
                }
            }
            return type == nil ? nil : (id, type, data)
        }
    }

    func waitFor(_ condition: () async -> Bool, seconds: Double = 10) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition()
    }

    /// Without `waitUntilExit()`: in the full run that hung in a mutex of NSConcreteTask and held
    /// a thread of the cooperative pool meanwhile (sampled with `sample`, session 4 block 2).
    func closeHandle() async { await p.stop() }
    var running: Bool { p.isRunning }
}

// Limit under full test load: on macOS 233 s for controlThroughTheServer, in the container next to a GitLab runner over 180 s (server session 83)
@Suite("Devices and control", .serialized, .timeLimit(.minutes(8)))
struct DevicesTests {
    /// Conformance S25 to S31 and the gaps found by the app (the app's open-issues doc, control section).
    @Test func controlThroughTheServer() async throws {
        try await H.withServer { u in
            let z = u.services.access
            let now = Posix.now
            let tv = try z.deviceCreate(name: "Living room", kind: "tv", platform: "tvos", client: "", now: now)
            let (_, tvToken, _) = try z.createAfterPairing(name: "Living room", device: tv.number, now: now)
            let remote = try z.deviceCreate(name: "Phone", kind: "phone", platform: "ios", client: "", now: now)
            let (_, remoteToken, _) = try z.createAfterPairing(name: "Phone", device: remote.number, now: now)
            let (_, onlyRead) = try z.create(name: "read", permissions: [.read], now: now)
            let title = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items[0].id

            // S25: list, single, unknown
            let list = try readInto(Listing<Device>.self, try await H.curl(u, "/api/v2/devices", with(remoteToken), register: false))
            #expect(list.items.map(\.id) == [tv.id, remote.id] && list.items.allSatisfy { !$0.connected })
            let one = try readInto(Device.self, try await H.curl(u, "/api/v2/devices/\(tv.id)"))
            #expect(one.name == "Living room" && one.kind == .tv && one.controllable == true && one.lastConnected == nil)
            #expect(try await H.curl(u, "/api/v2/devices/ger-nonexistent").status == 404)
            #expect(try await H.curl(u, "/api/v2/devices/ger-999").status == 404)

            // S26: PATCH own device; another device only with manage; empty 400
            let f = #"{"capabilities": {"container": ["mkv"], "video": ["hevc", "h264"], "audio": ["eac3"]}}"#
            let p = try await json(u, "PATCH", "/api/v2/devices/\(tv.id)", f, token: tvToken)
            #expect(p.status == 200)
            #expect(try readInto(Device.self, p).capabilities?.video == [.hevc, .h264])
            #expect(try await json(u, "PATCH", "/api/v2/devices/\(tv.id)", "{}", token: tvToken).status == 400)
            #expect(try await json(u, "PATCH", "/api/v2/devices/\(tv.id)", #"{"name": "Cinema"}"#, token: remoteToken).status == 403)
            let renamed = try await json(u, "PATCH", "/api/v2/devices/\(tv.id)", #"{"name": "Cinema"}"#, token: u.token)
            #expect(try readInto(Device.self, renamed).name == "Cinema" && (try readInto(Device.self, renamed).capabilities?.audio) == [.eac3])

            // S27: not connected -> immediate 409; without control 403
            let start = #"{"title_id": "\#(title)"}"#
            let not = try await json(u, "POST", "/api/v2/devices/\(tv.id)/playback", start, token: remoteToken)
            #expect(try not.status == 409 && (try readInto(Problem.self, not).code) == "device_unreachable")
            #expect(try await json(u, "POST", "/api/v2/devices/\(tv.id)/commands", #"{"command": "pause"}"#, token: onlyRead).status == 403)

            // S28: stream with the device token -> connected, device.connected at the observer
            // Under load (full run, CI) the observer connected later than the device and missed
            // device.connected; so wait for its headers and give it enough run time
            // Streams live as long as the test may (suite 8 min): on GitHub runners it took 227 s; with 90 s
            // `obs` was already closed before the wait for device.disconnected (curl --max-time)
            let obs = try MediaStream(u, token: remoteToken, seconds: 480)
            #expect(await obs.waitFor { obs.connected })
            let deviceStream = try MediaStream(u, token: tvToken, seconds: 480)
            #expect(await obs.waitFor { obs.events.contains { $0.type == "device.connected" && $0.data["device_id"] as? String == tv.id } })
            #expect(try readInto(Device.self, try await H.curl(u, "/api/v2/devices/\(tv.id)")).connected)

            // S29: start and command arrive only at the device
            let q = try await json(u, "POST", "/api/v2/devices/\(tv.id)/playback", start, token: remoteToken)
            #expect(q.status == 202)
            let ack = try readInto(CommandAck.self, q)
            #expect(ack.deviceId == tv.id && ack.commandId.hasPrefix("bef-"))
            #expect(await deviceStream.waitFor { deviceStream.events.contains { $0.data["command_id"] as? String == ack.commandId } })
            let b = try #require(deviceStream.events.first { $0.data["command_id"] as? String == ack.commandId })
            let command = b.data["command"] as? [String: Any]
            #expect(b.type == "device.command" && b.id != nil && command?["command"] as? String == "start")
            #expect(command?["title_id"] as? String == title && command?["position"] as? Double == 0)   // no progress: from the beginning
            let pause = try await json(u, "POST", "/api/v2/devices/\(tv.id)/commands", #"{"command": "pause"}"#, token: remoteToken)
            #expect(pause.status == 202)
            let pq = try readInto(CommandAck.self, pause)
            #expect(await deviceStream.waitFor { deviceStream.events.contains { $0.data["command_id"] as? String == pq.commandId } })
            for wrong in [#"{"command": "doesnotexist"}"#, #"{"command": "jump"}"#, #"{"command": "volume", "value": 2}"#] {
                let a = try await json(u, "POST", "/api/v2/devices/\(tv.id)/commands", wrong, token: remoteToken)
                #expect(try a.status == 400 && (try readInto(Problem.self, a).code) == "invalid_request", "\(wrong)")
            }
            #expect(try await json(u, "POST", "/api/v2/devices/\(tv.id)/playback", #"{"title_id": "tit-999"}"#, token: remoteToken).status == 404)
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(!obs.events.contains { $0.type == "device.command" })

            // S30: state only with the device's own token, event and GET
            let state = #"{"status": "paused", "title_id": "\#(title)", "position": 12.5, "time": "2026-11-08T20:00:00Z"}"#
            #expect(try await json(u, "PUT", "/api/v2/devices/\(tv.id)/state", state, token: remoteToken).status == 403)
            #expect(try await json(u, "PUT", "/api/v2/devices/\(tv.id)/state", state, token: tvToken).status == 204)
            #expect(await obs.waitFor { obs.events.contains { $0.type == "playback.state" && $0.data["device_id"] as? String == tv.id } })
            #expect(try readInto(Device.self, try await H.curl(u, "/api/v2/devices/\(tv.id)")).state?.position == 12.5)

            // S31/S33: replay with filter; device.command only for the device
            // Previously `curl --max-time 2` and then read: under load (CI 28680, 29530) not even the headers
            // arrived within 2 s, the text was empty. Now a stream in the background, waiting for the event. The server
            // writes the replay in one block before any new event (`subscribe` under the lock), in ID
            // order; once the last expected event is there, everything before it is there too.
            let first = try #require(obs.events.first { $0.id != nil }?.id)
            let after = try MediaStream(u, token: u.token, path: "/api/v2/events?types=playback.,device.", header: ["Last-Event-ID: \(first)"], seconds: 60)
            #expect(await after.waitFor({ after.text.contains("event: playback.state") }, seconds: 30))
            let text = after.text
            #expect(text.contains("event: playback.state") && !text.contains("device.command") && !text.contains("stream.gap"))
            await after.closeHandle()
            let afterTv = try MediaStream(u, token: tvToken, path: "/api/v2/events?types=device.command", header: ["Last-Event-ID: \(first)"], seconds: 60)
            #expect(await afterTv.waitFor({ afterTv.events.filter { $0.type == "device.command" }.count >= 2 }, seconds: 30))
            #expect(afterTv.text.components(separatedBy: "event: device.command").count == 3)
            await afterTv.closeHandle()

            // stream closed -> disconnected
            await deviceStream.closeHandle()
            #expect(await obs.waitFor { obs.events.contains { $0.type == "device.disconnected" } })
            let separated = try readInto(Device.self, try await H.curl(u, "/api/v2/devices/\(tv.id)"))
            #expect(!separated.connected && separated.lastConnected != nil)

            // Unpair: another device 403, own 204, the device's stream ends, token 401 afterwards
            // CI 29622: the stream lived only 10 s and so did the wait for `connected`; under load (test 95 s)
            // the headers came late, curl had already finished. Now as with the observer: long run time, first wait
            // for the headers, then for the state. That way the end after unpairing (below) is proven by the server,
            // not by curl's run time.
            let again = try MediaStream(u, token: tvToken, seconds: 480)
            #expect(await again.waitFor({ again.connected }, seconds: 30))
            #expect(await again.waitFor({ (try? readInto(Device.self, try await H.curl(u, "/api/v2/devices/\(tv.id)")).connected) == true }, seconds: 30))
            #expect(try await H.curl(u, "/api/v2/devices/\(tv.id)", ["-X", "DELETE"] + with(remoteToken), register: false).status == 403)
            let method = try await H.curl(u, "/api/v2/devices/\(tv.id)", ["-X", "DELETE"] + with(tvToken), register: false)
            #expect(method.status == 204)
            #expect(await again.waitFor({ !again.running }, seconds: 10))   // curl would run 90 s: only the server ends it
            #expect(try await H.curl(u, "/api/v2/events", with(tvToken) + ["--max-time", "20"], register: false).status == 401)   // 401 comes immediately; 20 s only against load
            #expect(try await H.curl(u, "/api/v2/devices/\(tv.id)").status == 404)
            #expect(try await H.curl(u, "/api/v2/devices/\(remote.id)", ["-X", "DELETE"]).status == 204)   // with manage
            await obs.closeHandle()
            await again.closeHandle()
        }
    }

    /// R6 (open issue 34): last token gone -> device stays `unpaired`, DELETE removes it.
    @Test func unpairedRemainsUntilDeleted() async throws {
        try await H.withServer { u in
            let z = u.services.access
            let now = Posix.now
            let tel = try z.deviceCreate(name: "Phone", kind: "phone", platform: "ios", client: "", now: now)
            let (t1, g1, _) = try z.createAfterPairing(name: "Phone", device: tel.number, now: now)
            let (t2, _) = try z.create(name: "Phone 2", permissions: [.read], device: tel.number, now: now)
            let old = try z.deviceCreate(name: "Old", kind: "tv", platform: "tvos", client: "", now: now)
            _ = try z.create(name: "Old", permissions: [.read], device: old.number, validUntil: now - 10, now: now - 100)

            func status(_ id: String) async throws -> Device { try readInto(Device.self, try await H.curl(u, "/api/v2/devices/\(id)")) }
            let st = try await status(tel.id)
            #expect(st.status == .paired && st.controllable == true)
            // expired counts as revoked
            let sa = try await status(old.id)
            #expect(sa.status == .unpaired && sa.controllable == false)

            // one of two tokens gone: still paired; the last one (its own) gone: unpaired
            #expect(try await H.curl(u, "/api/v2/tokens/\(t2.id)", ["-X", "DELETE"]).status == 204)
            #expect(try await status(tel.id).status == .paired)
            #expect(try await H.curl(u, "/api/v2/tokens/\(t1.id)", ["-X", "DELETE"] + with(g1), register: false).status == 204)
            let e = try await status(tel.id)
            #expect(e.status == .unpaired && e.name == "Phone" && e.controllable == false)
            let list = try readInto(Listing<Device>.self, try await H.curl(u, "/api/v2/devices"))
            #expect(list.items.map(\.id) == [tel.id, old.id] && list.items.allSatisfy { $0.status == .unpaired })

            // only DELETE removes it
            #expect(try await H.curl(u, "/api/v2/devices/\(tel.id)", ["-X", "DELETE"]).status == 204)
            #expect(try await H.curl(u, "/api/v2/devices/\(tel.id)").status == 404)
            #expect(try readInto(Listing<Device>.self, try await H.curl(u, "/api/v2/devices")).items.map(\.id) == [old.id])
        }
    }

    /// `/files/{id}/offset`: audio and subtitle offset, limits, missing fields, event.
    @Test func offsetPerVariant() async throws {
        try await H.withServer { u in
            let z = u.services.access
            let tv = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: Posix.now)
            let (_, tvToken, _) = try z.createAfterPairing(name: "TV", device: tv.number, now: Posix.now)
            let title = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items[0].id
            let variants = try JSONSerialization.jsonObject(with: Data(try await H.curl(u, "/api/v2/titles/\(title)/variants").body)) as? [String: Any]
            let file = try #require(((variants?["items"] as? [[String: Any]])?.first)?["id"] as? String)
            let path = "/api/v2/files/\(file)/offset"

            // never set: 0 and 0 without changed_at
            let std = try u.services.catalog.effectiveProfile(nil).id
            #expect(try readInto(Offset.self, try await H.curl(u, path)) == Offset(fileId: file, profileId: std))
            let stream = try MediaStream(u, token: u.token, path: "/api/v2/events?types=offset.")
            #expect(await stream.waitFor { stream.text.contains(":") || !stream.running })
            let a = try await json(u, "PUT", path, #"{"audio_ms": -120, "subtitle_ms": 500}"#, token: tvToken)
            #expect(a.status == 200)
            let v = try readInto(Offset.self, a)
            #expect(v.audioMs == -120 && v.subtitleMs == 500 && v.deviceId == tv.id && v.changedAt != nil)
            // a missing field keeps its value; read back as set
            let b = try readInto(Offset.self, try await json(u, "PUT", path, #"{"subtitle_ms": 0}"#, token: u.token))
            #expect(b.audioMs == -120 && b.subtitleMs == 0 && b.deviceId == nil)
            #expect(try readInto(Offset.self, try await H.curl(u, path)) == b)
            #expect(await stream.waitFor { stream.events.filter { $0.type == "offset.changed" }.count == 2 })
            #expect(stream.events.first { $0.type == "offset.changed" }?.data["audio_ms"] as? Int == -120)
            await stream.closeHandle()
            // limits: plus/minus 5000, integers
            #expect(try await json(u, "PUT", path, #"{"audio_ms": 5000, "subtitle_ms": -5000}"#, token: tvToken).status == 200)
            let tooMuch = try await json(u, "PUT", path, #"{"audio_ms": 5001}"#, token: tvToken)
            let f = try readInto(Problem.self, tooMuch)
            #expect(tooMuch.status == 400 && f.detailCode == "field_invalid" && f.detailValues?["field"] == .text("audio_ms"))
            #expect(f.detailValues?["message_code"] == .text("range_between"))
            #expect(try await json(u, "PUT", path, #"{"subtitle_ms": 1.5}"#, token: tvToken).status == 400)
            #expect(try await json(u, "PUT", path, #"{"audio_ms": "10"}"#, token: tvToken).status == 400)
            #expect(try readInto(Offset.self, try await H.curl(u, path)).audioMs == 5000)
            // unknown variant
            #expect(try await H.curl(u, "/api/v2/files/dat-999/offset").status == 404)
            #expect(try await json(u, "PUT", "/api/v2/files/dat-999/offset", #"{"audio_ms": 1}"#, token: tvToken).status == 404)
            #expect(try await H.curl(u, path, register: false).status == 401)
        }
    }

    /// Watchlist per account: two devices, watchlisted in GET /titles, event, cleanup on removal.
    @Test func watchlistPerAccount() async throws {
        try await H.withServer { u in
            let z = u.services.access
            let tv = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: Posix.now)
            let (_, tvToken, _) = try z.createAfterPairing(name: "TV", device: tv.number, now: Posix.now)
            let phone = try z.deviceCreate(name: "Mobile", kind: "phone", platform: "ios", client: "", now: Posix.now)
            let (_, phoneToken, _) = try z.createAfterPairing(name: "Mobile", device: phone.number, now: Posix.now)
            // Lists belong to the profile: the phone uses its own, the TV the default profile
            guard case let .ok(children) = try u.services.catalog.profileCreate(ProfileCreation(name: "Kids"), now: 1) else { Issue.record("profile"); return }
            try z.profileChoose(device: phone.number, children.number)
            let std = try u.services.catalog.effectiveProfile(nil)
            let all = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items
            let title = all[0].id
            let path = "/api/v2/lists/watchlist/\(title)"
            let stream = try MediaStream(u, token: tvToken)

            #expect(try await H.curl(u, path, with(tvToken), register: false).status == 404)
            let a = try await json(u, "PUT", path, "", token: tvToken)
            #expect(a.status == 201)
            let e = try readInto(ListItem.self, a)
            #expect(e.titleId == title && e.list == "watchlist")
            let b = try await json(u, "PUT", path, "", token: tvToken)
            let b2 = try readInto(ListItem.self, b)
            #expect(b.status == 200 && b2.addedAt == e.addedAt)
            #expect(try await H.curl(u, path, with(tvToken), register: false).status == 200)
            // other profile: its own list
            let foreign = try await H.curl(u, path, with(phoneToken), register: false)
            let foreignError = try readInto(Problem.self, foreign)
            #expect(foreign.status == 404 && foreignError.detailCode == "not_on_list")
            let withTV = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles", with(tvToken), register: false)).items
            #expect(withTV.first { $0.id == title }?.watchlisted == true && withTV.filter { $0.watchlisted == true }.count == 1)
            #expect(try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles", with(phoneToken), register: false)).items.allSatisfy { $0.watchlisted == false })
            // detail view: watchlisted per profile, the ETag differs between profiles
            #expect(try readInto(Title.self, try await H.curl(u, "/api/v2/titles/\(title)", with(tvToken), register: false)).watchlisted == true)
            #expect(try readInto(Title.self, try await H.curl(u, "/api/v2/titles/\(title)", with(phoneToken), register: false)).watchlisted == false)
            let list = try readInto(Listing<ListItem>.self, try await H.curl(u, "/api/v2/lists/watchlist", with(tvToken), register: false))
            #expect(list.items.map(\.titleId) == [title] && list.items.first?.title?.watchlisted == true)
            #expect(try readInto(Listing<ListItem>.self, try await H.curl(u, "/api/v2/lists/watchlist", with(phoneToken), register: false)).items.isEmpty)
            // event with account
            #expect(await stream.waitFor { stream.events.contains { $0.type == "list.changed" && $0.data["account"] as? String == std.id && $0.data["contained"] as? Bool == true } })
            #expect(stream.events.filter { $0.type == "list.changed" }.count == 1)   // second PUT without event
            // error cases
            let unknown = try await H.curl(u, "/api/v2/lists/favorites", with(tvToken), register: false)
            let unknownError = try readInto(Problem.self, unknown)
            #expect(unknown.status == 404 && unknownError.detailCode == "list_unknown")
            #expect(try await json(u, "PUT", "/api/v2/lists/watchlist/tit-999", "", token: tvToken).status == 404)
            let (_, onlyRead) = try z.create(name: "Read", permissions: [.read], now: Posix.now)
            #expect(try await json(u, "PUT", path, "", token: onlyRead).status == 403)
            #expect(try await H.curl(u, "/api/v2/lists/watchlist", with(onlyRead), register: false).status == 200)
            // remove: 204, also twice, with event
            #expect(try await H.curl(u, path, ["-X", "DELETE"] + with(tvToken), register: false).status == 204)
            #expect(try await H.curl(u, path, ["-X", "DELETE"] + with(tvToken), register: false).status == 204)
            #expect(await stream.waitFor { stream.events.contains { $0.type == "list.changed" && $0.data["contained"] as? Bool == false } })
            await stream.closeHandle()
            // removing the device keeps the profile's list; deleting the profile clears it
            #expect(try await json(u, "PUT", "/api/v2/lists/watchlist/\(all[1].id)", "", token: phoneToken).status == 201)
            #expect(try u.services.catalog.listTitle("watchlist", account: children.id).count == 1)
            #expect(try await H.curl(u, "/api/v2/devices/\(phone.id)", ["-X", "DELETE"] + with(u.token), register: false).status == 204)
            #expect(try u.services.catalog.listTitle("watchlist", account: children.id).count == 1)
            #expect(try await H.curl(u, "/api/v2/profiles/\(children.id)", ["-X", "DELETE"] + with(u.token), register: false).status == 204)
            #expect(try u.services.catalog.listTitle("watchlist", account: children.id).isEmpty)
            // startup: profiles that do not exist are dropped
            _ = try u.services.catalog.listAdd("watchlist", account: "pro-9999", title: 1, now: 1)
            #expect(try u.services.catalog.listKeep(accounts: [std.id]) == 1)
        }
    }

    /// A device whose clock is ahead (a year, or only half a minute) must not keep the others from saving. What a device
    /// reports late with its own older time stays older.
    @Test func futureClockDoesNotBlockOthers() async throws {
        try await H.withServer { u in
            let title = try #require(try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items.first).id
            let path = "/api/v2/progress/\(title)"
            func put(_ position: Int, _ offset: Int64) async throws -> H.Response {
                try await json(u, "PUT", path, #"{"position": \#(position), "duration": 3000, "changed_at": "\#(TimeFormat.iso(Posix.now + offset))"}"#, token: u.token)
            }
            for (i, ahead) in [Int64(365 * 86400), 30].enumerated() {
                let a = try await put(100 + i, ahead)
                #expect(a.status == 200)
                #expect(try #require(TimeFormat.fromISO(readInto(PlaybackProgress.self, a).changedAt)) <= Posix.now)
                #expect(try await put(700 + i, 0).status == 200, "\(ahead) s ahead")
                #expect(try readInto(PlaybackProgress.self, try await H.curl(u, path)).position == Double(700 + i))
                // offline until now
                let late = try await put(5, -86400)
                #expect(try late.status == 409 && readInto(Problem.self, late).current?["position"]?.number == Double(700 + i))
            }
        }
    }

    /// Positions from the future that are in the database from before: whoever is watching now replaces them, a late report
    /// does not, and from then on they no longer block.
    @Test func storedFutureProgressStopsBlocking() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let titles = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items.compactMap { AccessGrant.number($0.id, prefix: "tit-") }
            let a = try #require(titles.first), b = try #require(titles.dropFirst().first)
            let profile = try k.effectiveProfile(nil).number, future = Posix.now + 365 * 86400
            for t in [a, b] { try k.db.withLock { try k.db.run("INSERT INTO progress (title, profile, position, duration, watched, changed) VALUES (\(t), \(profile), 100, 3000, 0, \(future))") } }
            func put(_ title: Int64, _ position: Int, _ offset: Int64) async throws -> H.Response {
                try await json(u, "PUT", "/api/v2/progress/tit-\(title)", #"{"position": \#(position), "duration": 3000, "changed_at": "\#(TimeFormat.iso(Posix.now + offset))"}"#, token: u.token)
            }
            func stored(_ title: Int64) throws -> (position: Double, changed: Int64) {
                try k.progressSave()
                return try k.db.withLock {
                    let s = try k.db.instruction("SELECT position, changed FROM progress WHERE title = \(title) AND profile = \(profile)")
                    #expect(try s.line())
                    return (s.decimalOrNil(0) ?? -1, s.number(1))
                }
            }
            // watching now, by a clock a few seconds behind
            #expect(try await put(a, 700, -5).status == 200)
            #expect(try stored(a).position == 700 && stored(a).changed <= Posix.now)
            #expect(try await put(a, 710, 0).status == 200)
            // reported late: the stored one stays, but its time is no longer in the future
            #expect(try await put(b, 5, -86400).status == 409)
            #expect(try stored(b).position == 100 && stored(b).changed <= Posix.now)
            #expect(try await put(b, 720, 0).status == 200)
            #expect(try stored(b).position == 720)
        }
    }

    @Test func progressAndReviewList() async throws {
        try await H.withServer { u in
            let z = u.services.access
            let tv = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: Posix.now)
            let (_, tvToken, _) = try z.createAfterPairing(name: "TV", device: tv.number, now: Posix.now)
            let all = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items
            let title = all[0].id
            let path = "/api/v2/progress/\(title)"

            #expect(try await H.curl(u, path).status == 404)
            let a = try await json(u, "PUT", path, #"{"position": 100, "duration": 1000, "changed_at": "2026-11-08T20:00:00Z"}"#, token: tvToken)
            #expect(a.status == 200)
            let f = try readInto(PlaybackProgress.self, a)
            #expect(f.position == 100 && !f.watched && f.deviceId == tv.id && f.titleId == title)
            // older: 409 with the current state
            let old = try await json(u, "PUT", path, #"{"position": 5, "changed_at": "2026-11-08T19:00:00Z"}"#, token: tvToken)
            #expect(old.status == 409)
            let fe = try readInto(Problem.self, old)
            #expect(fe.code == "progress_stale" && fe.current?["position"]?.number == 100)
            // 92 %: watched
            let g = try readInto(PlaybackProgress.self, try await json(u, "PUT", path, #"{"position": 930, "duration": 1000, "changed_at": "2026-11-08T21:00:00Z"}"#, token: u.token))
            #expect(g.watched && g.deviceId == nil)
            #expect(try await json(u, "PUT", path, #"{"position": -1, "changed_at": "2026-11-08T21:00:00Z"}"#, token: tvToken).status == 400)
            #expect(try await json(u, "PUT", "/api/v2/progress/tit-999", #"{"position": 1, "changed_at": "2026-11-08T21:00:00Z"}"#, token: tvToken).status == 404)
            let list = try readInto(Listing<PlaybackProgress>.self, try await H.curl(u, "/api/v2/progress?watched=true"))
            #expect(list.items.map(\.titleId) == [title])
            #expect(try readInto(Listing<PlaybackProgress>.self, try await H.curl(u, "/api/v2/progress?watched=false")).items.isEmpty)

            // start without position: from the saved progress
            let stream = try MediaStream(u, token: tvToken)
            #expect(await stream.waitFor { (try? readInto(Device.self, try await H.curl(u, "/api/v2/devices/\(tv.id)")).connected) == true })
            #expect(try await json(u, "POST", "/api/v2/devices/\(tv.id)/playback", #"{"title_id": "\#(title)"}"#, token: u.token).status == 202)
            #expect(await stream.waitFor { stream.events.contains { ($0.data["command"] as? [String: Any])?["position"] as? Double == 930 } })
            await stream.closeHandle()

            #expect(try await H.curl(u, path, ["-X", "DELETE"] + with(tvToken), register: false).status == 204)
            #expect(try await H.curl(u, path).status == 404)

            // review list: all titles are open (file name only), pages without duplicates
            let p = try readInto(ReviewList.self, try await H.curl(u, "/api/v2/review"))
            #expect(p.total == all.count && p.items.allSatisfy { $0.title.status == .open && !$0.reason.isEmpty })
            #expect(p.perStatus?.open == all.count && p.perStatus?.suggestion == 0)
            var ids: [String] = [], after: String?
            repeat {
                let s = try readInto(ReviewList.self, try await H.curl(u, "/api/v2/review?limit=1" + (after.map { "&after=\($0)" } ?? "")))
                ids += s.items.map(\.title.id)
                after = s.next
            } while after != nil
            #expect(ids == p.items.map(\.title.id))
            #expect(try readInto(ReviewList.self, try await H.curl(u, "/api/v2/review?status=suggestion")).items.isEmpty)
            #expect(try await H.curl(u, "/api/v2/review?status=confirmed").status == 400)
            // addendum d: only specific titles
            let two = Array(p.items.prefix(2).map(\.title.id))
            let only = try readInto(ReviewList.self, try await H.curl(u, "/api/v2/review?" + two.map { "title=\($0)" }.joined(separator: "&")))
            #expect(only.items.map(\.title.id) == two && only.total == two.count)
            #expect(try readInto(ReviewList.self, try await H.curl(u, "/api/v2/review?title=tit-999")).items.isEmpty)
            // addendum c: GET /me
            let me = try readInto(Me.self, try await H.curl(u, "/api/v2/me", with(tvToken), register: false))
            #expect(me.deviceId == tv.id && me.permissions.contains(.play) && !me.permissions.contains(.manage) && me.tokenId.hasPrefix("tok-"))
            #expect(try await H.curl(u, "/api/v2/me", register: false).status == 401)

            // negotiate (P1): container mkv is enough for the test files without a readable header
            let fk = #"{"container": ["mkv", "m2ts"], "video": ["hevc"], "audio": ["eac3"]}"#
            let on = try await json(u, "POST", "/api/v2/playback/negotiate", #"{"title_id": "\#(title)", "capabilities": \#(fk)}"#, token: tvToken)
            #expect(on.status == 200)
            let response = try readInto(NegotiateResponse.self, on)
            #expect(response.titleId == title && response.offers.count + response.rejected.count >= 1)
            // short-lived access in the URL: playable without a header, only for this file
            let o = try #require(response.offers.first)
            #expect(o.url.hasPrefix("/api/v2/files/\(o.fileId)/stream?access=z1_"))
            #expect(try await H.curl(u, o.url, ["-r", "0-9"], register: false).status == 206)
            let mz = String(o.url.split(separator: "=").last!)
            #expect(try await H.curl(u, "/api/v2/files/dat-99999/stream?access=\(mz)", register: false).status == 401)
            #expect(try await H.curl(u, "/api/v2/files/\(o.fileId)/stream?access=\(mz.dropLast())x", register: false).status == 401)
            #expect(try await H.curl(u, "/api/v2/titles?access=\(mz)", register: false).status == 401)
            // rules from protocol 3: unreadable means 400
            #expect(try await json(u, "POST", "/api/v2/playback/negotiate",
                             #"{"title_id": "\#(title)", "capabilities": {"container": ["mkv"], "video": [], "audio": [], "rules": [{"only": {}}]}}"#,
                             token: tvToken).status == 400)
            #expect(try await json(u, "POST", "/api/v2/playback/negotiate", #"{"title_id": "tit-999", "capabilities": \#(fk)}"#, token: tvToken).status == 404)
            #expect(try await json(u, "POST", "/api/v2/playback/negotiate", #"{"title_id": "\#(title)"}"#, token: tvToken).status == 400)
        }
    }
}

/// `profile.changed` (here because of the event stream).
@Suite("Profiles: event") struct ProfileEventTests {
    @Test func eventOnCreate() async throws {
        try await H.withServer { u in
            // Under load (full run, 86 s), 15 s for curl and 10 s of waiting were not enough
            let stream = try MediaStream(u, token: u.token, path: "/api/v2/events?types=profile.", seconds: 90)
            #expect(await stream.waitFor({ (stream.connected && stream.text.contains(":")) || !stream.running }, seconds: 40))
            let p = try readInto(Profile.self, try await json(u, "POST", "/api/v2/profiles", #"{"name": "Grandma"}"#, token: u.token))
            #expect(await stream.waitFor({ stream.events.contains { $0.type == "profile.changed" && $0.data["profile_id"] as? String == p.id && $0.data["kind"] as? String == "created" } }, seconds: 40))
            await stream.closeHandle()
        }
    }
}
