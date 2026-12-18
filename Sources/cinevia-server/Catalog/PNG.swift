/// PNG without zlib (server session 26, bitmap subtitles): palette image (color type 3, 8 bit) with `tRNS` for
/// transparency. Compressed with Deflate in fixed Huffman codes (RFC 1951 3.2.6) and a simple
/// LZ77 search over a hash chain: subtitle images are almost entirely transparent and consist of long
/// runs, that is enough for them (a 720x576 image with one line of text under 10 KB).
enum PNG {
    /// Largest border for `textRecognition` (pixels per side).
    static let atMostBorder = 64

    /// `pixel`: one index into `colors` (RGBA) per pixel, row by row. `ocr`: for text recognition (`textRecognition`),
    /// `border` only there.
    static func palette(width: Int, height: Int, colors: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)], pixel: [UInt8], ocr: Bool = false,
                        border: Int = 0) -> [UInt8] {
        if ocr {
            let t = textRecognition(width: width, height: height, colors: colors, pixel: pixel, border: border)
            return palette(width: t.width, height: t.height, colors: t.colors, pixel: t.pixel)
        }
        precondition(pixel.count == width * height && !colors.isEmpty && colors.count <= 256)
        var raw: [UInt8] = []
        raw.reserveCapacity((width + 1) * height)
        for y in 0..<height {
            raw.append(0)   // filter: none
            raw += pixel[y * width..<(y + 1) * width]
        }
        var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        out += chunk("IHDR", be32(UInt32(width)) + be32(UInt32(height)) + [8, 3, 0, 0, 0])
        out += chunk("PLTE", colors.flatMap { [$0.r, $0.g, $0.b] })
        out += chunk("tRNS", colors.map(\.a))
        out += chunk("IDAT", zlib(raw))
        out += chunk("IEND", [])
        return out
    }

    /// For text recognition in the converter (`recognize_subtitles`, server session 46, `?rendering=ocr`): dark text on
    /// a white, opaque background at double size. Subtitles are light text with a dark outline on transparency;
    /// tesseract reads dark text on white much better and needs characters about 30 pixels high (DVD:
    /// 15 to 25). Per color: brightness times opacity, inverted; the outline (dark) and the transparency become white.
    /// Only the palette and the size change, no decoding beyond what the PNGs need anyway.
    /// `border` (server session 51, `?border=`): this many white pixels per side around the double-size image. Images from
    /// Blu-rays are cropped to the text; tesseract lost characters that touch the edge ("here" instead of "Where",
    /// the period at the end of the line). The border uses the first white in the palette, otherwise an appended one, with a full palette
    /// the brightest color.
    static func textRecognition(width: Int, height: Int, colors: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)], pixel: [UInt8], border: Int = 0)
        -> (width: Int, height: Int, colors: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)], pixel: [UInt8]) {
        var gray = colors.map { f -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) in
            let bright = (299 * Int(f.r) + 587 * Int(f.g) + 114 * Int(f.b)) / 1000 * Int(f.a) / 255
            let g = UInt8(255 - min(255, bright))
            return (g, g, g, 255)
        }
        let r = max(0, min(border, atMostBorder))
        var white = UInt8(0)
        if r > 0 {
            if let w = gray.firstIndex(where: { $0.r == 255 }) {
                white = UInt8(w)
            } else if gray.count < 256 {
                white = UInt8(gray.count)
                gray.append((255, 255, 255, 255))
            } else {
                white = UInt8(gray.indices.max { gray[$0].r < gray[$1].r }!)
            }
        }
        let b2 = width * 2 + 2 * r, h2 = height * 2 + 2 * r
        var new = [UInt8](repeating: white, count: b2 * h2)
        for y in 0..<height {
            for x in 0..<width {
                let p = pixel[y * width + x], z = (2 * y + r) * b2 + 2 * x + r
                new[z] = p; new[z + 1] = p
                new[z + b2] = p; new[z + b2 + 1] = p
            }
        }
        return (b2, h2, gray, new)
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    static func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
        let t = Array(type.utf8)
        return be32(UInt32(data.count)) + t + data + be32(crc32(t + data))
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    static func adler32(_ d: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for x in d { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        return b << 16 | a
    }

    /// zlib stream (RFC 1950): header, Deflate, Adler-32.
    static func zlib(_ d: [UInt8]) -> [UInt8] { [0x78, 0x01] + deflate(d) + be32(adler32(d)) }

    // MARK: Deflate with fixed codes

    private struct Bits {
        var out: [UInt8] = []
        var buffer: UInt32 = 0
        var count: UInt32 = 0
        /// `n` bits of `value`, lowest first (extra bits, header).
        mutating func writeFile(_ value: UInt32, _ n: UInt32) {
            buffer |= value << count
            count += n
            while count >= 8 { out.append(UInt8(buffer & 0xFF)); buffer >>= 8; count -= 8 }
        }
        /// Huffman code: highest bit first.
        mutating func code(_ c: UInt32, _ n: UInt32) {
            var r: UInt32 = 0
            for i in 0..<n where c & (1 << i) != 0 { r |= 1 << (n - 1 - i) }
            writeFile(r, n)
        }
        mutating func done() -> [UInt8] {
            if count > 0 { out.append(UInt8(buffer & 0xFF)) }
            return out
        }
    }

    private static func literal(_ b: inout Bits, _ x: Int) {
        switch x {
        case 0...143: b.code(UInt32(0x30 + x), 8)
        case 144...255: b.code(UInt32(0x190 + x - 144), 9)
        case 256...279: b.code(UInt32(x - 256), 7)
        default: b.code(UInt32(0xC0 + x - 280), 8)
        }
    }

    private static let lengthBase: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra: [UInt32] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073,
                                              4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra: [UInt32] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    private static func hit(_ b: inout Bits, length: Int, distance: Int) {
        var i = lengthBase.count - 1
        while lengthBase[i] > length { i -= 1 }
        literal(&b, 257 + i)
        b.writeFile(UInt32(length - lengthBase[i]), lengthExtra[i])
        var j = distanceBase.count - 1
        while distanceBase[j] > distance { j -= 1 }
        b.code(UInt32(j), 5)
        b.writeFile(UInt32(distance - distanceBase[j]), distanceExtra[j])
    }

    /// One block with fixed codes; LZ77 greedy over a hash chain (window 32 KB, at most 32
    /// candidates per position). The chain is a ring over the window as in zlib: memory stays
    /// fixed (two times 32 K entries), even for a 4096x2048 image (server session 28).
    static func deflate(_ d: [UInt8]) -> [UInt8] {
        var b = Bits()
        b.writeFile(1, 1)   // last block
        b.writeFile(1, 2)   // fixed codes
        let n = d.count
        let window = 1 << 15
        var header = [Int](repeating: -1, count: 1 << 15)
        var chain = [Int](repeating: -1, count: window)
        func hash(_ i: Int) -> Int { (Int(d[i]) << 10 ^ Int(d[i + 1]) << 5 ^ Int(d[i + 2])) & 0x7FFF }
        func remember(_ i: Int) {
            guard i + 2 < n else { return }
            let h = hash(i)
            chain[i & (window - 1)] = header[h]
            header[h] = i
        }
        var i = 0
        while i < n {
            var bestLength = 0, bestDistance = 0
            if i + 2 < n {
                var k = header[hash(i)], attempts = 0
                let limit = min(258, n - i)
                // k < i: an overwritten ring entry never points past the position
                while k >= 0, k < i, i - k <= 32768, attempts < 32 {
                    if d[k + bestLength < n ? k + bestLength : k] == d[i + bestLength < n ? i + bestLength : i] {
                        var l = 0
                        while l < limit, d[k + l] == d[i + l] { l += 1 }
                        if l > bestLength { bestLength = l; bestDistance = i - k; if l == limit { break } }
                    }
                    k = chain[k & (window - 1)]
                    attempts += 1
                }
            }
            if bestLength >= 3 {
                hit(&b, length: bestLength, distance: bestDistance)
                for j in i..<i + bestLength { remember(j) }
                i += bestLength
            } else {
                literal(&b, Int(d[i]))
                remember(i)
                i += 1
            }
        }
        literal(&b, 256)
        return b.done()
    }
}
