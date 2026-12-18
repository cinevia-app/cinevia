import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// VobSub as a PNG schedule (server session 26, brief 20 item 3): decoder, PNG without zlib, inflate.
@Suite("Bitmap subtitles")
struct BitmapSubtitleTests {
    /// 4x2 at (10, 20): top 1,1,2,2, bottom 3,3,3,3; palette 0->0, 1->1, 2->2, 3->3; opacity 0,15,15,15;
    /// forced; stop after 176 units (2.0025 s).
    static let spu: [UInt8] = {
        let pixel: [UInt8] = [0x9A, 0x00, 0x03]
        let d1Start = 4 + pixel.count
        var d1: [UInt8] = [0x00, 0x00, 0, 0,
                           0x03, 0x32, 0x10, 0x04, 0xFF, 0xF0,
                           0x05, 0x00, 0xA0, 0x0D, 0x01, 0x40, 0x15,
                           0x06, 0x00, 0x04, 0x00, 0x05,
                           0x00, 0xFF]
        let d2Start = d1Start + d1.count
        d1[2] = UInt8(d2Start >> 8); d1[3] = UInt8(d2Start & 0xFF)
        let d2: [UInt8] = [0x00, 176, UInt8(d2Start >> 8), UInt8(d2Start & 0xFF), 0x02, 0xFF]
        let total = d2Start + d2.count
        return [UInt8(total >> 8), UInt8(total & 0xFF), UInt8(d1Start >> 8), UInt8(d1Start & 0xFF)] + pixel + d1 + d2
    }()

    static let idx = Array("# VobSub index file, v7\nsize: 720x480\npalette: 000000, ff0000, 00ff00, 0000ff, 111111, 222222, 333333, 444444, 555555, 666666, 777777, 888888, 999999, aaaaaa, bbbbbb, cccccc\n".utf8)

