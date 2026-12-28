import CineviaProtocol
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Companion audio (server job 70, docs/converter.md 13): DTS, DTS-HD and TrueHD tracks of a version are encoded once as
/// E-AC-3 into an audio-only file (`.mka`) next to the original. The video is never copied.
///
/// Steps:
/// 1. Channel layout of each track from ffmpeg's header line (`Stream ... Audio: dts (DTS-HD MA), 48000 Hz, 7.1`);
///    7.1 and 6.1 are explicitly downmixed to 5.1 (`pan`, per side the side and back channel at -3 dB), 5.1 stays,
///    mono and stereo stay. An unknown layout with more than 6 channels is an error (no silent dropping).
/// 2. One encoder per track (`ffmpeg -f f32le -i <fifo> -c:a eac3 -b:a 640k -f eac3`) that reads from a named pipe.
///    Before the first sample come 1280 silent samples, at the end as many as needed to fill the frames; the first
///    E-AC-3 frame (only lead-in and the encoder delay of 256 samples) is dropped when muxing
///    (`-skip_initial_bytes`). So the first frame of the audio file starts at time 0 with the first sample, without
///    `CodecDelay`, and a decoder needs no prior knowledge.
/// 3. Per part (PlayItem: bytes of the title stream; for files the whole file) two ffmpeg processes in a row
///    (`Source.decode`): the first decodes and brings every track to one fixed format (48 kHz, float, target layout,
///    mix), the second does the timing: `-copyts`, per track `atrim` from IN to OUT (clip time), time reset to 0,
///    `aresample` with hard correction of gaps from 1 ms, `apad`/`atrim` to exactly as many samples as the part lasts
///    in the playlist (boundaries from the summed 90 kHz times, rounded, so without drift). It writes into the
///    encoders' pipes. In one process a format change inside the track (24-bit logo, 16-bit movie) made ffmpeg rebuild
///    the filters, and padding and trimming started over: the audio file got too long.
/// 4. Muxing without re-encoding (`-c copy -f matroska`), language and title per track, order as in the
///    source.
/// 5. Self-check (`CompanionAudioCheck`) before the result is delivered. If it finds nothing but clipping (a source mastered
///    up to full scale, raised by the coding), the affected tracks are encoded once more, quieter by as much as needed.
enum CompanionAudio {
    static let sampleRate = 48_000
    /// Samples per E-AC-3 frame (6 blocks of 256).
    static let frame = 1536
    /// Silence before the first sample: together with the encoder delay (256) exactly one frame, which is dropped.
    static let leadIn = 1280
    static let bitrate = "640k"

    struct MediaTrack: Sendable, Equatable {
        var track: Int
        var codec: String
        var channels: Int?
        var language: String?
        var label: String?
        /// Disc image: PID in the title stream.
        var pid: Int?
        /// File: position among the container's audio tracks (from 0, as in `-map 0:a:<index>`).
        var index: Int?
    }

    /// An entry of the entry point map: clip time (90 kHz) and byte in the title stream.
    struct Marker: Sendable, Equatable { var pts: Int64; var byte: Int }

    /// A PlayItem in the title stream.
    struct Part: Sendable, Equatable {
        /// Bytes `from..<to` in the title stream.
        var from: Int
        var to: Int
        /// IN and OUT in the clip (90 kHz, like the PTS).
        var one: Int64
        var off: Int64
        /// Start in the playlist (90 kHz).
        var start: Int64
        var markers: [Marker] = []
    }

    struct Plan: Sendable, Equatable {
        var tracks: [MediaTrack]
        /// nil: a file (MKV, M2TS), container time.
        var parts: [Part]?
        /// Duration in seconds (playlist or file).
        var duration: Double
        /// Sample boundaries of the parts in the audio file, from 0 to the total count.
        var limits: [Int]
        var total: Int { limits.last ?? 0 }
        var discImage: Bool { parts != nil }
        /// Frames of the audio file (rounded up) and its duration in samples.
        var frameNumber: Int { (total + CompanionAudio.frame - 1) / CompanionAudio.frame }
    }

    // MARK: Plan from the job

