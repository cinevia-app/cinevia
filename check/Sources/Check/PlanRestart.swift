import CineviaProtocol
import Foundation

extension Check {
    /// S74 (server session 42, job 36 item 2): update and restart with consideration for viewers
    /// (extension `restart_announcement`).
    ///
    /// Always, read-only (also on the Pi): `despite_stream` with the wrong type gives `400`, with a version that is
    /// not offered `409 no_update` without a run; `GET /update` is self-consistent (`wait` only with
    /// `waiting_until` at most ten minutes ahead, `stream_running` only as the reason of a failed run with the
    /// version still offered); the event stream with `types=server.` opens and delivers only `server.*`.
    ///
    /// With `--restart-probe` (only against a throwaway server with an offered version, `scripts/approval-probe.sh`;
    /// really installs): while a stream is running `202` and `step: wait` with `waiting_until`, a second
    /// attempt `409 update_running`; after the deadline `failed` with `reason: stream_running`, the version
    /// stays offered; another attempt `409 stream_running`; with `despite_stream`, `server.restart_announced`
    /// (`seconds`, `scheduled_at`, `reason`, `version`) arrives on a stream with `types=server.`, `restart_at` in the
    /// state names the same time, the server stays reachable until then and afterwards reports the new version as `done`.
    func s74() async throws {
        let info = try decode(ServerDetails.self, try await client.request("GET", "/server"), "GET /server")
        guard info.extensions.contains(.restartAnnouncement) else {
            throw Skip(reason: "extensions does not name restart_announcement (server older than server session 42)")
        }
        let t = try token()
        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        let install = "/update/install"
        func snapshot() async throws -> Update {
            try decode(Update.self, try await client.request("GET", "/update", token: t), "GET /update")
        }
        func post(_ json: String) async throws -> Response { try await client.request("POST", install, json: Data(json.utf8), token: t) }

        // 1. Event stream with the filter server.: opens, delivers only server.*
        let stream = try await client.openFile("/events?types=server.", token: t)
        defer { stream.closeHandle() }
        guard check(stream.status == 200, "GET /events?types=server.: status \(stream.status) instead of 200") else { return }
        check(stream.contentType == "text/event-stream", "GET /events?types=server.: Content-Type \(stream.contentType)")
        func checkStream() {
            for e in stream.events {
                guard let type = e.type else { continue }
                check(type.hasPrefix("server.") || type == "stream.gap", "event stream types=server.: delivers \(type)")
                guard type == EventType.serverRestartAnnounced.rawValue else { continue }
                if let d = e.event?.data, let a = try? WireProtocol.decoder.decode(RestartAnnouncement.self, from: Self.encode(JSONValue.object(d))) {
                    check(a.seconds >= 0 && !a.reason.isEmpty && Self.time(a.scheduled_at) != nil, "server.restart_announced: seconds \(a.seconds), scheduled_at \(a.scheduled_at), reason \(a.reason)")
                } else {
                    check(false, "server.restart_announced: data does not match the schema RestartAnnouncement (\(e.data.prefix(160)))")
                }
            }
        }

        guard me.permissions.contains(.manage) else {
            problem(try await post(#"{"version":"0.0.0-check","despite_stream":true}"#), 403, "permission_missing", "POST \(install) without manage")
            await stream.waitFor(1) { _ in false }
            checkStream()
            k.hints.append("S74: token without manage, only event stream and 403 checked")
            return
        }

        // 2. despite_stream: wrong type 400; version not offered 409, without starting a run
        let before = try await snapshot()
        problem(try await post(#"{"version":"0.0.0-check","despite_stream":"yes"}"#), 400, "invalid_request", "POST \(install) with despite_stream as text")
        let foreign = try await post(#"{"version":"0.0.0-check","despite_stream":true}"#)
        problem(foreign, 409, before.state == .running ? "update_running" : "no_update", "POST \(install) with despite_stream and a version that is not offered")
        check(foreign.status != 202, "POST \(install) with 0.0.0-check and despite_stream started a run")

        // 3. State self-consistent
        let a = try await snapshot()
        checkStatus(a, "GET /update")
        await stream.waitFor(1) { _ in false }
        checkStream()

        guard settings.restartProbe else {
            k.hints.append("S74: read-only (without --restart-probe): despite_stream 400/409 without a run, stream types=server. open"
                              + ", state \(a.state.rawValue)\(a.step.map { "/" + $0 } ?? "")\(a.reason.map { ", reason " + $0.rawValue } ?? ""), method \(a.method.rawValue)")
            return
        }

        // ---- from here on it really installs (throwaway server only) ----
        guard let target = a.available?.version, a.state == .available || a.state == .failed else {
            throw Cancel(reason: "--restart-probe needs an offered version (state \(a.state.rawValue), available \(a.available?.version ?? "-"))")
        }
        guard a.method == .automatic || a.method == .itself else { throw Cancel(reason: "--restart-probe: method \(a.method.rawValue) does not lead to a restart") }
        let old = a.version
        // File for the viewer: --file, otherwise the first variant of the first title (S74 usually runs alone here)
        var found = settings.file ?? k.fileId
        if found == nil {
            let list = try decode(Listing<TitleSummary>.self, try await client.request("GET", "/titles?limit=1", token: t), "GET /titles")
            if let earliest = list.items.first {
                found = try decode(Title.self, try await client.request("GET", "/titles/\(earliest.id)", token: t), "GET /titles/{id}").variants.first?.id
            }
        }
        guard let file = found else { throw Cancel(reason: "--restart-probe needs a file to play (no title in the catalog, --file missing)") }

        // A viewer: a piece of the stream every two seconds, until the end of the point
        let viewerClient = self.client
        let viewer = Task {
            while !Task.isCancelled {
                _ = try? await viewerClient.request("GET", "/files/\(file)/stream", header: ["Range": "bytes=0-1"], token: t)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        defer { viewer.cancel() }
        try await Task.sleep(for: .milliseconds(500))
        let last = try decode(ServerDetails.self, try await client.request("GET", "/server"), "GET /server").last
        check(last?.streamRunning == true, "GET /server: last.stream_running \(last?.streamRunning.map(String.init) ?? "missing") while a stream is running")

        // 4. without despite_stream: accepted, waits
        let first = try await post(#"{"version":"\#(target)"}"#)
        guard check(first.status == 202, "POST \(install) while a stream is running: status \(first.status) instead of 202") else { return }
        func waitFor(_ seconds: Double, _ to: (Update) -> Bool) async throws -> Update {
            let until = Date().addingTimeInterval(seconds)
            var s = try await snapshot()
            while !to(s), Date() < until { try await Task.sleep(for: .milliseconds(250)); s = try await snapshot() }
            return s
        }
        let waiting = try await waitFor(60) { $0.step == "wait" || $0.state != .running }
        guard check(waiting.state == .running && waiting.step == "wait", "while a stream is running: state \(waiting.state.rawValue), step \(waiting.step ?? "-") instead of running/wait") else { return }
        checkStatus(waiting, "GET /update while waiting")
        problem(try await post(#"{"version":"\#(target)"}"#), 409, "update_running", "POST \(install) while waiting")
        let deadline = max(5, (waiting.waitingUntil.flatMap(Self.time)?.timeIntervalSinceNow ?? 600) + 30)
        guard deadline <= 180 else {
            throw Cancel(reason: "waiting_until is \(Int(deadline - 30)) s ahead: --restart-probe only against a probe build with a short deadline (CINEVIA_PROBE_WAIT)")
        }

        // 5. after the deadline: not installed, the version stays offered; another attempt does not wait again
        let off = try await waitFor(deadline) { $0.state != .running }
        guard check(off.state == .failed && off.reason == .streamRunning, "after the wait: state \(off.state.rawValue), reason \(off.reason?.rawValue ?? "-") instead of failed/stream_running") else { return }
        check(off.available?.version == target && off.waitingUntil == nil && off.version == old, "after the wait: available \(off.available?.version ?? "-"), waiting_until \(off.waitingUntil ?? "-"), version \(off.version)")
        let rejected = try await post(#"{"version":"\#(target)"}"#)
        problem(rejected, 409, "stream_running", "POST \(install) after waiting in vain, stream still running")
        if let f = try? WireProtocol.decoder.decode(Problem.self, from: rejected.data) {
            check(f.detailCode == "stream_running", "409 stream_running: detail_code \(f.detailCode ?? "missing")")
        }
        check(!stream.events.contains { $0.type == EventType.serverRestartAnnounced.rawValue }, "restart announced although nothing was installed")

        // 6. despite_stream: announcement on the stream, restart not before the stated time, then the new version
        let despite = try await post(#"{"version":"\#(target)","despite_stream":true}"#)
        guard check(despite.status == 202, "POST \(install) with despite_stream: status \(despite.status) instead of 202") else { return }
        let arrived = await stream.waitFor(90) { $0.contains { $0.type == EventType.serverRestartAnnounced.rawValue } }
        guard check(arrived, "no server.restart_announced on the stream types=server. within 90 s after despite_stream") else { return }
        let receive = Date()
        checkStream()
        guard let e = stream.events.first(where: { $0.type == EventType.serverRestartAnnounced.rawValue }), let d = e.event?.data,
              let on = try? WireProtocol.decoder.decode(RestartAnnouncement.self, from: Self.encode(JSONValue.object(d))), let scheduled_at = Self.time(on.scheduled_at) else { return }
        check(on.seconds >= 1 && on.reason == "update" && on.version == target, "announcement: seconds \(on.seconds), reason \(on.reason), version \(on.version ?? "-") (expected \(target))")
        check(abs(scheduled_at.timeIntervalSince(receive) - Double(on.seconds)) <= 5, "announcement: scheduled_at \(on.scheduled_at) does not match seconds \(on.seconds) from now")
        if let s = try? await snapshot(), s.state == .running {
            check(s.restartAt == on.scheduled_at, "GET /update after the announcement: restart_at \(s.restartAt ?? "missing"), the event names \(on.scheduled_at)")
            check(s.version == old, "before the restart \(s.version) is already running")
        }
        // until shortly before `scheduled_at` the old version still answers
        var early: String?
        while Date() < scheduled_at.addingTimeInterval(-1.5) {
            if let r = try? await client.request("GET", "/server"), r.status == 200, let x = try? WireProtocol.decoder.decode(ServerDetails.self, from: r.data) {
                if x.software?.version != old { early = "reports \(x.software?.version ?? "-")"; break }
            } else { early = "does not answer"; break }
            try await Task.sleep(for: .milliseconds(300))
        }
        check(early == nil, "before the announced time (\(on.scheduled_at)): server \(early ?? "")")
        // afterwards: new version, done
        let end = scheduled_at.addingTimeInterval(120)
        var new: String?
        while Date() < end {
            if let r = try? await client.request("GET", "/server"), r.status == 200,
               let v = (try? WireProtocol.decoder.decode(ServerDetails.self, from: r.data))?.software?.version, v != old { new = v; break }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard check(new == target, "after the restart: server reports \(new ?? "nothing new (within 120 s)") instead of \(target)") else { return }
        let final = try await waitFor(30) { $0.state == .done }
        check(final.state == .done && final.version == target && final.restartAt == nil && final.waitingUntil == nil,
               "after the restart: state \(final.state.rawValue), version \(final.version), restart_at \(final.restartAt ?? "-")")
        k.hints.append("S74: \(old) -> \(target) (\(a.method.rawValue)); waited until \(waiting.waitingUntil ?? "-"), then stream_running and 409; despite_stream: announcement \(on.seconds) s, restart not before \(on.scheduled_at), then \(target) done")
    }

    /// `wait` only with `waiting_until` at most ten minutes ahead; `stream_running` only after a failed run.
    func checkStatus(_ a: Update, _ was: String) {
        if a.step == "wait" {
            check(a.state == .running, "\(was): step wait with state \(a.state.rawValue)")
            if let to = a.waitingUntil.flatMap(Self.time) {
                check(to.timeIntervalSinceNow <= 605, "\(was): waiting_until \(a.waitingUntil ?? "") is more than ten minutes ahead")
            } else {
                check(false, "\(was): step wait without a readable waiting_until (\(a.waitingUntil ?? "missing"))")
            }
        } else {
            check(a.waitingUntil == nil, "\(was): waiting_until \(a.waitingUntil ?? "") without step wait (step \(a.step ?? "-"))")
        }
        if a.step == "announcement" { check(a.restartAt.flatMap(Self.time) != nil, "\(was): step announcement without a readable restart_at") }
        if a.state != .running { check(a.restartAt == nil, "\(was): restart_at \(a.restartAt ?? "") with state \(a.state.rawValue)") }
        if a.reason == .streamRunning {
            check(a.state == .failed && a.available != nil, "\(was): reason stream_running with state \(a.state.rawValue), available \(a.available?.version ?? "missing")")
        }
    }

    static func time(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: iso) { return d }
        f.formatOptions.insert(.withFractionalSeconds)
        return f.date(from: iso)
    }
}
