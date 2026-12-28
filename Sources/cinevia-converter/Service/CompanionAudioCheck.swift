import CineviaProtocol
import Foundation

/// Self-check of the companion audio (server job 70, requirement 4) before the audio file counts: audio file and source are
/// decoded independently of each other with ffmpeg, at at least 5 positions (start, 25/50/75 %, end; 20 s each) and at
/// every clip change (10 s before and after each). For this the source reads just the range around the position (disc image:
/// via the clip's entry point map; file: `-ss`), the audio file from shortly before the position; both trim to exactly
/// the same samples of the timeline. Per track:
///
/// - offset via cross-correlation (below 2 kHz, sum of the channels; coarse at 4.8 kHz, then fine): at most 48
///   samples (1 ms);
/// - error distance below 2 kHz per channel after alignment (LFE below 120 Hz; channels below -60 dBFS do not count):
///   at least 25 dB;
/// - level (energy of all channels, full band): at most 0.5 dB deviation;
/// - no clipping, measured against the source: peak at most 0.5 dB above the source's (from 0 dBFS); if the
///   source does not go above 0 dBFS, at most 48 values above it (`clipping`);
/// - duration: the audio file has exactly as many frames as the duration needs, rounded up (± 1 frame relative to the playlist).
///
/// Silent positions (source below -55 dBFS) measure no offset; there the audio file must be silent too (below -45
/// dBFS). A main position silent in all tracks is moved by 30 s up to six times. At least 5 positions with signal are
/// required per track; if one track falls short (a language without dialog right there), further positions follow.
enum CompanionAudioCheck {
    static let offsetLimit = 48
    static let errorDistanceAtLeast = 25.0
    static let levelLimit = 0.5
    static let silenceSource = -55.0
    static let silenceResult = -45.0
    static let atLeastDigits = 5
    /// How far the audio file's peak may lie above the source's (dB), see `clipping`.
    static let peakMargin = 0.5
    /// Offset search: ± 0.25 s.
    static let searchRange = 12_000

    struct Spot: Sendable, Equatable {
        /// Samples in the audio file.
        var beginning: Int
        var length: Int
        /// `start`, `distributed`, `end`, `clip_before`, `clip_after`, `extra`.
        var kind: String
        var part: Int
    }

    struct MeasurementRun: Sendable, Equatable, Codable {
        var offset: Int?
        /// Smallest error distance across the channels with signal (dB), per channel alongside.
        var errorDistance: Double?
        var errorDistanceChannels: [Double?]
        /// Result relative to source (dB).
        var level: Double?
        /// Peak of the audio file and of the source (dBFS).
        var peak: Double
        var peakSource: Double
        var over: Int
        /// Values of the source above 0 dBFS (nil in reports from before server session 84).
        var overSource: Int? = nil
        var still: Bool
        var levelSource: Double
        var levelResult: Double

        enum CodingKeys: String, CodingKey {
            case offset, errorDistance = "error_distance", errorDistanceChannels = "error_distance_channels", level, peak, peakSource = "peak_source"
            case over, overSource = "over_source", still, levelSource = "level_source", levelResult = "level_result"
        }
    }

    struct TrackSpot: Sendable, Codable {
        var track: Int
        var measurement: MeasurementRun
        var finding: String?
    }

    struct SpotReport: Sendable, Codable {
        var beginning: Double
        var length: Double
        var kind: String
        var part: Int
        var tracks: [TrackSpot]
    }

    struct TrackReport: Sendable, Codable {
        var track: Int
        var language: String?
        var allocationSource: String
        var allocationTarget: String
        var offsetMax: Int?
        var errorDistanceMin: Double?
        var levelMax: Double?
        var peak: Double?
        var positions: Int
        var measured: Int
        /// Volume of the audio file against the source (dB), nil = unchanged.
        var gain: Double? = nil

        enum CodingKeys: String, CodingKey {
            case track, language, allocationSource = "allocation_source", allocationTarget = "allocation_target", offsetMax = "offset_max"
            case errorDistanceMin = "error_distance_min", levelMax = "level_max", peak, positions, measured, gain
        }
    }

