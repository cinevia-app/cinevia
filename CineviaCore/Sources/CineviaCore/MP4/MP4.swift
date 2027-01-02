/// Header of an MP4, MOV or M4V file (ISO/IEC 14496-12): tracks, codecs, language, resolution,
/// frame rate, color and Dolby Vision from `moov`. Reads only the top-level boxes up to `moov`
/// and then `moov` itself; sample data (`mdat`) is never read. Without Foundation.
public struct MP4Header: Sendable, Equatable {
    /// `ftyp`: major brand, e.g. `isom`, `mp42`, `qt  `.
    public var marker: String?
    /// Seconds according to `mvhd` (nil for fragments without a duration).
    public var duration: Double?
    public var tracks: [MP4Track] = []
    /// Chapters as a text track (`chap` reference); only counted.
    public var chapters = 0
}

public struct MP4Track: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case video, audio, subtitles, other(String) }

    /// `tkhd` track_ID.
    public var number: UInt32 = 0
    /// `tkhd` width/height (16.16): display size in square pixels, 0 = unknown.
    public var displayWidth = 0
    public var displayHeight = 0
    public var kind: Kind = .other("")
    /// Four-character code of the first entry in `stsd`, e.g. `hvc1`, `avc1`, `mp4a`, `ec-3`.
    public var format = ""
    /// ISO 639-2/T from `mdhd` (the undetermined code is kept as is).
    public var language = "und"   // language-check: german-data (ISO 639 "und" = undetermined)
    public var timeScale: UInt32 = 0
    public var duration: UInt64 = 0
    /// Number of samples according to `stts` and their total duration in `timeScale`.
    public var samples: UInt64 = 0
    public var samplesDuration: UInt64 = 0
    public var active = true
    public var video: Video?
    public var audio: Audio?

    public struct Video: Sendable, Equatable {
        public var width = 0
        public var height = 0
        /// `general_profile_idc` (HEVC) or `profile_idc` (H.264).
        public var profile: Int?
        /// `colr` nclx/nclc.
        public var primaryColors: Int?
        public var transfer: Int?
        public var matrix: Int?
        /// Dolby Vision profile from `dvcC`/`dvvC`/`dvwC`.
        public var doviProfile: Int?
        public var mastering = false
    }

    public struct Audio: Sendable, Equatable {
        public var channels = 0
        public var sampleRate: Double = 0
        /// For `mp4a`: objectTypeIndication from `esds` (0x40 AAC, 0x6B MP3, 0xA5 AC-3, 0xA6 E-AC-3).
        public var objectType: Int?
    }

    /// Frames per second from `stts`: number of frames divided by total duration. With time scales that
    /// do not evenly divide the frame duration (16000 at 23.976), individual durations vary; the mean
    /// is correct. Close to a common rate (0.1 %) it is rounded to that rate.
    public var frameRate: Double? {
        guard kind == .video, timeScale > 0, samples > 0, samplesDuration > 0 else { return nil }
        let r = Double(samples) * Double(timeScale) / Double(samplesDuration)
        for n in [24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 48000.0 / 1001, 48, 50, 60000.0 / 1001, 60, 100, 120000.0 / 1001, 120]
        where abs(r - n) / n < 0.001 {
            return (n * 1000).rounded() / 1000
        }
        return (r * 1000).rounded() / 1000
    }
}

public enum MP4Error: Error, Equatable, CustomStringConvertible {
    case noMP4
    case withoutMoov
    case broken(String)

    public var description: String {
        switch self {
        case .noMP4: "not an MP4 (no ftyp/moov at the start)"
        case .withoutMoov: "no moov (file incomplete?)"
        case let .broken(w): "MP4 broken: \(w)"
        }
    }
}

public enum MP4 {
    /// Largest `moov` that is read (long features with many samples: a few MB).
    static let atMostMoov: UInt64 = 128 * 1024 * 1024

