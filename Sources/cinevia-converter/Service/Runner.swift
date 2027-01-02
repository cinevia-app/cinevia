import CineviaProtocol
import Foundation

/// What this converter can do; sent as `supports` in `POST /jobs/claim`.
struct Can: Sendable, Equatable {
    var kinds: [JobKind]
    var video: [VideoCodec]
    var audio: [AudioCodec]
}

/// A unit of work: job, file from `GET /files/{id}`, input and output (always a `.part` file).
struct Work: Sendable {
    enum Input: Sendable {
        /// Local or via the mount.
        case file(String)
        /// From the server (`GET /files/{id}/stream`), streamed into ffmpeg's stdin.
        case stream(ServerConnection, path: String)
    }

    var job: Job
    var file: File
    var input: Input
    var output: String
    /// For `convert_video`: server (title stream), the job's work folder (kept on cancellation
    /// for resuming) and remaining time in seconds.
    var server: ServerConnection? = nil
    var workFolder: String? = nil
    var remainingTime: (@Sendable (Int?) -> Void)? = nil
    /// One-off events for the converter's log (time jump, ffmpeg without setts); progress only
    /// goes to the server at intervals and would lose them otherwise.
    var hint: (@Sendable (String) -> Void)? = nil
    /// `thumbnail`: which position was picked, with crop and brightness (log, `?second=`).
    var previewSelected: (@Sendable (Thumbnail.Choice) -> Void)? = nil
    /// `backdrop_image`: which position was picked (server session 73).
    var backgroundSelected: (@Sendable (Backdrop.Choice) -> Void)? = nil
    /// Companion audio (server job 70): summary of the passed self-check, sent to the server with the result.
    var companionAudioChecked: (@Sendable ([String: JSONValue]) -> Void)? = nil
    /// Companion audio: explicitly named finished audio files to adopt (`serve --audio-file`).
    var audioFiles: [String] = []

    /// `convert_audio` as companion audio (audio file only), not as a full copy.
    var companionAudio: Bool { Self.isCompanionAudio(job) }
    static func isCompanionAudio(_ a: Job) -> Bool { a.kind == .convertAudio && a.parameter?["companion_audio"]?.bool == true }
}

/// Runs work. Progress 0...1 with a short message; cancellation via the task.
protocol Runner: Sendable {
    var capabilities: Can { get }
    /// Does the kind need a file as input (otherwise a stream works)?
    func needsFile(_ kind: JobKind) -> Bool
    func run(_ a: Work, progress: @escaping @Sendable (Double, String) -> Void) async throws
    /// `recognize_subtitles`: text of a subtitle image (PNG) in language `language` (tesseract code).
    func detect(image: String, language: String) async throws -> String
    /// Missing tools for `missing` in the claim (server overview; with kinds present, no reason in `/health`).
    var missing: [String] { get }
    /// Sentence for the log on start about text recognition (nil: nothing to say).
    var tesseractMessage: String? { get }
}

extension Runner {
    var missing: [String] { [] }
    var tesseractMessage: String? { nil }
    func detect(image: String, language: String) async throws -> String {
        throw ServiceError.job("this converter cannot do recognize_subtitles")
    }
}

/// The real tools: ffmpeg for `convert_audio`, the own `smooth` command (as a
/// subprocess, so that cancellation reliably stops VideoToolbox) for `smooth`.
struct Tools: Runner {
    var ffmpeg: String?
    /// Path of this program, for `smooth` as a subprocess; nil = no smoothing.
    var itself: String?
    /// ffmpeg has libx264 (for `convert_video`).
    var x264 = false
    /// Segments of a `convert_video` that encode concurrently (`--parallel`, default cores/2).
    var parallel = 1
    /// tesseract for `recognize_subtitles` (only in the converter, never in the server) and its language data.
    var tesseract: String? = nil
    var tesseractLanguages: Set<String> = []
    /// First line of `tesseract --version` ("tesseract 5.5.0"), for the message on start (server session 59).
    var tesseractVersion: String? = nil

    /// Default for `--parallel`: half the cores, at least 1 (Pi 5: 2). libx264 `veryfast` does not use
    /// all cores at 720x576; two segments at once fill them.
    static var parallelStandard: Int { max(1, ProcessInfo.processInfo.activeProcessorCount / 2) }

