import CineviaProtocol
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import Testing
@testable import cinevia_server

/// Update and restart with consideration for viewers (server session 42, brief 36 item 2): installing
/// waits for running streams to end, at most `waitAtMost`; after that `stream_running` instead of an
/// interrupted movie. Before every restart `server.restart_announced`, with `despite_stream` without waiting.
// Under full test load 78 s on macOS, in the container over 180 s (server session 83)
@Suite("Update with consideration for streams", .timeLimit(.minutes(6)))
struct UpdateStreamTests {
    typealias A = UpdateTests

    /// What a run does externally, in order.
    final class Recording: Sendable {
        let announcements = NIOLockedValueBox<[RestartAnnouncement]>([])
        let callOff = NIOLockedValueBox(0)
        let restarts = NIOLockedValueBox(0)
        let slept = NIOLockedValueBox<[Double]>([])
        /// Is a stream running? Each query takes the next value; the last one stays.
        let stream = NIOLockedValueBox<[Bool]>([false])
        /// Content of the program at the moment of the announcement.
        let programOnAnnouncement = NIOLockedValueBox<String?>(nil)
        /// When the announcement and the restart happened (real time).
        let announcedAt = NIOLockedValueBox<Date?>(nil)
        let newStartedAt = NIOLockedValueBox<Date?>(nil)
        /// Seconds by which the updater's clock is set ahead.
        let presented = NIOLockedValueBox<Int64>(0)

        func streamRunning() -> Bool { stream.withLockedValue { $0.count > 1 ? $0.removeFirst() : $0[0] } }

        func setUp(_ u: inout Updater.Environment, systemd: Bool = true) {
            u.underSystemd = systemd
            u.restart = { [self] in newStartedAt.withLockedValue { $0 = Date() }; restarts.withLockedValue { $0 += 1 } }
            u.streamRunning = { [self] in streamRunning() }
            u.clock = { [self] in Posix.now + presented.withLockedValue { $0 } }
            u.sleepFor = { [self] s in slept.withLockedValue { $0.append(s) } }
            let program = u.program
            u.announce = { [self] a in
                announcedAt.withLockedValue { $0 = Date() }
                programOnAnnouncement.withLockedValue { $0 = A.text(program) }
                announcements.withLockedValue { $0.append(a) }
            }
            u.callOff = { [self] in callOff.withLockedValue { $0 += 1 } }
        }
    }

    static func steps(_ l: A.Run) -> [String] {
        l.events.withLockedValue { $0.map { "\($0.state.rawValue)/\($0.step ?? "-")" } }
    }

    @Test func waitsForStreamsToEndAndAnnouncesTheRestart() async throws {
        let m = Recording()
        m.stream.withLockedValue { $0 = [true, true, true, true, false] }   // acceptance, start of waiting, two rounds, then quiet
        try await A.withRun(archive: { try A.buildArchive("0.9.0", in: $0) }, adjust: { m.setUp(&$0) }) { l in
            #expect(l.a.restartFollows)
            await l.a.check()
            let before = Posix.now
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            let s = Self.steps(l)
            let waitFor = try #require(s.firstIndex(of: "running/wait")), on = try #require(s.firstIndex(of: "running/announcement"))
            #expect(try #require(s.firstIndex(of: "running/check")) < waitFor && waitFor < on && s.last == "running/restart", "\(s)")
            let waiting = try #require(l.events.withLockedValue { $0.first { $0.step == "wait" } })
            let to = try #require(waiting.waitingUntil.flatMap(TimeFormat.fromISO))
            #expect(to >= before + 600 && to <= Posix.now + 600, "waits at most ten minutes: \(waiting.waitingUntil ?? "-")")
            // the swap happens before the announcement (bothers nobody), the restart only after it
            #expect(m.programOnAnnouncement.withLockedValue { $0 }?.contains("echo 0.9.0") == true)
            let a = try #require(m.announcements.withLockedValue { $0 }.first)
            #expect(a.seconds == 10 && a.reason == "update" && a.version == "0.9.0", "without a stream ten seconds: \(a)")
            let scheduled_at = try #require(TimeFormat.fromISO(a.scheduled_at))
            #expect(scheduled_at >= before + 10 && scheduled_at <= Posix.now + 10)
            #expect(m.slept.withLockedValue { $0 } == [2, 2, 10], "two rounds of waiting, then the announcement: \(m.slept.withLockedValue { $0 })")
            #expect(m.restarts.withLockedValue { $0 } == 1 && m.callOff.withLockedValue { $0 } == 0)
            let end = l.a.snapshot
            #expect(end.waitingUntil == nil && end.restartAt == a.scheduled_at)
        }
    }