    public static func header(_ q: any RangeReader) async throws -> MP4Header {
        var k = MP4Header()
        var pos: UInt64 = 0
        var earliest = true
        while pos + 8 <= q.size {
            let h = try await q.readInto(fromPoint: pos, atMost: 16)
            guard h.count >= 8 else { break }
            let type = String(decoding: h[4..<8], as: UTF8.self)
            var size = UInt64(be32(h, 0))
            var header: UInt64 = 8
            if size == 1 {
                guard h.count >= 16 else { throw MP4Error.broken("64-bit size truncated") }
                size = be64(h, 8); header = 16
            } else if size == 0 {
                size = q.size - pos
            }
            if earliest {
                guard ["ftyp", "moov", "free", "skip", "wide", "mdat", "pnot", "uuid"].contains(type), size >= header else { throw MP4Error.noMP4 }
                earliest = false
            }
            // Comparisons without pos + size: a 64-bit size near 2^64 would otherwise overflow (FuzzTests)
            guard size >= header, size <= q.size - pos || type == "mdat" else { throw MP4Error.broken("box \(type) too large") }
            // mdat beyond the end of the file (truncated file): nothing can follow it
            if size > q.size - pos { break }
            switch type {
            case "ftyp":
                let f = try await q.readInto(fromPoint: pos + header, atMost: 4)
                if f.count == 4 { k.marker = String(decoding: f, as: UTF8.self) }
            case "moov":
                guard size - header <= atMostMoov else { throw MP4Error.broken("moov larger than \(atMostMoov) bytes") }
                let m = try await q.readInto((pos + header)..<(pos + size))
                try moov(m[...], &k)
                return k
            default: break
            }
            pos += size
        }
        throw earliest ? MP4Error.noMP4 : MP4Error.withoutMoov
    }

    // MARK: Boxes