    static func determine(ffmpeg: String?, parallel: Int = parallelStandard) -> Tools {
        var smooth = false
        #if os(macOS)
        if #available(macOS 15.4, *) { smooth = true }
        #endif
        let f = Subprocess.search(ffmpeg ?? "ffmpeg")
        let t = Subprocess.search("tesseract")
        return Tools(ffmpeg: f, itself: smooth ? Bundle.main.executablePath : nil, x264: f.map(Self.hasX264) ?? false, parallel: parallel,
                         tesseract: t, tesseractLanguages: t.map(Self.tesseractLanguages) ?? [], tesseractVersion: t.flatMap(Self.tesseractVersion))
    }

    /// `tesseract --version`: the first line starting with "tesseract" (stdout or stderr, depending on version).
    static func tesseractVersion(_ tesseract: String) -> String? {
        guard let e = try? Subprocess(tesseract, ["--version"]).waitFor() else { return nil }
        return TextRecognition.version(String(decoding: e.stdout + e.stderr, as: UTF8.self))
    }

    /// A sentence for the log on start: whether and with what `recognize_subtitles` works.
    var tesseractMessage: String? {
        guard let tesseract else { return "tesseract missing: recognize_subtitles off (Raspberry Pi and Debian: sudo apt update && sudo apt install -y tesseract-ocr tesseract-ocr-deu)" }
        let v = tesseractVersion ?? "tesseract (version unknown)"
        guard !tesseractLanguages.isEmpty else { return "\(v) at \(tesseract) without language data: recognize_subtitles off" }
        return "\(v) at \(tesseract), languages \(tesseractLanguages.sorted().joined(separator: ", ")): recognize_subtitles on"
    }

    /// `tesseract --list-langs` (the list is on stdout or stderr, depending on version).
    static func tesseractLanguages(_ tesseract: String) -> Set<String> {
        guard let e = try? Subprocess(tesseract, ["--list-langs"]).waitFor(), e.status == 0 else { return [] }
        return TextRecognition.languages(String(decoding: e.stdout + e.stderr, as: UTF8.self))
    }

    /// `ffmpeg -encoders` lists libx264.
    static func hasX264(_ ffmpeg: String) -> Bool {
        guard let e = try? Subprocess(ffmpeg, ["-hide_banner", "-encoders"]).waitFor() else { return false }
        return String(decoding: e.stdout, as: UTF8.self).contains(" libx264 ")
    }

    var capabilities: Can {
        var f = Can(kinds: [], video: [], audio: [])
        if itself != nil { f.kinds.append(.smooth); f.video = [.hevc] }
        if ffmpeg != nil { f.kinds.append(.convertAudio); f.audio = [.eac3, .ac3, .aac, .flac, .pcm] }
        if ffmpeg != nil, x264 { f.kinds.append(.convertVideo); f.video.append(.h264) }
        if ffmpeg != nil { f.kinds.append(.thumbnail); f.kinds.append(.backdrop) }
        if tesseract != nil, !tesseractLanguages.isEmpty { f.kinds.append(.recognizeSubtitles) }
        return f
    }

    /// ffmpeg for everything except `smooth`, tesseract with language data for `recognize_subtitles` (docs/converter.md 11).
    var missing: [String] {
        (ffmpeg == nil ? ["ffmpeg"] : []) + (tesseract == nil || tesseractLanguages.isEmpty ? ["tesseract"] : [])
    }

    func needsFile(_ kind: JobKind) -> Bool { ![.convertAudio, .convertVideo, .thumbnail, .recognizeSubtitles, .backdrop].contains(kind) }

    func detect(image: String, language: String) async throws -> String {
        guard let tesseract else { throw ServiceError.job("recognize_subtitles needs tesseract") }
        let l = TextRecognition.language(language, present: tesseractLanguages)
        let e = try await Subprocess(tesseract, TextRecognition.arguments(image: image, language: l)).run()
        try Task.checkCancellation()
        guard e.status == 0 else { throw ServiceError.program("tesseract (\(l)): \(e.errorText.prefix(300))") }
        return String(decoding: e.stdout, as: UTF8.self)
    }