    struct Report: Sendable, Codable {
        var passed: Bool
        var durationExpected: Double
        var durationIs: Double
        var frame: Int
        var parts: Int
        var tracks: [TrackReport]
        var positions: [SpotReport]
        var findings: [String]
        var limits: [String: Double]

        enum CodingKeys: String, CodingKey {
            case passed, durationExpected = "duration_expected", durationIs = "duration_is", frame, parts, tracks, positions, findings, limits
        }

        /// Summary for `message_values` and `Job.result.check` (under 16 KiB).
        var summary: [String: JSONValue] {
            var r: [String: JSONValue] = [
                "passed": .bool(passed), "duration_expected": .number(r3(durationExpected)), "duration_is": .number(r3(durationIs)),
                "positions": .whole(positions.count), "parts": .whole(parts),
                "findings": .list(findings.prefix(10).map { .text(String($0.prefix(300))) }),
            ]
            r["tracks"] = .list(tracks.map { s in
                var o: [String: JSONValue] = ["track": .whole(s.track), "allocation": .text(s.allocationSource + " -> " + s.allocationTarget),
                                             "measured": .whole(s.measured), "positions": .whole(s.positions)]
                if let v = s.offsetMax { o["offset_max"] = .whole(v) }
                if let f = s.errorDistanceMin { o["error_distance_min"] = .number(r1(f)) }
                if let p = s.levelMax { o["level_max"] = .number(r3(p)) }
                if let x = s.peak { o["peak"] = .number(r1(x)) }
                if let l = s.language { o["language"] = .text(l) }
                if let g = s.gain { o["gain"] = .number(r1(g)) }
                return .object(o)
            })
            return r
        }
    }

    static func r1(_ d: Double) -> Double { (d * 10).rounded() / 10 }
    static func r3(_ d: Double) -> Double { (d * 1000).rounded() / 1000 }

    // MARK: Positions

    /// Main positions (start, 25/50/75 %, end) and per clip change one position before and one after, each within a
    /// part.
    static func positions(_ limits: [Int], length: Int = 20 * CompanionAudio.sampleRate, clip: Int = 10 * CompanionAudio.sampleRate) -> [Spot] {
        let total = limits.last ?? 0
        guard total > 0 else { return [] }
        var r: [Spot] = []
        let l = min(length, total)
        for (kind, middle) in [("start", -1.0), ("distributed", 0.25), ("distributed", 0.5), ("distributed", 0.75), ("end", 2.0)] {
            let beginning = middle < 0 ? 0 : middle > 1 ? total - l : Int(Double(total) * middle) - l / 2
            r.append(inPart(beginning, l, kind, limits))
        }
        for k in 1..<max(1, limits.count - 1) {
            let b = limits[k]
            let before = min(clip, b - limits[k - 1]), after = min(clip, limits[k + 1] - b)
            if before > 0 { r.append(Spot(beginning: b - before, length: before, kind: "clip_before", part: k - 1)) }
            if after > 0 { r.append(Spot(beginning: b, length: after, kind: "clip_after", part: k)) }
        }
        return r
    }

    /// Moves position `beginning..<beginning+length` into a part (and shortens it to at most that part's length).
    static func inPart(_ beginning: Int, _ length: Int, _ kind: String, _ g: [Int]) -> Spot {
        let total = g.last ?? 0
        let b0 = max(0, min(beginning, total - length))
        let k = max(0, (g.lastIndex { $0 <= b0 } ?? 0).clampedPart(g.count))
        let from = g[k], to = g[k + 1]
        let l = min(length, to - from)
        let b = min(max(b0, from), to - l)
        return Spot(beginning: b, length: l, kind: kind, part: k)
    }

    // MARK: Check

    /// Further positions (fractions of the duration) for tracks with too few positions with signal.
    static let extraPositions = [0.125, 0.375, 0.625, 0.875, 0.0625, 0.1875, 0.3125, 0.4375, 0.5625, 0.6875, 0.8125, 0.9375]

