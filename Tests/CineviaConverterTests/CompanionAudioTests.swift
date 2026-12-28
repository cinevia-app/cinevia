import CineviaMCP
import CineviaProtocol
import Foundation
import SocketHTTP
import Testing
@testable import cinevia_converter

private let ffmpeg = Subprocess.search("ffmpeg")
private let ffprobe = Subprocess.search("ffprobe")

/// Companion audio (server job 70): audio file from a title stream with two clips (DTS 5.1 and DTS stereo, a gap
/// in the audio), from a file with 7.1, self-check with and without a deliberately shifted result.
@Suite("Converter: companion audio", .serialized, .timeLimit(.minutes(5)))
struct CompanionAudioTests {
    // MARK: Test data

    /// Audio that E-AC-3 carries well and that does not repeat: two frequency-modulated tones below 2 kHz, envelope.
    static func audio(_ seed: Double) -> String {
        "aevalsrc=exprs='0.25*sin(2*PI*(300+\(Int(seed * 37) % 200)+180*sin(0.37*t+\(seed)))*t)*(0.6+0.4*sin(1.3*t+\(seed)))+0.15*sin(2*PI*(900+250*sin(0.23*t+\(seed * 2)))*t)':s=48000:d=12"
    }

    /// A clip as on a Blu-ray: H.264, DTS 5.1 (PID 0x1100) and DTS stereo (0x1101), M2TS, PTS from 1.4 s.
    /// `gap`: the 5.1 audio is missing in this range (seconds from the clip start).
    static func clip(_ target: String, seed: Double, duration: Double, gap: ClosedRange<Double>? = nil) async throws {
        var a1 = "[1:a]pan=5.1(side)|FL=c0|FR=0.8*c0|FC=0.6*c0|LFE=0.3*c0|SL=0.5*c0|SR=0.4*c0"
        if let l = gap { a1 += ",aselect='not(between(t,\(l.lowerBound),\(l.upperBound)))'" }
        a1 += "[a1]"
        let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24000/1001:d=\(duration)",
                                                 "-f", "lavfi", "-i", audio(seed), "-f", "lavfi", "-i", audio(seed + 5),
                                                 "-filter_complex", a1 + ";[2:a]pan=stereo|FL=c0|FR=0.7*c0[a2]", "-t", String(duration),
                                                 "-map", "0:v", "-map", "[a1]", "-map", "[a2]", "-c:v", "libx264", "-preset", "ultrafast", "-g", "24",
                                                 "-c:a", "dca", "-strict", "-2", "-b:a", "1509k", "-f", "mpegts", "-mpegts_m2ts_mode", "1",
                                                 "-streamid", "0:0x1011", "-streamid", "1:0x1100", "-streamid", "2:0x1101", target]).run()
        #expect(e.status == 0, "\(e.errorText)")
    }

    /// Title stream of two clips and the job: clip 1 from 1 to 9 s, clip 2 from 0.5 to 7.5 s (15 s playlist).
    static func discImageJob(_ v: String, gap: Bool = true) async throws -> (Data, Job) {
        try await clip(v + "/c1.m2ts", seed: 1, duration: 10)
        try await clip(v + "/c2.m2ts", seed: 2, duration: 8, gap: gap ? 3.0...3.5 : nil)
        let c1 = try Data(contentsOf: URL(fileURLWithPath: v + "/c1.m2ts")), c2 = try Data(contentsOf: URL(fileURLWithPath: v + "/c2.m2ts"))
        let null: Int64 = 126_000   // 1.4 s
        func part(_ from: Int, _ to: Int, _ one: Double, _ off: Double, _ start: Double) -> JSONValue {
            .object(["from": .whole(from), "to": .whole(to), "one": .whole(Int(null) + Int(one * 90_000)), "off": .whole(Int(null) + Int(off * 90_000)),
                     "start": .whole(Int(start * 90_000))])
        }
        let p: [String: JSONValue] = [
            "companion_audio": .bool(true), "tracks": .list([.whole(1), .whole(2)]),
            "track_info": .list([
                .object(["track": .whole(1), "codec": .text("dtshd"), "channels": .whole(6), "language": .text("eng"), "pid": .whole(0x1100)]),
                .object(["track": .whole(2), "codec": .text("dts"), "channels": .whole(2), "language": .text("ger"), "pid": .whole(0x1101)]),
            ]),
            "parts": .list([part(0, c1.count, 1, 9, 0), part(c1.count, c1.count + c2.count, 0.5, 7.5, 8)]),
            "duration": .number(15),
        ]
        let a = Job(id: "job-1", kind: .convertAudio, status: .running, titleId: "tit-1", fileId: "dat-1",
                        target: ConversionTarget(container: .mka, audio: .eac3), parameter: p, createdAt: "2026-12-13T12:00:00Z")
        return (c1 + c2, a)
    }

    static func discImageFile(_ path: String) -> File {
        File(id: "dat-1", titleId: "tit-1", kind: .iso, size: 1000,
              locations: [Location(id: "ort-1", sourceId: "qu-filme", path: path, size: 1000, reachable: true)],
              tech: Tech(duration: 15, container: .iso, playlist: .init(number: 800, name: "00800.mpls"),
                               video: .init(codec: .h264, width: 320, height: 180, frameRate: 23.976),
                               audio: [AudioTrack(track: 1, codec: .dtshd, channels: 6, language: "eng"), AudioTrack(track: 2, codec: .dts, channels: 2, language: "ger")]))
    }

    // MARK: Units

    @Test func allocationFromHeaderLine() throws {
        let header = """
          Stream #0:0[0x1011]: Video: h264 (High) (HDMV / 0x564D4448), yuv420p(progressive), 1920x1080, 23.98 fps
          Stream #0:1[0x1100]: Audio: dts (DTS-HD MA) ([134][0][0][0] / 0x0086), 48000 Hz, 7.1, s32p (24 bit)
          Stream #0:2[0x1101]: Audio: dts (DTS) ([130][0][0][0] / 0x0082), 48000 Hz, 5.1(side), fltp, 1536 kb/s
          Stream #0:3[0x1102](eng): Audio: ac3, 48000 Hz, stereo, fltp, 192 kb/s
        """
        let (pid, index) = CompanionAudio.allocations(header: header)
        #expect(pid == [0x1100: "7.1", 0x1101: "5.1(side)", 0x1102: "stereo"])
        #expect(index == ["7.1", "5.1(side)", "stereo"])
        let b = try CompanionAudio.allocation("7.1")
        #expect(b.target == "5.1(side)" && b.channels == 6 && b.mix?.contains("SL=0.7071*SL+0.7071*BL") == true)
        #expect(try CompanionAudio.allocation("6.1").mix?.contains("SL=SL+0.7071*BC") == true)
        #expect(try CompanionAudio.allocation("5.1(side)").mix == nil)
        #expect(try CompanionAudio.allocation("mono").channels == 1)
        #expect(throws: ServiceError.self) { try CompanionAudio.allocation("hexadecagonal") }
    }

    @Test func planAndLimits() throws {
        let (_, a) = (Data(), Job(id: "job-1", kind: .convertAudio, status: .running, fileId: "dat-1", parameter: [
            "companion_audio": .bool(true), "track_info": .list([.object(["track": .whole(1), "codec": .text("dts"), "pid": .whole(0x1100)])]),
            "parts": .list([
                .object(["from": .whole(0), "to": .whole(10), "one": .whole(0), "off": .whole(90_000 * 3600 + 1), "start": .whole(0)]),
                .object(["from": .whole(10), "to": .whole(20), "one": .whole(5), "off": .whole(5 + 90_000 * 3600 + 1), "start": .whole(90_000 * 3600 + 1)]),
                .object(["from": .whole(20), "to": .whole(30), "one": .whole(0), "off": .whole(90_000 * 3600 + 1), "start": .whole(2 * (90_000 * 3600 + 1))]),
            ]),
        ], createdAt: "2026-12-13T12:00:00Z"))
        let p = try CompanionAudio.plan(a)
        // 3 h without drift: boundaries from the summed time, not rounded per part
        #expect(p.limits == [0, 172_800_001, 345_600_001, 518_400_002])
        #expect(p.frameNumber == (518_400_002 + 1535) / 1536)
        let s = CompanionAudioCheck.positions(p.limits)
        #expect(s.filter { $0.kind.hasPrefix("clip") }.count == 4)
        #expect(s.allSatisfy { $0.beginning >= p.limits[$0.part] && $0.beginning + $0.length <= p.limits[$0.part + 1] })
        #expect(s.first?.beginning == 0 && s[4].beginning + s[4].length == p.total)
    }

    @Test func measureDetectsOffset() {
        // 2 s stereo, result 100 samples later and 1 dB quieter
        let n = 96_000
        var q = [Float](repeating: 0, count: n * 2), e = q
        var x: UInt64 = 7
        var raw = [Float](repeating: 0, count: n + 200)
        for i in raw.indices { x = x &* 6364136223846793005 &+ 1; raw[i] = Float(Int64(bitPattern: x >> 11) % 1000) / 4000 }
        // rough low-pass (moving average) so that it is "below 2 kHz"
        var deep = raw
        for i in 4..<raw.count { deep[i] = (raw[i] + raw[i - 1] + raw[i - 2] + raw[i - 3] + raw[i - 4]) / 5 }
        for i in 0..<n {
            q[2 * i] = deep[i + 100]; q[2 * i + 1] = 0.5 * deep[i + 100]
            e[2 * i] = 0.891 * deep[i]; e[2 * i + 1] = 0.891 * 0.5 * deep[i]
        }
        let m = CompanionAudioCheck.measure(source: q, result: e, sourceDeep: q, resultDeep: e, channels: 2)
        #expect(m.offset == 100, "\(m)")
        #expect(abs((m.level ?? 0) + 1) < 0.05, "\(m)")
        #expect((m.errorDistance ?? 0) > 18 && (m.errorDistance ?? 99) < 20, "\(m)")
        #expect(CompanionAudioCheck.assess(m)?.contains("Offset 100") == true)
        let equal = CompanionAudioCheck.measure(source: q, result: q, sourceDeep: q, resultDeep: q, channels: 2)
        #expect(equal.offset == 0 && CompanionAudioCheck.assess(equal) == nil, "\(equal)")
        let still = CompanionAudioCheck.measure(source: [Float](repeating: 0, count: n * 2), result: e, sourceDeep: q, resultDeep: e, channels: 2)
        #expect(still.still && CompanionAudioCheck.assess(still)?.contains("Source silent") == true)
    }

    // MARK: Whole jobs

    /// Two clips, two tracks, gap in the 5.1 audio: audio file next to the disc image, self-check passed, playlist
    /// timeline (clip 2 starts at 8 s), without CodecDelay, duration 15 s to within one frame.
    /// Pi, server session 82 (job 540): ffmpeg reads a check position from the title stream and stops reading after the
    /// window; curl gets EPIPE ("(23) Failure writing output") and that counted as a download error. A reader that ends
    /// cleanly is not an error; a real download error (HTTP 500) remains one.
    @Test(.enabled(if: ffmpeg != nil))
    func earlyEndingReaderIsNoLoadError() async throws {
        try await ServiceTests.withFolder { v in
            try await Self.clip(v + "/long.m2ts", seed: 3, duration: 40)
            let data = try Data(contentsOf: URL(fileURLWithPath: v + "/long.m2ts"))
            #expect(data.count > 4 << 20, "\(data.count)")
            let (_, job) = try await Self.discImageJob(v)
            let x = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            x.titleStream = data
            try await ServiceTests.withServer(x) { url in
                let s = ServerConnection(base: url, token: x.token, curl: Subprocess.search("curl")!, workFolder: v)
                let q = CompanionAudio.Source(kind: .titleStream(s, path: "/files/dat-1/title-stream"))
                let part = CompanionAudio.Part(from: 0, to: data.count, one: 0, off: 40 * 90_000, start: 0)
                let args = ["-filter_complex", "[0:a:0]atrim=start=2:end=3[o]", "-map", "[o]", "-f", "f32le", v + "/window.f32"]
                let tracks = [(CompanionAudio.MediaTrack(track: 1, codec: "dts", pid: 0x1100), try CompanionAudio.allocation("5.1(side)"))]
                let e = try await q.decode(ffmpeg: ffmpeg!, part: part, tracks: tracks, arguments: args)
                #expect(e.status == 0)
                let size = try FileManager.default.attributesOfItem(atPath: v + "/window.f32")[.size] as? Int ?? 0
                #expect(size == 48_000 * 6 * 4, "\(size)")
                // a real download error remains one (download error or ffmpeg without input; the caller checks the status)
                x.titleStreamDifferent = { _ in HTTPResponse(status: 500, content: .data(Data("broken".utf8))) }
                let f = try? await q.decode(ffmpeg: ffmpeg!, part: part, tracks: tracks, arguments: args)
                #expect(f == nil || f!.status != 0)
            }
        }
    }

    /// If the self-check itself fails (here: the title stream returns 500 from the fourth request on), the fully
    /// computed audio file stays as `.part`; the job ends with `companion_audio_check` (server session 82).
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func checkFailsAudioFileRemains() async throws {
        try await ServiceTests.withFolder { v in
            let (data, job) = try await Self.discImageJob(v)
            FileManager.default.createFile(atPath: v + "/source/Filme/Film (2020).iso", contents: Data(count: 1000))
            let x = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            x.titleStream = data
            x.sourceRoot = v + "/source"
            // request 1 the header, 2 and 3 the parts, then the check positions
            x.titleStreamDifferent = { n in n >= 4 ? HTTPResponse(status: 500, content: .data(Data("broken".utf8))) : nil }
            try await ServiceTests.withServer(x) { url in
                try await ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"]).run(once: true)
            }
            let last = x.messages.last
            #expect(last?.status == .failure && last?.messageCode == "companion_audio_check", "\(x.messages.suffix(2))")
            #expect(last?.message?.contains("did not complete") == true, "\(last?.message ?? "")")
            #expect(FileManager.default.fileExists(atPath: v + "/source/Filme/Film (2020).p800.eac3.mka.part"))
            #expect(x.reference == nil)

            // Adoption (server session 84): the same plan again, now without errors. The leftover audio file
            // (same name) is set aside, matches the plan and is only checked again: no more requests for the parts.
            let backedUp = v + "/backed-up.mka.part"
            try FileManager.default.copyItem(atPath: v + "/source/Filme/Film (2020).p800.eac3.mka.part", toPath: backedUp)
            let y = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            y.titleStream = data
            y.sourceRoot = v + "/source"
            let lines = Watchlist()
            try await ServiceTests.withServer(y) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"])
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            #expect(y.messages.last?.status == .done && y.messages.last?.messageCode == "companion_audio_checked", "\(y.messages.suffix(2))")
            #expect(lines.all.contains { $0.contains("adopted, only the self-check runs") }, "\(lines.all.suffix(5))")
            #expect(y.reference == "Filme/Film (2020).p800.eac3.mka")
            // requests: header and check positions, not the two whole parts
            #expect(!y.ranges.contains("bytes=0-\(data.count - 1)"), "\(y.ranges)")

            // named explicitly (serve --audio-file), without a check report and in a different place: gets copied
            try FileManager.default.removeItem(atPath: v + "/source/Filme/Film (2020).p800.eac3.mka")
            let z = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            z.titleStream = data
            z.sourceRoot = v + "/source"
            let lines2 = Watchlist()
            try await ServiceTests.withServer(z) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"])
                d.proto = { lines2.extra($0) }
                d.audioFiles = [backedUp]
                try await d.run(once: true)
            }
            #expect(z.messages.last?.status == .done, "\(z.messages.suffix(2))")
            #expect(lines2.all.contains { $0.contains("backed-up.mka.part matches the plan") }, "\(lines2.all.suffix(5))")
        }
    }

    /// Pi, job 542 (server session 84): 323615 frames per track, 6025 were counted, because `Subprocess` keeps at most
    /// 1 MiB of the framecrc output (about 18,000 lines). Two tracks of 10 min each are a good 2 MiB of output.
    @Test(.enabled(if: ffmpeg != nil))
    func frameCountOverOneMiB() async throws {
        try await ServiceTests.withFolder { v in
            let mka = v + "/long.mka"
            let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=5.1(side)", "-f", "lavfi",
                                                     "-i", "anullsrc=r=48000:cl=stereo", "-t", "600", "-map", "0", "-map", "1",
                                                     "-c:a", "eac3", "-b:a", "96k", mka]).run()
            #expect(e.status == 0, "\(e.errorText)")
            let frame = try CompanionAudio.frameReadMatroska(mka, ffmpeg: ffmpeg!)
            #expect(frame.count == 2 && frame.allSatisfy { (18_750...18_752).contains($0) }, "\(frame)")
        }
    }

    /// Clipping measured against the source (server session 84): on the Pi source +0.11 dBFS, audio file +0.27 dBFS, 252 values
    /// above 0 dBFS, error distance 35.7 dB: no finding. Far above the source, or clipping the source does not have: finding.
    @Test func clippingAgainstSource() {
        func m(_ peak: Double, _ source: Double, _ over: Int) -> CompanionAudioCheck.MeasurementRun {
            CompanionAudioCheck.MeasurementRun(offset: 0, errorDistance: 35.7, errorDistanceChannels: [35.7], level: 0, peak: peak,
                                       peakSource: source, over: over, still: false, levelSource: -18.8, levelResult: -18.8)
        }
        #expect(CompanionAudioCheck.clipping(m(0.27, 0.11, 252)) == nil)
        #expect(CompanionAudioCheck.clipping(m(0.4, -3, 0)) == nil)
        #expect(CompanionAudioCheck.clipping(m(0.3, -1, 30)) == nil)
        #expect(CompanionAudioCheck.clipping(m(0.7, -3, 10)) != nil)
        #expect(CompanionAudioCheck.clipping(m(1.0, 0.4, 500)) != nil)
        #expect(CompanionAudioCheck.clipping(m(0.3, -1, 100)) != nil)
        #expect(CompanionAudioCheck.assess(m(0.27, 0.11, 252)) == nil)
    }

    /// Pi, job 544 (server session 85): check passed, delivery fails at the server (target not writable). The
    /// checked audio file stays in place with its plan note instead of being deleted.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func deliveryErrorKeepsAudioFile() async throws {
        try await ServiceTests.withFolder { v in
            let (data, job) = try await Self.discImageJob(v, gap: false)
            FileManager.default.createFile(atPath: v + "/source/Filme/Film (2020).iso", contents: Data(count: 1000))
            let x = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            x.titleStream = data
            x.sourceRoot = v + "/source"
            x.resultResponse = HTTPResponse(status: 422, header: [("Content-Type", "application/problem+json")],
                                            content: .data(Data(#"{"code": "invalid_request", "detail": "The server may not write to /x", "message_code": "target_not_writable"}"#.utf8)))
            try await ServiceTests.withServer(x) { url in
                try await ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"]).run(once: true)
            }
            #expect(x.messages.last?.status == .failure, "\(x.messages.suffix(2))")
            let part = v + "/source/Filme/Film (2020).p800.eac3.mka.part"
            #expect(FileManager.default.fileExists(atPath: part))
            #expect(FileManager.default.fileExists(atPath: part + ".plan.json"))
        }
    }

    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func discImageWithTwoClips() async throws {
        try await ServiceTests.withFolder { v in
            let (data, job) = try await Self.discImageJob(v)
            FileManager.default.createFile(atPath: v + "/source/Filme/Film (2020).iso", contents: Data(count: 1000))
            let x = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            x.titleStream = data
            x.sourceRoot = v + "/source"
            let lines = Watchlist()
            try await ServiceTests.withServer(x) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"])
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            #expect(x.messages.last?.status == .done, "\(x.messages.suffix(3)) \(lines.all.suffix(5))")
            #expect(x.reference == "Filme/Film (2020).p800.eac3.mka")
            #expect(x.messages.last?.messageCode == "companion_audio_checked")
            let mka = v + "/source/Filme/Film (2020).p800.eac3.mka"
            let report = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: mka + ".check.json"))) as? [String: Any]
            #expect(report?["passed"] as? Bool == true, "\(String(describing: report?["findings"]))")
            let positions = report?["positions"] as? [[String: Any]] ?? []
            #expect(positions.count >= 7, "\(positions.count)")
            let tracks = report?["tracks"] as? [[String: Any]] ?? []
            for s in tracks {
                #expect((s["offset_max"] as? Int ?? 99) <= 1, "\(s)")
                #expect((s["error_distance_min"] as? Double ?? 0) >= 25, "\(s)")
            }
            print("Companion audio report:", tracks)
            // file: two E-AC-3 tracks, start 0, no CodecDelay, language and layout
            let streams = try await ServiceTests.probe(mka)
            #expect(streams.count == 2)
            #expect(streams.map { $0["codec_name"] as? String } == ["eac3", "eac3"])
            #expect(streams.map { $0["channel_layout"] as? String } == ["5.1(side)", "stereo"])
            #expect(streams.map { ($0["tags"] as? [String: Any])?["language"] as? String } == ["eng", "ger"])
            #expect(streams.allSatisfy { ($0["start_time"] as? String).flatMap(Double.init) == 0 && ($0["initial_padding"] as? Int ?? 0) == 0 })
            // 15 s, rounded up to whole frames
            let packets = try await Subprocess(ffprobe!, ["-v", "error", "-select_streams", "a:0", "-count_packets", "-show_entries",
                                                           "stream=nb_read_packets", "-of", "csv=p=0", mka]).run()
            #expect(Int(String(decoding: packets.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) == (15 * 48_000 + 1535) / 1536)
            // gap: clip 2 from 0.5 s, gap 3.0-3.5 s in the clip = 10.5-11.0 s in the playlist, silent there
            let pcm = v + "/gap.f32"
            _ = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-ss", "10.55", "-t", "0.4", "-i", mka, "-map", "0:a:0", "-f", "f32le", pcm]).run()
            let still = try CompanionAudioCheck.readFile(pcm)
            #expect(!still.isEmpty && still.allSatisfy { abs($0) < 0.01 }, "\(still.map(abs).max() ?? -1)")
            #expect(lines.all.contains { $0.contains("self-check passed") })
        }
    }

    /// Deliberately shifted result (10 ms) and a track that is 2 dB quieter: the self-check rejects.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func movedResultDropsThrough() async throws {
        try await ServiceTests.withFolder { v in
            let (data, job) = try await Self.discImageJob(v, gap: false)
            let x = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            x.titleStream = data
            try await ServiceTests.withServer(x) { url in
                let s = ServerConnection(base: url, token: x.token, curl: Subprocess.search("curl")!, workFolder: v + "/arbeit")
                let work = Work(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), input: .stream(s, path: ""),
                                    output: v + "/good.mka", server: s, workFolder: v + "/arbeit/b")
                let e = try await CompanionAudio.run(work, ffmpeg: ffmpeg!, folder: v + "/arbeit/b", nice: false, progress: { _, _ in })
                #expect(e.check.passed, "\(e.check.findings)")
                // shift (480 samples) and make quieter, re-encode like the converter
                let f = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-i", v + "/good.mka", "-filter_complex",
                                                         "[0:a:0]adelay=480S:all=1[a];[0:a:1]volume=-2dB[b]", "-map", "[a]", "-map", "[b]",
                                                         "-c:a", "eac3", "-b:a", "640k", "-f", "matroska", v + "/bad.mka"]).run()
                #expect(f.status == 0, "\(f.errorText)")
                let plan = try CompanionAudio.plan(job)
                let b = try [CompanionAudio.allocation("5.1(side)"), CompanionAudio.allocation("stereo")]
                let source = try CompanionAudio.Source(a: work, plan: plan)
                try FileManager.default.createDirectory(atPath: v + "/arbeit/p", withIntermediateDirectories: true)
                let report = try await CompanionAudioCheck.check(plan: plan, allocations: b, audioFile: v + "/bad.mka", source: source,
                                                                   ffmpeg: ffmpeg!, folder: v + "/arbeit/p") { _, _ in }
                #expect(!report.passed)
                #expect(report.findings.contains { $0.contains("Track 1") && $0.contains("Offset") }, "\(report.findings)")
                #expect(report.findings.contains { $0.contains("Track 2") && $0.contains("Level -2") }, "\(report.findings)")
                // 480 samples (ffmpeg 7+: exact, or with the encoder's 256 lead-in samples); ffmpeg 6.1 measures 496
                #expect(report.tracks[0].offsetMax.map { abs($0 - 480) <= 20 || abs($0 - 480 - 256) <= 20 } == true, "\(report.tracks[0])")
            }
        }
    }

    /// File (MKV) with 7.1 (FLAC): downmix to 5.1 with -3 dB per side and back channel, check passed.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func fileWith71() async throws {
        try await ServiceTests.withFolder { v in
            let movie = v + "/source/Filme/Film (2020).mkv"
            let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24:d=6", "-f", "lavfi", "-i", Self.audio(3),
                                                     "-filter_complex", "[1:a]pan=7.1|FL=c0|FR=0.9*c0|FC=0.5*c0|LFE=0.2*c0|BL=0.6*c0|BR=0.3*c0|SL=0.2*c0|SR=0.6*c0[a]",
                                                     "-t", "6", "-map", "0:v", "-map", "[a]", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "flac",
                                                     "-metadata:s:a:0", "language=ger", "-metadata:s:a:0", "title=German 7.1", movie]).run()
            #expect(e.status == 0, "\(e.errorText)")
            let p: [String: JSONValue] = ["companion_audio": .bool(true), "tracks": .list([.whole(1)]), "duration": .number(6),
                                         "track_info": .list([.object(["track": .whole(1), "codec": .text("flac"), "channels": .whole(8), "language": .text("ger"),
                                                                      "label": .text("German 7.1"), "index": .whole(0)])])]
            let a = Job(id: "job-1", kind: .convertAudio, status: .running, fileId: "dat-1", target: ConversionTarget(container: .mka, audio: .eac3),
                            parameter: p, createdAt: "2026-12-13T12:00:00Z")
            let file = ServiceTests.file("Filme/Film (2020).mkv", size: 1000)
            let x = Dummy(job: a, file: file, original: Data())
            x.sourceRoot = v + "/source"
            let lines = Watchlist()
            try await ServiceTests.withServer(x) { url in
                var d = try ServiceTests.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"])
                d.proto = { lines.extra($0) }
                try await d.run(once: true)
            }
            #expect(x.messages.last?.status == .done, "\(x.messages.suffix(2)) \(lines.all.suffix(4))")
            #expect(x.reference == "Filme/Film (2020).eac3.mka")
            let mka = v + "/source/Filme/Film (2020).eac3.mka"
            let s = try await ServiceTests.probe(mka)
            #expect(s.first?["channel_layout"] as? String == "5.1(side)")
            #expect(((s.first?["tags"] as? [String: Any])?["title"] as? String)?.hasPrefix("German 7.1 (Companion audio") == true)
            #expect(lines.all.contains { $0.contains("7.1 becomes 5.1") }, "\(lines.all)")
            // SL = 0.7071*(0.2+0.6) = 0.566 of c0, SR = 0.7071*(0.6+0.3) = 0.636: ratio of the levels
            let pcm = v + "/m.f32"
            _ = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-ss", "1", "-t", "4", "-i", mka, "-f", "f32le", pcm]).run()
            let w = try CompanionAudioCheck.readFile(pcm)
            func rms(_ k: Int) -> Double { var s = 0.0; var i = k; while i < w.count { s += Double(w[i] * w[i]); i += 6 }; return (s / Double(w.count / 6)).squareRoot() }
            let fl = rms(0), sl = rms(4), sr = rms(5)
            #expect(abs(sl / fl - 0.566) < 0.03 && abs(sr / fl - 0.636) < 0.03, "FL \(fl) SL \(sl) SR \(sr)")
        }
    }

    // MARK: Findings from the Pi, 24.12.2026

    /// Encodes `movie` (audio tracks 0..<`tracks`, 5.1) as companion audio in `v` and returns report and hints.
    static func encode(_ movie: String, _ v: String, tracks: Int, duration: Double) async throws -> (CompanionAudio.Outcome, [String]) {
        let info: [JSONValue] = (0..<tracks).map { .object(["track": .whole($0 + 1), "codec": .text("flac"), "channels": .whole(6), "index": .whole($0)]) }
        let job = Job(id: "job-1", kind: .convertAudio, status: .running, fileId: "dat-1", target: ConversionTarget(container: .mka, audio: .eac3),
                      parameter: ["companion_audio": .bool(true), "duration": .number(duration), "track_info": .list(info)], createdAt: "2026-12-24T12:00:00Z")
        let hints = Watchlist()
        let work = Work(job: job, file: ServiceTests.file("Film.mkv", size: 1000), input: .file(movie), output: v + "/out.mka", server: nil,
                        workFolder: v + "/work", hint: { hints.extra($0) })
        let e = try await CompanionAudio.run(work, ffmpeg: ffmpeg!, folder: v + "/work", nice: false, progress: { _, _ in }, hint: { hints.extra($0) })
        return (e, hints.all)
    }

    /// Insidious, Only God Forgives: the format changes inside the track (24 to 16 bit; here 5.1 to stereo, which a small test
    /// file can carry). ffmpeg rebuilds its filters there; the audio file got longer by what had been padded before.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func formatChangeInsideTrack() async throws {
        try await ServiceTests.withFolder { v in
            for (n, layout, offset) in [("a", "5.1(side)|FL=c0|FR=0.8*c0|FC=0.6*c0|LFE=0.3*c0|SL=0.5*c0|SR=0.4*c0", "0"), ("b", "stereo|FL=c0|FR=0.7*c0", "4")] {
                let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", Self.audio(n == "a" ? 1 : 2), "-af", "pan=" + layout, "-t", n == "a" ? "4" : "8",
                                                         "-c:a", "dca", "-strict", "-2", "-b:a", "1509k", "-output_ts_offset", offset, "-muxdelay", "0", "-muxpreload", "0",
                                                         "-f", "mpegts", "-mpegts_m2ts_mode", "1", "-streamid", "0:0x1100", v + "/\(n).m2ts"]).run()
                #expect(e.status == 0, "\(e.errorText)")
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: v + "/a.m2ts")) + Data(contentsOf: URL(fileURLWithPath: v + "/b.m2ts"))
            let job = Job(id: "job-1", kind: .convertAudio, status: .running, fileId: "dat-1", target: ConversionTarget(container: .mka, audio: .eac3), parameter: [
                "companion_audio": .bool(true), "track_info": .list([.object(["track": .whole(1), "codec": .text("dts"), "channels": .whole(6), "pid": .whole(0x1100)])]),
                "parts": .list([.object(["from": .whole(0), "to": .whole(data.count), "one": .whole(0), "off": .whole(12 * 90_000), "start": .whole(0)])]),
            ], createdAt: "2026-12-24T12:00:00Z")
            let x = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            x.titleStream = data
            try await ServiceTests.withServer(x) { url in
                let s = ServerConnection(base: url, token: x.token, curl: Subprocess.search("curl")!, workFolder: v)
                let work = Work(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), input: .stream(s, path: ""), output: v + "/out.mka", server: s, workFolder: v + "/work")
                let e = try await CompanionAudio.run(work, ffmpeg: ffmpeg!, folder: v + "/work", nice: false, progress: { _, _ in })
                #expect(e.check.passed, "\(e.check.findings)")
                #expect(e.check.frame == 375)
            }
        }
    }

    /// Inglourious Basterds: one language is silent at a check position where the other is not. Further positions follow.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func trackSilentAtOnePosition() async throws {
        try await ServiceTests.withFolder { v in
            let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", Self.audio(1).replacingOccurrences(of: ":d=12", with: ":d=100"),
                                                     "-filter_complex", "[0:a]asplit[a][b];[a]pan=5.1(side)|FL=c0|FR=0.8*c0|FC=0.6*c0|LFE=0.3*c0|SL=0.5*c0|SR=0.4*c0[x];"
                                                        + "[b]volume=0:enable='lt(t,21)',pan=5.1(side)|FL=c0|FR=0.8*c0|FC=0.6*c0|LFE=0.3*c0|SL=0.5*c0|SR=0.4*c0[y]",
                                                     "-map", "[x]", "-map", "[y]", "-c:a", "flac", v + "/film.mkv"]).run()
            #expect(e.status == 0, "\(e.errorText)")
            let (o, _) = try await Self.encode(v + "/film.mkv", v, tracks: 2, duration: 100)
            #expect(o.check.passed, "\(o.check.findings)")
            #expect(o.check.tracks.map(\.measured) == [6, 5], "\(o.check.tracks)")
            #expect(o.check.positions.map(\.kind) == ["start", "distributed", "distributed", "distributed", "end", "extra"])
        }
    }

    /// Dunkirk: a source mastered to full scale; the coding raises the peaks. The track is encoded once more, quieter; the other
    /// one keeps its volume.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func clippingEncodedQuieter() async throws {
        try await ServiceTests.withFolder { v in
            let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", Self.audio(1),
                                                     "-filter_complex", "[0:a]asplit[a][b];[a]volume=20dB,aformat=sample_fmts=s16,pan=5.1(side)|FL=c0|FR=c0|FC=c0|LFE=0.3*c0|SL=c0|SR=c0[x];"
                                                        + "[b]pan=5.1(side)|FL=c0|FR=0.8*c0|FC=0.6*c0|LFE=0.3*c0|SL=0.5*c0|SR=0.4*c0[y]",
                                                     "-map", "[x]", "-map", "[y]", "-c:a", "flac", v + "/film.mkv"]).run()
            #expect(e.status == 0, "\(e.errorText)")
            let (o, hints) = try await Self.encode(v + "/film.mkv", v, tracks: 2, duration: 12)
            #expect(o.check.passed, "\(o.check.findings)")
            #expect(hints.contains { $0.contains("Track 1: clipping, encoded once more") }, "\(hints)")
            #expect((o.check.tracks[0].gain ?? 0) <= -1 && o.check.tracks[1].gain == nil, "\(o.check.tracks)")
            #expect((o.check.tracks[0].peak ?? 9) <= 0.5, "\(o.check.tracks[0])")
            // the volume stays with the audio file: whoever adopts it checks against the same
            let plan = try CompanionAudio.Plan(tracks: [.init(track: 1, codec: "flac"), .init(track: 2, codec: "flac")], parts: nil, duration: 12, limits: [0, 576_000])
            #expect(CompanionAudio.gains(of: v + "/out.mka", plan) == [o.check.tracks[0].gain ?? 0, 0])
        }
    }

    /// Volumes for encoding once more: only with nothing but clipping, per track, bounded.
    @Test func quieterOnlyForClipping() {
        func report(_ peaks: [Double], offset: Int = 0, findings: Int) -> CompanionAudioCheck.Report {
            let t = peaks.enumerated().map { k, p in
                CompanionAudioCheck.TrackSpot(track: k + 1, measurement: .init(offset: offset, errorDistance: 30, errorDistanceChannels: [30], level: 0, peak: p, peakSource: 0,
                                                                               over: 100, still: false, levelSource: -10, levelResult: -10), finding: nil)
            }
            return .init(passed: findings == 0, durationExpected: 1, durationIs: 1, frame: 1, parts: 1, tracks: [],
                         positions: [.init(beginning: 0, length: 20, kind: "start", part: 1, tracks: t)], findings: Array(repeating: "x", count: findings), limits: [:])
        }
        #expect(CompanionAudioCheck.quieter(report([2.1, 0.2], findings: 2), [0, 0]) == [-2.6, -1])
        #expect(CompanionAudioCheck.quieter(report([2.1], findings: 1), [-1]) == [-3.6])
        #expect(CompanionAudioCheck.quieter(report([2.1], findings: 2), [0]) == nil)              // another finding besides
        #expect(CompanionAudioCheck.quieter(report([2.1], offset: 480, findings: 1), [0]) == nil) // offset as well
        #expect(CompanionAudioCheck.quieter(report([7], findings: 1), [0]) == nil)
    }

    /// dat-437: a black second without any audio track as the last part: silence there instead of "matches no streams".
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func shortPartWithoutAudio() async throws {
        try await ServiceTests.withFolder { v in
            var (data, job) = try await Self.discImageJob(v, gap: false)
            let e = try await Subprocess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "color=black:s=320x180:r=24000/1001:d=2", "-c:v", "libx264", "-f", "mpegts",
                                                     "-mpegts_m2ts_mode", "1", "-streamid", "0:0x1011", v + "/c3.m2ts"]).run()
            #expect(e.status == 0, "\(e.errorText)")
            let black = try Data(contentsOf: URL(fileURLWithPath: v + "/c3.m2ts"))
            let parts = job.parameter?["parts"]?.list ?? []
            job.parameter?["parts"] = .list(parts + [.object(["from": .whole(data.count), "to": .whole(data.count + black.count), "one": .whole(126_000 + 45_000),
                                                              "off": .whole(126_000 + 138_750), "start": .whole(15 * 90_000)])])
            data += black
            let x = Dummy(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), original: Data())
            x.titleStream = data
            try await ServiceTests.withServer(x) { [job] url in
                let s = ServerConnection(base: url, token: x.token, curl: Subprocess.search("curl")!, workFolder: v)
                let work = Work(job: job, file: Self.discImageFile("Filme/Film (2020).iso"), input: .stream(s, path: ""), output: v + "/out.mka", server: s, workFolder: v + "/work")
                let e = try await CompanionAudio.run(work, ffmpeg: ffmpeg!, folder: v + "/work", nice: false, progress: { _, _ in })
                #expect(e.check.passed, "\(e.check.findings)")
                #expect(e.check.frame == (15 * 48_000 + 50_000 + 1535) / 1536)
            }
        }
    }
}
