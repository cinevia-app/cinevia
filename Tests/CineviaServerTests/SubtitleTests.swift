@testable import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")

/// `/files/{id}/subtitles/{track}` (R3): an MKV built with ffmpeg with SRT, ASS, PGS and VobSub.
/// PGS and VobSub are produced with our own writers (`.sup`, `.idx`/`.sub`), ffmpeg muxes them into the
/// MKV, the server reads them back: this way the test checks both directions against a third-party reader.
@Suite("Subtitles", .timeLimit(.minutes(3)))
struct SubtitleTests {
    typealias H = HTTPTests

    @Test func textAfterWebVTT() {
        #expect(Subtitle.time(3_723_004_000_000) == "01:02:03.004")
        #expect(Subtitle.srtText("<font color=\"red\">red</font>\r\ntwo") == "red\ntwo")
        #expect(Subtitle.assText("3,0,Default,,0,0,0,,{\\an8}Top\\NBottom, with comma") == "Top\nBottom, with comma")
        #expect(Subtitle.vttText("<i>a</i> & <b>b</b> <x>") == "<i>a</i> &amp; <b>b</b> &lt;x&gt;")
        let s = Subtitle.MediaTrack(codecID: "S_TEXT/UTF8", codecPrivate: nil, language: "ger", items: [
            .init(start: 1_000_000_000, end: 2_500_000_000, data: Array("Hello\n\nWorld --> there".utf8)),
            .init(start: 3_000_000_000, end: 3_000_000_000, data: Array("empty".utf8)),
        ])
        #expect(Subtitle.webvtt(s) == "WEBVTT\n\n00:00:01.000 --> 00:00:02.500\nHello\nWorld --&gt; there\n\n")
    }

