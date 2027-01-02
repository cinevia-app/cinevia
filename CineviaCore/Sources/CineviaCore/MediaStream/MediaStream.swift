/// Technical details of loose streams: MPEG transport stream (TS with 188, M2TS with 192 bytes per packet) and
/// MPEG program stream (VOB, MPG). Reads only the start and end of the file: tracks from PAT/PMT or the
/// PES identifiers, duration from the video's PTS span, resolution and frame rate from the SPS or
/// sequence header, channels from the first AC-3, E-AC-3 or LPCM frame.
public struct StreamHeader: Sendable, Equatable {
    public enum Format: Sendable, Equatable {
        /// `packet` 188 (TS) or 192 (M2TS, with a 4-byte timestamp before it).
        case transportStream(packet: Int)
        case programStream
    }

    public var format: Format
    /// Seconds from the first to past the last PTS of the video (otherwise of the first track with PTS).
    public var duration: Double?
    public var tracks: [StreamTrack] = []
}

public struct StreamTrack: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case video, audio, subtitles, other }

    /// PID in the transport stream; in the program stream the stream ID (`0xE0`, `0xC0`) or, for
    /// `private_stream_1`, the substream ID (`0x80` AC-3, `0xA0` LPCM, `0x20` subtitles).
    public var identifier: Int
    public var kind: Kind
    /// `h264`, `hevc`, `mpeg2`, `mpeg1`, `vc1`, `ac3`, `eac3`, `dts`, `dtshd`, `truehd`, `pcm`,
    /// `mp2`, `aac`, `pgs`, `textst`, `dvbsub`, `vobsub`, `teletext`; otherwise `0x..` (stream_type).
    public var format: String
    /// ISO 639-2 from the PMT's language descriptor (as in the stream, so also `deu`).
    public var language: String?
    public var video: Video?
    public var channels: Int?
    /// For `truehd` and `dtshd` on Blu-ray: the embedded core (`ac3`, `dts`); for `eac3` if
    /// the stream starts with an AC-3 frame (Blu-ray, stream_type 0x84).
    public var core: String?

    public struct Video: Sendable, Equatable {
        public var width = 0
        public var height = 0
        public var frameRate: Double?
        public var interlaced: Bool?
        /// profile_idc (H.264, HEVC) or the profile from the sequence extension (MPEG-2: 4 = main).
        public var profile: Int?
        public var bitDepth: Int?
        /// transfer_characteristics of the VUI (16 = PQ, 18 = HLG).
        public var transfer: Int?
        /// Soft 3:2 pulldown (MPEG-2 `repeat_first_field`, H.264 `pic_struct`); nil: cannot be determined.
        /// Hard pulldown (baked into the picture) is not visible in the header.
        public var pulldown: Bool?
        /// Display size with square pixels (server session 17): H.264/HEVC from the
        /// sample aspect ratio in the VUI, MPEG-2 from aspect_ratio_information. nil if not specified.
        public var displayWidth: Int?
        public var displayHeight: Int?

        /// Display size from the sample aspect ratio (w:h); 1:1 gives the picture size.
        mutating func pixel(_ sar: (Int, Int)?) {
            guard let (w, h) = sar, w > 0, h > 0, width > 0, height > 0 else { return }
            displayWidth = Int((Double(width) * Double(w) / Double(h)).rounded())
            displayHeight = height
        }
    }
}

public enum MediaStream {
    /// How much the header reader reads from the start and from the end.
    static let start = 6 << 20, end = 2 << 20

    /// `nil` if the file is neither a transport stream nor a program stream.
    public static func header(_ d: any RangeReader) async throws -> StreamHeader? {
        let n = d.size
        guard n >= 188 else { return nil }
        let front = try await d.readInto(0..<min(n, UInt64(start)))
        let backFrom = n > UInt64(start + end) ? n - UInt64(end) : min(n, UInt64(start))
        let back = backFrom < n ? try await d.readInto(backFrom..<n) : []
        if let (packet, start) = packetSize(front) {
            var l = TSReader(packet: packet)
            l.readInto(front, fromPoint: start, front: true)
            if !back.isEmpty {
                // First packet in the back piece: the distance to the start is a multiple of the packet size
                let offset = Int((UInt64(packet) - (backFrom - UInt64(start)) % UInt64(packet)) % UInt64(packet))
                l.readInto(back, fromPoint: offset, front: false)
            }
            return l.result()
        }
        guard front.count >= 4, front[0] == 0, front[1] == 0, front[2] == 1, front[3] == 0xBA else { return nil }
        var l = PSReader()
        l.readInto(front, front: true)
        if !back.isEmpty { l.readInto(back, front: false) }
        return l.result()
    }

    /// Packet size and first sync byte: 0x47 in five consecutive packets.
    static func packetSize(_ b: [UInt8]) -> (Int, Int)? {
        for packet in [188, 192] {
            let o = packet == 192 ? 4 : 0
            for start in 0..<min(packet, max(0, b.count - 5 * packet)) {
                if (0..<5).allSatisfy({ b[start + o + $0 * packet] == 0x47 }) { return (packet, start) }
            }
        }
        return nil
    }

    // MARK: Shared

    /// 33-bit timestamp from 5 bytes (PES header).
    static func pts(_ b: [UInt8], _ i: Int) -> Int64? {
        guard i + 5 <= b.count, b[i] & 1 == 1, b[i + 2] & 1 == 1, b[i + 4] & 1 == 1 else { return nil }
        return Int64(b[i] >> 1 & 7) << 30 | Int64(b[i + 1]) << 22 | Int64(b[i + 2] >> 1) << 15
            | Int64(b[i + 3]) << 7 | Int64(b[i + 4] >> 1)
    }