    static func plan(_ a: Job) throws -> Plan {
        let p = a.parameter ?? [:]
        guard let info = p["track_info"]?.list, !info.isEmpty else { throw ServiceError.job("Companion audio without parameter.track_info") }
        let tracks: [MediaTrack] = try info.map { w in
            guard let o = w.object, let n = o["track"]?.whole, let c = o["codec"]?.text else { throw ServiceError.job("parameter.track_info incomplete") }
            return MediaTrack(track: n, codec: c, channels: o["channels"]?.whole, language: o["language"]?.text, label: o["label"]?.text,
                        pid: o["pid"]?.whole, index: o["index"]?.whole)
        }
        if let raw = p["parts"]?.list {
            let parts: [Part] = try raw.map { w in
                guard let o = w.object, let from = o["from"]?.whole, let to = o["to"]?.whole, to > from,
                      let one = o["one"]?.whole, let off = o["off"]?.whole, off > one, let start = o["start"]?.whole else {
                    throw ServiceError.job("parameter.parts incomplete")
                }
                let markers = (o["markers"]?.list ?? []).compactMap { m -> Marker? in
                    guard let l = m.list, l.count == 2, let t = l[0].whole, let b = l[1].whole else { return nil }
                    return Marker(pts: Int64(t), byte: b)
                }
                return Part(from: from, to: to, one: Int64(one), off: Int64(off), start: Int64(start), markers: markers)
            }
            guard !parts.isEmpty else { throw ServiceError.job("parameter.parts empty") }
            guard tracks.allSatisfy({ $0.pid != nil }) else { throw ServiceError.job("Companion audio from a disc image needs the PID of each track") }
            // Boundaries from the summed time (90 kHz), each rounded to one sample: no drift over 3 h
            var g = [0], t: Int64 = 0
            for x in parts { t += x.off - x.one; g.append(Int((Double(t) * Double(sampleRate) / 90_000).rounded())) }
            return Plan(tracks: tracks, parts: parts, duration: Double(t) / 90_000, limits: g)
        }
        guard let d = p["duration"]?.number, d > 0 else { throw ServiceError.job("Companion audio without parameter.duration") }
        guard tracks.allSatisfy({ $0.index != nil }) else { throw ServiceError.job("Companion audio from a file needs the index of each track") }
        return Plan(tracks: tracks, parts: nil, duration: d, limits: [0, Int((d * Double(sampleRate)).rounded())])
    }

    // MARK: Channel layout

    /// What the decoder delivers and how it goes into the audio file.
    struct Allocation: Sendable, Equatable {
        /// Layout of the source (ffmpeg name).
        var source: String
        /// Layout of the audio file.
        var target: String
        var channels: Int
        /// `pan` filter for the mix, nil = unchanged.
        var mix: String?
    }

    /// Layouts that E-AC-3 (ffmpeg) carries unchanged.
    static let unchanged: [String: Int] = [
        "mono": 1, "stereo": 2, "2.1": 3, "3.0": 3, "3.0(back)": 3, "3.1": 4, "4.0": 4, "4.1": 5, "quad": 4, "quad(side)": 4,
        "5.0": 5, "5.0(side)": 5, "5.1": 6, "5.1(side)": 6,
    ]

    static func allocation(_ source: String) throws -> Allocation {
        if let n = unchanged[source] { return Allocation(source: source, target: source, channels: n, mix: nil) }
        let w = "0.7071"
        let pan: String? = switch source {
        // FL FR FC LFE BL BR SL SR
        case "7.1": "FL=FL|FR=FR|FC=FC|LFE=LFE|SL=\(w)*SL+\(w)*BL|SR=\(w)*SR+\(w)*BR"
        // FL FR FC LFE BL BR FLC FRC
        case "7.1(wide)": "FL=FL+\(w)*FLC|FR=FR+\(w)*FRC|FC=FC|LFE=LFE|SL=BL|SR=BR"
        // FL FR FC LFE FLC FRC SL SR
        case "7.1(wide-side)": "FL=FL+\(w)*FLC|FR=FR+\(w)*FRC|FC=FC|LFE=LFE|SL=SL|SR=SR"
        // FL FR FC LFE BC SL SR
        case "6.1": "FL=FL|FR=FR|FC=FC|LFE=LFE|SL=SL+\(w)*BC|SR=SR+\(w)*BC"
        // FL FR FC LFE BC BL BR
        case "6.1(back)": "FL=FL|FR=FR|FC=FC|LFE=LFE|SL=BL+\(w)*BC|SR=BR+\(w)*BC"
        // FL FR FC LFE FLC FRC BC: center channels as with wide, back channel to both sides
        case "6.1(front)": "FL=FL+\(w)*FLC|FR=FR+\(w)*FRC|FC=FC|LFE=LFE|SL=\(w)*BC|SR=\(w)*BC"
        default: nil
        }
        guard let pan else {
            throw ServiceError.job("Companion audio does not know channel layout \(source); no downmix to 5.1 without dropping channels")
        }
        return Allocation(source: source, target: "5.1(side)", channels: 6, mix: "pan=5.1(side)|" + pan)
    }

    /// Layouts from ffmpeg's header line: per PID (`[0x1100]`) or per position among the audio tracks.
    static func allocations(header: String) -> (pid: [Int: String], index: [String]) {
        var pid: [Int: String] = [:], index: [String] = []
        for z in header.split(separator: "\n") where z.contains("Stream #") && z.contains(": Audio: ") {
            let parts = z.components(separatedBy: ": Audio: ")
            guard parts.count == 2 else { continue }
            let fields = parts[1].components(separatedBy: ", ")
            // codec (profile), rate Hz, layout, format[, bitrate] ...
            guard let hz = fields.firstIndex(where: { $0.hasSuffix(" Hz") }), hz + 1 < fields.count else { index.append("?"); continue }
            var b = fields[hz + 1].trimmingCharacters(in: .whitespaces)
            if b.hasSuffix(" channels") { b = "?" + b }
            index.append(b)
            if let on = parts[0].range(of: "[0x"), let too = parts[0][on.upperBound...].firstIndex(of: "]"),
               let n = Int(parts[0][on.upperBound..<too], radix: 16) {
                pid[n] = b
            }
        }
        return (pid, index)
    }

