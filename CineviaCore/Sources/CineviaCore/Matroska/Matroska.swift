/// Header of a Matroska or WebM file: info, tracks, color information, chapters, duration. Reads only the
/// level-1 elements before the first cluster and, via the SeekHead, Info/Tracks/Chapters behind it;
/// clusters, cues, tags and attachments stay unread (RFC 9559).
public struct MatroskaHeader: Sendable, Equatable {
    public var docType: String
    public var title: String?
    public var muxingApp: String?
    public var writingApp: String?
    /// Nanoseconds per time unit (default 1,000,000 = 1 ms).
    public var timestampScale: UInt64 = 1_000_000
    public var duration: Nanoseconds?
    public var tracks: [MatroskaTrack] = []
    /// Chapters of the default edition (otherwise the first), flat, without hidden and disabled ones.
    public var chapters: [Chapter] = []
    /// Number of editions (several: e.g. theatrical cut and extended in one file).
    public var editions = 0
}

public struct MatroskaTrack: Sendable, Equatable {
    public init() {}
    public enum Kind: Sendable, Equatable { case video, audio, subtitles, other(UInt64) }
    /// `zlib` (ContentCompAlgo 0), `header`: each block lacks these bytes at the front (Algo 3), `other`: bzip2,
    /// lzo1x or encryption (100 + Type), not readable.
    public enum Compression: Sendable, Equatable { case zlib, header([UInt8]), other(UInt64) }

    public var number: UInt64 = 0
    public var uid: UInt64 = 0
    public var kind: Kind = .other(0)
    public var codecID = ""
    public var codecPrivate: [UInt8]?
    /// ContentEncoding of the blocks (mkvmerge compresses VobSub with zlib, some tracks with
    /// header stripping); `nil` if absent or encrypted.
    public var compression: Compression?
    public var name: String?
    /// ISO 639-2 (`Language`), default per specification "eng".
    public var language = "eng"
    public var languageBCP47: String?
    public var active = true
    public var standard = true
    public var forced = false
    /// `DefaultDuration` in nanoseconds (for video the frame duration).
    public var frameDuration: Nanoseconds?
    public var video: Video?
    public var audio: Audio?
    /// BlockAdditionMapping: type (e.g. 'dvcC' for Dolby Vision) and extra data.
    public var additions: [Addition] = []

    public struct Video: Sendable, Equatable {
        public init() {}
        public var width = 0
        public var height = 0
        public var displayWidth: Int?
        public var displayHeight: Int?
        /// `DisplayUnit`: 0 pixels (default), 1 cm, 2 inches, 3 aspect ratio.
        public var displayUnit: UInt64 = 0
        /// `FlagInterlaced`: 0 unknown, 1 interlaced, 2 progressive.
        public var interlaced: UInt64 = 0
        public var color: Color?
    }

    public struct Audio: Sendable, Equatable {
        public init() {}
        public var sampleRate: Double = 8000
        public var channels = 1
        public var bitDepth: Int?
    }

    public struct Addition: Sendable, Equatable {
        public var type: UInt64?
        public var value: UInt64?
        public var data: [UInt8]?
    }

    /// Frames per second from `DefaultDuration`, to three decimals (23.976, 59.94).
    public var frameRate: Double? {
        guard let d = frameDuration, d > 0 else { return nil }
        return (1_000_000_000 / Double(d) * 1000).rounded() / 1000
    }
}

/// Color information per ISO/IEC 23091-2 (as in the VUI of H.264/HEVC). From `Colour` in the container,
/// otherwise from the VUI of the HEVC SPS in CodecPrivate.
public struct Color: Sendable, Equatable {
    public var matrix: UInt64?
    public var bitsPerChannel: UInt64?
    /// 1 limited (TV), 2 full
    public var range: UInt64?
    /// 1 BT.709, 16 PQ (SMPTE ST 2084), 18 HLG
    public var transfer: UInt64?
    /// 1 BT.709, 9 BT.2020
    public var primaryColors: UInt64?
    public var maxCLL: UInt64?
    public var maxCase: UInt64?
    public var mastering = false
    /// Where the information comes from.
    public var fromBitstream = false

    public init(matrix: UInt64? = nil, bitsPerChannel: UInt64? = nil, range: UInt64? = nil, transfer: UInt64? = nil,
                primaryColors: UInt64? = nil, maxCLL: UInt64? = nil, maxCase: UInt64? = nil, mastering: Bool = false,
                fromBitstream: Bool = false) {
        self.matrix = matrix; self.bitsPerChannel = bitsPerChannel; self.range = range; self.transfer = transfer
        self.primaryColors = primaryColors; self.maxCLL = maxCLL; self.maxCase = maxCase; self.mastering = mastering
        self.fromBitstream = fromBitstream
    }
}

