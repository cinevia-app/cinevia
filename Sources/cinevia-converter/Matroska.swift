import CineviaProtocol
import Foundation

/// Small, read-only Matroska reader for the converter: tracks, color information, packets in file order.
///
/// Interim solution: the shared demuxer will later come from the core (docs/analyse.md 6.2, building block
/// "EBML/Matroska demuxer"); this reader knows neither cues nor chapters nor attachments and does not seek.
/// It reads the file memory-mapped, that is, without loading it.
///
/// A damaged file can hold any number in any field: positions stay within the parent element (`element`, `limit`), numbers that are
/// passed on within what the consumers can take (`Limits`).
struct MatroskaFile {
    enum Problem: Error, CustomStringConvertible {
        case noMatroska
        case broken(String)
        var description: String {
            switch self {
            case .noMatroska: return "Not a Matroska file (EBML header missing)"
            case .broken(let s): return "Matroska structure unreadable: \(s)"
            }
        }
    }

    struct Color: Equatable {
        var matrix: Int?          // MatrixCoefficients (ISO 23001-8), 9 = BT.2020 non-constant
        var transfer: Int?        // TransferCharacteristics, 16 = PQ (SMPTE ST 2084), 18 = HLG
        var primaries: Int?       // ColourPrimaries, 9 = BT.2020
        var range: Int?         // Range: 1 = limited (video), 2 = full
        var bitsPerChannel: Int?
        var maxCLL: Int?
        var maxCase: Int?
        var mastering: Mastering?

        struct Mastering: Equatable {
            var red = (x: 0.0, y: 0.0), green = (x: 0.0, y: 0.0), blue = (x: 0.0, y: 0.0), white = (x: 0.0, y: 0.0)
            var luminanceMax = 0.0, luminanceMin = 0.0
            static func == (a: Mastering, b: Mastering) -> Bool {
                a.red == b.red && a.green == b.green && a.blue == b.blue && a.white == b.white
                    && a.luminanceMax == b.luminanceMax && a.luminanceMin == b.luminanceMin
            }
        }
    }

    struct MediaTrack {
        enum Kind: Int { case video = 1, audio = 2, subtitles = 17, other = 0 }
        var number: UInt64
        var kind: Kind
        var codecId: String
        var codecPrivate: Data?
        var language: String?
        var standard = true
        var standardDurationNs: UInt64?   // DefaultDuration
        var name: String?
        // Video
        var width = 0, height = 0
        var color: Color?
        // Audio
        var sampleRate = 0.0
        var channels = 0
        var bitDepth = 0
    }

    struct Packet {
        var track: UInt64
        var timeNs: Int64
        var key: Bool
        var data: Data
    }

    /// Limits of the values passed on. CoreMedia takes sizes and channels as 32 bits, times as Int64.
    private enum Limits {
        /// Largest time in ns, about 36 years; a few of them still add up.
        static let time: Int64 = 1 << 60
        static let dimension = 1 << 20, channels = 255, bitDepth = 64
    }

    let data: Data
    private(set) var timeScale: UInt64 = 1_000_000
    private(set) var durationSeconds: Double?
    private(set) var tracks: [MediaTrack] = []
    private(set) var title: String?
    private var segmentStart = 0, segmentEnd = 0
    private var firstCluster: Int?

    init(path: String) throws {
        data = try Data(contentsOf: URL(fileURLWithPath: path), options: [.alwaysMapped])
        var p = 0
        guard let (id, size, headerEnd) = Self.element(data, p, data.count), id == 0x1A45_DFA3, size != Self.unknown else { throw Problem.noMatroska }
        p = Self.limit(headerEnd, size, data.count)
        guard let (segId, segSize, segHeader) = Self.element(data, p, data.count), segId == 0x1853_8067 else {
            throw Problem.broken("Segment missing")
        }
        segmentStart = segHeader
        segmentEnd = Self.limit(segHeader, segSize, data.count)
        p = segmentStart
        // Read header elements, stop at the first cluster; tracks can however also come after clusters (rare).
        while p < segmentEnd, let (eid, eg, ek) = Self.element(data, p, segmentEnd) {
            let end = Self.limit(ek, eg, segmentEnd)
            switch eid {
            case 0x1549_A966: readInfo(ek, end)
            case 0x1654_AE6B: readTracks(ek, end)
            case 0x1F43_B675:
                if firstCluster == nil { firstCluster = p }
                if eg == Self.unknown { p = segmentEnd; continue }
            default: break
            }
            if firstCluster != nil, !tracks.isEmpty { break }
            p = end
        }
        if tracks.isEmpty { throw Problem.broken("no tracks") }
    }