    func run(_ a: Work, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        switch a.job.kind {
        case .convertAudio where a.companionAudio:
            guard let ffmpeg else { throw ServiceError.job("ffmpeg missing") }
            try await Self.companionAudio(a, ffmpeg: ffmpeg, progress: progress)
        case .convertAudio:
            guard let ffmpeg else { throw ServiceError.job("ffmpeg missing") }
            try await Self.convertAudio(a, ffmpeg: ffmpeg, progress: progress)
        case .smooth:
            guard let itself else { throw ServiceError.job("smoothing only works on macOS 15.4 or later") }
            try await Self.smooth(a, itself: itself, progress: progress)
        case .convertVideo:
            guard let ffmpeg, x264 else { throw ServiceError.job("convert_video needs ffmpeg with libx264") }
            guard let server = a.server, let folder = a.workFolder else { throw ServiceError.job("convert_video without server or work folder") }
            try await VideoConversion.run(a, ffmpeg: ffmpeg, server: server, folder: folder,
                                                 report: .init(progress: progress, remainingTime: a.remainingTime ?? { _ in },
                                                              hint: a.hint ?? { _ in }), parallel: parallel)
        case .thumbnail:
            guard let ffmpeg else { throw ServiceError.job("thumbnail needs ffmpeg") }
            try await Thumbnail.run(a, ffmpeg: ffmpeg, progress: progress)
        case .backdrop:
            guard let ffmpeg else { throw ServiceError.job("backdrop_image needs ffmpeg") }
            try await Backdrop.run(a, ffmpeg: ffmpeg, progress: progress)
        default:
            throw ServiceError.job("this converter cannot do \(a.job.kind)")
        }
    }

    // MARK: Companion audio

    /// Compute and check the audio file; put the report next to the output (`<audio file>.check.json`; with a finding
    /// next to the `.part`, which is kept for inspection).
    static func companionAudio(_ a: Work, ffmpeg: String, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        guard let folder = a.workFolder else { throw ServiceError.job("companion audio without work folder") }
        let e = try await CompanionAudio.run(a, ffmpeg: ffmpeg, folder: folder, progress: progress, hint: a.hint ?? { _ in })
        let target = a.output.hasSuffix(".part") && e.check.passed ? String(a.output.dropLast(5)) : a.output
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(e.check).write(to: URL(fileURLWithPath: target + ".check.json"))
        let z = e.check.summary
        guard e.check.passed else {
            let reason = e.check.findings.first ?? "?"
            throw ServiceError.check(Message("companion_audio_check", ["reason": .text(reason), "count": .whole(e.check.findings.count),
                                                                        "check": .object(z)]))
        }
        a.hint?("self-check passed: " + e.check.tracks.map { s in
            "track \(s.track) \(s.allocationSource)->\(s.allocationTarget) offset \(s.offsetMax.map(String.init) ?? "-") error margin \(s.errorDistanceMin.map { String(format: "%.1f", $0) } ?? "-") dB level \(s.levelMax.map { String(format: "%+.2f", $0) } ?? "-") dB"
        }.joined(separator: "; "))
        a.companionAudioChecked?(z)
    }

    // MARK: convert_audio

    /// ffmpeg encoder and bitrate per target.
    static func encoder(_ c: AudioCodec) -> (name: String, bitrate: String?, sampleRate: String?)? {
        switch c {
        case .eac3: ("eac3", "640k", "48000")
        case .ac3: ("ac3", "640k", "48000")
        case .aac: ("aac", "512k", nil)
        case .flac: ("flac", nil, nil)
        case .pcm: ("pcm_s24le", nil, nil)
        default: nil
        }
    }