    static func check(plan: CompanionAudio.Plan, allocations: [CompanionAudio.Allocation], gains: [Double]? = nil, audioFile: String, source: CompanionAudio.Source,
                        ffmpeg: String, folder: String, progress: @escaping @Sendable (Double, String) -> Void) async throws -> Report {
        var findings: [String] = []
        let frame = try CompanionAudio.frameReadMatroska(audioFile, ffmpeg: ffmpeg)
        let durationIs = Double(plan.frameNumber * CompanionAudio.frame) / Double(CompanionAudio.sampleRate)
        let durationExpected = Double(plan.total) / Double(CompanionAudio.sampleRate)
        for (k, n) in frame.enumerated() where n != plan.frameNumber {
            findings.append("Track \(plan.tracks[k].track): \(n) frames in the audio file, expected \(plan.frameNumber) (duration \(Tools.time(durationExpected)))")
        }
        if abs(durationIs - durationExpected) * Double(CompanionAudio.sampleRate) >= Double(CompanionAudio.frame) {
            findings.append(String(format: "Duration %.3f s instead of %.3f s", durationIs, durationExpected))
        }

        var open = positions(plan.limits)
        var reports: [SpotReport] = []
        var moved: [Int: Int] = [:]
        var i = 0
        var extra = extraPositions[...]
        let gains = gains ?? plan.tracks.map { _ in 0 }
        while true {
            if i == open.count {
                // One track silent where others are not: look further, until every track has enough positions with signal
                let short = plan.tracks.indices.contains { k in reports.count { !$0.tracks[k].measurement.still } < atLeastDigits }
                guard short, plan.total > 0, let f = extra.popFirst() else { break }
                let length = min(20 * CompanionAudio.sampleRate, plan.total)
                open.append(inPart(Int(Double(plan.total) * f) - length / 2, length, "extra", plan.limits))
            }
            try Task.checkCancellation()
            let s = open[i]
            progress(Double(i) / Double(max(1, open.count)), "Position \(i + 1) of \(open.count) (\(Tools.time(Double(s.beginning) / 48_000)))")
            // Technical error at a position (download, ffmpeg): retry once before the check gives up
            let measurements: [MeasurementRun]
            do {
                measurements = try await measureSpot(s, plan: plan, allocations: allocations, gains: gains, audioFile: audioFile, source: source,
                                                  ffmpeg: ffmpeg, folder: folder)
            } catch where !(error is CancellationError) && !Task.isCancelled {
                progress(Double(i) / Double(max(1, open.count)), "Position \(i + 1) once more (\(error))")
                measurements = try await measureSpot(s, plan: plan, allocations: allocations, gains: gains, audioFile: audioFile, source: source,
                                                  ffmpeg: ffmpeg, folder: folder)
            }
            let everythingStill = measurements.allSatisfy(\.still)
            // silent main position: up to six times 30 s further (clip changes often lie in silence, those stay)
            if everythingStill, ["start", "distributed", "end"].contains(s.kind), moved[i, default: 0] < 6 {
                let step = 30 * CompanionAudio.sampleRate * (s.kind == "end" ? -1 : 1)
                let new = inPart(s.beginning + step, s.length, s.kind, plan.limits)
                if new.beginning != s.beginning {
                    moved[i, default: 0] += 1
                    open[i] = new
                    continue
                }
            }
            var tracks: [TrackSpot] = []
            for (k, m) in measurements.enumerated() {
                let b = assess(m)
                if let b { findings.append("Track \(plan.tracks[k].track) at \(Tools.time(Double(s.beginning) / 48_000)) (\(s.kind)): \(b)") }
                tracks.append(TrackSpot(track: plan.tracks[k].track, measurement: m, finding: b))
            }
            reports.append(SpotReport(beginning: r3(Double(s.beginning) / 48_000), length: r3(Double(s.length) / 48_000), kind: s.kind,
                                          part: s.part + 1, tracks: tracks))
            i += 1
        }
        var trackReports: [TrackReport] = []
        for (k, sp) in plan.tracks.enumerated() {
            let ms = reports.map { $0.tracks[k].measurement }
            let measured = ms.filter { !$0.still }
            trackReports.append(TrackReport(track: sp.track, language: sp.language, allocationSource: allocations[k].source,
                                            allocationTarget: allocations[k].target,
                                            offsetMax: measured.compactMap(\.offset).map(abs).max(),
                                            errorDistanceMin: measured.compactMap(\.errorDistance).min(),
                                            levelMax: measured.compactMap(\.level).max { abs($0) < abs($1) },
                                            peak: ms.map(\.peak).max(), positions: ms.count, measured: measured.count,
                                            gain: gains[k] == 0 ? nil : gains[k]))
            if measured.count < atLeastDigits {
                findings.append("Track \(sp.track): only \(measured.count) positions with signal, at least \(atLeastDigits)")
            }
        }
        return Report(passed: findings.isEmpty, durationExpected: r3(durationExpected), durationIs: r3(durationIs), frame: plan.frameNumber,
                       parts: plan.parts?.count ?? 1, tracks: trackReports, positions: reports, findings: findings,
                       limits: ["offset": Double(offsetLimit), "error_distance": errorDistanceAtLeast, "level": levelLimit,
                                 "peak_over_source_db": peakMargin, "silence_source_db": silenceSource])
    }