    /// First and last PTS plus the PTS from the start (for the frame rate) per track.
    struct Times {
        var first: Int64?
        var last: Int64?
        var front: [Int64] = []

        mutating func remember(_ p: Int64, front isFront: Bool) {
            if isFront {
                if first == nil { first = p }
                if front.count < 200 { front.append(p) }
                if last == nil || p > last! { last = p }
            } else if let e = first {
                // Wraparound of the 33 bits between start and end
                let q = p < e ? p + (1 << 33) : p
                if last == nil || q > last! { last = q }
            }
        }

        /// Frame rate from the mean spacing of the sorted PTS from the start (frames arrive reordered,
        /// some muxers round the PTS to whole milliseconds, so the spacing varies).
        var frameRate: Double? {
            // the last ones in the window still have gaps: their neighbors only come afterwards
            let all = Set(front).sorted()
            let s = all.prefix(all.count * 3 / 4)
            guard s.count >= 8, let a = s.first, let e = s.last, e > a else { return nil }
            return MediaStream.usual(90000 * Double(s.count - 1) / Double(e - a))
        }
    }

    static func usual(_ r: Double) -> Double {
        for u in [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60] where abs(r - u) / u < 0.004 { return u }
        return (r * 1000).rounded() / 1000
    }

    static func duration(_ z: Times?, frameRate: Double?) -> Double? {
        guard let z, let e = z.first, let l = z.last, l > e else { return nil }
        let s = Double(l - e) / 90000 + (frameRate.map { 1 / $0 } ?? 0)
        return (s * 1000).rounded() / 1000
    }

    /// Channels from the first AC-3 or E-AC-3 frame (A/52, 5.4.2 and E.1.2.2).
    static func ac3Channels(_ b: [UInt8]) -> Int? {
        var i = 0
        while i + 8 < b.count {
            guard b[i] == 0x0B, b[i + 1] == 0x77 else { i += 1; continue }
            let bsid = b[i + 5] >> 3
            var r = BitReader(Array(b[(i + 2)..<min(b.count, i + 16)]))
            let acmod: Int, lfe: Bool
            if bsid <= 10 {
                r.skip(16 + 8 + 5 + 3)  // crc1, fscod/frmsizecod, bsid, bsmod
                acmod = r.bits(3)
                if acmod & 1 != 0, acmod != 1 { r.skip(2) }   // cmixlev
                if acmod & 4 != 0 { r.skip(2) }               // surmixlev
                if acmod == 2 { r.skip(2) }                   // dsurmod
                lfe = r.bit()
            } else if bsid <= 16 {
                r.skip(2 + 3 + 11 + 2 + 2)  // strmtyp, substreamid, frmsiz, fscod, fscod2/numblkscod
                acmod = r.bits(3)
                lfe = r.bit()
            } else { i += 2; continue }
            guard !r.overflow else { return nil }
            return [2, 1, 2, 3, 3, 4, 4, 5][acmod] + (lfe ? 1 : 0)
        }
        return nil
    }

    /// Index of the first occurrence of `pattern` from `i`.
    static func search(_ b: [UInt8], _ pattern: [UInt8], fromPoint i: Int = 0) -> Int? {
        guard pattern.count > 0, b.count >= pattern.count else { return nil }
        var j = i
        while j + pattern.count <= b.count {
            if b[j] == pattern[0], Array(b[j..<(j + pattern.count)]) == pattern { return j }
            j += 1
        }
        return nil
    }

    /// Channels from DTS: with a DTS-HD extension (ExSS) its total count, otherwise the core
    /// (ETSI TS 102 114, 5.3.1 and 7.4/7.5).
    static func dtsChannels(_ b: [UInt8]) -> Int? { dtsHDChannels(b) ?? dtsCoreChannels(b) }

    static func dtsHDChannels(_ b: [UInt8]) -> Int? {
        guard let x = search(b, [0x64, 0x58, 0x20, 0x25]) else { return nil }
        return exssChannels(Array(b[x...].prefix(512)))
    }

    static func dtsCoreChannels(_ b: [UInt8]) -> Int? {
        guard let i = search(b, [0x7F, 0xFE, 0x80, 0x01]), i + 12 <= b.count else { return nil }
        var r = BitReader(Array(b[(i + 4)..<min(b.count, i + 16)]))
        r.skip(1 + 5 + 1 + 7 + 14)      // FTYPE, SHORT, CPF, NBLKS, FSIZE
        let amode = r.bits(6)
        r.skip(4 + 5 + 1 + 1 + 1 + 1 + 1 + 3 + 1 + 1)   // SFREQ, RATE, MIX, DYNF, TIMEF, AUXF, HDCD, EXT_AUDIO_ID, EXT_AUDIO, ASPF
        let lff = r.bits(2)
        guard !r.overflow, amode < 16 else { return nil }
        return [1, 2, 2, 2, 2, 3, 3, 4, 4, 5, 6, 6, 6, 7, 8, 8][amode] + (lff == 1 || lff == 2 ? 1 : 0)
    }

