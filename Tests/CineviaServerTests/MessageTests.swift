import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Message codes (CineviaProtocol/Sources/CineviaProtocol/Message.swift, protocol/messages.md).
@Suite(.timeLimit(.minutes(3))) struct MessageTests {
    @Test func templates() {
        #expect(Message("title_unknown", ["title_id": .text("tit-7")]).text == "Title tit-7 does not exist.")
        #expect(Message("frame_rate_too_high", ["frame_rate": .number(59.94), "max": .number(30)]).text == "59.94 fps above 30")
        #expect(Message("no_audio_playable", ["codecs": .list([.text("dts"), .text("truehd")])]).text == "no audio track playable (dts, truehd)")
        #expect(Message("no_such_code").text == "no_such_code")
        // partial message: `message` with `message_code` and `message_values` is translated itself
        let t = Message("field_invalid", ["field": .text("year")]).withPart("message", Message("range_between", ["from": .whole(1870), "to": .whole(2100)]))
        #expect(t.values["message_code"] == .text("range_between") && t.values["message"] == .text("1870 to 2100"))
        #expect(MessageCatalog.text(t.code, t.values) == t.text)
        #expect(Message("title_unknown").text == "Title {title_id} does not exist.")
        #expect(Message("no_location").valuesOrNil == nil)
        // German texts for /api/v1 (LegacyV1)
        #expect(LegacyV1.germanText("frame_rate_too_high", ["frame_rate": .number(59.94), "max": .number(30)]) == "59,94 Bilder/s ueber 30")   // language-check: german-data
        #expect(LegacyV1.germanText(t.code, t.values) == "Feld year: 1870 bis 2100")   // language-check: german-data
    }

    /// Every code the server creates with `Message("...")` has an English and a German template, and every
    /// template names only values that are set in at least one place.
    @Test func everyCodeInCatalog() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/cinevia-server").standardized
        let files = FileManager.default.enumerator(atPath: root.path)!.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        var codes = Set<String>()
        let pattern = try Regex(#"Message\("([a-z_]+)""#)
        for d in files {
            let text = try String(contentsOfFile: root.path + "/" + d, encoding: .utf8)
            for m in text.matches(of: pattern) { codes.insert(String(m.output[1].substring!)) }
        }
        // composed: title_stream_<reason>
        codes.remove("title_stream_")
        for g in TitleStream.Reason.allCases { codes.insert("title_stream_" + g.rawValue) }
        #expect(codes.count > 40)
        for c in codes.sorted() {
            #expect(MessageCatalog.english[c] != nil, "\(c) without an English template")
            #expect(LegacyV1.germanCatalog[c] != nil, "\(c) without a German template")
        }
        #expect(Set(MessageCatalog.english.keys) == Set(LegacyV1.germanCatalog.keys))
    }

    @Test func errorWithCode() async throws {
        try await HTTPTests.withServer { u in
            let a = try await HTTPTests.curl(u, "/api/v2/titles/tit-999")
            let f = try JSONDecoder().decode(Problem.self, from: Data(a.body))
            #expect(a.status == 404 && f.code == .notFound && f.detailCode == "title_unknown")
            #expect(f.detailValues == ["title_id": .text("tit-999")] && f.detail == "Title tit-999 does not exist.")
            let b = try await HTTPTests.curl(u, "/api/v2/titles", register: false)
            let g = try JSONDecoder().decode(Problem.self, from: Data(b.body))
            #expect(b.status == 401 && g.detailCode != nil)
            let c = try await HTTPTests.curl(u, "/api/v2/titles?limit=abc")
            let h = try JSONDecoder().decode(Problem.self, from: Data(c.body))
            #expect(c.status == 400 && h.detailCode == "field_invalid" && h.detailValues?["field"] == .text("limit"), "\(h)")
        }
    }

    @Test func negotiateWithCodes() {
        let d = NegotiateTests.variant("dat-1", container: .mkv, audio: [AudioTrack(track: 2, codec: .dts, language: "en")])
        var f = NegotiateTests.appleTV
        f.audio = [.aac]
        let a = Negotiate.response(titleId: "tit-1", variants: [d], f, languages: [])
        let g = try? #require(a.rejected.first?.reasons.first { $0.code == .audioCodec })
        #expect(g?.textCode == "no_audio_playable" && g?.textValues?["codecs"] == .list([.text("dts")]))
        #expect(g?.text == "no audio track playable (dts)")
    }
}
