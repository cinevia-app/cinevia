import CineviaProtocol
import Foundation

/// Self-check after joining (`convert_video`, docs/converter.md 9): the converter checks
/// its result before reporting `done` (finding on the Pi with `dat-995`: 0.24 s gap and duplicate
/// audio timestamp at each seam, the app stalled at the seam).
///
/// - video duration against the source (`plan.target`, from the IFO or `only_seconds`): at most one
///   frame duration of deviation per seam, plus one for the ends;
/// - frame count against source duration divided by frame duration, with the same limit in frames;
/// - timestamps per stream (video and each audio track) like `check/tools/seams.py`: duplicate (or // language-check: german-data (real path check/tools/)
///   backward) ones everywhere, gaps and too-dense packets within 3 s of each seam. Outside the seams
///   lies whatever the source brings along (DVD cell boundaries); that only goes to the log;
/// - a decode run over 4 s around each seam (`ffmpeg -v error`), with no output.
/// ffmpeg reads the packets itself (`-c copy -f framecrc`); the converter does not need ffprobe.
enum SelfCheck {
    struct Packet: Equatable, Sendable { var pts: Double; var duration: Double }
    struct MediaStream: Equatable, Sendable { var index: Int; var video: Bool; var packets: [Packet] }

    /// A finding with details (the job's `message_values.details`).
    struct Finding: Equatable, Sendable {
        /// `duration`, `images`, `gap`, `too_dense`, `duplicate`, `decode`, `no_image`.
        var kind: String
        var text: String
        /// Seam k lies between segment k and k+1 (from 1).
        var seam: Int?
        var track: String?
        var time: Double?
        var value: Double?
        var expected: Double?

        var json: JSONValue {
            var o: [String: JSONValue] = ["kind": .text(kind), "text": .text(text)]
            if let seam { o["seam"] = .whole(seam) }
            if let track { o["track"] = .text(track) }
            if let time { o["time"] = .number(Self.ms(time)) }
            if let value { o["value"] = .number(Self.ms(value)) }
            if let expected { o["expected"] = .number(Self.ms(expected)) }
            return .object(o)
        }

        static func ms(_ s: Double) -> Double { (s * 1000).rounded() / 1000 }
    }

    struct Outcome: Equatable, Sendable {
        var findings: [Finding] = []
        /// Irregularities outside the seams (source), log only.
        var hints: [String] = []
        var images = 0
        var duration = 0.0
    }

    /// Distance around a seam within which timestamp gaps count as findings (seconds per side, like
    /// `seams.py --abschnitt`); decoding covers `decodeRange` seconds around the seam.
    static let radius = 3.0
    static let decodeRange = 4.0
    /// Tolerance of packet spacing (Matroska rounds to milliseconds), like seams.py.
    static let tolerance = 0.002
    /// One NTSC field (1001/60000 s): with hard telecine, video may deviate from the grid at a seam
    /// by this much.
    static let fieldNTSC = 1001.0 / 60000

    // MARK: Reading packets

    /// Output of `ffmpeg -c copy -f framecrc`: header `#tb n: 1/1000`, `#media_type n: video`, then per packet
    /// `stream, dts, pts, duration, size, checksum`.
    static func readFile(_ d: Data) -> [MediaStream] {
        var base: [Int: Double] = [:], video: [Int: Bool] = [:], packets: [Int: [Packet]] = [:]
        var order: [Int] = []
        for line in d.split(separator: 10, omittingEmptySubsequences: true) {
            guard let first = line.first else { continue }
            if first == UInt8(ascii: "#") {
                let t = String(decoding: line, as: UTF8.self)
                func header(_ name: String) -> (Int, String)? {
                    guard t.hasPrefix("#" + name + " "), let p = t.firstIndex(of: ":") else { return nil }
                    let n = Int(t[t.index(t.startIndex, offsetBy: name.count + 2)..<p].trimmingCharacters(in: .whitespaces))
                    return n.map { ($0, t[t.index(after: p)...].trimmingCharacters(in: .whitespaces)) }
                }
                if let (n, w) = header("tb") {
                    let parts = w.split(separator: "/").compactMap { Double($0) }
                    if parts.count == 2, parts[1] > 0 { base[n] = parts[0] / parts[1] }
                } else if let (n, w) = header("media_type") {
                    video[n] = w == "video"
                    if w == "video" || w == "audio" { order.append(n) }
                }
                continue
            }
            // stream, dts, pts, duration: integers separated by comma and space
            var fields: [Int64] = [], value: Int64 = 0, negative = false, inNumber = false
            for b in line {
                if b >= 48, b <= 57 { value = value * 10 + Int64(b - 48); inNumber = true }
                else if b == UInt8(ascii: "-") { negative = true }
                else if b == UInt8(ascii: ",") {
                    fields.append(inNumber ? (negative ? -value : value) : Int64.min)
                    value = 0; negative = false; inNumber = false
                    if fields.count == 4 { break }
                }
            }
            guard fields.count == 4, fields[2] != Int64.min, let tb = base[Int(fields[0])] else { continue }
            packets[Int(fields[0]), default: []].append(Packet(pts: Double(fields[2]) * tb, duration: Double(max(0, fields[3])) * tb))
        }
        return order.map { MediaStream(index: $0, video: video[$0] ?? false, packets: (packets[$0] ?? []).sorted { $0.pts < $1.pts }) }
    }

