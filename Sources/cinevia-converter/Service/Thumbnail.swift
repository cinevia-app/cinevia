import CineviaProtocol
import Foundation

/// Job `thumbnail` (server session 22, docs/converter.md 10): a frame from a DVD title as
/// poster fallback. In `parameter.positions` the server names byte ranges of the title stream at 10, 15, 20
/// and 25 % of the runtime (about 4 MiB each; older servers only `from`/`to` at 10 %) and the width.
///
/// Two ffmpeg runs per position (server session 23): the first uses `cropdetect` over up to 100
/// frames to find the black bars (letterbox, pillarbox), the second crops them off, lets `thumbnail`
/// pick the most typical of 50 frames, measures its mean brightness (`signalstats`), converts to
/// square pixels (DVD 16:9: 720x576 with SAR 64:45) and writes a JPEG `width` pixels wide.
/// If the frame is too dark (black lead-in, fade, night scene), the next position is tried; if all are
/// dark, the brightest one counts. The result goes as `image/jpeg` to `PUT /jobs/{id}/result`.
enum Thumbnail {
    static let widthStandard = 600
    /// Mean brightness (Y in the range 16 to 235) below which a frame counts as too dark: about 11 %
    /// above black. Night scenes are usually above it, black frames and fade-outs at 16 to 25.
    static let threshold = 40.0
    /// Number of frames `cropdetect` looks at (4 s PAL): enough that a dark scene does not make the bars
    /// look larger than they are (the bounds grow across all frames, `reset=0`).
    static let analysisImages = 100

    struct Spot: Equatable, Sendable {
        var fraction: Double?
        var second: Double?
        var from: Int
        var to: Int
    }

    struct Crop: Equatable, Sendable, CustomStringConvertible {
        var width: Int, height: Int, x: Int, y: Int
        var description: String { "\(width)x\(height)+\(x)+\(y)" }
    }

    /// What the converter picked (for the log and `?second=` on delivery).
    struct Choice: Sendable {
        var spot: Spot
        var brightness: Double?
        var crop: Crop?
        var intake: (width: Int, height: Int)?
        /// How many positions were examined.
        var attempts: Int
        var dark: Bool

        var description: String {
            var t: [String] = []
            if let a = spot.fraction { t.append("position \(Int((a * 100).rounded())) %") }
            if let z = crop { t.append("bars removed (\(intake.map { "\($0.width)x\($0.height)" } ?? "?") -> \(z.width)x\(z.height))") }
            if let h = brightness { t.append("brightness \(Int(h.rounded()))\(dark ? ", all positions dark" : "")") }
            return t.joined(separator: ", ")
        }
    }

    /// Positions from the parameters; without `positions` (server before session 23) the single one from `from`/`to`.
    static func positions(_ p: [String: JSONValue]) -> [Spot] {
        let list = (p["positions"]?.list ?? []).compactMap { s -> Spot? in
            guard let from = s["from"]?.whole, let to = s["to"]?.whole, to > from, from >= 0 else { return nil }
            return Spot(fraction: s["fraction"]?.number, second: s["second"]?.number, from: from, to: to)
        }
        if !list.isEmpty { return Array(list.prefix(8)) }
        guard let from = p["from"]?.whole, let to = p["to"]?.whole, to > from, from >= 0 else { return [] }
        return [Spot(fraction: 0.1, second: p["second"]?.number, from: from, to: to)]
    }

    static let intakeOptions = ["-nostdin", "-hide_banner", "-probesize", "10M", "-analyzeduration", "10M", "-fflags", "+genpts"]

    /// First run: find bars. `-v info` so that stderr reports the input size.
    static func analysisArguments(input: String) -> [String] {
        intakeOptions + ["-nostats", "-v", "info", "-i", input, "-map", "0:v:0", "-an", "-sn", "-dn",
                            "-vf", "cropdetect=limit=24:round=2:reset=0:skip=0,metadata=mode=print:file=-",
                            "-frames:v", "\(analysisImages)", "-f", "null", "-"]
    }

