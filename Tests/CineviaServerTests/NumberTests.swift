import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Numbers from requests, reports of the converter, sidecar files and media files: any size, never the end of the server.
@Suite("Numbers from outside", .timeLimit(.minutes(2)))
struct NumberTests {
    @Test func saturating() {
        #expect(Int(saturating: 1.9) == 1 && Int(saturating: -1.9) == -1 && Int(saturating: 5e-324) == 0 && Int(saturating: -0.0) == 0)
        #expect(Int(saturating: 1e300) == .max && Int(saturating: -1e300) == .min && Int(saturating: .infinity) == .max && Int(saturating: .nan) == 0)
        // 2^63 itself does not fit, -2^63 does
        #expect(Int64(saturating: 9_223_372_036_854_775_808) == .max && Int64(saturating: -9_223_372_036_854_775_808) == .min)
        #expect(UInt32(saturating: -1) == 0 && UInt32(saturating: 1e19) == .max && UInt8(saturating: 255.9) == 255)
        #expect(Int.max.addingSaturating(1) == .max && Int.min.addingSaturating(-1) == .min && 2.addingSaturating(-3) == -1)
    }

    @Test func timesOutsideOfTheCalendar() {
        #expect(TimeFormat.iso(.max) == "9999-12-31T23:59:59Z" && TimeFormat.iso(.min) == "0000-01-01T00:00:00Z")
        #expect(TimeFormat.iso(1_767_225_599) == "2025-12-31T23:59:59Z" && TimeFormat.http(.max).hasSuffix("9999 23:59:59 GMT"))
    }

    @Test func samplePositions() {
        // As before the split into seconds and rest, also below zero
        for ns: Int64 in [0, 1, 20_833, 999_999_999, 1_000_000_001, 7_384_123_456_789, -1, -1_500_000_001] {
            for rate: Int64 in [8000, 44_100, 48_000, 192_000] { #expect(HLS.samplePosition(ns, rate) == ns * rate / 1_000_000_000) }
        }
        #expect(HLS.samplePosition(.max, 10_000_000) == 92_233_720_368_547_758)
    }

    @Test func pictureSizesInTheHeader() {
        // MP4 has 16 bits for each side
        #expect(FMP4.videoItem("avc1", width: 70_000, height: -1, configuration: []).count == FMP4.videoItem("avc1", width: 1920, height: 1080, configuration: []).count)
        let track = FMP4.MediaTrack(kind: .video(width: 70_000, height: 1080), timeBase: 90_000, item: [], language: "und")   // language-check: german-data
        #expect(!FMP4.initSegment(track).isEmpty)
    }

    /// The converter names the time it still needs; the overview adds it to the clock.
    @Test func hugeRemainingTimeInTheOverview() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/k.sqlite"), now = Posix.now
            try k.db.withLock {
                for (id, status, rest) in [(1, "running", "9223372036854775807"), (2, "running", "60"), (3, "waiting", "NULL")] {
                    try k.db.run("""
                        INSERT INTO job (id, kind, status, creation, created, started, remaining_time)
                        VALUES (\(id), 'convert_video', '\(status)', '{"kind":"convert_video","parameter":{"duration":1e300}}', \(now), \(id < 3 ? "\(now)" : "NULL"), \(rest))
                        """)
                }
                try k.db.run("INSERT INTO job (id, kind, status, creation, created, started, finished) VALUES (4, 'convert_video', 'done', '{\"kind\":\"convert_video\",\"parameter\":{\"duration\":5400}}', \(now), \(now - 900), \(now))")
            }
            let o = try k.jobOverview(now: now)
            #expect(o.video["running"] == 2 && o.video["waiting"] == 1 && o.nextDone != nil)
        }
    }

    /// Anybody can edit a sidecar; the matching subtracts its year from the one of a candidate.
    @Test func sidecarWithImpossibleNumbers() async throws {
        try await withTempDirectory { v in
            let q = v + "/library", file = q + "/Arrival (2016).mkv"
            try writeFile(file, [1, 2, 3])
            let k = try Catalog(path: v + "/k.sqlite")
            _ = try await k.ingest(Catalog.sources(off: [q]))
            let t = try #require(try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 5, fromPoint: 0, reachable: [:]).items.first)
            #expect(k.sidecarsWrite(title: try #require(AccessGrant.number(t.id, prefix: "tit-"))) == 1)
            func identity(_ year: String, _ runtime: String) throws -> Identity {
                var s = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file + WireProtocol.sidecarSuffix))) as? [String: Any])
                var parts = try #require(s["title"] as? [[String: Any]]), i = try #require(parts[0]["identity"] as? [String: Any])
                i["year"] = "YEAR"; i["runtime_expected"] = "RUNTIME"
                parts[0]["identity"] = i; s["title"] = parts
                let text = String(decoding: try JSONSerialization.data(withJSONObject: s), as: UTF8.self)
                    .replacingOccurrences(of: "\"YEAR\"", with: year).replacingOccurrences(of: "\"RUNTIME\"", with: runtime)
                try writeFile(file + WireProtocol.sidecarSuffix, Array(text.utf8))
                return try #require(try SidecarPerFile.readFile(for: file)?.title.first?.identity)
            }
            let good = try identity("2016", "6960.5"), wild = try identity("-9223372036854775808", "1e300")
            #expect(good.year == 2016 && good.runtimeExpected == 6960.5)
            #expect(wild.year == nil && wild.runtimeExpected == nil && wild.title == good.title)
        }
    }
}