    /// `nuTotalNumChs` of the first asset in the DTS-HD substream header (from the sync `64 58 20 25`).
    static func exssChannels(_ b: [UInt8]) -> Int? {
        var r = BitReader(b)
        r.skip(32 + 8)
        let index = r.bits(2)
        let wide = r.bit()
        r.skip(wide ? 12 : 8)           // nuExtSSHeaderSize
        r.skip(wide ? 20 : 16)          // nuExtSSFsize
        let isStatic = r.bit()
        var assets = 1
        if isStatic {
            r.skip(2 + 3)
            if r.bit() { r.skip(36) }
            let pres = r.bits(3) + 1
            assets = r.bits(3) + 1
            var masks: [Int] = []
            for _ in 0..<pres { masks.append(r.bits(index + 1)) }
            for m in masks { for ss in 0...index where m >> ss & 1 == 1 { r.skip(8) } }
            if r.bit() {
                r.skip(2)
                let bits = (r.bits(2) + 1) << 2
                let n = r.bits(2) + 1
                r.skip(n * bits)
            }
        }
        for _ in 0..<assets { r.skip(wide ? 20 : 16) }
        r.skip(9 + 3)                    // nuAssetDescriptFsize, nuAssetIndex
        guard isStatic else { return nil }       // no channel count without static fields
        if r.bit() { r.skip(4) }
        if r.bit() { r.skip(24) }
        if r.bit() { r.skip((r.bits(10) + 1) * 8) }
        r.skip(5 + 4)
        let k = r.bits(8) + 1
        return r.overflow ? nil : k
    }

    /// Channels from the TrueHD major sync (`F8 72 6F BA`): the 8-channel presentation, otherwise the 6-channel one.
    static func truehdChannels(_ b: [UInt8]) -> Int? {
        guard let i = search(b, [0xF8, 0x72, 0x6F, 0xBA]), i + 8 <= b.count else { return nil }
        var r = BitReader(Array(b[(i + 4)..<(i + 8)]))
        r.skip(4 + 4 + 2 + 2)
        let six = r.bits(5)
        r.skip(2)
        let eight = r.bits(13)
        // per bit of the assignment: L/R, C, LFE, Ls/Rs, Lvh/Rvh, Lc/Rc, Lrs/Rrs, Cs, Ts, Lsd/Rsd, Lw/Rw, Cvh, LFE2
        let number = [2, 1, 1, 2, 2, 2, 2, 1, 1, 2, 2, 1, 1]
        func count(_ m: Int, _ bits: Int) -> Int { (0..<bits).reduce(0) { $0 + (m >> $1 & 1 == 1 ? number[$1] : 0) } }
        let k = eight != 0 ? count(eight, 13) : count(six, 5)
        return k > 0 ? k : nil
    }

    // MARK: Video

    /// Search for the first sequence header (MPEG-1/2) or SPS (H.264, HEVC).
    static func video(_ b: [UInt8], format: String, fromPoint: Int = 0) -> StreamTrack.Video? {
        var i = fromPoint
        while let s = startcode(b, fromPoint: i) {
            let end = startcode(b, fromPoint: s + 1).map { $0 - 3 } ?? b.count
            defer { i = s + 1 }
            guard s < b.count else { break }
            switch format {
            case "h264" where b[s] & 0x1F == 7:
                if let v = h264(Array(b[(s + 1)..<end])) { return v }
            case "hevc" where b[s] >> 1 & 0x3F == 33 && s + 2 < end:
                if let v = hevc(Array(b[(s + 2)..<end])) { return v }
            case "mpeg2" where b[s] == 0xB3, "mpeg1" where b[s] == 0xB3:
                return mpeg2(b, s)
            default: break
            }
        }
        return nil
    }

    /// Index after the next `00 00 01` from `i`.
    static func startcode(_ b: [UInt8], fromPoint i: Int) -> Int? {
        var j = max(i, 0)
        while j + 3 <= b.count {
            if b[j + 2] > 1 { j += 3; continue }
            if b[j] == 0, b[j + 1] == 0, b[j + 2] == 1 { return j + 3 }
            j += 1
        }
        return nil
    }

    /// H.264 SPS without NAL header (ITU-T H.264, 7.3.2.1.1 and E.1.1).
    static func h264(_ raw: [UInt8]) -> StreamTrack.Video? { h264Read(raw)?.0 }

    /// What the pic timing SEI needs (E.1.1, E.1.2): lengths of the HRD delays, `pic_struct` present?
    struct H264Time: Sendable, Equatable {
        var hrd = false
        var cpb = 0
        var dpb = 0
        var picStruct = false
    }

