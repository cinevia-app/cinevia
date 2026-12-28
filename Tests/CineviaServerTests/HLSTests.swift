@testable import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")

/// HLS remux against an MKV made with ffmpeg (H.264 with B-frames, AC-3, E-AC-3 5.1, AAC, 20 s).
@Suite("HLS remux", .enabled(if: ffmpeg != nil), .timeLimit(.minutes(3)))
struct HLSTests {
    /// Major version of ffmpeg ("ffmpeg version 6.1.1-3ubuntu5 ..." -> 6); unknown: 99.
    static func ffmpegMain() async throws -> Int {
        let p = Process(), off = Pipe()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-version"]
        p.standardOutput = off
        try p.run()
        await p.finished()
        let text = String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let m = text.firstMatch(of: /ffmpeg version n?(\d+)\./) else { return 99 }
        return Int(m.1) ?? 99
    }

    static func ff(_ args: [String]) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-y"] + args
        try p.run()
        await p.finished()
        #expect(p.terminationStatus == 0)
    }

    /// Audio 256 samples shorter than 20 s (`atrim`): after the AC-3 encoder's priming, ffmpeg 9.1 pads one more frame
    /// (626 instead of 625); this way every version yields 625 (AC-3/E-AC-3) and 939 (AAC).
    static func testMovie(_ folder: String) async throws -> String {
        let path = folder + "/Testfilm (2024).mkv"
        try await ff(["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24000/1001", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                "-t", "20", "-map", "0", "-map", "1", "-map", "1", "-map", "1", "-c:v", "libx264", "-g", "48", "-bf", "3", "-pix_fmt", "yuv420p",
                "-c:a:0", "ac3", "-c:a:1", "eac3", "-ac:a:1", "6", "-c:a:2", "aac", "-af", "atrim=end_sample=959744",
                "-metadata:s:a:0", "language=ger", "-metadata:s:a:1", "language=eng", "-metadata:s:a:2", "language=fra", path])
        return path
    }

    static func folder() throws -> String {
        let o = NSTemporaryDirectory() + "hls-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: o, withIntermediateDirectories: true)
        return o
    }

    /// Content of box `type` (first occurrence) in MP4 bytes.
    static func box(_ type: String, in b: [UInt8]) -> [UInt8]? {
        let t = Array(type.utf8)
        guard b.count > 8 else { return nil }
        for i in 4..<(b.count - 4) where Array(b[i..<(i + 4)]) == t {
            let g = Int(b[i - 4]) << 24 | Int(b[i - 3]) << 16 | Int(b[i - 2]) << 8 | Int(b[i - 1])
            guard g >= 8, i - 4 + g <= b.count else { continue }
            return Array(b[(i + 4)..<(i - 4 + g)])
        }
        return nil
    }

    /// Server session 45 (brief 39 item 3): the index survives the idle period, the next start does not rebuild it.
    @Test func indexRemainsOverDenIdle() async throws {
        let o = try Self.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let path = try await Self.testMovie(o)
        let g = try #require(Posix.info(path))
        let a = HLS.Store()
        let first = try await a.index(path, size: g.size, changed: 1)
        let now = RequestLimit.clock()
        #expect(await a.empty(afterIdle: 300, now: now + 3600) == 0)
        let s = try #require(await a.savedStates(now: now + 3600).first)
        #expect(s.items == 1 && (s.bytes ?? 0) > 0 && (s.bytes ?? 0) < 64 << 10)
        // from the store: the same index even after the file is deleted (no new read)
        try FileManager.default.removeItem(atPath: path)
        let again = try await a.index(path, size: g.size, changed: 1)
        #expect(again.sections == first.sections)
    }

    @Test func indexSegmentsAndFrame() async throws {
        let o = try Self.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let path = try await Self.testMovie(o)
        let l = try LocalFile(path: path)
        let i = try await HLS.index(l)
        #expect(i.audio.map(\.codecs) == ["ac-3", "ec-3", "mp4a.40.2"] && i.audio.map(\.track.number) == [2, 3, 4])
        #expect(i.videoCodecs.hasPrefix("avc1.64"))
        // keyframe every 48 frames (2.002 s): sections from 0, 6.006, 12.012, 18.018 s
        #expect(i.sections.map { i.ns($0.start) / 1_000_000 } == [0, 6006, 12012, 18018])
        #expect((20000...20030).contains(i.sections.last.map { i.ns($0.end) / 1_000_000 } ?? 0))

        // every picture and frame exactly once: count the concatenated segments with ffprobe
        func count(_ prefix: String) async throws -> Int {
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
            // AC-3 appends an empty field ("625,")
            let text = String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return Int(text.split(whereSeparator: { $0 == "," || $0.isNewline }).first ?? "") ?? -1
        }
        #expect(try await count("v") == 480)       // 20 s * 23.976
        #expect(try await count("a2") == 625)      // AC-3, 1536 samples
        #expect(try await count("a3") == 625)      // E-AC-3
        #expect(try await count("a4") == 939)      // AAC, 1024 samples

        // dac3 and dec3 as ffmpeg writes them into MP4
        try await Self.ff(["-i", path, "-map", "0:1", "-c", "copy", o + "/ac3.mp4"])
        try await Self.ff(["-i", path, "-map", "0:2", "-c", "copy", o + "/eac3.mp4"])
        let ac3 = Array(try Data(contentsOf: URL(fileURLWithPath: o + "/ac3.mp4")))
        let eac3 = Array(try Data(contentsOf: URL(fileURLWithPath: o + "/eac3.mp4")))
        #expect(Self.box("dac3", in: try HLS.initSegment(i, "a2")) == Self.box("dac3", in: ac3))
        let our = try #require(Self.box("dec3", in: try HLS.initSegment(i, "a3"))), its = try #require(Self.box("dec3", in: eac3))
        // data_rate (13 bits) and the substream fields; ffmpeg reads bsmod deeper from the frame. ffmpeg 6.1.1
        // (Ubuntu 24.04) wrote dec3 differently (not reproducible with 6.1.7): there only fscod, bsid, acmod and lfeon.
        if try await Self.ffmpegMain() >= 7 {
            // ffmpeg 7.1 appends a zero byte (reserved)
            #expect(our.count == 5 && its.count >= 5 && its.dropFirst(5).allSatisfy { $0 == 0 })
            #expect(our[0] == its[0] && our[1] & 0xF8 == its[1] & 0xF8 && our[2] == its[2] && our[3] & 0x1F == its[3] & 0x1F)
        } else {
            #expect(our.count >= 5 && its.count >= 5 && our[2] & 0xFE == its[2] & 0xFE && our[3] & 0x0F == its[3] & 0x0F, "\(our) \(its)")
        }

        // Playlists
        let m = HLS.master(i, File(id: "dat-1", titleId: "tit-1", kind: .mkv, role: .original, locations: [],
                                    tech: Tech(duration: 20, bitrate: 1_000_000, container: .mkv,
                                                     video: .init(codec: .h264, width: 640, height: 360, frameRate: 23.976, hdr: []))),
                           access: "z1_x")
        #expect(m.contains(#"LANGUAGE="de""#) && m.contains(#"URI="a2.m3u8?access=z1_x""#) && m.contains(#"CODECS="\#(i.videoCodecs),ec-3",AUDIO="audio-ec-3""#))   // language-check: german-data
        #expect(m.contains("VIDEO-RANGE=SDR") && m.contains("FRAME-RATE=23.976"))
        let v = HLS.playlist(i, prefix: "v", access: nil)
        #expect(v.contains("#EXT-X-MAP:URI=\"v-init.mp4\"") && v.contains("#EXTINF:6.006,\nv-0.m4s\n") && v.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    @Test func standardAudioAfterLanguage() {
        func audio(_ language: String, standard: Bool = false) -> HLS.AudioTrack {
            var m = MatroskaTrack()
            m.language = language
            m.standard = standard
            return HLS.AudioTrack(track: m, codec: .ac3, samplesPerFrame: 1536, item: [], codecs: "ac-3")
        }
        let l = [audio("eng", standard: true), audio("ger"), audio("fre")]
        #expect(HLS.standardAudio(l, languages: ["de"]) == 1)
        #expect(HLS.standardAudio(l, languages: ["it", "fr-CA"]) == 2)
        #expect(HLS.standardAudio(l, languages: []) == 0)
        #expect(HLS.standardAudio([audio("ger"), audio("eng", standard: true)], languages: ["ja"]) == 1)   // language-check: german-data
    }

    /// Companion audio for one language only: its E-AC-3 group must not come first for everyone.
    @Test func groupOrderAfterLanguage() {
        func audio(_ language: String, _ codecs: String, _ channels: Int) -> HLS.AudioTrack {
            var m = MatroskaTrack()
            m.language = language
            m.audio = .init()
            m.audio?.channels = channels
            return HLS.AudioTrack(track: m, codec: codecs == "ec-3" ? .eac3 : .ac3, samplesPerFrame: 1536, item: [], codecs: codecs)
        }
        // Tenet: German companion audio, English AC-3 5.1, German AC-3 stereo (audio description)
        let g = ["ec-3": [audio("ger", "ec-3", 6)], "ac-3": [audio("eng", "ac-3", 6), audio("ger", "ac-3", 2)]]
        #expect(HLS.groupOrder(g, languages: ["de", "en"]) == ["ec-3", "ac-3"])
        #expect(HLS.groupOrder(g, languages: ["en", "de"]) == ["ac-3", "ec-3"])
        #expect(HLS.groupOrder(g, languages: []) == ["ec-3", "ac-3"] && HLS.groupOrder(g, languages: ["ja"]) == ["ec-3", "ac-3"])   // language-check: german-data
        // E-AC-3 stereo next to AC-3 5.1 of the same language: the surround track first
        let h = ["ec-3": [audio("ger", "ec-3", 2)], "ac-3": [audio("ger", "ac-3", 6)]]
        #expect(HLS.groupOrder(h, languages: ["de"]) == ["ac-3", "ec-3"])
    }

    @Test func namesAndCodecs() {
        #expect(HLS.part("master.m3u8") == .master && HLS.part("a3.m3u8") == .playlist("a3"))
        #expect(HLS.part("v-init.mp4") == .initSegment("v") && HLS.part("a12-140.m4s") == .segment("a12", 140))
        #expect(HLS.part("v-x.m4s") == nil && HLS.part("x.ts") == nil)
        // hvcC Main 10, level 5.1, high tier off: profile 2, compatibility 0x20000000, constraint 0xB0

        var hvcc = [UInt8](repeating: 0, count: 23)
        hvcc[1] = 0x22; hvcc[2] = 0x20; hvcc[6] = 0xB0; hvcc[12] = 153
        #expect(HLS.hevcCodecs(hvcc) == "hvc1.2.4.H153.B0")
        #expect(String(format3: 6.006) == "6.006" && String(format3: 6) == "6" && String(format3: 23.976) == "23.976" && String(format3: 0.5) == "0.5")
        #expect(LanguageCode.normalize("deu") == "ger" && LanguageCode.normalize("en-US") == "eng" && LanguageCode.equal("fre", "fr"))
        #expect(LanguageCode.twoLetters("ger") == "de" && LanguageCode.twoLetters("wel") == "cy")
        #expect(AC3.asc(sampleRate: 48000, channels: 2) == [0x11, 0x90])
    }
}
