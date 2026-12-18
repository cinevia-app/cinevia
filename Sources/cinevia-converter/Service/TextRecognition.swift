import CineviaProtocol
import Foundation

/// `recognize_subtitles` (server session 46, docs/converter.md): read a file's bitmap subtitles (PGS, VobSub) with
/// tesseract and deliver them as WebVTT. The server provides the schedule (`?format=images`) and, per entry, a PNG
/// for text recognition (`rendering=ocr`: dark text on white, twice the size); tesseract runs only here,
/// never in the server. The server checks the WebVTT and places it next to the file as `Film.de.ocr.vtt` (track 10001 and up).
enum TextRecognition {
    /// Sparse text (`--psm 11`), words with position and confidence as TSV on stdout (`tsv`). `--psm 6` (one block
    /// of uniform lines) lost the dots of capital umlauts at the start of the second line when line spacing was tight
    /// ("Ärzte" -> "Arzte"), put "_ " before dialog lines and read "nl" in an empty area; `--psm 11` reads each // language-check: german-data
    /// line on its own (text sample: 11 of 12 cues error-free instead of 7, character errors 0.7 instead of 3 %; docs/converter.md 11).
    static func arguments(image: String, language: String) -> [String] { [image, "stdout", "-l", language, "--psm", "11", "tsv"] }

    /// Lines with a lower mean word confidence are not text (an area, a frame): real subtitles
    /// scored 83 to 96 in the text sample, the misreading of an empty area 4 to 10.
    static let minConfidence = 40.0

    /// Text from the TSV output: words (level 5) per line (block, paragraph, line) in tesseract's order,
    /// lines below `minConfidence` dropped. Without a TSV header (older tesseract, a runner without TSV) the
    /// text stays as it is.
    static func fromTSV(_ s: String) -> String {
        let lines = s.split(whereSeparator: \.isNewline)
        guard let header = lines.first, header.hasPrefix("level\t") else { return s }
        var episode: [String] = []
        var words: [String: (text: [String], confidence: [Double])] = [:]
        for z in lines.dropFirst() {
            let f = z.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 12, f[0] == "5", let k = Double(f[10]), k >= 0 else { continue }
            let word = f[11...].joined(separator: "\t").trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty else { continue }
            let key = "\(f[2]).\(f[3]).\(f[4])"
            if words[key] == nil { episode.append(key) }
            words[key, default: ([], [])].text.append(word)
            words[key]!.confidence.append(k)
        }
        return episode.compactMap { key -> String? in
            guard let w = words[key], !w.confidence.isEmpty,
                  w.confidence.reduce(0, +) / Double(w.confidence.count) >= minConfidence else { return nil }
            return w.text.joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// Languages from `tesseract --list-langs` (the first line is a heading, `osd` is not a language).
    static func languages(_ output: String) -> Set<String> {
        Set(output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains(" ") && !$0.hasSuffix(":") && $0 != "osd" })
    }

    /// Version from the output of `tesseract --version` ("tesseract 5.5.0" with libraries below it).
    static func version(_ output: String) -> String? {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("tesseract ") }
    }

    /// The language for tesseract: the requested one if its data is present, else English, else any.
    static func language(_ requested: String, present: Set<String>) -> String {
        if present.isEmpty || present.contains(requested) { return requested }
        return present.contains("eng") ? "eng" : present.sorted().first ?? requested
    }