    static func h264Read(_ raw: [UInt8]) -> (StreamTrack.Video, H264Time?)? {
        var r = BitReader(HEVC.withoutEmulation(raw))
        let profile = r.bits(8)
        r.skip(16)                      // constraint_set, level_idc
        _ = r.ue()                              // seq_parameter_set_id
        var chroma = 1, depth = 8
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
            chroma = r.ue()
            if chroma == 3 { r.skip(1) }
            depth = r.ue() + 8
            _ = r.ue()                          // bit_depth_chroma
            r.skip(1)                   // qpprime_y_zero_transform_bypass
            if r.bit() {                        // seq_scaling_matrix_present
                for k in 0..<(chroma == 3 ? 12 : 8) where r.bit() {
                    var last = 8, next = 8
                    for _ in 0..<(k < 6 ? 16 : 64) where next != 0 {
                        next = (last + r.se() + 256) % 256
                        last = next == 0 ? last : next
                    }
                }
            }
        }
        _ = r.ue()                              // log2_max_frame_num
        switch r.ue() {                         // pic_order_cnt_type
        case 0: _ = r.ue()
        case 1:
            r.skip(1); _ = r.se(); _ = r.se()
            let n = r.ue()
            guard n < 256 else { return nil }
            for _ in 0..<n { _ = r.se() }
        default: break
        }
        _ = r.ue(); r.skip(1)           // max_num_ref_frames, gaps
        let widthMB = r.ue() + 1, heightMB = r.ue() + 1
        let onlyImages = r.bit()                 // frame_mbs_only
        if !onlyImages { r.skip(1) }
        r.skip(1)                       // direct_8x8_inference
        var (left, right, up, down) = (0, 0, 0, 0)
        if r.bit() { (left, right, up, down) = (r.ue(), r.ue(), r.ue(), r.ue()) }
        let unitX = chroma == 1 || chroma == 2 ? 2 : 1
        let unitY = (chroma == 1 ? 2 : 1) * (onlyImages ? 1 : 2)
        var v = StreamTrack.Video(width: widthMB * 16 - unitX * (left + right),
                                height: (onlyImages ? 1 : 2) * heightMB * 16 - unitY * (up + down),
                                interlaced: !onlyImages, profile: profile, bitDepth: depth)
        guard !r.overflow else { return nil }
        guard r.bit() else { return (v, nil) }  // vui_parameters_present
        if r.bit() { v.pixel(HEVC.pixelRatio(&r)) }   // aspect_ratio_info
        if r.bit() { r.skip(1) }        // overscan
        if r.bit() {                            // video_signal_type
            r.skip(4)
            if r.bit() { r.skip(8); v.transfer = r.bits(8); r.skip(8) }
        }
        if r.bit() { _ = r.ue(); _ = r.ue() }   // chroma_loc_info
        if r.bit() {                            // timing_info
            let ticks = r.bits(32), scale = r.bits(32)
            if ticks > 0, scale > 0, !r.overflow { v.frameRate = usual(Double(scale) / Double(2 * ticks)) }
            r.skip(1)                   // fixed_frame_rate
        }
        if v.transfer == 2 { v.transfer = nil }
        var z = H264Time()
        func hrd() {
            let n = r.ue() + 1
            guard n <= 32 else { r.overflow = true; return }
            r.skip(8)
            for _ in 0..<n { _ = r.ue(); _ = r.ue(); r.skip(1) }
            r.skip(5)
            z.cpb = r.bits(5) + 1
            z.dpb = r.bits(5) + 1
            r.skip(5)
        }
        let nal = r.bit()
        if nal { hrd() }
        let vcl = r.bit()
        if vcl { hrd() }
        z.hrd = nal || vcl
        if z.hrd { r.skip(1) }          // low_delay_hrd
        z.picStruct = r.bit()
        guard !r.overflow else {
            var w = StreamTrack.Video(width: v.width, height: v.height, frameRate: v.frameRate, interlaced: v.interlaced, profile: profile,
                                    bitDepth: depth, transfer: v.transfer)
            (w.displayWidth, w.displayHeight) = (v.displayWidth, v.displayHeight)
            return (w, nil)
        }
        return (v, z)
    }

    /// `pic_struct` from the pic timing SEI of an access unit (D.1.3, D.2.3); nil if absent.
    static func picStruct(_ data: [UInt8], _ z: H264Time) -> Int? {
        guard z.picStruct else { return nil }
        for n in TSDemux.nals(data) where n.first.map({ $0 & 0x1F == 6 }) == true {
            let b = HEVC.withoutEmulation(Array(n.dropFirst()))
            var i = 0
            while i + 2 <= b.count {
                var type = 0, size = 0
                while i < b.count, b[i] == 0xFF { type += 255; i += 1 }
                guard i < b.count else { break }
                type += Int(b[i]); i += 1
                while i < b.count, b[i] == 0xFF { size += 255; i += 1 }
                guard i < b.count else { break }
                size += Int(b[i]); i += 1
                if type == 1 {
                    var r = BitReader(Array(b[i..<min(b.count, i + size)]))
                    if z.hrd { r.skip(z.cpb + z.dpb) }
                    let p = r.bits(4)
                    return r.overflow ? nil : p
                }
                i += size
            }
        }
        return nil
    }

    /// It is 3:2 if about every second frame shows three fields. `three`: frames with three
    /// fields, `all`: counted frames; nil under 20 frames.
    static func pulldown(three: Int, all: Int) -> Bool? {
        guard all >= 20 else { return nil }
        let a = Double(three) / Double(all)
        return a > 0.3 && a < 0.7
    }

    /// MPEG-2: share of `repeat_first_field` among progressive frames of an interlaced sequence.
    static func mpeg2Pulldown(_ b: [UInt8]) -> Bool? {
        var p = MPEG2Pictures()
        p.collect(b)
        return p.pulldown
    }

    /// The flags of the first pictures of an MPEG-2 stream, counted while it arrives in pieces: how much video twenty pictures
    /// need depends on the bitrate, so none of it is kept except a start code cut off at the end of a piece.
    struct MPEG2Pictures {
        static let atMost = 120
        private(set) var rest: [UInt8] = []
        private var progressiveSequence: Bool?, all = 0, three = 0, half = 0

        mutating func collect(_ piece: some Collection<UInt8>) {
            guard all < Self.atMost else { return }
            let b = rest + piece
            var i = 0
            while all < Self.atMost, let e = MediaStream.startcode(b, fromPoint: i) {
                // The extension reaches five bytes past its code
                guard e + 5 < b.count else { rest = Array(b[(e - 3)...]); return }
                i = e
                guard b[e] == 0xB5 else { continue }
                if b[e + 1] >> 4 == 1, progressiveSequence == nil { progressiveSequence = b[e + 2] & 0x08 != 0 }
                if b[e + 1] >> 4 == 8 {
                    all += 1
                    if b[e + 5] & 0x80 == 0 { half += 1 }          // progressive_frame 0
                    else if b[e + 4] & 0x02 != 0 { three += 1 }     // repeat_first_field
                }
            }
            rest = Array(b[max(i, b.count - 2)...])
        }

        var pulldown: Bool? {
            // in progressive sequences RFF means frame repetition, not pulldown
            guard progressiveSequence == false else { return progressiveSequence == true && all >= 20 ? false : nil }
            return half > all / 10 ? (all >= 20 ? false : nil) : MediaStream.pulldown(three: three, all: all)
        }
    }

    /// HEVC SPS without NAL header: profile, size, bit depth (7.3.2.2), transfer via `HEVC.color`.
    static func hevc(_ raw: [UInt8]) -> StreamTrack.Video? {
        let b = HEVC.withoutEmulation(raw)
        var r = BitReader(b)
        r.skip(4)
        let maxSub = r.bits(3)
        r.skip(1 + 2 + 1)               // temporal_id_nesting, profile_space, tier
        let profile = r.bits(5)
        r.skip(32 + 48 + 8)             // compatibility, constraint, level
        var profilePresent = [Bool](), levelPresent = [Bool]()
        for _ in 0..<maxSub { profilePresent.append(r.bit()); levelPresent.append(r.bit()) }
        if maxSub > 0 { for _ in maxSub..<8 { r.skip(2) } }
        for k in 0..<maxSub {
            if profilePresent[k] { r.skip(88) }
            if levelPresent[k] { r.skip(8) }
        }
        _ = r.ue()
        let chroma = r.ue()
        if chroma == 3 { r.skip(1) }
        var width = r.ue(), height = r.ue()
        if r.bit() {
            let ex = chroma == 1 || chroma == 2 ? 2 : 1, ey = chroma == 1 ? 2 : 1
            let (l, re, o, u) = (r.ue(), r.ue(), r.ue(), r.ue())
            width -= ex * (l + re); height -= ey * (o + u)
        }
        let depth = r.ue() + 8
        guard !r.overflow, width > 0, height > 0 else { return nil }
        let vui = HEVC.vui(sps: b)
        let t = vui.color.flatMap(\.transfer).map(Int.init)
        var v = StreamTrack.Video(width: width, height: height, interlaced: false, profile: profile, bitDepth: depth, transfer: t)
        v.pixel(vui.sar)
        return v
    }

    /// MPEG-1/2 sequence header at `s` (after `00 00 01`), plus the sequence extension and the first picture coding extension.
    static func mpeg2(_ b: [UInt8], _ s: Int) -> StreamTrack.Video? {
        guard s + 4 < b.count else { return nil }
        var width = Int(b[s + 1]) << 4 | Int(b[s + 2] >> 4)
        var height = Int(b[s + 2] & 0xF) << 8 | Int(b[s + 3])
        let rates: [Double?] = [nil, 23.976, 24, 25, 29.97, 30, 50, 59.94, 60]
        let code = Int(b[s + 4] & 0xF)
        let aspect = Int(b[s + 4] >> 4)        // aspect_ratio_information: 1 square, 2 4:3, 3 16:9, 4 2.21:1
        var v = StreamTrack.Video(frameRate: code < rates.count ? rates[code] : nil, bitDepth: 8)
        var i = s + 1, progressiveSequence: Bool?
        while let e = startcode(b, fromPoint: i), e + 5 < b.count, e - s < 1 << 16 {
            i = e
            if b[e] == 0xB5, b[e + 1] >> 4 == 1 {          // sequence_extension
                v.profile = Int(b[e + 1] & 7)
                progressiveSequence = b[e + 2] & 0x08 != 0
                width |= (Int(b[e + 2] & 1) << 1 | Int(b[e + 3] >> 7)) << 12
                height |= Int(b[e + 3] >> 5 & 3) << 12
                if progressiveSequence == true { break }
            } else if b[e] == 0xB5, b[e + 1] >> 4 == 8, e + 5 < b.count {   // picture_coding_extension
                v.interlaced = b[e + 5] & 0x80 == 0
                break
            }
        }
        if progressiveSequence == true { v.interlaced = false }
        v.width = width
        v.height = height
        let ratio: [Int: Double] = [2: 4.0 / 3, 3: 16.0 / 9, 4: 2.21]
        if aspect == 1 { (v.displayWidth, v.displayHeight) = (width, height) }
        else if let d = ratio[aspect], height > 0 { (v.displayWidth, v.displayHeight) = (Int((Double(height) * d).rounded()), height) }
        return width > 0 && height > 0 ? v : nil
    }
}

