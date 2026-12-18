import CineviaMCP
import CineviaProtocol
import Foundation
import SocketHTTP
import Testing
@testable import cinevia_converter

private let ffmpeg = Subprocess.search("ffmpeg")
private let ffprobe = Subprocess.search("ffprobe")
private let x264 = ffmpeg.map(Tools.hasX264) ?? false

/// A 2048-byte pack (MPEG-2) with one PES; `substream` for private stream 1 (0x20+n subtitles, 0x80+n AC-3).
func pack(_ id: UInt8, pts: Int64?, substream: UInt8? = nil, fillLevel: UInt8 = 0x55) -> [UInt8] {
    var p: [UInt8] = [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 0x01, 0x89, 0xC3, 0xF8]
    var pes: [UInt8] = [0x81, pts == nil ? 0 : 0x80, pts == nil ? 0 : 5]
    if let pts {
        pes += [0x21 | UInt8((pts >> 29) & 0x0E), UInt8((pts >> 22) & 0xFF), UInt8((pts >> 14) & 0xFE) | 1,
                UInt8((pts >> 7) & 0xFF), UInt8((pts << 1) & 0xFE) | 1]
    }
    if let substream { pes.append(substream) }
    let length = 2048 - p.count - 6
    pes += [UInt8](repeating: fillLevel, count: length - pes.count)
    p += [0, 0, 1, id, UInt8(length >> 8), UInt8(length & 0xFF)] + pes
    return p
}

@Suite("Converter: convert_video", .serialized, .timeLimit(.minutes(5)))
struct VideoConversionTests {
    static func job(_ parameter: [String: JSONValue], id: String = "job-1") -> Job {
        Job(id: id, kind: .convertVideo, status: .running, titleId: "tit-1", fileId: "dat-1",
                target: ConversionTarget(container: .mkv, video: .h264), parameter: parameter, createdAt: "2026-11-09T12:00:00Z")
    }

    static func sections(_ a: [(Int, Int, Double)]) -> JSONValue {
        .list(a.map { .object(["from": .whole($0.0), "to": .whole($0.1), "start": .number($0.2)]) })
    }

    // MARK: Units

    @Test func plan() throws {
        var p: [String: JSONValue] = ["sections": Self.sections([(0, 2048, 0), (2048, 4096, 300), (4096, 6144, 600)]), "duration": .number(800),
                                     "audio": .list([.object(["stream": .whole(0x80), "codec": .text("ac3"), "language": .text("deu")]),
                                                    .object(["stream": .whole(0xA0), "codec": .text("pcm")])]),
                                     "subtitles": .list([.object(["stream": .whole(0x21), "language": .text("eng"), "forced": .bool(true)])]),
                                     "norm": .text("ntsc"), "image": .text("soft_pulldown")]
        var plan = try VideoConversion.Plan(Self.job(p))
        #expect(plan.target == 800 && plan.crf == 18 && plan.height == 480)
        #expect(plan.tooCompute.map(\.number) == [0, 1, 2] && plan.tooCompute.allSatisfy { $0.length == nil })
        #expect(plan.subtitles == [.init(stream: 0x21, codec: "", language: "eng", forced: true)])
        p["only_seconds"] = .whole(400)
        plan = try VideoConversion.Plan(Self.job(p))
        #expect(plan.tooCompute.map(\.number) == [0, 1] && plan.tooCompute.last?.length == 100)

        let args = VideoConversion.sectionArguments(plan, input: "e.vob", output: "a.mkv", length: 100, image: .none)
        let text = args.joined(separator: " ")
        #expect(text.contains("-map 0:v:0 -map 0:i:0x80 -map 0:i:0xa0"))
        #expect(text.contains("-c:v libx264 -profile:v high") && text.contains("-vf fps=24000/1001,setfield=prog"))
        // copied audio with setts (timestamps straightened), FLAC without; without a cut -t
        #expect(text.contains("-c:a:0 copy -bsf:a:0 setts=ts=if(eq(PTS\\,NEXT_PTS)\\,PTS-DURATION\\,PTS) -c:a:1 flac -t 100.000") && args.last == "a.mkv", "\(text)")
        let withCut = VideoConversion.sectionArguments(plan, input: "e.vob", output: "a.mkv", length: 100, image: .none,
                                                            cut: (from: 1.2, to: 301.2), audioTimes: false).joined(separator: " ")
        #expect(withCut.contains("-copyts") && withCut.contains("-ss 1.200000 -copypriorss 0 -to 301.200000")
                && !withCut.contains("-t 100") && !withCut.contains("setts"), "\(withCut)")
        p["image"] = .text("interlaced")
        let z = VideoConversion.sectionArguments(try VideoConversion.Plan(Self.job(p)), input: "e", output: "a", length: nil, image: .deinterlace)
        #expect(z.joined(separator: " ").contains("bwdif=mode=send_frame:deint=interlaced,setfield=prog") && !z.contains("-t"))

