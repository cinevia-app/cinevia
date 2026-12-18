import CineviaProtocol
import Foundation

/// Job `backdrop_image` (server session 73, docs/converter.md 12): a still from the library's own version as
/// backdrop when the metadata match has none. In `parameter.positions` the server names byte ranges between 15 and 75 %
/// of the runtime (`source` is `/files/{id}/stream` or `/title-stream`), for Matroska also `header` (file up to the first
/// cluster; header and range together form a readable MKV), `hdr` (`pq`, `hlg`) and `width` (1920).
///
/// For each position the converter downloads the range and lets ffmpeg pick a frame (`thumbnail`), scale it to square pixels
/// and at most `width`, and output it as PPM (HDR with 16 bits). Everything else it computes itself, so that it does
/// not depend on the ffmpeg build (zscale is often missing): HDR to SDR (PQ or HLG curve, BT.2020 to BT.709, Hable curve
/// on the luminance, color carried along proportionally), the letterbox shared across all candidates (a row or
/// column at the edge is a bar if it is dark in every candidate; a single dark frame thus does not crop
/// wrongly), then per candidate brightness and sharpness within the crop (mean magnitude of the Laplace operator). Too dark,
/// too bright and blurry ones are dropped; of the rest the sharpest wins. ffmpeg crops and writes the JPEG.
enum Backdrop {
    /// Mean brightness (0...255) within the crop below which a frame is too dark (like the thumbnail threshold,
    /// YAVG 40 in the range 16 to 235), and above which it is almost white.
    static let dark = 28.0
    static let bright = 225.0
    /// Sharpness: an absolute minimum, and at least this fraction of the sharpest candidate.
    static let sharpnessAtLeast = 1.5
    static let sharpnessFraction = 0.35
    /// A frame that is flatter than this overall does not vote on the letterbox (gray frame decoded without reference,
    /// black frame with a logo): it could otherwise hide the bars.
    static let flat = 0.75
    /// Rows and columns at the edge with a mean brightness below this are bars (if so in every candidate).
    static let bars = 20.0
    /// Exposure and peak (nits) of the tone curve for HDR.
    static let exposure = 3.0
    static let peak = 1000.0

    struct Spot: Equatable, Sendable {
        var fraction: Double?
        var second: Double?
        var from: Int
        var to: Int
    }

    /// A frame in 8-bit RGB, row by row.
    struct Frame: Sendable {
        var width: Int
        var height: Int
        var rgb: [UInt8]

        /// Luminance per pixel (BT.709).
        var luma: [Float] {
            var y = [Float](repeating: 0, count: width * height)
            rgb.withUnsafeBufferPointer { p in
                for i in 0..<(width * height) {
                    y[i] = 0.2126 * Float(p[3 * i]) + 0.7152 * Float(p[3 * i + 1]) + 0.0722 * Float(p[3 * i + 2])
                }
            }
            return y
        }
    }

    struct Excerpt: Equatable, Sendable, CustomStringConvertible {
        var width: Int, height: Int, x: Int, y: Int
        var description: String { "\(width)x\(height)+\(x)+\(y)" }
    }

    /// Rating of a candidate.
    struct Rating: Sendable, Equatable {
        var brightness: Double
        var sharpness: Double
        var reason: String?
    }

    /// What the converter picked (log and `?second=`).
    struct Choice: Sendable {
        var spot: Spot
        var rating: Rating
        var excerpt: Excerpt?
        var intake: (width: Int, height: Int)
        var candidates: Int
        var discarded: [String]

        var description: String {
            var t: [String] = []
            if let a = spot.fraction { t.append("position \(Int((a * 100).rounded())) %") }
            if let z = excerpt { t.append("bars removed (\(intake.width)x\(intake.height) -> \(z.width)x\(z.height))") }
            t.append("brightness \(Int(rating.brightness.rounded())), sharpness \(String(format: "%.1f", rating.sharpness))")
            t.append("\(candidates) candidates" + (discarded.isEmpty ? "" : ", discarded: " + discarded.joined(separator: ", ")))
            return t.joined(separator: ", ")
        }
    }