    // MARK: Checking

    /// Most common spacing (median of the positive spacings; without spacings, the median of the durations).
    static func step(_ p: [Packet]) -> Double {
        var a = zip(p, p.dropFirst()).map { $1.pts - $0.pts }.filter { $0 > 0.0005 }
        if a.isEmpty { a = p.map(\.duration).filter { $0 > 0 } }
        guard !a.isEmpty else { return 0 }
        a.sort()
        return a[a.count / 2]
    }

    /// Common frame durations (23.976, 24, 25, 29.97, 30, 50, 59.94, 60 fps).
    static let frameDurations: [Double] = [1001.0 / 24000, 1.0 / 24, 1.0 / 25, 1001.0 / 30000, 1.0 / 30, 1.0 / 50, 1001.0 / 60000, 1.0 / 60]

    /// Frame duration of the video stream for the duration and frame count checks. Matroska rounds timestamps to
    /// milliseconds: at 23.976 fps the median spacing is 42 instead of 41.708 ms, which would give 0.7 %
    /// too few expected frames (manual test session 19: "240 frames instead of 238"). Hence the mean
    /// of all spacings at most `tolerance` from the median (rounding cancels out, gaps and
    /// duplicates drop out), snapped to a common frame duration if one fits within 0.2 ms.
    static func frameDuration(_ p: [Packet]) -> Double {
        let median = step(p)
        let near = zip(p, p.dropFirst()).map { $1.pts - $0.pts }.filter { abs($0 - median) <= tolerance + 1e-9 }
        guard median > 0, !near.isEmpty else { return median }
        let medium = near.reduce(0, +) / Double(near.count)
        let next = frameDurations.min { abs($0 - medium) < abs($1 - medium) }!
        return abs(next - medium) < 0.0002 ? next : medium
    }

    static func seconds(_ s: Double) -> String { String(format: "%.3f s", s) }
    static func millis(_ s: Double) -> String { String(format: "%.1f ms", s * 1000) }

