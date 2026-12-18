@testable import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import Testing

/// `recognize_subtitles` in the example server (server session 48, task 42 item 3): create the job as on the server,
/// simulated converter with progress, result as a track from 10001 on (WebVTT), `missing: tesseract` can be switched off.
@Suite("Recognize subtitles")
struct DetectTests {
    /// (`code`, `detail_code`, reason in `detail_values.message_code`) as on the server for `field_invalid`.
    static func failure(_ f: () async throws -> Void) async -> (code: String?, detail: String?, reason: String?) {
        do { try await f(); return (nil, nil, nil) } catch let e as ToolError {
            return (e.data?["code"]?.text, e.data?["detail_code"]?.text, e.data?["detail_values"]?["message_code"]?.text)
        } catch { return ("\(error)", nil, nil) }
    }

    static func input(_ file: String, track: Int) -> W.JobCreateInput {
        .init(kind: .recognizeSubtitles, fileId: file, parameter: ["track": .whole(track)])
    }

    @Test func createCheckLikeAtServer() async throws {
        let k = Catalog()
        let (a, new) = try await k.createJobOnOrPresent(Self.input("dat-0001", track: 3))
        #expect(new)
        #expect(a.status == .waiting)
        #expect(a.parameter?["format"]?.text == "pgs")
        #expect(a.parameter?["tesseract_language"]?.text == "deu")
        #expect(a.messageCode == "waiting_on_converter")
        let (b, new2) = try await k.createJobOnOrPresent(Self.input("dat-0001", track: 3))
        #expect(!new2)
        #expect(b.id == a.id)

        let unknown = await Self.failure { _ = try await k.createJobOn(Self.input("dat-0001", track: 99)) }
        #expect(unknown.code == "invalid_request")
        #expect(unknown.detail == "field_invalid")
        #expect(unknown.reason == "track_unknown")
        let discImage = await Self.failure { _ = try await k.createJobOn(Self.input("dat-0002", track: 3)) }
        #expect(discImage.reason == "recognize_subtitles_only_file")
        let text = await Self.failure { _ = try await k.createJobOn(Self.input("dat-0001", track: 2)) }
        #expect(text.reason == "track_no_image" || text.reason == "track_unknown")
    }

    @Test func simulatedConverterCreatesWebVTTFrom() async throws {
        let k = Catalog()
        await k.converterDemoSet(ConverterDemo(step: .milliseconds(10)))
        let before = await k.subtitles("dat-0001") ?? []
        let a = try await k.createJobOn(Self.input("dat-0001", track: 3))
        var snapshot = a
        for _ in 0..<300 where snapshot.status != .done {
            try await Task.sleep(for: .milliseconds(10))
            snapshot = await k.job(a.id) ?? snapshot
        }
        #expect(snapshot.status == .done)
        #expect(snapshot.progress == 1)
        #expect(snapshot.messageCode == "subtitles_recognized")
        #expect(snapshot.messageValues?["file"]?.text == "The Divide (2011).de.ocr.vtt")

        let after = await k.subtitles("dat-0001") ?? []
        #expect(after.count == before.count + 1)
        let new = try #require(after.last)
        #expect(new.track > 10_000)
        #expect(new.track == max(10_000, before.map(\.track).max() ?? 0) + 1)
        #expect(new.file == "The Divide (2011).de.ocr.vtt" && new.detected == true)
        let t = try #require(await k.subtitleText("dat-0001", track: new.track, format: "webvtt"))
        #expect(t.text.hasPrefix("WEBVTT"))
        #expect(t.name == "The Divide (2011).de.ocr.vtt")

        let u = await k.jobOverview().converter?.first
        #expect(u?.kinds.contains(.recognizeSubtitles) == true)
        #expect(u?.missing == nil)
    }

    @Test func withoutTesseractWaitingTheJob() async throws {
        let k = Catalog()
        await k.converterDemoSet(ConverterDemo(tesseract: false, step: .milliseconds(5)))
        let a = try await k.createJobOn(Self.input("dat-0001", track: 3))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await k.job(a.id)?.status == .waiting)
        let u = await k.jobOverview().converter?.first
        #expect(u?.missing == ["tesseract"])
        #expect(u?.kinds.contains(.recognizeSubtitles) == false)
    }

    @Test func withoutConverterDemoNoConverterStatus() async {
        #expect(await Catalog().jobOverview().converter == nil)
    }
}