// MARK: Transport stream

struct TSReader {
    let packet: Int
    var pmtPIDs: Set<Int> = []
    var tracks: [Int: StreamTrack] = [:]
    var row: [Int] = []
    var psi: [Int: [UInt8]] = [:]
    var times: [Int: MediaStream.Times] = [:]
    /// Payload from the start per track, until video or channels are found.
    var data: [Int: [UInt8]] = [:]
    var done: Set<Int> = []
    var hdmv = false

    init(packet: Int) { self.packet = packet; hdmv = packet == 192 }

    mutating func readInto(_ b: [UInt8], fromPoint start: Int, front: Bool) {
        let o = packet == 192 ? 4 : 0
        var i = start
        while i + packet <= b.count {
            defer { i += packet }
            let p = i + o
            guard b[p] == 0x47 else { continue }
            let pid = Int(b[p + 1] & 0x1F) << 8 | Int(b[p + 2])
            let start = b[p + 1] & 0x40 != 0
            let afc = b[p + 3] >> 4 & 3
            guard afc & 1 != 0 else { continue }
            let use = p + 4 + (afc & 2 != 0 ? 1 + Int(b[p + 4]) : 0)
            guard use < p + 188 else { continue }
            let piece = Array(b[use..<(p + 188)])
            if pid == 0 || pmtPIDs.contains(pid) {
                if front { table(pid, piece, start: start) }
            } else if tracks[pid] != nil {
                pes(pid, piece, start: start, front: front)
            }
        }
    }

