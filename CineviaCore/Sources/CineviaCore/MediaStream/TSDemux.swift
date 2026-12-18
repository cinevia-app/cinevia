/// Building blocks for repackaging a transport stream (TS, M2TS) into fMP4: PES units per PID,
/// keyframes, length-prefixed samples, avcC/hvcC from the parameter sets and the frames
/// of AC-3, E-AC-3 and AAC (ADTS).
public struct PESUnit: Sendable, Equatable {
    public var pid: Int
    public var pts: Int64?
    public var dts: Int64?
    /// Payload without the PES header.
    public var data: [UInt8]
    /// File position of the first packet (for M2TS including the 4 bytes before it).
    public var position: UInt64
    /// `random_access_indicator` in the first packet.
    public var random: Bool
    /// `stream_id_extension` for stream_id `0xFD` (Blu-ray: `0x72` TrueHD, `0x76` its AC-3 core).
    public var extensionValue: UInt8? = nil
}

public enum TSDemux {
    /// Packet size and position of the first packet of a file (from its start).
    public static func packetPosition(_ start: [UInt8]) -> (packet: Int, start: Int)? {
        MediaStream.packetSize(start).map { ($0.0, $0.1) }
    }

    /// Round `p` down to a packet start.
    public static func align(_ p: UInt64, packet: Int, start: Int) -> UInt64 {
        guard p > UInt64(start) else { return UInt64(start) }
        return UInt64(start) + (p - UInt64(start)) / UInt64(packet) * UInt64(packet)
    }

    /// Complete PES units of `pids` in `b`, which was read from file position `base` (packet start).
    /// A cut-off first unit per PID is dropped; the last one is kept only with `toEnd`
    /// (otherwise a unit only ends with the start of the next one of the same PID).
    public static func units(_ b: [UInt8], base: UInt64, packet: Int, pids: Set<Int>, toEnd: Bool) -> [PESUnit] {
        var f = Sequential(packet: packet, pids: pids)
        var r = f.feed(b, base: base)
        if toEnd { r += f.end() }
        return r.sorted { $0.position < $1.position }
    }

    /// PES units from a stream that arrives in pieces (HLS segments on the server with a fixed
    /// read window): open units persist across pieces. Each piece starts at
    /// a packet start and continues the previous one; a cut-off packet at the end is dropped.
    public struct Sequential: Sendable {
        let packet: Int
        let pids: Set<Int>
        private var open: [Int: (header: PESUnit, data: [UInt8])] = [:]

        public init(packet: Int, pids: Set<Int>) {
            self.packet = packet
            self.pids = pids
        }

        /// Bytes currently held by open units.
        public var held: Int { open.values.reduce(0) { $0 + $1.data.count } }

        /// The units that become complete with this piece (in the order in which they end).
        public mutating func feed(_ b: [UInt8], base: UInt64) -> [PESUnit] {
            let o = packet == 192 ? 4 : 0
            var r: [PESUnit] = []
            var i = 0
            while i + packet <= b.count {
                defer { i += packet }
                let p = i + o
                guard b[p] == 0x47 else { continue }
                let pid = Int(b[p + 1] & 0x1F) << 8 | Int(b[p + 2])
                guard pids.contains(pid) else { continue }
                let start = b[p + 1] & 0x40 != 0
                let afc = b[p + 3] >> 4 & 3
                let random = afc & 2 != 0 && b[p + 4] > 0 && b[p + 5] & 0x40 != 0
                guard afc & 1 != 0 else { continue }
                let use = p + 4 + (afc & 2 != 0 ? 1 + Int(b[p + 4]) : 0)
                guard use < p + 188 else { continue }
                if start {
                    if let e = complete(pid) { r.append(e) }
                    open[pid] = (PESUnit(pid: pid, data: [], position: base + UInt64(i), random: random), Array(b[use..<(p + 188)]))
                } else if open[pid] != nil {
                    open[pid]!.data += b[use..<(p + 188)]
                }
            }
            return r
        }

        /// The stream has ended: the open units count as complete.
        public mutating func end() -> [PESUnit] {
            open.keys.sorted().compactMap { complete($0) }
        }

        private mutating func complete(_ pid: Int) -> PESUnit? {
            guard let e = open.removeValue(forKey: pid) else { return nil }
            let d = e.data
            guard d.count >= 9, d[0] == 0, d[1] == 0, d[2] == 1 else { return nil }
            let header = 9 + Int(d[8])
            guard header <= d.count else { return nil }
            var x = e.header
            if d[7] & 0x80 != 0 { x.pts = MediaStream.pts(d, 9) }
            if d[7] & 0x40 != 0 { x.dts = MediaStream.pts(d, 14) }
            if d[3] == 0xFD { x.extensionValue = TSDemux.streamIdExtension(d, header: header) }
            x.data = Array(d[header...])
            return x
        }
    }

