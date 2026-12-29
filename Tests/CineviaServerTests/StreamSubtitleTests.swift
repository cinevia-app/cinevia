@testable import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let testMedia = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../check/test-media").standardized.path

/// Bitmap subtitles from DVD/Blu-ray disc images and transport streams (server session 27): parser with
/// hand-built streams in odd-sized pieces, the store with 503 and limit, and end to end with the
/// test media `dvd-pal-subtitles` and `bdmv-subtitles` as UDF images plus a loose M2TS clip.
@Suite("Bitmap subtitles from streams", .timeLimit(.minutes(5)))
struct StreamSubtitleTests {
    typealias H = HTTPTests

    static func pes(_ id: UInt8, pts: Int64?, _ use: [UInt8]) -> [UInt8] {
        let header: [UInt8] = pts.map { Subtitle.ptsField(UInt64($0)) } ?? []
        let length = 3 + header.count + use.count
        return [0, 0, 1, id, UInt8(length >> 8), UInt8(length & 0xFF), 0x81, pts == nil ? 0 : 0x80, UInt8(header.count)] + header + use
    }

    /// PES into 192-byte M2TS packets; the last one with stuffing bytes in the adaptation field.
    static func ts(_ pid: Int, _ pes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var rest = pes[...]
        var first = true
        while !rest.isEmpty {
            let piece = rest.prefix(184)
            rest = rest.dropFirst(piece.count)
            var p: [UInt8] = [0, 0, 0, 0, 0x47, UInt8(pid >> 8) | (first ? 0x40 : 0), UInt8(pid & 0xFF)]
            if piece.count < 184 {
                let af = 183 - piece.count
                p += [0x30] + [UInt8(af)] + (af > 0 ? [0x00] + [UInt8](repeating: 0xFF, count: af - 1) : [])
            } else {
                p += [0x10]
            }
            out += p + piece
            first = false
        }
        return out
    }

    static func parse(_ z: inout StreamSubtitle.Parser, _ b: [UInt8], piece: Int) -> [StreamSubtitle.Discovery] {
        var r: [StreamSubtitle.Discovery] = []
        var i = 0
        while i < b.count {
            let n = min(piece, b.count - i)
            r += z.fodder(Array(b[i..<(i + n)]), fromPoint: UInt64(i))
            i += n
        }
        return r + z.end()
    }

    @Test func programStreamWithNavAndVideo() throws {
        // Section 1: NAV pack with vobu_s_ptm 36000, video 45000; section 2: only video 900000
        // SubtitleTests.spu appends a byte after the stated size; the parser takes only the size
        let spu = Array(SubtitleTests.spu(1).dropLast())
        var large = (0..<5000).map { UInt8(truncatingIfNeeded: $0 * 7) }
        large[0] = UInt8(5000 >> 8); large[1] = UInt8(5000 & 0xFF)
        func sub(_ start: Int64, _ d: [UInt8]) throws -> [UInt8] {
            try Subtitle.vobsub(.init(codecID: "S_VOBSUB", codecPrivate: nil, language: nil, items: [.init(start: start, end: start, data: d)])).sub
        }
        // NAV: private stream 2 without PES header extension, PCI (substream 0) with vobu_s_ptm at byte 12
        let pci: [UInt8] = [0x00] + [UInt8](repeating: 0, count: 12) + [0, 0, 0x8C, 0xA0] + [UInt8](repeating: 0, count: 40)
        let nav = Subtitle.packHeader(scr: 0) + [0, 0, 1, 0xBF, 0, UInt8(pci.count)] + pci
        var a1 = nav + Subtitle.packHeader(scr: 0) + Self.pes(0xE0, pts: 45_000, [0, 0, 1, 0xB3]) + (try sub(2_000_000_000, spu))
        a1 += [UInt8](repeating: 0, count: (2048 - a1.count % 2048) % 2048)
        let a2 = Subtitle.packHeader(scr: 0) + Self.pes(0xE0, pts: 900_000, [0, 0, 1, 0xB3]) + (try sub(11_000_000_000, large))
        // substream 0x21 with track 0x20 in the stream: nothing
        let b = a1 + a2
        let sections = [StreamSubtitle.Segment(from: 0, to: UInt64(a1.count), startNs: 0),
                          .init(from: UInt64(a1.count), to: UInt64(b.count), startNs: 6_000_000_000)]
        for piece in [b.count, 777, 2048, 13] {
            var z = StreamSubtitle.Parser(kind: .ps, tracks: [0x20], sections: sections)
            let f = Self.parse(&z, b, piece: piece)
            #expect(f.map(\.data) == [spu, large], "piece \(piece)")
            #expect(f.map(\.pts) == [180_000, 990_000] && f.map(\.section) == [0, 1])
            #expect(z.anchor == [36_000, 900_000], "NAV before video, otherwise video")
            let times = f.map { StreamSubtitle.time($0, sections, anchor: z.anchor, fallback: nil) }
            #expect(times == [1_600_000_000, 7_000_000_000])
        }
        var z = StreamSubtitle.Parser(kind: .ps, tracks: [0x21], sections: sections)
        #expect(Self.parse(&z, b, piece: 4096).isEmpty)
    }