    /// Assemble the PSI section (pointer_field at the start), then evaluate the PAT or PMT.
    mutating func table(_ pid: Int, _ s: [UInt8], start: Bool) {
        if start {
            let z = Int(s[0])
            guard 1 + z < s.count else { return }
            psi[pid] = Array(s[(1 + z)...])
        } else if psi[pid] != nil { psi[pid]! += s } else { return }
        guard let t = psi[pid], t.count >= 3 else { return }
        let length = Int(t[1] & 0xF) << 8 | Int(t[2])
        guard t.count >= 3 + length else { return }
        psi[pid] = nil
        let section = Array(t[0..<(3 + length)])
        if pid == 0, section[0] == 0 { pat(section) } else if section[0] == 2 { pmt(section) }
    }

    mutating func pat(_ a: [UInt8]) {
        var i = 8
        while i + 4 <= a.count - 4 {
            let program = Int(a[i]) << 8 | Int(a[i + 1])
            let pid = Int(a[i + 2] & 0x1F) << 8 | Int(a[i + 3])
            if program != 0, pmtPIDs.isEmpty || pmtPIDs.contains(pid) { pmtPIDs.insert(pid); break }
            i += 4
        }
    }

    mutating func pmt(_ a: [UInt8]) {
        guard tracks.isEmpty, a.count >= 16 else { return }
        let infoLength = Int(a[10] & 0xF) << 8 | Int(a[11])
        if descriptors(a, 12, infoLength).registration == "HDMV" { hdmv = true }
        var i = 12 + infoLength
        while i + 5 <= a.count - 4 {
            let type = a[i]
            let pid = Int(a[i + 1] & 0x1F) << 8 | Int(a[i + 2])
            let n = Int(a[i + 3] & 0xF) << 8 | Int(a[i + 4])
            let d = descriptors(a, i + 5, n)
            i += 5 + n
            let (kind, format, core) = kind(type, d)
            guard kind != .other || format != "" else { continue }
            tracks[pid] = StreamTrack(identifier: pid, kind: kind, format: format, language: d.language, core: core)
            row.append(pid)
        }
    }

    struct Descriptors { var language: String?; var registration: String?; var tags: Set<UInt8> = [] }

    func descriptors(_ a: [UInt8], _ fromPoint: Int, _ n: Int) -> Descriptors {
        var d = Descriptors(), i = fromPoint
        while i + 2 <= min(a.count, fromPoint + n) {
            let tag = a[i], l = Int(a[i + 1])
            let w = i + 2
            d.tags.insert(tag)
            if tag == 0x0A, l >= 3, w + 3 <= a.count, a[w..<(w + 3)].allSatisfy({ (0x41...0x5A).contains($0 & 0xDF) }) {
                d.language = String(decoding: a[w..<(w + 3)], as: UTF8.self).lowercased()
            }
            if tag == 0x05, l >= 4, w + 4 <= a.count { d.registration = String(decoding: a[w..<(w + 4)], as: UTF8.self) }
            i = w + l
        }
        return d
    }

    /// stream_type per ISO/IEC 13818-1 table 2-34, Blu-ray (HDMV) and ATSC/DVB descriptors.
    func kind(_ type: UInt8, _ d: Descriptors) -> (StreamTrack.Kind, String, String?) {
        switch type {
        case 0x01: return (.video, "mpeg1", nil)
        case 0x02: return (.video, "mpeg2", nil)
        case 0x1B: return (.video, "h264", nil)
        case 0x24: return (.video, "hevc", nil)
        case 0xEA: return (.video, "vc1", nil)
        case 0x03, 0x04: return (.audio, "mp2", nil)
        case 0x0F, 0x11: return (.audio, "aac", nil)
        case 0x81: return (.audio, "ac3", nil)
        case 0x87: return (.audio, "eac3", nil)
        default: break
        }
        if hdmv {
            switch type {
            case 0x80: return (.audio, "pcm", nil)
            case 0x82: return (.audio, "dts", nil)
            case 0x83: return (.audio, "truehd", "ac3")
            case 0x84, 0xA1: return (.audio, "eac3", nil)
            case 0x85, 0x86, 0xA2: return (.audio, "dtshd", "dts")
            case 0x90: return (.subtitles, "pgs", nil)
            case 0x92: return (.subtitles, "textst", nil)
            default: break
            }
        }
        if type == 0x06 {
            if d.tags.contains(0x6A) || d.registration == "AC-3" { return (.audio, "ac3", nil) }
            if d.tags.contains(0x7A) || d.registration == "EAC3" { return (.audio, "eac3", nil) }
            if d.tags.contains(0x7B) || d.registration?.hasPrefix("DTS") == true { return (.audio, "dts", nil) }
            if d.tags.contains(0x59) { return (.subtitles, "dvbsub", nil) }
            if d.tags.contains(0x56) { return (.subtitles, "teletext", nil) }
        }
        return (.other, "", nil)
    }