public enum Matroska {
    /// Largest element that is loaded in full (Tracks with large CodecPrivate, many chapters).
    static let atMostElement: UInt64 = 16 << 20
    /// All blocks of a track together (`trackBlocks`, subtitles; server session 28): a PGS track of a
    /// Blu-ray has 20 to 40 MB; the core does not load more than that into memory.
    public static let atMostTrack: UInt64 = 96 << 20
    /// At most this many blocks per track (a feature has a few thousand subtitles).
    public static let atMostBlocks = 500_000
    /// Stripped header (ContentCompAlgo 3): mkvmerge strips a few bytes; more counts as unknown.
    static let atMostHeader = 256

    enum ID {
        static let ebml: UInt32 = 0x1A45DFA3, docType: UInt32 = 0x4282
        static let segment: UInt32 = 0x18538067, seekHead: UInt32 = 0x114D9B74, info: UInt32 = 0x1549A966
        static let tracks: UInt32 = 0x1654AE6B, chapters: UInt32 = 0x1043A770, cluster: UInt32 = 0x1F43B675
        static let seek: UInt32 = 0x4DBB, seekID: UInt32 = 0x53AB, seekPosition: UInt32 = 0x53AC
        static let timestampScale: UInt32 = 0x2AD7B1, duration: UInt32 = 0x4489, title: UInt32 = 0x7BA9
        static let muxingApp: UInt32 = 0x4D80, writingApp: UInt32 = 0x5741
        static let trackEntry: UInt32 = 0xAE, trackNumber: UInt32 = 0xD7, trackUID: UInt32 = 0x73C5
        static let trackType: UInt32 = 0x83, flagEnabled: UInt32 = 0xB9, flagDefault: UInt32 = 0x88
        static let flagForced: UInt32 = 0x55AA, defaultDuration: UInt32 = 0x23E383, name: UInt32 = 0x536E
        static let language: UInt32 = 0x22B59C, languageBCP47: UInt32 = 0x22B59D, codecID: UInt32 = 0x86
        static let codecPrivate: UInt32 = 0x63A2
        static let contentEncodings: UInt32 = 0x6D80, contentEncoding: UInt32 = 0x6240, contentEncodingScope: UInt32 = 0x5032
        static let contentEncodingType: UInt32 = 0x5033, contentCompression: UInt32 = 0x5034
        static let contentCompAlgo: UInt32 = 0x4254, contentCompSettings: UInt32 = 0x4255
        static let blockAdditionMapping: UInt32 = 0x41E4, blockAddIDValue: UInt32 = 0x41F0
        static let blockAddIDType: UInt32 = 0x41E7, blockAddIDExtraData: UInt32 = 0x41ED
        static let video: UInt32 = 0xE0, pixelWidth: UInt32 = 0xB0, pixelHeight: UInt32 = 0xBA
        static let displayWidth: UInt32 = 0x54B0, displayHeight: UInt32 = 0x54BA, displayUnit: UInt32 = 0x54B2, flagInterlaced: UInt32 = 0x9A
        static let colour: UInt32 = 0x55B0, matrixCoefficients: UInt32 = 0x55B1, bitsPerChannel: UInt32 = 0x55B2
        static let range: UInt32 = 0x55B9, transferCharacteristics: UInt32 = 0x55BA, primaries: UInt32 = 0x55BB
        static let maxCLL: UInt32 = 0x55BC, maxCase: UInt32 = 0x55BD, masteringMetadata: UInt32 = 0x55D0
        static let audio: UInt32 = 0xE1, samplingFrequency: UInt32 = 0xB5, channels: UInt32 = 0x9F
        static let bitDepth: UInt32 = 0x6264
        static let editionEntry: UInt32 = 0x45B9, editionFlagDefault: UInt32 = 0x45DB
        static let chapterAtom: UInt32 = 0xB6, chapterUID: UInt32 = 0x73C4, chapterTimeStart: UInt32 = 0x91
        static let chapterTimeEnd: UInt32 = 0x92, chapterFlagHidden: UInt32 = 0x98, chapterFlagEnabled: UInt32 = 0x4598
        static let chapterDisplay: UInt32 = 0x80, chapString: UInt32 = 0x85, chapLanguage: UInt32 = 0x437C
    }