    /// Children of a box: (type, content without header).
    static func children(_ b: ArraySlice<UInt8>) throws -> [(String, ArraySlice<UInt8>)] {
        var r: [(String, ArraySlice<UInt8>)] = []
        var i = b.startIndex
        while i + 8 <= b.endIndex {
            var size = Int(be32(b, i))
            let type = String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self)
            var header = 8
            if size == 1 {
                guard i + 16 <= b.endIndex else { throw MP4Error.broken("\(type): 64-bit size truncated") }
                let g = be64(b, i + 8)
                guard g <= UInt64(Int.max) else { throw MP4Error.broken("\(type) too large") }
                size = Int(g); header = 16
            } else if size == 0 {
                size = b.endIndex - i
            }
            guard size >= header, size <= b.endIndex - i else { throw MP4Error.broken("\(type) past the end") }
            r.append((type, b[(i + header)..<(i + size)]))
            i += size
        }
        return r
    }

    static func moov(_ m: ArraySlice<UInt8>, _ k: inout MP4Header) throws {
        var chapterTracks: Set<UInt32> = []
        for (type, content) in try children(m) {
            switch type {
            case "mvhd":
                guard let v = content.first else { continue }
                let (scale, duration): (UInt32, UInt64) = v == 1
                    ? (content.count >= 32 ? be32(content, content.startIndex + 20) : 0, content.count >= 32 ? be64(content, content.startIndex + 24) : 0)
                    : (content.count >= 20 ? be32(content, content.startIndex + 12) : 0, content.count >= 20 ? UInt64(be32(content, content.startIndex + 16)) : 0)
                if scale > 0, duration > 0, duration != UInt64(UInt32.max), duration != UInt64.max {
                    k.duration = (Double(duration) / Double(scale) * 1000).rounded() / 1000
                }
            case "trak":
                let (s, chapters) = try trak(content)
                k.tracks.append(s)
                chapterTracks.formUnion(chapters)
            default: break
            }
        }
        // Chapter tracks (QuickTime `chap`) are text tracks, not subtitles.
        if !chapterTracks.isEmpty {
            for i in k.tracks.indices where chapterTracks.contains(k.tracks[i].number) {
                k.chapters = Int(k.tracks[i].samples)
                k.tracks[i].kind = .other("chapters")
            }
        }
    }

    static func trak(_ t: ArraySlice<UInt8>) throws -> (MP4Track, Set<UInt32>) {
        var s = MP4Track()
        var chapters: Set<UInt32> = []
        for (type, content) in try children(t) {
            switch type {
            case "tkhd":
                guard let v = content.first, content.count >= 4 else { continue }
                s.active = content[content.startIndex + 3] & 1 != 0
                let fromPoint = content.startIndex + (v == 1 ? 20 : 12)
                if fromPoint + 4 <= content.endIndex { s.number = be32(content, fromPoint) }
                // width and height are at the end (v0: 84 bytes, v1: 96 bytes)
                if content.count >= (v == 1 ? 96 : 84) {
                    s.displayWidth = Int(be32(content, content.endIndex - 8) >> 16)
                    s.displayHeight = Int(be32(content, content.endIndex - 4) >> 16)
                }
            case "tref":
                for (kind, ids) in try children(content) where kind == "chap" {
                    var i = ids.startIndex
                    while i + 4 <= ids.endIndex { chapters.insert(be32(ids, i)); i += 4 }
                }
            case "mdia":
                try mdia(content, &s)
            default: break
            }
        }
        return (s, chapters)
    }

    static func mdia(_ m: ArraySlice<UInt8>, _ s: inout MP4Track) throws {
        for (type, content) in try children(m) {
            switch type {
            case "mdhd":
                guard let v = content.first else { continue }
                let b = content.startIndex
                if v == 1, content.count >= 34 {
                    s.timeScale = be32(content, b + 20); s.duration = be64(content, b + 24); s.language = language(be16(content, b + 32))
                } else if content.count >= 22 {
                    s.timeScale = be32(content, b + 12); s.duration = UInt64(be32(content, b + 16)); s.language = language(be16(content, b + 20))
                }
            case "hdlr":
                guard content.count >= 12 else { continue }
                let h = String(decoding: content[(content.startIndex + 8)..<(content.startIndex + 12)], as: UTF8.self)
                s.kind = switch h {
                case "vide": .video
                case "soun": .audio
                case "sbtl", "subt", "text", "clcp": .subtitles
                default: .other(h)
                }
            case "minf":
                for (t2, i2) in try children(content) where t2 == "stbl" {
                    for (t3, i3) in try children(i2) {
                        if t3 == "stsd" { try stsd(i3, &s) }
                        if t3 == "stts" { stts(i3, &s) }
                    }
                }
            default: break
            }
        }
    }

    /// Mac language codes (QuickTime, values below 0x400) as ISO 639-2/T, in code order.
    static let macLanguages = ["eng", "fra", "deu", "ita", "nld", "swe", "spa", "dan", "por", "nor", "heb", "jpn", "ara", "fin",
                              "ell", "isl", "mlt", "tur", "hrv", "zho", "urd", "hin", "tha", "kor", "lit", "pol", "hun", "est",
                              "lav", "sme", "fao", "fas", "rus", "zho", "nld", "gle", "sqi", "ron", "ces", "slk", "slv", "yid",
                              "srp", "mkd", "bul", "ukr", "bel"]

    /// Packed language from `mdhd`: three 5-bit characters (+0x60), for MOV also a Mac code.
    static func language(_ c: UInt16) -> String {
        if c == 0x7FFF { return "und" }   // language-check: german-data
        if c < 0x400 { return Int(c) < macLanguages.count ? macLanguages[Int(c)] : "und" }   // language-check: german-data
        let z = [(c >> 10) & 0x1F, (c >> 5) & 0x1F, c & 0x1F].map { UInt8($0 + 0x60) }
        guard z.allSatisfy({ (0x61...0x7A).contains($0) }) else { return "und" }   // language-check: german-data
        return String(decoding: z, as: UTF8.self)
    }

    static func stts(_ b: ArraySlice<UInt8>, _ s: inout MP4Track) {
        guard b.count >= 8 else { return }
        let n = Int(be32(b, b.startIndex + 4))
        var i = b.startIndex + 8
        for _ in 0..<n {
            guard i + 8 <= b.endIndex else { break }
            let count = UInt64(be32(b, i)), duration = be32(b, i + 4)
            s.samples += count
            s.samplesDuration += count * UInt64(duration)
            i += 8
        }
    }

    static func stsd(_ b: ArraySlice<UInt8>, _ s: inout MP4Track) throws {
        guard b.count >= 16 else { return }
        let items = try children(b[(b.startIndex + 8)...])
        guard let (format, e) = items.first else { return }
        s.format = format
        let a = e.startIndex
        switch s.kind {
        case .video:
            // SampleEntry (8) + VisualSampleEntry (70), then children.
            guard e.count >= 78 else { return }
            var v = MP4Track.Video(width: Int(be16(e, a + 24)), height: Int(be16(e, a + 26)))
            for (t, i) in (try? children(e[(a + 78)...])) ?? [] {
                switch t {
                case "hvcC" where i.count >= 2: v.profile = Int(i[i.startIndex + 1] & 0x1F)
                case "avcC" where i.count >= 2: v.profile = Int(i[i.startIndex + 1])
                case "colr" where i.count >= 10:
                    let kind = String(decoding: i[i.startIndex..<(i.startIndex + 4)], as: UTF8.self)
                    if kind == "nclx" || kind == "nclc" {
                        v.primaryColors = Int(be16(i, i.startIndex + 4)); v.transfer = Int(be16(i, i.startIndex + 6)); v.matrix = Int(be16(i, i.startIndex + 8))
                    }
                case "dvcC", "dvvC", "dvwC":
                    // dv_version_major, dv_version_minor, then 7-bit profile
                    if i.count >= 3 { v.doviProfile = Int(i[i.startIndex + 2] >> 1) }
                case "mdcv", "SmDm": v.mastering = true
                default: break
                }
            }
            s.video = v
        case .audio:
            // SampleEntry (8) + AudioSampleEntry: version (QuickTime 0/1/2), ..., channels, bits, ..., rate 16.16
            guard e.count >= 28 else { return }
            let version = be16(e, a + 8)
            var au = MP4Track.Audio(channels: Int(be16(e, a + 16)), sampleRate: Double(be32(e, a + 24) >> 16))
            var childrenFrom = a + 28
            if version == 1 { childrenFrom += 16 }
            if version == 2, e.count >= 64 {
                childrenFrom += 36
                // Rate as Float64 and channels as UInt32 in the v2 description
                let rate = Double(bitPattern: be64(e, a + 32))
                if rate >= 1, rate <= 10_000_000 { au.sampleRate = rate }
                au.channels = Int(be32(e, a + 40))
            }
            if childrenFrom <= e.endIndex {
                for (t, i) in (try? children(e[childrenFrom...])) ?? [] {
                    if t == "esds" { au.objectType = esdsObjectType(i) }
                    if t == "wave" {
                        for (t2, i2) in (try? children(i)) ?? [] where t2 == "esds" { au.objectType = esdsObjectType(i2) }
                    }
                }
            }
            s.audio = au
        default: break
        }
    }

    /// objectTypeIndication in the DecoderConfigDescriptor (tag 4) of the ES_Descriptor (tag 3).
    static func esdsObjectType(_ b: ArraySlice<UInt8>) -> Int? {
        var i = b.startIndex + 4   // Version and flags
        func length() -> Int? {
            var n = 0
            for _ in 0..<4 {
                guard i < b.endIndex else { return nil }
                let x = b[i]; i += 1
                n = n << 7 | Int(x & 0x7F)
                if x & 0x80 == 0 { return n }
            }
            return n
        }
        guard i < b.endIndex, b[i] == 3 else { return nil }
        i += 1
        guard length() != nil, i + 3 <= b.endIndex else { return nil }
        let flags = b[i + 2]
        i += 3
        if flags & 0x80 != 0 { i += 2 }
        if flags & 0x40 != 0 { guard i < b.endIndex else { return nil }; i += 1 + Int(b[i]) }
        if flags & 0x20 != 0 { i += 2 }
        guard i < b.endIndex, b[i] == 4 else { return nil }
        i += 1
        guard length() != nil, i < b.endIndex else { return nil }
        return Int(b[i])
    }

}

// MARK: Numbers (big-endian, absolute indices; out of range = 0 so broken boxes do not crash)

@inline(__always) private func be16<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt16 where C.Element == UInt8, C.Index == Int {
    guard i >= b.startIndex, i + 2 <= b.endIndex else { return 0 }
    return UInt16(b[i]) << 8 | UInt16(b[i + 1])
}

@inline(__always) private func be32<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt32 where C.Element == UInt8, C.Index == Int {
    UInt32(be16(b, i)) << 16 | UInt32(be16(b, i + 2))
}

@inline(__always) private func be64<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt64 where C.Element == UInt8, C.Index == Int {
    UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4))
}