    /// Concurrent requests for the same track read the file only once (run 24: the schedule and
    /// the retry read the same 3 GB file twice side by side).
    @Test func storeReadsOnce() async throws {
        final class Counter: @unchecked Sendable { let l = NSLock(); var n = 0; func more() { l.lock(); n += 1; l.unlock() } }
        let z = Counter()
        let store = Subtitle.Store { _, number, _ in
            z.more()
            try await Task.sleep(for: .milliseconds(200))
            return Subtitle.MediaTrack(codecID: "S_VOBSUB", codecPrivate: nil, language: nil, items: [.init(start: Int64(number), end: 1, data: [])])
        }
        try await withThrowingTaskGroup(of: Subtitle.MediaTrack.self) { g in
            for _ in 0..<5 { g.addTask { try await store.track("/a.mkv", size: 1, changed: 2, number: 3) } }
            for try await s in g { #expect(s.items.first?.start == 3) }
        }
        #expect(z.n == 1)
        _ = try await store.track("/a.mkv", size: 1, changed: 2, number: 3)
        #expect(z.n == 1)
        _ = try await store.track("/a.mkv", size: 1, changed: 2, number: 4)
        #expect(z.n == 2)
    }

    @Test func packsForVobSub() throws {
        let spu = (0..<5000).map { UInt8(truncatingIfNeeded: $0) }
        let s = Subtitle.MediaTrack(codecID: "S_VOBSUB", codecPrivate: Array("size: 720x576\n".utf8), language: "ger",
                                items: [.init(start: 1_000_000_000, end: 2_000_000_000, data: spu)])
        let (sub, idx) = try Subtitle.vobsub(s)
        #expect(sub.count == 3 * 2048)
        #expect(idx == "size: 720x576\n\nid: de, index: 0\ntimestamp: 00:00:01:000, filepos: 000000000\n")
        // PTS 90000 in the first pack, substream 0x20
        #expect(Array(sub[14..<18]) == [0, 0, 1, 0xBD] && sub[22] == 5 && Array(sub[23..<28]) == Subtitle.ptsField(90_000) && sub[28] == 0x20)
    }

    static func pgsRecord(_ k: Int) -> [UInt8] {
        // PCS without objects (clear the picture) and END
        let pcs: [UInt8] = [0x07, 0x80, 0x04, 0x38, 0x10, 0x00, UInt8(k), 0x80, 0x00, 0x00, 0x00]
        return [0x16, 0, UInt8(pcs.count)] + pcs + [0x80, 0, 0]
    }

    static func spu(_ k: Int) -> [UInt8] {
        // 2x2 pixels, display on, off after 1 s
        let pixel: [UInt8] = [0x44, 0x40, 0x44, 0x40]
        let dcsq1Start = 4 + pixel.count
        let dcsq1: [UInt8] = [0, 0, 0, 0, 0x03, 0x01, 0x23, 0x04, 0xFF, 0xF0, 0x05, 0, 0, 1, 0, 0, 1, 0x06, 0, 4, 0, 6, 0x01, 0xFF]
        let dcsq2Start = dcsq1Start + dcsq1.count
        let dcsq2: [UInt8] = [0, 88, UInt8(dcsq2Start >> 8), UInt8(dcsq2Start & 0xFF), 0x02, 0xFF]
        var d1 = dcsq1
        d1[2] = UInt8(dcsq2Start >> 8); d1[3] = UInt8(dcsq2Start & 0xFF)
        let total = dcsq2Start + dcsq2.count
        return [UInt8(total >> 8), UInt8(total & 0xFF), UInt8(dcsq1Start >> 8), UInt8(dcsq1Start & 0xFF)] + pixel + d1 + dcsq2 + [UInt8(k)]
    }

    @Test(.enabled(if: ffmpeg != nil))
    func fromMatroska() async throws {
        let pgs = Subtitle.MediaTrack(codecID: "S_HDMV/PGS", codecPrivate: nil, language: nil,
                                  items: (0..<3).map { .init(start: Int64(1 + 2 * $0) * 1_000_000_000, end: 0, data: Self.pgsRecord($0)) })
        let palette = (0..<16).map { _ in "000000" }.joined(separator: ", ")
        let vob = Subtitle.MediaTrack(codecID: "S_VOBSUB", codecPrivate: Array("size: 720x576\npalette: \(palette)\n".utf8), language: "ger",
                                  items: (0..<3).map { .init(start: Int64(2 + 2 * $0) * 1_000_000_000, end: 0, data: Self.spu($0)) })
        try await H.withServer(source: { q in
            let a = q + "/../raw"
            try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
            try "1\n00:00:01,000 --> 00:00:02,500\n<i>Hello</i> & <font color=\"red\">World</font>\n\n2\n00:00:03,000 --> 00:00:04,000\nSecond\nline\n"
                .write(toFile: a + "/t.srt", atomically: true, encoding: .utf8)
            try """
                [Script Info]
                ScriptType: v4.00+

                [V4+ Styles]
                Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
                Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1

                [Events]
                Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
                Dialogue: 0,0:00:05.00,0:00:06.00,Default,,0,0,0,,{\\an8}Top\\NBottom

                """.write(toFile: a + "/t.ass", atomically: true, encoding: .utf8)
            try Data(try Subtitle.sup(pgs)).write(to: URL(fileURLWithPath: a + "/t.sup"))
            let v = try Subtitle.vobsub(vob)
            try Data(v.sub).write(to: URL(fileURLWithPath: a + "/v.sub"))
            try v.idx.write(toFile: a + "/v.idx", atomically: true, encoding: .utf8)
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25", "-i", a + "/t.srt", "-i", a + "/t.ass", "-i", a + "/t.sup",
                             "-i", a + "/v.idx", "-t", "8", "-map", "0", "-map", "1", "-map", "2", "-map", "3", "-map", "4",
                             "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:s", "copy", "-copyts",
                             "-metadata:s:s:0", "language=ger", "-metadata:s:s:3", "language=ger", q + "/Subtitles (2024).mkv"])
        }) { u in
            let id = try #require(u.ids["Subtitles (2024).mkv"])
            let list = try await H.curl(u, "/api/v2/files/\(id)/subtitles")
            #expect(list.status == 200)
            let tracks = try WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: Data(list.body)).items
            #expect(tracks.map(\.format) == [.srt, .ass, .pgs, .vobsub])
            #expect(tracks.map(\.offered) == [[.webvtt], [.webvtt], [.images, .raw], [.images, .raw]])
            let base = "/api/v2/files/\(id)/subtitles/"

            let srt = try await H.curl(u, base + "\(tracks[0].track)")
            #expect(srt.status == 200 && srt.header["content-type"] == "text/vtt; charset=utf-8")
            #expect(String(decoding: srt.body, as: UTF8.self) == """
                WEBVTT

                00:00:01.000 --> 00:00:02.500
                <i>Hello</i> &amp; World

                00:00:03.000 --> 00:00:04.000
                Second
                line