    static func positions(_ p: [String: JSONValue]) -> [Spot] {
        Array((p["positions"]?.list ?? []).compactMap { s -> Spot? in
            guard let from = s["from"]?.whole, let to = s["to"]?.whole, to > from, from >= 0 else { return nil }
            return Spot(fraction: s["fraction"]?.number, second: s["second"]?.number, from: from, to: to)
        }.prefix(12))
    }

    // MARK: ffmpeg

    /// One frame from the range: the most typical of up to 12 (`thumbnail`), square pixels, at most `width` wide,
    /// PPM (8 bits; for HDR 16 bits without curve conversion; BT.2020 matrix for YUV to RGB).
    static func arguments(input: String, output: String, width: Int, hdr: Bool) -> [String] {
        let matrix = hdr ? ":in_color_matrix=bt2020" : ""
        return ["-nostdin", "-hide_banner", "-v", "error", "-probesize", "32M", "-analyzeduration", "20M", "-fflags", "+genpts+discardcorrupt",
                "-y", "-i", input, "-map", "0:v:0", "-an", "-sn", "-dn",
                "-vf", "thumbnail=12,scale=w=trunc(iw*sar/2)*2:h=ih\(matrix),scale=w='min(\(width),iw)':h=-2:flags=lanczos\(matrix),setsar=1,"
                    + "format=\(hdr ? "rgb48be" : "rgb24")",
                "-frames:v", "1", "-c:v", "ppm", "-f", "image2", output]
    }

