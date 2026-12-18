import CineviaProtocol
import Foundation

/// Level B (controllable) and C (maintenance), protocol/conformance.md 3.4.
///
/// The device is the one from this check's pairing (S11); it holds its stream with the
/// device token. Controlling, observing and maintaining use `--token`; without `--token` the
/// device token is also the control token, and then "only to the target device" cannot be checked.
extension Check {
    /// Time to wait for an event the server should send immediately.
    static let delivery = 3.0

    func devicesToken() throws -> PairingResult {
        guard let e = k.pairingResult else {
            throw Skip(reason: "no device token (pairing in S11; --pairing-log or --pairing-code)")
        }
        return e
    }

    /// The control token differs from the device's token.
    var observerDisconnected: Bool { k.token != nil && k.token != k.pairingResult?.token }

    func readDevice(_ id: String, _ t: String) async throws -> Device? {
        let a = try await client.request("GET", "/devices/\(id)", token: t)
        guard a.status == 200 else { return nil }
        return try? WireProtocol.decoder.decode(Device.self, from: a.data)
    }

    /// Repeat `GET /devices/{id}` until `connected == expected`.
    func waitConnected(_ id: String, _ expected: Bool, _ t: String, seconds: Double) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            let a = try await client.request("GET", "/devices/\(id)", token: t)
            if a.status == 404 { throw Cancel(reason: "GET /devices/\(id) returns 404; cannot read whether the device is connected") }
            if a.status == 200, (try? WireProtocol.decoder.decode(Device.self, from: a.data))?.connected == expected { return true }
            try? await Task.sleep(for: .milliseconds(250))
        } while Date() < end
        return false
    }

    func firstTitle() async throws -> String {
        guard let t = try await allTitle().first?.id else { throw Skip(reason: "catalog empty") }
        return t
    }

    static func command(_ e: SSEEvent, _ commandId: String) -> Bool {
        e.event.map { $0.type == .deviceCommand && $0.data["command_id"]?.text == commandId } ?? false
    }

    // MARK: Level B

    func s25() async throws {
        let t = try token()
        let a = try await client.request("GET", "/devices", token: t)
        if a.status == 404 { throw Cancel(reason: "GET /devices missing (404)") }
        guard check(a.status == 200, "GET /devices: status \(a.status) instead of 200") else { return }
        json(a, "GET /devices")
        let l = try decode(Listing<Device>.self, a, "GET /devices")
        if let e = k.pairingResult {
            check(l.items.contains { $0.id == e.deviceId }, "paired device \(e.deviceId) missing from GET /devices")
        }
        if let g = l.items.first {
            let b = try await client.request("GET", "/devices/\(g.id)", token: t)
            if check(b.status == 200, "GET /devices/\(g.id): status \(b.status) instead of 200") {
                let x = try decode(Device.self, b, "GET /devices/{id}")
                check(x.id == g.id, "GET /devices/\(g.id) returns \(x.id)")
            }
        }
        let c = try await client.request("GET", "/devices/ger-nonexistent", token: t)
        problem(c, 404, "not_found", "unknown device")
    }

    func s26() async throws {
        let e = try devicesToken()
        let body = Data("{\"capabilities\": \(Self.profile)}".utf8)
        let a = try await client.request("PATCH", "/devices/\(e.deviceId)", json: body, token: e.token)
        guard check(a.status == 200, "PATCH /devices/\(e.deviceId) with its own token: status \(a.status) instead of 200") else { return }
        let g = try decode(Device.self, a, "PATCH /devices/{id}")
        check(g.capabilities?.video.contains(.hevc) == true, "capabilities not applied after PATCH")
        let empty = try await client.request("PATCH", "/devices/\(e.deviceId)", json: Data("{}".utf8), token: e.token)
        problem(empty, 400, "invalid_request", "PATCH with empty object (minProperties 1)")
    }

    func s27() async throws {
        let t = try token(), e = try devicesToken(), title = try await firstTitle()
        // The device from the pairing has no stream open yet.
        if try await readDevice(e.deviceId, t)?.connected == true { throw Skip(reason: "\(e.deviceId) already counts as connected") }
        let a = try await client.request("POST", "/devices/\(e.deviceId)/playback", json: Data("{\"title_id\": \"\(title)\"}".utf8), token: t)
        if a.status == 403 { throw Skip(reason: "token without control permission") }
        problem(a, 409, "device_unreachable", "start on a device that is not connected")
        if let ms = client.recorded.last?.ms { check(ms < 2000, "409 only after \(ms) ms (report immediately, do not buffer)") }
    }

    func s28() async throws {
        let t = try token(), e = try devicesToken()
        let obs = observerDisconnected ? try await client.openFile("/events", token: t) : nil
        defer { obs?.closeHandle() }
        let s = try await client.openFile("/events", token: e.token)
        defer { s.closeHandle() }
        guard check(s.status == 200, "GET /events with device token: status \(s.status)") else { return }
        check(try await waitConnected(e.deviceId, true, t, seconds: 5),
               "\(e.deviceId) not connected after 5 s although its stream is open")
        if let obs, !(await obs.waitFor(Self.delivery) { $0.contains { $0.event?.type == .deviceConnected } }) {
            k.hints.append("S28: no device.connected event at the observer.")
        }
        s.closeHandle()
        check(try await waitConnected(e.deviceId, false, t, seconds: settings.sseSeconds),
               "\(e.deviceId) still connected \(Int(settings.sseSeconds)) s after its stream was closed")
        if let obs { k.observed += obs.events }
    }

    func s29() async throws {
        let t = try token(), e = try devicesToken(), title = try await firstTitle()
        let obs = observerDisconnected ? try await client.openFile("/events", token: t) : nil
        let s = try await client.openFile("/events", token: e.token)
        defer { s.closeHandle(); obs?.closeHandle() }
        guard check(s.status == 200, "GET /events with device token: status \(s.status)") else { return }
        guard try await waitConnected(e.deviceId, true, t, seconds: 5) else { throw Cancel(reason: "\(e.deviceId) does not get connected (S28)") }

        let a = try await client.request("POST", "/devices/\(e.deviceId)/playback",
                                         json: Data("{\"title_id\": \"\(title)\", \"position\": 0}".utf8), token: t)
        if a.status == 403 { throw Skip(reason: "token without control permission") }
        guard check(a.status == 202, "POST /devices/{id}/playback: status \(a.status) instead of 202") else { return }
        let q = try decode(CommandAck.self, a, "playback")
        check(q.deviceId == e.deviceId, "acknowledgment for \(q.deviceId) instead of \(e.deviceId)")
        if await s.waitFor(Self.delivery, to: { $0.contains { Self.command($0, q.commandId) } }),
           let b = s.events.first(where: { Self.command($0, q.commandId) }) {
            let x = b.event?.data["command"]
            check(x?["command"]?.text == "start", "device.command: command \(x?["command"]?.text ?? "-") instead of start")
            check(x?["title_id"]?.text == title, "device.command: title_id \(x?["title_id"]?.text ?? "-") instead of \(title)")
            check(b.id != nil, "device.command without id (needed for Last-Event-ID)")
            check(b.type == "device.command", "SSE field event \(b.type ?? "-") instead of device.command")
        } else {
            messages.append("device.command \(q.commandId) did not reach the device within \(Int(Self.delivery)) s")
        }

        let p = try await client.request("POST", "/devices/\(e.deviceId)/commands", json: Data(#"{"command": "pause"}"#.utf8), token: t)
        var ids = [q.commandId]
        if check(p.status == 202, "POST /commands pause: status \(p.status) instead of 202"), let qp = try? WireProtocol.decoder.decode(CommandAck.self, from: p.data) {
            ids.append(qp.commandId)
            check(await s.waitFor(Self.delivery) { $0.contains { Self.command($0, qp.commandId) } }, "pause did not reach the device")
        }
        let wrong = try await client.request("POST", "/devices/\(e.deviceId)/commands", json: Data(#"{"command": "doesnotexist"}"#.utf8), token: t)
        problem(wrong, 400, "invalid_request", "unknown command")

        if let obs {
            try? await Task.sleep(for: .milliseconds(500))
            let foreign = obs.events.filter { x in ids.contains { Self.command(x, $0) } }
            check(foreign.isEmpty, "device.command also went to another stream (\(foreign.count)x), only to the target device")
            k.observed += obs.events
        } else {
            k.hints.append("S29: without --token the device token is also the control token; \"only to the target device\" not checked.")
        }
    }

    func s30() async throws {
        let t = try token(), e = try devicesToken(), title = try await firstTitle()
        let obs = try await client.openFile("/events", token: t)
        defer { obs.closeHandle() }
        let state = Data(#"{"status": "paused", "title_id": "\#(title)", "position": 12.5, "time": "\#(Date().formatted(.iso8601))"}"#.utf8)
        let a = try await client.request("PUT", "/devices/\(e.deviceId)/state", json: state, token: e.token)
        guard check(a.status == 204, "PUT /devices/{id}/state with its own token: status \(a.status) instead of 204") else { return }
        let watched = await obs.waitFor(Self.delivery) {
            $0.contains { $0.event?.type == .playbackState && $0.event?.data["device_id"]?.text == e.deviceId }
        }
        check(watched, "no playback.state for \(e.deviceId) within \(Int(Self.delivery)) s")
        let g = try await readDevice(e.deviceId, t)
        check(g?.state?.status == .paused, "GET /devices/{id}: state \(g?.state?.status.rawValue ?? "-") instead of paused")
        if observerDisconnected {
            let foreign = try await client.request("PUT", "/devices/\(e.deviceId)/state", json: state, token: t)
            problem(foreign, 403, "permission_missing", "state with another token")
        }
        k.observed += obs.events
    }

    func s31() async throws {
        let t = try token()
        let withId = k.observed.filter { $0.id != nil }
        guard withId.count >= 2, let first = withId.first?.id else {
            throw Skip(reason: "fewer than two events with id observed (S28 to S30)")
        }
        let expected = withId.dropFirst().compactMap(\.id)
        let s = try await client.openFile("/events", token: t, header: ["Last-Event-ID": first])
        defer { s.closeHandle() }
        guard check(s.status == 200, "GET /events with Last-Event-ID: status \(s.status)") else { return }
        await s.waitFor(Self.delivery) { x in expected.allSatisfy { id in x.contains { $0.id == id } } }
        let ids = s.events.compactMap(\.id)
        check(!s.events.contains { $0.type == "stream.gap" }, "stream.gap although \(first) is only seconds old")
        let missing = expected.filter { !ids.contains($0) }
        check(missing.isEmpty, "after Last-Event-ID \(first) missing: \(missing.joined(separator: ", "))")
        check(!ids.contains(first), "event \(first) came again")
        let positions = expected.compactMap { ids.firstIndex(of: $0) }
        check(positions == positions.sorted(), "replayed events not in stream order")
        let numbers = ids.compactMap { Int($0) }
        if numbers.count == ids.count { check(numbers == numbers.sorted() && Set(numbers).count == numbers.count, "id not strictly increasing: \(ids)") }
    }

    func s32() async throws {
        let t = try token()
        let s = try await client.openFile("/events", token: t, header: ["Last-Event-ID": "check-unknown-\(Int.random(in: 1000...9999))"])
        defer { s.closeHandle() }
        guard check(s.status == 200, "GET /events with unknown Last-Event-ID: status \(s.status)") else { return }
        await s.waitFor(Self.delivery) { !$0.isEmpty }
        let first = s.events.first
        check(first?.type == "stream.gap", "first event \(first?.type ?? "none in \(Int(Self.delivery)) s") instead of stream.gap")
        if let e = first, e.type == "stream.gap" {
            check(e.event?.type == .streamGap, "stream.gap: data is not an event with type stream.gap")
        }
    }

    func s33() async throws {
        let t = try token()
        guard let first = k.observed.first(where: { $0.id != nil })?.id,
              k.observed.contains(where: { $0.type == "playback.state" }) else {
            throw Skip(reason: "no playback.state observed (S30)")
        }
        let s = try await client.openFile("/events?types=playback.", token: t, header: ["Last-Event-ID": first])
        defer { s.closeHandle() }
        guard check(s.status == 200, "GET /events?types=playback.: status \(s.status)") else { return }
        await s.waitFor(Self.delivery) { $0.contains { $0.type == "playback.state" } }
        let types = s.events.compactMap(\.type)
        check(types.contains("playback.state"), "playback.state missing despite types=playback.")
        let foreign = Set(types.filter { !$0.hasPrefix("playback.") && $0 != "stream.gap" })
        check(foreign.isEmpty, "despite types=playback. also \(foreign.sorted().joined(separator: ", "))")
    }

    // MARK: Level C

    func s34() async throws {
        let t = try token()
        let a = try await client.request("GET", "/review", token: t)
        if a.status == 404 { throw Cancel(reason: "GET /review missing (404)") }
        guard check(a.status == 200, "GET /review: status \(a.status) instead of 200") else { return }
        json(a, "GET /review")
        let l = try decode(ReviewList.self, a, "GET /review")
        k.reviewList = l
        let status = l.items.map(\.title.status)
        check(status.allSatisfy { $0 == .open || $0 == .suggestion }, "review list contains \(Set(status.map(\.rawValue)).sorted())")
        if let v = status.firstIndex(of: .suggestion) { check(!status[v...].contains(.open), "open sorted after suggestion") }
        check(l.items.allSatisfy { !$0.reason.isEmpty }, "entry without reason")
        if let j = l.perStatus { check(l.total == (j.open ?? 0) + (j.suggestion ?? 0), "total \(l.total), per_status \(j.open ?? 0) + \(j.suggestion ?? 0)") }

        let v = try await client.request("GET", "/review?status=suggestion", token: t)
        if check(v.status == 200, "GET /review?status=suggestion: status \(v.status)") {
            let lv = try decode(ReviewList.self, v, "GET /review?status=suggestion")
            check(lv.items.allSatisfy { $0.title.status == .suggestion }, "status=suggestion also returns other statuses")
        }
        var ids: [String] = [], after: String?, limit = 1
        for page in 0..<Self.maxPages {
            let path = "/review?limit=\(limit)" + (after.map { "&after=\($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0)" } ?? "")
            let s = try await client.request("GET", path, token: t)
            guard check(s.status == 200, "\(path): status \(s.status)") else { return }
            let x = try decode(ReviewList.self, s, "GET /review?limit=\(limit)")
            check(x.items.count <= limit, "\(path): \(x.items.count) entries")
            ids += x.items.map(\.title.id)
            guard let w = x.next else { break }
            if page == Self.maxPages - 1 { messages.append("still more after \(Self.maxPages) pages") }
            after = w
            limit = Self.pageSize(l.total)
        }
        check(Set(ids).count == ids.count, "entries duplicated across pages")
        check(ids.count == l.total, "\(ids.count) entries across all pages, total says \(l.total)")
    }

    func identity(_ id: String, _ t: String) async throws -> (Identity, String?) {
        let a = try await client.request("GET", "/titles/\(id)/identity", token: t)
        guard a.status == 200 else { throw Cancel(reason: "GET /titles/\(id)/identity: status \(a.status)") }
        return (try decode(Identity.self, a, "GET /titles/{id}/identity"), a.headerLine("etag"))
    }

    func s35() async throws {
        let t = try token(), title = try await firstTitle()
        let a = try await client.request("GET", "/titles/\(title)/identity", token: t)
        if a.status == 404, Self.pathMissing(a) { throw Cancel(reason: "GET /titles/{id}/identity missing (404)") }
        guard check(a.status == 200, "GET /titles/\(title)/identity: status \(a.status) instead of 200") else { return }
        json(a, "GET /titles/{id}/identity")
        _ = try decode(Identity.self, a, "GET /titles/{id}/identity")
        let etag = a.headerLine("etag")
        check(etag != nil, "ETag missing (needed for If-Match)")
        if let etag { check(!etag.hasPrefix("W/"), "ETag \(etag) is weak; If-Match needs a strong one") }
        let b = try await client.request("GET", "/titles/tit-nonexistent/identity", token: t)
        problem(b, 404, "not_found", "unknown title")
    }

    static func pathMissing(_ a: Response) -> Bool {
        (try? WireProtocol.decoder.decode(Problem.self, from: a.data))?.detail?.lowercased().contains("path") ?? true
    }

    static func year(_ j: Int?) -> String { j.map(String.init) ?? "null" }

    func s36() async throws {
        let t = try token()
        // an unlocked title, preferably from the review list
        let candidates = (k.reviewList?.items.map(\.title.id) ?? []) + (try await allTitle()).filter { $0.status != .confirmed }.map(\.id)
        var found: (String, Identity, String)?
        for id in candidates.prefix(10) {
            let (i, e) = try await identity(id, t)
            if !i.locked, let e { found = (id, i, e); break }
        }
        guard let (id, i0, etag0) = found else { throw Skip(reason: "no unlocked title with ETag") }
        let new = (i0.year ?? 1999) + 1
        let path = "/titles/\(id)/identity"
        let a = try await client.request("PUT", path, header: ["If-Match": etag0], json: Data("{\"year\": \(new)}".utf8), token: t)
        if a.status == 403 { throw Skip(reason: "token without maintain permission (level C needs --token with maintain)") }
        guard check(a.status == 200, "PUT \(path) with matching If-Match: status \(a.status) instead of 200") else { return }
        let i1 = try decode(Identity.self, a, "PUT identity")
        check(i1.year == new, "year after PUT \(Self.year(i1.year)) instead of \(new)")
        let etag1 = a.headerLine("etag")
        check(etag1 != nil && etag1 != etag0, "ETag after the change \(etag1 ?? "missing") (before \(etag0))")
        let (_, read) = try await identity(id, t)
        if let etag1 { check(read == etag1, "GET afterwards returns ETag \(read ?? "-") instead of \(etag1)") }

        let old = try await client.request("PUT", path, header: ["If-Match": etag0], json: Data("{\"year\": \(new + 1)}".utf8), token: t)
        problem(old, 412, "etag_stale", "PUT with stale ETag")
        if old.status == 412, (try? WireProtocol.decoder.decode(Problem.self, from: old.data))?.current == nil {
            k.hints.append("S36: 412 without current (client must reload instead of showing the change).")
        }

        // restore
        let back = Data("{\"year\": \(Self.year(i0.year)), \"status\": \"\(i0.status.rawValue)\"}".utf8)
        let w = try await client.request("PUT", path, header: etag1.map { ["If-Match": $0] } ?? [:], json: back, token: t)
        let (i2, _) = try await identity(id, t)
        if w.status == 200, i2.year == i0.year, i2.status == i0.status {
            k.hints.append("S36 changed \(id) (year \(Self.year(i0.year)) -> \(new)) and restored it.")
        } else {
            messages.append("restoring \(id) failed (status \(w.status), year \(Self.year(i2.year)), status \(i2.status.rawValue)); please check on the server")
        }
    }

    func s37() async throws {
        let t = try token()
        var found: (String, Identity, String?)?
        // Confirmed titles via the list filter: the first page alone is not enough when the locked title is further
        // back (on the Pi after 12 new episodes, run 63). Without a filter on the server, the first page remains.
        var confirmed = try await allTitle().filter { $0.status == .confirmed }
        let f = try await client.request("GET", "/titles?status=confirmed&limit=100", token: t)
        if f.status == 200, let s = try? WireProtocol.decoder.decode(SearchResult.self, from: f.data) {
            confirmed += s.items.filter { x in x.status == .confirmed && !confirmed.contains { $0.id == x.id } }
        }
        for x in confirmed {
            let (i, e) = try await identity(x.id, t)
            if i.locked { found = (x.id, i, e); break }
        }
        guard let (id, i0, etag0) = found else { throw Skip(reason: "no locked title in the catalog") }
        let a = try await client.request("PUT", "/titles/\(id)/identity", header: etag0.map { ["If-Match": $0] } ?? [:],
                                         json: Data("{\"year\": \((i0.year ?? 2000) + 1)}".utf8), token: t)
        if a.status == 403 { throw Skip(reason: "token without maintain permission (level C needs --token with maintain)") }
        problem(a, 409, "title_locked", "change to locked title \(id) without locked false")
        let (i1, etag1) = try await identity(id, t)
        check(i1.year == i0.year && i1.locked, "locked title \(id) changed anyway")
        check(etag1 == etag0, "ETag of \(id) changed despite 409")
    }
}

extension Check {
    public static func parseForTest(_ lines: [String]) -> [SSEEvent] { EventStream.parse(lines) }
}