    /// Clipping measured against the source (server session 84; before that a flat limit of +0.5 dBFS or more than 48 values
    /// above 0 dBFS). On the Pi the source (DTS, decoded as floating point) was at +0.11 dBFS, the audio file at +0.27 dBFS:
    /// the coding error at a peak raises it slightly (overshoot). With an error distance of at least 25 dB the
    /// error is at most about 5.6 % of the signal, so at a peak at most 20·log10(1.056) ≈ 0.47 dB. Hence:
    /// - finding if the audio file's peak lies more than `peakMargin` (0.5 dB) above the source's peak, counted
    ///   from at least 0 dBFS (below 0 dBFS nothing clips);
    /// - finding if the source does not go above 0 dBFS but the audio file has more than 48 values above it (there
    ///   integer playback would clip, the source would not).
    static func clipping(_ m: MeasurementRun) -> String? {
        let reference = max(m.peakSource, 0)
        if m.peak > reference + peakMargin {
            return String(format: "Clipping (peak %+.1f dBFS, source %+.1f dBFS, %d values above 0 dBFS)", m.peak, m.peakSource, m.over)
        }
        if m.peakSource <= 0, m.over > offsetLimit {
            return String(format: "Clipping (%d values above 0 dBFS, source not above 0 dBFS; peak %+.1f dBFS)", m.over, m.peak)
        }
        return nil
    }

    /// Largest reduction for a clipping track (dB); beyond that something else is wrong.
    static let gainAtMost = 6.0

    /// The volumes (dB) for encoding once more: if the report has no other findings than clipping, each clipping track is
    /// lowered by its peak above 0 dBFS plus 0.5 dB, at least 1 dB. nil: nothing to gain that way.
    static func quieter(_ r: Report, _ gains: [Double]) -> [Double]? {
        var new = gains, clippingFindings = 0
        for (k, g) in gains.enumerated() {
            let ms = r.positions.map { $0.tracks[k].measurement }
            let hits = ms.filter { clipping($0) != nil }
            guard !hits.isEmpty else { continue }
            guard hits.allSatisfy({ assess($0) == clipping($0) }) else { return nil }
            clippingFindings += hits.count
            let peak = ms.map(\.peak).max() ?? 0
            new[k] = g - max(1, ((peak + 0.5) * 10).rounded(.up) / 10)
            if new[k] < -gainAtMost { return nil }
        }
        return clippingFindings > 0 && clippingFindings == r.findings.count ? new : nil
    }

