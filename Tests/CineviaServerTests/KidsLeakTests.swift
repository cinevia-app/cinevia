import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// A title above the age rating must not show up anywhere for a child: neither its name nor the name of its file nor its
/// picture. Everything about it carries `mark`; the child reads all there is to read and must never see it.
@Suite("Kids area: nothing about a locked title", .serialized, .timeLimit(.minutes(3))) struct KidsLeakTests {
    static let mark = "qzx"

    private struct Fixture {
        let u: H.Environment
        let child: String, adult: String, living: String
        let title: String, file: String, visible: String, companion: String
        let job: String, scan: String, goneJob: String, visibleJob: String, series: String
        let device: Int64
        let stream: MediaStream

        func get(_ path: String, _ token: String, _ more: [String] = []) async throws -> H.Response {
            try await H.curl(u, path, ["-H", "Authorization: Bearer \(token)", "--max-time", "3"] + more, register: false)
        }
    }

    private static func leaks(_ a: H.Response) -> Bool {
        (String(decoding: a.body, as: UTF8.self) + a.header.values.joined(separator: " ")).lowercased().contains(mark)
    }

    private static func pair(_ u: H.Environment, _ name: String) throws -> (token: String, number: Int64) {
        let g = try u.services.access.deviceCreate(name: name, kind: "tv", platform: "tvos", client: "", now: Posix.now)
        return (try u.services.access.createAfterPairing(name: name, device: g.number, now: Posix.now).secret, g.number)
    }

    private static func send(_ u: H.Environment, _ method: String, _ path: String, _ text: String, token: String, after: Double = 0) async throws -> H.Response {
        try await Task.sleep(for: .seconds(after))
        return try await H.curl(u, "/api/v2" + path, ["-X", method, "-H", "Authorization: Bearer \(token)", "-H", "content-type: application/json", "--data-binary", text], register: false)
    }

    private static func with(_ work: (Fixture) async throws -> Void) async throws {
        try await H.withServer(source: { q in
            try writeFile(q + "/Qzxfile box/Qzxfile (2020).mkv", [1, 2, 3])
            try writeFile(q + "/Qzxfile box/Qzxfile (2020).ger.srt", Array("1\n00:00:01,000 --> 00:00:02,000\nQzxsubtitle\n".utf8))
            try writeFile(q + "/Series/Harmless - S01E01 - Fine.mkv", [4])
            try writeFile(q + "/Series/Harmless - S01E02 - Qzxepisode.mkv", [5, 6])
            try writeFile(q + "/Qzxgone (2019).iso", [7, 8, 9])
            // A link and a folder the server may not write to: both name the film in the state of the source
            try FileManager.default.createSymbolicLink(atPath: q + "/Qzxlink", withDestinationPath: q + "/../nowhere")
            try FileManager.default.createDirectory(atPath: q + "/Qzxreadonly", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        }) { u in
            let k = u.services.catalog, q = u.base + "/source"
            let all = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 100, fromPoint: 0, reachable: k.reachability()).items
            func id(_ part: String) throws -> String { try #require(all.first { "\($0)".lowercased().contains(part) }, "\(part)").id }
            let title = try id("qzxfile"), visible = try id("klein")   // language-check: german-data (fixture name)
            func id(path: String) throws -> String {
                Catalog.titleId(try #require(Int64(try k.db.withLock { try k.db.texts("SELECT v.title FROM variant v JOIN file f ON f.id = v.place WHERE f.path = ?", path) }.first ?? "")))
            }
            let episode = try id(path: "Series/Harmless - S01E02 - Qzxepisode.mkv"), first = try id(path: "Series/Harmless - S01E01 - Fine.mkv")
            // The name, the original name and the notes of the film
            let set = try await send(u, "PUT", "/titles/\(title)/identity", #"{"title": "Qzxname Nightfall", "original_title": "Qzxoriginal"}"#, token: u.token)
            #expect(set.status == 200)
            let report = CheckReportHTTPTests.text(u.ids["Qzxfile box/Qzxfile (2020).mkv"]!).replacing("Apple TV 4K", with: "Qzxmodel")
            #expect(try await send(u, "PUT", "/titles/\(title)/check-reports", report, token: u.token).status == 201)
            // A film whose file is gone; its sidecar stays
            _ = k.sidecarsWrite(title: try #require(AccessGrant.number(try id("qzxgone"), prefix: "tit-")))
            try FileManager.default.removeItem(atPath: q + "/Qzxgone (2019).iso")
            _ = try await k.ingest(Catalog.sources(off: [q]))

            for (t, fsk) in [(title, 18), (episode, 18), (visible, 6), (first, 6)] { try ProfileTests.fsk(k, t, fsk) }
            let n = try #require(AccessGrant.number(title, prefix: "tit-")), file = try #require(u.ids["Qzxfile box/Qzxfile (2020).mkv"])
            let variant = try #require(AccessGrant.number(file, prefix: "dat-"))
            // Jobs: of the locked film, of a title that is no longer there, of a folder, of a film the child sees
            func job(_ kind: JobKind, title t: Int64?, _ parameter: [String: JSONValue]?, _ message: Message) throws -> String {
                let c = JobCreation(kind: kind, titleId: t.map(Catalog.titleId), fileId: t == n ? file : nil, sourceId: kind == .scan ? "qu-source" : nil, parameter: parameter)
                return try k.db.withLock {
                    let s = try k.db.instruction("""
                        INSERT INTO job (kind, status, title, variant, creation, progress, message, message_code, message_values, created, finished)
                        VALUES (?, 'error', ?, ?, ?, 0.5, ?, ?, ?, 1, 2)
                        """)
                    s.bindTo(1, kind.rawValue); s.bindTo(2, t); s.bindTo(3, t == n ? variant : nil); s.bindTo(4, try Catalog.json(c))
                    s.bindTo(5, message.text); s.bindTo(6, message.code); s.bindTo(7, try Catalog.json(message.values))
                    try s.done()
                    return Catalog.jobId(k.db.lastLine)
                }
            }
            let lost = Message("target_not_writable", ["path": .text("Qzxfile box/Qzxfile (2020).mkv")])
            let locked = try job(.convertVideo, title: n, ["path": .text("Qzxfile")], lost)
            let gone = try job(.convertVideo, title: 987_654, ["path": .text("Qzxfile")], lost)
            let scan = try job(.scan, title: nil, ["path": .text("Qzxfile box")], Message("scan_error", ["error": .text("Qzxfile box: Input/output error")]))
            let seen = try job(.convertVideo, title: try #require(AccessGrant.number(visible, prefix: "tit-")), ["path": .text("harmless")], Message("waiting_on_converter"))
            // Companion audio of the locked film: a file with an ID of its own
            let state = try #require(try k.db.withLock { try k.companionAudioStatusNow(variant) })
            try k.db.withLock {
                let s = try k.db.instruction("INSERT INTO companion_audio (variant, source, path, size, changed, tech, snapshot, created) VALUES (?, ?, 'Qzxfile box/Qzxfile (2020).mka', 3, 1, ?, ?, 1)")
                s.bindTo(1, variant); s.bindTo(2, q); s.bindTo(3, try Catalog.json(Tech(container: .mka))); s.bindTo(4, try Catalog.json(state))
                try s.done()
            }
            let companion = Catalog.fileId(Catalog.companionAudioBase + k.db.withLock { k.db.lastLine })

            let phone = try pair(u, "Phone"), tv = try pair(u, "TV"), living = try pair(u, "Living room")
            // The child had it on its lists before the parents decided
            for (path, text) in [("/progress/\(title)", #"{"position": 60, "duration": 5400, "changed_at": "2026-12-29T15:00:00Z"}"#), ("/lists/watchlist/\(title)", "")] {
                for t in [tv.token, phone.token] { #expect((200...201).contains(try await send(u, "PUT", path, text, token: t).status), "\(path)") }
            }
            #expect(try await send(u, "PATCH", "/kids", #"{"pin": "2468"}"#, token: phone.token).status == 200)
            let made = try await send(u, "POST", "/kids/profiles", #"{"name": "Mia", "age": 6}"#, token: phone.token)
            let mia = try WireProtocol.decoder.decode(Profile.self, from: Data(made.body))
            #expect(try await send(u, "PATCH", "/me", #"{"profile_id": "\#(mia.id)"}"#, token: tv.token).status == 200)
            for (path, text) in [("/progress/\(title)", #"{"position": 60, "duration": 5400, "changed_at": "2026-12-29T15:00:00Z"}"#), ("/lists/watchlist/\(title)", "")] {
                _ = try await send(u, "PUT", path, text, token: tv.token)
            }
            // It plays in the living room, and the app there names the file in its message
            let stream = try MediaStream(u, token: living.token, seconds: 120)
            #expect(await stream.waitFor { u.services.events.connected(living.number) })
            #expect(try await send(u, "PUT", "/devices/ger-\(living.number)/state", playing(title), token: living.token).status == 204)

            let series = try #require(try WireProtocol.decoder.decode(SeriesList.self, from: Data(try await H.curl(u, "/api/v2/series").body)).items.first).id
            try await work(Fixture(u: u, child: tv.token, adult: u.token, living: living.token, title: title, file: file, visible: visible, companion: companion,
                                   job: locked, scan: scan, goneJob: gone, visibleJob: seen, series: series, device: living.number, stream: stream))
            await stream.closeHandle()
        }
    }

    static func playing(_ title: String) -> String {
        #"{"status": "error", "title_id": "\#(title)", "position": 60, "message": "Cannot open Qzxfile (2020).mkv", "time": "2026-12-29T15:00:00Z"}"#
    }

    /// Every GET route of the description, with the IDs of the locked title where a route takes one.
    @Test func everyRoute() async throws {
        try await Self.with { f in
            let api = try OpenAPIRequests()
            let ids = ["title_id": f.title, "file_id": f.file, "job_id": f.job, "device_id": "ger-\(f.device)", "source_id": "qu-source", "series_id": f.series,
                       "image_kind": "poster", "candidate": "0", "inner_path": "x", "hls_path": "master.m3u8", "track": "10001", "number": "1",
                       "profile_id": "pro-1", "pairing_id": "kop-1", "list": "watchlist", "run_id": "none"]
            let routes = api.reads(ids: ids)
            #expect(routes.count > 50)
            #expect(routes.allSatisfy { !$0.path.contains("{") }, "a parameter without a value: \(routes.filter { $0.path.contains("{") })")
            // Only the child's own marks, without a name
            let own: Set<String> = ["/progress/{title_id}", "/lists/{list}/{title_id}", "/files/{file_id}/offset"]
            for (route, path) in routes {
                let r = try await f.get("/api/v2" + path, f.child)
                #expect(!Self.leaks(r), "GET \(route) -> \(r.status): \(String(decoding: r.body.prefix(2000), as: UTF8.self))")
                if !own.contains(route), route.contains("{title_id}") || route.contains("{file_id}") || route.contains("{job_id}") {
                    #expect(r.status == 403, "GET \(route) -> \(r.status)")
                }
            }
            // The same with the other IDs and the parameters that show more
            for path in ["/files/\(f.companion)", "/files/\(f.companion)/stream", "/files/\(f.companion)/subtitles"] {
                let r = try await f.get("/api/v2" + path, f.child)
                #expect(r.status == 403 && !Self.leaks(r), "\(path) -> \(r.status)")
            }
            for path in ["/titles?search=nightfall", "/titles?limit=200&sort=name", "/jobs/\(f.goneJob)", "/jobs/\(f.scan)", "/jobs?status=error&limit=2", "/jobs?limit=1&after=s1",
                         "/series/\(f.series)/episodes?season=1", "/progress?watched=false", "/review?status=open&title=\(f.title)", "/events?types=playback."] {
                let r = try await f.get("/api/v2" + path, f.child)
                #expect(!Self.leaks(r), "GET \(path) -> \(r.status): \(String(decoding: r.body.prefix(2000), as: UTF8.self))")
            }
            // The app of build 18 asks over /api/v1
            for path in ["/titel", "/auftraege", "/auftraege/\(f.job)", "/geraete", "/quellen", "/quellen/qu-source", "/fortschritt", "/listen/merkliste"] {   // language-check: german-data (v1 paths)
                let r = try await f.get("/api/v1" + path, f.child)
                #expect(!Self.leaks(r), "GET v1 \(path) -> \(r.status): \(String(decoding: r.body.prefix(2000), as: UTF8.self))")
            }
            // An adult sees all of it as before: the test would notice a place that no longer names it
            for path in ["/titles", "/titles/\(f.title)", "/files/\(f.file)", "/files/\(f.companion)", "/jobs", "/jobs/\(f.job)", "/jobs/\(f.goneJob)", "/jobs/\(f.scan)",
                         "/sources", "/sources/qu-source", "/devices", "/devices/ger-\(f.device)"] {
                let r = try await f.get("/api/v2" + path, f.adult)
                #expect(r.status == 200 && Self.leaks(r), "adult, GET \(path) -> \(r.status)")
            }
        }
    }

    /// The performance check reads a piece of a film: for a child one it may see. The largest film of the fixture has no rating.
    @Test func performanceCheckTakesOnlyVisibleFilms() async throws {
        try await Self.with { f in
            func film(_ token: String) async throws -> (status: Int, length: String?) {
                let begun = try await f.get("/api/v2/performance/runs", token, ["-H", "content-type: application/json", "-X", "POST", "-d", "{}"])
                let id = try WireProtocol.decoder.decode(PerformanceRun.self, from: Data(begun.body)).runId
                let r = try await f.get("/api/v2/performance/runs/\(id)/film", token, ["-I"])
                #expect(try await f.get("/api/v2/performance/runs/\(id)", token, ["-X", "DELETE"]).status == 204)
                return (r.status, r.header["content-length"])
            }
            let files = try f.u.services.catalog.filesBySource().flatMap(\.files)
            let visible = try #require(files.first { $0.path.hasSuffix("/klein.mkv") })   // language-check: german-data (fixture name)
            #expect(files.contains { $0.size > visible.size })
            let grown = try await film(f.adult), child = try await film(f.child)
            #expect(grown.status == 200 && grown.length != String(visible.size), "\(grown)")
            #expect(child.status == 200 && child.length == String(visible.size), "\(child)")
        }
    }

    /// What is left for the child keeps its form: pages, the job of a visible title, the scan without the folder.
    @Test func jobsThatRemain() async throws {
        try await Self.with { f in
            func jobs(_ path: String, _ token: String) async throws -> Listing<Job> {
                try WireProtocol.decoder.decode(Listing<Job>.self, from: Data(try await f.get("/api/v2/jobs" + path, token).body))
            }
            #expect(try await jobs("", f.adult).items.map(\.id) == [f.visibleJob, f.scan, f.goneJob, f.job])
            let l = try await jobs("", f.child)
            #expect(l.items.map(\.id) == [f.visibleJob, f.scan] && l.next == nil)
            let a = try await jobs("?limit=1", f.child)
            #expect(a.items.map(\.id) == [f.visibleJob])
            let b = try await jobs("?limit=1&after=\(try #require(a.next))", f.child)
            #expect(b.items.map(\.id) == [f.scan] && b.next == nil)
            #expect(b.items.first?.status == .failure && b.items.first?.messageCode == "scan_error" && b.items.first?.sourceId == "qu-source")
            #expect(try await f.get("/api/v2/jobs/\(f.visibleJob)", f.child).status == 200)
            let locked = try await f.get("/api/v2/jobs/\(f.job)", f.child)
            #expect(try locked.status == 403 && WireProtocol.decoder.decode(Problem.self, from: Data(locked.body)).code == "age_rating")
            #expect(try await f.get("/api/v2/jobs/job-4711", f.child).status == 404)
            // A converter asks for its job whatever the default profile may see
            let k = f.u.services.catalog
            try k.db.run("UPDATE profile SET fsk = 6 WHERE standard = 1")
            k.profileMemory = nil
            let converter = try f.u.services.access.create(name: "Converter", permissions: [.read, .convert], now: Posix.now).secret
            #expect(try await f.get("/api/v2/jobs/\(f.job)", converter).status == 200)
            #expect(try await jobs("", converter).items.count == 4)
        }
    }

    /// Every tool that only reads, every resource and prompt.
    @Test func everyToolAndResource() async throws {
        try await Self.with { f in
            let u = f.u
            func result(_ method: String) async throws -> [String: Any] {
                try #require(try MCPTests.json(try await MCPTests.modern(u, method, token: f.child))["result"] as? [String: Any])
            }
            let tools = try #require(try await result("tools/list")["tools"] as? [[String: Any]])
            let arguments: [String: [[String: Any]]] = [
                "check_title": [["title_id": f.title]], "get_check_reports": [["title_id": f.title]], "get_offset": [["file_id": f.file]],
                "search_titles": [["search": "nightfall"], ["sort": "name", "limit": 100]], "list_episodes": [["series_id": f.series]],
                "list_source_content": [["source_id": "qu-source"]], "get_source_findings": [["source_id": "qu-source"]],
                "list_jobs": [[:], ["limit": 1, "after": "s1"]], "prepare_action": [["action": "create_profile", "name": "X"]],
            ]
            var asked = 0
            for t in tools {
                let name = try #require(t["name"] as? String)
                guard (t["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true else { continue }
                let required = (t["inputSchema"] as? [String: Any])?["required"] as? [String] ?? []
                #expect(required.isEmpty || arguments[name] != nil, "\(name) needs arguments in this test")
                for a in arguments[name] ?? [[:]] {
                    let r = try await MCPTests.call(u, name, a, token: f.child)
                    #expect(!"\(r)".lowercased().contains(Self.mark), "\(name) \(a): \(r)")
                    asked += 1
                }
            }
            #expect(asked > 20)
            // It only passes on what the app reports
            let (state, living) = ("/devices/ger-\(f.device)/state", f.living), playing = Self.playing(f.title)
            async let answer = Self.send(u, "PUT", state, playing, token: living, after: 0.5)
            let control = try await MCPTests.call(u, "control_playback", ["device": "ger-\(f.device)", "command": "volume", "value": 0.5], token: f.child)
            #expect(try await answer.status == 204)
            #expect(control["isError"] as? Bool == false && !"\(control)".lowercased().contains(Self.mark), "\(control)")

            let uris = try #require(try await result("resources/list")["resources"] as? [[String: Any]]).compactMap { $0["uri"] as? String }
            for uri in uris.filter({ !$0.hasPrefix("cinevia://help") }) + ["cinevia://titles/\(f.title)"] {
                let r = String(decoding: try await MCPTests.modern(u, "resources/read", ["uri": uri], name: uri, token: f.child).body, as: UTF8.self)
                #expect(!r.lowercased().contains(Self.mark), "\(uri): \(r.prefix(2000))")
            }
            for p in try #require(try await result("prompts/list")["prompts"] as? [[String: Any]]).compactMap({ $0["name"] as? String }) {
                let r = String(decoding: try await MCPTests.modern(u, "prompts/get", ["name": p, "arguments": [String: String]()], name: p, token: f.child).body, as: UTF8.self)
                #expect(!r.lowercased().contains(Self.mark), "\(p): \(r.prefix(2000))")
            }
            // As before for an adult. `status` names the folder without write access, which root does not have: it may write everywhere
            for (tool, a) in [("list_jobs", [:]), ("list_devices", [:]), ("check_title", ["title_id": f.title]), ("status", [:])] as [(String, [String: Any])] where tool != "status" || !Posix.isRoot {
                #expect("\(try await MCPTests.call(u, tool, a))".lowercased().contains(Self.mark), "adult: \(tool)")
            }
            for uri in ["cinevia://jobs", "cinevia://sources", "cinevia://devices", "cinevia://catalog"] {
                let r = String(decoding: try await MCPTests.modern(u, "resources/read", ["uri": uri], name: uri).body, as: UTF8.self)
                #expect(r.lowercased().contains(Self.mark), "adult: \(uri)")
            }
        }
    }

    /// The event stream, live and when catching up, also after the profile changed while the stream was open.
    @Test func eventStream() async throws {
        try await Self.with { f in
            let u = f.u, before = String(try #require(f.stream.events.last?.id))
            let child = try MediaStream(u, token: f.child, seconds: 60), adult = try MediaStream(u, token: f.adult, seconds: 60)
            #expect(await child.waitFor { child.connected && adult.connected })
            #expect(await child.waitFor { u.services.events.subscribers == 3 })
            func report() async throws {
                #expect(try await Self.send(u, "PUT", "/devices/ger-\(f.device)/state", Self.playing(f.title), token: f.living).status == 204)
            }
            try await report()
            // Order of the stream stays: what comes after the state comes after it for the child as well
            u.services.events.sendMessage(.titleChanged, ["title_id": .text(f.title)])
            for s in [child, adult] { #expect(await s.waitFor { s.events.contains { $0.type == "title.changed" } }) }
            #expect(child.events.suffix(2).map(\.type) == ["playback.state", "title.changed"], "\(child.text)")
            #expect(!child.text.lowercased().contains(Self.mark), "\(child.text)")
            let z = try #require(child.events.first { $0.type == "playback.state" }?.data["state"] as? [String: Any])
            #expect(z["title_id"] as? String == f.title && z["status"] as? String == "error" && z["message"] == nil)
            #expect(adult.text.contains("Cannot open Qzxfile"))

            let late = try MediaStream(u, token: f.child, header: ["Last-Event-ID: \(before)"], seconds: 60)
            #expect(await late.waitFor { late.events.contains { $0.type == "title.changed" } })
            #expect(late.events.contains { $0.type == "playback.state" } && !late.text.lowercased().contains(Self.mark), "\(late.text)")

            // The parents take the device back: the open stream carries the message again
            #expect(try await Self.send(u, "PATCH", "/me", #"{"profile_id": null, "pin": "2468"}"#, token: f.child).status == 200)
            try await report()
            #expect(await child.waitFor { child.text.contains("Cannot open Qzxfile") })
            for s in [child, adult, late] { await s.closeHandle() }
        }
    }
}
