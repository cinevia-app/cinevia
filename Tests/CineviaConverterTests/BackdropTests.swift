import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_converter

private let ffmpeg = Subprocess.search("ffmpeg")

/// Job `backdrop_image` (server session 73): tone curve, PPM, shared letterbox, selection.
@Suite("Backdrop in the converter", .timeLimit(.minutes(3)))
struct BackdropConverterTests {
    typealias HB = Backdrop

    /// Light in nits to PQ signal (inverse curve), for test values.
    static func pq(_ nits: Double) -> Float {
        let m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875
        let y = pow(nits / 10000, m1)
        return Float(pow((c1 + c2 * y) / (1 + c3 * y), m2))
    }

    @Test func pqCurveAndToneMap() {
        let k = HB.ToneMap(hdr: "pq")
        // round trip
        for n in [0.5, 18.0, 100.0, 1000.0, 4000.0] { #expect(abs(Double(k.nits(Self.pq(n))) - n) / n < 0.01, "\(n)") }
        let black = k.sdr(0, 0, 0)
        #expect(black == (0, 0, 0))
        // gray levels: rising, 100 nits clearly bright but not blown out; 18 nits mid gray
        let gray = [1.0, 18.0, 100.0, 203.0, 1000.0, 4000.0].map { n -> Int in let p = Self.pq(n); return Int(k.sdr(p, p, p).0) }
        // strictly rising up to the peak (1000 nits), white above
        #expect(gray == gray.sorted() && Set(gray.prefix(5)).count == 5 && gray[4] == 255, "\(gray)")
        #expect((90...135).contains(gray[1]) && (170...215).contains(gray[2]) && gray[5] >= 240, "\(gray)")
        // gray stays gray
        let g = k.sdr(Self.pq(100), Self.pq(100), Self.pq(100))
        #expect(g.0 == g.1 && g.1 == g.2)
        // saturated color (BT.709 red converted to BT.2020) stays saturated: no washed-out colors
        let r = (0.6274 * 100.0, 0.0691 * 100.0, 0.0164 * 100.0)
        let red = k.sdr(Self.pq(r.0), Self.pq(r.1), Self.pq(r.2))
        #expect(red.0 > 150 && red.1 < 40 && red.2 < 40, "\(red)")
    }

    @Test func hlgCurve() {
        let k = HB.ToneMap(hdr: "hlg")
        #expect(k.nits(0) == 0 && abs(k.nits(1) - 1000) < 1)
        // reference white (75 % signal) becomes bright, black stays black
        let w = k.sdr(0.75, 0.75, 0.75)
        #expect(w.0 > 150 && w.0 == w.1, "\(w)")
        #expect(k.sdr(0, 0, 0) == (0, 0, 0))
    }

    @Test func ppm() {
        let eight = Array("P6\n# comment\n2 1\n255\n".utf8) + [255, 0, 0, 0, 0, 255]
        let b = HB.readFile(eight, hdr: nil)
        #expect(b?.width == 2 && b?.height == 1 && b?.rgb == [255, 0, 0, 0, 0, 255])
        // 16 bits without HDR: to 8 bits
        let sixteen = Array("P6 1 1 65535\n".utf8) + [0xFF, 0xFF, 0x80, 0x00, 0x00, 0x00]
        #expect(HB.readFile(sixteen, hdr: nil)?.rgb.first == 255)
        #expect(HB.ppmHeader(Array("P5 1 1 255\n".utf8) + [0]) == nil)
        #expect(HB.ppmHeader(Array("P6 4 4 255\n".utf8) + [0, 0]) == nil)   // too short
        let back = HB.readFile(HB.ppmWrite(HB.Frame(width: 1, height: 1, rgb: [1, 2, 3])), hdr: nil)
        #expect(back?.rgb == [1, 2, 3])
    }

    static func profile(width: Int, height: Int, bars: Int, content: Float) -> (lines: [Float], columns: [Float]) {
        let z = (0..<height).map { $0 < bars || $0 >= height - bars ? Float(2) : content }
        let s = [Float](repeating: content * Float(height - 2 * bars) / Float(height), count: width)
        return (z, s)
    }

    @Test func sharedLetterbox() {
        let w = 1920, h = 1080
        let bright = Self.profile(width: w, height: h, bars: 140, content: 100)
        let dark = Self.profile(width: w, height: h, bars: 140, content: 6)   // night scene: everything below the bar threshold
        let a = HB.excerpt([bright, dark, bright], width: w, height: h)
        #expect(a == HB.Excerpt(width: 1920, height: 796, x: 0, y: 142), "\(String(describing: a))")
        // only dark candidates: do not crop (too little would remain)
        #expect(HB.excerpt([dark, dark], width: w, height: h) == nil)
        // no bars
        #expect(HB.excerpt([Self.profile(width: w, height: h, bars: 0, content: 90)], width: w, height: h) == nil)
        #expect(HB.excerpt([], width: w, height: h) == nil)
    }

    @Test func selection() {
        let w: [HB.Rating] = [
            .init(brightness: 10, sharpness: 9), .init(brightness: 240, sharpness: 9), .init(brightness: 100, sharpness: 1.0),
            .init(brightness: 120, sharpness: 6), .init(brightness: 90, sharpness: 2), .init(brightness: 80, sharpness: 4),
        ]
        let (g, r) = HB.choose(w)
        #expect(g == 3)
        #expect(r.map(\.reason) == ["dark", "bright", "blurry", nil, "blurry", nil])
        #expect(HB.choose([.init(brightness: 5, sharpness: 3)]).winner == nil)
    }

    @Test func ratingSharpness() {
        // checkerboard is sharp, a flat area is not
        let w = 64, h = 64
        let board = (0..<(w * h)).map { i -> Float in ((i % w) / 4 + (i / w) / 4) % 2 == 0 ? 20 : 200 }
        let area = [Float](repeating: 110, count: w * h)
        let a = HB.rating(board, width: w, height: h, excerpt: nil), b = HB.rating(area, width: w, height: h, excerpt: nil)
        #expect(a.sharpness > 10 && b.sharpness == 0 && abs(b.brightness - 110) < 0.01)
    }

    @Test func arguments() {
        let sdr = HB.arguments(input: "e.mkv", output: "a.ppm", width: 1920, hdr: false).joined(separator: " ")
        #expect(sdr.contains("thumbnail=12") && sdr.contains("rgb24") && !sdr.contains("bt2020") && sdr.contains("min(1920,iw)"))
        let hdr = HB.arguments(input: "e.mkv", output: "a.ppm", width: 1920, hdr: true).joined(separator: " ")
        #expect(hdr.contains("rgb48be") && hdr.contains("in_color_matrix=bt2020"))
        let j = HB.jpegArguments(input: "a.ppm", output: "b.jpg", excerpt: .init(width: 1920, height: 800, x: 0, y: 140)).joined(separator: " ")
        #expect(j.contains("crop=1920:800:0:140") && j.contains("mjpeg"))
        let positions = HB.positions(["positions": .list([.object(["from": .whole(0), "to": .whole(10), "fraction": .number(0.15)]), .object(["from": .whole(5), "to": .whole(5)])])])
        #expect(positions == [HB.Spot(fraction: 0.15, second: nil, from: 0, to: 10)])
    }

    /// With real ffmpeg: a 2.39:1 test pattern with bars in 16:9, as MKV; the converter's PPM has the right size, the
    /// letterbox is found, the JPEG is landscape.
    @Test(.enabled(if: ffmpeg != nil))
    func withFFmpeg() async throws {
        let ff = try #require(ffmpeg)
        let tmp = NSTemporaryDirectory() + "backdrop-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let movie = tmp + "/film.mkv"
        let e = try await Subprocess(ff, ["-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1280x536:rate=24:duration=2",
                                            "-vf", "pad=1280:720:0:92:black", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-y", movie]).run()
        try #require(e.status == 0, "\(e.errorText)")
        let ppm = tmp + "/a.ppm"
        let d = try await Subprocess(ff, HB.arguments(input: movie, output: ppm, width: 1920, hdr: false)).run()
        try #require(d.status == 0, "\(d.errorText)")
        let b = try #require(HB.readFile(Array(try Data(contentsOf: URL(fileURLWithPath: ppm))), hdr: nil))
        #expect(b.width == 1280 && b.height == 720)
        let y = b.luma
        let a = try #require(HB.excerpt([HB.profiles(y, width: b.width, height: b.height)], width: b.width, height: b.height))
        #expect(a.y >= 92 && a.y <= 96 && a.height >= 528 && a.height <= 536 && a.width == 1280, "\(a)")
        let w = HB.rating(y, width: b.width, height: b.height, excerpt: a)
        #expect(w.brightness > HB.dark && w.sharpness > HB.sharpnessAtLeast, "\(w)")
        let sdr = tmp + "/b.ppm", jpg = tmp + "/c.jpg"
        try Data(HB.ppmWrite(b)).write(to: URL(fileURLWithPath: sdr))
        let j = try await Subprocess(ff, HB.jpegArguments(input: sdr, output: jpg, excerpt: a)).run()
        #expect(j.status == 0 && FileManager.default.fileExists(atPath: jpg))
    }
}
