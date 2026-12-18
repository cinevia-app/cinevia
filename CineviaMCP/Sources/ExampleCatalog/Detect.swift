import CineviaProtocol
import Foundation

/// A simulated converter for `recognize_subtitles` (server session 48, task 42 item 3): with
/// `mcp-example-server --converter-demo` it claims every new `recognize_subtitles` job, reports progress in
/// five steps and, like the server, stores the result as a subtitle file `<name>.<language>.ocr.vtt` that shows up as
/// a track from 10001 (`GET /files/{id}/subtitles`, WebVTT). With `--converter-without-tesseract` it reports
/// `missing: ["tesseract"]` in `GET /jobs/overview` and does not take `recognize_subtitles`: the job waits,
/// as on the server without a suitable converter. It does not process other kinds (they keep waiting).
public struct ConverterDemo: Sendable {
    public var name: String
    public var tesseract: Bool
    public var step: Duration

    public init(name: String = "Example converter", tesseract: Bool = true, step: Duration = .milliseconds(600)) {
        self.name = name
        self.tesseract = tesseract
        self.step = step
    }

    /// Like the real converter: without tesseract, all kinds except `recognize_subtitles`.
    public var kinds: [JobKind] {
        [.convertAudio, .convertVideo, .thumbnail] + (tesseract ? [.recognizeSubtitles] : [])
    }
}

extension Catalog {
    public func converterDemoSet(_ u: ConverterDemo?) { converterDemo = u }

    /// State of the simulated converter for `GET /jobs/overview` (`converter`).
    func converterStatuses() -> [ConverterStatus]? {
        guard let u = converterDemo else { return nil }
        return [ConverterStatus(name: u.name, converter: Program(name: "mcp-example-server", version: ExampleServer.version),
                               last: now(), kinds: u.kinds, missing: u.tesseract ? nil : ["tesseract"])]
    }

    /// Parameters as on the server (`Catalog.detectParameter`): only files that are themselves the variant, one bitmap
    /// track (PGS, VobSub), language from the track or `parameter.language`, plus `format` and `tesseract_language`.
    func detectParameter(_ d: File, _ p: [String: JSONValue]?) throws -> [String: JSONValue] {
        guard ![.iso, .img].contains(d.tech.container) else { throw invalid("file_id", Message("recognize_subtitles_only_file")) }
        guard let n = p?["track"]?.whole else { throw invalid("parameter.track", Message("integer_from", ["from": .whole(0)])) }
        guard let track = d.tech.subtitles.first(where: { $0.track == n }) else {
            throw invalid("parameter.track", Message("track_unknown", ["track": .whole(n)]))
        }
        guard [.pgs, .vobsub].contains(track.format) else {
            throw invalid("parameter.track", Message("track_no_image", ["track": .whole(n), "format": .text(track.format.rawValue)]))
        }
        var language = track.language ?? "und"  // language-check: german-data (ISO 639-2 "und")
        if let s = p?["language"] {
            guard let t = s.text, let norm = LanguageCode.normalize(t), norm.count == 3, norm.allSatisfy({ $0.isLetter }) else {
                throw invalid("parameter.language", Message("language_code"))
            }
            language = norm
        }
        return ["track": .whole(n), "language": .text(language), "format": .text(track.format.rawValue),
                "tesseract_language": .text(Self.tesseractLanguage(language))]
    }

    /// ISO 639-2/B to the name of the tesseract language data, as on the server.
    static func tesseractLanguage(_ b: String) -> String {
        let t: [String: String] = ["ger": "deu", "fre": "fra", "cze": "ces", "dut": "nld", "chi": "chi_sim", "gre": "ell", "per": "fas",
                                   "rum": "ron", "slo": "slk", "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "geo": "kat",
                                   "ice": "isl", "mac": "mkd", "may": "msa", "tib": "bod", "wel": "cym", "und": "eng", "mul": "eng", "zxx": "eng"]  // language-check: german-data (ISO 639-2 "und")
        return t[b] ?? b
    }

    /// Identical open job (same file and track): `POST /jobs` then answers `200` with it.
    func openDetect(_ file: String, track: Int?) -> Job? {
        jobs.first { $0.kind == .recognizeSubtitles && $0.fileId == file && $0.parameter?["track"]?.whole == track
            && [.waiting, .running].contains($0.status) }
    }

    /// The simulated converter: claim, progress in five steps, store the result, done with
    /// `message_code: subtitles_recognized` and `{file}`. A cancellation in between stops it.
    func detectSimulated(_ id: String) async {
        guard let u = converterDemo, u.tesseract else { return }
        try? await Task.sleep(for: u.step)
        guard job(id)?.status == .waiting else { return }
        _ = updateJob(id) {
            $0.status = .running
            $0.editor = u.name
            $0.startedAt = now()
            $0.progress = 0
            $0.message = "Assigned to \(u.name)"
            $0.messageCode = nil
            $0.messageValues = nil
        }
        // like the real converter (server session 52): confirm receipt right away with the first report
        _ = updateJob(id) { $0.message = "Accepted" }
        for n in 1...4 {
            try? await Task.sleep(for: u.step)
            guard job(id)?.status == .running else { return }
            _ = updateJob(id) { $0.progress = Double(n) / 5 }
        }
        try? await Task.sleep(for: u.step)
        guard let a = job(id), a.status == .running, let d = a.fileId, let file = files[d] else { return }
        let name = detectedStore(file, language: a.parameter?["language"]?.text ?? "und", track: a.parameter?["track"]?.whole ?? 0)  // language-check: german-data (ISO 639-2 "und")
        let m = Message("subtitles_recognized", ["file": .text(name)])
        _ = updateJob(id) {
            $0.status = .done
            $0.progress = 1
            $0.endedAt = now()
            $0.message = m.text
            $0.messageCode = m.code
            $0.messageValues = m.values
        }
    }

    /// Stores the recognized file next to the file (only in memory): name as on the server (`.ocr`, then `.ocr-2` to
    /// `.ocr-9`), track after the existing subtitle files. Returns the file name.
    func detectedStore(_ d: File, language: String, track: Int) -> String {
        let path = d.locations.first?.path ?? d.id
        let file = path.split(separator: "/").last.map(String.init) ?? path
        let base = file.lastIndex(of: ".").map { String(file[..<$0]) } ?? file
        let s = language == "und" ? "" : "." + (LanguageCode.twoLetters(language) ?? language)  // language-check: german-data (ISO 639-2 "und")
        let present = Set(subtitleFiles(d.id).compactMap(\.file))
        let name = (1...9).map { "\(base)\(s).\($0 == 1 ? "ocr" : "ocr-\($0)").vtt" }.first { !present.contains($0) } ?? "\(base)\(s).ocr-9.vtt"
        let number = max(10_000, subtitleFiles(d.id).map(\.track).max() ?? 10_000) + 1
        let text = """
            WEBVTT

            00:00:01.000 --> 00:00:03.500
            Recognized text from track \(track) (example)

            00:00:05.000 --> 00:00:07.000
            Second line, from the simulated converter

            """
        detected[d.id, default: []].append(SubtitleFiles.Entry(
            track: SubtitleTrack(track: number, format: "webvtt", language: language, forced: false, standard: false, offered: ["webvtt", "raw"],
                                 sdh: false, file: name, detected: true),
            srt: "", vtt: text))
        changed(["cinevia://jobs"])
        return name
    }
}