    mutating func pes(_ pid: Int, _ s: [UInt8], start: Bool, front: Bool) {
        var use = s[...]
        if start {
            guard s.count >= 9, s[0] == 0, s[1] == 0, s[2] == 1 else { return }
            if s[7] & 0x80 != 0, let p = MediaStream.pts(s, 9) { times[pid, default: .init()].remember(p, front: front) }
            let header = 9 + Int(s[8])
            guard header <= s.count else { return }
            use = s[header...]
        }
        if front, start, tracks[pid]?.kind == .video, headers[pid, default: []].count < 120 { headers[pid, default: []].append(Array(use)) }
        guard front, !done.contains(pid) else { return }
        // A PES is complete when the next one starts: then evaluate it and start collecting anew.
        if start {
            if let old = data[pid], attempts(pid, old) { return }
            data[pid] = Array(use)
        } else if data[pid] != nil {
            data[pid]! += use
            if data[pid]!.count > 1 << 20, attempts(pid, data[pid]!) { return }
        }
        collected[pid, default: 0] += use.count
        if collected[pid]! > 4 << 20 { done.insert(pid); data[pid] = nil }
    }

    var collected: [Int: Int] = [:]
    /// First packet of each video PES from the start (for the pulldown).
    var headers: [Int: [[UInt8]]] = [:]

    func pulldown(_ sp: StreamTrack) -> Bool? {
        let k = headers[sp.identifier] ?? []
        switch sp.format {
        case "mpeg2": return MediaStream.mpeg2Pulldown(k.flatMap { $0 })
        case "h264":
            guard let sps = k.lazy.compactMap({ TSDemux.parameterSets($0, format: "h264").sps }).first,
                  let z = MediaStream.h264Read(Array(sps.dropFirst()))?.1 else { return nil }
            let values = k.compactMap { MediaStream.picStruct($0, z) }
            return MediaStream.pulldown(three: values.filter { $0 == 5 || $0 == 6 }.count, all: values.count)
        default: return nil
        }
    }

    /// Video or channels from a complete PES; `true` if the track is done.
    mutating func attempts(_ pid: Int, _ d: [UInt8]) -> Bool {
        guard var sp = tracks[pid] else { return true }
        switch sp.kind {
        case .video:
            guard let v = MediaStream.video(d, format: sp.format) else { return false }
            sp.video = v
        case .audio:
            switch sp.format {
            case "ac3", "eac3":
                guard let k = MediaStream.ac3Channels(d) else { return false }
                sp.channels = k
                // E-AC-3 on Blu-ray (0x84): starts with an AC-3 frame (bsid <= 10), plus a
                // dependent E-AC-3 substream; the AC-3 part is a core as with TrueHD
                if sp.format == "eac3", d.count > 5, d[0] == 0x0B, d[1] == 0x77, d[5] >> 3 <= 10 { sp.core = "ac3" }
            case "dts":
                guard let k = MediaStream.dtsChannels(d) else { return false }
                sp.channels = k
            case "dtshd":
                // Core and extension are often in separate PES: wait for the extension, remember the core
                guard let k = MediaStream.dtsHDChannels(d) else {
                    if let k = MediaStream.dtsCoreChannels(d) { sp.channels = k; tracks[pid] = sp }
                    return false
                }
                sp.channels = k
            case "truehd":
                // the major sync only comes every few access units: keep collecting
                guard let k = MediaStream.truehdChannels(d) else { return false }
                sp.channels = k
            case "pcm":
                // HDMV LPCM: 4-byte header per PES, channel_assignment in the third byte
                guard d.count >= 4 else { return false }
                sp.channels = [1: 1, 3: 2, 4: 3, 5: 3, 6: 4, 7: 4, 8: 5, 9: 6, 10: 7, 11: 8][Int(d[2] >> 4)]
            default: break
            }
        default: break
        }
        tracks[pid] = sp
        done.insert(pid)
        data[pid] = nil
        return true
    }

    mutating func result() -> StreamHeader? {
        guard !row.isEmpty else { return nil }
        for (pid, d) in data where !done.contains(pid) { _ = attempts(pid, d) }
        var r = StreamHeader(format: .transportStream(packet: packet))
        r.tracks = row.compactMap { tracks[$0] }
        if let i = r.tracks.firstIndex(where: { $0.kind == .video }) {
            let pid = r.tracks[i].identifier
            if r.tracks[i].video == nil { r.tracks[i].video = StreamTrack.Video() }
            if r.tracks[i].video?.frameRate == nil { r.tracks[i].video?.frameRate = times[pid]?.frameRate }
            let pd = pulldown(r.tracks[i]); r.tracks[i].video?.pulldown = pd
            r.duration = MediaStream.duration(times[pid], frameRate: r.tracks[i].video?.frameRate)
        }
        if r.duration == nil, let s = r.tracks.first(where: { times[$0.identifier]?.first != nil }) {
            r.duration = MediaStream.duration(times[s.identifier], frameRate: nil)
        }
        return r
    }
}