    // MARK: Video

    /// NAL units (without start code) of an Annex B stream.
    public static func nals(_ b: [UInt8]) -> [ArraySlice<UInt8>] {
        var r: [ArraySlice<UInt8>] = []
        var start = MediaStream.startcode(b, fromPoint: 0)
        while let a = start {
            let n = MediaStream.startcode(b, fromPoint: a)
            var end = n.map { $0 - 3 } ?? b.count
            // 4-byte start code: the zero before it does not belong to the NAL; neither do trailing zeros
            while end > a, b[end - 1] == 0 { end -= 1 }
            if end > a { r.append(b[a..<end]) }
            start = n
        }
        return r
    }

    static func type(_ nal: ArraySlice<UInt8>, hevc: Bool) -> Int {
        guard let k = nal.first else { return -1 }
        return hevc ? Int(k >> 1 & 0x3F) : Int(k & 0x1F)
    }

    /// Does the access unit start with a picture that decoding can start from? H.264: IDR or I slice
    /// (Blu-ray also places entry points on non-IDR I pictures); HEVC: IRAP (BLA, IDR, CRA).
    public static func keyframe(_ data: [UInt8], format: String) -> Bool {
        let hevc = format == "hevc"
        for n in nals(data) {
            let t = type(n, hevc: hevc)
            if hevc {
                if (16...21).contains(t) { return true }
                if t < 16 { return false }
            } else {
                if t == 5 { return true }
                if t == 1 {
                    // first_mb_in_slice, slice_type: 2 or 7 = I
                    var r = BitReader(Array(n.dropFirst().prefix(8)))
                    _ = r.ue()
                    let s = r.ue()
                    return s == 2 || s == 7
                }
            }
        }
        return false
    }

    /// Parameter sets in the access unit (with NAL header, as they belong in avcC/hvcC).
    public static func parameterSets(_ data: [UInt8], format: String) -> (vps: [UInt8]?, sps: [UInt8]?, pps: [UInt8]?) {
        let hevc = format == "hevc"
        var v: [UInt8]?, s: [UInt8]?, p: [UInt8]?
        for n in nals(data) {
            switch (hevc, type(n, hevc: hevc)) {
            case (true, 32): v = v ?? Array(n)
            case (true, 33), (false, 7): s = s ?? Array(n)
            case (true, 34), (false, 8): p = p ?? Array(n)
            default: break
            }
        }
        return (v, s, p)
    }

    /// All distinct parameter sets from several access units, the first one per ID (H.264: SPS and
    /// PPS ID; HEVC: VPS and PPS ID, SPS by content). Blu-ray H.264 often has several PPS (e.g. for
    /// I and B pictures). `newDefined`: the same ID comes again with different content (some discs
    /// redefine PPS 0 every few pictures); then the parameter sets belong in the samples.
    public static func allParameterSets(_ reads: [[UInt8]], format: String)
        -> (vps: [[UInt8]], sps: [[UInt8]], pps: [[UInt8]], newDefined: Bool) {
        let hevc = format == "hevc"
        var v: [[UInt8]] = [], s: [[UInt8]] = [], p: [[UInt8]] = []
        var ids: [String: [UInt8]] = [:]
        var new = false
        func id(_ n: ArraySlice<UInt8>, _ t: Int) -> String {
            var b = BitReader(HEVC.withoutEmulation(Array(n.dropFirst(hevc ? 2 : 1).prefix(16))))
            switch (hevc, t) {
            case (true, 32): return "v\(b.bits(4))"
            case (true, 34): return "p\(b.ue())"
            case (true, _): return "s" + n.map { String($0, radix: 16) }.joined()
            case (false, 7): b.skip(24); return "s\(b.ue())"
            default: return "p\(b.ue())"
            }
        }
        for d in reads {
            for n in nals(d) {
                let t = type(n, hevc: hevc)
                guard hevc ? [32, 33, 34].contains(t) : [7, 8].contains(t), n.count > (hevc ? 2 : 1) else { continue }
                let k = id(n, t)
                if let old = ids[k] { if !old.elementsEqual(n) { new = true }; continue }
                ids[k] = Array(n)
                switch t {
                case 32: v.append(Array(n))
                case 33, 7: s.append(Array(n))
                default: p.append(Array(n))
                }
            }
        }
        return (v, s, p, new)
    }

    /// Sample for `avc1`/`hvc1`: NAL units with 4-byte length, without delimiters, parameter sets and filler.
    /// `parameter`: keep parameter sets in the sample (like `ffmpeg -c copy`).
    public static func probe(_ data: [UInt8], format: String, parameter: Bool = false) -> [UInt8] {
        let hevc = format == "hevc"
        let method: Set<Int> = hevc ? (parameter ? [35, 38] : [32, 33, 34, 35, 38]) : (parameter ? [9, 12] : [7, 8, 9, 12])
        var r: [UInt8] = []
        r.reserveCapacity(data.count + 16)
        for n in nals(data) where !method.contains(type(n, hevc: hevc)) {
            let l = UInt32(n.count)
            r += [UInt8(l >> 24), UInt8(l >> 16 & 0xFF), UInt8(l >> 8 & 0xFF), UInt8(l & 0xFF)]
            r += n
        }
        return r
    }