    /// Reads the header. Few reads at the start of the file (64 KiB blocks), plus one jump each for
    /// elements that only come after the clusters.
    public static func header(_ source: any RangeReader) async throws -> MatroskaHeader {
        let l = Cache(source, blockSize: 64 * 1024, atMostBlocks: 16)
        guard let eh = try await headerLine(l, 0), eh.id == ID.ebml, eh.size != EBML.unknown else { throw MatroskaError.noEBML }
        var k = MatroskaHeader(docType: "matroska")
        let ebml = try await load(l, eh, 0, "EBML header")
        for e in try ebml.children() where e.id == ID.docType { k.docType = ebml.text(e) }
        guard k.docType == "matroska" || k.docType == "webm" else { throw MatroskaError.docType(k.docType) }

        // Find the segment
        var pos = UInt64(eh.header) + eh.size
        var segment: HeaderLine?
        while let h = try await headerLine(l, pos) {
            if h.id == ID.segment { segment = h; break }
            guard h.size != EBML.unknown else { break }
            pos += UInt64(h.header) + h.size
        }
        guard let seg = segment else { throw MatroskaError.missing("Segment") }
        let segStart = pos + UInt64(seg.header)
        let segEnd = seg.size == EBML.unknown ? l.size : min(l.size, segStart + seg.size)

        var read = Set<UInt32>()
        var targets: [(UInt32, UInt64)] = []
        var seekHeads = Set<UInt64>()
        func process(_ h: HeaderLine, _ on: UInt64) async throws {
            switch h.id {
            case ID.seekHead:
                guard seekHeads.insert(on).inserted else { return }
                let p = try await load(l, h, on, "SeekHead")
                for s in try p.children() where s.id == ID.seek {
                    var id: UInt32?, target: UInt64?
                    for e in try p.children(s.content) {
                        if e.id == ID.seekID { id = UInt32(truncatingIfNeeded: p.uint(e)) }
                        if e.id == ID.seekPosition { target = p.uint(e) }
                    }
                    if let id, let target, [ID.info, ID.tracks, ID.chapters, ID.seekHead].contains(id) {
                        targets.append((id, segStart &+ target))
                    }
                }
            case ID.info:
                guard read.insert(h.id).inserted else { return }
                try info(try await load(l, h, on, "Info"), &k)
            case ID.tracks:
                guard read.insert(h.id).inserted else { return }
                k.tracks = try tracks(try await load(l, h, on, "Tracks"))
            case ID.chapters:
                guard read.insert(h.id).inserted else { return }
                (k.chapters, k.editions) = try chapters(try await load(l, h, on, "Chapters"))
            default: break
            }
        }

        // Level 1 up to the first cluster
        pos = segStart
        while pos < segEnd, let h = try await headerLine(l, pos) {
            if h.id == ID.cluster { break }
            try await process(h, pos)
            guard h.size != EBML.unknown else { break }
            pos += UInt64(h.header) + h.size
        }
        // What lies behind the clusters, via the SeekHead
        var visited = Set<UInt64>()
        while !targets.isEmpty {
            let (id, on) = targets.removeFirst()
            guard on < segEnd, visited.insert(on).inserted, id == ID.seekHead || !read.contains(id) else { continue }
            guard let h = try await headerLine(l, on), h.id == id else { continue }
            try await process(h, on)
        }
        guard read.contains(ID.tracks) else { throw MatroskaError.missing("Tracks") }
        return k
    }

    struct HeaderLine { var id: UInt32; var header: Int; var size: UInt64 }

    static func headerLine(_ l: any RangeReader, _ on: UInt64) async throws -> HeaderLine? {
        let b = try await l.readInto(fromPoint: on, atMost: 12)
        guard !b.isEmpty else { return nil }
        guard let (id, il) = EBML.id(b, 0), let (g, gl) = EBML.size(b, il) else {
            throw MatroskaError.broken("element header at byte \(on)")
        }
        return HeaderLine(id: id, header: il + gl, size: g)
    }

    static func load(_ l: any RangeReader, _ h: HeaderLine, _ on: UInt64, _ was: String) async throws -> EBMLBuffer {
        guard h.size != EBML.unknown else { throw MatroskaError.broken("\(was) without size") }
        guard h.size <= atMostElement else { throw MatroskaError.tooLarge(was, h.size) }
        let start = on + UInt64(h.header)
        guard start <= l.size else { throw MatroskaError.broken("\(was) past the end of the file") }
        // Truncated file (copy still running): whatever is there
        return EBMLBuffer(b: try await l.readInto(start..<min(l.size, start + h.size)))
    }

