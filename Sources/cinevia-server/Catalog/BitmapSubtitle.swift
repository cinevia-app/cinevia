import Foundation
import CineviaProtocol

/// Bitmap subtitles as a schedule with PNG images (`format=images`, server session 26, job 20 item 3).
///
/// VobSub (DVD): every packet is an SPU with a 2-bit run-length image in two fields and a
/// command sequence (start, stop, colors from the track's 16-color palette, opacity, position). The palette and
/// the reference size are in the `.idx` header in CodecPrivate (`size:`, `palette:` as RGB). The schedule
/// needs only the commands; the image is decoded only at `/images/{number}`.
enum BitmapSubtitle {
    struct Color: Equatable { var r: UInt8, g: UInt8, b: UInt8, a: UInt8 }

    /// An SPU packet without the image: times in ns from the start of the file.
    struct Display: Equatable {
        var number: Int
        var start: Int64
        var end: Int64
        var x: Int, y: Int, width: Int, height: Int
        var forced: Bool
        /// Colors for the pixel values 0...3
        var colors: [Color]
        /// Offset of the two fields in the packet
        var up: Int, down: Int
        /// End of the image data (start of the commands)
        var dataEnd: Int
    }

    struct Header: Equatable {
        var width = 720, height = 576
        var palette: [(UInt8, UInt8, UInt8)] = Header.standardPalette
        static func == (a: Header, b: Header) -> Bool { a.width == b.width && a.height == b.height && a.palette.elementsEqual(b.palette, by: ==) }
        /// Without `palette:` gray tones, so that anything is visible at all
        static let standardPalette: [(UInt8, UInt8, UInt8)] = (0..<16).map { i in let v = UInt8(i * 17); return (v, v, v) }
    }