// MARK: Program stream

struct PSReader {
    var tracks: [Int: StreamTrack] = [:]
    var row: [Int] = []
    var times: [Int: MediaStream.Times] = [:]
    var data: [Int: [UInt8]] = [:]
    var done: Set<Int> = []
    var checked: [Int: Int] = [:]
    /// Pictures from the start (for the pulldown).
    var images: [Int: MediaStream.MPEG2Pictures] = [:]

    mutating func readInto(_ b: [UInt8], front: Bool) {
        var i = 0
        while let s = MediaStream.startcode(b, fromPoint: i) {
            guard s + 3 <= b.count else { break }
            let id = b[s]
            switch id {
            case 0xBA:                                  // Pack header
                if s + 11 <= b.count, b[s + 1] >> 6 == 1 { i = s + 11 + Int(b[s + 10] & 7) } else { i = s + 9 }
                continue
            case 0xBB, 0xBE, 0xBF, 0xBC:                // System header, padding, private_stream_2, PSM
                i = s + 3 + (Int(b[s + 1]) << 8 | Int(b[s + 2]))
                continue
            case 0xBD, 0xC0...0xEF:
                let length = Int(b[s + 1]) << 8 | Int(b[s + 2])
                let end = min(b.count, s + 3 + length)
                // only MPEG-2 PES (DVD); in the back piece this guards against matches in the middle of payload
                guard length > 0, s + 6 <= b.count, b[s + 3] & 0xC0 == 0x80 else { i = s; continue }
                let header = s + 6 + Int(b[s + 5])
                guard header <= end else { i = s; continue }
                var identifier = Int(id), use = header
                if id == 0xBD {
                    guard header < end else { i = end; continue }
                    identifier = Int(b[header])
                    use = header + (0x20...0x3F ~= identifier ? 1 : 0x80...0x8F ~= identifier ? 4 : 0xA0...0xA7 ~= identifier ? 1 : 4)
                }
                if tracks[identifier] == nil, front, let sp = Self.track(id: id, identifier: identifier) {
                    tracks[identifier] = sp
                    row.append(identifier)
                }
                if tracks[identifier] != nil {
                    if b[s + 4] & 0x80 != 0, let p = MediaStream.pts(b, s + 6) { times[identifier, default: .init()].remember(p, front: front) }
                    if front, use < end {
                        collect(identifier, Array(b[use..<end]))
                        if tracks[identifier]?.kind == .video { images[identifier, default: .init()].collect(b[use..<end]) }
                    }
                }
                i = end
            default:
                i = s
            }
        }
    }

    static func track(id: UInt8, identifier: Int) -> StreamTrack? {
        switch id {
        case 0xE0...0xEF: return StreamTrack(identifier: identifier, kind: .video, format: "mpeg2")
        case 0xC0...0xDF: return StreamTrack(identifier: identifier, kind: .audio, format: "mp2")
        default: break
        }
        switch identifier {
        case 0x20...0x3F: return StreamTrack(identifier: identifier, kind: .subtitles, format: "vobsub")
        case 0x80...0x87: return StreamTrack(identifier: identifier, kind: .audio, format: "ac3")
        case 0x88...0x8F: return StreamTrack(identifier: identifier, kind: .audio, format: "dts")
        case 0xA0...0xA7: return StreamTrack(identifier: identifier, kind: .audio, format: "pcm")
        case 0xC0...0xC7: return StreamTrack(identifier: identifier, kind: .audio, format: "eac3")
        default: return nil
        }
    }

    mutating func collect(_ k: Int, _ d: [UInt8]) {
        guard !done.contains(k), var sp = tracks[k] else { return }
        data[k, default: []] += d
        let all = data[k]!
        switch sp.kind {
        case .video:
            if let v = MediaStream.video(all, format: "mpeg2", fromPoint: checked[k] ?? 0) {
                sp.video = v
                if v.profile == nil { sp.format = "mpeg1" }
            } else if all.count < 1 << 20 { checked[k] = max(0, all.count - 256); return }
        case .audio:
            switch sp.format {
            case "ac3", "eac3":
                guard all.count >= 64 else { return }
                sp.channels = MediaStream.ac3Channels(all)
            case "dts":
                guard all.count >= 64 else { return }
                sp.channels = MediaStream.dtsChannels(all)
            case "pcm":
                // DVD LPCM: frame counter, pointer (2), then emphasis/quantization, frequency/channels
                guard all.count >= 5 else { return }
                sp.channels = Int(all[4] & 7) + 1
            default: break
            }
        default: break
        }
        tracks[k] = sp
        done.insert(k)
        data[k] = nil
    }

    func result() -> StreamHeader? {
        guard !row.isEmpty else { return nil }
        var r = StreamHeader(format: .programStream)
        r.tracks = row.sorted { (tracks[$0]!.kind == .video ? 0 : 1, $0) < (tracks[$1]!.kind == .video ? 0 : 1, $1) }
            .compactMap { tracks[$0] }
        if let i = r.tracks.firstIndex(where: { $0.kind == .video }) {
            let v = r.tracks[i]
            r.duration = MediaStream.duration(times[v.identifier], frameRate: v.video?.frameRate)
            r.tracks[i].video?.pulldown = images[v.identifier]?.pulldown
        }
        if r.duration == nil, let s = r.tracks.first(where: { times[$0.identifier]?.first != nil }) {
            r.duration = MediaStream.duration(times[s.identifier], frameRate: nil)
        }
        return r
    }
}
