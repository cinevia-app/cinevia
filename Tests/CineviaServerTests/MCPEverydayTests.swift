import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// `continue_watching`, `read_log`, `prepare_action` and the audio language filter of `search_titles` against the real server.
@Suite("MCP: everyday questions", .serialized, .timeLimit(.minutes(5)))
struct MCPEverydayTests {
    @Test func continueWatchingAndAudio() async throws {
        try await HTTPTests.withServer { u in
            let empty = try await MCPTests.call(u, "continue_watching")
            #expect(MCPTests.structure(empty)["total"] as? Int == 0 && MCPTests.text(empty).contains("Nothing started"))
            let items = try #require(MCPTests.structure(try await MCPTests.call(u, "search_titles"))["items"] as? [[String: Any]])
            let id = try #require(items.first?["id"] as? String), number = try #require(AccessGrant.number(id, prefix: "tit-"))
            let p = try u.services.catalog.effectiveProfile(nil)
            _ = try u.services.catalog.progressSet(title: number, profile: p.number, .init(position: 600, duration: 6000, changedAt: TimeFormat.iso(Posix.now)), changed: Posix.now, variant: nil, device: nil)
            let r = MCPTests.structure(try await MCPTests.call(u, "continue_watching"))
            let first = try #require((r["items"] as? [[String: Any]])?.first)
            #expect((first["title"] as? [String: Any])?["id"] as? String == id && first["minutes_left"] as? Int == 90)

            // Every title is on exactly one side, or has no known language
            func count(_ a: [String: Any]) async throws -> Int { MCPTests.structure(try await MCPTests.call(u, "search_titles", a))["total"] as? Int ?? -1 }
            let all = try await count([:]), with = try await count(["audio_language": "de"]), without = try await count(["without_audio_language": "ger"])
            #expect(with >= 0 && without >= 0 && with + without <= all)
            #expect((try await MCPTests.call(u, "search_titles", ["audio_language": "x"]))["isError"] as? Bool == true)
        }
    }

    /// A paired device could end the server: its duration of 1e300 was stored, and the next `continue_watching` turned it
    /// into minutes. Values that are already in the database must be harmless as well.
    @Test func hugeTimesInProgressDoNotEndTheServer() async throws {
        try await HTTPTests.withServer { u in
            let items = try #require(MCPTests.structure(try await MCPTests.call(u, "search_titles"))["items"] as? [[String: Any]])
            let ids = items.compactMap { $0["id"] as? String }
            try #require(ids.count >= 2)
            let k = u.services.catalog, profile = try k.effectiveProfile(nil).number, now = TimeFormat.iso(Posix.now)
            func put(_ id: String, _ values: String) async throws -> Int {
                try await HTTPTests.curl(u, "/api/v2/progress/\(id)", ["-X", "PUT", "-H", "content-type: application/json",
                                                                       "--data-binary", "{\(values), \"changed_at\": \"\(now)\"}"]).status
            }
            #expect(try await put(ids[0], #""position": 1, "duration": 1e300"#) == 400)
            #expect(try await put(ids[1], #""position": 1e300"#) == 400)
            // What real players send stays: a position a little past the end, a duration that is not known yet
            #expect(try await put(ids[0], #""position": 5402.5, "duration": 5400, "watched": false"#) == 200)
            #expect(try await put(ids[0], #""position": 12, "duration": 0"#) == 200)

            // Stored before the check existed
            for (id, position, duration) in [(ids[0], 1.0, 1e300), (ids[1], 1e300, nil)] as [(String, Double, Double?)] {
                _ = try k.progressSet(title: try #require(AccessGrant.number(id, prefix: "tit-")), profile: profile,
                                      .init(position: position, duration: duration, watched: false, changedAt: now), changed: Posix.now, variant: nil, device: nil)
            }
            try k.progressSave()
            let r = try await MCPTests.call(u, "continue_watching")
            #expect(r["isError"] as? Bool == false && MCPTests.structure(r)["total"] as? Int == 2, "\(MCPTests.text(r))")
            for id in ids.prefix(2) { #expect(try await MCPTests.call(u, "check_title", ["title_id": id])["isError"] as? Bool == false) }
            #expect(try await HTTPTests.curl(u, "/api/v2/health", register: false).status == 200)
        }
    }

    @Test func log() async throws {
        Diagnosis.rememberLine("info", "Film opened, token mh1_abcdefghijklmnopqrstuvwxyz")
        Diagnosis.rememberLine("warning", "disk is slow")
        try await HTTPTests.withServer { u in
            let l = try #require(MCPTests.structure(try await MCPTests.call(u, "read_log", ["lines": 200]))["lines"] as? [String])
            #expect(l.contains { $0.contains("disk is slow") } && !l.contains { $0.contains("abcdefghijklmnop") })
            let w = try #require(MCPTests.structure(try await MCPTests.call(u, "read_log", ["level": "warning"]))["lines"] as? [String])
            #expect(!w.contains { $0.contains("Film opened") })
            let (_, reader) = try u.services.access.create(name: "read", permissions: [.read], now: Posix.now)
            #expect((try await MCPTests.call(u, "read_log", token: reader))["isError"] as? Bool == true)
        }
    }

    @Test func prepareChangesNothing() async throws {
        try await HTTPTests.withServer { u in
            let before = try u.services.catalog.profiles().count
            let r = try await MCPTests.call(u, "prepare_action", ["action": "create_profile", "name": "Kids & Co", "fsk": 6])
            let link = try #require(MCPTests.structure(r)["link"] as? String)
            #expect(link.hasPrefix("https://") && link.hasSuffix("/web/#/confirm?action=create_profile&name=Kids%20%26%20Co&fsk=6"), "\(link)")
            #expect(try u.services.catalog.profiles().count == before)
            let tv = try u.services.access.deviceCreate(name: "Bedroom", kind: "tv", platform: "tvos", client: "", now: Posix.now)
            _ = try u.services.access.createAfterPairing(name: "tv", device: tv.number, now: Posix.now)
            let d = try await MCPTests.call(u, "prepare_action", ["action": "remove_device", "device": "bedroom"])
            #expect((MCPTests.structure(d)["link"] as? String)?.hasSuffix("action=remove_device&device_id=ger-\(tv.number)") == true)
            #expect((MCPTests.structure(try await MCPTests.call(u, "prepare_action", ["action": "pair_device"]))["link"] as? String)?.hasSuffix("/web/#/pairing") == true)
            for bad: [String: Any] in [["action": "add_source", "path": "films"], ["action": "invite", "name": "Anna", "days": 365], ["action": "create_profile"],
                                       ["action": "delete_everything"], ["action": "remove_device", "device": "nobody"], ["action": "remote_access"]] {
                #expect((try await MCPTests.call(u, "prepare_action", bad))["isError"] as? Bool == true, "\(bad)")
            }
        }
    }

    @Test func addressOfTheLink() {
        #expect(MCPTools.webAddress("pi.local:8443") == "https://pi.local:8443")
        #expect(MCPTools.webAddress("evil/#x") == "https://<host>.local:8443" && MCPTools.webAddress(nil) == "https://<host>.local:8443")
    }
}