    /// Arguments for ffmpeg: copy video, all tracks, chapters and attachments; re-encode only the named
    /// audio tracks (`parameter.tracks`, track numbers from `tech.audio`).
    static func audioArguments(_ job: Job, tech: Tech, input: String, output: String) throws -> [String] {
        guard let target = job.target?.audio, let enc = encoder(target) else {
            throw ServiceError.job("this converter cannot do target \(job.target?.audio?.rawValue ?? "missing")")
        }
        let tracks = job.parameter?["tracks"]?.list?.compactMap(\.whole) ?? []
        guard !tracks.isEmpty else { throw ServiceError.job("parameter.tracks missing") }
        let channels = job.parameter?["channels"]?.whole
        var a = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-progress", "pipe:1", "-nostats",
                 "-i", input, "-map", "0", "-c", "copy"]
        for n in tracks {
            guard let k = tech.audio.firstIndex(where: { $0.track == n }) else {
                throw ServiceError.job("track \(n) is not in the file's tech info")
            }
            a += ["-c:a:\(k)", enc.name]
            if let b = enc.bitrate { a += ["-b:a:\(k)", b] }
            if let r = enc.sampleRate { a += ["-ar:a:\(k)", r] }
            // AC-3 and E-AC-3 carry at most 5.1 in ffmpeg
            let source = tech.audio[k].channels ?? 0
            if let channels { a += ["-ac:a:\(k)", String(channels)] }
            else if [.eac3, .ac3].contains(target), source > 6 { a += ["-ac:a:\(k)", "6"] }
        }
        let format = job.target?.container == .mp4 ? "mp4" : "matroska"
        a += ["-f", format, output]
        return a
    }

    static func convertAudio(_ a: Work, ffmpeg: String, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let duration = a.file.tech.duration ?? 0
        let target = a.job.target?.audio?.rawValue ?? "?"
        let line: @Sendable (Int, String) -> Void = { identifier, z in
            guard identifier == 1, z.hasPrefix("out_time_us="), let us = Double(z.dropFirst(12)), duration > 0 else { return }
            let s = us / 1e6
            progress(min(1, max(0, s / duration)), "audio to \(target): \(Self.time(s)) of \(Self.time(duration))")
        }
        switch a.input {
        case let .file(path):
            let e = try await Subprocess(ffmpeg, try audioArguments(a.job, tech: a.file.tech, input: path, output: a.output))
                .run(line: line)
            try Task.checkCancellation()
            guard e.status == 0 else { throw ServiceError.program("ffmpeg \(e.status): \(e.errorText)") }
        case let .stream(server, path):
            let pipeEnd = try Subprocess.PipePair()
            let curl = server.stream(path)
            let ff = Subprocess(ffmpeg, try audioArguments(a.job, tech: a.file.tech, input: "pipe:0", output: a.output))
            async let load = curl.run(input: .data(server.config), output: .pipeEnd(pipeEnd))
            async let convert = ff.run(input: .pipeEnd(pipeEnd), line: line)
            let (l, w) = try await (load, convert)
            try Task.checkCancellation()
            guard w.status == 0 else {
                if l.status != 0, !l.readerDone { throw ServiceError.onLoad("original from the server", file: ServerConnection.fileFrom(path), l) }
                throw ServiceError.program("ffmpeg \(w.status): \(w.errorText)")
            }
            guard l.status == 0 || l.readerDone else { throw ServiceError.onLoad("original from the server", file: ServerConnection.fileFrom(path), l) }
        }
    }

    /// "3,1 GB", "512 MB", "12 KB" (decimal like df -H).
    static func bytes(_ n: Int64) -> String {
        let d = Double(n)
        if d >= 1e9 { return String(format: "%.1f GB", d / 1e9).replacingOccurrences(of: ".", with: ",") }
        if d >= 1e6 { return "\(Int((d / 1e6).rounded())) MB" }
        return "\(Int((d / 1e3).rounded())) KB"
    }

    static func time(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    // MARK: smooth

    static func smoothArguments(_ a: Work, input: String) -> [String] {
        let frameRate = a.job.parameter?["frame_rate"]?.number ?? 60
        var r = ["smooth", input, a.output, "--frame-rate", String(frameRate), "--overwrite"]
        if let m = a.job.parameter?["mode"]?.text { r += ["--mode", m] }
        if let q = a.job.parameter?["quality"]?.whole { r += ["--quality", String(q)] }
        if let b = a.job.parameter?["bitrate_mbit"]?.number { r += ["--bitrate-mbit", String(b)] }
        return r
    }

    static func smooth(_ a: Work, itself: String, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        guard case let .file(input) = a.input else { throw ServiceError.job("smoothing needs the file") }
        // `smooth` writes "\r 12.3 %  message" to stderr
        let e = try await Subprocess(itself, smoothArguments(a, input: input)).run { identifier, z in
            guard identifier == 2 else { return }
            let t = z.trimmingCharacters(in: .whitespaces)
            guard let p = t.firstIndex(of: "%"), let value = Double(t[..<p].trimmingCharacters(in: .whitespaces)) else { return }
            progress(min(1, value / 100), t[t.index(after: p)...].trimmingCharacters(in: .whitespaces))
        }
        try Task.checkCancellation()
        guard e.status == 0 else {
            let last = e.errorText.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).last.map(String.init) ?? ""
            throw ServiceError.program("smooth \(e.status): \(last)")
        }
    }
}