    /// `expected`: source duration in seconds; `seams`: position of the seams in the result (seconds from the
    /// first frame).
    /// `imageSeam`: allowed video deviation at seams (hard telecine); below it only a hint.
    static func check(_ streams: [MediaStream], expected: Double, seams: [Double], imageSeam: Double? = nil) -> Outcome {
        var r = Outcome()
        guard let image = streams.first(where: \.video), let first = image.packets.first, let last = image.packets.last else {
            r.findings.append(Finding(kind: "no_image", text: "no video in the result"))
            return r
        }
        let frameDuration = frameDuration(image.packets)
        let situation = seams.map { first.pts + $0 }
        let limit = Double(seams.count + 1)
        r.images = image.packets.count
        r.duration = last.pts + (last.duration > 0 ? last.duration : frameDuration) - first.pts
        if frameDuration > 0, abs(r.duration - expected) > limit * frameDuration + 0.001 {
            r.findings.append(Finding(kind: "duration", text: "duration \(seconds(r.duration)) instead of \(seconds(expected)) (allowed \(millis(limit * frameDuration)))",
                                    value: r.duration, expected: expected))
        }
        if frameDuration > 0 {
            let expected = (expected / frameDuration).rounded()
            if abs(Double(r.images) - expected) > limit {
                r.findings.append(Finding(kind: "images", text: "\(r.images) frames instead of \(Int(expected)) (allowed \(Int(limit)) more or fewer)",
                                        value: Double(r.images), expected: expected))
            }
        }
        var audio = 0
        for s in streams {
            let name: String
            if s.video { guard s.index == image.index else { continue }; name = "video" } else { audio += 1; name = "audio \(audio)" }
            let expected = step(s.packets)
            var source = 0
            for (a, b) in zip(s.packets, s.packets.dropFirst()) {
                let d = b.pts - a.pts
                guard abs(d - expected) > tolerance else { continue }
                let seam = situation.firstIndex { abs($0 - a.pts) <= radius || abs($0 - b.pts) <= radius }.map { $0 + 1 }
                let kind = d < 0.0005 ? "duplicate" : (d > expected ? "gap" : "too_dense")
                let word = ["duplicate": "duplicate timestamp", "gap": "gap", "too_dense": "too dense"][kind]!
                let location = seam.map { "seam \($0) at \(seconds(situation[$0 - 1] - first.pts)): " } ?? ""
                let text = "\(location)\(name) \(word) \(String(format: "%.3f", a.pts)) -> \(String(format: "%.3f", b.pts)) (\(millis(d)) instead of \(millis(expected)))"
                if let allowed = imageSeam, s.video, seam != nil, kind != "duplicate", abs(d - expected) <= allowed + tolerance {
                    r.hints.append("Telecine: \(text), up to one field allowed")
                } else if seam != nil || kind == "duplicate" {
                    r.findings.append(Finding(kind: kind, text: text, seam: seam, track: name, time: a.pts, value: d, expected: expected))
                } else {
                    source += 1
                    if source <= 3 { r.hints.append("source: " + text) }
                }
            }
            if source > 3 { r.hints.append("source: \(name) \(source) irregularities outside the seams") }
        }
        return r
    }

    // MARK: Procedure

    /// Read packets, check them, decode across each seam. `folder`: for the packet list (deleted afterwards).
    static func run(ffmpeg: String, path: String, expected: Double, seams: [Double], folder: String, imageSeam: Double? = nil) async throws -> Outcome {
        let list = folder + "/packets.framecrc"
        defer { try? FileManager.default.removeItem(atPath: list) }
        let e = try await Subprocess(ffmpeg, ["-nostdin", "-hide_banner", "-v", "error", "-y", "-i", path, "-map", "0:v:0", "-map", "0:a?",
                                                "-c", "copy", "-f", "framecrc", list]).run()
        try Task.checkCancellation()
        guard e.status == 0 else { throw ServiceError.program("ffmpeg while checking \(e.status): \(e.errorText.suffix(400))") }
        let streams = readFile(try Data(contentsOf: URL(fileURLWithPath: list), options: .mappedIfSafe))
        var r = check(streams, expected: expected, seams: seams, imageSeam: imageSeam)
        let start = streams.first(where: \.video)?.packets.first?.pts ?? 0
        for (i, f) in seams.enumerated() {
            let from = max(0, start + f - decodeRange / 2)
            let d = try await Subprocess(ffmpeg, ["-nostdin", "-hide_banner", "-v", "error", "-ss", String(format: "%.3f", from), "-i", path,
                                                    "-t", String(format: "%.3f", decodeRange), "-map", "0:v:0", "-map", "0:a?", "-f", "null", "-"]).run()
            try Task.checkCancellation()
            let lines = d.errorText.split(separator: "\n").map(String.init)
            if d.status != 0 || !lines.isEmpty {
                let first = lines.first ?? "status \(d.status)"
                r.findings.append(Finding(kind: "decode", text: "seam \(i + 1) at \(seconds(f)): ffmpeg: \(first)"
                                        + (lines.count > 1 ? " (and \(lines.count - 1) more)" : ""), seam: i + 1, time: f))
            }
        }
        return r
    }

    /// Message for the job (`error`, `message_code` `result_inconsistent`).
    static func message(_ findings: [Finding]) -> Message {
        Message("result_inconsistent", ["count": .whole(findings.count),
                                       "findings": .list(findings.prefix(5).map { .text($0.text) }),
                                       "details": .list(findings.prefix(50).map(\.json))])
    }
}