        #expect(throws: ServiceError.self) { try VideoConversion.Plan(Self.job(["duration": .number(10)])) }
    }

    @Test func packsRead() {
        let v = VideoConversion.packRead(pack(0xE0, pts: 0x1_2345_6789))
        #expect(v?.pts == 0x1_2345_6789 && v?.subtitles == nil)
        #expect(VideoConversion.packRead(pack(0xBD, pts: 9000, substream: 0x23))?.subtitles == 0x23)
        #expect(VideoConversion.packRead(pack(0xBD, pts: 9000, substream: 0x80))?.subtitles == nil)
        let without = VideoConversion.packRead(pack(0xBD, pts: nil, substream: 0x21))
        #expect(without?.pts == nil && without?.subtitles == 0x21)
        #expect(VideoConversion.packRead([UInt8](repeating: 0, count: 2048)) == nil)
    }

    /// Subtitle packs extracted per substream, points in time only for packs with PTS (start of a picture);
    /// ffmpeg reads the `.idx`/`.sub` built from them with the correct times.
    @Test func subtitleParse() async throws {
        try await ServiceTests.withFolder { v in
            let vob = v + "/t.vob"
            let packs = [pack(0xE0, pts: 9000), pack(0xBD, pts: 9500, substream: 0x80), pack(0xBD, pts: 99000, substream: 0x21),
                         pack(0xBD, pts: nil, substream: 0x21, fillLevel: 0x66), pack(0xBD, pts: 189_000, substream: 0x22),
                         pack(0xBD, pts: 279_000, substream: 0x21)]
            try Data(packs.flatMap { $0 }).write(to: URL(fileURLWithPath: vob))
            let z = try VideoConversion.parse(vob, folder: v)
            #expect(z.zeroPoint == 9000)
            #expect(z.streams[0x21]?.items == [[0, 99000], [4096, 279_000]] && z.streams[0x22]?.items == [[0, 189_000]])
            let sub = try Data(contentsOf: URL(fileURLWithPath: v + "/sub-33.sub"))
            #expect(sub.count == 3 * 2048 && Array(sub[2048..<4096]) == packs[3])

            var plan = try VideoConversion.Plan(Self.job(["sections": Self.sections([(0, 12288, 0)]), "duration": .number(10)]))
            plan.colorTable = (0..<16).map { _ in "ffffff" }
            let idx = VideoConversion.idx(plan, stream: 0x21, language: "eng", items: [(0, 1.0), (4096, 3.0)])
            #expect(idx.contains("id: en, index: 1\n") && idx.contains("palette: ffffff, ") && idx.contains("timestamp: 00:00:03:000, filepos: 000001000"))
            guard let ffprobe else { return }
            try idx.write(toFile: v + "/sub-33.idx", atomically: true, encoding: .utf8)
            let e = try await Subprocess(ffprobe, ["-v", "error", "-show_entries", "packet=pts_time", "-of", "csv=p=0", v + "/sub-33.idx"]).run()
            #expect(String(decoding: e.stdout, as: UTF8.self).split(separator: "\n") == ["1.000000", "3.000000"], "\(e.errorText)")
        }
    }

    @Test func chapterAndTime() {
        #expect(VideoConversion.timestamp(3725.5) == "01:02:05:500")
        let k = VideoConversion.chapterFile([0, 100, 250], to: 200)
        #expect(k == ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=100000\ntitle=Chapter 1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=100000\nEND=200000\ntitle=Chapter 2\n")
    }

    // MARK: Self-check

    /// Read framecrc output; 0.24 s gap in the video and a duplicate audio timestamp at the seam at 4 s,
    /// one audio frame too close at 0.6 s (source, hint only).
    @Test func selfCheckUnits() {
        var z = ["#tb 0: 1/1000", "#media_type 0: video", "#codec_id 0: h264", "#tb 1: 1/1000", "#media_type 1: audio", "#codec_id 1: ac3"]
        for k in 0..<200 { z.append("0, \(k * 40), \(k * 40 + (k >= 100 ? 240 : 0)), 40, 1000, 0x1") }
        var t = 0
        for k in 0..<250 {
            z.append("1, \(t), \(t), 32, 384, 0x2")
            t += k == 124 ? 0 : (k == 20 ? 16 : 32)
        }
        let streams = SelfCheck.readFile(Data(z.joined(separator: "\n").utf8))
        #expect(streams.map(\.video) == [true, false] && streams.map(\.packets.count) == [200, 250])
        #expect(streams[0].packets[1] == SelfCheck.Packet(pts: 0.04, duration: 0.04))
        let r = SelfCheck.check(streams, expected: 8, seams: [4])
        #expect(r.images == 200 && abs(r.duration - 8.24) < 1e-9)
        #expect(r.findings.map(\.kind) == ["duration", "gap", "duplicate"], "\(r.findings.map(\.text))")
        #expect(r.findings[1].seam == 1 && r.findings[1].track == "video" && abs((r.findings[1].value ?? 0) - 0.28) < 1e-9)
        #expect(r.findings[2].track == "audio 1" && r.findings[2].seam == 1, "\(r.findings[2])")
        #expect(r.hints.count == 1 && r.hints[0].contains("too dense"), "\(r.hints)")
        // without a gap: 200 frames in 8 s, no findings; 3 frames short with one seam is too many
        let good = SelfCheck.readFile(Data((z.prefix(6) + (0..<200).map { "0, \($0 * 40), \($0 * 40), 40, 1000, 0x1" }).joined(separator: "\n").utf8))
        #expect(SelfCheck.check(good, expected: 8, seams: [4]).findings.isEmpty)
        #expect(SelfCheck.check(good, expected: 8.12, seams: [4]).findings.map(\.kind) == ["duration", "images"])
        let m = SelfCheck.message(r.findings)
        #expect(m.code == "result_inconsistent" && m.text.hasPrefix("Self-check of the result: 3 findings: duration 8.240 s instead of 8.000 s"), "\(m.text)")
        #expect(m.values["details"]?.list?.count == 3)
        // hard telecine: at the seam up to one field (16.7 ms) only a hint, beyond that a finding; audio unaffected
        func telecine(_ offset: Int) -> [SelfCheck.MediaStream] {
            SelfCheck.readFile(Data((z.prefix(3) + (0..<240).map { k in let p = k * 42 + (k >= 120 ? offset : 0); return "0, \(p), \(p), 42, 1000, 0x1" })
                .joined(separator: "\n").utf8))
        }
        let half = SelfCheck.fieldNTSC
        // 23.976 frames/s, rounded to ms in Matroska (median 42 ms): 240 frames in 10.01 s, no seam
        let ntsc = SelfCheck.readFile(Data((z.prefix(3) + (0..<240).map { k in
            let p = Int((Double(k) * 1001 / 24).rounded()); return "0, \(p), \(p), 42, 1000, 0x1" }).joined(separator: "\n").utf8))
        #expect(abs(SelfCheck.step(ntsc[0].packets) - 0.042) < 1e-9 && SelfCheck.frameDuration(ntsc[0].packets) == 1001.0 / 24000)
        let n = SelfCheck.check(ntsc, expected: 10.01, seams: [])
        #expect(n.findings.isEmpty && n.images == 240, "\(n.findings.map(\.text))")
        #expect(SelfCheck.check(ntsc, expected: 10.0, seams: []).findings.isEmpty)
        #expect(SelfCheck.frameDuration(good[0].packets) == 0.04)
        let eight = SelfCheck.check(telecine(8), expected: 10.088, seams: [5.04], imageSeam: half)
        #expect(eight.findings.isEmpty && eight.hints.first?.hasPrefix("Telecine: seam 1") == true, "\(eight)")
        #expect(SelfCheck.check(telecine(8), expected: 10.088, seams: [5.04]).findings.map(\.kind) == ["gap"])
        #expect(SelfCheck.check(telecine(-8), expected: 10.072, seams: [5.04], imageSeam: half).findings.isEmpty)
        #expect(SelfCheck.check(telecine(20), expected: 10.1, seams: [5.04], imageSeam: half).findings.map(\.kind) == ["gap"])
    }

    /// Two sections of 4 s each, joined as before server session 16 with the file length (4.24 s) as the
    /// distance: the self-check finds the duration, the frame count matches, a gap in video and audio at
    /// seam 1. With the correct distance nothing.
    @Test(.enabled(if: x264))
    func selfCheckBrokenSeam() async throws {
        try await ServiceTests.withFolder { v in
            for k in 0..<2 {
                let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=25", "-f", "lavfi",
                                                         "-i", "sine=frequency=\(440 + 220 * k):sample_rate=48000", "-t", "4", "-c:v", "libx264", "-preset", "veryfast",
                                                         "-c:a", "ac3", "-af", "atrim=end_sample=191744", "-f", "matroska", v + "/part-\(k).mkv"]).run()
                #expect(e.status == 0, "\(e.errorText)")
            }
            for (name, distance) in [("good", 4.0), ("broken", 4.24)] {
                try "ffconcat version 1.0\nfile 'part-0.mkv'\nduration \(distance)\nfile 'part-1.mkv'\nduration 4\n"
                    .write(toFile: v + "/list.txt", atomically: true, encoding: .utf8)
                let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", v + "/list.txt", "-c", "copy",
                                                         "-f", "matroska", v + "/\(name).mkv"]).run()
                #expect(e.status == 0, "\(e.errorText)")
            }
            let good = try await SelfCheck.run(ffmpeg: ffmpeg!, path: v + "/good.mkv", expected: 8, seams: [4], folder: v)
            #expect(good.findings.isEmpty && good.images == 200, "\(good)")
            let r = try await SelfCheck.run(ffmpeg: ffmpeg!, path: v + "/broken.mkv", expected: 8, seams: [4.24], folder: v)
            #expect(r.findings.contains { $0.kind == "duration" }, "\(r.findings.map(\.text))")
            #expect(r.findings.contains { $0.kind == "gap" && $0.track == "video" && $0.seam == 1 }, "\(r.findings.map(\.text))")
            #expect(r.findings.contains { $0.kind == "gap" && $0.track == "audio 1" && $0.seam == 1 }, "\(r.findings.map(\.text))")
            #expect(!FileManager.default.fileExists(atPath: v + "/packets.framecrc"))
        }
    }

    // MARK: Flow against the dummy

    /// 8 s MPEG-2 with AC-3 as a DVD program stream, in two sections (boundary at a pack).
    /// Audio in the test sources is 256 samples (AC-3 encoder priming) shorter than the video (`atrim`): otherwise
    /// ffmpeg 9.1 pads one more frame at the end, which gave duplicate audio timestamps at the seams (server session 78).
    static func dvdStream(_ target: String) async throws -> (Data, [(Int, Int, Double)]) {
        let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25", "-f", "lavfi",
                                                 "-i", "sine=frequency=440:sample_rate=48000", "-t", "8", "-c:v", "mpeg2video", "-g", "12", "-b:v", "3M",
                                                 "-aspect", "16:9", "-c:a", "ac3", "-af", "atrim=end_sample=383744", "-f", "dvd", target]).run()
        #expect(e.status == 0, "\(e.errorText)")
        let d = try Data(contentsOf: URL(fileURLWithPath: target))
        let middle = d.count / 2 / 2048 * 2048
        return (d, [(0, middle, 0), (middle, d.count, 4)])
    }

    /// Two program streams of 4 s each in a row: the second cell has its own time zero point
    /// (the PTS jumps back by 4 s). Sections at three quarters; the jump lies in the first one.
    static func dvdStreamWithJump(_ folder: String) async throws -> (Data, [(Int, Int, Double)]) {
        var d = Data()
        for k in 0..<2 {
            let target = folder + "/cell-\(k).vob"
            let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25", "-f", "lavfi",
                                                     "-i", "sine=frequency=\(440 + 220 * k):sample_rate=48000", "-t", "4", "-c:v", "mpeg2video", "-g", "12",
                                                     "-b:v", "3M", "-aspect", "16:9", "-c:a", "ac3", "-af", "atrim=end_sample=191744", "-f", "dvd", target]).run()
            #expect(e.status == 0, "\(e.errorText)")
            d += try Data(contentsOf: URL(fileURLWithPath: target))
        }
        let part = d.count * 3 / 4 / 2048 * 2048
        return (d, [(0, part, 0), (part, d.count, 6)])
    }

    /// Without smoothing the video PTS jumps back; afterwards it keeps rising across the jump, and the
    /// first frame PTS of the second cell lies one frame duration (40 ms) after the last one of the first.
    @Test(.enabled(if: ffmpeg != nil))
    func timelineOverCells() async throws {
        try await ServiceTests.withFolder { v in
            let (data, _) = try await Self.dvdStreamWithJump(v)
            try data.write(to: URL(fileURLWithPath: v + "/title.vob"))
            func videoPTS() throws -> [Int64] {
                let b = [UInt8](try Data(contentsOf: URL(fileURLWithPath: v + "/title.vob")))
                return (0..<(b.count / 2048)).compactMap { VideoConversion.videoPTS(Array(b[($0 * 2048)..<($0 * 2048 + 2048)])) }
            }
            let before = try videoPTS()
            #expect(zip(before, before.dropFirst()).contains { $1 < $0 - 90_000 })
            let s = try VideoConversion.timelineSmooth(v + "/title.vob")
            #expect(s.count == 1 && (s.first?.offset ?? 0) > 3 * 90_000, "\(s)")
            let after = try videoPTS()
            #expect(!zip(after, after.dropFirst()).contains { $1 < $0 - 90_000 || $1 > $0 + 90_000 }, "\(after)")
            // a second smoothing finds nothing more, the file stays the same
            let once = try Data(contentsOf: URL(fileURLWithPath: v + "/title.vob"))
            #expect(try VideoConversion.timelineSmooth(v + "/title.vob").isEmpty)
            #expect(try Data(contentsOf: URL(fileURLWithPath: v + "/title.vob")) == once && once.count == data.count)
            // ffmpeg reads the smoothed file with 200 frames without a jump
            let p = try await Subprocess(ffprobe!, ["-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts_time", "-of", "csv=p=0",
                                                      v + "/title.vob"]).run()
            let times = String(decoding: p.stdout, as: UTF8.self).split(separator: "\n").compactMap { Double($0) }.sorted()
            #expect(times.count == 200 && zip(times, times.dropFirst()).allSatisfy { abs($1 - $0 - 0.04) < 0.002 }, "\(times.count)")
        }
    }

    /// Whole job across the cell with its own zero point: cut at the timestamp instead of at the byte,
    /// 200 frames without a gap, 8 s.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func convertOverTimeJump() async throws {
        try await ServiceTests.withFolder { v in
            let (data, fromPoint) = try await Self.dvdStreamWithJump(v)
            let x = Dummy(job: Self.videoJob(fromPoint), file: ServiceTests.file("Movies/Film (2020).img", size: Int64(data.count)), original: Data())
            x.titleStream = data
            let lines = Watchlist()
            try await ServiceTests.withServer(x) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil, x264: true))
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            #expect(x.messages.last?.status == .done, "\(x.messages)")
            let texts = x.messages.compactMap(\.message) + lines.all
            #expect(texts.contains { $0.contains("1 time jump carried over") } && !texts.contains { $0.contains("cut at byte") }, "\(texts)")
            try #require(x.uploaded).write(to: URL(fileURLWithPath: v + "/uploaded.mkv"))
            let seams = try await Self.seams(v + "/uploaded.mkv")
            #expect(seams.images == 200 && seams.suspicious.isEmpty, "\(seams)")
            let f = try await Subprocess(ffprobe!, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", v + "/uploaded.mkv"]).run()
            #expect(abs((Double(String(decoding: f.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) - 8) < 0.1)
        }
    }

    /// Frames and anomalies at the seams (like the seam script in the check tools): packet distances
    /// of video and the first audio track that do not match the duration, and messages while decoding.
    static func seams(_ path: String) async throws -> (images: Int, suspicious: [String]) {
        func packets(_ track: String) async throws -> [(Double, Double)] {
            let e = try await Subprocess(ffprobe!, ["-v", "error", "-select_streams", track, "-show_entries", "packet=pts_time,duration_time",
                                                      "-of", "csv=p=0", path]).run()
            return String(decoding: e.stdout, as: UTF8.self).split(separator: "\n").compactMap { z in
                let t = z.split(separator: ",").compactMap { Double($0) }
                return t.count == 2 ? (t[0], t[1]) : nil
            }.sorted { $0.0 < $1.0 }
        }
        var suspicious: [String] = []
        for (name, track) in [("Video", "v:0"), ("Audio", "a:0")] {
            let p = try await packets(track)
            guard let step = p.map(\.1).sorted().dropFirst(p.count / 2).first else { suspicious.append("\(name): empty"); continue }
            for (a, b) in zip(p, p.dropFirst()) where abs(b.0 - a.0 - step) > 0.002 {
                suspicious.append("\(name) \(a.0) -> \(b.0)")
            }
        }
        let d = try await Subprocess(ffmpeg!, ["-nostdin", "-hide_banner", "-v", "warning", "-i", path, "-map", "0:v:0", "-map", "0:a:0", "-f", "null", "-"]).run()
        // ffmpeg 9.1 warns about discarded DURATION metadata when decoding to null: harmless
        suspicious += d.errorText.split(separator: "\n").filter { !$0.contains("Discarding stream metadata") }.map { "ffmpeg: \($0)" }
        return (try await packets("v:0").count, suspicious)
    }

    static func videoJob(_ sections: [(Int, Int, Double)]) -> Job {
        job(["dvd_title": .whole(2), "sections": Self.sections(sections), "duration": .number(8), "aspect_ratio": .text("16:9"),
                 "image": .text("progressive"), "preset": .text("veryfast"), "crf": .whole(30),
                 "audio": .list([.object(["stream": .whole(0x80), "codec": .text("ac3"), "language": .text("deu")])]),
                 "chapters": .list([.number(0), .number(5)])])
    }

    /// Hard telecine (server session 19): 10 s NTSC film (240 frames, 23.976/s) with baked-in
    /// 3:2 fields as 29.97i (300 frames), flagged as interlaced, in two sections.
    /// Like the DVD script of the check tools with its hard telecine option, but only the program stream.
    static func telecineStream(_ target: String, source: String = "testsrc2=size=720x480:rate=24000/1001",
                              filter: String = "telecine=first_field=top:pattern=23,setfield=tff") async throws -> (Data, [(Int, Int, Double)]) {
        let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", source, "-f", "lavfi",
                                                 "-i", "sine=frequency=440:sample_rate=48000", "-t", "10", "-vf", filter,
                                                 "-c:v", "mpeg2video", "-flags", "+ilme+ildct", "-alternate_scan", "1", "-g", "15", "-b:v", "6M",
                                                 "-aspect", "16:9", "-c:a", "ac3", "-f", "dvd", target]).run()
        #expect(e.status == 0, "\(e.errorText)")
        let d = try Data(contentsOf: URL(fileURLWithPath: target))
        let middle = d.count / 2 / 2048 * 2048
        return (d, [(0, middle, 0), (middle, d.count, 5)])
    }

    @Test func videoFilterFromIdet() {
        func idet(_ tff: Int, _ full: Int, retried: Int, neither: Int) -> String {
            """
            [Parsed_idet_0 @ 0x1] Repeated Fields: Neither:     0 Top:     0 Bottom:     0
            [Parsed_idet_0 @ 0x1] Multi frame detection: TFF:     0 BFF:     0 Progressive:     0 Undetermined:     0
            [Parsed_idet_0 @ 0x2] Repeated Fields: Neither: \(neither) Top: \(retried / 2) Bottom: \(retried - retried / 2)
            [Parsed_idet_0 @ 0x2] Single frame detection: TFF:   268 BFF:    21 Progressive:    11 Undetermined:     0
            [Parsed_idet_0 @ 0x2] Multi frame detection: TFF: \(tff) BFF:     0 Progressive: \(full) Undetermined:     0
            """
        }
        // NTSC hard telecined: all frames "interlaced", 2 of 5 with a repeated field
        let (t, text) = VideoConversion.videoFilter(idet: idet(1500, 0, retried: 600, neither: 900))
        #expect(t == .telecine && text == "idet: 600 of 1500 frames with a repeated field", "\(text)")
        // real interlacing (TV): no repetition
        #expect(VideoConversion.videoFilter(idet: idet(1400, 100, retried: 3, neither: 1497)).0 == .deinterlace)
        // PAL movie with the flag (Gattaca): progressive frames dominate
        #expect(VideoConversion.videoFilter(idet: idet(55, 1445, retried: 10, neither: 1490)) == (.none, "idet: 55 interlaced, 1445 progressive frames"))
        // telecine mixed with video (end credits): from 20 % repeated fields on
        #expect(VideoConversion.videoFilter(idet: idet(1500, 0, retried: 299, neither: 1201)).0 == .deinterlace)
        #expect(VideoConversion.videoFilter(idet: idet(1500, 0, retried: 300, neither: 1200)).0 == .telecine)
        #expect(VideoConversion.videoFilter(idet: "broken").0 == .deinterlace)
        #expect(VideoConversion.VideoFilter.telecine.filter == "fieldmatch=combmatch=full,bwdif=mode=send_frame:deint=interlaced,decimate,setfield=prog")
    }

    /// Whole job over hard telecine: `idet` detects the pattern, `fieldmatch,decimate` restores the 240
    /// film frames at 23.976/s (deinterlacing would give 300 frames with judder), without repeated
    /// fields; the self-check is satisfied (duration 10.01 s).
    @Test(.enabled(if: x264 && ffprobe != nil))
    func convertHardTelecine() async throws {
        try await ServiceTests.withFolder { v in
            let (data, fromPoint) = try await Self.telecineStream(v + "/title.vob")
            var a = Self.videoJob(fromPoint)
            a.parameter?["image"] = .text("interlaced")
            a.parameter?["duration"] = .number(10.01)
            a.parameter?["aspect_ratio"] = .text("16:9")
            let x = Dummy(job: a, file: ServiceTests.file("Filme/Film (1999).iso", size: Int64(data.count)), original: Data())
            x.titleStream = data
            let lines = Watchlist()
            try await ServiceTests.withServer(x) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil, x264: true))
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            #expect(x.messages.last?.status == .done, "\(x.messages.map { $0.message ?? "" })")
            let texts = x.messages.compactMap(\.message) + lines.all
            #expect(texts.contains { $0.contains("hard telecine (idet: ") && $0.contains("fieldmatch,decimate") }, "\(texts)")
            try #require(x.uploaded).write(to: URL(fileURLWithPath: v + "/uploaded.mkv"))
            let seams = try await Self.seams(v + "/uploaded.mkv")
            // at the seam (5 s) the film frame sits on a field of the source: at most one frame distance
            // deviates by up to 16.7 ms, the audio does not; the self-check mentions it in the log
            #expect(abs(seams.images - 240) <= 1 && seams.suspicious.count <= 1 && seams.suspicious.allSatisfy { a in
                let t = a.split(separator: " ").compactMap { Double($0) }
                return a.hasPrefix("Video ") && t.count == 2 && abs(t[0] - 5) < 0.2 && abs(t[1] - t[0] - 1001.0 / 24000) <= SelfCheck.fieldNTSC + 0.002
            }, "\(seams)")
            #expect(seams.suspicious.isEmpty || texts.contains { $0.contains("Telecine: seam 1") }, "\(texts)")
            let f = try await Subprocess(ffprobe!, ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=avg_frame_rate:format=duration",
                                                      "-of", "csv=p=0", v + "/uploaded.mkv"]).run()
            let off = String(decoding: f.stdout, as: UTF8.self)
            #expect(off.contains("24000/1001"), "\(off)")
            // no baked-in fields anymore
            let i = try await Subprocess(ffmpeg!, ["-nostdin", "-hide_banner", "-nostats", "-i", v + "/uploaded.mkv", "-map", "0:v:0", "-vf", "idet",
                                                     "-f", "null", "-"]).run()
            #expect(VideoConversion.videoFilter(idet: i.errorText).0 != .telecine, "\(i.errorText.suffix(300))")
        }
    }

    @Test func expectedDurationAgainstIFO() {
        #expect(VideoConversion.expectedDuration(ifo: 5738.2, stream: 5738.12) == (5738.2, nil))
        // 1 % is the limit: up to there the IFO (so gaps at seams are still noticed)
        #expect(VideoConversion.expectedDuration(ifo: 100, stream: 101).1 == nil)
        let (s, h) = VideoConversion.expectedDuration(ifo: 12, stream: 10)
        #expect(s == 10 && h == "IFO duration 12.000 s deviates by 16.7 % from the stream (10.000 s); self-check against the stream", "\(String(describing: h))")
        #expect(VideoConversion.expectedDuration(ifo: 0, stream: 10).0 == 10 && VideoConversion.expectedDuration(ifo: 10, stream: 0) == (10, nil))
    }

    /// Wrong IFO duration (work order 13 step 5): the standard test DVD from `dvd.py` with the wrong-IFO-duration
    /// option (250 frames, 10 s; the IFO says 12 s, the server sends `duration: 12`). The job finishes, the
    /// self-check checks against the stream and the log says so; with 10.05 s (0.5 %) the IFO applies without a hint.
    @Test(.enabled(if: x264 && ffprobe != nil && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
    func wrongIFODuration() async throws {
        try await ServiceTests.withFolder { v in
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized.path
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-I", root + "/check/tools/dvd.py", "--wrong-ifo-duration", v + "/dvd"]
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = URL(fileURLWithPath: ffmpeg!).deletingLastPathComponent().path + ":/usr/bin:/bin"
            p.environment = environment
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            try #require(p.terminationStatus == 0)
            let data = try Data(contentsOf: URL(fileURLWithPath: v + "/dvd/dvd-pal-wrong-ifo-duration/VIDEO_TS/VTS_01_1.VOB"))   // language-check: german-data
            let middle = data.count / 2 / 2048 * 2048
            for (ifo, hint) in [(12.0, true), (10.05, false)] {
                var a = Self.videoJob([(0, middle, 0), (middle, data.count, 5)])
                a.id = ifo == 12 ? "job-1" : "job-2"
                a.parameter?["duration"] = .number(ifo)
                a.parameter?["chapters"] = .list([.number(0), .number(6)])
                let x = Dummy(job: a, file: ServiceTests.file("Movies/Test (2026).iso", size: Int64(data.count)), original: Data())
                x.titleStream = data
                let lines = Watchlist()
                try FileManager.default.createDirectory(atPath: v + "/\(a.id)/arbeit", withIntermediateDirectories: true)
                try await ServiceTests.withServer(x) { url in
                    var d = try ServiceTests.service(url, v + "/\(a.id)", Tools(ffmpeg: ffmpeg, itself: nil, x264: true))
                    d.proto = { lines.extra($0) }
                    try await d.run(once: true)
                }
                #expect(x.messages.last?.status == .done, "\(ifo): \(x.messages.map { $0.message ?? "" })")
                let texts = lines.all
                #expect(texts.contains { $0.contains("IFO duration 12.000 s deviates by 16.") && $0.contains("self-check against the stream") } == hint, "\(texts)")
                #expect(texts.contains { $0.contains("Self-check: 250 frames") }, "\(texts)")
            }
        }
    }

    /// Without a mount: sections as byte ranges of the title stream, upload the result; H.264 with audio,
    /// language and chapters, work folder empty afterwards.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func convertInSections() async throws {
        try await ServiceTests.withFolder { v in
            let (data, fromPoint) = try await Self.dvdStream(v + "/title.vob")
            let x = Dummy(job: Self.videoJob(fromPoint), file: ServiceTests.file("Movies/Film (2020).img", size: Int64(data.count)), original: Data())
            x.titleStream = data
            try await ServiceTests.withServer(x) { url in
                try await ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil, x264: true)).run(once: true)
            }
            let k = try #require(x.claims.first?["supports"] as? [String: [String]])
            #expect(k["kinds"]?.contains("convert_video") == true && k["video"] == ["h264"])
            // with overlap (4 MiB): with an 8 s test stream every section downloads the whole file
            #expect(x.ranges == ["bytes=0-\(data.count - 1)", "bytes=0-\(data.count - 1)"] && x.streamFetches == 0, "\(x.ranges)")
            #expect(x.messages.last?.status == .done, "\(x.messages)")
            let high = try #require(x.uploaded)
            try high.write(to: URL(fileURLWithPath: v + "/uploaded.mkv"))
            let s = try await ServiceTests.probe(v + "/uploaded.mkv")
            #expect(s.map { $0["codec_name"] as? String } == ["h264", "ac3"])
            #expect(s.first?["profile"] as? String == "High" && s.first?["display_aspect_ratio"] as? String == "16:9")
            #expect((s.last?["tags"] as? [String: Any])?["language"] as? String == "deu")
            let f = try await Subprocess(ffprobe!, ["-v", "error", "-show_entries", "format=duration:chapter=start_time", "-of", "csv=p=0", v + "/uploaded.mkv"]).run()
            let values = String(decoding: f.stdout, as: UTF8.self).split(separator: "\n").compactMap { Double($0) }
            #expect(values.count == 3 && values[0] == 0 && values[1] == 5 && abs(values[2] - 8) < 0.1, "\(String(decoding: f.stdout, as: UTF8.self))")
            // seam at 4 s: all 200 frames 40 ms apart, audio 32 ms apart without duplicate timestamps,
            // decoding without messages (finding on the Pi: 0.24 s gap and duplicate audio timestamp per seam)
            let seams = try await Self.seams(v + "/uploaded.mkv")
            #expect(seams.images == 200 && seams.suspicious.isEmpty, "\(seams)")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Original moving (server session 41): curl waits out `503 file_moving` with `Retry-After` and keeps downloading
    /// (done, one more request); `404` (deleted) ends the job as `error` with `file_missing`, the
    /// work folder becomes empty.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func originalMoving() async throws {
        try await ServiceTests.withFolder { v in
            let (data, fromPoint) = try await Self.dvdStream(v + "/title.vob")
            for (caseItem, response) in [("503", HTTPResponse(status: 503, header: [("Retry-After", "1"), ("Content-Type", "application/problem+json")],
                                                         content: .data(Data(#"{"status":503,"code":"file_moving","detail_code":"file_moving"}"#.utf8)))),
                                    ("404", Dummy.problem(404, "File dat-1 missing"))] {
                let x = Dummy(job: Self.videoJob(fromPoint), file: ServiceTests.file("Movies/Film (2020).img", size: Int64(data.count)), original: Data())
                x.titleStream = data
                x.titleStreamDifferent = { n in n == 2 ? response : nil }
                try FileManager.default.createDirectory(atPath: v + "/\(caseItem)/arbeit", withIntermediateDirectories: true)
                try await ServiceTests.withServer(x) { url in
                    try await ServiceTests.service(url, v + "/\(caseItem)", Tools(ffmpeg: ffmpeg, itself: nil, x264: true)).run(once: true)
                }
                let last = x.messages.last
                if caseItem == "503" {
                    #expect(last?.status == .done && x.ranges.count == 3, "\(caseItem): \(x.ranges), \(x.messages.map { $0.message ?? "" })")
                } else {
                    #expect(last?.status == .failure && last?.messageCode == "file_missing", "\(caseItem): \(String(describing: last))")
                    #expect(x.uploaded == nil)
                }
                #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/\(caseItem)/arbeit")) ?? []).isEmpty, "\(caseItem)")
            }
        }
    }

    /// `--parallel 2`: both sections encode at the same time; result as if sequential (order when
    /// joining, seam without a gap, self-check), the log names the width.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func convertParallel() async throws {
        try await ServiceTests.withFolder { v in
            let (data, fromPoint) = try await Self.dvdStream(v + "/title.vob")
            let x = Dummy(job: Self.videoJob(fromPoint), file: ServiceTests.file("Movies/Film (2020).img", size: Int64(data.count)), original: Data())
            x.titleStream = data
            let lines = Watchlist()
            try await ServiceTests.withServer(x) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil, x264: true, parallel: 2))
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            #expect(lines.all.contains { $0.contains("2 sections, 2 in parallel") }, "\(lines.all)")
            #expect(lines.all.contains { $0.contains("Self-check: 200 frames") }, "\(lines.all)")
            #expect(x.ranges.count == 2 && x.messages.last?.status == .done, "\(x.ranges) \(x.messages)")
            // progress does not go back, even when two sections report
            let values = x.messages.filter { $0.status == .running }.compactMap(\.progress)
            #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "\(values)")
            try #require(x.uploaded).write(to: URL(fileURLWithPath: v + "/uploaded.mkv"))
            let seams = try await Self.seams(v + "/uploaded.mkv")
            #expect(seams.images == 200 && seams.suspicious.isEmpty, "\(seams)")
        }
    }

    /// Remaining time from the measured section times: compute time per movie second of the finished sections,
    /// divided by the sections encoding at the same time; before that from the throughput.
    @Test func remainingTimeFromSections() {
        let beginning = Date(timeIntervalSince1970: 1000)
        // 10 sections of 300 s, 2 in parallel, one already finished in an earlier run
        let s = VideoConversion.SectionStatus(target: 3000, count: 10, parallel: 2, alreadyDone: 300, open: 2700, beginning: beginning)
        #expect(s.remainingTime(now: beginning.addingTimeInterval(10)) == nil)
        s.begin(1, movie: 300); s.begin(2, movie: 300)
        s.computes(1, 30); s.computes(2, 30)
        // parallel: no estimate before the first finished section
        #expect(s.remainingTime(now: beginning.addingTimeInterval(20)) == nil)
        #expect(abs(s.snapshot.fraction - 360.0 / 3000) < 1e-9 && s.snapshot.running == [2, 3])
        // section 2 done after 150 s (0.5 s per movie second); remaining 2400 - 30 = 2370 s of movie, 2 at a time,
        // plus completion 4 % of 3000 s of movie at 0.5 s divided by 2
        let completion = VideoConversion.SectionStatus.completionFraction * 3000 * 0.5 / 2
        s.computes(1, 300); s.done(1, seconds: 150)
        #expect(s.remainingTime() == Int((2370 * 0.5 / 2 + completion).rounded()))
        // at the end only one is still encoding: no longer divided by 2
        let t = VideoConversion.SectionStatus(target: 600, count: 2, parallel: 2, alreadyDone: 0, open: 600)
        t.begin(0, movie: 300); t.begin(1, movie: 300)
        t.computes(0, 300); t.done(0, seconds: 100)
        t.computes(1, 200)
        #expect(t.remainingTime() == Int((100.0 / 3 + VideoConversion.SectionStatus.completionFraction * 600 / 3 / 2).rounded()))
        // sequential: throughput since the start, 30 s of movie in 20 s, remaining 2670 s -> 1780 s
        let u = VideoConversion.SectionStatus(target: 3000, count: 10, parallel: 1, alreadyDone: 300, open: 2700, beginning: beginning)
        u.begin(1, movie: 300); u.computes(1, 30)
        #expect(u.remainingTime(now: beginning.addingTimeInterval(20)) == 1780)
    }

    /// `thumbnail`: download the range from `parameter`, deliver a JPEG 600 px wide (16:9 from the stream)
    /// as `image/jpeg`; no separate `done`, nothing left in the work folder.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func thumbnail() async throws {
        try await ServiceTests.withFolder { v in
            let (data, _) = try await Self.dvdStream(v + "/title.vob")
            let a = Job(id: "job-9", kind: .thumbnail, status: .running, titleId: "tit-1", fileId: "dat-1",
                            parameter: ["from": .whole(2048 * 100), "to": .whole(data.count), "width": .whole(600), "second": .number(0.8)], createdAt: "x")
            let x = Dummy(job: a, file: ServiceTests.file("Movies/Film (2020).img", size: Int64(data.count)), original: Data())
            x.titleStream = data
            let lines = Watchlist()
            try await ServiceTests.withServer(x) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil, x264: false))
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            let k = try #require(x.claims.first?["supports"] as? [String: [String]])
            #expect(k["kinds"]?.contains("thumbnail") == true)
            #expect(x.ranges == ["bytes=\(2048 * 100)-\(data.count - 1)"], "\(x.ranges)")
            #expect(lines.all.contains { $0.contains("job-9: done, Thumbnail") }, "\(lines.all)")
            #expect(!x.messages.contains { $0.status == .done } && !x.messages.contains { $0.status == .failure }, "\(x.messages)")
            let image = try #require(x.uploaded)
            try image.write(to: URL(fileURLWithPath: v + "/image.jpg"))
            let s = try await ServiceTests.probe(v + "/image.jpg")
            #expect(s.first?["codec_name"] as? String == "mjpeg" && s.first?["width"] as? Int == 600, "\(s)")
            // test stream 16:9 (720x576, SAR 64:45): 600x338
            #expect(s.first?["height"] as? Int == 338, "\(s)")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Thumbnail with bars and a black lead-in (server session 23): DVD from `dvd.py` with the bars/black-lead-in option
    /// (40 s, 8.4 s black, then 2.39:1 in 16:9 with 72 lines of bars at top and bottom). The positions at 10 and
    /// 15 % are black, the converter takes 20 %, crops to 720x432 (600x253) and reports `?second=8.000`.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")
        && FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../check/tools/dvd.py").standardized.path)))
    func thumbnailWithoutBarsAndBlackFrame() async throws {
        try await ServiceTests.withFolder { v in
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized.path
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-I", root + "/check/tools/dvd.py", "--bars-black-lead-in", v + "/dvd"]
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = URL(fileURLWithPath: ffmpeg!).deletingLastPathComponent().path + ":/usr/bin:/bin"
            p.environment = environment
            let off = Pipe()
            p.standardOutput = off
            try p.run()
            let json = off.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            try #require(p.terminationStatus == 0)
            let info = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
            let cells = try #require(info["cells"] as? [[String: Int]])   // language-check: german-data
            let data = try Data(contentsOf: URL(fileURLWithPath: v + "/dvd/dvd-pal-bars-black-lead-in/VIDEO_TS/VTS_01_1.VOB"))   // language-check: german-data
            // ranges like the server (Catalog.previewParameters): proportional within the cell, 4 MiB, aligned to 2048 bytes
            let starts = [0.0, 8.4], duration = 40.0
            let positions: [JSONValue] = [0.1, 0.15, 0.2, 0.25].map { a in
                let sec = duration * a
                let i = starts.lastIndex { $0 <= sec } ?? 0
                let first = cells[i]["first_sector"]! * 2048, last = (cells[i]["last_sector"]! + 1) * 2048   // language-check: german-data
                let next = i + 1 < starts.count ? starts[i + 1] : duration
                var from = first + Int(Double(last - first) * (sec - starts[i]) / (next - starts[i]))
                from -= from % 2048
                let to = min(data.count, from + (4 << 20))
                return .object(["fraction": .number(a), "second": .number(sec), "from": .whole(from), "to": .whole(to)])
            }
            guard case let .object(first) = positions[0] else { return }
            let a = Job(id: "job-9", kind: .thumbnail, status: .running, titleId: "tit-1", fileId: "dat-1",
                            parameter: ["from": first["from"]!, "to": first["to"]!, "second": .number(4), "width": .whole(600),
                                        "positions": .list(positions)], createdAt: "x")
            let x = Dummy(job: a, file: ServiceTests.file("Movies/Film (2020).iso", size: Int64(data.count)), original: Data())
            x.titleStream = data
            let lines = Watchlist()
            try await ServiceTests.withServer(x) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil, x264: false))
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            // 10 % is black. How many bytes the black lead-in takes depends on the MPEG-2 encoder: ffmpeg 7+
            // still downloads black at 15 % and takes 20 % (three positions, not the fourth); ffmpeg 6.1 (Ubuntu
            // 24.04) encodes it smaller, there the window at 15 % already hits the picture (two positions).
            let t = lines.all
            let spot = x.ranges.count == 3 ? 20 : 15
            #expect([2, 3].contains(x.ranges.count), "\(x.ranges)")
            #expect(t.contains { $0.contains("at 10 % too dark") } && (spot == 15 || t.contains { $0.contains("at 15 % too dark") }), "\(t)")
            #expect(t.contains { $0.contains("position \(spot) %") && $0.contains("bars removed (720x576 -> 720x432)") }, "\(t)")
            #expect(x.requests.contains("PUT /api/v2/jobs/job-9/result?second=\(spot == 20 ? "8.000" : "6.000")"), "\(x.requests)")
            let image = try #require(x.uploaded)
            try image.write(to: URL(fileURLWithPath: v + "/image.jpg"))
            let s = try await ServiceTests.probe(v + "/image.jpg")
            // 720x432 with SAR 64:45 = 1024x432, at 600 width: 600x253 (even: 252 or 254)
            #expect(s.first?["width"] as? Int == 600 && [252, 254].contains(s.first?["height"] as? Int ?? 0), "\(s)")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Values from the ffmpeg output: input size, crop only if plausible.
    @Test func thumbnailCrop() {
        let e = Thumbnail.intakeSize("  Stream #0:0[0x1e0]: Video: mpeg2video (Main), yuv420p(tv, top first), 720x576 [SAR 64:45 DAR 16:9], 25 fps")
        #expect(e?.width == 720 && e?.height == 576)
        func z(_ w: Int, _ h: Int, _ x: Int, _ y: Int) -> Thumbnail.Crop? {
            Thumbnail.crop(stdout: "frame:9\nlavfi.cropdetect.w=\(w)\nlavfi.cropdetect.h=\(h)\nlavfi.cropdetect.x=\(x)\nlavfi.cropdetect.y=\(y)\n", intake: e)
        }
        #expect(z(720, 432, 0, 72) == .init(width: 720, height: 432, x: 0, y: 72))
        #expect(z(704, 576, 8, 0) == .init(width: 704, height: 576, x: 8, y: 0))   // pillarbox edge
        #expect(z(716, 572, 2, 2) == nil)      // hardly anything removed
        #expect(z(-718, -574, 720, 576) == nil) // completely black
        #expect(z(720, 100, 0, 238) == nil)     // less than 30 % height: more likely a dark scene than bars
        #expect(z(300, 576, 0, 0) == nil)       // less than half the width
        #expect(Thumbnail.crop(stdout: "lavfi.cropdetect.w=720\nlavfi.cropdetect.h=432\nlavfi.cropdetect.x=0\nlavfi.cropdetect.y=72", intake: nil) == nil)
        // old servers: only from/to
        #expect(Thumbnail.positions(["from": .whole(0), "to": .whole(4096), "second": .number(3)]) == [.init(fraction: 0.1, second: 3, from: 0, to: 4096)])
    }

    /// Cancellation during the second section: the first one stays, the next run downloads only
    /// the second one.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func resumption() async throws {
        try await ServiceTests.withFolder { v in
            let (data, fromPoint) = try await Self.dvdStream(v + "/title.vob")
            let x = Dummy(job: Self.videoJob(fromPoint), file: ServiceTests.file("Movies/Film (2020).img", size: Int64(data.count)), original: Data())
            x.titleStream = data
            let run = RunHandle()
            x.onTitleStream = { n in if n == 2 { run.cancel() } }
            try await ServiceTests.withServer(x) { url in
                let d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil, x264: true))
                let t = Task { try await d.run(once: true) }
                run.set(t)
                _ = await t.result
            }
            let folder = v + "/arbeit/job-1.video"
            #expect(FileManager.default.fileExists(atPath: folder + "/part-0.mkv") && FileManager.default.fileExists(atPath: folder + "/part-0.json"))
            #expect(!FileManager.default.fileExists(atPath: folder + "/part-1.mkv") && x.uploaded == nil)
            // released on shutdown instead of waiting for the deadline
            #expect(x.messages.last?.status == .waiting && x.messages.last?.message == "Converter disconnected, waiting to resume", "\(x.messages)")

            x.with { x.job = Self.videoJob(fromPoint); x.onTitleStream = nil; x.ranges = [] }
            let lines = Watchlist()
            try await ServiceTests.withServer(x) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil, x264: true))
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            #expect(lines.all.contains { $0.contains("resuming") })
            #expect(x.ranges == ["bytes=0-\(data.count - 1)"] && x.messages.last?.status == .done, "\(x.ranges)")
            try #require(x.uploaded).write(to: URL(fileURLWithPath: v + "/uploaded.mkv"))
            let f = try await Subprocess(ffprobe!, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", v + "/uploaded.mkv"]).run()
            #expect(abs((Double(String(decoding: f.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) - 8) < 0.6)
            #expect(!FileManager.default.fileExists(atPath: folder))
        }
    }
}

final class RunHandle: @unchecked Sendable {
    private let s = NSLock()
    private var t: Task<Void, any Error>?
    private var early = false
    func set(_ x: Task<Void, any Error>) { s.lock(); t = x; let f = early; s.unlock(); if f { x.cancel() } }
    func cancel() { s.lock(); early = true; let x = t; s.unlock(); x?.cancel() }
}