    // MARK: Filter

    /// First process, per track: one fixed format, whatever the decoder delivers in between (sample format, rate or layout
    /// may change inside a track). The layout goes to the source's first, then the mix.
    static func uniform(_ b: Allocation) -> String {
        var k = "aformat=sample_fmts=flt:sample_rates=\(sampleRate):channel_layouts=\(b.source)"
        if let m = b.mix { k += "," + m + ",aformat=sample_fmts=flt" }
        return k
    }

    /// Second process, per track: from `start` to `end` (seconds in the stream), time reset to 0, hard correction of gaps, volume,
    /// exactly `count` samples. `channelmap` only names the channels again (NUT carries their number, not the layout).
    static func chain(start: Double, end: Double, count: Int, allocation: Allocation, gain: Double = 0) -> String {
        let s = number(start), e = number(end)
        var k = "channelmap=channel_layout=\(allocation.target)"
        k += ",atrim=start=\(s):end=\(e),asetpts=PTS-\(s)/TB,aresample=\(sampleRate):async=1:min_hard_comp=0.001:first_pts=0"
        if gain != 0 { k += String(format: ",volume=%.2fdB", gain) }
        k += ",aformat=sample_fmts=flt:channel_layouts=\(allocation.target),apad=whole_len=\(count),atrim=end_sample=\(count)"
        return k
    }

    /// Map specifier of a track in the source.
    static func intake(_ s: MediaTrack) -> String {
        if let pid = s.pid { return "0:i:\(pid)" }
        return "0:a:\(s.index ?? 0)"
    }

    static func number(_ d: Double) -> String { String(format: "%.6f", d) }

    // MARK: Run

    struct Outcome: Sendable {
        var check: CompanionAudioCheck.Report
        var duration: Double
    }

    /// Computes the audio file to `a.output` (Matroska), checks it and returns the report. For disc images the input
    /// is always the title stream from the server, for files `a.input` (file via the mount or downloaded).
    static func run(_ a: Work, ffmpeg: String, folder: String, nice: Bool = true,
                           progress: @escaping @Sendable (Double, String) -> Void,
                           hint: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Outcome {
        let plan = try plan(a.job)
        let fm = FileManager.default
        try? fm.removeItem(atPath: folder)
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: folder) }
        let source = try Source(a: a, plan: plan)

        // 1. Channel layout from the header line
        progress(0, "Companion audio: reading tracks")
        let header = try await source.header(ffmpeg: ffmpeg)
        let (perPid, perIndex) = allocations(header: header)
        var allocations: [Allocation] = []
        for s in plan.tracks {
            let b = s.pid.flatMap { perPid[$0] } ?? s.index.flatMap { $0 < perIndex.count ? perIndex[$0] : nil }
            guard let b, !b.hasPrefix("?") else {
                throw ServiceError.job("Track \(s.track) (\(s.pid.map { String(format: "PID 0x%04x", $0) } ?? "index \(s.index ?? -1)")): channel layout not recognized")
            }
            let x = try allocation(b)
            if let k = s.channels, k != Self.channelsFrom(b), unchanged[b] == nil || k > 6 {
                hint("Track \(s.track): catalog says \(k) channels, ffmpeg \(b)")
            }
            allocations.append(x)
            if x.mix != nil { hint("Track \(s.track): \(b) becomes 5.1 (\(x.mix!.dropFirst(14)))") }
        }

        // If a fully computed audio file for exactly this plan exists (the check failed back then or had a wrong
        // finding): adopt it and only check again (server session 84; on the Pi 16 min of computing for job 542)
        var gains = plan.tracks.map { _ in 0.0 }
        let searchPlaces = [Self.folderFrom(folder), Self.folderFrom(a.output)]
        if let old = try Self.existingAudioFile(plan: plan, files: a.audioFiles, places: searchPlaces, except: a.output, ffmpeg: ffmpeg) {
            hint("Audio file \(old) matches the plan (\(plan.frameNumber) frames, \(plan.tracks.count) tracks): adopted, only the self-check runs")
            gains = Self.gains(of: old, plan)
            try? fm.removeItem(atPath: a.output)
            // move; if that fails (different owner, read-only), copy
            do {
                try fm.moveItem(atPath: old, toPath: a.output)
                try? fm.removeItem(atPath: old + ".check.json")
                try? fm.removeItem(atPath: old + ".plan.json")
            } catch {
                try fm.copyItem(atPath: old, toPath: a.output)
            }
        } else {
            try await compute(plan: plan, allocations: allocations, gains: gains, a: a, source: source, ffmpeg: ffmpeg, folder: folder, nice: nice,
                              progress: progress)
        }