    @Test func headerAndDisplay() throws {
        let k = BitmapSubtitle.header(Self.idx)
        #expect(k.width == 720 && k.height == 480 && k.palette[1] == (255, 0, 0) && k.palette[15] == (0xCC, 0xCC, 0xCC))
        #expect(BitmapSubtitle.header(nil).width == 720 && BitmapSubtitle.header(Array("size: 0x0".utf8)).height == 576)
        let e = Subtitle.Entry(start: 5_000_000_000, end: 9_000_000_000, data: Self.spu)
        let a = try #require(BitmapSubtitle.display(e, number: 3, header: k))
        #expect(a.x == 10 && a.y == 20 && a.width == 4 && a.height == 2 && a.forced && a.number == 3)
        #expect(a.start == 5_000_000_000 && a.end == 5_000_000_000 + 176 * 1024 * 100_000 / 9)
        #expect(a.colors.map(\.a) == [0, 255, 255, 255] && a.colors[1] == .init(r: 255, g: 0, b: 0, a: 255) && a.colors[3] == .init(r: 0, g: 0, b: 255, a: 255))
        #expect(BitmapSubtitle.pixel(a, e.data) == [1, 1, 2, 2, 3, 3, 3, 3])
        // Without a stop command the block end applies; broken and empty packets show nothing
        var withoutStop = Self.spu
        withoutStop[withoutStop.count - 2] = 0xFF
        #expect(BitmapSubtitle.display(.init(start: 0, end: 7_000, data: withoutStop), number: 0, header: k)?.end == 7_000)
        // Stop 0xFFFF (ffmpeg without end) counts as unknown; the next packet ends the display
        var open = Self.spu
        open[open.count - 6] = 0xFF; open[open.count - 5] = 0xFF
        #expect(BitmapSubtitle.display(.init(start: 0, end: 7_000, data: open), number: 0, header: k)?.end == 7_000)
        #expect(BitmapSubtitle.display(e, number: 0, header: k, next: 6_000_000_000)?.end == 6_000_000_000)
        #expect(BitmapSubtitle.display(.init(start: 0, end: 1, data: [0, 4, 0, 9]), number: 0, header: k) == nil)
        #expect(BitmapSubtitle.display(.init(start: 0, end: 1, data: Array(Self.spu.prefix(12))), number: 0, header: k) == nil)
        // Schedule: seconds, path with number, forced only if true
        let s = Subtitle.MediaTrack(codecID: "S_VOBSUB", codecPrivate: Self.idx, language: "ger",
                                items: [.init(start: 0, end: 1, data: [0, 4, 0, 4]), e])
        let plan = BitmapSubtitle.schedule(s, track: 5, base: "/api/v2/files/dat-1/subtitles/5/images")
        #expect(plan.resolution == Resolution(width: 720, height: 480) && plan.items.count == 1)
        #expect(plan.items.first == .init(number: 1, start: 5, end: 7.002, image: "/api/v2/files/dat-1/subtitles/5/images/1",
                                              x: 10, y: 20, width: 4, height: 2, forced: true))
    }

    /// PNG: signature, IHDR (color type 3), PLTE, tRNS, IDAT with filter byte 0 per row, CRCs correct.
    @Test func pngPalette() throws {
        let k = BitmapSubtitle.header(Self.idx)
        let e = Subtitle.Entry(start: 0, end: 1, data: Self.spu)
        let a = try #require(BitmapSubtitle.display(e, number: 0, header: k))
        let png = BitmapSubtitle.png(a, e)
        #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var chunks: [String: [UInt8]] = [:]
        var i = 8
        while i + 12 <= png.count {
            let n = Int(png[i]) << 24 | Int(png[i + 1]) << 16 | Int(png[i + 2]) << 8 | Int(png[i + 3])
            let type = String(decoding: png[i + 4..<i + 8], as: UTF8.self)
            let data = Array(png[i + 8..<i + 8 + n])
            let crc = UInt32(png[i + 8 + n]) << 24 | UInt32(png[i + 9 + n]) << 16 | UInt32(png[i + 10 + n]) << 8 | UInt32(png[i + 11 + n])
            #expect(crc == PNG.crc32(Array(png[i + 4..<i + 8 + n])), "CRC \(type)")
            chunks[type] = data
            i += 12 + n
        }
        #expect(i == png.count && chunks["IEND"] == [])
        #expect(chunks["IHDR"] == [0, 0, 0, 4, 0, 0, 0, 2, 8, 3, 0, 0, 0])
        #expect(chunks["PLTE"] == [0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255] && chunks["tRNS"] == [0, 255, 255, 255])
        #expect(try Inflate.zlib(try #require(chunks["IDAT"])) == [0, 1, 1, 2, 2, 0, 3, 3, 3, 3])
        // Known CRC-32 ("123456789" -> CBF43926) and Adler-32 ("Wikipedia" -> 11E60398)
        #expect(PNG.crc32(Array("123456789".utf8)) == 0xCBF4_3926 && PNG.adler32(Array("Wikipedia".utf8)) == 0x11E6_0398)
    }

    /// Deflate and inflate against each other (runs, random, empty) and inflate against a zlib stream with
    /// dynamic codes (Python `zlib.compress(..., 9)`).
    @Test func deflateAndInflate() throws {
        var random = SystemRandomNumberGenerator()
        let samples: [[UInt8]] = [[], [7], [UInt8](repeating: 0, count: 100_000),
                                 (0..<50_000).map { _ in UInt8.random(in: 0...3, using: &random) },
                                 (0..<3000).map { UInt8($0 % 251) }, Array(String(repeating: "abcabcabd", count: 400).utf8)]
        for p in samples {
            let z = PNG.zlib(p)
            #expect(try Inflate.zlib(z) == p, "\(p.count) bytes")
            #expect(Array(z.suffix(4)) == PNG.be32(PNG.adler32(p)))
        }
        #expect(PNG.zlib([UInt8](repeating: 0, count: 721 * 576)).count < 3000)   // 258 bytes per 13 bits
        let dynamic = try #require(Data(base64Encoded: Self.dynamic))
        #expect(dynamic[2] >> 1 & 3 == 2)
        let expected = (0..<120).map { "\($0 * $0 % 97) aaaabbbc Zeile \($0)\n" }.joined() // language-check: german-data
        #expect(String(decoding: try Inflate.zlib(Array(dynamic)), as: UTF8.self) == expected)
        // Broken and too large
        #expect(throws: Inflate.Problem.self) { try Inflate.zlib(Array(dynamic.prefix(40))) }
        #expect(throws: Inflate.Problem.self) { try Inflate.zlib(PNG.zlib([UInt8](repeating: 1, count: 5000)), limit: 1000) }
        // ContentEncoding: unpack zlib, prepend a stripped header
        #expect(try Subtitle.unpacked(PNG.zlib(Self.spu), .zlib) == Self.spu)
        #expect(try Subtitle.unpacked(Array(Self.spu.dropFirst(2)), .header(Array(Self.spu.prefix(2)))) == Self.spu)
        #expect(try Subtitle.unpacked([1, 2], .zlib) == [])
    }

    /// A PGS display set: PCS (1920x1080, epoch start, palette 0, objects), PDS, ODS per object, END.
    static func pgsRecord(objects: [(id: Int, x: Int, y: Int, forced: Bool, excerpt: [Int]?)], ods: [(id: Int, w: Int, h: Int, rle: [UInt8])],
                        palette: [[UInt8]]) -> [UInt8] {
        func seg(_ t: UInt8, _ d: [UInt8]) -> [UInt8] { [t, UInt8(d.count >> 8), UInt8(d.count & 0xFF)] + d }
        func b16(_ v: Int) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
        var pcs = b16(1920) + b16(1080) + [0x10] + b16(1) + [0x80, 0, 0, UInt8(objects.count)]
        for o in objects {
            pcs += b16(o.id) + [0, (o.excerpt != nil ? 0x80 : 0) | (o.forced ? 0x40 : 0)] + b16(o.x) + b16(o.y)
            pcs += (o.excerpt ?? []).flatMap(b16)
        }
        var r = seg(0x16, pcs) + seg(0x17, [1, 0] + b16(0) + b16(0) + b16(1920) + b16(1080))
        r += seg(0x14, [0, 0] + palette.flatMap { $0 })
        for o in ods {
            let n = o.rle.count + 4
            r += seg(0x15, b16(o.id) + [0, 0xC0, UInt8(n >> 16), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + b16(o.w) + b16(o.h) + o.rle)
        }
        return r + seg(0x80, [])
    }

    @Test func pgsAsImages() throws {
        // Object 0 (4x2): 1,1,0,0 / 1,1,1,1; object 1 (3x3, only 2x1 from (1,1) shown): color 2
        let o0: [UInt8] = [0x01, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 0x84, 0x01, 0x00, 0x00]
        let o1: [UInt8] = [0x00, 0x83, 0x02, 0x00, 0x00, 0x00, 0x83, 0x02, 0x00, 0x00, 0x00, 0x83, 0x02, 0x00, 0x00]
        let palette: [[UInt8]] = [[0, 16, 128, 128, 0], [1, 235, 128, 128, 255], [2, 81, 240, 90, 200]]
        let record = Self.pgsRecord(objects: [(0, 100, 900, false, nil), (1, 110, 905, true, [1, 1, 2, 1])],
                                ods: [(0, 4, 2, o0), (1, 3, 3, o1)], palette: palette)
        let empty: [UInt8] = [0x16, 0, 11, 0x07, 0x80, 0x04, 0x38, 0x10, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x80, 0, 0]
        // A second set without PDS and ODS shows object 0 again (epoch continues)
        var again = Self.pgsRecord(objects: [(0, 300, 950, false, nil)], ods: [], palette: [])
        again[10] = 0x00   // composition_state normal
        again.removeSubrange(again.firstIndex(of: 0x14)!..<again.firstIndex(of: 0x14)! + 5)
        let s = Subtitle.MediaTrack(codecID: "S_HDMV/PGS", codecPrivate: nil, language: nil, items: [
            .init(start: 1_000_000_000, end: 5_000_000_000, data: record),
            .init(start: 3_500_000_000, end: 7_500_000_000, data: empty),
            .init(start: 8_000_000_000, end: 9_000_000_000, data: again)])
        let (resolution, show) = PGS.show(s)
        #expect(resolution == Resolution(width: 1920, height: 1080) && show.map(\.number) == [0, 2])
        let a = try #require(show.first)
        #expect(a.x == 100 && a.y == 900 && a.width == 12 && a.height == 6 && a.forced && a.start == 1_000_000_000 && a.end == 3_500_000_000)
        #expect(a.palette[1] == .init(r: 255, g: 255, b: 255, a: 255) && a.palette[0].a == 0 && a.palette[2].a == 200)
        #expect(PGS.pixel(a.parts[0].object) == [1, 1, 0, 0, 1, 1, 1, 1])
        #expect(PGS.pixel(a.parts[1].object) == [UInt8](repeating: 2, count: 9))
        #expect(show[1].x == 300 && show[1].end == 9_000_000_000 && !show[1].forced)
        // PNG: 12x6, object 0 top left, the cropped part of object 1 at (10, 5)
        let png = try #require(BitmapSubtitle.png(s, number: 0))
        let idat = try #require(Self.chunk(png, "IDAT"))
        let lines = try Inflate.zlib(idat)
        #expect(lines.count == 6 * 13)
        func px(_ x: Int, _ y: Int) -> UInt8 { lines[y * 13 + 1 + x] }
        #expect([px(0, 0), px(1, 0), px(2, 0), px(0, 1), px(3, 1), px(10, 5), px(11, 5), px(9, 5), px(5, 3)] == [1, 1, 0, 1, 1, 2, 2, 0, 0])
        #expect(Self.chunk(png, "tRNS") == [0, 255, 200] && BitmapSubtitle.png(s, number: 1) == nil)
        #expect(BitmapSubtitle.png(s, number: 2) != nil && BitmapSubtitle.png(s, number: 3) == nil)
        let plan = BitmapSubtitle.schedule(s, track: 3, base: "/b")
        #expect(plan.items.map(\.image) == ["/b/0", "/b/2"] && plan.items.map(\.end) == [3.5, 9] && plan.items[0].forced == true)
        // YCbCr: black and white in both matrices
        #expect(PGS.rgb(y: 16, cr: 128, cb: 128, a: 1, hd: true) == .init(r: 0, g: 0, b: 0, a: 1))
        #expect(PGS.rgb(y: 235, cr: 128, cb: 128, a: 1, hd: false) == .init(r: 255, g: 255, b: 255, a: 1))
    }

    static func chunk(_ png: [UInt8], _ type: String) -> [UInt8]? {
        var i = 8
        while i + 12 <= png.count {
            let n = Int(png[i]) << 24 | Int(png[i + 1]) << 16 | Int(png[i + 2]) << 8 | Int(png[i + 3])
            if String(decoding: png[i + 4..<i + 8], as: UTF8.self) == type { return Array(png[i + 8..<i + 8 + n]) }
            i += 12 + n
        }
        return nil
    }

    static let dynamic = """
        eNptVjmSHDEMy/GKeYJIitdXnHlcG7hq/x9vbzpAhyhJDV4Az+vv873f73+vP1//v79eB/YJGe4n5NhPKGD1iV14fmKJoHOFS+81in47GGK3CCJ84HTXnjCaQEc7gQHGLoITkyg+WVgK2hrB\
        NAd9CFwYvekHSdfdsJRJd1yuVmCJvF9cfjOxfL2QxNMbQ9igKHRfOOU9DoauhyHp5+FwykcEhhvwoijKeNqNKEXB+OQTEKUznogYXFwifw+CeF6D8UkHD8pTISrGvRjifhNNod9C88lG85ujwBXX84gfpQlK6YJ8BkeZV6Qj\
        UyQuS6Q4WxQjR5QtVxS4jmiFMtE05aK9KkQj1hUtWymau0qMQbUYmBqerFoxgn3EsLaJsW4XAtAhpKKvEJVOIT9dQqi6haT1CPHrFTI5RwjqmJDecdboCSHmc4XsTwqDmGInmRaOM6OsaYWH7RFmtyZccV3Y5wbb7F5240027S1Q\
        IbbFuRHvLf/XzhEM7ahg7LiI206IFNm5Ipt2UiTeTimzb+X2Z5Tdn1V+/7svMKjazp6FQVj+szEIz//dGZjuszQI1zc1TfasDSleGDGj9iwOP+dS7Hg=
        """
}