    /// `size: 720x576` and `palette: 000000, ffffff, ...` from the `.idx` header.
    static func header(_ codecPrivate: [UInt8]?) -> Header {
        var k = Header()
        for line in String(decoding: codecPrivate ?? [], as: UTF8.self).split(whereSeparator: \.isNewline) {
            let z = line.withoutBorder(" \t")
            if z.lowercased().hasPrefix("size:") {
                let parts = z.dropFirst(5).withoutBorder(" \t").lowercased().split(separator: "x")
                if parts.count == 2, let b = Int(parts[0].withoutBorder(" \t")), let h = Int(parts[1].withoutBorder(" \t")),
                   (1...8192).contains(b), (1...8192).contains(h) { (k.width, k.height) = (b, h) }
            } else if z.lowercased().hasPrefix("palette:") {
                let colors = z.dropFirst(8).split(separator: ",").compactMap { part -> (UInt8, UInt8, UInt8)? in
                    guard let v = UInt32(part.withoutBorder(" \t"), radix: 16) else { return nil }
                    return (UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF))
                }
                if colors.count == 16 { k.palette = colors }
            }
        }
        return k
    }

    static func be16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }

    /// Largest image (server session 28): 4096 per side, 2^23 pixels in total (UHD fits). Decoder and
    /// PNG hold a few bytes per pixel; a PGS object of 65535x65535 would have required 4 GB.
    static let atMostPage = 4096, atMostArea = 1 << 23

    /// VobSub at most 2^21 pixels: DVDs have 720x576, VobSub converted from Blu-rays 1920x1080.
    static let atMostAreaSPU = 1 << 21

    static func matches(_ width: Int, _ height: Int, area: Int = atMostArea) -> Bool {
        width > 0 && height > 0 && width <= atMostPage && height <= atMostPage && width * height <= area
    }

    /// At most this many command sequences per SPU (DVDs have two or three); each is read to the end.
    static let atMostEpisodes = 16

    /// SPU delay (1024/90000 s) in ns.
    static func delay(_ v: Int) -> Int64 { Int64(v) * 1024 * 100_000 / 9 }

    /// Commands of an SPU packet; `nil` if it shows no image (stop only, broken, empty area).
    /// Stop 0xFFFF means unknown (that is how ffmpeg writes subtitles without an end); the end is at the latest
    /// at the `next` packet, which replaces the display.
    static func display(_ e: Subtitle.Entry, number: Int, header: Header, next: Int64? = nil) -> Display? {
        let d = e.data
        guard d.count >= 4 else { return nil }
        let size = min(d.count, be16(d, 0))
        var o = be16(d, 2)
        guard o >= 4, o + 4 <= size else { return nil }
        var start: Int64?, stop: Int64?
        var forced = false
        var p = [0, 0, 0, 0], alpha = [0, 0, 0, 0]
        var x1 = 0, x2 = -1, y1 = 0, y2 = -1, up = 0, down = 0, hasSituation = false, hasImage = false
        var visited = Set<Int>()
        while visited.count < atMostEpisodes, visited.insert(o).inserted, o + 4 <= size {
            let time = delay(be16(d, o))
            let next = be16(d, o + 2)
            var i = o + 4
            commands: while i < size {
                let c = d[i]
                i += 1
                switch c {
                case 0x00: forced = true; start = start ?? time
                case 0x01: start = start ?? time
                case 0x02 where be16(d, o) != 0xFFFF: stop = stop ?? time
                case 0x02: break
                case 0x03:
                    guard i + 2 <= size else { break commands }
                    p = [Int(d[i + 1] & 0xF), Int(d[i + 1] >> 4), Int(d[i] & 0xF), Int(d[i] >> 4)]
                    i += 2
                case 0x04:
                    guard i + 2 <= size else { break commands }
                    alpha = [Int(d[i + 1] & 0xF), Int(d[i + 1] >> 4), Int(d[i] & 0xF), Int(d[i] >> 4)]
                    i += 2
                case 0x05:
                    guard i + 6 <= size else { break commands }
                    x1 = Int(d[i]) << 4 | Int(d[i + 1]) >> 4
                    x2 = Int(d[i + 1] & 0xF) << 8 | Int(d[i + 2])
                    y1 = Int(d[i + 3]) << 4 | Int(d[i + 4]) >> 4
                    y2 = Int(d[i + 4] & 0xF) << 8 | Int(d[i + 5])
                    hasSituation = true
                    i += 6
                case 0x06:
                    guard i + 4 <= size else { break commands }
                    up = be16(d, i)
                    down = be16(d, i + 2)
                    hasImage = true
                    i += 4
                case 0x07:
                    guard i + 2 <= size else { break commands }
                    i += be16(d, i)
                default: break commands   // 0xFF and unknown: end of the sequence
                }
            }
            if next == o { break }
            o = next
        }
        let width = x2 - x1 + 1, height = y2 - y1 + 1
        let dataEnd = be16(d, 2)
        guard hasSituation, hasImage, matches(width, height, area: atMostAreaSPU),
              up >= 4, down >= 4, up < dataEnd, down < dataEnd, alpha.contains(where: { $0 > 0 }) else { return nil }
        let colors = (0..<4).map { v in
            let (r, g, b) = header.palette[p[v]]
            return Color(r: r, g: g, b: b, a: UInt8(alpha[v] * 17))
        }
        let s = e.start + (start ?? 0)
        let end = min(stop.map { e.start + $0 } ?? e.end, next ?? .max)
        return Display(number: number, start: s, end: max(s, end), x: x1, y: y1, width: width, height: height,
                       forced: forced, colors: colors, up: up, down: down, dataEnd: dataEnd)
    }

    /// All displays of a VobSub track; `number` is the index of the packet in the track.
    static func vobsub(_ s: Subtitle.MediaTrack) -> (header: Header, show: [Display]) {
        let k = header(s.codecPrivate)
        let e = s.items
        return (k, e.indices.compactMap { display(e[$0], number: $0, header: k, next: $0 + 1 < e.count ? e[$0 + 1].start : nil) })
    }

    /// Run lengths of the two fields: codes of 1 to 4 nibbles, run `v >> 2`, color `v & 3`, run 0
    /// to the end of the line; every line starts on a byte boundary. Pixel values 0...3.
    static func pixel(_ a: Display, _ d: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: a.width * a.height)
        let end = min(d.count, a.dataEnd)
        for (field, offset) in [(0, a.up), (1, a.down)] {
            var nibble = offset * 2
            func readInto() -> Int? {
                guard nibble / 2 < end else { return nil }
                let b = d[nibble / 2]
                defer { nibble += 1 }
                return Int(nibble % 2 == 0 ? b >> 4 : b & 0xF)
            }
            var y = field
            lines: while y < a.height {
                var x = 0
                while x < a.width {
                    var v = 0, t = 1
                    while v < t && t <= 0x40 {
                        guard let n = readInto() else { break lines }
                        v = v << 4 | n
                        t <<= 2
                    }
                    let color = UInt8(v & 3)
                    let run = v < 4 ? a.width - x : min(v >> 2, a.width - x)
                    if color != 0 { for i in 0..<run { out[y * a.width + x + i] = color } }
                    x += run
                }
                if nibble % 2 == 1 { nibble += 1 }
                y += 2
            }
        }
        return out
    }

    /// PNG of a display (palette image with opacity).
    static func png(_ a: Display, _ e: Subtitle.Entry, ocr: Bool = false, border: Int = 0) -> [UInt8] {
        PNG.palette(width: a.width, height: a.height, colors: a.colors.map { ($0.r, $0.g, $0.b, $0.a) }, pixel: pixel(a, e.data), ocr: ocr, border: border)
    }

    static func isPGS(_ s: Subtitle.MediaTrack) -> Bool { s.codecID == "S_HDMV/PGS" }

    /// Schedule for `format=images` (VobSub or PGS); times in seconds.
    /// `attachment`: query for every image URL (`?angle=2`), so that the image comes from the same stream.
    static func schedule(_ s: Subtitle.MediaTrack, track: Int, base: String, attachment: String = "") -> SubtitleImages {
        func item(_ n: Int, _ start: Int64, _ end: Int64, _ x: Int, _ y: Int, _ b: Int, _ h: Int, _ forced: Bool) -> SubtitleImages.Entry {
            .init(number: n, start: seconds(start), end: seconds(end), image: "\(base)/\(n)\(attachment)", x: x, y: y, width: b, height: h,
                  forced: forced ? true : nil)
        }
        if isPGS(s) {
            let (resolution, show) = PGS.show(s, image: -1)
            return SubtitleImages(track: track, resolution: resolution, items: show.map {
                item($0.number, $0.start, $0.end, $0.x, $0.y, $0.width, $0.height, $0.forced)
            })
        }
        let (k, show) = vobsub(s)
        return SubtitleImages(track: track, resolution: Resolution(width: k.width, height: k.height), items: show.map {
            item($0.number, $0.start, $0.end, $0.x, $0.y, $0.width, $0.height, $0.forced)
        })
    }

    /// PNG of block `number`; nil if it shows no image. `ocr`: for text recognition (`PNG.textRecognition`).
    static func png(_ s: Subtitle.MediaTrack, number: Int, ocr: Bool = false, border: Int = 0) -> [UInt8]? {
        guard number >= 0, number < s.items.count else { return nil }
        if isPGS(s) {
            // Palettes and objects can come from earlier blocks: read up to the number
            let part = Subtitle.MediaTrack(codecID: s.codecID, codecPrivate: s.codecPrivate, language: s.language, items: Array(s.items[...number]))
            return PGS.show(part, image: number).show.last.flatMap { $0.number == number ? PGS.png($0, ocr: ocr, border: border) : nil }
        }
        let e = s.items[number]
        return display(e, number: number, header: header(s.codecPrivate)).map { png($0, e, ocr: ocr, border: border) }
    }

    /// ns in seconds, rounded to milliseconds.
    static func seconds(_ ns: Int64) -> Double { Double((max(0, ns) + 500_000) / 1_000_000) / 1000 }

    /// Finished PNGs (per file, size, modification time, track, number), at most 4 MB.
    actor Images: Clipboard {
        static let atMostBytes = 4 << 20
        private var items: [(key: String, png: [UInt8])] = []
        private var bytes = 0
        private var last = RequestLimit.clock()
        func png(_ key: String, _ make: () -> [UInt8]?) -> [UInt8]? {
            last = RequestLimit.clock()
            if let i = items.firstIndex(where: { $0.key == key }) {
                let e = items.remove(at: i)
                items.append(e)
                return e.png
            }
            guard let new = make() else { return nil }
            items.append((key, new))
            bytes += new.count
            while bytes > Self.atMostBytes, items.count > 1 { bytes -= items.removeFirst().png.count }
            return new
        }

        func savedStates(now: Double) -> [SavedState] {
            [SavedState(name: "subtitle_images", items: items.count, bytes: bytes + items.count * Memory.perItem,
                           limitBytes: Self.atMostBytes, idle: items.isEmpty ? nil : now - last)]
        }

        func empty(afterIdle seconds: Double, now: Double) -> Int {
            guard !items.isEmpty, now - last >= seconds else { return 0 }
            let r = bytes + items.count * Memory.perItem
            items = []
            bytes = 0
            return r
        }
    }
}
