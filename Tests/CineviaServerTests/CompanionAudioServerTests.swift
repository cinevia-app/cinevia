import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")
private let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../check/tools").standardized.path

private func readInto<T: Decodable>(_ t: T.Type, _ a: HTTPTests.Response) throws -> T { try WireProtocol.decoder.decode(t, from: Data(a.body)) }

private func sendMessage(_ u: HTTPTests.Environment, _ method: String, _ path: String, _ json: String, token: String? = nil) async throws -> HTTPTests.Response {
    try await HTTPTests.curl(u, path, ["-X", method, "-H", "content-type: application/json", "--data-binary", json,
                                       "-H", "Authorization: Bearer \(token ?? u.token)"], register: false)
}

/// Companion audio in the server (server brief 70): preparing from the Blu-ray disc image (parts, PIDs, state), accepting the
/// audio file as its own ID, tracks from 20001 in the variant, stream, validity, orphaned.
@Suite("Companion audio in the server", .enabled(if: ffmpeg != nil && FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")),
       .timeLimit(.minutes(3)))
struct CompanionAudioServerTests {
    typealias H = HTTPTests

    static func discImage(_ q: String, name: String) async throws {
        let tmp = q + "/../bd"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", tools + "/bdmv_dts.py", tmp]
        p.standardOutput = FileHandle.nullDevice
        try await p.runLet()
        #expect(p.terminationStatus == 0)
        let h = Process()
        h.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        h.arguments = ["makehybrid", "-quiet", "-udf", "-o", q + "/" + name, "-default-volume-name", "T", tmp + "/bdmv-dts"]
        try await h.runLet()
        #expect(h.terminationStatus == 0)
    }

    /// Automatic queue: off by default, playback and space pause it, only one job at a time, not handed out
    /// during playback, no longer on its own after two failed attempts.
    @Test func queue() async throws {
        let name = "Odyssee (2026).iso"
        try await H.withServer(source: { try await Self.discImage($0, name: name) }) { u in
            let k = u.services.catalog
            let much: (String) -> Int64? = { _ in 300_000_000_000 }
            var snapshot = try k.db.withLock { try k.companionAudioStatus() }
            #expect(snapshot == .init(with: 0, affected: 1, automatic: false, paused: "off"), "\(snapshot)")
            #expect(await k.companionAudioPlan(now: Posix.now, playback: false, freeSpace: much).0 == nil)

            let e = try await sendMessage(u, "PATCH", "/api/v2/settings", #"{"companion_audio_automatic": true}"#)
            #expect(e.status == 200)
            let isSet = try readInto(ServerSettings.self, e)
            #expect(isSet.companionAudioAutomatic == true)
            #expect(await k.companionAudioPlan(now: Posix.now, playback: true, freeSpace: much).0 == nil)
            #expect(try k.db.withLock { try k.companionAudioStatus() }.paused == "playback")
            let (none, reason) = await k.companionAudioPlan(now: Posix.now, playback: false, freeSpace: { _ in 150_000_000_000 })
            #expect(none == nil && reason?.contains("150 GB free") == true)
            #expect(try k.db.withLock { try k.companionAudioStatus() }.paused == "space")

            let a = try #require(await k.companionAudioPlan(now: Posix.now, playback: false, freeSpace: much).0)
            #expect(a.kind == .convertAudio && a.parameter?["companion_audio"] == .bool(true) && a.parameter?["automatic"] == .bool(true))
            #expect(await k.companionAudioPlan(now: Posix.now, playback: false, freeSpace: much).0 == nil)
            snapshot = try k.db.withLock { try k.companionAudioStatus() }
            #expect(snapshot.waiting == 1 && snapshot.paused == nil, "\(snapshot)")
            let overview = try readInto(JobOverview.self, try await H.curl(u, "/api/v2/jobs/overview"))
            #expect(overview.companionAudio?.affected == 1 && overview.companionAudio?.automatic == true)

            // not handed out during playback
            let supports = JobClaim.Can(kinds: [.convertAudio], audio: [.eac3])
            k.playbackRunning = { true }
            #expect(try k.jobClaim(supports: supports, deadline: 600, editor: "u", token: 7, now: Posix.now) == nil)
            k.playbackRunning = { false }
            // two failed attempts, then no longer on its own
            for attempt in 1...2 {
                let g = try #require(try k.jobClaim(supports: supports, deadline: 600, editor: "u", token: 7, now: Posix.now), "attempt \(attempt)")
                let n = try #require(AccessGrant.number(g.id, prefix: "job-"))
                _ = try k.jobReport(n, JobMessage(status: .failure, message: "Self-check"), token: 7, now: Posix.now)
                if attempt == 1 { #expect(await k.companionAudioPlan(now: Posix.now, playback: false, freeSpace: much).0 != nil) }
            }
            #expect(await k.companionAudioPlan(now: Posix.now, playback: false, freeSpace: much).0 == nil)
            #expect(try k.db.withLock { try k.companionAudioStatus() }.failure == 2)
        }
    }

    @Test func prepareAcceptValidity() async throws {
        let name = "Odyssee (2026).iso"
        try await H.withServer(source: { try await Self.discImage($0, name: name) }) { u in
            let dat = try #require(u.ids[name])
            let original = try readInto(File.self, try await H.curl(u, "/api/v2/files/\(dat)"))
            #expect(original.tech.audio.map(\.track) == [0x1100, 0x1101] && original.tech.audio.first?.codec == .dts, "\(original.tech.audio)")
            #expect(Catalog.companionAudioAffected(original.tech).map(\.track) == [0x1100])

            // Create: default companion audio, only the English DTS track, two parts
            let r = try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "convert_audio", "file_id": "\#(dat)"}"#)
            #expect(r.status == 201, "\(String(decoding: r.body, as: UTF8.self))")
            let a = try readInto(Job.self, r)
            let p = try #require(a.parameter)
            #expect(a.target?.container == .mka && a.target?.audio == .eac3 && p["companion_audio"] == .bool(true))
            #expect(p["tracks"] == .list([.whole(0x1100)]))
            let info = try #require(p["track_info"]?.list?.first?.object)
            #expect(info["pid"] == .whole(0x1100) && info["codec"] == .text("dts") && info["language"] == .text("eng"))
            let parts = (p["parts"]?.list ?? []).compactMap { $0.object }
            #expect(parts.count == 2)
            #expect(parts[0]["from"] == .whole(0) && parts[1]["from"] == parts[0]["to"] && parts[1]["start"] == .whole(900_000), "\(parts)")
            #expect(parts[0]["off"]?.whole.map { $0 - (parts[0]["one"]?.whole ?? 0) } == 900_000)
            #expect(parts.allSatisfy { ($0["markers"]?.list?.count ?? 0) >= 1 })
            #expect(p["source"]?.object?["playlist"] == .text("00800.mpls") && p["duration"]?.number == 18)
            // same job: the same one
            let again = try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "convert_audio", "file_id": "\#(dat)"}"#)
            #expect(try again.status == 200 && readInto(Job.self, again).id == a.id)
            // explicitly the old copy: no companion audio
            let copy = try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "convert_audio", "file_id": "\#(dat)", "target": {"audio": "eac3"}, "parameter": {"copy": true}}"#)
            #expect(try copy.status == 201 && readInto(Job.self, copy).parameter?["companion_audio"] == nil && readInto(Job.self, copy).target?.container == .mkv)

            // Claim, and the result as a reference (like the converter with a mount)
            let (_, converter) = try u.services.access.create(name: "Converter", permissions: [.convert], now: Posix.now)
            let fetched = try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"audio": ["eac3"], "kinds": ["convert_audio"]}}"#, token: converter)
            #expect(try fetched.status == 200 && readInto(Job.self, fetched).id == a.id)
            let mka = "Odyssee (2026).p800.eac3.mka"
            let e = Process()
            e.executableURL = URL(fileURLWithPath: ffmpeg!)
            e.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=500:sample_rate=48000:duration=18",
                           "-af", "pan=5.1(side)|FL=c0|FR=c0|FC=c0|LFE=c0|SL=c0|SR=c0", "-c:a", "eac3", "-b:a", "640k",
                           "-metadata:s:a:0", "language=eng", "-f", "matroska", u.base + "/source/" + mka + ".part"]
            try await e.runLet()
            #expect(e.terminationStatus == 0)
            let path = "/api/v2/jobs/\(a.id)"
            #expect(try await sendMessage(u, "PUT", path + "/result", #"{"path": "Odyssee (2026).p800.eac3.mkv"}"#, token: converter).status == 400)
            let on = try await sendMessage(u, "PUT", path + "/result", #"{"path": "\#(mka)", "check": {"passed": true, "positions": 9}}"#, token: converter)
            #expect(on.status == 201, "\(String(decoding: on.body, as: UTF8.self))")
            let audio = try readInto(File.self, on)
            #expect(audio.id == "dat-1000000001" && audio.role == .companionAudio && audio.derivedFrom == dat && audio.kind == .mka && audio.origin == .converter)
            #expect(audio.locations.first?.path == mka && audio.tech.audio.first?.track == 20001 && audio.tech.container == .mka)
            #expect(try await sendMessage(u, "PUT", path + "/progress", #"{"status": "done", "message_code": "companion_audio_checked"}"#, token: converter).status == 200)
            let done = try readInto(Job.self, try await H.curl(u, "/api/v2/jobs/\(a.id)"))
            #expect(done.status == .done && done.resultFileId == audio.id && done.result?.check?["positions"] == .whole(9), "\(done)")

            // The variant carries the track from 20001; no additional variant; stream of the audio file
            func tracks() async throws -> [AudioTrack] { try readInto(File.self, try await H.curl(u, "/api/v2/files/\(dat)")).tech.audio }
            let s = try await tracks()
            #expect(s.map(\.track) == [0x1100, 0x1101, 20001], "\(s)")
            #expect(s.last?.fileId == audio.id && s.last?.derivedFrom == 0x1100 && s.last?.language == "eng" && s.last?.codec == .eac3)
            #expect(s.last?.label?.contains("companion audio") == true)
            let title = original.titleId
            #expect(try readInto(Listing<File>.self, try await H.curl(u, "/api/v2/titles/\(title)/variants")).items.map(\.id) == [dat])
            let start = try await H.curl(u, "/api/v2/files/\(audio.id)/stream", ["-r", "0-3"])
            #expect(start.status == 206 && start.body == [0x1A, 0x45, 0xDF, 0xA3])
            #expect(try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "convert_audio", "file_id": "\#(dat)"}"#).status == 400)

            // Negotiate: with audio_limited [dts] the companion audio track via range instead of DTS; without the restriction DTS;
            // without DTS the companion audio track instead of audio_not_playable
            func offer(_ fk: String) async throws -> Offer? {
                let r = try await sendMessage(u, "POST", "/api/v2/playback/negotiate", #"{"title_id": "\#(title)", "capabilities": \#(fk)}"#)
                #expect(r.status == 200, "\(String(decoding: r.body, as: UTF8.self))")
                return try readInto(NegotiateResponse.self, r).offers.first
            }
            let withRestriction = try #require(try await offer(#"{"container": ["m2ts"], "video": ["h264"], "audio": ["eac3", "ac3", "dts"], "audio_limited": ["dts"]}"#))
            #expect((withRestriction.audio ?? []).map(\.track) == [20001, 0x1101], "\(withRestriction.audio)")
            let b = try #require(withRestriction.audio?.first)
            #expect(b.fileId == audio.id && b.url?.hasPrefix("/api/v2/files/\(audio.id)/stream?access=") == true && b.codec == .eac3)
            #expect(try await H.curl(u, b.url!, ["-r", "0-3"], register: false).status == 206)
            let full = try #require(try await offer(#"{"container": ["m2ts"], "video": ["h264"], "audio": ["eac3", "ac3", "dts"]}"#))
            #expect((full.audio ?? []).map(\.track) == [0x1100, 0x1101] && full.suitability == .full, "\(full.audio)")
            let withoutDTS = try #require(try await offer(#"{"container": ["m2ts"], "video": ["h264"], "audio": ["eac3", "ac3"]}"#))
            #expect((withoutDTS.audio ?? []).map(\.track) == [20001, 0x1101] && withoutDTS.suitability == .full, "\(withoutDTS)")
            // HLS: rendition a20001 in group ec-3, segments from the audio file
            let hls = try #require(try await offer(#"{"container": ["hls"], "video": ["h264"], "audio": ["eac3", "ac3"]}"#))
            #expect(hls.kind == .remux && (hls.audio ?? []).contains { $0.track == 20001 && $0.url == nil }, "\(hls)")
            let master = String(decoding: try await H.curl(u, "/api/v2/files/\(dat)/hls/master.m3u8").body, as: UTF8.self)
            #expect(master.contains("URI=\"a20001.m3u8") && master.contains("LANGUAGE=\"en\""), "\(master)")
            #expect(try await H.curl(u, "/api/v2/files/\(dat)/hls/a20001-init.mp4").status == 200)
            let list = String(decoding: try await H.curl(u, "/api/v2/files/\(dat)/hls/a20001.m3u8").body, as: UTF8.self)
            let count = list.split(separator: "\n").filter { $0.hasPrefix("a20001-") }.count
            #expect(count >= 2, "\(list)")
            var frame = 0
            for n in 0..<count {
                let seg = try await H.curl(u, "/api/v2/files/\(dat)/hls/a20001-\(n).m4s")
                #expect(seg.status == 200)
                // payload of the mdat box
                let k = seg.body
                if let m = (4..<max(4, k.count - 4)).first(where: { k[$0] == 0x6D && k[$0 + 1] == 0x64 && k[$0 + 2] == 0x61 && k[$0 + 3] == 0x74 }) {
                    let size = Int(k[m - 4]) << 24 | Int(k[m - 3]) << 16 | Int(k[m - 2]) << 8 | Int(k[m - 1])
                    frame += (size - 8) / 2560
                }
            }
            // each frame of the audio file exactly once (2560 bytes each, a little header per segment)
            let counter = Process(), off = Pipe()
            counter.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
            counter.arguments = ["-v", "error", "-count_packets", "-show_entries", "stream=nb_read_packets", "-of", "csv=p=0", u.base + "/source/" + mka]
            counter.standardOutput = off
            try counter.run()
            await counter.finished()
            let expected = Int(String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            #expect(frame == expected, "\(frame) of \(String(describing: expected))")

            // New ingest: no new title, track stays
            let n = try await u.services.catalog.ingest(Catalog.sources(off: [u.base + "/source"]))
            #expect(n.titleNew == 0 && n.titleRemoved == 0)
            #expect(try await tracks().map(\.track).contains(20001))
            #expect(try u.services.catalog.companionAudioOrphaned().isEmpty)

            // Original changed: the track goes away, the audio file stays and is orphaned
            let iso = u.base + "/source/" + name
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: iso)
            _ = try await u.services.catalog.ingest(Catalog.sources(off: [u.base + "/source"]))
            #expect(try await !tracks().map(\.track).contains(20001))
            let v = try u.services.catalog.companionAudioOrphaned()
            #expect(v.map(\.path) == [mka] && v.first?.reason == "original_changed", "\(v)")
            #expect(FileManager.default.fileExists(atPath: u.base + "/source/" + mka))
            // ... and appears in the source's findings, with suggestion keep
            let source = try #require(u.services.catalog.sources.first)
            let report = try u.services.catalog.findings(source)
            #expect(report.companionAudioOrphaned == 1 && report.sidecarOrphaned == 0, "\(report)")
            let finding = try #require(report.findings.first { $0.reason == "companion_audio_orphaned" })
            #expect(finding.path == mka && finding.suggestion == "keep" && finding.suggestionCode == "finding_companion_audio_orphaned" && (finding.size ?? 0) > 0)
            // creating it again works
            #expect(try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "convert_audio", "file_id": "\#(dat)"}"#).status == 201)
        }
    }
}
