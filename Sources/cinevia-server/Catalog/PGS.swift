import CineviaProtocol

/// PGS (Blu-ray) as images (server session 26). Each Matroska block is a display set of segments
/// (type, length 16 bit): PCS 0x16 (size, objects with position, forced, crop), WDS 0x17, PDS
/// 0x14 (palette: entry, Y, Cr, Cb, alpha), ODS 0x15 (object in parts, run lengths with 8-bit colors),
/// END 0x80. Palettes and objects remain valid until a new one replaces them (epoch); a display set with
/// objects shows them, the next display set ends the display.
enum PGS {
    struct Object: Equatable {
        var width = 0, height = 0
        var data: [UInt8] = []
    }

    struct Part: Equatable {
        /// Position on the video area
        var x: Int, y: Int
        /// Crop of the object
        var ax: Int, ay: Int, width: Int, height: Int
        var object: Object
    }

    struct Display: Equatable {
        var number: Int
        var start: Int64
        var end: Int64
        var x: Int, y: Int, width: Int, height: Int
        var forced: Bool
        var palette: [BitmapSubtitle.Color]
        var parts: [Part]
    }

    static func be16(_ d: ArraySlice<UInt8>, _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }

    /// YCbCr (limited range) to RGB; BT.709 from 720 lines up, otherwise BT.601.
    static func rgb(y: UInt8, cr: UInt8, cb: UInt8, a: UInt8, hd: Bool) -> BitmapSubtitle.Color {
        let l = 1.164 * (Double(y) - 16), u = Double(cb) - 128, v = Double(cr) - 128
        let (r, g, b) = hd ? (l + 1.793 * v, l - 0.213 * u - 0.533 * v, l + 2.112 * u)
            : (l + 1.596 * v, l - 0.392 * u - 0.813 * v, l + 2.017 * u)
        func k(_ x: Double) -> UInt8 { UInt8(max(0, min(255, x.rounded()))) }
        return .init(r: k(r), g: k(g), b: k(b), a: a)
    }

    /// All displays; `number` is the index of the block in the track. Size from the first PCS.
    /// `image`: keep palette and object data only for this number (PNG); otherwise the displays carry only
    /// position and size, so that the schedule of a track with many palettes does not hold 1 KB per display.
    static func show(_ s: Subtitle.MediaTrack, image: Int? = nil) -> (resolution: Resolution, show: [Display]) {
        var resolution: Resolution?
        var palettes: [Int: [BitmapSubtitle.Color]] = [:]
        var objects: [Int: Object] = [:]
        var r: [Display] = []
        for (n, e) in s.items.enumerated() {
            let d = e.data[...]
            var i = 0
            // Continuations of an object only in the same display set (server session 28): otherwise an
            // object would grow across many blocks, and every display before it would hold its own copy
            var started = Set<Int>()
            var pcs: (paletteId: Int, parts: [(id: Int, x: Int, y: Int, forced: Bool, excerpt: (Int, Int, Int, Int)?)])?
            while i + 3 <= d.count {
                let type = d[i], length = be16(d, i + 1)
                let a = i + 3, end = min(d.count, a + length)
                let seg = d[a..<end]
                switch type {
                case 0x16 where seg.count >= 11:
                    let b = be16(seg, a), h = be16(seg, a + 2)
                    if resolution == nil, b > 0, h > 0 { resolution = Resolution(width: b, height: h) }
                    if seg[a + 7] & 0xC0 != 0 { objects = [:]; palettes = [:] }   // epoch start or acquisition point
                    var parts: [(id: Int, x: Int, y: Int, forced: Bool, excerpt: (Int, Int, Int, Int)?)] = []
                    var j = a + 11
                    for _ in 0..<Int(seg[a + 10]) {
                        guard j + 8 <= end else { break }
                        let flags = seg[j + 3]
                        var excerpt: (Int, Int, Int, Int)?
                        if flags & 0x80 != 0, j + 16 <= end { excerpt = (be16(seg, j + 8), be16(seg, j + 10), be16(seg, j + 12), be16(seg, j + 14)) }
                        parts.append((be16(seg, j), be16(seg, j + 4), be16(seg, j + 6), flags & 0x40 != 0, excerpt))
                        j += flags & 0x80 != 0 ? 16 : 8
                    }
                    pcs = (Int(seg[a + 9]), parts)
                case 0x14 where seg.count >= 2:
                    let hd = (resolution?.height ?? 1080) >= 720
                    var p = palettes[Int(seg[a])] ?? [BitmapSubtitle.Color](repeating: .init(r: 0, g: 0, b: 0, a: 0), count: 256)
                    var j = a + 2
                    while j + 5 <= end {
                        p[Int(seg[j])] = rgb(y: seg[j + 1], cr: seg[j + 2], cb: seg[j + 3], a: seg[j + 4], hd: hd)
                        j += 5
                    }
                    palettes[Int(seg[a])] = p
                case 0x15 where seg.count >= 4:
                    let id = be16(seg, a), episode = seg[a + 3]
                    if episode & 0x80 != 0 {
                        guard seg.count >= 11 else { break }
                        let o = Object(width: be16(seg, a + 7), height: be16(seg, a + 9), data: Array(seg[(a + 11)...]))
                        guard BitmapSubtitle.matches(o.width, o.height) else { objects[id] = nil; break }
                        objects[id] = o
                        started.insert(id)
                    } else if started.contains(id) {
                        objects[id]?.data += seg[(a + 4)...]
                    }
                default: break
                }
                i = end
            }
            guard let pcs, !pcs.parts.isEmpty, let palette = palettes[pcs.paletteId] else { continue }
            let parts: [Part] = pcs.parts.compactMap { t in
                guard let o = objects[t.id], o.width > 0, o.height > 0 else { return nil }
                let (ax, ay, b, h) = t.excerpt ?? (0, 0, o.width, o.height)
                guard ax >= 0, ay >= 0, b > 0, h > 0, ax + b <= o.width, ay + h <= o.height else { return nil }
                return Part(x: t.x, y: t.y, ax: ax, ay: ay, width: b, height: h, object: o)
            }
            guard !parts.isEmpty else { continue }
            let x0 = parts.map(\.x).min()!, y0 = parts.map(\.y).min()!
            let x1 = parts.map { $0.x + $0.width }.max()!, y1 = parts.map { $0.y + $0.height }.max()!
            guard BitmapSubtitle.matches(x1 - x0, y1 - y0) else { continue }
            // End: the next block (which clears or replaces the display), otherwise the end of the block
            let end = n + 1 < s.items.count ? s.items[n + 1].start : e.end
            let withImage = image == nil || image == n
            r.append(Display(number: n, start: e.start, end: max(e.start, end), x: x0, y: y0, width: x1 - x0, height: y1 - y0,
                             forced: pcs.parts.contains(where: \.forced), palette: withImage ? palette : [],
                             parts: withImage ? parts : []))
        }
        return (resolution ?? Resolution(width: 1920, height: 1080), r)
    }

