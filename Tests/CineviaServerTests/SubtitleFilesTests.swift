import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private let ffmpeg = testTool("ffmpeg")

/// Subtitles as a file next to the movie in HLS (server session 39, brief 33 item 3).
@Suite("Subtitle files", .timeLimit(.minutes(3)))
struct SubtitleFilesTests {
    typealias H = HTTPTests

    @Test func matchAfterNames() {
        let b = "Film (2024)"
        #expect(SubtitleFiles.match("Film (2024).srt", base: b)! == (.srt, nil, false, false))
        #expect(SubtitleFiles.match("Film (2024).de.srt", base: b)! == (.srt, "ger", false, false))
        #expect(SubtitleFiles.match("Film (2024).deu.forced.srt", base: b)! == (.srt, "ger", true, false))
        #expect(SubtitleFiles.match("Film (2024).English.SDH.vtt", base: b)! == (.webvtt, "eng", false, true))
        #expect(SubtitleFiles.match("Film (2024).pt-BR.ssa", base: b)! == (.ass, "por", false, false))
        #expect(SubtitleFiles.match("Film (2024).Commentary.srt", base: b)! == (.srt, nil, false, false))
        // another movie, image subtitles, not a subtitle
        #expect(SubtitleFiles.match("Film (2024) 2.srt", base: b) == nil)
        #expect(SubtitleFiles.match("Film (2025).srt", base: b) == nil)
        #expect(SubtitleFiles.match("Film (2024).de.sup", base: b) == nil)
        #expect(SubtitleFiles.match("Film (2024).nfo", base: b) == nil)
        // three letters that are not a language
        #expect(SubtitleFiles.languageCode("the") == nil)
        #expect(SubtitleFiles.languageCode("hi") != nil)   // Hindi; as a flag, "hi" = SDH wins in match
        #expect(SubtitleFiles.match("Film (2024).en.hi.srt", base: b)! == (.srt, "eng", false, true))
    }

