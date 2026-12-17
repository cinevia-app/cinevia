/// Farbangaben aus der VUI des HEVC-SPS (ITU-T H.265, 7.3.2.2 und E.2.1), fuer Dateien, deren
/// Container keine `Colour`-Angaben traegt. Liest nur bis zur Farbbeschreibung der VUI.
enum HEVC {
    /// SPS aus hvcC (ISO/IEC 14496-15, 8.3.3) holen und auswerten.
    static func farbe(hvcC b: [UInt8]) -> Farbe? {
        guard b.count >= 23, b[0] == 1 else { return nil }
        var i = 23
        for _ in 0..<Int(b[22]) {
            guard i + 3 <= b.count else { return nil }
            let typ = b[i] & 0x3F
            let anzahl = Int(b[i + 1]) << 8 | Int(b[i + 2])
            i += 3
            for _ in 0..<anzahl {
                guard i + 2 <= b.count else { return nil }
                let n = Int(b[i]) << 8 | Int(b[i + 1])
                i += 2
                guard i + n <= b.count else { return nil }
                if typ == 33, n > 2, let f = farbe(sps: Array(b[(i + 2)..<(i + n)])) { return f }
                i += n
            }
        }
        return nil
    }

    /// `sps` ohne den 2-Byte-NAL-Kopf, mit Emulation-Prevention-Bytes.
    static func farbe(sps roh: [UInt8]) -> Farbe? { vui(sps: roh).farbe }

    /// Seitenverhaeltnis der Bildpunkte (aspect_ratio_idc, Tabelle E-1 in H.264 und H.265), Index 1 bis 16.
    static let pixelVerhaeltnisse: [(Int, Int)] = [(0, 0), (1, 1), (12, 11), (10, 11), (16, 11), (40, 33), (24, 11), (20, 11), (32, 11),
                                                    (80, 33), (18, 11), (15, 11), (64, 33), (160, 99), (4, 3), (3, 2), (2, 1)]

    /// aspect_ratio_idc und bei 255 die beiden 16-Bit-Werte; nil bei unbekanntem Wert oder 0.
    static func pixelVerhaeltnis(_ r: inout Bitleser) -> (Int, Int)? {
        let idc = r.bits(8)
        if idc == 255 {
            let w = r.bits(16), h = r.bits(16)
            return w > 0 && h > 0 ? (w, h) : nil
        }
        return idc > 0 && idc < pixelVerhaeltnisse.count ? pixelVerhaeltnisse[idc] : nil
    }

    /// Seitenverhaeltnis der Bildpunkte und Farbangaben aus der VUI des SPS.
    static func vui(sps roh: [UInt8]) -> (sar: (Int, Int)?, farbe: Farbe?) {
        var r = Bitleser(ohneEmulation(roh))
        r.ueberspringe(4)                       // sps_video_parameter_set_id
        let maxSub = r.bits(3)                  // sps_max_sub_layers_minus1
        r.ueberspringe(1)                       // temporal_id_nesting
        // profile_tier_level(1, maxSub)
        r.ueberspringe(88 + 8)                  // general_* und general_level_idc
        var profil = [Bool](), stufe = [Bool]()
        for _ in 0..<maxSub { profil.append(r.bit()); stufe.append(r.bit()) }
        if maxSub > 0 { for _ in maxSub..<8 { r.ueberspringe(2) } }
        for k in 0..<maxSub {
            if profil[k] { r.ueberspringe(88) }
            if stufe[k] { r.ueberspringe(8) }
        }
        _ = r.ue()                              // sps_seq_parameter_set_id
        let chroma = r.ue()
        if chroma == 3 { r.ueberspringe(1) }
        _ = r.ue(); _ = r.ue()                  // Breite, Hoehe
        if r.bit() { for _ in 0..<4 { _ = r.ue() } }   // conformance_window
        let tiefe = r.ue() + 8                  // bit_depth_luma
        _ = r.ue()                              // bit_depth_chroma
        let pocBits = r.ue() + 4                // log2_max_pic_order_cnt_lsb
        let alle = r.bit()                      // sub_layer_ordering_info_present
        for _ in (alle ? 0 : maxSub)...maxSub { _ = r.ue(); _ = r.ue(); _ = r.ue() }
        for _ in 0..<6 { _ = r.ue() }           // Blockgroessen, Transformationstiefen
        if r.bit(), r.bit() { skalierungslisten(&r) }
        r.ueberspringe(2)                       // amp, sample_adaptive_offset
        if r.bit() {                            // pcm_enabled
            r.ueberspringe(8); _ = r.ue(); _ = r.ue(); r.ueberspringe(1)
        }
        let rps = r.ue()
        guard rps <= 64 else { return (nil, nil) }
        var deltas: [Int] = []
        for k in 0..<rps { deltas.append(kurzzeitRPS(&r, k, deltas)) }
        if r.bit() {                            // long_term_ref_pics_present
            let n = r.ue()
            guard n <= 32 else { return (nil, nil) }
            for _ in 0..<n { r.ueberspringe(pocBits + 1) }
        }
        r.ueberspringe(2)                       // temporal_mvp, strong_intra_smoothing
        guard r.bit() else { return (nil, nil) }   // vui_parameters_present
        var sar: (Int, Int)?
        if r.bit() { sar = pixelVerhaeltnis(&r) }  // aspect_ratio_info_present
        if r.ueberlauf { return (nil, nil) }
        if r.bit() { r.ueberspringe(1) }        // overscan
        guard r.bit() else { return (sar, nil) }   // video_signal_type_present
        r.ueberspringe(3)                       // video_format
        let voll = r.bit()
        guard r.bit() else { return (sar, nil) }   // colour_description_present
        let prim = UInt64(r.bits(8)), trans = UInt64(r.bits(8)), mat = UInt64(r.bits(8))
        guard !r.ueberlauf else { return (sar, nil) }
        return (sar, Farbe(matrix: mat == 2 ? nil : mat, bitsJeKanal: UInt64(tiefe), bereich: voll ? 2 : 1,
                     transfer: trans == 2 ? nil : trans, primaerfarben: prim == 2 ? nil : prim, ausBitstrom: true))
    }

