/// Width and height of an image from its header (JPEG, PNG, WebP), without decoding it. The server
/// uses it to ask whether an image from Wikidata (P18) is landscape and works as a backdrop; the
/// check (S51), whether a delivered image matches its Content-Type.
public enum ImageDimensions {
    /// Media type from the first bytes: `image/jpeg`, `image/png`, `image/webp`; otherwise nil.
    public static func type(_ b: [UInt8]) -> String? {
        if b.count >= 8, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return "image/png" }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "image/jpeg" }
        if b.count >= 12, Array(b[0..<4]) == Array("RIFF".utf8), Array(b[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
        return nil
    }

    public static func dimensions(_ b: [UInt8]) -> (width: Int, height: Int)? {
        if b.count >= 24, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return png(b) }
        if b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 { return jpeg(b) }
        if b.count >= 30, Array(b[0..<4]) == Array("RIFF".utf8), Array(b[8..<12]) == Array("WEBP".utf8) { return webp(b) }
        return nil
    }

    /// Landscape: clearly wider than tall (at least 4:3), so nearly square images do not count.
    public static func landscape(_ b: [UInt8]) -> Bool {
        guard let m = dimensions(b), m.height > 0 else { return false }
        return m.width * 3 >= m.height * 4
    }

    /// Portrait: taller than wide (poster; S51 and the lookup use the same rule).
    public static func portrait(_ b: [UInt8]) -> Bool {
        guard let m = dimensions(b) else { return false }
        return m.height > m.width
    }

    private static func be16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
    private static func be32(_ b: [UInt8], _ i: Int) -> Int { be16(b, i) << 16 | be16(b, i + 2) }
    private static func le16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    private static func le24(_ b: [UInt8], _ i: Int) -> Int { le16(b, i) | Int(b[i + 2]) << 16 }

    /// IHDR comes right after the signature.
    private static func png(_ b: [UInt8]) -> (Int, Int)? {
        guard Array(b[12..<16]) == Array("IHDR".utf8) else { return nil }
        return (be32(b, 16), be32(b, 20))
    }

    /// Markers up to the first SOF (C0 to CF except C4 DHT, C8 JPG, CC DAC).
    private static func jpeg(_ b: [UInt8]) -> (Int, Int)? {
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { return nil }
            let m = b[i + 1]
            if m == 0xFF { i += 1; continue }
            if m == 0xD8 || m == 0x01 || (0xD0...0xD7).contains(m) { i += 2; continue }
            if m == 0xD9 || m == 0xDA { return nil }
            let length = be16(b, i + 2)
            if (0xC0...0xCF).contains(m), m != 0xC4, m != 0xC8, m != 0xCC {
                return (be16(b, i + 7), be16(b, i + 5))
            }
            guard length >= 2 else { return nil }
            i += 2 + length
        }
        return nil
    }

    /// VP8 (lossy), VP8L (lossless), VP8X (extended).
    private static func webp(_ b: [UInt8]) -> (Int, Int)? {
        let part = String(decoding: b[12..<16], as: UTF8.self)
        switch part {
        case "VP8 ":
            guard b.count >= 30, b[23] == 0x9D, b[24] == 0x01, b[25] == 0x2A else { return nil }
            return (le16(b, 26) & 0x3FFF, le16(b, 28) & 0x3FFF)
        case "VP8L":
            guard b.count >= 25, b[20] == 0x2F else { return nil }
            let v = Int(b[21]) | Int(b[22]) << 8 | Int(b[23]) << 16 | Int(b[24]) << 24
            return ((v & 0x3FFF) + 1, ((v >> 14) & 0x3FFF) + 1)
        case "VP8X":
            return (le24(b, 24) + 1, le24(b, 27) + 1)
        default:
            return nil
        }
    }
}