        // 5. Self-check; with nothing but clipping the affected tracks once more, quieter
        var round = 0
        while true {
            let e = try await selfCheck(plan: plan, allocations: allocations, gains: gains, a: a, source: source, ffmpeg: ffmpeg, folder: folder,
                                        progress: progress)
            guard !e.check.passed, round < 2, let quieter = CompanionAudioCheck.quieter(e.check, gains) else { return e }
            round += 1
            for (k, g) in quieter.enumerated() where g != gains[k] {
                hint("Track \(plan.tracks[k].track): clipping, encoded once more with \(String(format: "%.1f", g)) dB")
            }
            gains = quieter
            try await compute(plan: plan, allocations: allocations, gains: gains, a: a, source: source, ffmpeg: ffmpeg, folder: folder, nice: nice,
                              progress: progress)
        }
    }

    /// Steps 2 to 4: encode all tracks (`gains` in dB, 0 = unchanged) and mux them to `a.output`.
    private static func compute(plan: Plan, allocations: [Allocation], gains: [Double], a: Work, source: Source, ffmpeg: String, folder: String,
                                nice: Bool, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let fm = FileManager.default
        // 2. One encoder per track on a named pipe
        var pipes: [Conduit] = []
        defer { for p in pipes { p.closeNow() } }
        var encoder: [Task<Subprocess.Outcome, Error>] = []
        let preamble = nice ? Self.nicePreamble : []
        for (k, b) in allocations.enumerated() {
            let r = try Conduit(folder + "/pcm-\(k + 1)")
            pipes.append(r)
            let args = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-f", "f32le", "-ar", String(sampleRate), "-ch_layout", b.target,
                        "-i", r.path, "-c:a", "eac3", "-b:a", bitrate, "-f", "eac3", folder + "/track-\(k + 1).eac3"]
            let p = Subprocess(preamble.first ?? ffmpeg, preamble.isEmpty ? args : Array(preamble.dropFirst()) + [ffmpeg] + args)
            encoder.append(Task { try await p.run() })
        }
        func encoderCancel() { for e in encoder { e.cancel() } }
        // Watchdog: if an encoder ends before we have closed its pipe, it has given up. Then give up all pipes,
        // so that silence() and the decoder do not wait for it forever, and report its error.
        let pipeList = pipes, encoderNow = encoder, tracks = plan.tracks.map(\.track)
        let early = Early()
        let watchdog = Task {
            await withTaskGroup(of: (Int, Subprocess.Outcome?).self) { g in
                for (k, e) in encoderNow.enumerated() { g.addTask { (k, try? await e.value) } }
                for await (k, x) in g where !pipeList[k].closed {
                    early.set("ffmpeg (encoder track \(tracks[k])) ended prematurely"
                                    + (x.map { " \($0.status): \($0.errorText.suffix(400))" } ?? ""))
                    for r in pipeList { r.giveUp() }
                    break
                }
            }
        }
        defer { watchdog.cancel() }
        do {
            for (k, r) in pipes.enumerated() { try await r.silence(leadIn, channels: allocations[k].channels) }

            // 3. Decode the parts
            let parts = plan.parts ?? [Part(from: 0, to: 0, one: 0, off: Int64((plan.duration * 90_000).rounded()), start: 0)]
            let startTime = Date()
            for (i, t) in parts.enumerated() {
                try Task.checkCancellation()
                let count = plan.limits[i + 1] - plan.limits[i]
                let start = plan.discImage ? Double(t.one) / 90_000 : 0
                let end = plan.discImage ? Double(t.off) / 90_000 : plan.duration
                // A very short part may lack tracks (black second at the end of a disc): silence there
                let missing = try await source.missing(plan, part: i, ffmpeg: ffmpeg)
                for k in missing.sorted() { try await pipes[k].silence(count, channels: allocations[k].channels) }
                let present = plan.tracks.indices.filter { !missing.contains($0) }
                if present.isEmpty { continue }
                var graph: [String] = [], outputs: [String] = []
                for (n, k) in present.enumerated() {
                    graph.append("[0:a:\(n)]" + chain(start: start, end: end, count: count, allocation: allocations[k], gain: gains[k]) + "[o\(k + 1)]")
                    outputs += ["-map", "[o\(k + 1)]", "-f", "f32le", pipes[k].path]
                }
                let to = plan.limits[i]
                let total = plan.total
                let n = parts.count
                let line: @Sendable (Int, String) -> Void = { identifier, z in
                    guard identifier == 1, z.hasPrefix("out_time_us="), let us = Double(z.dropFirst(12)) else { return }
                    let pos = Double(to) + us / 1e6 * Double(sampleRate)
                    let s = pos / Double(sampleRate)
                    let duration = Date().timeIntervalSince(startTime)
                    let tempo = duration > 1 ? String(format: ", %.1fx", s / duration) : ""
                    progress(min(0.9, 0.9 * pos / Double(max(1, total))),
                                "Companion audio: \(Tools.time(s)) of \(Tools.time(Double(total) / Double(sampleRate)))" + (n > 1 ? " (part \(i + 1) of \(n))" : "") + tempo)
                }
                let e = try await source.decode(ffmpeg: ffmpeg, part: plan.discImage ? t : nil, tracks: present.map { (plan.tracks[$0], allocations[$0]) },
                                                global: ["-progress", "pipe:1", "-nostats"],
                                                arguments: ["-filter_complex", graph.joined(separator: ";")] + outputs, preamble: preamble, line: line)
                try Task.checkCancellation()
                guard e.status == 0 else { throw ServiceError.program("ffmpeg (part \(i + 1)) \(e.status): \(e.errorText.suffix(400))") }
            }
            // Fill up the frames, close the pipes: the encoders see the end
            let pad = plan.frameNumber * frame - plan.total
            for (k, r) in pipes.enumerated() {
                try await r.silence(pad, channels: allocations[k].channels)
                r.closeNow()
            }
        } catch {
            for r in pipes { r.giveUp() }
            encoderCancel()
            if let reason = early.reason { throw ServiceError.program(reason) }
            throw error
        }
        // The encoders are separate tasks: cancelling the job reaches them here only via the handler (otherwise they
        // would keep running after DELETE until they end on their own; Pi, job 541)
        for (k, e) in encoder.enumerated() {
            let x = try await withTaskCancellationHandler { try await e.value } onCancel: {
                for r in pipeList { r.giveUp() }
                for e in encoderNow { e.cancel() }
            }
            guard x.status == 0 else { throw ServiceError.program("ffmpeg (encoder track \(plan.tracks[k].track)) \(x.status): \(x.errorText.suffix(400))") }
        }
        try Task.checkCancellation()

        // 4. Mux without the first frame
        progress(0.9, "Companion audio: muxing")
        var args = ["-nostdin", "-hide_banner", "-v", "error", "-y"]
        for k in plan.tracks.indices {
            let file = folder + "/track-\(k + 1).eac3"
            let frameInfo = try Self.frameRead(file)
            guard frameInfo.count == plan.frameNumber + 1 else {
                throw ServiceError.program("Encoder track \(plan.tracks[k].track): \(frameInfo.count) frames instead of \(plan.frameNumber + 1)")
            }
            args += ["-skip_initial_bytes", String(frameInfo.earliest), "-f", "eac3", "-i", file]
        }
        for k in plan.tracks.indices { args += ["-map", "\(k):a"] }
        args += ["-c", "copy"]
        for (k, s) in plan.tracks.enumerated() {
            args += ["-metadata:s:a:\(k)", "language=\(LanguageCode.normalize(s.language ?? "") ?? "und")"]   // "und" = ISO 639-2 undetermined; language-check: german-data
            args += ["-metadata:s:a:\(k)", "title=\(title(s, allocations[k]))"]
            args += ["-disposition:a:\(k)", k == 0 ? "default" : "0"]
        }
        args += ["-metadata", "title=Companion audio", "-f", "matroska", a.output]
        let m = try await Subprocess(ffmpeg, args).run()
        try Task.checkCancellation()
        guard m.status == 0 else { throw ServiceError.program("ffmpeg (mux) \(m.status): \(m.errorText.suffix(400))") }

        // Plan next to the audio file: if the check fails, a later job can tell from it whether it can adopt the file
        try? Self.planRemark(plan, gains: gains).write(to: URL(fileURLWithPath: a.output + ".plan.json"))
    }

    static func selfCheck(plan: Plan, allocations: [Allocation], gains: [Double], a: Work, source: Source, ffmpeg: String, folder: String,
                               progress: @escaping @Sendable (Double, String) -> Void) async throws -> Outcome {
        progress(0.92, "Companion audio: self-check")
        // If the check itself fails (not its finding), the fully computed audio file stays as `.part`, as with
        // a finding (server session 82: otherwise 20 min of computing were lost on the Pi); cancellation stays cancellation.
        let report: CompanionAudioCheck.Report
        do {
            report = try await CompanionAudioCheck.check(plan: plan, allocations: allocations, gains: gains, audioFile: a.output, source: source,
                                                       ffmpeg: ffmpeg, folder: folder) { f, t in progress(0.92 + 0.07 * f, "Companion audio: self-check, " + t) }
        } catch where !(error is CancellationError) && !Task.isCancelled {
            throw ServiceError.check(Message("companion_audio_check", ["reason": .text("Self-check did not complete: \(error)"),
                                                                        "count": .whole(0)]))
        }
        return Outcome(check: report, duration: Double(plan.frameNumber * frame) / Double(sampleRate))
    }

    /// `<audio file>.plan.json`: how `existingAudioFile` recognizes that an audio file belongs to a plan (fields as in the
    /// check report).
    static func planRemark(_ plan: Plan, gains: [Double]) -> Data {
        let o: [String: Any] = ["frame": plan.frameNumber, "parts": plan.parts?.count ?? 1, "duration_expected": plan.duration,
                                "tracks": zip(plan.tracks, gains).map { ["track": $0.track, "gain": $1] as [String: Any] }]
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
    }

    /// Volume per track (dB) of a leftover audio file, from its plan remark or check report; without one unchanged.
    static func gains(of path: String, _ plan: Plan) -> [Double] {
        let fm = FileManager.default
        guard let d = fm.contents(atPath: path + ".plan.json") ?? fm.contents(atPath: path + ".check.json"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let t = j["tracks"] as? [[String: Any]]
        else { return plan.tracks.map { _ in 0 } }
        return plan.tracks.map { s in t.first { $0["track"] as? Int == s.track }?["gain"] as? Double ?? 0 }
    }

    static func folderFrom(_ path: String) -> String {
        guard let i = path.lastIndex(of: "/") else { return "." }
        return String(path[..<i])
    }

    /// A leftover audio file (`*.mka.part` with `.check.json`) in `places` that matches `plan`: in the report
    /// the same frame count, the same parts and tracks, and in the file exactly `plan.frameNumber` frames per track.
    /// Whether the content is right is decided afterwards by the self-check against the source (offset, error distance, level).
    ///
    /// `files` (named explicitly, `serve --audio-file`): no check report, the tracks and frames in the file count.
    static func existingAudioFile(plan: Plan, files: [String] = [], places: [String], except: String, ffmpeg: String) throws -> String? {
        let fm = FileManager.default
        func matches(_ p: String) -> Bool {
            guard let frame = try? CompanionAudio.frameReadMatroska(p, ffmpeg: ffmpeg) else { return false }
            return frame.count == plan.tracks.count && frame.allSatisfy { $0 == plan.frameNumber }
        }
        for p in files where p != except && fm.isReadableFile(atPath: p) && matches(p) { return p }
        var watched = Set<String>()
        for place in places where watched.insert(place).inserted {
            guard let names = try? fm.contentsOfDirectory(atPath: place) else { continue }
            for n in names.sorted() where n.hasSuffix(".mka.part") {
                let p = place + "/" + n
                guard p != except, let d = fm.contents(atPath: p + ".plan.json") ?? fm.contents(atPath: p + ".check.json"),
                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      j["frame"] as? Int == plan.frameNumber, j["parts"] as? Int == (plan.parts?.count ?? 1),
                      let sp = j["tracks"] as? [[String: Any]], sp.compactMap({ $0["track"] as? Int }) == plan.tracks.map(\.track)
                else { continue }
                if matches(p) { return p }
            }
        }
        return nil
    }

    static func channelsFrom(_ allocation: String) -> Int? {
        if let n = unchanged[allocation] { return n }
        return ["7.1": 8, "7.1(wide)": 8, "7.1(wide-side)": 8, "6.1": 7, "6.1(back)": 7, "6.1(front)": 7][allocation]
    }

    /// Title of the track in the audio file: the source's (container), otherwise codec and layout, always with "Companion audio".
    static func title(_ s: MediaTrack, _ b: Allocation) -> String {
        let names = ["dts": "DTS", "dtshd": "DTS-HD", "truehd": "TrueHD", "flac": "FLAC", "pcm": "PCM"]
        let source = s.label.flatMap { $0.isEmpty ? nil : $0 } ?? "\(names[s.codec] ?? s.codec.uppercased()) \(b.source)"
        return "\(source) (Companion audio E-AC-3 \(b.target == "5.1(side)" ? "5.1" : b.target))"
    }

    /// `nice -n 10` (and `ionice -c 3` on Linux), if available: companion audio runs in the background.
    static let nicePreamble: [String] = {
        var r: [String] = []
        #if os(Linux)
        if let io = Subprocess.search("ionice") { r += [io, "-c", "3"] }
        #endif
        if let n = Subprocess.search("nice") { r += [n, "-n", "10"] }
        return r
    }()

    /// E-AC-3 frames of a raw file: count and size of the first one (sync word 0x0B77, `frmsiz` in 16-bit words).
    static func frameRead(_ path: String) throws -> (count: Int, earliest: Int) {
        guard let h = FileHandle(forReadingAtPath: path) else { throw ServiceError.program("\(path) missing") }
        defer { try? h.close() }
        var count = 0, earliest = 0, pos: UInt64 = 0
        while true {
            try h.seek(toOffset: pos)
            guard let k = try h.read(upToCount: 4), k.count == 4 else { break }
            let b = [UInt8](k)
            guard b[0] == 0x0B, b[1] == 0x77 else { throw ServiceError.program("\(path): no E-AC-3 frame at byte \(pos)") }
            let size = ((Int(b[2]) & 7) << 8 | Int(b[3])) + 1
            if count == 0 { earliest = size * 2 }
            count += 1
            pos += UInt64(size * 2)
        }
        return (count, earliest)
    }
}