    /// Length as 16-bit big-endian (separate function: older Swift compilers otherwise infer `[Any]`
    /// from `[UInt8(..), UInt8(..)] + x`, e.g. Xcode 26 on the GitHub runners).
    static func length16(_ n: Int) -> [UInt8] { [UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] }

    /// AVCDecoderConfigurationRecord (ISO/IEC 14496-15, 5.3.3.1), 4-byte lengths.
    public static func avcC(sps: [UInt8], pps: [UInt8]) -> [UInt8]? { avcC(sps: [sps], pps: [pps]) }

    /// avcC with several SPS and PPS (profile and level from the first SPS).
    public static func avcC(sps all: [[UInt8]], pps: [[UInt8]]) -> [UInt8]? {
        guard let sps = all.first, sps.count >= 4, !pps.isEmpty, all.count < 32, pps.count < 256 else { return nil }
        var r: [UInt8] = [1, sps[1], sps[2], sps[3], 0xFF, 0xE0 | UInt8(all.count)]
        for x in all { r += Self.length16(x.count); r += x }
        r.append(UInt8(pps.count))
        for x in pps { r += Self.length16(x.count); r += x }
        if [100, 110, 122, 144].contains(sps[1]), let v = MediaStream.h264(Array(sps.dropFirst())) {
            let t = UInt8((v.bitDepth ?? 8) - 8)
            r += [0xFC | 1, 0xF8 | t, 0xF8 | t, 0]     // 4:2:0, luma and chroma bit depth, no SPS extension
        }
        return r
    }

    /// HEVCDecoderConfigurationRecord (ISO/IEC 14496-15, 8.3.3.1), 4-byte lengths.
    public static func hvcC(vps: [UInt8], sps: [UInt8], pps: [UInt8]) -> [UInt8]? { hvcC(vps: [vps], sps: [sps], pps: [pps]) }

    /// hvcC with several parameter sets per kind (profile and level from the first SPS).
    public static func hvcC(vps: [[UInt8]], sps all: [[UInt8]], pps: [[UInt8]]) -> [UInt8]? {
        guard let sps = all.first, !vps.isEmpty, !pps.isEmpty else { return nil }
        let s = HEVC.withoutEmulation(Array(sps.dropFirst(2)))
        guard s.count >= 13, let v = MediaStream.hevc(Array(sps.dropFirst(2))) else { return nil }
        let maxSub = Int(s[0] >> 1 & 7), nested = s[0] & 1
        var r: [UInt8] = [1] + Array(s[1...12])                 // Profile, compatibility, constraints, level
        let t = UInt8((v.bitDepth ?? 8) - 8)
        r += [0xF0, 0x00, 0xFC, 0xFC | 1, 0xF8 | t, 0xF8 | t, 0, 0]
        r += [UInt8((maxSub + 1) << 3) | nested << 2 | 3, 3]
        for (type, list) in [(UInt8(32), vps), (33, all), (34, pps)] {
            r += [0x80 | type, UInt8(list.count >> 8), UInt8(list.count & 0xFF)]
            for n in list { r += Self.length16(n.count); r += n }
        }
        return r
    }

    // MARK: Audio

    /// AC-3 frame size in 16-bit words per frmsizecod/2 for 48, 44.1 and 32 kHz (A/52 table 5.18).
    static let ac3Words: [[Int]] = [
        [64, 69, 96], [80, 87, 120], [96, 104, 144], [112, 121, 168], [128, 139, 192], [160, 174, 240],
        [192, 208, 288], [224, 243, 336], [256, 278, 384], [320, 348, 480], [384, 417, 576], [448, 487, 672],
        [512, 557, 768], [640, 696, 960], [768, 835, 1152], [896, 975, 1344], [1024, 1114, 1536],
        [1152, 1253, 1728], [1280, 1393, 1920],
    ]

    public struct DolbyFrame: Sendable, Equatable {
        public var data: [UInt8]
        /// AC-3 or independent E-AC-3 substream (starts a sample).
        public var independent: Bool
        /// Samples per frame (AC-3 1536, E-AC-3 256 per block).
        public var samples: Int
        public var sampleRate: Int
    }