    @Test func transportStreamWithDisplaySets() throws {
        let pid = 0x1200
        func seg(_ t: UInt8, _ d: [UInt8]) -> [UInt8] { [t, UInt8(d.count >> 8), UInt8(d.count & 0xFF)] + d }
        let pcs = seg(0x16, [0x07, 0x80, 0x04, 0x38, 0x10, 0, 1, 0x80, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
        let empty = seg(0x16, [0x07, 0x80, 0x04, 0x38, 0x10, 0, 2, 0x00, 0, 0, 0])
        let ods = seg(0x15, [UInt8](repeating: 9, count: 600))
        let end = seg(0x80, [])
        // set 1 across three PES (ffmpeg: one segment per PES), set 2 in one PES, video in between
        var b = Self.ts(0x1011, Self.pes(0xE0, pts: 900_000, [0, 0, 1, 9]))
        b += Self.ts(pid, Self.pes(0xBD, pts: 990_000, pcs)) + Self.ts(pid, Self.pes(0xBD, pts: 990_001, ods)) + Self.ts(pid, Self.pes(0xBD, pts: 990_002, end))
        b += Self.ts(0x1100, Self.pes(0xC0, pts: 1_000_000, [UInt8](repeating: 1, count: 300)))
        b += Self.ts(pid, Self.pes(0xBD, pts: 1_080_000, empty + end))
        let sections = [StreamSubtitle.Segment(from: 0, to: UInt64(b.count), startNs: 0)]
        for piece in [b.count, 1000, 192, 77] {
            var z = StreamSubtitle.Parser(kind: .ts(packet: 192, start: 0), tracks: [pid], sections: sections)
            let f = Self.parse(&z, b, piece: piece)
            #expect(f.map(\.data) == [pcs + ods + end, empty + end], "piece \(piece)")
            #expect(f.map(\.pts) == [990_000, 1_080_000] && z.anchor == [900_000])
            #expect(f.map { StreamSubtitle.time($0, sections, anchor: z.anchor, fallback: nil) } == [1_000_000_000, 2_000_000_000])
        }
        // Blu-ray: only between IN and OUT; a clearing set after OUT ends at the section end
        let bd = [StreamSubtitle.Segment(from: 0, to: UInt64(b.count), startNs: 5_000_000_000, origin: 900_000, one: 900_000, off: 1_035_000)]
        var z = StreamSubtitle.Parser(kind: .ts(packet: 192, start: 0), tracks: [pid], sections: bd)
        let f = Self.parse(&z, b, piece: 4096)
        #expect(f.map { StreamSubtitle.time($0, bd, anchor: z.anchor, fallback: nil) } == [6_000_000_000, 6_500_000_000])
        var late = bd
        late[0].off = 950_000
        #expect(StreamSubtitle.time(f[0], late, anchor: z.anchor, fallback: nil) == nil)
        #expect(StreamSubtitle.distance(StreamSubtitle.ptsMask - 10, 20) == 31)
    }

    /// Store: first call 503 (`beingRead`), then from disk; errors stay for 10 minutes;
    /// the limit evicts the oldest title.
    @Test func storeWith503AndLimit() async throws {
        try await withTempDirectory { v in
            let spu = Array(SubtitleTests.spu(1).dropLast())
            let stream = try Subtitle.vobsub(.init(codecID: "S_VOBSUB", codecPrivate: nil, language: nil,
                                                items: [.init(start: 1_000_000_000, end: 0, data: spu)])).sub
            let job: @Sendable () async throws -> StreamSubtitle.Job = {
                try await Task.sleep(for: .milliseconds(300))
                return .init(reader: MemoryReader(stream), kind: .ps, sections: [.init(from: 0, to: UInt64(stream.count), startNs: 0, origin: 0)],
                             tracks: [.init(identifier: 0x20, codecID: "S_VOBSUB", codecPrivate: Array("size: 720x576\n".utf8), language: "ger")])
            }
            let store = StreamSubtitle.Store(folder: v + "/ut", limit: 1, waitFor: .zero)
            await #expect(throws: StreamSubtitle.Problem.beingRead(fraction: 0, before: 0)) { try await store.track("a", identifier: 0x20, job: job) }
            // up to 150 s (formerly 5 s, then 60 s): under load the background read takes longer; the test checks the path, not the time
            var s: Subtitle.MediaTrack?
            let to = ContinuousClock.now + .seconds(150)
            while s == nil, ContinuousClock.now < to {
                try await Task.sleep(for: .milliseconds(50))
                s = try? await store.track("a", identifier: 0x20, job: job)
            }
            let track = try #require(s)
            #expect(track.codecID == "S_VOBSUB" && track.language == "ger" && track.items.map(\.data) == [spu])
            #expect(track.items.map(\.start) == [1_000_000_000] && track.codecPrivate == Array("size: 720x576\n".utf8))
            // unknown track of the finished title: empty
            #expect(try await store.track("a", identifier: 0x21, job: job).items.isEmpty)
            // second title: the first is evicted because of the limit
            // `waitFor` is an upper bound: the title is done after a little over 0.3 s; under load (CI 31706) 10 s were not enough
            let patient = StreamSubtitle.Store(folder: v + "/ut", limit: 1, waitFor: .seconds(60))
            _ = try await patient.track("b", identifier: 0x20, job: job)
            #expect(Posix.info(patient.directory("a")) == nil && Posix.info(patient.directory("b") + "/done") != nil)
            // error in the job: failed, also the next time
            struct Broken: Error {}
            await #expect(throws: StreamSubtitle.Problem.failed("Broken()")) {
                try await patient.track("c", identifier: 0x20) { throw Broken() }
            }
            await #expect(throws: StreamSubtitle.Problem.failed("Broken()")) {
                try await patient.track("c", identifier: 0x20, job: job)
            }
        }
    }