                """)
            let ass = try await H.curl(u, base + "\(tracks[1].track)?format=webvtt")
            #expect(String(decoding: ass.body, as: UTF8.self) == "WEBVTT\n\n00:00:05.000 --> 00:00:06.000\nTop\nBottom\n\n")

            let sup = try await H.curl(u, base + "\(tracks[2].track)?format=raw")
            #expect(sup.status == 200 && sup.header["content-type"] == "application/x-pgs")
            let supExpected = try Subtitle.sup(pgs)
            #expect(sup.body == supExpected, "\(sup.body.prefix(60)) instead of \(supExpected.prefix(60)), \(sup.body.count) instead of \(supExpected.count)")
            #expect(try await H.curl(u, base + "\(tracks[2].track)?format=webvtt").status == 406)
            #expect(try await H.curl(u, base + "\(tracks[2].track)", ["-H", "Accept: text/vtt"]).status == 406)

            let sub = try await H.curl(u, base + "\(tracks[3].track)?format=raw")
            #expect(sub.status == 200 && sub.header["content-type"] == "application/x-vobsub")
            let idx = try await H.curl(u, base + "\(tracks[3].track)?format=raw&part=idx")
            let idxText = String(decoding: idx.body, as: UTF8.self)
            #expect(idxText.contains("size: 720x576") && idxText.contains("id: de, index: 0"))
            #expect(idxText.contains("timestamp: 00:00:02:000, filepos: 000000000") && idxText.contains("timestamp: 00:00:06:000, filepos: 000001000"))
            // The SPU packets pass through ffmpeg and the server unchanged
            let mkv = try await Subtitle.readInto(try LocalFile(path: u.services.catalog.sources[0].path + "/Subtitles (2024).mkv"), track: tracks[3].track)
            #expect(mkv.items.map(\.data) == vob.items.map(\.data))
            let subExpected = try Subtitle.vobsub(mkv).sub
            #expect(sub.body == subExpected)
            // format=images (default for VobSub): schedule in seconds, a PNG per packet, without a request limit
            let plan = try await H.curl(u, base + "\(tracks[3].track)")
            #expect(plan.status == 200 && plan.header["content-type"] == "application/json")
            let images = try WireProtocol.decoder.decode(SubtitleImages.self, from: Data(plan.body))
            #expect(images.track == tracks[3].track && images.resolution == Resolution(width: 720, height: 576))
            #expect(images.items.map(\.start) == [2, 4, 6] && images.items.map(\.end) == [3.001, 5.001, 7.001])
            #expect(images.items.allSatisfy { $0.width == 2 && $0.height == 2 && $0.x == 0 && $0.forced == nil })
            #expect(try await H.curl(u, base + "\(tracks[3].track)", ["-H", "Accept: application/json"]).header["content-type"] == "application/json")
            let first = try #require(images.items.first)
            #expect(first.image == base + "\(tracks[3].track)/images/\(first.number)")
            let png = try await H.curl(u, first.image)
            #expect(png.status == 200 && png.header["content-type"] == "image/png" && png.body.prefix(4) == [0x89, 0x50, 0x4E, 0x47])
            #expect(try await H.curl(u, first.image).body == png.body)
            #expect(try await H.curl(u, base + "\(tracks[3].track)/images/99").status == 404)
            #expect(try await H.curl(u, base + "\(tracks[3].track)/images/x").status == 404)
            // PGS: the display sets only clear, hence an empty schedule
            let pgsPlan = try await H.curl(u, base + "\(tracks[2].track)")
            #expect(try WireProtocol.decoder.decode(SubtitleImages.self, from: Data(pgsPlan.body)).items.isEmpty)
            #expect(try await H.curl(u, base + "\(tracks[2].track)/images/0").status == 404)
            #expect(try await H.curl(u, base + "\(tracks[0].track)/images/0").status == 406)
            #expect(try await H.curl(u, first.image, register: false).status == 401)
            // Without cues (a pass over all clusters) the same blocks as via CueRelativePosition
            let file = try LocalFile(path: u.services.catalog.sources[0].path + "/Subtitles (2024).mkv")
            for sp in tracks {
                let places = try await Matroska.cuePlaces(file, track: UInt64(sp.track))
                #expect(!places.isEmpty && places.allSatisfy { $0.relative != nil })
                // The route via the cues must hold (ffmpeg writes a CRC-32 before the timestamp,
                // run 24: without this the server read the whole file)
                #expect(try await Matroska.overCues(file, places, track: UInt64(sp.track)) != nil)
                let overCues = try await Matroska.trackBlocks(file, track: UInt64(sp.track))
                #expect(try await Matroska.run(file, track: UInt64(sp.track)) == overCues)
                #expect(overCues.count >= 1)
            }

            #expect(try await H.curl(u, base + "99").status == 404)
            #expect(try await H.curl(u, base + "\(tracks[0].track)?format=gif").status == 400)
            #expect(try await H.curl(u, base + "\(tracks[0].track)", register: false).status == 401)
        }
    }

    /// R4: text subtitles in the HLS remux as `TYPE=SUBTITLES` with WebVTT segments at the video boundaries.
    @Test(.enabled(if: ffmpeg != nil))
    func inHLS() async throws {
        try await H.withServer(source: { q in
            let a = q + "/../raw"
            try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
            var srt = ""
            for k in 0..<10 { srt += "\(k + 1)\n00:00:\(k < 5 ? "0" : "")\(2 * k),500 --> 00:00:\(k < 4 ? "0" : "")\(2 * k + 2),000\nText \(k)\n\n" }
            try srt.write(toFile: a + "/t.srt", atomically: true, encoding: .utf8)
            try "1\n00:00:07,000 --> 00:00:13,000\nAcross the border\n".write(toFile: a + "/f.srt", atomically: true, encoding: .utf8)
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                             "-i", a + "/t.srt", "-i", a + "/f.srt", "-t", "20", "-map", "0", "-map", "1", "-map", "2", "-map", "3",
                             "-c:v", "libx264", "-g", "50", "-pix_fmt", "yuv420p", "-c:a", "aac", "-c:s", "copy",
                             "-metadata:s:s:0", "language=ger", "-metadata:s:s:1", "language=eng", "-disposition:s:1", "forced",
                             q + "/With Subtitles (2024).mkv"])
        }) { u in
            let id = try #require(u.ids["With Subtitles (2024).mkv"])
            let base = "/api/v2/files/\(id)/hls/"
            let master = String(decoding: try await H.curl(u, base + "master.m3u8").body, as: UTF8.self)
            #expect(master.contains("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"de\",LANGUAGE=\"de\",DEFAULT=NO,AUTOSELECT=YES,URI=\"u3.m3u8\""))
            #expect(master.contains("LANGUAGE=\"en\",DEFAULT=NO,AUTOSELECT=YES,FORCED=YES,URI=\"u4.m3u8\""))
            #expect(master.contains(",SUBTITLES=\"subs\""))
            let list = String(decoding: try await H.curl(u, base + "u3.m3u8").body, as: UTF8.self)
            let video = String(decoding: try await H.curl(u, base + "v.m3u8").body, as: UTF8.self)
            let segments = list.split(separator: "\n").filter { $0.hasSuffix(".vtt") }
            #expect(segments.count == video.split(separator: "\n").filter { $0.hasSuffix(".m4s") }.count && segments.count >= 2)
            #expect(!list.contains("EXT-X-MAP"))
            #expect(list.split(separator: "\n").filter { $0.hasPrefix("#EXTINF") } == video.split(separator: "\n").filter { $0.hasPrefix("#EXTINF") })
            let first = try await H.curl(u, base + "u3-0.vtt")
            #expect(first.status == 200 && first.header["content-type"] == "text/vtt; charset=utf-8")
            let text = String(decoding: first.body, as: UTF8.self)
            #expect(text.hasPrefix("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n00:00:00.500 --> 00:00:02.000\nText 0\n"))
            #expect(!text.contains("Text 9"))
            // segments at 0, 6, 12, 18 s (keyframe every 2 s, at least 6 s): the text from 7 to 13 s
            // is in segments 1 and 2, not in 0

            var f: [String] = []
            for i in 0..<3 { f.append(String(decoding: try await H.curl(u, base + "u4-\(i).vtt").body, as: UTF8.self)) }
            #expect(f.map { $0.contains("00:00:07.000 --> 00:00:13.000") } == [false, true, true])
            #expect(try await H.curl(u, base + "u9.m3u8").status == 404)
            #expect(try await H.curl(u, base + "u3-99.vtt").status == 404)
            #expect(try await H.curl(u, base + "v-0.vtt").status == 404)
        }
    }
}
