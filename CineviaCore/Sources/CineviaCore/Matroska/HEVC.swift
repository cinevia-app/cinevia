/// Color information from the VUI of the HEVC SPS (ITU-T H.265, 7.3.2.2 and E.2.1), for files whose
/// container carries no `Colour` information. Reads only up to the VUI's color description.
enum HEVC {
    /// Extracts the SPS from hvcC (ISO/IEC 14496-15, 8.3.3) and parses it.
    static func color(hvcC b: [UInt8]) -> Color? {
        guard b.count >= 23, b[0] == 1 else { return nil }
        var i = 23
        for _ in 0..<Int(b[22]) {
            guard i + 3 <= b.count else { return nil }
            let type = b[i] & 0x3F
            let count = Int(b[i + 1]) << 8 | Int(b[i + 2])
            i += 3
            for _ in 0..<count {
                guard i + 2 <= b.count else { return nil }
                let n = Int(b[i]) << 8 | Int(b[i + 1])
                i += 2
                guard i + n <= b.count else { return nil }
                if type == 33, n > 2, let f = color(sps: Array(b[(i + 2)..<(i + n)])) { return f }
                i += n
            }
        }
        return nil
    }

    /// `sps` without the 2-byte NAL header, with emulation prevention bytes.
    static func color(sps raw: [UInt8]) -> Color? { vui(sps: raw).color }

    /// Pixel aspect ratio (aspect_ratio_idc, table E-1 in H.264 and H.265), index 1 through 16.
    static let pixelRatios: [(Int, Int)] = [(0, 0), (1, 1), (12, 11), (10, 11), (16, 11), (40, 33), (24, 11), (20, 11), (32, 11),
                                                    (80, 33), (18, 11), (15, 11), (64, 33), (160, 99), (4, 3), (3, 2), (2, 1)]

    /// aspect_ratio_idc and, for 255, the two 16-bit values; nil for an unknown value or 0.
    static func pixelRatio(_ r: inout BitReader) -> (Int, Int)? {
        let idc = r.bits(8)
        if idc == 255 {
            let w = r.bits(16), h = r.bits(16)
            return w > 0 && h > 0 ? (w, h) : nil
        }
        return idc > 0 && idc < pixelRatios.count ? pixelRatios[idc] : nil
    }

    /// Pixel aspect ratio and color information from the SPS's VUI.
    static func vui(sps raw: [UInt8]) -> (sar: (Int, Int)?, color: Color?) {
        var r = BitReader(withoutEmulation(raw))
        r.skip(4)                       // sps_video_parameter_set_id
        let maxSub = r.bits(3)                  // sps_max_sub_layers_minus1
        r.skip(1)                       // temporal_id_nesting
        // profile_tier_level(1, maxSub)
        r.skip(88 + 8)                  // general_* and general_level_idc
        var profile = [Bool](), level = [Bool]()
        for _ in 0..<maxSub { profile.append(r.bit()); level.append(r.bit()) }
        if maxSub > 0 { for _ in maxSub..<8 { r.skip(2) } }
        for k in 0..<maxSub {
            if profile[k] { r.skip(88) }
            if level[k] { r.skip(8) }
        }
        _ = r.ue()                              // sps_seq_parameter_set_id
        let chroma = r.ue()
        if chroma == 3 { r.skip(1) }
        _ = r.ue(); _ = r.ue()                  // width, height
        if r.bit() { for _ in 0..<4 { _ = r.ue() } }   // conformance_window
        let depth = r.ue() + 8                  // bit_depth_luma
        _ = r.ue()                              // bit_depth_chroma
        let pocBits = r.ue() + 4                // log2_max_pic_order_cnt_lsb
        let all = r.bit()                      // sub_layer_ordering_info_present
        for _ in (all ? 0 : maxSub)...maxSub { _ = r.ue(); _ = r.ue(); _ = r.ue() }
        for _ in 0..<6 { _ = r.ue() }           // block sizes, transform depths
        if r.bit(), r.bit() { scalingLists(&r) }
        r.skip(2)                       // amp, sample_adaptive_offset
        if r.bit() {                            // pcm_enabled
            r.skip(8); _ = r.ue(); _ = r.ue(); r.skip(1)
        }
        let rps = r.ue()
        guard rps <= 64 else { return (nil, nil) }
        var deltas: [Int] = []
        for k in 0..<rps { deltas.append(shortTermRPS(&r, k, deltas)) }
        if r.bit() {                            // long_term_ref_pics_present
            let n = r.ue()
            guard n <= 32 else { return (nil, nil) }
            for _ in 0..<n { r.skip(pocBits + 1) }
        }
        r.skip(2)                       // temporal_mvp, strong_intra_smoothing
        guard r.bit() else { return (nil, nil) }   // vui_parameters_present
        var sar: (Int, Int)?
        if r.bit() { sar = pixelRatio(&r) }  // aspect_ratio_info_present
        if r.overflow { return (nil, nil) }
        if r.bit() { r.skip(1) }        // overscan
        guard r.bit() else { return (sar, nil) }   // video_signal_type_present
        r.skip(3)                       // video_format
        let full = r.bit()
        guard r.bit() else { return (sar, nil) }   // colour_description_present
        let prim = UInt64(r.bits(8)), trans = UInt64(r.bits(8)), mat = UInt64(r.bits(8))
        guard !r.overflow else { return (sar, nil) }
        return (sar, Color(matrix: mat == 2 ? nil : mat, bitsPerChannel: UInt64(depth), range: full ? 2 : 1,
                     transfer: trans == 2 ? nil : trans, primaryColors: prim == 2 ? nil : prim, fromBitstream: true))
    }