    // MARK: Packets

    /// Calls `visit` for each packet in file order; `false` stops.
    func packets(_ visit: (Packet) throws -> Bool) throws {
        guard var p = firstCluster else { return }
        while p < segmentEnd, let (id, g, k) = Self.element(data, p, segmentEnd) {
            let end = Self.limit(k, g, segmentEnd)
            if id == 0x1F43_B675 {
                var clusterTime: UInt64 = 0
                var q = k
                while q < end, let (cid, cg, ck) = Self.element(data, q, end) {
                    // For a cluster of unknown size: the next cluster ends this one, whether that knows its size or not.
                    if g == Self.unknown, cid == 0x1F43_B675 { break }
                    if cg == Self.unknown { throw Problem.broken("unknown size in cluster") }
                    let cende = Self.limit(ck, cg, end)
                    switch cid {
                    case 0xE7: clusterTime = Self.uint(data, ck, cende)
                    case 0xA3:
                        if try !blocks(ck, cende, clusterTime, keyFromFlag: true, visit) { return }
                    case 0xA0:
                        // BlockGroup: Block + optional ReferenceBlock (then not a keyframe)
                        var r = ck
                        var block: (Int, Int)?
                        var reference = false
                        while r < cende, let (bid, bg, bk) = Self.element(data, r, cende) {
                            let bende = Self.limit(bk, bg, cende)
                            if bid == 0xA1 { block = (bk, bende) }
                            if bid == 0xFB { reference = true }
                            r = bende
                        }
                        if let (a, e) = block {
                            if try !blocks(a, e, clusterTime, keyFromFlag: false, visit, key: !reference) { return }
                        }
                    default: break
                    }
                    q = cende
                }
                p = g == Self.unknown ? q : end
            } else {
                p = end
            }
        }
    }

    private func blocks(_ start: Int, _ end: Int, _ clusterTime: UInt64, keyFromFlag: Bool,
                         _ visit: (Packet) throws -> Bool, key: Bool = true) throws -> Bool {
        var p = start
        guard let (track, n) = Self.vint(data, p, end) else { throw Problem.broken("Block without track number") }
        p += n
        guard p + 3 <= end else { throw Problem.broken("Block too short") }
        let rel = Int16(bitPattern: UInt16(data[p]) << 8 | UInt16(data[p + 1]))
        let flags = data[p + 2]
        p += 3
        let isKey = keyFromFlag ? (flags & 0x80) != 0 : key
        let lacing = (flags >> 1) & 0x03
        guard let ticks = Int64(exactly: clusterTime), let timeNs = Self.time(ticks.addingSaturating(Int64(rel)), scale: timeScale) else {
            throw Problem.broken("Timestamp")
        }
        var sizes: [Int] = []
        if lacing == 0 {
            sizes = [end - p]
        } else {
            guard p < end else { throw Problem.broken("Lacing without count") }
            let count = Int(data[p]) + 1
            p += 1
            switch lacing {
            case _ where count == 1: break   // the only frame takes the rest, no size is written
            case 1: // Xiph
                for _ in 0..<(count - 1) {
                    var s = 0
                    while true {
                        guard p < end else { throw Problem.broken("Xiph-Lacing") }
                        let b = Int(data[p]); p += 1; s += b
                        if b != 255 { break }
                    }
                    sizes.append(s)
                }
            case 3: // EBML
                guard let (first, n1) = Self.vint(data, p, end) else { throw Problem.broken("EBML-Lacing") }
                p += n1
                // Compared before any sum: 255 sizes of 2^56 do not fit into Int
                guard first <= UInt64(end - p) else { throw Problem.broken("Lace size") }
                var last = Int(first)
                sizes.append(last)
                for _ in 1..<(count - 1) {
                    guard let (raw, nn) = Self.vint(data, p, end) else { throw Problem.broken("EBML-Lacing") }
                    p += nn
                    let diff = Int(raw) - ((1 << (7 * nn - 1)) - 1)
                    last += diff
                    guard last >= 0, last <= end - p else { throw Problem.broken("Lace size") }
                    sizes.append(last)
                }
            case 2: // fixed
                let rest = end - p
                sizes = Array(repeating: rest / count, count: count - 1)
            default: break
            }
            let sum = sizes.reduce(0, +)
            sizes.append(end - p - sum)
        }
        let duration = tracks.first { $0.number == track }?.standardDurationNs.map { Int64(clamping: $0) } ?? 0
        for (i, g) in sizes.enumerated() {
            guard g >= 0, p + g <= end else { throw Problem.broken("Lace size") }
            let packet = Packet(track: track, timeNs: timeNs + Int64(i) * duration, key: isKey && i == 0,
                              data: data.subdata(in: p..<(p + g)))
            if try !visit(packet) { return false }
            p += g
        }
        return true
    }