    @Test func afterTheWaitStreamRunningThenRejectedImmediately() async throws {
        let m = Recording()
        m.stream.withLockedValue { $0 = [true] }
        try await A.withRun(archive: { try A.buildArchive("0.9.0", in: $0) }, adjust: { u in
            m.setUp(&u)
            u.waitAtMost = 0   // the deadline has already passed at the first check
        }) { l in
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            let s = l.a.snapshot
            #expect(s.state == .failed && s.reason == .streamRunning && s.waitingUntil == nil && s.restartAt == nil, "\(s)")
            #expect(s.detail?.contains("despite_stream") == true, "\(s.detail ?? "-")")
            // nothing swapped, nothing announced, nothing left behind; the version stays offered
            #expect(A.text(l.program).contains("echo 0.3.0") && !FileManager.default.fileExists(atPath: l.program + ".old"))
            #expect(m.announcements.withLockedValue { $0 }.isEmpty && m.restarts.withLockedValue { $0 } == 0 && m.callOff.withLockedValue { $0 } == 0)
            #expect(Posix.items(l.folder) == ["snapshot.json"] && l.a.available == "0.9.0")
            #expect(l.audit.withLockedValue { $0 } == ["update", "update_failed"])
            // still a stream: do not wait again, reject right away
            #expect(throws: Updater.Rejection.streamRunning) { try l.a.install(version: nil, from: "tok-1") }
            #expect(l.a.snapshot.state == .failed, "the rejection starts no run")
            // with despite_stream: no waiting, announcement 30 s because a stream is running
            let before = Self.steps(l).count
            await (try l.a.install(version: nil, from: "tok-1", despiteStream: true)).1.value
            #expect(!Self.steps(l).dropFirst(before).contains("running/wait"), "\(Self.steps(l).dropFirst(before))")
            let a = try #require(m.announcements.withLockedValue { $0 }.first)
            #expect(a.seconds == 30 && m.restarts.withLockedValue { $0 } == 1)
            #expect(l.a.snapshot.state == .running && l.a.snapshot.step == "restart" && l.a.snapshot.reason == nil)
        }
    }

    @Test func afterFutileWaitTheNextAttemptWithoutStreamSucceeds() async throws {
        let m = Recording()
        m.stream.withLockedValue { $0 = [true] }
        try await A.withRun(archive: { try A.buildArchive("0.9.0", in: $0) }, adjust: { u in m.setUp(&u); u.waitAtMost = 0 }) { l in
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(l.a.snapshot.reason == .streamRunning)
            m.stream.withLockedValue { $0 = [false] }
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(l.a.snapshot.step == "restart" && m.restarts.withLockedValue { $0 } == 1)
            #expect(m.announcements.withLockedValue { $0 }.map(\.seconds) == [10])
        }
    }

    /// Without a restart (method `self` without systemd, `restart_needed`) installing bothers nobody: no waiting,
    /// no announcement.
    @Test func withoutRestartNeitherWaitNorAnnouncement() async throws {
        let m = Recording()
        m.stream.withLockedValue { $0 = [true] }
        try await A.withRun(archive: { try A.buildArchive("0.9.0", in: $0) }, adjust: { m.setUp(&$0, systemd: false) }) { l in
            #expect(!l.a.restartFollows)
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(l.a.snapshot.state == .done && l.a.snapshot.restartNeeded == true)
            #expect(!Self.steps(l).contains("running/wait") && m.announcements.withLockedValue { $0 }.isEmpty && m.slept.withLockedValue { $0 }.isEmpty)
        }
    }