    /// Second run: crop, pick a frame, brightness to stdout, JPEG.
    static func arguments(input: String, output: String, width: Int, crop: Crop? = nil) -> [String] {
        let crop = crop.map { "crop=\($0.width):\($0.height):\($0.x):\($0.y)," } ?? ""
        return intakeOptions + ["-v", "error", "-y", "-i", input, "-map", "0:v:0", "-an", "-sn", "-dn",
            "-vf", crop + "thumbnail=50,signalstats,metadata=mode=print:key=lavfi.signalstats.YAVG:file=-,"
                + "scale=w=trunc(iw*sar/2)*2:h=ih,scale=w=\(width):h=-2:out_range=full,setsar=1,format=yuvj420p",
            "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "3", "-f", "image2", output]
    }

    /// Width and height of the video stream from the line `Stream #0:0...: Video: mpeg2video ..., 720x576 [SAR ...`.
    static func intakeSize(_ stderr: String) -> (width: Int, height: Int)? {
        for line in stderr.split(whereSeparator: \.isNewline) where line.contains("Video:") {
            for part in line.split(whereSeparator: { $0 == "," || $0 == " " }) {
                let z = part.split(separator: "x")
                if z.count == 2, let b = Int(z[0]), let h = Int(z[1]), b >= 16, h >= 16 { return (b, h) }
            }
        }
        return nil
    }

    /// Last values of `lavfi.<prefix>.<key>=` on stdout.
    static func values(_ stdout: String, prefix: String) -> [String: String] {
        var w: [String: String] = [:]
        for line in stdout.split(whereSeparator: \.isNewline) where line.hasPrefix(prefix) {
            let kv = line.dropFirst(prefix.count).split(separator: "=", maxSplits: 1)
            if kv.count == 2 { w[String(kv[0])] = String(kv[1]) }
        }
        return w
    }

    /// The crop from `cropdetect` (union over all frames), only if it is plausible: it removes
    /// more than 8 pixels, keeps at least half the width and 30 % of the height (2.76:1 in 16:9
    /// keeps 64 %) and lies within the frame. Otherwise nil (all black, nothing to crop, size unknown).
    static func crop(stdout: String, intake: (width: Int, height: Int)?) -> Crop? {
        let w = values(stdout, prefix: "lavfi.cropdetect.")
        guard let e = intake, let b = w["w"].flatMap(Int.init), let h = w["h"].flatMap(Int.init),
              let x = w["x"].flatMap(Int.init), let y = w["y"].flatMap(Int.init),
              b > 0, h > 0, x >= 0, y >= 0, x + b <= e.width, y + h <= e.height,
              b * 2 >= e.width, h * 10 >= e.height * 3 else { return nil }
        guard e.width - b > 8 || e.height - h > 8 else { return nil }
        return Crop(width: b, height: h, x: x, y: y)
    }

    /// Examine positions one after another until one is bright enough; the JPEG is then in `a.output`.
    @discardableResult
    static func run(_ a: Work, ffmpeg: String, progress: @escaping @Sendable (Double, String) -> Void) async throws -> Choice {
        guard let server = a.server, let p = a.job.parameter else {
            throw ServiceError.job("thumbnail without parameter (server too old?)")
        }
        let list = positions(p)
        guard !list.isEmpty else { throw ServiceError.job("thumbnail without parameter.positions or from/to (server too old?)") }
        let width = min(1920, max(64, p["width"]?.whole ?? widthStandard))
        let fm = FileManager.default
        var best: (choice: Choice, image: String)?
        var remainders: [String] = []
        var viewed = 0
        defer { for r in remainders { try? fm.removeItem(atPath: r) } }
        for (i, s) in list.enumerated() {
            let fraction = Double(i) / Double(list.count)
            let name = s.fraction.map { "\(Int(($0 * 100).rounded())) %" } ?? "\(i + 1)"
            viewed = i + 1
            let vob = a.output + ".\(i).vob", image = a.output + ".\(i).jpg"
            remainders += [vob, image]
            progress(fraction, "loading range (\(name))")
            try await server.rangeLoad("/files/\(a.job.fileId ?? "")/title-stream", from: s.from, to: s.to, after: vob)
            progress(fraction + 0.3 / Double(list.count), "finding bars (\(name))")
            let on = try await Subprocess(ffmpeg, analysisArguments(input: vob)).run()
            try Task.checkCancellation()
            let intake = intakeSize(on.errorText)
            let z = on.status == 0 ? crop(stdout: String(decoding: on.stdout, as: UTF8.self), intake: intake) : nil
            progress(fraction + 0.6 / Double(list.count), "extracting frame (\(name))")
            let e = try await Subprocess(ffmpeg, arguments(input: vob, output: image, width: width, crop: z)).run()
            try Task.checkCancellation()
            try? fm.removeItem(atPath: vob)
            guard e.status == 0, fm.fileExists(atPath: image) else {
                throw ServiceError.program("ffmpeg \(e.status) while creating thumbnail (\(name)): \(e.errorText.suffix(400))")
            }
            let bright = values(String(decoding: e.stdout, as: UTF8.self), prefix: "lavfi.signalstats.").first { $0.key == "YAVG" }
                .flatMap { Double($0.value) }
            let w = Choice(spot: s, brightness: bright, crop: z, intake: intake, attempts: i + 1, dark: false)
            if let b = best, (b.choice.brightness ?? .infinity) >= (bright ?? .infinity) {
                try? fm.removeItem(atPath: image)
            } else {
                if let b = best { try? fm.removeItem(atPath: b.image) }
                best = (w, image)
            }
            // without a measurement (ffmpeg without signalstats) stop searching
            guard let h = bright, h < threshold else { break }
            if i + 1 < list.count { a.hint?("thumbnail at \(name) too dark (brightness \(Int(h.rounded()))), next position") }
        }
        guard var b = best else { throw ServiceError.program("no image produced") }
        b.choice.attempts = viewed
        b.choice.dark = (b.choice.brightness ?? threshold) < threshold
        try? fm.removeItem(atPath: a.output)
        try fm.moveItem(atPath: b.image, toPath: a.output)
        a.previewSelected?(b.choice)
        return b.choice
    }
}

/// A value set by a callback from another thread.
final class Store<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var w: T?
    func set(_ x: T) { lock.lock(); w = x; lock.unlock() }
    var value: T? { lock.lock(); defer { lock.unlock() }; return w }
    func change(_ f: (inout T?) -> Void) { lock.lock(); f(&w); lock.unlock() }
}