    /// tesseract output as cue text: TSV to lines (`fromTSV`), form feeds removed, lines trimmed, empty lines removed (they would end the cue),
    /// `&` and `<` escaped, `-->` defused.
    static func sanitize(_ s: String) -> String {
        fromTSV(s).replacingOccurrences(of: "\u{0C}", with: "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "-->", with: "->") }
            .joined(separator: "\n")
    }

    struct Cue: Sendable, Equatable {
        var start: Double
        var end: Double
        var text: String
        /// In the upper third of the image (translation of signs, speaker labels): `line:10%`.
        var up = false
    }

    /// `hh:mm:ss.mmm`.
    static func time(ms: Int) -> String {
        String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// WebVTT with ascending times; a cue without duration gets two seconds (the server rejects end <= start).
    static func webvtt(_ cues: [Cue]) -> String {
        var t = "WEBVTT\n"
        for c in cues.sorted(by: { $0.start < $1.start }) {
            let from = max(0, Int((c.start * 1000).rounded()))
            var to = Int((c.end * 1000).rounded())
            if to <= from { to = from + 2000 }
            t += "\n\(time(ms: from)) --> \(time(ms: to))\(c.up ? " line:10%" : "")\n\(c.text)\n"
        }
        return t
    }

    /// White border around the image in pixels (`border`, server session 51). Images from Blu-rays are cropped to the
    /// text; without a border tesseract lost characters at the image edge (Blade Runner 2049, 15 minutes: 14 English lines
    /// without their first letter, "here do" instead of "Where do"; correct from 4 pixels). 24 read both samples best:
    /// Blu-ray equally good from 12, the text sample error-free with 0 to 12 and 24, 32, with 16 once "Apfel" instead of "Äpfel". // language-check: german-data
    /// A server without `border` (before server session 51) ignores it; the image then stays without a border.
    static let border = 24

    /// Path of an image from the schedule (`/api/v1/...`) relative to the API, with `rendering=ocr` and `border`.
    static func imagePath(_ image: String) -> String {
        let p = image.hasPrefix(ServerConnection.api) ? String(image.dropFirst(ServerConnection.api.count)) : image
        return p + (p.contains("?") ? "&" : "?") + "rendering=ocr&border=\(border)"
    }
}

extension Service {
    /// `recognize_subtitles`: load the schedule (while the server is still reading a track from a transport stream, 503:
    /// wait), recognize each image, deliver WebVTT. The server responds with the completed job.
    func recognizeSubtitles(_ a: Job, _ snapshot: Status) async throws -> Job {
        guard let fileId = a.fileId, let track = a.parameter?["track"]?.whole else {
            throw ServiceError.job("job without file_id or parameter.track")
        }
        let language = a.parameter?["tesseract_language"]?.text ?? "eng"
        let server = self.server
        snapshot.set(0, "loading subtitle schedule")
        let plan = try await subtitleSchedule("/files/\(fileId)/subtitles/\(track)?format=images")
        guard !plan.items.isEmpty else { throw ServiceError.job("track \(track) has no images") }

        let folder = server.workFolder + "/\(a.id).ocr"
        snapshot.remember(folder)
        try? FileManager.default.removeItem(atPath: folder)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var cues: [TextRecognition.Cue] = []
        var failure = 0
        var lastError: Error?
        let n = plan.items.count
        for (i, e) in plan.items.enumerated() {
            try Task.checkCancellation()
            snapshot.set(0.02 + 0.9 * Double(i) / Double(n), "image \(i + 1) of \(n)")
            let image = folder + "/\(e.number).png"
            try? FileManager.default.removeItem(atPath: image)
            try await withRetry("\(a.id): loading image \(e.number)") {
                try await server.download(TextRecognition.imagePath(e.image), after: image, size: nil)
            }
            do {
                let text = TextRecognition.sanitize(try await runner.detect(image: image, language: language))
                if !text.isEmpty {
                    let up = plan.resolution.height > 0 && (e.y + e.height / 2) * 3 < plan.resolution.height
                    cues.append(.init(start: e.start, end: e.end, text: text, up: up))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure += 1
                lastError = error
            }
            try? FileManager.default.removeItem(atPath: image)
        }
        if failure > 0 { proto("\(a.id): \(failure) of \(n) images not recognized, last: \(lastError.map { "\($0)" } ?? "")") }
        guard !cues.isEmpty else {
            if let lastError { throw lastError }
            throw ServiceError.job("no text recognized in \(n) images (tesseract, language \(language))")
        }

        snapshot.set(0.95, "delivering subtitles")
        let output = folder + "/detected.vtt"
        try Data(TextRecognition.webvtt(cues).utf8).write(to: URL(fileURLWithPath: output))
        let r = try await withRetry("\(a.id): delivering subtitles") {
            let r = try await server.upload("/jobs/\(a.id)/result", file: output, type: "text/vtt")
            if r.status >= 500 { throw ServiceError.server(status: r.status, r.detail) }
            return r
        }
        guard r.status == 201 else { throw ServiceError.server(status: r.status, "subtitles rejected: \(r.detail)") }
        proto("\(a.id): \(cues.count) of \(n) images recognized")
        return try WireProtocol.decoder.decode(Job.self, from: r.data)
    }

    /// Image schedule; `503` (track still being read) means wait, at most one hour.
    private func subtitleSchedule(_ path: String) async throws -> SubtitleImages {
        let beginning = Date(), server = self.server
        var waitFor = pause
        while true {
            let r = try await withRetry("schedule \(path)") { try await server.request("GET", path) }
            switch r.status {
            case 200:
                do { return try WireProtocol.decoder.decode(SubtitleImages.self, from: r.data) } catch {
                    throw ServiceError.server(status: 200, "schedule unreadable: \(error)")
                }
            case 503 where Date().timeIntervalSince(beginning) < 3600:
                try await Task.sleep(nanoseconds: UInt64(waitFor * 1e9))
                waitFor = min(waitFor * 2, 30)
            default:
                throw ServiceError.server(status: r.status, r.detail)
            }
        }
    }
}