// MARK: Source

extension CompanionAudio {
    /// Where the bytes come from: title stream from the server (disc image, one range per part) or a local file.
    struct Source: Sendable {
        enum Kind: Sendable { case titleStream(ServerConnection, path: String), file(String) }
        var kind: Kind

        init(kind: Kind) { self.kind = kind }

        init(a: Work, plan: Plan) throws {
            if plan.discImage {
                guard let s = a.server, let d = a.job.fileId else { throw ServiceError.job("Companion audio from a disc image needs the server") }
                kind = .titleStream(s, path: "/files/\(d)/title-stream")
            } else {
                guard case let .file(p) = a.input else { throw ServiceError.job("Companion audio from a file needs the file (mount or downloaded)") }
                kind = .file(p)
            }
        }

        var inputArguments: [String] {
            switch kind {
            case .titleStream: ["-f", "mpegts", "-probesize", "50000000", "-analyzeduration", "20000000", "-i", "pipe:0"]
            case let .file(p): ["-i", p]
            }
        }

        /// Header lines from ffmpeg (tracks with layout): first 48 MiB of the first part, or the file.
        func header(ffmpeg: String) async throws -> String {
            let args = ["-nostdin", "-hide_banner"] + inputArguments
            switch kind {
            case let .titleStream(s, path):
                let pipeEnd = try Subprocess.PipePair()
                let curl = s.range(path, from: 0, to: 48 << 20)
                let ff = Subprocess(ffmpeg, args)
                async let load = curl.run(input: .data(s.config), output: .pipeEnd(pipeEnd))
                async let readFile = ff.run(input: .pipeEnd(pipeEnd))
                let (_, e) = try await (load, readFile)
                return e.errorText
            case .file:
                return try await Subprocess(ffmpeg, args).run().errorText
            }
        }

