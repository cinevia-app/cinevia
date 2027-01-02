import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// `tech` of loose streams (abgleich.md T1) via the tech reader: test media from check/test-media.sh
/// and its loose files; without the files the cases are skipped.
@Suite(.timeLimit(.minutes(3))) struct StreamTechTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized.path
    static let m2ts = root + "/check/test-media/h264-1080p23976-sdr-m2ts.m2ts"
    static let vob = TestMedia.loose + "/ntsc_2997.vob"

    static func size(_ p: String) -> UInt64 { (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? UInt64) ?? 0 }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: m2ts)))
    func m2tsWithAudioAndLanguages() async throws {
        let e = try await TechnicalReader.readInto(path: Self.m2ts, size: Self.size(Self.m2ts))
        let t = e.tech
        #expect(t.container == .m2ts && t.duration == 10.01 && (t.bitrate ?? 0) > 0)
        // Square pixels (SPS VUI): display size equals the resolution (server session 17)
        #expect(t.video == Tech.Video(codec: .h264, profile: "high", width: 1920, height: 1080, frameRate: 23.976,
                                         interlaced: false, hdr: [.sdr], displayWidth: 1920, displayHeight: 1080, aspectRatio: "16:9"))
        #expect(t.audio.map(\.codec) == [.ac3, .ac3, .eac3])
        #expect(t.audio.map(\.channels) == [6, 2, 2])
        #expect(t.audio.map(\.language) == ["ger", "eng", "fre"])
        #expect(t.audio.map(\.track) == [0x1100, 0x1101, 0x1102])
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: vob)))
    func vobAsProgramStream() async throws {
        let e = try await TechnicalReader.readInto(path: Self.vob, size: Self.size(Self.vob))
        let t = e.tech
        #expect(t.container == .mpegPs && abs((t.duration ?? 0) - 20) < 0.1)
        #expect(t.video?.codec == .mpeg2 && t.video?.width == 720 && t.video?.height == 480 && t.video?.frameRate == 29.97)
        #expect(t.audio.map(\.codec) == [.ac3] && t.audio.first?.channels == 2)
    }

    @Test func noStreamRemainsContainer() async throws {
        let p = NSTemporaryDirectory() + "none-\(UUID().uuidString).ts"
        try Data(repeating: 0x11, count: 4096).write(to: URL(fileURLWithPath: p))
        defer { try? FileManager.default.removeItem(atPath: p) }
        let e = try await TechnicalReader.readInto(path: p, size: 4096)
        #expect(e.tech.container == .m2ts && e.tech.video == nil && e.tech.duration == nil)
    }

    static let pulldown = TestMedia.loose + "/ntsc_pulldown.vob"
    static let fields = TestMedia.loose + "/ntsc_fields.vob"

    /// Soft pulldown in a loose VOB: signal 29.97, film 23.976, progressive; real fields stay interlaced.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: pulldown)))
    func pulldownInVOB() async throws {
        let p = try await TechnicalReader.readInto(path: Self.pulldown, size: Self.size(Self.pulldown))
        #expect(p.tech.video?.movieFrameRate == 23.976 && p.tech.video?.interlaced == false, "\(String(describing: p.tech.video))")
        let h = try await TechnicalReader.readInto(path: Self.fields, size: Self.size(Self.fields))
        #expect(h.tech.video?.movieFrameRate == nil && h.tech.video?.interlaced == true, "\(String(describing: h.tech.video))")
    }

    /// Catalogs from before the pulldown was found at every bitrate: NTSC program streams without a film rate are read once more, nothing else.
    @Test func ntscReadOnceMore() async throws {
        try await withTempDirectory { v in
            let q = v + "/q", video = #"{"codec":"mpeg2","width":720,"height":H,"frame_rate":29.97R}"#
            let files = [("fields.vob", "480", ""), ("disc.iso", "480", ""), ("film.vob", "480", #","movie_frame_rate":23.976"#), ("pal.vob", "576", ""), ("remux.mkv", "480", "")]
            for (i, f) in files.enumerated() { try writeFile(q + "/" + f.0, [UInt8](repeating: UInt8(i), count: i + 1)) }
            var k = try Catalog(path: v + "/catalog.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            for f in files {
                let tech = #"{"container":"vob","video":"# + video.replacing("H", with: f.1).replacing("R", with: f.2) + "}"
                try k.db.run("UPDATE variant SET tech = '\(tech)' WHERE place IN (SELECT id FROM file WHERE path = '\(f.0)')")
            }
            func again() throws -> [String] {
                try k.db.run("UPDATE file SET tech_status = 'read'")
                k = try Catalog(path: v + "/catalog.sqlite")
                return try k.db.texts("SELECT path FROM file WHERE tech_status IS NULL AND ? ORDER BY path", "1")
            }
            #expect(try again() == [])
            try k.db.run("DELETE FROM meta WHERE key = 'pulldown_bitrate'")
            #expect(try again() == ["disc.iso", "fields.vob"])
            #expect(try again() == [])
        }
    }

    /// DVD disc image: interlacing and pulldown from VTS_01_1.VOB. The mini DVD (PAL) once as generated and once
    /// with the pulldown VOB in the same place (the IFO still says 25 frames/s: no 3:2, but progressive).
    @Test(.enabled(if: FileManager.default.fileExists(atPath: pulldown)))
    func dvdDiscImageSampling() async throws {
        let fm = FileManager.default
        let o = NSTemporaryDirectory() + "dvd-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: o) }
        func discImage(_ vob: String?) async throws -> Tech.Video? {
            let d = o + "/q" + (vob == nil ? "1" : "2")
            try fm.createDirectory(atPath: d, withIntermediateDirectories: true)
            try fm.copyItem(atPath: Self.root + "/check/test-media/dvd-pal-two-chapters/VIDEO_TS", toPath: d + "/VIDEO_TS")
            if let vob {
                try fm.removeItem(atPath: d + "/VIDEO_TS/VTS_01_1.VOB")
                try fm.copyItem(atPath: vob, toPath: d + "/VIDEO_TS/VTS_01_1.VOB")
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["makehybrid", "-quiet", "-udf", "-o", d + ".iso", d]
            try p.run()
            await p.finished()
            return try await TechnicalReader.readInto(path: d + ".iso", size: Self.size(d + ".iso")).tech.video
        }
        let pal = try await discImage(nil)
        #expect(pal?.frameRate == 25 && pal?.interlaced != nil && pal?.movieFrameRate == nil, "\(String(describing: pal))")
        let pd = try await discImage(Self.pulldown)
        #expect(pd?.interlaced == false && pd?.movieFrameRate == nil, "\(String(describing: pd))")
    }

    /// Hard telecine (server session 19): NTSC DVD from `dvd.py --hard-telecine` (300 frames 29.97i with
    /// burned-in 3:2, without repeat_first_field). The server sees interlacing without `movie_frame_rate`, so
    /// `interlaced: true`; that it is telecine is only detected by the converter with `idet`.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")
                   && testTool("ffmpeg") != nil))
    func dvdHardTelecine() async throws {
        let fm = FileManager.default
        let o = NSTemporaryDirectory() + "telecine-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: o) }
        try fm.createDirectory(atPath: o, withIntermediateDirectories: true)
        func run(_ program: String, _ args: [String]) async throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: program)
            p.arguments = args
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = (environment["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            p.environment = environment
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            await p.finished()
            return p.terminationStatus
        }
        #expect(try await run("/usr/bin/python3", ["-I", Self.root + "/check/tools/dvd.py", "--hard-telecine", o + "/q"]) == 0)
        #expect(try await run("/usr/bin/hdiutil", ["makehybrid", "-quiet", "-udf", "-o", o + "/telecine.iso", o + "/q/dvd-ntsc-hard-telecine"]) == 0)
        let t = try await TechnicalReader.readInto(path: o + "/telecine.iso", size: Self.size(o + "/telecine.iso")).tech
        let v = try #require(t.video)
        #expect(v.frameRate == 29.97 && v.interlaced == true && v.movieFrameRate == nil && v.width == 720 && v.height == 480, "\(v)")
        #expect(abs((t.duration ?? 0) - 10.01) < 0.05, "\(String(describing: t.duration))")
    }

    /// Wrong IFO duration (server session 19): `dvd.py --wrong-ifo-duration` (stream 10 s, PGC 12 s). The
    /// server takes the IFO duration; only the converter measures the stream (self-check against the stream).
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")
                   && testTool("ffmpeg") != nil))
    func dvdWrongIFODuration() async throws {
        let fm = FileManager.default
        let o = NSTemporaryDirectory() + "ifo-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: o) }
        try fm.createDirectory(atPath: o, withIntermediateDirectories: true)
        for (program, args) in [("/usr/bin/python3", ["-I", Self.root + "/check/tools/dvd.py", "--wrong-ifo-duration", o + "/q"]),
                                 ("/usr/bin/hdiutil", ["makehybrid", "-quiet", "-udf", "-o", o + "/ifo.iso", o + "/q/dvd-pal-wrong-ifo-duration"])] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: program)
            p.arguments = args
            p.environment = ["PATH": (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            await p.finished()
            #expect(p.terminationStatus == 0, "\(program)")
        }
        let t = try await TechnicalReader.readInto(path: o + "/ifo.iso", size: Self.size(o + "/ifo.iso")).tech
        #expect(abs((t.duration ?? 0) - 12) < 0.05 && t.video?.frameRate == 25, "\(String(describing: t.duration))")
    }

    /// Blu-ray disc image from `bdmv-two-clips` (hdiutil, macOS only): channel count from the clip, not from the CLPI.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: root + "/check/test-media/bdmv-two-clips/BDMV")
                   && FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func blurayChannelsFromTheClip() async throws {
        let o = NSTemporaryDirectory() + "bd-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: o, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: o) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-o", o + "/two.iso", Self.root + "/check/test-media/bdmv-two-clips"]
        try p.run()
        await p.finished()
        let e = try await TechnicalReader.readInto(path: o + "/two.iso", size: Self.size(o + "/two.iso"))
        #expect(e.tech.audio.map(\.channels) == [6, 2] && e.tech.audio.map(\.language) == ["ger", "eng"])
    }
}