    // MARK: Header

    private mutating func readInfo(_ start: Int, _ end: Int) {
        var p = start
        while p < end, let (id, g, k) = Self.element(data, p, end) {
            let e = Self.limit(k, g, end)
            switch id {
            case 0x2AD7_B1:
                let v = Self.uint(data, k, e)
                if v > 0 { timeScale = v }
            case 0x4489: durationSeconds = Self.float(data, k, e)
            case 0x7BA9: title = Self.string(data, k, e)
            default: break
            }
            p = e
        }
        if let d = durationSeconds { durationSeconds = d * Double(timeScale) / 1e9 }
        if let d = durationSeconds, !(d >= 0 && d <= Double(Limits.time) / 1e9) { durationSeconds = nil }
    }

    private mutating func readTracks(_ start: Int, _ end: Int) {
        var p = start
        while p < end, let (id, g, k) = Self.element(data, p, end) {
            let e = Self.limit(k, g, end)
            if id == 0xAE { tracks.append(readTrack(k, e)) }
            p = e
        }
    }

    private func readTrack(_ start: Int, _ end: Int) -> MediaTrack {
        var s = MediaTrack(number: 0, kind: .other, codecId: "")
        var p = start
        while p < end, let (id, g, k) = Self.element(data, p, end) {
            let e = Self.limit(k, g, end)
            switch id {
            case 0xD7: s.number = Self.uint(data, k, e)
            case 0x83: s.kind = MediaTrack.Kind(rawValue: Self.int(data, k, e, atMost: 255)) ?? .other
            case 0x86: s.codecId = Self.string(data, k, e)
            case 0x63A2: s.codecPrivate = data.subdata(in: k..<e)
            case 0x22B5_9C: if s.language == nil { s.language = Self.string(data, k, e) }
            case 0x22B5_9D: s.language = Self.string(data, k, e)
            case 0x88: s.standard = Self.uint(data, k, e) != 0
            case 0x23E3_83:
                // Up to an hour per frame; 256 of them in one block still add up
                let v = Self.uint(data, k, e)
                s.standardDurationNs = v <= 3_600_000_000_000 ? v : nil
            case 0x536E: s.name = Self.string(data, k, e)
            case 0xE0:
                var q = k
                while q < e, let (vid, vg, vk) = Self.element(data, q, e) {
                    let ve = Self.limit(vk, vg, e)
                    switch vid {
                    case 0xB0: s.width = Self.int(data, vk, ve, atMost: Limits.dimension)
                    case 0xBA: s.height = Self.int(data, vk, ve, atMost: Limits.dimension)
                    case 0x55B0: s.color = readColor(vk, ve)
                    default: break
                    }
                    q = ve
                }
            case 0xE1:
                var q = k
                while q < e, let (aid, ag, ak) = Self.element(data, q, e) {
                    let ae = Self.limit(ak, ag, e)
                    switch aid {
                    case 0xB5:
                        let v = Self.float(data, ak, ae)
                        s.sampleRate = v >= 1 && v <= 10_000_000 ? v : 0
                    case 0x9F: s.channels = Self.int(data, ak, ae, atMost: Limits.channels)
                    case 0x6264: s.bitDepth = Self.int(data, ak, ae, atMost: Limits.bitDepth)
                    default: break
                    }
                    q = ae
                }
            default: break
            }
            p = e
        }
        return s
    }

    private func readColor(_ start: Int, _ end: Int) -> Color {
        var f = Color()
        var p = start
        while p < end, let (id, g, k) = Self.element(data, p, end) {
            let e = Self.limit(k, g, end)
            let u = Self.int(data, k, e, atMost: Int(Int32.max))
            switch id {
            case 0x55B1: f.matrix = u
            case 0x55B2: f.bitsPerChannel = u
            case 0x55B9: f.range = u
            case 0x55BA: f.transfer = u
            case 0x55BB: f.primaries = u
            case 0x55BC: f.maxCLL = u
            case 0x55BD: f.maxCase = u
            case 0x55D0:
                var m = Color.Mastering()
                var q = k
                while q < e, let (mid, mg, mk) = Self.element(data, q, e) {
                    let me = Self.limit(mk, mg, e)
                    let v = Self.float(data, mk, me)
                    switch mid {
                    case 0x55D1: m.red.x = v
                    case 0x55D2: m.red.y = v
                    case 0x55D3: m.green.x = v
                    case 0x55D4: m.green.y = v
                    case 0x55D5: m.blue.x = v
                    case 0x55D6: m.blue.y = v
                    case 0x55D7: m.white.x = v
                    case 0x55D8: m.white.y = v
                    case 0x55D9: m.luminanceMax = v
                    case 0x55DA: m.luminanceMin = v
                    default: break
                    }
                    q = me
                }
                f.mastering = m
            default: break
            }
            p = e
        }
        return f
    }