        /// Parts below this duration (seconds) may lack tracks; in longer ones a missing track is an error.
        static let shortPart = 3.0

        /// Positions in `plan.tracks` that a very short part of a disc image does not contain.
        func missing(_ plan: Plan, part i: Int, ffmpeg: String) async throws -> Set<Int> {
            guard case let .titleStream(s, path) = kind, let t = plan.parts?[i], Double(t.off - t.one) / 90_000 < Self.shortPart else { return [] }
            let pipeEnd = try Subprocess.PipePair()
            let curl = s.range(path, from: t.from, to: t.to)
            let ff = Subprocess(ffmpeg, ["-nostdin", "-hide_banner"] + inputArguments)
            async let load = curl.run(input: .data(s.config), output: .pipeEnd(pipeEnd))
            async let readFile = ff.run(input: .pipeEnd(pipeEnd))
            let (l, e) = try await (load, readFile)
            if l.status != 0, !l.readerDone { throw ServiceError.onLoad("Title stream \(t.from)-\(t.to - 1)", file: ServerConnection.fileFrom(path), l) }
            let present = CompanionAudio.allocations(header: e.errorText).pid
            return Set(plan.tracks.indices.filter { k in plan.tracks[k].pid.map { present[$0] == nil } ?? false })
        }

        /// Decodes `tracks` of the part or file and hands them to a second ffmpeg with `arguments` as its audio tracks
        /// `[0:a:0]`, `[0:a:1]` ... in the fixed format of `uniform`, with the timestamps of the source.
        /// `seek`: input options before the file (`-ss`), `global`: options of the second process.
        func decode(ffmpeg: String, part: Part?, seek: [String] = [], tracks: [(MediaTrack, Allocation)], global: [String] = [], arguments: [String],
                    preamble: [String] = [], line: (@Sendable (Int, String) -> Void)? = nil) async throws -> Subprocess.Outcome {
            func process(_ args: [String]) -> Subprocess {
                Subprocess(preamble.first ?? ffmpeg, preamble.isEmpty ? args : Array(preamble.dropFirst()) + [ffmpeg] + args)
            }
            var first = ["-nostdin", "-hide_banner", "-v", "error", "-copyts"] + seek + inputArguments
            for (k, (t, b)) in tracks.enumerated() { first += ["-map", CompanionAudio.intake(t), "-filter:a:\(k)", CompanionAudio.uniform(b)] }
            first += ["-c:a", "pcm_f32le", "-max_muxing_queue_size", "20000", "-avoid_negative_ts", "disabled", "-f", "nut", "pipe:1"]
            let decoder = process(first)
            let timing = process(["-nostdin", "-hide_banner", "-v", "error", "-y"] + global + ["-copyts", "-f", "nut", "-i", "pipe:0"] + arguments)
            let between = try Subprocess.PipePair()
            let d: Subprocess.Outcome, w: Subprocess.Outcome
            switch kind {
            case let .titleStream(s, path):
                guard let part else { throw ServiceError.job("Title stream without part") }
                let pipeEnd = try Subprocess.PipePair()
                let curl = s.range(path, from: part.from, to: part.to)
                async let load = curl.run(input: .data(s.config), output: .pipeEnd(pipeEnd))
                async let decoded = decoder.run(input: .pipeEnd(pipeEnd), output: .pipeEnd(between))
                async let written = timing.run(input: .pipeEnd(between), line: line)
                let l: Subprocess.Outcome
                (l, d, w) = try await (load, decoded, written)
                if l.status != 0, w.status == 0, !l.readerDone {
                    throw ServiceError.onLoad("Title stream \(part.from)-\(part.to - 1)", file: ServerConnection.fileFrom(path), l)
                }
            case .file:
                async let decoded = decoder.run(output: .pipeEnd(between))
                async let written = timing.run(input: .pipeEnd(between), line: line)
                (d, w) = try await (decoded, written)
            }
            // The second process stops reading once all outputs are complete (`atrim`): not an error of the first. Any other
            // failure of the first is one, even if the second padded the rest with silence.
            if d.status != 0, w.status != 0 || !(d.status == SIGPIPE || d.errorText.contains("Broken pipe")) {
                var e = d
                if w.status != 0 { e.stderr += Data("\n".utf8) + w.stderr }
                return e
            }
            return w
        }
    }