    /// Method `automatic`: the helper restarts as soon as the job file is in place, so the announcement comes first.
    /// If the helper reports an error, the restart is canceled.
    @Test func automaticAnnouncesBeforeTheJobAndCancelsOnError() async throws {
        let m = Recording()
        let jobOnAnnouncement = NIOLockedValueBox<Bool?>(nil)
        try await A.withRun(archive: { try A.buildArchive("0.9.0", in: $0) }, adjust: { u in
            m.setUp(&u)
            u.helperUnit = u.folder + "/../helper.path"
            try? FileManager.default.createDirectory(atPath: u.folder, withIntermediateDirectories: true)
            try? Posix.writeAtomic(u.helperUnit, Array("[Path]\nPathExists=\(u.folder)/job.json\n".utf8))
            let folder = u.folder, next = u.announce
            u.announce = { a in jobOnAnnouncement.withLockedValue { $0 = Posix.info(folder + "/job.json") != nil }; next(a) }
        }) { l in
            #expect(l.a.method == .automatic && l.a.restartFollows)
            await l.a.check()
            await (try l.a.install(version: nil, from: "tok-1")).1.value
            #expect(jobOnAnnouncement.withLockedValue { $0 } == false, "announce first, then write the job for the helper")
            #expect(Posix.info(l.folder + "/job.json") != nil && l.a.snapshot.step == "install" && l.a.snapshot.restartAt != nil)
            #expect(m.announcements.withLockedValue { $0 }.count == 1 && m.callOff.withLockedValue { $0 } == 0)
            try Posix.writeAtomic(l.folder + "/result.json", Array(#"{"version":"0.9.0","ok":false,"reason":"new_version_fails_to_start","detail":"health 503"}"#.utf8))
            await l.a.tick(hour: 12)
            #expect(l.a.snapshot.state == .failed && l.a.snapshot.restartAt == nil)
            #expect(m.callOff.withLockedValue { $0 } == 1, "the announced restart does not come")
            // a second error without a new announcement does not cancel again
            l.a.helperResultCheck(now: Posix.now)
            #expect(m.callOff.withLockedValue { $0 } == 1)
        }
    }

    /// If the server stops during `wait` or `announcement` (power loss), nothing is installed: on the next
    /// start the version is shown as available again, and the downloaded archive is gone.
    @Test func startAfterInterruptedWait() async throws {
        try await A.withRun(archive: { try A.buildArchive("0.9.0", in: $0) }) { l in
            await l.a.check()
            for step in ["wait", "announcement"] {
                var g = try JSONDecoder().decode(Updater.Saved.self, from: Data(try #require(Posix.readFile(l.folder + "/snapshot.json", atMost: 1 << 20))))
                g.snapshot.state = .running
                g.snapshot.step = step
                g.snapshot.waitingUntil = TimeFormat.iso(Posix.now + 300)
                g.target = "0.9.0"
                g.since = Posix.now
                try Posix.writeAtomic(l.folder + "/snapshot.json", Array(try JSONEncoder().encode(g)))
                try Posix.writeAtomic(l.folder + "/\(Product.identifier)-0.9.0-\(A.pl).tar.gz", [1, 2, 3])
                let new = Updater(l.a.environment, logger: A.logger)
                #expect(new.snapshot.state == .available && new.snapshot.step == nil && new.snapshot.waitingUntil == nil && new.available == "0.9.0", "\(step): \(new.snapshot)")
                #expect(Posix.items(l.folder) == ["snapshot.json"], "\(Posix.items(l.folder))")
            }
        }
    }

    // MARK: Events

    static func typeAndData(_ block: [UInt8]) throws -> (type: String, data: [String: Any], id: String) {
        var type = "", id = "", data: [String: Any] = [:]
        for z in String(decoding: block, as: UTF8.self).split(separator: "\n") {
            if z.hasPrefix("event: ") { type = String(z.dropFirst(7)) }
            if z.hasPrefix("id: ") { id = String(z.dropFirst(4)) }
            if z.hasPrefix("data: ") {
                let o = try #require(try JSONSerialization.jsonObject(with: Data(z.dropFirst(6).utf8)) as? [String: Any])
                data = o["data"] as? [String: Any] ?? [:]
            }
        }
        return (type, data, id)
    }

    @Test func announcementOnAllAndOnLaterOpenedStreams() async throws {
        let e = Events(start: 1000)
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        /// The subscribers run on the loop: wait until they have had their turn.
        func delivered() async throws { try await loop.submit {}.get() }
        let all = NIOLockedValueBox<[[UInt8]]>([]), onlyTitle = NIOLockedValueBox<[[UInt8]]>([]), server = NIOLockedValueBox<[[UInt8]]>([])
        _ = e.subscribe(types: [], last: nil, loop: loop) { b in all.withLockedValue { $0.append(b) } }
        _ = e.subscribe(types: ["title."], last: nil, loop: loop) { b in onlyTitle.withLockedValue { $0.append(b) } }
        _ = e.subscribe(types: ["server."], last: nil, loop: loop) { b in server.withLockedValue { $0.append(b) } }
        #expect(e.announcementBlock(types: [], now: 5000) == nil, "nothing announced")
        e.announce(RestartAnnouncement(seconds: 30, scheduled_at: TimeFormat.iso(5030), reason: "update", version: "0.9.0"), now: 5000)
        try await delivered()
        let earliest = try Self.typeAndData(try #require(all.withLockedValue { $0 }.first))
        #expect(earliest.type == "server.restart_announced" && earliest.data["seconds"] as? Int == 30 && earliest.data["reason"] as? String == "update"
            && earliest.data["version"] as? String == "0.9.0" && earliest.data["scheduled_at"] as? String == TimeFormat.iso(5030), "\(earliest)")
        #expect(server.withLockedValue { $0 }.count == 1 && onlyTitle.withLockedValue { $0 }.isEmpty, "the types filter applies as usual")
        // a stream opened twelve seconds later: the same announcement with the remaining time
        let later = try Self.typeAndData(try #require(e.announcementBlock(types: ["server."], now: 5012)))
        #expect(later.type == "server.restart_announced" && later.data["seconds"] as? Int == 18 && later.data["scheduled_at"] as? String == TimeFormat.iso(5030))
        #expect(later.id == earliest.id, "not counted: no new number")
        #expect(e.announcementBlock(types: ["title."], now: 5012) == nil)
        #expect(e.announcementBlock(types: [], now: 5030) == nil, "the time is up")
        // canceled: event to everyone, afterwards nothing pending; canceling twice sends once
        e.callOff(now: 5013)
        e.callOff(now: 5014)
        try await delivered()
        let types = try all.withLockedValue { $0 }.map { try Self.typeAndData($0).type }
        #expect(types == ["server.restart_announced", "server.restart_canceled"], "\(types)")
        #expect(e.announcementBlock(types: [], now: 5015) == nil)
        #expect(EventType.known.contains(.serverRestartAnnounced) && EventType.known.contains(.serverRestartCanceled))
    }

    // MARK: HTTP

    /// Over the API: `202` with step `wait` and `waiting_until`, after the deadline `stream_running` in the snapshot, then
    /// `409 stream_running`; with `despite_stream` the announcement in the event stream of a token without `manage`.
    @Test func overTheAPI() async throws {
        let m = Recording()
        m.stream.withLockedValue { $0 = [true] }
        let small = try await SmallServer.start()
        defer { Task { await small.stop() } }
        try await HTTPTests.withServer(adjust: { d, v in
            let content = try A.buildArchive("0.9.0", in: v + "/build-new")
            let url = small.url + "/archive.tar.gz"
            small.responses.withLockedValue {
                $0["/list.json"] = .init(body: A.list([.init(version: "0.9.0", hint: "Test", archive: [A.archive("0.9.0", url, content)])]))
                $0["/archive.tar.gz"] = .init(body: content)
            }
            let (program, web) = try A.installation(v + "/inst")
            var u = Updater.Environment(channel: small.url + "/list.json", folder: v + "/update", version: "0.3.0",
                                           key: [A.key], program: program, webFolder: web)
            u.helperUnit = v + "/none.path"
            m.setUp(&u)
            u.sleepFor = { try? await Task.sleep(for: .seconds($0)) }
            u.waitTick = 0.2   // the deadline stays at ten minutes; the test sets the clock ahead
            u.announcementWithStream = 3
            let events = d.events
            u.announce = { a in
                m.announcedAt.withLockedValue { $0 = Date() }
                m.announcements.withLockedValue { $0.append(a) }
                events.announce(a)
            }
            d.updater = Updater(u, logger: d.logger, report: { s in
                if case let .object(o)? = try? JSONValue.off(s) { _ = events.sendMessage(.updateChanged, o) }
            })
        }) { u in
            func post(_ body: String) async throws -> HTTPTests.Response {
                try await HTTPTests.curl(u, "/api/v2/update/install", ["-X", "POST", "-H", "content-type: application/json", "-d", body])
            }
            func snapshot() async throws -> Update {
                try JSON.decode(Update.self, try await HTTPTests.curl(u, "/api/v2/update").body)
            }
            /// Waits for a server state, not for a time: the deadline is only the emergency brake below the
            /// suite's time limit, so that a failure names the state instead of just "Time limit exceeded".
            func waitFor(_ seconds: Double = 120, _ condition: (Update) -> Bool) async throws -> Update {
                let end = Date().addingTimeInterval(seconds)
                var s = try await snapshot()
                while !condition(s), Date() < end { try await Task.sleep(for: .milliseconds(100)); s = try await snapshot() }
                return s
            }
            #expect(try await HTTPTests.curl(u, "/api/v2/update/check", ["-X", "POST"]).status == 200)
            // extension listed; wrong type 400, a version not offered is 409 without a run even with despite_stream
            let info = try JSON.decode(ServerDetails.self, try await HTTPTests.curl(u, "/api/v2/server", register: false).body)
            #expect(info.extensions.contains(.restartAnnouncement))
            #expect(try await post(#"{"despite_stream":"yes"}"#).status == 400)
            let foreign = try await post(#"{"version":"0.0.0-check","despite_stream":true}"#)
            #expect(foreign.status == 409 && String(decoding: foreign.body, as: UTF8.self).contains("no_update"))
            // a stream is running: accepted; after download and verification the run waits
            let first = try await post("{}")
            #expect(first.status == 202)
            let waiting = try await waitFor { $0.step == "wait" || $0.state != .running }
            #expect(waiting.state == .running && waiting.step == "wait", "\(waiting)")
            let to = try #require(waiting.waitingUntil.flatMap(TimeFormat.fromISO))
            #expect(to > Posix.now + 500 && to <= Posix.now + 600, "at most ten minutes: \(waiting.waitingUntil ?? "-")")
            let duplicate = try await post("{}")
            #expect(duplicate.status == 409 && String(decoding: duplicate.body, as: UTF8.self).contains("update_running"))
            // after the deadline (clock eleven minutes ahead): not installed, reason stream_running; the next attempt does not wait again
            m.presented.withLockedValue { $0 = 660 }
            let off = try await waitFor { $0.state != .running }
            #expect(off.state == .failed && off.reason == .streamRunning && off.waitingUntil == nil && off.available?.version == "0.9.0", "\(off)")
            let rejected = try await post("{}")
            let failure = try JSON.decode(Problem.self, rejected.body)
            #expect(rejected.status == 409 && failure.code == .streamRunning && failure.detail?.contains("despite_stream") == true, "\(failure)")
            #expect(m.announcements.withLockedValue { $0 }.isEmpty && m.restarts.withLockedValue { $0 } == 0)
            // despite_stream: the announcement reaches a token that may only read
            let (_, reader) = try u.services.access.create(name: "Viewer", permissions: [.read, .play], now: Posix.now)
            // The stream must be open until the announcement arrives: it only comes after download, verification and swap
            // (tar and two probes). In CI 30031 that took about 30 s under the load of the parallel jobs, but the test
            // gave the whole path only 30 s (server session 49, docs/offen.md).
            let stream = try MediaStream(u, token: reader, path: "/api/v2/events?types=server.", seconds: 170)
            #expect(await stream.waitFor({ stream.connected }, seconds: 30))
            let despite = try await post(#"{"version":"0.9.0","despite_stream":true}"#)
            #expect(despite.status == 202)
            // first wait for the step in which the server announces (event, not time) ...
            let soFar = try await waitFor { $0.step == "announcement" || $0.step == "restart" || $0.state != .running }
            #expect(soFar.step == "announcement" || soFar.step == "restart", "\(soFar)")
            // ... then the event must arrive in the viewer's stream; the deadline now only covers the delivery
            #expect(await stream.waitFor({ stream.events.contains { $0.type == "server.restart_announced" } }, seconds: 30), "\(stream.text)")
            let on = try #require(stream.events.first { $0.type == "server.restart_announced" })
            #expect(on.data["seconds"] as? Int == 3 && on.data["reason"] as? String == "update" && on.data["version"] as? String == "0.9.0", "\(on.data)")
            #expect(!stream.events.contains { $0.type == "update.changed" }, "the filter server. lets only the announcement through")
            let announced = try await snapshot()
            #expect(announced.step == "announcement" || announced.step == "restart", "\(announced)")
            #expect(announced.restartAt == on.data["scheduled_at"] as? String)
            // whoever opens a stream during the announcement gets it with the remaining time
            let late = try MediaStream(u, token: reader, path: "/api/v2/events", seconds: 60)
            if await late.waitFor({ late.events.contains { $0.type == "server.restart_announced" } }, seconds: 2) {
                let rest = try #require(late.events.first { $0.type == "server.restart_announced" }?.data["seconds"] as? Int)
                #expect(rest >= 1 && rest <= 3)
            }
            let end = try await waitFor { $0.step == "restart" }
            #expect(end.step == "restart" && m.restarts.withLockedValue { $0 } == 1, "\(end)")
            // no restart before the announcement ends (three seconds), however busy the machine is
            let distance = try #require(m.newStartedAt.withLockedValue { $0 }).timeIntervalSince(try #require(m.announcedAt.withLockedValue { $0 }))
            #expect(distance >= 2.9, "restart \(distance) s after the announcement")
            await stream.closeHandle()
            await late.closeHandle()
        }
    }

    /// MCP like HTTP: `install_update` knows `despite_stream`; the rejection after a futile wait mentions it.
    @Test func mcpKnowsDespiteStream() throws {
        let b = ToolData.installUpdate
        let properties = try #require(b.input["properties"]?.object)
        #expect(properties["despite_stream"] != nil && properties["version"] != nil)
        let off = try #require(ToolData.updateOutput["properties"]?.object)
        #expect(off["waiting_until"] != nil && off["restart_at"] != nil)
        #expect(Message("stream_running", ["minutes": .whole(10)]).text.contains("10 minutes") && Message("stream_running", ["minutes": .whole(10)]).text.contains("despite_stream"))
        let e = try WireProtocol.decode(UpdateInstall.self, off: Data(#"{"despite_stream":true}"#.utf8))
        #expect(e.despiteStream == true && e.version == nil)
    }
}
