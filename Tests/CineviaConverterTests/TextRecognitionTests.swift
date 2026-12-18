import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_converter

/// Runner for `recognize_subtitles` without tesseract: the image `image-<n>` has the text from `texts[n]`.
struct Reader: Runner {
    var texts: [Int: String]
    let languages = Watchlist()
    var capabilities: Can { Can(kinds: [.recognizeSubtitles], video: [], audio: []) }
    func needsFile(_ kind: JobKind) -> Bool { false }
    func run(_ a: Work, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        throw ServiceError.job("recognize only")
    }
    func detect(image: String, language: String) async throws -> String {
        languages.extra(language)
        let content = String(decoding: try Data(contentsOf: URL(fileURLWithPath: image)), as: UTF8.self)
        guard content.hasPrefix("image-"), let n = Int(content.dropFirst(6).split(separator: "?").first ?? "") else {
            throw ServiceError.program("unknown image \(content)")
        }
        guard let t = texts[n] else { throw ServiceError.program("tesseract: broken") }
        return t
    }
}

/// `recognize_subtitles` in the converter (server session 46, docs/converter.md): schedule, images with
/// `rendering=ocr`, WebVTT to the server; tesseract only here.
@Suite("Converter: recognize subtitles", .serialized, .timeLimit(.minutes(3)))
struct TextRecognitionTests {
    static func job() -> Job {
        Job(id: "job-1", kind: .recognizeSubtitles, status: .running, titleId: "tit-1", fileId: "dat-1",
                parameter: ["track": .whole(3), "language": .text("ger"), "tesseract_language": .text("deu"), "format": .text("pgs")],
                createdAt: "2026-11-11T12:00:00Z")
    }

    static func plan(_ angle: String = "") -> SubtitleImages {
        let b = "/api/v2/files/dat-1/subtitles/3/images"
        return SubtitleImages(track: 3, resolution: Resolution(width: 1920, height: 1080), items: [
            .init(number: 1, start: 1, end: 3.5, image: "\(b)/1\(angle)", x: 400, y: 900, width: 1100, height: 120),
            .init(number: 2, start: 4, end: 6, image: "\(b)/2\(angle)", x: 600, y: 60, width: 700, height: 80),
            .init(number: 3, start: 7, end: 7, image: "\(b)/3\(angle)", x: 400, y: 900, width: 1100, height: 120),
            .init(number: 4, start: 9, end: 10, image: "\(b)/4\(angle)", x: 400, y: 900, width: 1100, height: 120),
        ])
    }

