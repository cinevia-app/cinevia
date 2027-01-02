import CineviaProtocol
import Foundation
import NIOPosix
import Testing
@testable import cinevia_server

/// The blocks of the event stream without HTTP and without media: the `event:` line and the JSON name the same type.
@Suite("Event stream: blocks", .timeLimit(.minutes(3)))
struct EventsTests {
    /// (`event:` line, `type` in the JSON)
    static func names(_ block: [UInt8], type: String = "type") throws -> (line: String, json: String) {
        let lines = String(decoding: block, as: UTF8.self).split(separator: "\n").map(String.init)
        let event = try #require(lines.first { $0.hasPrefix("event: ") }), data = try #require(lines.first { $0.hasPrefix("data: ") })
        let o = try #require(try JSONSerialization.jsonObject(with: Data(data.dropFirst(6).utf8)) as? [String: Any])
        return (String(event.dropFirst(7)), try #require(o[type] as? String))
    }

    @Test func gapBlockNamesStreamGap() throws {
        let e = Events()
        let gap = try Self.names(e.gapBlock())
        #expect(gap.line == "stream.gap" && gap.json == "stream.gap", "\(gap)")

        e.announce(RestartAnnouncement(seconds: 60, scheduled_at: "2026-12-31T00:00:00Z"))
        let restart = try Self.names(try #require(e.announcementBlock(types: [])))
        #expect(restart.line == "server.restart_announced" && restart.json == restart.line, "\(restart)")

        // An ordinary event, caught up from the ring
        let last = String(decoding: e.gapBlock(), as: UTF8.self).split(separator: "\n")[0].dropFirst(4)
        e.sendMessage(.jobChanged, ["job_id": .text("job-1")])
        let r = e.subscribe(types: [], last: String(last), loop: MultiThreadedEventLoopGroup.singleton.any()) { _ in }
        guard case let .blocks(b) = r.catchUp else { Issue.record("\(r.catchUp)"); return }
        let job = try Self.names(try #require(b.first))
        #expect(b.count == 1 && job.line == "job.changed" && job.json == job.line, "\(job)")
    }

    /// App build 18 reads `/api/v1/ereignisse` and knows the gap under its old name only.   // language-check: german-data (v1 path)
    @Test func gapOverHTTP() async throws {
        try await HTTPTests.withServer { u in
            func first(_ path: String) async throws -> [String] {
                let s = try MediaStream(u, token: u.token, path: path, header: ["Last-Event-ID: 5"], seconds: 60)
                #expect(await s.waitFor({ s.text.contains("data: ") && s.text.contains("\n\n:") }, seconds: 30), "\(s.text)")
                await s.closeHandle()
                return s.text.split(separator: "\n").map(String.init)
            }
            let v2 = try await first("/api/v2/events")
            #expect(v2.contains("event: stream.gap") && !v2.contains { $0.contains("strom.luecke") }, "\(v2)")   // language-check: german-data (v1 value)
            let v1 = try await first("/api/v1/ereignisse")   // language-check: german-data (v1 path)
            #expect(v1.contains("event: strom.luecke") && !v1.contains { $0.contains("stream.gap") }, "\(v1)")   // language-check: german-data (v1 value)
            #expect(v1.contains { $0.hasPrefix("data: ") && $0.contains(#""typ":"strom.luecke""#) }, "\(v1)")   // language-check: german-data (v1 key)
            #expect(v1.first { $0.hasPrefix("id: ") } == v2.first { $0.hasPrefix("id: ") })
        }
    }
}
