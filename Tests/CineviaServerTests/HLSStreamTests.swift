import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")

/// HLS remux from TS and M2TS (offen.md 43): the same test movie as in `HLSTests`, as a transport stream.
/// Read in full (exact boundaries) and with the estimate by bytes (keyframe on fetch).
@Suite("HLS remux from TS and M2TS", .enabled(if: ffmpeg != nil), .timeLimit(.minutes(3)))
struct HLSStreamTests {
    static func stream(_ folder: String, m2ts: Bool) async throws -> String {
        let path = folder + (m2ts ? "/Test Movie (2024).m2ts" : "/Test Movie (2024).ts")
        try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24000/1001", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                         "-t", "20", "-map", "0", "-map", "1", "-map", "1", "-map", "1", "-c:v", "libx264", "-g", "48", "-bf", "3", "-pix_fmt", "yuv420p",
                         "-c:a:0", "ac3", "-c:a:1", "eac3", "-ac:a:1", "6", "-c:a:2", "aac", "-af", "atrim=end_sample=959744",
                         "-metadata:s:a:0", "language=ger", "-metadata:s:a:1", "language=eng", "-metadata:s:a:2", "language=fra",
                         "-f", "mpegts"] + (m2ts ? ["-mpegts_m2ts_mode", "1"] : []) + [path])
        return path
    }

    static func count(_ i: HLS.Index, _ prefix: String, _ l: any RangeReader, _ o: String) async throws -> Int {
        var b = try HLS.initSegment(i, prefix)
        for n in i.sections.indices { b += try await HLS.segment(i, prefix, n, l) }
        let p = o + "/\(prefix).mp4"
        try Data(b).write(to: URL(fileURLWithPath: p))
        let pr = Process(), off = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-count_frames", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", p]
        pr.standardOutput = off
        try pr.run()
        await pr.finished()
        let text = String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Int(text.split(whereSeparator: { $0 == "," || $0.isNewline }).first ?? "") ?? -1
    }

    @Test(arguments: [(false, false), (true, false), (true, true)])
    func allImagesAndFrame(_ m2ts: Bool, _ estimated: Bool) async throws {
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let l = try LocalFile(path: try await Self.stream(o, m2ts: m2ts))
        let i = try await HLS.tsIndex(l, wholeTo: estimated ? 0 : HLS.wholeTo)
        #expect(i.ts != nil && i.videoCodecs.hasPrefix("avc1.64"))
        // In M2TS mode ffmpeg writes AAC as stream_type 0x06 without a descriptor; the reader does not recognize that
        #expect(i.audio.map(\.codecs) == (m2ts ? ["ac-3", "ec-3"] : ["ac-3", "ec-3", "mp4a.40.2"]))
        let pids = i.audio.map(\.track.number)
        if estimated {
            #expect(i.sections.count == 3)
        } else {
            // keyframe every 48 frames: boundaries at 0, 6.006, 12.012, 18.018 s
            #expect(i.sections.map { i.ns($0.start) / 1_000_000 } == [0, 6006, 12012, 18018])
        }
        #expect(try await Self.count(i, "v", l, o) == 480)
        #expect(try await Self.count(i, "a\(pids[0])", l, o) == 625)
        #expect(try await Self.count(i, "a\(pids[1])", l, o) == 625)
        if !m2ts { #expect((938...940).contains(try await Self.count(i, "a\(pids[2])", l, o))) }
        let master = HLS.master(i, File(id: "dat-1", titleId: "tit-1", kind: .m2ts, role: .original, locations: [],
                                         tech: Tech(container: .m2ts)), access: nil)
        #expect(master.contains("a\(pids[0]).m3u8") && master.contains("CODECS=\"avc1.64"))
    }

    /// Like the mux of a UHD disc: null packets raise the data rate, and every audio packet comes `lag` bytes after the
    /// video of the same time.
    static func lateAudio(_ path: String, factor: Int, lag: Int) throws -> String {
        let b = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        let null: [UInt8] = [0, 0, 0, 0, 0x47, 0x1F, 0xFF, 0x10] + [UInt8](repeating: 0xFF, count: 184)
        let audio = 0x1100...0x111F     // PIDs of ffmpeg in M2TS mode, as on Blu-ray
        var off: [UInt8] = [], waiting: [(due: Int, packet: ArraySlice<UInt8>)] = [], next = 0
        off.reserveCapacity(b.count * (factor + 1) + lag)
        for p in stride(from: 0, to: b.count - 191, by: 192) {
            let packet = b[p..<(p + 192)]
            if audio.contains(Int(packet[p + 5] & 0x1F) << 8 | Int(packet[p + 6])) { waiting.append((off.count + lag, packet)) } else { off += packet }
            for _ in 0..<factor { off += null }
            while next < waiting.count, waiting[next].due <= off.count { off += waiting[next].packet; next += 1 }
        }
        for w in waiting[next...] { off += w.packet }
        let target = path.replacing(".m2ts", with: " late.m2ts")
        try Data(off).write(to: URL(fileURLWithPath: target))
        return target
    }

    /// Event Horizon UHD, 27.12.2026: audio lay further behind the video than the read margin, so about 0.46 s of
    /// audio was missing at the end of nearly every segment and the sound was out of sync. No frame may be missing.
    @Test(arguments: [false, true]) func audioFarBehindTheVideoIsComplete(_ estimated: Bool) async throws {
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let source = try await Self.stream(o, m2ts: true)
        let size = Int(try LocalFile(path: source).size)
        // about 60 MB for 20 s: 6 MiB of lag are then about two seconds
        let l = try LocalFile(path: try Self.lateAudio(source, factor: max(1, 60_000_000 / size), lag: 6 << 20))
        let i = try await HLS.tsIndex(l, wholeTo: estimated ? 0 : HLS.wholeTo)
        #expect(i.sections.count >= 3)
        #expect(i.audio.map(\.codecs) == ["ac-3", "ec-3"])
        #expect(try await Self.count(i, "v", l, o) == 480)
        for t in i.audio { #expect(try await Self.count(i, "a\(t.track.number)", l, o) == 625, "track \(t.track.number)") }
    }

    @Test func possibleForM2TS() {
        let d = File(id: "dat-1", titleId: "tit-1", kind: .m2ts, role: .original, locations: [],
                      tech: Tech(container: .m2ts, video: .init(codec: .h264, width: 1920, height: 1080),
                                       audio: [AudioTrack(track: 4352, codec: .ac3)]))
        #expect(HLS.possible(d))
    }

    /// Real streams: app test data, test media and whatever `HLS_STROEME` names (separated by `:`, for example
    /// a Blu-ray clip from the Pi via `/content`, truncated is fine too).
    static let real: [String] = {
        let app = FileManager.default.homeDirectoryForCurrentUser.path + "/Projekte/filmhort-app/Testdaten"
        let media = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../check/test-media").standardized.path
        var r = ["h264_ac3.m2ts", "h264_ac3_dvb.ts", "hevc10_hdr10_ac3_eac3.m2ts"].map { app + "/" + $0 }
            + ["h264-1080p23976-sdr-m2ts.m2ts", "h264-1080i2997-pulldown-m2ts.m2ts"].map { media + "/" + $0 }
        r += (ProcessInfo.processInfo.environment["HLS_STROEME"] ?? "").split(separator: ":").map(String.init)
        return r.filter { FileManager.default.fileExists(atPath: $0) }
    }()

    /// Packets per PID according to ffprobe (without decoding).
    static func packets(_ path: String) async throws -> [Int: Int] {
        let pr = Process(), off = Pipe()
        pr.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
        pr.arguments = ["-v", "error", "-count_packets", "-show_entries", "stream=id,nb_read_packets", "-of", "csv=p=0", path]
        pr.standardOutput = off
        try pr.run()
        await pr.finished()
        var r: [Int: Int] = [:]
        for z in String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n") {
            let t = z.split(separator: ",")
            if t.count >= 2, let id = Int(t[0].dropFirst(2), radix: 16), let n = Int(t[1]) { r[id] = n }
        }
        return r
    }

    @Test(.enabled(if: !real.isEmpty), arguments: real)
    func realStream(_ path: String) async throws {
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let l = try LocalFile(path: path)
        let expected = try await Self.packets(path)
        for estimated in [false, true] where !estimated || l.size > 20 << 20 || path.contains("test-media") {
            let i = try await HLS.tsIndex(l, wholeTo: estimated ? 0 : HLS.wholeTo)
            let name = (path as NSString).lastPathComponent + (estimated ? " (estimated)" : "")
            let v = try await Self.count(i, "v", l, o)
            let vs = expected[Int(i.video.number)] ?? -1
            #expect(abs(v - vs) <= 2, "\(name): \(v) frames, source \(vs)")
            for t in i.audio {
                let n = try await Self.count(i, "a\(t.track.number)", l, o)
                let s = expected[Int(t.track.number)] ?? -1
                // audio before the first keyframe is dropped (at most half a second)
                #expect(n <= s + 2 && n >= s - 20, "\(name) track \(t.track.number) \(t.codecs): \(n) frames, source \(s)")

            }
        }
    }
}