    static func iso(_ folder: String, _ target: String) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-o", target, "-default-volume-name", "T", testMedia + "/" + folder]
        try await p.runLet()
        #expect(p.terminationStatus == 0)
    }

    struct Expected: Decodable {
        struct MediaTrack: Decodable {
            var language: String
            var resolution: [Int]
            var displays: [Display]
        }
        struct Display: Decodable { var start: Double; var end: Double; var x: Int; var y: Int; var width: Int; var height: Int }
        var subtitles: [MediaTrack]
    }

    /// RGBA of a pixel in the server's palette PNG.
    static func color(_ png: [UInt8], _ x: Int, _ y: Int) throws -> [UInt8] {
        let header = try #require(BitmapSubtitleTests.chunk(png, "IHDR"))
        let b = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
        let lines = try Inflate.zlib(try #require(BitmapSubtitleTests.chunk(png, "IDAT")))
        let i = Int(lines[y * (b + 1) + 1 + x])
        let plte = try #require(BitmapSubtitleTests.chunk(png, "PLTE")), trns = try #require(BitmapSubtitleTests.chunk(png, "tRNS"))
        return [plte[3 * i], plte[3 * i + 1], plte[3 * i + 2], trns[i]]
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")
                   && FileManager.default.fileExists(atPath: testMedia + "/dvd-pal-subtitles")
                   && FileManager.default.fileExists(atPath: testMedia + "/bdmv-subtitles")))
    func fromDiscImagesAndM2TS() async throws {
        try await H.withServer(source: { q in
            try await Self.iso("dvd-pal-subtitles", q + "/dvd.iso")
            try await Self.iso("bdmv-subtitles", q + "/bd.iso")
            try FileManager.default.copyItem(atPath: testMedia + "/bdmv-subtitles/BDMV/STREAM/00000.m2ts", toPath: q + "/loose.m2ts")
        }, adjust: { d, v in d.subtitles = Subtitle.Store(folder: v + "/subtitles") }) { u in
            for (file, medium, ids, format) in [("dvd.iso", "dvd-pal-subtitles", [0x20, 0x21], SubtitleFormat.vobsub),
                                                        ("bd.iso", "bdmv-subtitles", [0x1200, 0x1201], .pgs),
                                                        ("loose.m2ts", "bdmv-subtitles", [0x1200, 0x1201], .pgs)] {
                let expected = try JSONDecoder().decode(Expected.self, from: Data(contentsOf: URL(fileURLWithPath: testMedia + "/\(medium).expected.json")))
                let id = try #require(u.ids[file], "\(u.ids)")
                let list = try await H.curl(u, "/api/v2/files/\(id)/subtitles")
                let tracks = try WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: Data(list.body)).items
                #expect(tracks.map(\.track) == ids && tracks.allSatisfy { $0.format == format && $0.offered == [.images, .raw] }, "\(file)")
                for (n, k) in ids.enumerated() {
                    let base = "/api/v2/files/\(id)/subtitles/\(k)"
                    var plan = try await H.curl(u, base)
                    for _ in 0..<50 where plan.status == 503 {
                        #expect(plan.header["retry-after"] != nil)
                        try await Task.sleep(for: .milliseconds(100))
                        plan = try await H.curl(u, base)
                    }
                    #expect(plan.status == 200, "\(file) \(k): \(String(decoding: plan.body, as: UTF8.self))")
                    let b = try WireProtocol.decoder.decode(SubtitleImages.self, from: Data(plan.body))
                    // the loose clip has only the displays of the playlist's first clip
                    var expectedCues = expected.subtitles[n].displays
                    if file == "loose.m2ts" { expectedCues = expectedCues.filter { $0.start < 6 } }
                    #expect(b.resolution == Resolution(width: expected.subtitles[n].resolution[0], height: expected.subtitles[n].resolution[1]))
                    #expect(b.items.count == expectedCues.count, "\(file) \(k): \(b.items)")
                    for (e, s) in zip(b.items, expectedCues) {
                        #expect(abs(e.start - s.start) < 0.05 && abs(e.end - s.end) < 0.05, "\(file) \(k): \(e.start)-\(e.end) instead of \(s.start)-\(s.end)")
                        #expect(abs(e.x - s.x) <= 2 && abs(e.y - s.y) <= 2 && abs(e.width - s.width) <= 4 && abs(e.height - s.height) <= 4,
                                "\(file) \(k): \(e.x),\(e.y) \(e.width)x\(e.height) instead of \(s.x),\(s.y) \(s.width)x\(s.height)")
                        let png = try await H.curl(u, e.image)
                        #expect(png.status == 200 && png.header["content-type"] == "image/png")
                        // white inside, black outline, both opaque
                        #expect(try Self.color(png.body, e.width / 2, e.height / 2) == [255, 255, 255, 255], "\(file) \(k)")
                        #expect(try Self.color(png.body, 0, e.height / 2) == [0, 0, 0, 255], "\(file) \(k)")
                    }
                    let raw = try await H.curl(u, base + "?format=raw")
                    #expect(raw.status == 200 && raw.body.count > 100)
                    if format == .pgs { #expect(raw.body.prefix(2) == [0x50, 0x47]) } else {
                        let idx = String(decoding: try await H.curl(u, base + "?format=raw&part=idx").body, as: UTF8.self)
                        #expect(idx.contains("size: 720x576") && idx.contains("palette: 000000, ffffff, "), "\(idx)")
                    }
                }
            }
            // on disk: one folder per title with `done`
            let folder = Posix.items(u.base + "/subtitles")
            #expect(folder.count == 3 && folder.allSatisfy { Posix.info(u.base + "/subtitles/\($0)/done") != nil }, "\(folder)")
        }
    }
}