    @Test func encodings() {
        #expect(SubtitleFiles.text([0xEF, 0xBB, 0xBF] + Array("Grüße".utf8)) == "Grüße")   // language-check: german-data
        #expect(SubtitleFiles.text(Array("Grüße".utf8)) == "Grüße")   // language-check: german-data
        // Windows-1252: u-umlaut = FC, € = 80, „ = 84
        #expect(SubtitleFiles.text([0x47, 0x72, 0xFC, 0xDF, 0x65, 0x20, 0x80, 0x20, 0x84]) == "Grüße € „")   // language-check: german-data
        // UTF-16 with BOM, both byte orders
        let le: [UInt8] = [0xFF, 0xFE] + "Ä!".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }   // language-check: german-data
        let be: [UInt8] = [0xFE, 0xFF] + "Ä!".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }   // language-check: german-data
        #expect(SubtitleFiles.text(le) == "Ä!" && SubtitleFiles.text(be) == "Ä!")   // language-check: german-data
    }

    @Test func timesAndSRT() {
        #expect(SubtitleFiles.time("00:01:02,345") == 62_345_000_000)
        #expect(SubtitleFiles.time("1:00:00.5") == 3_600_500_000_000)
        #expect(SubtitleFiles.time("01:02.003") == 62_003_000_000)
        #expect(SubtitleFiles.time("0:00:01.25") == 1_250_000_000)   // ASS: hundredths
        #expect(SubtitleFiles.time("00:61:00,000") == nil && SubtitleFiles.time("x") == nil)
        let srt = "1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>First</i>\r\nline\r\n\r\n2\r\n00:00:03,000 --> 00:00:02,000\r\nwrong way round\r\n\r\n"
            + "3\n00:00:04,000 --> 00:00:05,000 X1:10\nThird\n4\n00:00:06,000 --> 00:00:07,000\nFourth without a blank line before\n"
        let e = SubtitleFiles.cues(srt)
        #expect(e.map(\.start) == [1_000_000_000, 4_000_000_000, 6_000_000_000])
        #expect(e.map { String(decoding: $0.data, as: UTF8.self) } == ["<i>First</i>\nline", "Third\n4", "Fourth without a blank line before"])
        let vtt = "WEBVTT\n\nNOTE a note\n\nSTYLE\n::cue { color: red }\n\nidentifier\n00:01.000 --> 00:02.000 line:0\nHello\n"
        #expect(SubtitleFiles.cues(vtt).map { String(decoding: $0.data, as: UTF8.self) } == ["Hello"])
    }

    @Test func assEvents() {
        let ass = """
        [Script Info]
        Title: Sample

        [V4+ Styles]
        Format: Name, Fontname
        Style: Default,Arial

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Comment: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,not
        Dialogue: 0,0:00:01.50,0:00:03.00,Default,,0,0,0,,{\\i1}Hello{\\i0}, World\\NSecond
        Dialogue: 0,0:00:04.00,0:00:05.00,Default,,0,0,0,,Comma, more, commas
        """
        let e = SubtitleFiles.ass(ass)
        #expect(e.map(\.start) == [1_500_000_000, 4_000_000_000])
        let s = Subtitle.MediaTrack(codecID: "S_TEXT/ASS", codecPrivate: nil, language: nil, items: e)
        let w = Subtitle.webvtt(s)
        #expect(w.contains("00:00:01.500 --> 00:00:03.000\nHello, World\nSecond\n"), "\(w)")
        #expect(w.contains("00:00:04.000 --> 00:00:05.000\nComma, more, commas\n"))
    }

    /// End to end: MKV without subtitles, next to it SRT (UTF-8 with BOM), ASS (forced), WebVTT (SDH) and SRT in
    /// Windows-1252; a link and a foreign movie stay out.
    @Test(.enabled(if: ffmpeg != nil))
    func inHLSAsFile() async throws {
        try await H.withServer(source: { q in
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                                   "-t", "20", "-c:v", "libx264", "-g", "50", "-pix_fmt", "yuv420p", "-c:a", "aac", q + "/Film (2024).mkv"])
            let f = q + "/Film (2024)"
            try Data([0xEF, 0xBB, 0xBF] + Array("1\n00:00:00,500 --> 00:00:02,000\nHello\n\n2\n00:00:07,000 --> 00:00:13,000\nAcross the border\n".utf8))
                .write(to: URL(fileURLWithPath: f + ".de.srt"))
            try "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\an8}Sign\n"
                .write(toFile: f + ".en.forced.ass", atomically: true, encoding: .utf8)
            try "WEBVTT\n\n00:03.000 --> 00:04.000\n[Music]\n".write(toFile: f + ".Deutsch.sdh.vtt", atomically: true, encoding: .utf8)   // language-check: german-data
            try Data(Array("1\n00:00:01,000 --> 00:00:02,000\nCaf".utf8) + [0xE9] + Array("\n".utf8)).write(to: URL(fileURLWithPath: f + ".fr.srt"))
            try "1\n00:00:01,000 --> 00:00:02,000\nOther\n".write(toFile: q + "/../outside.srt", atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(atPath: f + ".it.srt", withDestinationPath: q + "/../outside.srt")
            try "1\n00:00:01,000 --> 00:00:02,000\nForeign\n".write(toFile: q + "/Film (2024) 2.srt", atomically: true, encoding: .utf8)
        }) { u in
            let id = try #require(u.ids["Film (2024).mkv"])
            let base = "/api/v2/files/\(id)/hls/"
            let master = String(decoding: try await H.curl(u, base + "master.m3u8").body, as: UTF8.self)
            let ut = master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") }
            // by name: Deutsch.sdh.vtt, de.srt, en.forced.ass, fr.srt; the link (it) and "Film (2024) 2" are missing   // language-check: german-data
            #expect(ut == [
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"de SDH (file)\",LANGUAGE=\"de\",DEFAULT=NO,AUTOSELECT=YES,CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound\",URI=\"s1.m3u8\"",   // language-check: german-data
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"de (file)\",LANGUAGE=\"de\",DEFAULT=NO,AUTOSELECT=YES,URI=\"s2.m3u8\"",   // language-check: german-data
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"en forced (file)\",LANGUAGE=\"en\",DEFAULT=NO,AUTOSELECT=YES,FORCED=YES,URI=\"s3.m3u8\"",   // language-check: german-data
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"fr (file)\",LANGUAGE=\"fr\",DEFAULT=NO,AUTOSELECT=YES,URI=\"s4.m3u8\"",   // language-check: german-data
            ], "\(master)")
            #expect(master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF") }.allSatisfy { $0.contains(",SUBTITLES=\"subs\"") })
            let list = String(decoding: try await H.curl(u, base + "s2.m3u8").body, as: UTF8.self)
            let video = String(decoding: try await H.curl(u, base + "v.m3u8").body, as: UTF8.self)
            #expect(!list.contains("EXT-X-MAP"))
            #expect(list.split(separator: "\n").filter { $0.hasPrefix("#EXTINF") } == video.split(separator: "\n").filter { $0.hasPrefix("#EXTINF") })
            #expect(list.contains("s2-0.vtt") && !list.contains(".m4s"))
            let first = try await H.curl(u, base + "s2-0.vtt")
            #expect(first.status == 200 && first.header["content-type"] == "text/vtt; charset=utf-8")
            #expect(String(decoding: first.body, as: UTF8.self).hasPrefix("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n00:00:00.500 --> 00:00:02.000\nHello\n"))
            // segments at 0, 6, 12, 18 s: the text from 7 to 13 s in 1 and 2
            var s: [String] = []
            for i in 0..<3 { s.append(String(decoding: try await H.curl(u, base + "s2-\(i).vtt").body, as: UTF8.self)) }
            #expect(s.map { $0.contains("00:00:07.000 --> 00:00:13.000\nAcross the border") } == [false, true, true])
            #expect(String(decoding: try await H.curl(u, base + "s3-0.vtt").body, as: UTF8.self).contains("00:00:01.000 --> 00:00:02.000\nSign\n"))
            #expect(String(decoding: try await H.curl(u, base + "s1-0.vtt").body, as: UTF8.self).contains("00:00:03.000 --> 00:00:04.000\n[Music]\n"))
            #expect(String(decoding: try await H.curl(u, base + "s4-0.vtt").body, as: UTF8.self).contains("\nCafé\n"))
            #expect(try await H.curl(u, base + "s5.m3u8").status == 404)
            #expect(try await H.curl(u, base + "s0.m3u8").status == 404)
            #expect(try await H.curl(u, base + "s2-99.vtt").status == 404)
            #expect(try await H.curl(u, base + "s2-0.m4s").status == 404)
        }
    }

    /// Server session 40 (brief 34 item 2): the same files as tracks from 10001 for clients without HLS. The MKV
    /// itself has a text track (number from the tech), the files follow in the order of s<n>.
    @Test(.enabled(if: ffmpeg != nil))
    func asTracksWithoutHLS() async throws {
        try await H.withServer(source: { q in
            let f = q + "/Film (2024)"
            try "1\n00:00:01,000 --> 00:00:03,000\nEmbedded\n".write(toFile: q + "/inner.srt", atomically: true, encoding: .utf8)
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=25", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                                   "-i", q + "/inner.srt", "-map", "0", "-map", "1", "-map", "2",
                                   "-t", "8", "-c:v", "libx264", "-g", "50", "-pix_fmt", "yuv420p", "-c:a", "aac", "-c:s", "srt", f + ".mkv"])
            try FileManager.default.removeItem(atPath: q + "/inner.srt")
            try Data([0xEF, 0xBB, 0xBF] + Array("1\n00:00:00,500 --> 00:00:02,000\nHello\n".utf8)).write(to: URL(fileURLWithPath: f + ".de.srt"))
            try "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Sign\n"
                .write(toFile: f + ".en.forced.ass", atomically: true, encoding: .utf8)
            try "WEBVTT\n\n00:03.000 --> 00:04.000\n[Music]\n".write(toFile: f + ".Deutsch.sdh.vtt", atomically: true, encoding: .utf8)   // language-check: german-data
            try Data(Array("1\n00:00:01,000 --> 00:00:02,000\nCaf".utf8) + [0xE9] + Array("\n".utf8)).write(to: URL(fileURLWithPath: f + ".fr.srt"))
        }) { u in
            let id = try #require(u.ids["Film (2024).mkv"])
            let path = "/api/v2/files/\(id)/subtitles"
            let list = try WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: Data(try await H.curl(u, path).body)).items
            let inner = try #require(list.first)
            #expect(inner.track < SubtitleTrack.firstFileTrack && inner.file == nil && inner.offered == [.webvtt])
            #expect(list.dropFirst().map(\.track) == [10001, 10002, 10003, 10004])
            #expect(list.dropFirst().map { $0.file ?? "" } == ["Film (2024).Deutsch.sdh.vtt", "Film (2024).de.srt", "Film (2024).en.forced.ass", "Film (2024).fr.srt"])
            #expect(list.dropFirst().map { $0.language ?? "" } == ["ger", "ger", "eng", "fre"])
            #expect(list.dropFirst().map(\.format) == [.webvtt, .srt, .ass, .srt])
            #expect(list.dropFirst().map { $0.forced == true } == [false, false, true, false])
            #expect(list.dropFirst().map { $0.sdh == true } == [true, false, false, false])
            #expect(list.dropFirst().allSatisfy { $0.offered == [.webvtt, .raw] && $0.standard == false })

            // WebVTT (default) and the original converted to UTF-8
            let vtt = try await H.curl(u, path + "/10002")
            #expect(vtt.status == 200 && vtt.header["content-type"] == "text/vtt; charset=utf-8")
            #expect(String(decoding: vtt.body, as: UTF8.self) == "WEBVTT\n\n00:00:00.500 --> 00:00:02.000\nHello\n\n")
            let raw = try await H.curl(u, path + "/10002?format=raw")
            #expect(raw.status == 200 && raw.header["content-type"] == "application/x-subrip; charset=utf-8")
            #expect(String(decoding: raw.body, as: UTF8.self) == "1\n00:00:00,500 --> 00:00:02,000\nHello\n")
            #expect(raw.header["content-disposition"]?.contains("\(id)-track10002.srt") == true)   // language-check: german-data
            #expect(String(decoding: try await H.curl(u, path + "/10004?format=raw").body, as: UTF8.self).hasSuffix("\nCafé\n"))
            #expect(try await H.curl(u, path + "/10003?format=raw").header["content-type"] == "text/x-ssa; charset=utf-8")
            #expect(String(decoding: try await H.curl(u, path + "/10003").body, as: UTF8.self).contains("00:00:01.000 --> 00:00:02.000\nSign\n"))
            #expect(String(decoding: try await H.curl(u, path + "/10001", ["-H", "Accept: text/vtt"]).body, as: UTF8.self).contains("[Music]"))
            // the embedded track as before
            #expect(String(decoding: try await H.curl(u, path + "/\(inner.track)").body, as: UTF8.self).contains("Embedded"))
            #expect(try await H.curl(u, path + "/10002?format=images").status == 406)
            #expect(try await H.curl(u, path + "/10002/images/0").status == 406)
            #expect(try await H.curl(u, path + "/10005").status == 404)
            #expect(try await H.curl(u, path + "/10000").status == 404)

            // Negotiation: direct play of the MKV with WebVTT, only SRT, and HLS
            let title = try WireProtocol.decoder.decode(File.self, from: Data(try await H.curl(u, "/api/v2/files/\(id)").body)).titleId
            func negotiate(_ fk: String) async throws -> Offer? {
                let a = try await H.curl(u, "/api/v2/playback/negotiate", ["-X", "POST", "-H", "content-type: application/json", "--data-binary",
                                                                            #"{"title_id": "\#(title)", "capabilities": \#(fk)}"#])
                return try WireProtocol.decoder.decode(NegotiateResponse.self, from: Data(a.body)).offers.first
            }
            let direct = try #require(try await negotiate(#"{"container": ["mkv"], "video": ["h264"], "audio": ["aac"], "subtitles": ["webvtt"]}"#))
            #expect(direct.kind == .original && direct.suitability == .full)
            #expect(direct.subtitles?.map(\.track) == [inner.track, 10001, 10002, 10003, 10004])
            #expect(direct.subtitles?.allSatisfy { $0.method == .webvtt } == true)
            #expect(direct.subtitles?.dropFirst().map { $0.file != nil } == [true, true, true, true] && direct.subtitles?.first?.file == nil)
            #expect(direct.subtitles?.first { $0.track == 10003 }?.forced == true && direct.subtitles?.first { $0.track == 10001 }?.sdh == true)
            let srt = try #require(try await negotiate(#"{"container": ["mkv"], "video": ["h264"], "audio": ["aac"], "subtitles": ["srt"]}"#))
            // only SRT: the embedded track embedded, the SRT files in the original; VTT and ASS are missing without a restriction
            #expect(srt.subtitles?.map(\.track) == [inner.track, 10002, 10004] && srt.suitability == .full)
            #expect(srt.subtitles?.map(\.method) == [.embedded, .file, .file])
            let hls = try #require(try await negotiate(#"{"container": ["hls"], "video": ["h264"], "audio": ["aac"]}"#))
            #expect(hls.kind == .remux && hls.subtitles?.map(\.track) == [inner.track, 10001, 10002, 10003, 10004])

            // MCP like REST: check_title names the files in the tech of the variant

            let p = MCPTests.structure(try await MCPTests.call(u, "check_title", ["title_id": title]))
            let variant = try #require(((p["title"] as? [String: Any])?["variants"] as? [[String: Any]])?.first)
            let ut = try #require((variant["tech"] as? [String: Any])?["subtitles"] as? [[String: Any]])
            #expect(ut.compactMap { $0["track"] as? Int } == list.map(\.track))
            #expect(ut.compactMap { $0["file"] as? String } == list.compactMap(\.file))
        }
    }
}