    // MARK: EBML primitives

    static let unknown = UInt64.max

    /// Reads the ID and size of an element within its parent, which ends at `end`; returns (ID, size, data start <= end).
    static func element(_ d: Data, _ p: Int, _ end: Int) -> (UInt64, UInt64, Int)? {
        guard p < end else { return nil }
        let first = d[p]
        guard first != 0 else { return nil }
        let idLength = first.leadingZeroBitCount + 1
        guard idLength <= 4, p + idLength <= end else { return nil }
        var id: UInt64 = 0
        for i in 0..<idLength { id = id << 8 | UInt64(d[p + i]) }
        guard let (size, n) = vint(d, p + idLength, end) else { return nil }
        // All ones = unknown size
        let allOnes = (UInt64(1) << (7 * UInt64(n))) - 1
        return (id, size == allOnes ? unknown : size, p + idLength + n)
    }

    /// End of the content that starts at `start`: at most the end of the parent, also for an unknown size.
    static func limit(_ start: Int, _ size: UInt64, _ end: Int) -> Int {
        size > UInt64(max(0, end - start)) ? end : start + Int(size)
    }

    /// `ticks` × `scale` in ns; nil if that is no usable time.
    private static func time(_ ticks: Int64, scale: UInt64) -> Int64? {
        guard let scale = Int64(exactly: scale) else { return nil }
        let (t, overflow) = ticks.multipliedReportingOverflow(by: scale)
        return !overflow && t >= -Limits.time && t <= Limits.time ? t : nil
    }

    /// VINT without marker bit; returns (value, length).
    static func vint(_ d: Data, _ p: Int, _ end: Int) -> (UInt64, Int)? {
        guard p < end else { return nil }
        let first = d[p]
        guard first != 0 else { return nil }
        let n = first.leadingZeroBitCount + 1
        guard n <= 8, p + n <= end else { return nil }
        var v = UInt64(first) & (0xFF >> n)
        for i in 1..<n { v = v << 8 | UInt64(d[p + i]) }
        return (v, n)
    }

    static func uint(_ d: Data, _ a: Int, _ e: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in a..<min(e, a + 8) { v = v << 8 | UInt64(d[i]) }
        return v
    }

    static func int(_ d: Data, _ a: Int, _ e: Int, atMost: Int) -> Int { min(Int(clamping: uint(d, a, e)), atMost) }

    static func float(_ d: Data, _ a: Int, _ e: Int) -> Double {
        switch e - a {
        case 4: return Double(Float(bitPattern: UInt32(uint(d, a, e))))
        case 8: return Double(bitPattern: uint(d, a, e))
        default: return 0
        }
    }

    static func string(_ d: Data, _ a: Int, _ e: Int) -> String {
        var s = d.subdata(in: a..<e)
        if let nul = s.firstIndex(of: 0) { s = s.subdata(in: s.startIndex..<nul) }
        return String(decoding: s, as: UTF8.self)
    }
}

extension MatroskaFile.MediaTrack {
    var isVideo: Bool { kind == .video }
    var isAudio: Bool { kind == .audio }

    /// Short codec name as in the protocol (`VideoCodec`, `AudioCodec` in protocol/openapi.yaml).
    var codecShort: String {
        switch codecId {
        case "V_MPEGH/ISO/HEVC": return "hevc"
        case "V_MPEG4/ISO/AVC": return "h264"
        case "V_MPEG2": return "mpeg2"
        case "V_MS/VFW/FOURCC": return "vc1"
        case "V_AV1": return "av1"
        case "A_AC3": return "ac3"
        case "A_EAC3": return "eac3"
        case "A_DTS": return "dts"
        case "A_TRUEHD": return "truehd"
        case "A_FLAC": return "flac"
        case "A_OPUS": return "opus"
        case "A_MPEG/L2": return "mp2"
        case let c where c.hasPrefix("A_AAC"): return "aac"
        case let c where c.hasPrefix("A_PCM"): return "pcm"
        case let c where c.hasPrefix("A_DTS"): return "dts"
        default: return codecId
        }
    }
}