    /// Named pipe; the converter keeps a write end open so that the encoder sees EOF only at the end, and
    /// writes lead-in and padding itself.
    ///
    /// Because the converter holds the pipe open with O_RDWR, it is also a reader itself: if the encoder ends early,
    /// no writer would ever get EPIPE. Hence `silence` writes non-blocking (checking every 200 ms whether
    /// it was given up), and `giveUp` closes its own end so that the decoder (ffmpeg writes into it) also
    /// ends with EPIPE instead of waiting forever (Linux finding, server session 78).
    final class Conduit: @unchecked Sendable {
        let path: String
        private var fd: Int32 = -1
        private var writing = 0
        private var givenUp = false
        private var too = false
        private let lock = NSLock()

        init(_ path: String) throws {
            self.path = path
            unlink(path)
            guard mkfifo(path, 0o600) == 0 else { throw ServiceError.program("mkfifo \(path): \(String(cString: strerror(errno)))") }
            // O_RDWR does not block, even before the encoder reads; O_CLOEXEC: no child (another encoder, decoder,
            // curl) may inherit this write end, otherwise the encoder would never see EOF (Linux finding, server session 80)
            fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw ServiceError.program("open \(path): \(String(cString: strerror(errno)))") }
        }

        /// Closed by us (the encoder has received its EOF); an encoder that ends before that has given up.
        var closed: Bool { lock.withLock { too } }