    // MARK: Level-1 elements

    static func info(_ p: EBMLBuffer, _ k: inout MatroskaHeader) throws {
        var duration: Double?
        for e in try p.children() {
            switch e.id {
            // 1 ns to 1000 s per tick (usually 1 ms): larger values did not fit into Int64, and the server
            // and HLS compute with it (fuzz finding server session 28)
            case ID.timestampScale: k.timestampScale = min(max(1, p.uint(e)), 1_000_000_000_000)
            case ID.duration: duration = p.float(e)
            case ID.title: k.title = p.text(e)
            case ID.muxingApp: k.muxingApp = p.text(e)
            case ID.writingApp: k.writingApp = p.text(e)
            default: break
            }
        }
        // corrupted duration or TimestampScale: only take what fits into Int64 (about 292 years)
        if let duration, duration.isFinite, duration >= 0 {
            let ns = (duration * Double(k.timestampScale)).rounded()
            if ns.isFinite, ns < 9.2e18 { k.duration = Nanoseconds(ns) }
        }
    }

    static func tracks(_ p: EBMLBuffer) throws -> [MatroskaTrack] {
        try p.children().filter { $0.id == ID.trackEntry }.map { item in
            var s = MatroskaTrack()
            for e in try p.children(item.content) {
                switch e.id {
                case ID.trackNumber: s.number = p.uint(e)
                case ID.trackUID: s.uid = p.uint(e)
                case ID.trackType:
                    s.kind = switch p.uint(e) { case 1: .video; case 2: .audio; case 17: .subtitles; case let x: .other(x) }
                case ID.flagEnabled: s.active = p.uint(e) != 0
                case ID.flagDefault: s.standard = p.uint(e) != 0
                case ID.flagForced: s.forced = p.uint(e) != 0
                case ID.defaultDuration: s.frameDuration = Nanoseconds(clamping: p.uint(e))
                case ID.name: s.name = p.text(e)
                case ID.language: s.language = p.text(e)
                case ID.languageBCP47: s.languageBCP47 = p.text(e)
                case ID.codecID: s.codecID = p.text(e)
                case ID.codecPrivate: s.codecPrivate = p.bytes(e)
                case ID.contentEncodings: s.compression = try compression(p, e)
                case ID.video: s.video = try video(p, e)
                case ID.audio: s.audio = try audio(p, e)
                case ID.blockAdditionMapping:
                    var z = MatroskaTrack.Addition()
                    for c in try p.children(e.content) {
                        switch c.id {
                        case ID.blockAddIDType: z.type = p.uint(c)
                        case ID.blockAddIDValue: z.value = p.uint(c)
                        case ID.blockAddIDExtraData: z.data = p.bytes(c)
                        default: break
                        }
                    }
                    s.additions.append(z)
                default: break
                }
            }
            // HDR only in the bitstream: VUI of the HEVC SPS as fallback
            if s.kind == .video, s.video?.color?.transfer == nil, s.codecID == "V_MPEGH/ISO/HEVC",
               let cp = s.codecPrivate, let vui = HEVC.color(hvcC: cp) {
                var f = s.video?.color ?? Color()
                f.transfer = vui.transfer
                f.primaryColors = f.primaryColors ?? vui.primaryColors
                f.matrix = f.matrix ?? vui.matrix
                f.range = f.range ?? vui.range
                f.bitsPerChannel = f.bitsPerChannel ?? vui.bitsPerChannel
                f.fromBitstream = true
                s.video?.color = f
            }
            return s
        }
    }

    /// Only the first encoding with scope blocks (Scope bit 1) and kind compression (Type 0).
    static func compression(_ p: EBMLBuffer, _ k: Element) throws -> MatroskaTrack.Compression? {
        for c in try p.children(k.content) where c.id == ID.contentEncoding {
            var scope: UInt64 = 1, type: UInt64 = 0, algo: UInt64 = 0, setting: [UInt8] = []
            for e in try p.children(c.content) {
                switch e.id {
                case ID.contentEncodingScope: scope = p.uint(e)
                case ID.contentEncodingType: type = p.uint(e)
                case ID.contentCompression:
                    for x in try p.children(e.content) {
                        if x.id == ID.contentCompAlgo { algo = p.uint(x) }
                        if x.id == ID.contentCompSettings { setting = p.bytes(x) }
                    }
                default: break
                }
            }
            guard scope & 1 != 0 else { continue }
            guard type == 0 else { return .other(100 &+ min(type, 1 << 32)) }   // type from the file: no overflow (fuzz finding)
            return switch algo {
            case 0: .zlib
            case 3 where setting.count <= atMostHeader: .header(setting)
            default: .other(algo)
            }
        }
        return nil
    }