    /// nil = passed, otherwise the reason.
    static func assess(_ m: MeasurementRun) -> String? {
        var r: [String] = []
        if m.still {
            if m.levelResult > silenceResult { r.append(String(format: "Source silent, audio file %.1f dBFS", m.levelResult)) }
        } else {
            if let v = m.offset, abs(v) > offsetLimit { r.append("Offset \(v) samples (\(String(format: "%.2f", Double(v) / 48)) ms)") }
            if m.offset == nil { r.append("Offset not measurable") }
            if let f = m.errorDistance, f < errorDistanceAtLeast { r.append(String(format: "Error distance %.1f dB", f)) }
            if let p = m.level, abs(p) > levelLimit { r.append(String(format: "Level %+.2f dB", p)) }
        }
        if let u = clipping(m) { r.append(u) }
        return r.isEmpty ? nil : r.joined(separator: ", ")
    }

    /// Decodes source and audio file at a position and measures per track.
    static func measureSpot(_ s: Spot, plan: CompanionAudio.Plan, allocations: [CompanionAudio.Allocation], gains: [Double], audioFile: String,
                            source: CompanionAudio.Source, ffmpeg: String, folder: String) async throws -> [MeasurementRun] {
        let fm = FileManager.default
        let startS = Double(s.beginning) / Double(CompanionAudio.sampleRate)
        let lengthS = Double(s.length) / Double(CompanionAudio.sampleRate)
        // E-AC-3 carries only up to 120 Hz in the LFE (DTS likewise, but a lossless source carries more): there the
        // error distance compares only what lies below 120 Hz
        // `tracks`: which tracks the input contains, as `[0:a:0]`, `[0:a:1]` ...
        func graph(_ tracks: [Int], _ chains: [String], _ prefix: String) -> (String, [String]) {
            var g: [String] = [], off: [String] = []
            for (n, k) in tracks.enumerated() {
                let lfe = allocations[k].target.contains(".1") ? ",lowpass=f=120:p=2:c=LFE,lowpass=f=120:p=2:c=LFE" : ""
                g.append("[0:a:\(n)]\(chains[k]),asplit=2[v\(k)][t\(k)];[t\(k)]lowpass=f=2000:p=2,lowpass=f=2000:p=2\(lfe)[l\(k)]")
                off += ["-map", "[v\(k)]", "-f", "f32le", "\(folder)/\(prefix)-full-\(k).f32", "-map", "[l\(k)]", "-f", "f32le", "\(folder)/\(prefix)-low-\(k).f32"]
            }
            return (g.joined(separator: ";"), off)
        }
        // Source
        var part: CompanionAudio.Part?
        var qStart = startS, qPreamble: [String] = []
        if let parts = plan.parts {
            let t = parts[s.part]
            qStart = Double(t.one) / 90_000 + Double(s.beginning - plan.limits[s.part]) / Double(CompanionAudio.sampleRate)
            let fromPts = Int64((qStart - 2) * 90_000), toPts = Int64((qStart + lengthS + 2) * 90_000)
            let from = t.markers.last { $0.pts <= fromPts }?.byte ?? t.from
            let to = t.markers.first { $0.pts >= toPts }?.byte ?? t.to
            part = CompanionAudio.Part(from: max(t.from, min(from, t.to - 1)), to: min(t.to, max(to, from + 1)), one: t.one, off: t.off, start: t.start)
        } else {
            qPreamble = ["-ss", CompanionAudio.number(max(0, qStart - 3))]
        }
        // The source with the volume of the audio file: level, error distance and peak compare like with like
        let chains = zip(allocations, gains).map { CompanionAudio.chain(start: qStart, end: qStart + lengthS, count: s.length, allocation: $0, gain: $1) }
        let missing = try await source.missing(plan, part: s.part, ffmpeg: ffmpeg)
        let present = plan.tracks.indices.filter { !missing.contains($0) }
        if !present.isEmpty {
            let (qg, qa) = graph(present, chains, "q")
            let q = try await source.decode(ffmpeg: ffmpeg, part: part, seek: qPreamble, tracks: present.map { (plan.tracks[$0], allocations[$0]) },
                                            arguments: ["-filter_complex", qg] + qa)
            guard q.status == 0 else { throw ServiceError.program("ffmpeg (check, source at \(Tools.time(startS))) \(q.status): \(q.errorText.suffix(300))") }
        }
        // Audio file
        let zChains = allocations.map { b in
            CompanionAudio.chain(start: startS, end: startS + lengthS, count: s.length,
                             allocation: CompanionAudio.Allocation(source: b.target, target: b.target, channels: b.channels, mix: nil))
        }
        let (zg, za) = graph(Array(plan.tracks.indices), zChains, "z")
        let zArgs = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-copyts", "-ss", CompanionAudio.number(max(0, startS - 1)), "-i", audioFile,
                     "-filter_complex", zg] + za
        let z = try await Subprocess(ffmpeg, zArgs).run()
        guard z.status == 0 else { throw ServiceError.program("ffmpeg (check, audio file at \(Tools.time(startS))) \(z.status): \(z.errorText.suffix(300))") }
        var r: [MeasurementRun] = []
        for k in plan.tracks.indices {
            let names = ["q-full", "z-full", "q-low", "z-low"].map { "\(folder)/\($0)-\(k).f32" }
            defer { for n in names { try? fm.removeItem(atPath: n) } }
            let silence = [Float](repeating: 0, count: s.length * allocations[k].channels)
            let d = try names.enumerated().map { n, name in n % 2 == 0 && missing.contains(k) ? silence : try readFile(name) }
            r.append(measure(source: d[0], result: d[1], sourceDeep: d[2], resultDeep: d[3], channels: allocations[k].channels))
        }
        return r
    }

    static func readFile(_ path: String) throws -> [Float] {
        let d = try Data(contentsOf: URL(fileURLWithPath: path))
        return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    // MARK: Measure

    static func db(_ x: Double) -> Double { x > 0 ? 10 * log10(x) : -200 }

    /// Offset, error distance, level and peak of a track at a position; values interleaved (f32le, `channels` per
    /// sample). Positive offset: the audio file is later than the source.
    static func measure(source q: [Float], result e: [Float], sourceDeep qt: [Float], resultDeep et: [Float], channels c: Int,
                       searchRange: Int = searchRange) -> MeasurementRun {
        // Via buffer pointers: the same computation without a bounds check per access (otherwise minutes per check in the
        // tests' debug build, over 300 s for one test on Linux; server session 79)
        q.withUnsafeBufferPointer { q in
            e.withUnsafeBufferPointer { e in
                qt.withUnsafeBufferPointer { qt in
                    et.withUnsafeBufferPointer { et in
                        measure(q, e, qt, et, channels: c, searchRange: searchRange)
                    }
                }
            }
        }
    }

    private static func measure(_ q: UnsafeBufferPointer<Float>, _ e: UnsafeBufferPointer<Float>, _ qt: UnsafeBufferPointer<Float>,
                               _ et: UnsafeBufferPointer<Float>, channels c: Int, searchRange: Int) -> MeasurementRun {
        let n = min(q.count, e.count, qt.count, et.count) / c
        func energy(_ x: UnsafeBufferPointer<Float>, _ from: Int, _ to: Int) -> Double {
            var s = 0.0
            for i in (from * c)..<(to * c) { s += Double(x[i]) * Double(x[i]) }
            return s / Double(max(1, (to - from) * c))
        }
        var peak: Float = 0, peakQ: Float = 0, over = 0, overQ = 0
        for i in 0..<(n * c) {
            let a = abs(e[i]); if a > peak { peak = a }; if a > 1 { over += 1 }
            let b = abs(q[i]); if b > peakQ { peakQ = b }; if b > 1 { overQ += 1 }
        }
        let pq = db(energy(q, 0, n)), pe = db(energy(e, 0, n))
        let still = pq < silenceSource
        var m = MeasurementRun(offset: nil, errorDistance: nil, errorDistanceChannels: Array(repeating: nil, count: c), level: nil,
                        peak: 20 * log10(Double(max(peak, 1e-10))), peakSource: 20 * log10(Double(max(peakQ, 1e-10))),
                        over: over, overSource: overQ, still: still, levelSource: r1(pq), levelResult: r1(pe))
        guard !still, n > 2 * searchRange / 4 else { return m }
        // Sum of the channels below 2 kHz
        var mq = [Double](repeating: 0, count: n), me = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var a = 0.0, b = 0.0
            for k in 0..<c { a += Double(qt[i * c + k]); b += Double(et[i * c + k]) }
            mq[i] = a; me[i] = b
        }
        // Window: the middle, so that the search fits within the position
        let w = min(searchRange, n / 4)
        let seg0 = w, seg1 = n - w
        let best = mq.withUnsafeBufferPointer { q in
            me.withUnsafeBufferPointer { e in
                func correlation(_ lag: Int, step: Int) -> Double {
                    var s = 0.0, ee = 0.0, i = seg0
                    while i < seg1 { let j = i + lag; let x = e[j]; s += q[i] * x; ee += x * x; i += step }
                    return ee > 0 ? s / ee.squareRoot() : -.infinity
                }
                var best = 0, bestValue = -Double.infinity
                var lag = -w
                while lag <= w { let v = correlation(lag, step: 10); if v > bestValue { bestValue = v; best = lag }; lag += 10 }
                let coarse = best
                bestValue = -.infinity
                for l in max(-w, coarse - 15)...min(w, coarse + 15) { let v = correlation(l, step: 1); if v > bestValue { bestValue = v; best = l } }
                return best
            }
        }
        m.offset = best
        // Error distance per channel (aligned), level across all channels (full band)
        let from = max(0, -best), to = min(n, n - best)
        var smallest: Double?
        for k in 0..<c {
            var p = 0.0, f = 0.0
            for i in from..<to {
                let a = Double(qt[i * c + k]), b = Double(et[(i + best) * c + k])
                p += a * a; f += (a - b) * (a - b)
            }
            guard db(p / Double(max(1, to - from))) > -60 else { continue }
            let x = r1(db(p / max(f, 1e-30)))
            m.errorDistanceChannels[k] = x
            smallest = min(smallest ?? x, x)
        }
        m.errorDistance = smallest
        var pa = 0.0, pb = 0.0
        for i in from..<to { for k in 0..<c { let a = Double(q[i * c + k]), b = Double(e[(i + best) * c + k]); pa += a * a; pb += b * b } }
        m.level = r3(db(pb) - db(pa))
        return m
    }
}