    static func scalingLists(_ r: inout BitReader) {
        for size in 0..<4 {
            var matrix = 0
            while matrix < 6 {
                if !r.bit() { _ = r.ue() } else {
                    let n = min(64, 1 << (4 + (size << 1)))
                    if size > 1 { _ = r.se() }
                    for _ in 0..<n { _ = r.se() }
                }
                matrix += size == 3 ? 3 : 1
            }
        }
    }

    /// st_ref_pic_set (7.3.7); returns NumDeltaPocs of this set.
    static func shortTermRPS(_ r: inout BitReader, _ idx: Int, _ previous: [Int]) -> Int {
        if idx != 0, r.bit() {                  // inter_ref_pic_set_prediction
            r.skip(1); _ = r.ue()       // delta_rps_sign, abs_delta_rps_minus1
            let ref = previous[idx - 1]
            var n = 0
            for _ in 0...ref {
                let used = r.bit()
                if used || r.bit() { n += 1 }
            }
            return n
        }
        let neg = r.ue(), pos = r.ue()
        guard neg <= 16, pos <= 16 else { return 0 }
        for _ in 0..<(neg + pos) { _ = r.ue(); r.skip(1) }
        return neg + pos
    }

    static func withoutEmulation(_ b: [UInt8]) -> [UInt8] {
        var r: [UInt8] = []
        r.reserveCapacity(b.count)
        var zeros = 0
        for x in b {
            if zeros >= 2, x == 3 { zeros = 0; continue }
            zeros = x == 0 ? zeros + 1 : 0
            r.append(x)
        }
        return r
    }
}

/// Bits from the front, with Exp-Golomb. Past the end: zeros and `overflow`.
struct BitReader {
    let b: [UInt8]
    var pos = 0
    var overflow = false
    init(_ b: [UInt8]) { self.b = b }

    mutating func bit() -> Bool {
        let i = pos >> 3
        pos += 1
        guard i < b.count else { overflow = true; return false }
        return b[i] >> (7 - UInt8((pos - 1) & 7)) & 1 == 1
    }

    mutating func bits(_ n: Int) -> Int {
        var v = 0
        for _ in 0..<n { v = v << 1 | (bit() ? 1 : 0) }
        return v
    }

    mutating func skip(_ n: Int) {
        pos += n
        if pos > b.count * 8 { overflow = true }
    }

    mutating func ue() -> Int {
        var zeros = 0
        while !bit() {
            zeros += 1
            if zeros > 31 || overflow { overflow = true; return 0 }
        }
        return zeros == 0 ? 0 : (1 << zeros) - 1 + bits(zeros)
    }

    mutating func se() -> Int {
        let k = ue()
        return k & 1 == 1 ? (k + 1) / 2 : -(k / 2)
    }
}

extension MatroskaTrack {
    /// Dolby Vision profile from the BlockAdditionMapping (dvcC/dvvC/dvwC, DOVIDecoderConfigurationRecord).
    public var doviProfile: Int? {
        let types: Set<UInt64> = [0x6476_6343, 0x6476_7643, 0x6476_7743]   // 'dvcC', 'dvvC', 'dvwC'
        guard let z = additions.first(where: { $0.type.map(types.contains) ?? false }), let d = z.data, d.count >= 4 else { return nil }
        return Int(d[2] >> 1)
    }

    /// HEVC profile from hvcC (1 Main, 2 Main 10), H.264 profile from avcC (66, 77, 100, 110 ...).
    public var profileNumber: Int? {
        guard let cp = codecPrivate, cp.count >= 4, cp[0] == 1 else { return nil }
        switch codecID {
        case "V_MPEGH/ISO/HEVC": return Int(cp[1] & 0x1F)
        case "V_MPEG4/ISO/AVC": return Int(cp[1])
        default: return nil
        }
    }
}
