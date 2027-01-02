import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// `help`, `list_jobs`, `list_devices`, `start_playback` and `control_playback` against the real server, with a device that
/// behaves like the app: it keeps `/events` open, carries out `device.command` and reports its state.
@Suite("MCP: devices, playback, help", .serialized, .timeLimit(.minutes(5)))
struct MCPPlaybackTests {
    /// Answers every command like the app (DevicePath.swift) until the task is canceled.
    static func app(_ u: HTTPTests.Environment, _ tv: String, _ token: String, _ file: String, silent: Bool = false) -> Task<Void, Never> {
        Task {
            var done: Set<String> = []
            var position = 0.0, title = "", status = "empty"
            while !Task.isCancelled {
                for e in MediaStream.events(MediaStream.text(file)) where e.type == "device.command" {
                    guard let id = e.data["command_id"] as? String, !done.contains(id), let c = e.data["command"] as? [String: Any] else { continue }
                    done.insert(id)
                    if silent { continue }
                    switch c["command"] as? String {
                    case "start": title = c["title_id"] as? String ?? ""; position = c["position"] as? Double ?? 0; status = "playing"
                    case "pause": status = "paused"
                    case "next": status = "playing"
                    case "jump": position = c["position"] as? Double ?? 0
                    case "stop": status = "empty"; title = ""
                    default: break
                    }
                    var z: [String: Any] = ["status": status, "position": position, "time": "2026-12-29T15:00:00Z"]
                    if !title.isEmpty { z["title_id"] = title }
                    let body = String(decoding: (try? JSONSerialization.data(withJSONObject: z)) ?? Data(), as: UTF8.self)
                    _ = try? await HTTPTests.curl(u, "/api/v2/devices/\(tv)/state", ["-X", "PUT", "-H", "content-type: application/json",
                                                  "--data-binary", body, "-H", "Authorization: Bearer \(token)"], register: false)
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    /// Repeats a call while the simulated app has not reported in time: under load curl alone takes longer than the
    /// server waits. The commands used here can be repeated without changing the result.
    private static func patient(_ u: HTTPTests.Environment, _ tool: String, _ input: [String: Any]) async throws -> [String: Any] {
        var r = try await MCPTests.call(u, tool, input)
        for _ in 0..<10 where r["isError"] as? Bool == true && (MCPTests.text(r).contains("did not carry it out") || MCPTests.text(r).contains("is NOT playing")) {
            r = try await MCPTests.call(u, tool, input)
        }
        return r
    }

    @Test func playbackLikeTheApp() async throws {
        try await HTTPTests.withServer { u in
            let z = u.services.access, now = Posix.now
            let tv = try z.deviceCreate(name: "Wohnzimmer Süd", kind: "tv", platform: "tvos", client: "", now: now)   // language-check: german-data (device name with an umlaut)
            let (_, tvToken, _) = try z.createAfterPairing(name: "tv", device: tv.number, now: now)
            let (_, reader) = try z.create(name: "read", permissions: [.read], now: now)
            let hit = try await MCPTests.call(u, "search_titles")
            let title = try #require((MCPTests.structure(hit)["items"] as? [[String: Any]])?.first?["id"] as? String)

            let name = try #require(((MCPTests.structure(hit)["items"] as? [[String: Any]])?.first?["title"]) as? String)

            // Closed app: listed, but not reachable; the error says what to do and which devices exist
            let list = try await MCPTests.call(u, "list_devices", token: reader)
            #expect((MCPTests.structure(list)["items"] as? [[String: Any]])?.first?["connected"] as? Bool == false && MCPTests.text(list).contains(tv.id))
            let closed = try await MCPTests.call(u, "start_playback", ["title_id": title, "device": tv.id])
            #expect(closed["isError"] as? Bool == true && MCPTests.text(closed).contains("must be open"), "\(MCPTests.text(closed))")
            let nobody = try await MCPTests.call(u, "start_playback", ["title_id": title, "device": "Kitchen"])
            #expect(nobody["isError"] as? Bool == true && MCPTests.text(nobody).contains(tv.name))
            // Permission control
            let forbidden = try await MCPTests.call(u, "control_playback", ["device": tv.id, "command": "pause"], token: reader)
            #expect(forbidden["isError"] as? Bool == true && MCPTests.text(forbidden).contains("'control'"))

            _ = try z.deviceChange(number: tv.number, name: nil, capabilities:
                #"{"container": ["mkv", "mp4", "m2ts"], "video": ["hevc", "h264", "mpeg2", "vc1"], "audio": ["eac3", "ac3", "aac", "flac", "pcm"]}"#)
            let stream = try MediaStream(u, token: tvToken, seconds: 240)
            #expect(await stream.waitFor { u.services.events.connected(tv.number) })
            let app = Self.app(u, tv.id, tvToken, stream.file)
            let nothing = try await MCPTests.call(u, "start_playback", ["title_id": "tit-9999", "device": tv.id])
            #expect(nothing["isError"] as? Bool == true)

            // Name without umlaut and in lowercase; position arrives and comes back as the state
            let start = try await Self.patient(u, "start_playback", ["title_id": title, "device": "wohnzimmer sud", "position": 61])
            #expect(start["isError"] as? Bool == false, "\(MCPTests.text(start))")
            let s = MCPTests.structure(start), state = s["state"] as? [String: Any]
            #expect(s["device_id"] as? String == tv.id && state?["status"] as? String == "playing" && state?["position"] as? Double == 61)
            #expect(MCPTests.text(start).contains("at 1:01"), "\(MCPTests.text(start))")
            // No ticket for the media address in the conversation
            #expect(!"\(start)".contains("access="), "\(start)")
            for (command, extra, expected) in [("pause", [:], "paused"), ("next", [:], "playing"), ("jump", ["position": 120], "playing")] as [(String, [String: Any], String)] {
                let r = try await Self.patient(u, "control_playback", ["device": tv.id, "command": command].merging(extra) { a, _ in a })
                #expect((MCPTests.structure(r)["state"] as? [String: Any])?["status"] as? String == expected, "\(command): \(MCPTests.text(r))")
            }
            // The answer names the film, not only its ID
            let playing = try await MCPTests.call(u, "list_devices")
            let entry = (MCPTests.structure(playing)["items"] as? [[String: Any]])?.first { $0["id"] as? String == tv.id }
            #expect((entry?["playing"] as? String)?.hasPrefix(name) == true && entry?["capabilities"] == nil, "\(playing)")
            #expect(MCPTests.text(playing).contains("[\(title)] at 2:00"), "\(MCPTests.text(playing))")
            let needs = try await MCPTests.call(u, "control_playback", ["device": tv.id, "command": "jump"])
            #expect(needs["isError"] as? Bool == true && MCPTests.text(needs).contains("position"))
            let stop = try await Self.patient(u, "control_playback", ["device": tv.id, "command": "stop"])
            // A repeated stop finds nothing playing any more: that is the same result
            #expect((MCPTests.structure(stop)["state"] as? [String: Any])?["status"] as? String == "empty"
                || MCPTests.text(stop).contains("Nothing is playing"), "\(MCPTests.text(stop))")
            let idle = try await MCPTests.call(u, "control_playback", ["device": tv.id, "command": "pause"])
            #expect(idle["isError"] as? Bool == true && MCPTests.text(idle).contains("Nothing is playing"))
            app.cancel()

            // An app that does not start the film: an error, not a success with a remark (a model read that as "is playing")
            let mute = Self.app(u, tv.id, tvToken, stream.file, silent: true)
            let open = try await MCPTests.call(u, "start_playback", ["title_id": title, "device": tv.id])
            #expect(open["isError"] as? Bool == true && MCPTests.text(open).contains("is NOT playing"), "\(MCPTests.text(open))")
            mute.cancel()
            await stream.closeHandle()

            // Resource like the tool
            let res = try MCPTests.json(try await MCPTests.modern(u, "resources/read", ["uri": "cinevia://devices"], name: "cinevia://devices", token: reader))
            let text = (((res["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            #expect(text.contains(tv.id) && text.contains("capabilities"))
        }
    }

    /// A paired device could end the server: its position of 1e300 was kept, and the next `list_devices` wrote it as a time.
    @Test func hugeDeviceStateDoesNotEndTheServer() async throws {
        try await HTTPTests.withServer { u in
            let z = u.services.access
            let tv = try z.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: Posix.now)
            let (_, token, _) = try z.createAfterPairing(name: "tv", device: tv.number, now: Posix.now)
            let title = try #require((MCPTests.structure(try await MCPTests.call(u, "search_titles"))["items"] as? [[String: Any]])?.first?["id"] as? String)
            let stream = try MediaStream(u, token: token, seconds: 60)
            #expect(await stream.waitFor { u.services.events.connected(tv.number) })
            func report(_ values: String) async throws -> Int {
                try await HTTPTests.curl(u, "/api/v2/devices/\(tv.id)/state", ["-X", "PUT", "-H", "content-type: application/json", "--data-binary",
                    #"{"status": "playing", "title_id": "\#(title)", \#(values), "time": "2026-12-29T15:00:00Z"}"#, "-H", "Authorization: Bearer \(token)"], register: false).status
            }
            #expect(try await report(#""position": 1e300, "duration": 1e300"#) == 400)
            #expect(try await report(#""position": 5, "duration": 1e19"#) == 400)
            // A player that has just opened a film may report a little less than zero
            #expect(try await report(#""position": -0.02, "duration": 5400"#) == 204)
            u.services.control.report(tv.number, PlaybackState(status: .playing, titleId: title, position: 1e300, duration: 1e300, time: "2026-12-29T15:00:00Z"))
            let list = try await MCPTests.call(u, "list_devices")
            #expect(list["isError"] as? Bool == false && MCPTests.text(list).contains("playing"), "\(MCPTests.text(list))")
            _ = try await MCPTests.call(u, "control_playback", ["device": tv.id, "command": "pause"])
            for (command, field) in [("jump", "position"), ("relative", "seconds")] {
                let r = try await MCPTests.call(u, "control_playback", ["device": tv.id, "command": command, field: 1e300])
                #expect(r["isError"] as? Bool == true && MCPTests.text(r).contains(field), "\(MCPTests.text(r))")
            }
            let start = try await MCPTests.call(u, "start_playback", ["title_id": title, "device": tv.id, "position": 1e300])
            #expect(start["isError"] as? Bool == true && MCPTests.text(start).contains("position"), "\(MCPTests.text(start))")
            await stream.closeHandle()
            #expect(try await HTTPTests.curl(u, "/api/v2/server").status == 200)
        }
    }

    @Test func helpAndJobsAsTools() async throws {
        try await HTTPTests.withServer { u in
            let (_, reader) = try u.services.access.create(name: "read", permissions: [.read], now: Posix.now)
            let all = try await MCPTests.call(u, "help", token: reader)
            #expect((MCPTests.structure(all)["topics"] as? [[String: Any]])?.count ?? 0 > Help.topics.count)
            let discs = try await MCPTests.call(u, "help", ["topic": "discs", "language": "de"], token: reader)
            #expect(MCPTests.text(discs).hasPrefix("# Discs sichern") && MCPTests.structure(discs)["language"] as? String == "de")   // language-check: german-data
            #expect(MCPTests.text(try await MCPTests.call(u, "help", ["topic": "remote_access"], token: reader)).hasPrefix("# Watching away"))
            let wrong = try await MCPTests.call(u, "help", ["topic": "cooking"], token: reader)
            #expect(wrong["isError"] as? Bool == true)

            let jobs = try await MCPTests.call(u, "list_jobs", ["limit": 1], token: reader)
            #expect(jobs["isError"] as? Bool == false && (MCPTests.structure(jobs)["items"] as? [Any]) != nil, "\(jobs)")
            #expect(try await MCPTests.call(u, "list_jobs", ["kind": "cooking"], token: reader)["isError"] as? Bool == true)
            #expect(try await MCPTests.call(u, "list_jobs", ["after": "x"], token: reader)["isError"] as? Bool == true)
        }
    }

    /// `kind` in the job list, over REST (also with `status`), as a tool and under the v1 names
    @Test func jobsFilteredByKind() async throws {
        try await HTTPTests.withServer { u in
            let k = u.services.catalog
            for (kind, status) in [("convert_audio", "waiting"), ("scan", "done"), ("convert_audio", "done")] {
                try k.db.run("""
                    INSERT INTO job (kind, status, title, variant, creation, progress, message, created)
                    VALUES ('\(kind)', '\(status)', 1, 1, '{"kind":"\(kind)"}', 0, '', 1)
                    """)
            }
            func ids(_ query: String) async throws -> [String] {
                let r = try await HTTPTests.curl(u, "/api/v2/jobs?" + query)
                #expect(r.status == 200, "\(query): \(String(decoding: r.body, as: UTF8.self))")
                return r.status == 200 ? try WireProtocol.decoder.decode(Listing<Job>.self, from: Data(r.body)).items.map(\.id) : []
            }
            let all = try await ids("limit=10")
            try #require(all.count == 3)   // newest first: convert_audio done, scan done, convert_audio waiting
            #expect(try await ids("kind=convert_audio") == [all[0], all[2]])
            #expect(try await ids("kind=convert_audio&status=waiting") == [all[2]])
            #expect(try await ids("kind=scan&status=waiting").isEmpty)
            #expect(try await ids("kind=convert_audio&limit=1") == [all[0]])
            #expect(try await ids("kind=convert_audio&limit=1&after=s1") == [all[2]])

            let tool = try await MCPTests.call(u, "list_jobs", ["kind": "convert_audio", "status": ["waiting"]])
            #expect(tool["isError"] as? Bool == false, "\(tool)")
            #expect((MCPTests.structure(tool)["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [all[2]])

            let v1 = try await HTTPTests.curl(u, "/api/v1/auftraege?art=ton_umwandeln")   // language-check: german-data (v1 names)
            let list = (try JSONSerialization.jsonObject(with: Data(v1.body)) as? [String: Any])?["eintraege"] as? [[String: Any]]   // language-check: german-data (v1 names)
            #expect(v1.status == 200 && list?.count == 2, "\(String(decoding: v1.body, as: UTF8.self))")
        }
    }
}