private extension Int {
    /// Index of a part (boundaries have one entry more than parts).
    func clampedPart(_ limits: Int) -> Int { Swift.min(self, limits - 2) }
}

extension CompanionAudio {
    /// Frames per track of the finished audio file (packets, `ffmpeg -c copy -f framecrc`).
    static func frameReadMatroska(_ path: String, ffmpeg: String) throws -> [Int] {
        // Count line by line, not the whole output: `Subprocess` keeps at most 1 MiB, that is about 18,000
        // lines; on the Pi the check thus counted 6025 instead of 323615 frames per track (job 542, server session 84)
        let counter = Store<[Int: Int]>()
        let e = try Subprocess(ffmpeg, ["-nostdin", "-hide_banner", "-v", "error", "-i", path, "-map", "0:a", "-c", "copy", "-f", "framecrc", "-"])
            .waitFor { identifier, z in
                guard identifier == 1, !z.hasPrefix("#"), let k = Int(z.prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)) else { return }
                counter.change { var d = $0 ?? [:]; d[k, default: 0] += 1; $0 = d }
            }
        guard e.status == 0 else { throw ServiceError.program("ffmpeg (counting frames) \(e.status): \(e.errorText.suffix(300))") }
        let per = counter.value ?? [:]
        return per.keys.sorted().map { per[$0]! }
    }
}