    static func video(_ p: EBMLBuffer, _ v: Element) throws -> MatroskaTrack.Video {
        var r = MatroskaTrack.Video()
        for e in try p.children(v.content) {
            switch e.id {
            case ID.pixelWidth: r.width = Int(clamping: p.uint(e))
            case ID.pixelHeight: r.height = Int(clamping: p.uint(e))
            case ID.displayWidth: r.displayWidth = Int(clamping: p.uint(e))
            case ID.displayHeight: r.displayHeight = Int(clamping: p.uint(e))
            case ID.displayUnit: r.displayUnit = p.uint(e)
            case ID.flagInterlaced: r.interlaced = p.uint(e)
            case ID.colour:
                var f = Color()
                for c in try p.children(e.content) {
                    switch c.id {
                    case ID.matrixCoefficients: f.matrix = p.uint(c)
                    case ID.bitsPerChannel: f.bitsPerChannel = p.uint(c)
                    case ID.range: f.range = p.uint(c)
                    case ID.transferCharacteristics: f.transfer = p.uint(c)
                    case ID.primaries: f.primaryColors = p.uint(c)
                    case ID.maxCLL: f.maxCLL = p.uint(c)
                    case ID.maxCase: f.maxCase = p.uint(c)
                    case ID.masteringMetadata: f.mastering = true
                    default: break
                    }
                }
                // Value 2 means "unspecified" (ISO/IEC 23091-2)
                if f.transfer == 2 { f.transfer = nil }
                if f.primaryColors == 2 { f.primaryColors = nil }
                if f.matrix == 2 { f.matrix = nil }
                r.color = f
            default: break
            }
        }
        return r
    }

    static func audio(_ p: EBMLBuffer, _ a: Element) throws -> MatroskaTrack.Audio {
        var r = MatroskaTrack.Audio()
        for e in try p.children(a.content) {
            switch e.id {
            case ID.samplingFrequency:
                // A damaged file can hold NaN, 0 or 1e300 here; then the default of the format stays
                let rate = p.float(e)
                if rate >= 1, rate <= 10_000_000 { r.sampleRate = rate }
            case ID.channels: r.channels = Int(clamping: p.uint(e))
            case ID.bitDepth: r.bitDepth = Int(clamping: p.uint(e))
            default: break
            }
        }
        return r
    }

    /// Chapters of the default edition (otherwise the first), flat; plus the number of editions.
    static func chapters(_ p: EBMLBuffer) throws -> ([Chapter], Int) {
        func atom(_ a: Element, _ depth: Int) throws -> Chapter {
            var c = Chapter(uid: 0, start: 0)
            for e in try p.children(a.content) {
                switch e.id {
                case ID.chapterUID: c.uid = p.uint(e)
                case ID.chapterTimeStart: c.start = Nanoseconds(clamping: p.uint(e))
                case ID.chapterTimeEnd: c.end = Nanoseconds(clamping: p.uint(e))
                case ID.chapterFlagHidden: c.isHidden = p.uint(e) != 0
                case ID.chapterFlagEnabled: c.isEnabled = p.uint(e) != 0
                case ID.chapterDisplay where c.title == nil:
                    for d in try p.children(e.content) {
                        if d.id == ID.chapString { c.title = p.text(d) }
                        if d.id == ID.chapLanguage { c.language = p.text(d) }
                    }
                case ID.chapterAtom where depth < 8: c.children.append(try atom(e, depth + 1))
                default: break
                }
            }
            return c
        }
        var editions: [(standard: Bool, chapters: [Chapter])] = []
        for ed in try p.children() where ed.id == ID.editionEntry {
            var standard = false
            var list: [Chapter] = []
            for e in try p.children(ed.content) {
                if e.id == ID.editionFlagDefault { standard = p.uint(e) != 0 }
                if e.id == ID.chapterAtom { list.append(try atom(e, 0)) }
            }
            editions.append((standard, list))
        }
        func flat(_ l: [Chapter]) -> [Chapter] {
            l.flatMap { c -> [Chapter] in
                guard !c.isHidden, c.isEnabled else { return [] }
                var up = c
                up.children = []
                return [up] + flat(c.children)
            }
        }
        let choice = editions.first { $0.standard } ?? editions.first
        return (flat(choice?.chapters ?? []).sorted { $0.start < $1.start }, editions.count)
    }
}