    /// Crop and write as JPEG.
    static func jpegArguments(input: String, output: String, excerpt: Excerpt?) -> [String] {
        let crop = excerpt.map { "crop=\($0.width):\($0.height):\($0.x):\($0.y)," } ?? ""
        return ["-nostdin", "-hide_banner", "-v", "error", "-y", "-i", input, "-vf", crop + "format=yuvj420p",
                "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "2", "-f", "image2", output]
    }

    // MARK: PPM

    /// P6 with max value up to 65535; 16 bits are big-endian. Returns width, height, max value and the start of the pixels.
    static func ppmHeader(_ d: [UInt8]) -> (width: Int, height: Int, max: Int, start: Int)? {
        guard d.count > 2, d[0] == 0x50, d[1] == 0x36 else { return nil }
        var i = 2, numbers: [Int] = []
        while numbers.count < 3, i < d.count {
            while i < d.count, [0x20, 0x0A, 0x0D, 0x09].contains(d[i]) { i += 1 }
            if i < d.count, d[i] == 0x23 { while i < d.count, d[i] != 0x0A { i += 1 }; continue }
            var z = 0, digits = 0
            while i < d.count, (0x30...0x39).contains(d[i]) { z = z * 10 + Int(d[i] - 0x30); i += 1; digits += 1 }
            guard digits > 0 else { return nil }
            numbers.append(z)
        }
        guard numbers.count == 3, i < d.count, numbers[0] > 0, numbers[1] > 0, (1...65535).contains(numbers[2]) else { return nil }
        let start = i + 1
        let bytes = numbers[0] * numbers[1] * 3 * (numbers[2] > 255 ? 2 : 1)
        guard d.count >= start + bytes else { return nil }
        return (numbers[0], numbers[1], numbers[2], start)
    }

    /// Read PPM; `hdr` (`pq`, `hlg`) converts 16-bit values to SDR.
    static func readFile(_ d: [UInt8], hdr: String?) -> Frame? {
        guard let k = ppmHeader(d) else { return nil }
        let n = k.width * k.height * 3
        var rgb = [UInt8](repeating: 0, count: n)
        if k.max <= 255 {
            for i in 0..<n { rgb[i] = UInt8(min(255, Int(d[k.start + i]) * 255 / k.max)) }
            return Frame(width: k.width, height: k.height, rgb: rgb)
        }
        let m = Float(k.max)
        let map = ToneMap(hdr: hdr)
        d.withUnsafeBufferPointer { p in
            for px in 0..<(k.width * k.height) {
                let o = k.start + px * 6
                let r = Float(UInt16(p[o]) << 8 | UInt16(p[o + 1])) / m
                let g = Float(UInt16(p[o + 2]) << 8 | UInt16(p[o + 3])) / m
                let b = Float(UInt16(p[o + 4]) << 8 | UInt16(p[o + 5])) / m
                let (x, y, z) = map.sdr(r, g, b)
                rgb[3 * px] = x; rgb[3 * px + 1] = y; rgb[3 * px + 2] = z
            }
        }
        return Frame(width: k.width, height: k.height, rgb: rgb)
    }

    static func ppmWrite(_ b: Frame) -> [UInt8] {
        Array("P6\n\(b.width) \(b.height)\n255\n".utf8) + b.rgb
    }

    // MARK: HDR to SDR

    /// Curves for PQ (SMPTE ST 2084) and HLG (ARIB STD-B67); without a curve like 8 bits.
    struct ToneMap: Sendable {
        var hdr: String?
        // PQ
        static let m1: Float = 0.1593017578125, m2: Float = 78.84375, c1: Float = 0.8359375, c2: Float = 18.8515625, c3: Float = 18.6875
        // HLG
        static let a: Float = 0.17883277, b: Float = 0.28466892, c: Float = 0.55991073

        /// Signal 0...1 to light in nits.
        func nits(_ e: Float) -> Float {
            switch hdr {
            case "pq":
                let p = powf(max(e, 0), 1 / Self.m2)
                return powf(max(p - Self.c1, 0) / (Self.c2 - Self.c3 * p), 1 / Self.m1) * 10000
            case "hlg":
                let s = e <= 0.5 ? e * e / 3 : (expf((e - Self.c) / Self.a) + Self.b) / 12
                return s * 1000
            default:
                return powf(max(e, 0), 2.4) * 100
            }
        }

        static func hable(_ x: Float) -> Float {
            let a: Float = 0.15, b: Float = 0.5, c: Float = 0.1, d: Float = 0.2, e: Float = 0.02, f: Float = 0.3
            return (x * (a * x + c * b) + d * e) / (x * (a * x + b) + d * f) - e / f
        }

        static let white = hable(Float(exposure * peak / 100))

        /// sRGB curve (linear 0...1 to signal 0...1).
        static func srgb(_ l: Float) -> Float {
            l <= 0.0031308 ? 12.92 * l : 1.055 * powf(l, 1 / 2.4) - 0.055
        }

        func sdr(_ r: Float, _ g: Float, _ b: Float) -> (UInt8, UInt8, UInt8) {
            var (lr, lg, lb) = (nits(r), nits(g), nits(b))
            if hdr == "hlg" {
                // system gamma 1.2 on the scene luminance (OOTF at 1000 nits)
                let ys = (0.2627 * lr + 0.6780 * lg + 0.0593 * lb) / 1000
                let f = ys > 0 ? powf(ys, 0.2) : 0
                lr *= f; lg *= f; lb *= f
            }
            // BT.2020 to BT.709 (linear)
            let r7 = max(0, 1.6605 * lr - 0.5876 * lg - 0.0728 * lb)
            let g7 = max(0, -0.1246 * lr + 1.1329 * lg - 0.0083 * lb)
            let b7 = max(0, -0.0182 * lr - 0.1006 * lg + 1.1187 * lb)
            let y = 0.2126 * r7 + 0.7152 * g7 + 0.0722 * b7
            guard y > 0 else { return (0, 0, 0) }
            // tone curve on the luminance, colors proportionally (no washed-out colors)
            let target = Self.hable(Float(exposure) * y / 100) / Self.white
            var (x1, x2, x3) = (r7 * target / y, g7 * target / y, b7 * target / y)
            let m = max(x1, x2, x3)
            if m > 1 {
                // above white: desaturate toward the luminance instead of shifting the hue
                let t = (m - 1) / max(m - target, 1e-6)
                x1 += (target - x1) * t; x2 += (target - x2) * t; x3 += (target - x3) * t
            }
            func q(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (Self.srgb(min(max(v, 0), 1)) * 255).rounded()))) }
            return (q(x1), q(x2), q(x3))
        }
    }

    // MARK: Evaluation

    /// Mean brightness per row and per column.
    static func profiles(_ y: [Float], width: Int, height: Int) -> (lines: [Float], columns: [Float]) {
        var z = [Float](repeating: 0, count: height), s = [Float](repeating: 0, count: width)
        for r in 0..<height {
            var sum: Float = 0
            for c in 0..<width { let v = y[r * width + c]; sum += v; s[c] += v }
            z[r] = sum / Float(width)
        }
        for c in 0..<width { s[c] /= Float(height) }
        return (z, s)
    }

    /// Shared letterbox: from the edge inward the rows (columns) that are dark in every candidate, plus 2 pixels
    /// of margin; even dimensions. Nil if there is nothing to crop or the rest would be too small (under 30 % of the height
    /// or half the width: then all candidates are dark, not the bars).
    static func excerpt(_ profiles: [(lines: [Float], columns: [Float])], width: Int, height: Int) -> Excerpt? {
        guard !profiles.isEmpty else { return nil }
        func dark(_ i: Int, _ line: Bool) -> Bool { profiles.allSatisfy { Double(line ? $0.lines[i] : $0.columns[i]) < bars } }
        var up = 0, down = height, links = 0, right = width
        while up < height, dark(up, true) { up += 1 }
        while down > up, dark(down - 1, true) { down -= 1 }
        while links < width, dark(links, false) { links += 1 }
        while right > links, dark(right - 1, false) { right -= 1 }
        if up > 0 { up += 2 }
        if down < height { down -= 2 }
        if links > 0 { links += 2 }
        if right < width { right -= 2 }
        up += up % 2; links += links % 2
        let h = (down - up) / 2 * 2, w = (right - links) / 2 * 2
        guard h * 10 >= height * 3, w * 2 >= width else { return nil }
        guard height - h > 8 || width - w > 8 else { return nil }
        return Excerpt(width: w, height: h, x: links, y: up)
    }

    /// Brightness and sharpness within the crop (every other pixel; sharpness: mean magnitude of the Laplace operator).
    static func rating(_ y: [Float], width: Int, height: Int, excerpt a: Excerpt?) -> Rating {
        let x0 = a?.x ?? 0, y0 = a?.y ?? 0, w = a?.width ?? width, h = a?.height ?? height
        var bright: Double = 0, lap: Double = 0, n = 0, m = 0
        var r = y0 + 1
        while r < y0 + h - 1 {
            var c = x0 + 1
            while c < x0 + w - 1 {
                let i = r * width + c
                let v = y[i]
                bright += Double(v); n += 1
                lap += Double(abs(4 * v - y[i - 1] - y[i + 1] - y[i - width] - y[i + width])); m += 1
                c += 2
            }
            r += 2
        }
        return Rating(brightness: n > 0 ? bright / Double(n) : 0, sharpness: m > 0 ? lap / Double(m) : 0)
    }

    /// Which candidates remain (dark, bright, blurry with a reason) and which one wins (the sharpest).
    static func choose(_ w: [Rating]) -> (winner: Int?, ratings: [Rating]) {
        let maxS = w.filter { $0.brightness >= dark && $0.brightness <= bright }.map(\.sharpness).max() ?? 0
        let r = w.map { x -> Rating in
            var x = x
            if x.brightness < dark { x.reason = "dark" }
            else if x.brightness > bright { x.reason = "bright" }
            else if x.sharpness < sharpnessAtLeast || x.sharpness < sharpnessFraction * maxS { x.reason = "blurry" }
            return x
        }
        let g = r.indices.filter { r[$0].reason == nil }.max { r[$0].sharpness < r[$1].sharpness }
        return (g, r)
    }

    // MARK: Procedure

    @discardableResult
    static func run(_ a: Work, ffmpeg: String, progress: @escaping @Sendable (Double, String) -> Void) async throws -> Choice {
        guard let server = a.server, let p = a.job.parameter, let source = p["source"]?.text else {
            throw ServiceError.job("backdrop_image without parameter.source (server too old?)")
        }
        let list = positions(p)
        guard !list.isEmpty else { throw ServiceError.job("backdrop_image without parameter.positions") }
        let width = min(1920, max(320, p["width"]?.whole ?? 1920))
        let hdr = p["hdr"]?.text
        let fm = FileManager.default
        var remainders: [String] = []
        defer { for r in remainders { try? fm.removeItem(atPath: r) } }
        // Matroska: the header up to the first cluster, once
        var header: Data?
        if let k = p["header"], let from = k["from"]?.whole, let to = k["to"]?.whole, to > from {
            let path = a.output + ".head"
            remainders.append(path)
            progress(0, "loading header")
            try await server.rangeLoad(source, from: from, to: to, after: path)
            header = try Data(contentsOf: URL(fileURLWithPath: path))
        }
        let suffix = p["format"]?.text == "mkv" ? "mkv" : p["format"]?.text == "mpeg_ps" ? "mpg" : "ts"
        var images: [(spot: Spot, path: String, y: [Float])] = []
        var size: (width: Int, height: Int)?
        var failure: [String] = []
        for (i, s) in list.enumerated() {
            let name = s.fraction.map { "\(Int(($0 * 100).rounded())) %" } ?? "\(i + 1)"
            let fraction = Double(i) / Double(list.count) * 0.85
            let piece = a.output + ".\(i).\(suffix)", ppm = a.output + ".\(i).ppm", sdr = a.output + ".\(i).sdr.ppm"
            remainders += [piece, piece + ".part", ppm, sdr]
            progress(fraction, "loading range (\(name))")
            if let header {
                let raw = piece + ".raw"
                remainders.append(raw)
                try await server.rangeLoad(source, from: s.from, to: s.to, after: raw)
                var d = header
                d.append(try Data(contentsOf: URL(fileURLWithPath: raw)))
                try d.write(to: URL(fileURLWithPath: piece))
                try? fm.removeItem(atPath: raw)
            } else {
                try await server.rangeLoad(source, from: s.from, to: s.to, after: piece)
            }
            progress(fraction + 0.4 / Double(list.count), "extracting frame (\(name))")
            let e = try await Subprocess(ffmpeg, arguments(input: piece, output: ppm, width: width, hdr: hdr != nil)).run()
            try Task.checkCancellation()
            try? fm.removeItem(atPath: piece)
            guard e.status == 0, let d = fm.contents(atPath: ppm), let b = readFile(Array(d), hdr: hdr) else {
                failure.append("\(name): ffmpeg \(e.status) \(e.errorText.suffix(200))")
                continue
            }
            try? fm.removeItem(atPath: ppm)
            if let g = size, g.width != b.width || g.height != b.height { failure.append("\(name): different size"); continue }
            size = (b.width, b.height)
            try Data(ppmWrite(b)).write(to: URL(fileURLWithPath: sdr))
            images.append((s, sdr, b.luma))
        }
        guard let g = size, !images.isEmpty else {
            throw ServiceError.program("no image produced: \(failure.prefix(3).joined(separator: "; "))")
        }
        progress(0.9, "evaluating")
        let chooser = images.filter { rating($0.y, width: g.width, height: g.height, excerpt: nil).sharpness >= flat }
        let off = excerpt(chooser.map { profiles($0.y, width: g.width, height: g.height) }, width: g.width, height: g.height)
        let (winner, ratings) = choose(images.map { rating($0.y, width: g.width, height: g.height, excerpt: off) })
        let discarded = zip(images, ratings).compactMap { b, w in
            w.reason.map { "\(b.spot.fraction.map { "\(Int(($0 * 100).rounded())) %" } ?? "?") \($0)" }
        }
        guard let gi = winner else {
            throw ServiceError.program("no usable still (\(discarded.joined(separator: ", ")))")
        }
        let w = off.map { $0.width } ?? g.width, h = off.map { $0.height } ?? g.height
        guard w > h else { throw ServiceError.program("still is not landscape (\(w)x\(h))") }
        progress(0.95, "writing JPEG")
        try? fm.removeItem(atPath: a.output)
        let j = try await Subprocess(ffmpeg, jpegArguments(input: images[gi].path, output: a.output, excerpt: off)).run()
        guard j.status == 0, fm.fileExists(atPath: a.output) else {
            throw ServiceError.program("ffmpeg \(j.status) while writing JPEG: \(j.errorText.suffix(300))")
        }
        let choice = Choice(spot: images[gi].spot, rating: ratings[gi], excerpt: off, intake: g, candidates: images.count, discarded: discarded)
        a.backgroundSelected?(choice)
        return choice
    }
}