    /// PES unit of a Blu-ray track with an AC-3 core that is a core frame. `stream_id_extension`:
    /// TrueHD (stream_type 0x83) 0x76 for the core, 0x72 for TrueHD; E-AC-3 (0x84) 0x71 for the
    /// core, 0x72 for the dependent substream. Without an extension the start decides: AC-3 sync
    /// `0B 77` with a valid AC-3 header (bsid <= 10); TrueHD starts with a check nibble and length,
    /// E-AC-3 has bsid 16.
    public static func ac3Core(_ e: PESUnit) -> Bool {
        if let x = e.extensionValue { return x == 0x76 || x == 0x71 }
        let b = e.data
        return b.count >= 6 && b[0] == 0x0B && b[1] == 0x77 && b[5] >> 3 <= 10 && b[4] >> 6 < 3
    }

    /// `stream_id_extension` from the PES extension (ISO 13818-1, 2.4.3.7), or `nil`.
    static func streamIdExtension(_ d: [UInt8], header: Int) -> UInt8? {
        let f = d[7]
        guard f & 1 != 0 else { return nil }
        var i = 9
        if f & 0xC0 == 0x80 { i += 5 } else if f & 0xC0 == 0xC0 { i += 10 }
        if f & 0x20 != 0 { i += 6 }
        if f & 0x10 != 0 { i += 3 }
        if f & 0x08 != 0 { i += 1 }
        if f & 0x04 != 0 { i += 1 }
        if f & 0x02 != 0 { i += 2 }
        guard i < header else { return nil }
        let e = d[i]
        i += 1
        if e & 0x80 != 0 { i += 16 }
        if e & 0x40 != 0 { guard i < header else { return nil }; i += 1 + Int(d[i]) }
        if e & 0x20 != 0 { i += 2 }
        if e & 0x10 != 0 { i += 2 }
        guard e & 0x01 != 0, i + 1 < header, d[i + 1] & 0x80 == 0 else { return nil }
        return d[i + 1] & 0x7F
    }

    /// Consecutive AC-3 and E-AC-3 syncframes.
    public static func dolbyFrame(_ b: [UInt8]) -> [DolbyFrame] {
        var r: [DolbyFrame] = []
        var i = 0
        while i + 6 <= b.count {
            guard b[i] == 0x0B, b[i + 1] == 0x77 else { i += 1; continue }
            let bsid = b[i + 5] >> 3
            var length = 0, independent = true, samples = 1536, rate = 48000
            if bsid <= 10 {
                let fscod = Int(b[i + 4] >> 6), code = Int(b[i + 4] & 0x3F)
                guard fscod < 3, code / 2 < ac3Words.count else { i += 1; continue }
                var w = ac3Words[code / 2][fscod]
                if fscod == 1, code & 1 == 1 { w += 1 }
                length = w * 2
                rate = [48000, 44100, 32000][fscod]
            } else if bsid <= 16 {
                let strmtyp = b[i + 2] >> 6
                length = ((Int(b[i + 2] & 7) << 8 | Int(b[i + 3])) + 1) * 2
                independent = strmtyp != 1
                let fscod = Int(b[i + 4] >> 6)
                let blocks = fscod == 3 ? 6 : [1, 2, 3, 6][Int(b[i + 4] >> 4 & 3)]
                samples = 256 * blocks
                rate = fscod == 3 ? [24000, 22050, 16000, 0][Int(b[i + 4] >> 4 & 3)] : [48000, 44100, 32000][fscod]
            } else { i += 1; continue }
            guard length > 6, i + length <= b.count else { break }
            r.append(DolbyFrame(data: Array(b[i..<(i + length)]), independent: independent, samples: samples, sampleRate: rate))
            i += length
        }
        return r
    }

    public struct ADTSFrame: Sendable, Equatable {
        public var raw: [UInt8]
        /// Audio Object Type (profile + 1), sample rate index, channel configuration.
        public var objectType: Int
        public var rateIndex: Int
        public var channels: Int
    }

    public static let aacRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// AAC frames from ADTS (ISO/IEC 13818-7, 6.2), without the headers.
    public static func adts(_ b: [UInt8]) -> [ADTSFrame] {
        var r: [ADTSFrame] = []
        var i = 0
        while i + 7 <= b.count {
            guard b[i] == 0xFF, b[i + 1] & 0xF6 == 0xF0 else { i += 1; continue }
            let withoutCRC = b[i + 1] & 1 == 1
            let length = Int(b[i + 3] & 3) << 11 | Int(b[i + 4]) << 3 | Int(b[i + 5] >> 5)
            let header = withoutCRC ? 7 : 9
            guard length > header, i + length <= b.count else { break }
            r.append(ADTSFrame(raw: Array(b[(i + header)..<(i + length)]), objectType: Int(b[i + 2] >> 6) + 1,
                                rateIndex: Int(b[i + 2] >> 2 & 0xF), channels: Int(b[i + 2] & 1) << 2 | Int(b[i + 3] >> 6)))
            i += length
        }
        return r
    }
}