        /// Writes `count` silent samples with `channels` channels (f32le); waits until the encoder reads.
        func silence(_ count: Int, channels: Int) async throws {
            guard count > 0 else { return }
            let data = [UInt8](repeating: 0, count: count * channels * 4)
            let f: Int32 = try lock.withLock {
                guard fd >= 0, !givenUp else { throw ServiceError.program("\(path) already closed") }
                writing += 1
                return fd
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                    Threads.start("pipe") {
                        let e = self.writeAll(data, f)
                        self.lock.withLock {
                            self.writing -= 1
                            if self.givenUp || self.too { self.closeFd() }
                        }
                        k.resume(with: e)
                    }
                }
            } onCancel: {
                self.giveUp()
            }
        }

        private func writeAll(_ data: [UInt8], _ f: Int32) -> Result<Void, Error> {
            var pos = 0
            while pos < data.count {
                if lock.withLock({ givenUp }) { return .failure(ServiceError.program("\(path): the encoder no longer reads")) }
                let n = data.withUnsafeBytes { write(f, $0.baseAddress! + pos, data.count - pos) }
                if n > 0 { pos += n; continue }
                if n < 0, errno == EINTR { continue }
                if n < 0, errno == EAGAIN {
                    var p = pollfd(fd: f, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&p, 1, 200)
                    continue
                }
                return .failure(ServiceError.program("Writing to \(path): \(String(cString: strerror(errno)))"))
            }
            return .success(())
        }

        /// End for the encoder: close our own end (as soon as no `silence` is writing anymore).
        func closeNow() {
            lock.withLock {
                too = true
                if writing == 0 { closeFd() }
            }
        }

        /// Cancel: running `silence` calls end with an error, our own end is closed (the decoder gets EPIPE).
        func giveUp() {
            lock.withLock {
                givenUp = true
                if writing == 0 { closeFd() }
            }
        }

        /// Only while holding `lock`.
        private func closeFd() {
            if fd >= 0 { close(fd); fd = -1 }
        }

        deinit {
            if fd >= 0 { close(fd) }
            unlink(path)
        }
    }
}

/// Reason for which the watchdog in `CompanionAudio.run` aborted.
private final class Early: @unchecked Sendable {
    private let lock = NSLock()
    private var text: String?
    func set(_ t: String) { lock.withLock { if text == nil { text = t } } }
    var reason: String? { lock.withLock { text } }
}

extension ServerConnection {
    /// curl that writes bytes `from..<to` of `path` to stdout; the caller starts it.
    func range(_ path: String, from: Int, to: Int) -> Subprocess {
        Subprocess(curl, baseArguments + ["-f", "-r", "\(from)-\(to - 1)", url(path)])
    }
}