    @Test func detectAndDeliver() async throws {
        try await ServiceTests.withFolder { v in
            let x = Dummy(job: Self.job(), file: ServiceTests.file("Filme/Film (2020).mkv", size: 10), original: Data())
            x.schedule = Self.plan("?angle=2")
            x.schedule503 = 1
            let reader = Reader(texts: [1: "Hello <World> & more\n\n\u{0C}", 2: "  SIGN  \n", 3: "Short", 4: " \n\u{0C}"])
            try await ServiceTests.withServer(x) { url in
                try await ServiceTests.service(url, v, reader).run(once: true)
            }
            #expect(x.claims.first.flatMap { ($0["supports"] as? [String: Any])?["kinds"] as? [String] } == ["recognize_subtitles"])
            #expect(x.images == (1...4).map { "/api/v2/files/dat-1/subtitles/3/images/\($0)?angle=2&rendering=ocr&border=24" })
            #expect(Set(reader.languages.all) == ["deu"])
            let vtt = String(decoding: try #require(x.uploaded), as: UTF8.self)
            #expect(vtt == """
                WEBVTT

                00:00:01.000 --> 00:00:03.500
                Hello &lt;World> &amp; more

                00:00:04.000 --> 00:00:06.000 line:10%
                SIGN

                00:00:07.000 --> 00:00:09.000
                Short

                """)
            // the result completes the job: no separate done, no failure
            #expect(!x.messages.contains { $0.status != .running })
            #expect(x.assign?.status == .done)
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/arbeit").filter { !$0.hasPrefix(".") }.isEmpty)
        }
    }

    @Test func noTextIsOneError() async throws {
        try await ServiceTests.withFolder { v in
            let x = Dummy(job: Self.job(), file: ServiceTests.file("Filme/Film (2020).mkv", size: 10), original: Data())
            x.schedule = Self.plan()
            try await ServiceTests.withServer(x) { url in
                try await ServiceTests.service(url, v, Reader(texts: [1: "\u{0C}", 2: "", 3: " "])).run(once: true)
            }
            #expect(x.uploaded == nil)
            // image 4 fails (tesseract), the others are empty: the last error goes to the server
            #expect(x.messages.last?.status == .failure && x.messages.last?.message?.contains("tesseract: broken") == true)

            let y = Dummy(job: Self.job(), file: ServiceTests.file("Filme/Film (2020).mkv", size: 10), original: Data())
            y.schedule = Self.plan()
            try await ServiceTests.withServer(y) { url in
                try await ServiceTests.service(url, v, Reader(texts: [1: "", 2: "", 3: "", 4: ""])).run(once: true)
            }
            #expect(y.messages.last?.status == .failure && y.messages.last?.message?.contains("no text recognized") == true)
        }
    }

    @Test func withoutTesseractNotClaim() {
        #expect(!Tools(ffmpeg: "/x/ffmpeg", itself: nil).capabilities.kinds.contains(.recognizeSubtitles))
        // tesseract without language data can do nothing
        #expect(!Tools(ffmpeg: nil, itself: nil, tesseract: "/x/tesseract").capabilities.kinds.contains(.recognizeSubtitles))
        let w = Tools(ffmpeg: nil, itself: nil, tesseract: "/x/tesseract", tesseractLanguages: ["eng", "deu"])
        #expect(w.capabilities.kinds == [.recognizeSubtitles] && !w.needsFile(.recognizeSubtitles))
        #expect(w.missing == ["ffmpeg"] && Tools(ffmpeg: "/x/ffmpeg", itself: nil).missing == ["tesseract"])
    }

    /// On start the converter reports tesseract with version and languages (server session 59; on the Pi 5.5.0 with deu, eng).
    @Test func tesseractOnStart() {
        #expect(TextRecognition.version("tesseract 5.5.0\n leptonica-1.84.1\n  libgif 5.2.2\n") == "tesseract 5.5.0")
        #expect(TextRecognition.version("Warning\ntesseract 4.1.1\n") == "tesseract 4.1.1" && TextRecognition.version("") == nil)
        let w = Tools(ffmpeg: nil, itself: nil, tesseract: "/usr/bin/tesseract", tesseractLanguages: ["eng", "deu"], tesseractVersion: "tesseract 5.5.0")
        #expect(w.tesseractMessage == "tesseract 5.5.0 at /usr/bin/tesseract, languages deu, eng: recognize_subtitles on")
        #expect(Tools(ffmpeg: nil, itself: nil, tesseract: "/usr/bin/tesseract").tesseractMessage?.hasSuffix("without language data: recognize_subtitles off") == true)
        #expect(Tools(ffmpeg: "/x/ffmpeg", itself: nil).tesseractMessage?.hasPrefix("tesseract missing") == true)
    }

    /// Without tesseract the normal claim lists `missing: ["tesseract"]` next to the kinds (docs/converter.md 11).
    @Test func missingInTheClaim() async throws {
        try await ServiceTests.withFolder { v in
            let x = Dummy(job: Self.job(), file: ServiceTests.file("Filme/Film (2020).mkv", size: 10), original: Data())
            x.job = nil
            try await ServiceTests.withServer(x) { url in
                try await ServiceTests.service(url, v, Tools(ffmpeg: "/x/ffmpeg", itself: nil)).run(once: true)
            }
            let fromPoint = try #require(x.claims.first)
            #expect(fromPoint["missing"] as? [String] == ["tesseract"])
            #expect(((fromPoint["supports"] as? [String: Any])?["kinds"] as? [String])?.contains("thumbnail") == true)
        }
    }

    @Test func components() {
        #expect(TextRecognition.languages("List of available languages in \"/usr/share/tesseract-ocr/5/tessdata/\" (3):\ndeu\neng\nosd\n") == ["deu", "eng"])
        #expect(TextRecognition.language("fra", present: ["deu", "eng"]) == "eng")
        #expect(TextRecognition.language("deu", present: ["deu", "eng"]) == "deu")
        #expect(TextRecognition.language("deu", present: ["spa"]) == "spa")
        #expect(TextRecognition.sanitize(" a --> b \n\n c\u{0C}") == "a -> b\nc")
        #expect(TextRecognition.time(ms: 3_723_456) == "01:02:03.456")
        #expect(TextRecognition.imagePath("/api/v2/files/dat-1/subtitles/3/images/7") == "/files/dat-1/subtitles/3/images/7?rendering=ocr&border=24")
        #expect(TextRecognition.arguments(image: "b.png", language: "deu") == ["b.png", "stdout", "-l", "deu", "--psm", "11", "tsv"])
        // TSV: words per line, lines below the minimum confidence dropped, without a header the text stays
        let header = "level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext\n"
        let tsv = header + "1\t1\t0\t0\t0\t0\t0\t0\t600\t100\t-1\t\n"
            + "5\t1\t1\t1\t1\t1\t0\t0\t10\t10\t94.1\t-\n5\t1\t1\t1\t1\t2\t0\t0\t10\t10\t95\tKommst\n" // language-check: german-data
            + "5\t1\t1\t1\t1\t3\t0\t0\t10\t10\t93\tdu & ich?\n"
            + "5\t1\t2\t1\t1\t1\t0\t0\t10\t10\t9.5\tnl\n"
            + "4\t1\t3\t1\t1\t0\t0\t0\t10\t10\t-1\t\n5\t1\t3\t1\t1\t1\t0\t0\t10\t10\t96\tÄh,\n5\t1\t3\t1\t1\t2\t0\t0\t10\t10\t70\tnein.\n" // language-check: german-data
        #expect(TextRecognition.sanitize(tsv) == "- Kommst du &amp; ich?\nÄh, nein.") // language-check: german-data
        #expect(TextRecognition.sanitize(header + "5\t1\t1\t1\t1\t1\t0\t0\t10\t10\t9.5\tnl\n").isEmpty)
        #expect(TextRecognition.fromTSV("a\nb") == "a\nb")
        // times ascending, even if the schedule is not
        #expect(TextRecognition.webvtt([.init(start: 5, end: 6, text: "b"), .init(start: 1, end: 2, text: "a")])
                == "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\na\n\n00:00:05.000 --> 00:00:06.000\nb\n")
    }

    /// With real tesseract, if present (not in CI; locally `brew install tesseract tesseract-lang`): two
    /// images with `rendering=ocr` from the text sample (check/tools/text_probe.py), a dialog with capital umlauts // language-check: german-data (real path check/tools/)
    /// at the start of the second line and an area without text (with `--psm 6` tesseract read "nl" there).
    @Test(.enabled(if: Subprocess.search("tesseract") != nil)) func realTesseract() async throws {
        let w = Tools.determine(ffmpeg: nil)
        #expect(w.capabilities.kinds.contains(.recognizeSubtitles))
        let images = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Images").path
        if w.tesseractLanguages.contains("deu") {
            let dialog = TextRecognition.sanitize(try await w.detect(image: images + "/dialog.png", language: "deu"))
            #expect(dialog == "- Kommst du mit?\n- Äh, nein. Übermorgen.") // language-check: german-data
        }
        #expect(TextRecognition.sanitize(try await w.detect(image: images + "/area.png", language: "eng")).isEmpty)
    }
}