    static func skalierungslisten(_ r: inout Bitleser) {
        for groesse in 0..<4 {
            var matrix = 0
            while matrix < 6 {
                if !r.bit() { _ = r.ue() } else {
                    let n = min(64, 1 << (4 + (groesse << 1)))
                    if groesse > 1 { _ = r.se() }
                    for _ in 0..<n { _ = r.se() }
                }
                matrix += groesse == 3 ? 3 : 1
            }
        }
    }

    /// st_ref_pic_set (7.3.7); liefert NumDeltaPocs dieses Satzes.
    static func kurzzeitRPS(_ r: inout Bitleser, _ idx: Int, _ vorige: [Int]) -> Int {
        if idx != 0, r.bit() {                  // inter_ref_pic_set_prediction
            r.ueberspringe(1); _ = r.ue()       // delta_rps_sign, abs_delta_rps_minus1
            let ref = vorige[idx - 1]
            var n = 0
            for _ in 0...ref {
                let benutzt = r.bit()
                if benutzt || r.bit() { n += 1 }
            }
            return n
        }
        let neg = r.ue(), pos = r.ue()
        guard neg <= 16, pos <= 16 else { return 0 }
        for _ in 0..<(neg + pos) { _ = r.ue(); r.ueberspringe(1) }
        return neg + pos
    }

    static func ohneEmulation(_ b: [UInt8]) -> [UInt8] {
        var r: [UInt8] = []
        r.reserveCapacity(b.count)
        var nullen = 0
        for x in b {
            if nullen >= 2, x == 3 { nullen = 0; continue }
            nullen = x == 0 ? nullen + 1 : 0
            r.append(x)
        }
        return r
    }
}

/// Bits von vorn, mit Exp-Golomb. Hinter dem Ende Nullen und `ueberlauf`.
struct Bitleser {
    let b: [UInt8]
    var pos = 0
    var ueberlauf = false
    init(_ b: [UInt8]) { self.b = b }

    mutating func bit() -> Bool {
        let i = pos >> 3
        pos += 1
        guard i < b.count else { ueberlauf = true; return false }
        return b[i] >> (7 - UInt8((pos - 1) & 7)) & 1 == 1
    }

    mutating func bits(_ n: Int) -> Int {
        var v = 0
        for _ in 0..<n { v = v << 1 | (bit() ? 1 : 0) }
        return v
    }

    mutating func ueberspringe(_ n: Int) {
        pos += n
        if pos > b.count * 8 { ueberlauf = true }
    }

    mutating func ue() -> Int {
        var nullen = 0
        while !bit() {
            nullen += 1
            if nullen > 31 || ueberlauf { ueberlauf = true; return 0 }
        }
        return nullen == 0 ? 0 : (1 << nullen) - 1 + bits(nullen)
    }

    mutating func se() -> Int {
        let k = ue()
        return k & 1 == 1 ? (k + 1) / 2 : -(k / 2)
    }
}

extension MatroskaSpur {
    /// Dolby-Vision-Profil aus dem BlockAdditionMapping (dvcC/dvvC/dvwC, DOVIDecoderConfigurationRecord).
    public var doviProfil: Int? {
        let typen: Set<UInt64> = [0x6476_6343, 0x6476_7643, 0x6476_7743]   // 'dvcC', 'dvvC', 'dvwC'
        guard let z = zusaetze.first(where: { $0.typ.map(typen.contains) ?? false }), let d = z.daten, d.count >= 4 else { return nil }
        return Int(d[2] >> 1)
    }

    /// HEVC-Profil aus hvcC (1 Main, 2 Main 10), H.264-Profil aus avcC (66, 77, 100, 110 ...).
    public var profilNummer: Int? {
        guard let cp = codecPrivate, cp.count >= 4, cp[0] == 1 else { return nil }
        switch codecID {
        case "V_MPEGH/ISO/HEVC": return Int(cp[1] & 0x1F)
        case "V_MPEG4/ISO/AVC": return Int(cp[1])
        default: return nil
        }
    }
}
