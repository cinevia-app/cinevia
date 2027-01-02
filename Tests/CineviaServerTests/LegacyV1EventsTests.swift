import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Wire-compat for app build 18, remove after 2.0.0: the event stream of `/api/v1` speaks protocol 1.
@Suite("Legacy v1: event stream", .timeLimit(.minutes(4)))
struct LegacyV1EventsTests {
    /// (event line, JSON) of the blocks that carry an event.
    static func blocks(_ text: String) -> [(String, JSONValue)] {
        text.components(separatedBy: "\n\n").compactMap { b in
            let lines = b.components(separatedBy: "\n")
            guard let e = lines.first(where: { $0.hasPrefix("event: ") }), let d = lines.first(where: { $0.hasPrefix("data: ") }),
                  let j = try? JSONValue.readInto(Data(d.dropFirst(6).utf8)) else { return nil }
            return (String(e.dropFirst(7)), j)
        }
    }

    @Test func v1StreamSpeaksV1() async throws {
        // language-check: german-data (v1 requests and names)
        try await HTTPTests.withServer { u in
            let device = try u.services.access.deviceCreate(name: "TV", kind: "tv", platform: "tvos", client: "", now: Posix.now)
            let (_, token, _) = try u.services.access.createAfterPairing(name: "TV", device: device.number, now: Posix.now)
            let id = device.id
            let stream = try MediaStream(u, token: token, path: "/api/v1/ereignisse?typen=geraet.befehl,server.", seconds: 200)
            defer { stream.p.terminate() }
            #expect(await stream.waitFor({ u.services.events.connected(device.number) }, seconds: 30))
            let a = try await HTTPTests.curl(u, "/api/v1/geraete/\(id)/befehle", ["-X", "POST", "-H", "Content-Type: application/json", "--data-binary", #"{"befehl": "pause"}"#])
            #expect(a.status == 202, "\(String(decoding: a.body, as: UTF8.self))")
            #expect(await stream.waitFor({ !Self.blocks(stream.text).isEmpty }, seconds: 30))
            let (event, json) = try #require(Self.blocks(stream.text).first)
            #expect(event == "geraet.befehl" && json["typ"] == .text("geraet.befehl"))
            #expect(json["daten"]?["geraet_id"] == .text(id) && json["zeit"] != nil)
            #expect(json["data"] == nil && json["type"] == nil && json["time"] == nil && !stream.text.contains("device.command"))

            // Restart announcement, live
            u.services.events.announce(RestartAnnouncement(seconds: 30, scheduled_at: TimeFormat.iso(Posix.now + 30), reason: "update", version: "9.9.9"))
            #expect(await stream.waitFor({ Self.blocks(stream.text).contains { $0.0 == "server.neustart_angekuendigt" } }, seconds: 30))

            // Catch up with Last-Event-ID, and the pending announcement for a stream opened only now
            let first = try #require(json["id"]?.text.flatMap { UInt64($0) })
            let after = try MediaStream(u, token: token, path: "/api/v1/ereignisse", header: ["Last-Event-ID: \(first - 1)"], seconds: 60)
            defer { after.p.terminate() }
            #expect(await after.waitFor({ Self.blocks(after.text).contains { $0.0 == "geraet.befehl" } }, seconds: 30))
            let late = try MediaStream(u, token: token, path: "/api/v1/ereignisse?typen=server", seconds: 60)
            defer { late.p.terminate() }
            #expect(await late.waitFor({ Self.blocks(late.text).contains { $0.0 == "server.neustart_angekuendigt" && $0.1["daten"]?["sekunden"] != nil } }, seconds: 30))
            let gap = try MediaStream(u, token: token, path: "/api/v1/ereignisse", header: ["Last-Event-ID: 5"], seconds: 60)
            defer { gap.p.terminate() }
            #expect(await gap.waitFor({ Self.blocks(gap.text).contains { $0.0 == "strom.luecke" && $0.1["typ"] == .text("strom.luecke") } }, seconds: 30))

            // The v2 stream stays as it is
            let v2 = try MediaStream(u, token: token, header: ["Last-Event-ID: \(first - 1)"], seconds: 60)
            defer { v2.p.terminate() }
            #expect(await v2.waitFor({ Self.blocks(v2.text).contains { $0.0 == "device.command" && $0.1["data"]?["device_id"] == .text(id) } }, seconds: 30))
        }
    }

    /// Prefix filters (`typen=geraet.`) are no enum values: they follow the names of the events.
    @Test func typePrefixesAreTranslated() {
        #expect(LegacyV1.requestURI("/api/v1/ereignisse?typen=geraet.,auftrag,wiedergabe.zustand,titel.")
            == "/api/v2/events?types=device.,job,playback.state,title.")
    }
}