    /// Run lengths of an object: byte != 0 one pixel; 0, then 0 end of line, 00LLLLLL L times 0,
    /// 01LLLLLL LLLLLLLL L times 0, 10LLLLLL C L times C, 11LLLLLL LLLLLLLL C L times C.
    static func pixel(_ o: Object) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: o.width * o.height)
        let d = o.data
        var i = 0, x = 0, y = 0
        func set(_ color: UInt8, _ n: Int) {
            guard y < o.height else { return }
            let run = min(n, o.width - x)
            if color != 0, run > 0 { for k in 0..<run { out[y * o.width + x + k] = color } }
            x += max(0, run)
        }
        while i < d.count, y < o.height {
            let b = d[i]; i += 1
            if b != 0 { set(b, 1); continue }
            guard i < d.count else { break }
            let f = d[i]; i += 1
            if f == 0 { x = 0; y += 1; continue }
            var n = Int(f & 0x3F)
            if f & 0x40 != 0 { guard i < d.count else { break }; n = n << 8 | Int(d[i]); i += 1 }
            var color: UInt8 = 0
            if f & 0x80 != 0 { guard i < d.count else { break }; color = d[i]; i += 1 }
            set(color, n)
        }
        return out
    }

    /// PNG of the display: all parts into their rectangle; between the parts a transparent entry of the
    /// palette. The palette is trimmed to the entries used.
    static func png(_ a: Display, ocr: Bool = false, border: Int = 0) -> [UInt8] {
        var palette = a.palette
        let empty = palette.firstIndex { $0.a == 0 } ?? 255
        palette[empty].a = 0
        var image = [UInt8](repeating: UInt8(empty), count: a.width * a.height)
        for t in a.parts {
            let p = pixel(t.object)
            for zy in 0..<t.height {
                let source = (t.ay + zy) * t.object.width + t.ax, target = (t.y - a.y + zy) * a.width + t.x - a.x
                for zx in 0..<t.width { image[target + zx] = p[source + zx] }
            }
        }
        let highest = Int(image.max() ?? 0)
        return PNG.palette(width: a.width, height: a.height, colors: palette[0...highest].map { ($0.r, $0.g, $0.b, $0.a) }, pixel: image, ocr: ocr, border: border)
    }
}
