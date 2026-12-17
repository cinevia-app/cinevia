/// Technik loser Stroeme: MPEG-Transportstrom (TS mit 188, M2TS mit 192 Byte je Paket) und
/// MPEG-Programmstrom (VOB, MPG). Liest nur Anfang und Ende der Datei: Spuren aus PAT/PMT bzw. den
/// PES-Kennungen, Dauer aus der PTS-Spanne des Videos, Aufloesung und Bildrate aus SPS bzw.
/// Sequenzkopf, Kanaele aus dem ersten AC-3-, E-AC-3- oder LPCM-Rahmen.
public struct StromKopf: Sendable, Equatable {
    public enum Format: Sendable, Equatable {
        /// `paket` 188 (TS) oder 192 (M2TS, mit 4 Byte Zeitstempel davor).
        case transportstrom(paket: Int)
        case programmstrom
    }

    public var format: Format
    /// Sekunden von der ersten bis hinter die letzte PTS des Videos (sonst der ersten Spur mit PTS).
    public var dauer: Double?
    public var spuren: [StromSpur] = []
}

public struct StromSpur: Sendable, Equatable {
    public enum Art: Sendable, Equatable { case video, audio, untertitel, sonstige }

    /// PID im Transportstrom; im Programmstrom die Strom-ID (`0xE0`, `0xC0`) bzw. bei
    /// `private_stream_1` die Unterkennung (`0x80` AC-3, `0xA0` LPCM, `0x20` Untertitel).
    public var kennung: Int
    public var art: Art
    /// `h264`, `hevc`, `mpeg2`, `mpeg1`, `vc1`, `ac3`, `eac3`, `dts`, `dtshd`, `truehd`, `pcm`,
    /// `mp2`, `aac`, `pgs`, `textst`, `dvbsub`, `vobsub`, `teletext`; sonst `0x..` (stream_type).
    public var format: String
    /// ISO 639-2 aus dem Sprach-Deskriptor der PMT (wie im Strom, also auch `deu`).
    public var sprache: String?
    public var video: Video?
    public var kanaele: Int?
    /// Bei `truehd` und `dtshd` auf Blu-ray: der mitgefuehrte Kern (`ac3`, `dts`); bei `eac3`, wenn
    /// der Strom mit einem AC-3-Rahmen beginnt (Blu-ray, stream_type 0x84).
    public var kern: String?

    public struct Video: Sendable, Equatable {
        public var breite = 0
        public var hoehe = 0
        public var bildrate: Double?
        public var zeilensprung: Bool?
        /// profile_idc (H.264, HEVC) bzw. Profil aus der Sequenzerweiterung (MPEG-2: 4 = main).
        public var profil: Int?
        public var bittiefe: Int?
        /// transfer_characteristics der VUI (16 = PQ, 18 = HLG).
        public var transfer: Int?
        /// Weicher 3:2-Pulldown (MPEG-2 `repeat_first_field`, H.264 `pic_struct`); nil: nicht festzustellen.
        /// Harter Pulldown (ins Bild gerechnet) ist im Kopf nicht zu sehen.
        public var pulldown: Bool?
        /// Anzeigegroesse mit quadratischen Bildpunkten (Server-Sitzung 17): H.264/HEVC aus dem
        /// Seitenverhaeltnis der Bildpunkte in der VUI, MPEG-2 aus aspect_ratio_information. nil ohne Angabe.
        public var anzeigeBreite: Int?
        public var anzeigeHoehe: Int?

        /// Anzeige aus dem Seitenverhaeltnis der Bildpunkte (w:h); 1:1 gibt die Bildgroesse.
        mutating func pixel(_ sar: (Int, Int)?) {
            guard let (w, h) = sar, w > 0, h > 0, breite > 0, hoehe > 0 else { return }
            anzeigeBreite = Int((Double(breite) * Double(w) / Double(h)).rounded())
            anzeigeHoehe = hoehe
        }
    }
}

public enum Strom {
    /// So viel liest der Kopf vom Anfang und vom Ende.
    static let anfang = 6 << 20, ende = 2 << 20

    /// `nil`, wenn die Datei weder Transport- noch Programmstrom ist.
    public static func kopf(_ d: any Bereichsleser) async throws -> StromKopf? {
        let n = d.groesse
        guard n >= 188 else { return nil }
        let vorn = try await d.lies(0..<min(n, UInt64(anfang)))
        let hintenAb = n > UInt64(anfang + ende) ? n - UInt64(ende) : min(n, UInt64(anfang))
        let hinten = hintenAb < n ? try await d.lies(hintenAb..<n) : []
        if let (paket, start) = paketgroesse(vorn) {
            var l = TSLeser(paket: paket)
            l.lies(vorn, ab: start, vorn: true)
            if !hinten.isEmpty {
                // Erstes Paket im hinteren Stueck: Abstand zum Anfang ist ein Vielfaches der Paketgroesse
                let versatz = Int((UInt64(paket) - (hintenAb - UInt64(start)) % UInt64(paket)) % UInt64(paket))
                l.lies(hinten, ab: versatz, vorn: false)
            }
            return l.ergebnis()
        }
        guard vorn.count >= 4, vorn[0] == 0, vorn[1] == 0, vorn[2] == 1, vorn[3] == 0xBA else { return nil }
        var l = PSLeser()
        l.lies(vorn, vorn: true)
        if !hinten.isEmpty { l.lies(hinten, vorn: false) }
        return l.ergebnis()
    }

    /// Paketgroesse und erstes Sync-Byte: 0x47 in fuenf Paketen hintereinander.
    static func paketgroesse(_ b: [UInt8]) -> (Int, Int)? {
        for paket in [188, 192] {
            let o = paket == 192 ? 4 : 0
            for start in 0..<min(paket, max(0, b.count - 5 * paket)) {
                if (0..<5).allSatisfy({ b[start + o + $0 * paket] == 0x47 }) { return (paket, start) }
            }
        }
        return nil
    }

    // MARK: Gemeinsames

    /// 33-Bit-Zeitstempel aus 5 Bytes (PES-Kopf).
    static func pts(_ b: [UInt8], _ i: Int) -> Int64? {
        guard i + 5 <= b.count, b[i] & 1 == 1, b[i + 2] & 1 == 1, b[i + 4] & 1 == 1 else { return nil }
        return Int64(b[i] >> 1 & 7) << 30 | Int64(b[i + 1]) << 22 | Int64(b[i + 2] >> 1) << 15
            | Int64(b[i + 3]) << 7 | Int64(b[i + 4] >> 1)
    }

    /// Erste und letzte PTS sowie die PTS vom Anfang (fuer die Bildrate) je Spur.
    struct Zeiten {
        var erste: Int64?
        var letzte: Int64?
        var vorn: [Int64] = []

        mutating func merke(_ p: Int64, vorn istVorn: Bool) {
            if istVorn {
                if erste == nil { erste = p }
                if vorn.count < 200 { vorn.append(p) }
                if letzte == nil || p > letzte! { letzte = p }
            } else if let e = erste {
                // Ueberlauf der 33 Bit zwischen Anfang und Ende
                let q = p < e ? p + (1 << 33) : p
                if letzte == nil || q > letzte! { letzte = q }
            }
        }

        /// Bildrate aus dem mittleren Abstand der sortierten PTS vom Anfang (Bilder kommen umsortiert an,
        /// manche Muxer runden die PTS auf ganze Millisekunden, dann wechseln die Abstaende).
        var bildrate: Double? {
            // die letzten im Fenster haben noch Luecken: deren Nachbarn kommen erst danach
            let alle = Set(vorn).sorted()
            let s = alle.prefix(alle.count * 3 / 4)
            guard s.count >= 8, let a = s.first, let e = s.last, e > a else { return nil }
            return Strom.ueblich(90000 * Double(s.count - 1) / Double(e - a))
        }
    }

    static func ueblich(_ r: Double) -> Double {
        for u in [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60] where abs(r - u) / u < 0.004 { return u }
        return (r * 1000).rounded() / 1000
    }

    static func dauer(_ z: Zeiten?, bildrate: Double?) -> Double? {
        guard let z, let e = z.erste, let l = z.letzte, l > e else { return nil }
        let s = Double(l - e) / 90000 + (bildrate.map { 1 / $0 } ?? 0)
        return (s * 1000).rounded() / 1000
    }

    /// Kanaele aus dem ersten AC-3- oder E-AC-3-Rahmen (A/52, 5.4.2 und E.1.2.2).
    static func ac3Kanaele(_ b: [UInt8]) -> Int? {
        var i = 0
        while i + 8 < b.count {
            guard b[i] == 0x0B, b[i + 1] == 0x77 else { i += 1; continue }
            let bsid = b[i + 5] >> 3
            var r = Bitleser(Array(b[(i + 2)..<min(b.count, i + 16)]))
            let acmod: Int, lfe: Bool
            if bsid <= 10 {
                r.ueberspringe(16 + 8 + 5 + 3)  // crc1, fscod/frmsizecod, bsid, bsmod
                acmod = r.bits(3)
                if acmod & 1 != 0, acmod != 1 { r.ueberspringe(2) }   // cmixlev
                if acmod & 4 != 0 { r.ueberspringe(2) }               // surmixlev
                if acmod == 2 { r.ueberspringe(2) }                   // dsurmod
                lfe = r.bit()
            } else if bsid <= 16 {
                r.ueberspringe(2 + 3 + 11 + 2 + 2)  // strmtyp, substreamid, frmsiz, fscod, fscod2/numblkscod
                acmod = r.bits(3)
                lfe = r.bit()
            } else { i += 2; continue }
            guard !r.ueberlauf else { return nil }
            return [2, 1, 2, 3, 3, 4, 4, 5][acmod] + (lfe ? 1 : 0)
        }
        return nil
    }

    /// Index hinter dem ersten Vorkommen von `muster` ab `i`.
    static func suche(_ b: [UInt8], _ muster: [UInt8], ab i: Int = 0) -> Int? {
        guard muster.count > 0, b.count >= muster.count else { return nil }
        var j = i
        while j + muster.count <= b.count {
            if b[j] == muster[0], Array(b[j..<(j + muster.count)]) == muster { return j }
            j += 1
        }
        return nil
    }

    /// Kanaele aus DTS: mit DTS-HD-Erweiterung (ExSS) deren Gesamtzahl, sonst der Kern
    /// (ETSI TS 102 114, 5.3.1 und 7.4/7.5).
    static func dtsKanaele(_ b: [UInt8]) -> Int? { dtsHDKanaele(b) ?? dtsKernKanaele(b) }

    static func dtsHDKanaele(_ b: [UInt8]) -> Int? {
        guard let x = suche(b, [0x64, 0x58, 0x20, 0x25]) else { return nil }
        return exssKanaele(Array(b[x...].prefix(512)))
    }

    static func dtsKernKanaele(_ b: [UInt8]) -> Int? {
        guard let i = suche(b, [0x7F, 0xFE, 0x80, 0x01]), i + 12 <= b.count else { return nil }
        var r = Bitleser(Array(b[(i + 4)..<min(b.count, i + 16)]))
        r.ueberspringe(1 + 5 + 1 + 7 + 14)      // FTYPE, SHORT, CPF, NBLKS, FSIZE
        let amode = r.bits(6)
        r.ueberspringe(4 + 5 + 1 + 1 + 1 + 1 + 1 + 3 + 1 + 1)   // SFREQ, RATE, MIX, DYNF, TIMEF, AUXF, HDCD, EXT_AUDIO_ID, EXT_AUDIO, ASPF
        let lff = r.bits(2)
        guard !r.ueberlauf, amode < 16 else { return nil }
        return [1, 2, 2, 2, 2, 3, 3, 4, 4, 5, 6, 6, 6, 7, 8, 8][amode] + (lff == 1 || lff == 2 ? 1 : 0)
    }

    /// `nuTotalNumChs` des ersten Assets im DTS-HD-Substream-Kopf (ab dem Sync `64 58 20 25`).
    static func exssKanaele(_ b: [UInt8]) -> Int? {
        var r = Bitleser(b)
        r.ueberspringe(32 + 8)
        let index = r.bits(2)
        let breit = r.bit()
        r.ueberspringe(breit ? 12 : 8)           // nuExtSSHeaderSize
        r.ueberspringe(breit ? 20 : 16)          // nuExtSSFsize
        let statisch = r.bit()
        var assets = 1
        if statisch {
            r.ueberspringe(2 + 3)
            if r.bit() { r.ueberspringe(36) }
            let praes = r.bits(3) + 1
            assets = r.bits(3) + 1
            var masken: [Int] = []
            for _ in 0..<praes { masken.append(r.bits(index + 1)) }
            for m in masken { for ss in 0...index where m >> ss & 1 == 1 { r.ueberspringe(8) } }
            if r.bit() {
                r.ueberspringe(2)
                let bits = (r.bits(2) + 1) << 2
                let n = r.bits(2) + 1
                r.ueberspringe(n * bits)
            }
        }
        for _ in 0..<assets { r.ueberspringe(breit ? 20 : 16) }
        r.ueberspringe(9 + 3)                    // nuAssetDescriptFsize, nuAssetIndex
        guard statisch else { return nil }       // ohne statische Felder keine Kanalzahl
        if r.bit() { r.ueberspringe(4) }
        if r.bit() { r.ueberspringe(24) }
        if r.bit() { r.ueberspringe((r.bits(10) + 1) * 8) }
        r.ueberspringe(5 + 4)
        let k = r.bits(8) + 1
        return r.ueberlauf ? nil : k
    }

    /// Kanaele aus dem Major Sync von TrueHD (`F8 72 6F BA`): die 8-Kanal-Darstellung, sonst die 6-Kanal.
    static func truehdKanaele(_ b: [UInt8]) -> Int? {
        guard let i = suche(b, [0xF8, 0x72, 0x6F, 0xBA]), i + 8 <= b.count else { return nil }
        var r = Bitleser(Array(b[(i + 4)..<(i + 8)]))
        r.ueberspringe(4 + 4 + 2 + 2)
        let sechs = r.bits(5)
        r.ueberspringe(2)
        let acht = r.bits(13)
        // je Bit der Anordnung: L/R, C, LFE, Ls/Rs, Lvh/Rvh, Lc/Rc, Lrs/Rrs, Cs, Ts, Lsd/Rsd, Lw/Rw, Cvh, LFE2
        let zahl = [2, 1, 1, 2, 2, 2, 2, 1, 1, 2, 2, 1, 1]
        func anzahl(_ m: Int, _ bits: Int) -> Int { (0..<bits).reduce(0) { $0 + (m >> $1 & 1 == 1 ? zahl[$1] : 0) } }
        let k = acht != 0 ? anzahl(acht, 13) : anzahl(sechs, 5)
        return k > 0 ? k : nil
    }

    // MARK: Video

    /// Nach dem ersten Sequenzkopf (MPEG-1/2) oder SPS (H.264, HEVC) suchen.
    static func video(_ b: [UInt8], format: String, ab: Int = 0) -> StromSpur.Video? {
        var i = ab
        while let s = startcode(b, ab: i) {
            let ende = startcode(b, ab: s + 1).map { $0 - 3 } ?? b.count
            defer { i = s + 1 }
            guard s < b.count else { break }
            switch format {
            case "h264" where b[s] & 0x1F == 7:
                if let v = h264(Array(b[(s + 1)..<ende])) { return v }
            case "hevc" where b[s] >> 1 & 0x3F == 33 && s + 2 < ende:
                if let v = hevc(Array(b[(s + 2)..<ende])) { return v }
            case "mpeg2" where b[s] == 0xB3, "mpeg1" where b[s] == 0xB3:
                return mpeg2(b, s)
            default: break
            }
        }
        return nil
    }

    /// Index hinter dem naechsten `00 00 01` ab `i`.
    static func startcode(_ b: [UInt8], ab i: Int) -> Int? {
        var j = max(i, 0)
        while j + 3 <= b.count {
            if b[j + 2] > 1 { j += 3; continue }
            if b[j] == 0, b[j + 1] == 0, b[j + 2] == 1 { return j + 3 }
            j += 1
        }
        return nil
    }

    /// H.264 SPS ohne NAL-Kopf (ITU-T H.264, 7.3.2.1.1 und E.1.1).
    static func h264(_ roh: [UInt8]) -> StromSpur.Video? { h264Lesen(roh)?.0 }

    /// Was die Pic-Timing-SEI braucht (E.1.1, E.1.2): Laengen der HRD-Verzoegerungen, `pic_struct` da?
    struct H264Zeit: Sendable, Equatable {
        var hrd = false
        var cpb = 0
        var dpb = 0
        var picStruct = false
    }

    static func h264Lesen(_ roh: [UInt8]) -> (StromSpur.Video, H264Zeit?)? {
        var r = Bitleser(HEVC.ohneEmulation(roh))
        let profil = r.bits(8)
        r.ueberspringe(16)                      // constraint_set, level_idc
        _ = r.ue()                              // seq_parameter_set_id
        var chroma = 1, tiefe = 8
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profil) {
            chroma = r.ue()
            if chroma == 3 { r.ueberspringe(1) }
            tiefe = r.ue() + 8
            _ = r.ue()                          // bit_depth_chroma
            r.ueberspringe(1)                   // qpprime_y_zero_transform_bypass
            if r.bit() {                        // seq_scaling_matrix_present
                for k in 0..<(chroma == 3 ? 12 : 8) where r.bit() {
                    var letzte = 8, naechste = 8
                    for _ in 0..<(k < 6 ? 16 : 64) where naechste != 0 {
                        naechste = (letzte + r.se() + 256) % 256
                        letzte = naechste == 0 ? letzte : naechste
                    }
                }
            }
        }
        _ = r.ue()                              // log2_max_frame_num
        switch r.ue() {                         // pic_order_cnt_type
        case 0: _ = r.ue()
        case 1:
            r.ueberspringe(1); _ = r.se(); _ = r.se()
            let n = r.ue()
            guard n < 256 else { return nil }
            for _ in 0..<n { _ = r.se() }
        default: break
        }
        _ = r.ue(); r.ueberspringe(1)           // max_num_ref_frames, gaps
        let breiteMB = r.ue() + 1, hoeheMB = r.ue() + 1
        let nurBilder = r.bit()                 // frame_mbs_only
        if !nurBilder { r.ueberspringe(1) }
        r.ueberspringe(1)                       // direct_8x8_inference
        var (links, rechts, oben, unten) = (0, 0, 0, 0)
        if r.bit() { (links, rechts, oben, unten) = (r.ue(), r.ue(), r.ue(), r.ue()) }
        let einheitX = chroma == 1 || chroma == 2 ? 2 : 1
        let einheitY = (chroma == 1 ? 2 : 1) * (nurBilder ? 1 : 2)
        var v = StromSpur.Video(breite: breiteMB * 16 - einheitX * (links + rechts),
                                hoehe: (nurBilder ? 1 : 2) * hoeheMB * 16 - einheitY * (oben + unten),
                                zeilensprung: !nurBilder, profil: profil, bittiefe: tiefe)
        guard !r.ueberlauf else { return nil }
        guard r.bit() else { return (v, nil) }  // vui_parameters_present
        if r.bit() { v.pixel(HEVC.pixelVerhaeltnis(&r)) }   // aspect_ratio_info
        if r.bit() { r.ueberspringe(1) }        // overscan
        if r.bit() {                            // video_signal_type
            r.ueberspringe(4)
            if r.bit() { r.ueberspringe(8); v.transfer = r.bits(8); r.ueberspringe(8) }
        }
        if r.bit() { _ = r.ue(); _ = r.ue() }   // chroma_loc_info
        if r.bit() {                            // timing_info
            let ticks = r.bits(32), skala = r.bits(32)
            if ticks > 0, skala > 0, !r.ueberlauf { v.bildrate = ueblich(Double(skala) / Double(2 * ticks)) }
            r.ueberspringe(1)                   // fixed_frame_rate
        }
        if v.transfer == 2 { v.transfer = nil }
        var z = H264Zeit()
        func hrd() {
            let n = r.ue() + 1
            guard n <= 32 else { r.ueberlauf = true; return }
            r.ueberspringe(8)
            for _ in 0..<n { _ = r.ue(); _ = r.ue(); r.ueberspringe(1) }
            r.ueberspringe(5)
            z.cpb = r.bits(5) + 1
            z.dpb = r.bits(5) + 1
            r.ueberspringe(5)
        }
        let nal = r.bit()
        if nal { hrd() }
        let vcl = r.bit()
        if vcl { hrd() }
        z.hrd = nal || vcl
        if z.hrd { r.ueberspringe(1) }          // low_delay_hrd
        z.picStruct = r.bit()
        guard !r.ueberlauf else {
            var w = StromSpur.Video(breite: v.breite, hoehe: v.hoehe, bildrate: v.bildrate, zeilensprung: v.zeilensprung, profil: profil,
                                    bittiefe: tiefe, transfer: v.transfer)
            (w.anzeigeBreite, w.anzeigeHoehe) = (v.anzeigeBreite, v.anzeigeHoehe)
            return (w, nil)
        }
        return (v, z)
    }

    /// `pic_struct` aus der Pic-Timing-SEI eines Zugriffs (D.1.3, D.2.3); nil ohne.
    static func picStruct(_ daten: [UInt8], _ z: H264Zeit) -> Int? {
        guard z.picStruct else { return nil }
        for n in TSDemux.nals(daten) where n.first.map({ $0 & 0x1F == 6 }) == true {
            let b = HEVC.ohneEmulation(Array(n.dropFirst()))
            var i = 0
            while i + 2 <= b.count {
                var typ = 0, groesse = 0
                while i < b.count, b[i] == 0xFF { typ += 255; i += 1 }
                guard i < b.count else { break }
                typ += Int(b[i]); i += 1
                while i < b.count, b[i] == 0xFF { groesse += 255; i += 1 }
                guard i < b.count else { break }
                groesse += Int(b[i]); i += 1
                if typ == 1 {
                    var r = Bitleser(Array(b[i..<min(b.count, i + groesse)]))
                    if z.hrd { r.ueberspringe(z.cpb + z.dpb) }
                    let p = r.bits(4)
                    return r.ueberlauf ? nil : p
                }
                i += groesse
            }
        }
        return nil
    }

    /// 3:2 ist es, wenn etwa jedes zweite Bild drei Halbbilder zeigt. `drei`: Bilder mit drei
    /// Halbbildern, `alle`: gezaehlte Bilder; unter 20 Bildern nil.
    static func pulldown(drei: Int, alle: Int) -> Bool? {
        guard alle >= 20 else { return nil }
        let a = Double(drei) / Double(alle)
        return a > 0.3 && a < 0.7
    }

    /// MPEG-2: Anteil `repeat_first_field` an progressiven Bildern einer Zeilensprung-Sequenz.
    static func mpeg2Pulldown(_ b: [UInt8]) -> Bool? {
        var i = 0, progressivSequenz: Bool?, alle = 0, drei = 0, halb = 0
        while alle < 120, let e = startcode(b, ab: i), e + 5 < b.count {
            i = e
            guard b[e] == 0xB5 else { continue }
            if b[e + 1] >> 4 == 1, progressivSequenz == nil { progressivSequenz = b[e + 2] & 0x08 != 0 }
            if b[e + 1] >> 4 == 8 {
                alle += 1
                if b[e + 5] & 0x80 == 0 { halb += 1 }          // progressive_frame 0
                else if b[e + 4] & 0x02 != 0 { drei += 1 }     // repeat_first_field
            }
        }
        // in progressiven Sequenzen heisst RFF Bildwiederholung, kein Pulldown
        guard progressivSequenz == false else { return progressivSequenz == true && alle >= 20 ? false : nil }
        return halb > alle / 10 ? (alle >= 20 ? false : nil) : pulldown(drei: drei, alle: alle)
    }


    /// HEVC SPS ohne NAL-Kopf: Profil, Groesse, Bittiefe (7.3.2.2), Transfer ueber `HEVC.farbe`.
    static func hevc(_ roh: [UInt8]) -> StromSpur.Video? {
        let b = HEVC.ohneEmulation(roh)
        var r = Bitleser(b)
        r.ueberspringe(4)
        let maxSub = r.bits(3)
        r.ueberspringe(1 + 2 + 1)               // temporal_id_nesting, profile_space, tier
        let profil = r.bits(5)
        r.ueberspringe(32 + 48 + 8)             // compatibility, constraint, level
        var profilDa = [Bool](), stufeDa = [Bool]()
        for _ in 0..<maxSub { profilDa.append(r.bit()); stufeDa.append(r.bit()) }
        if maxSub > 0 { for _ in maxSub..<8 { r.ueberspringe(2) } }
        for k in 0..<maxSub {
            if profilDa[k] { r.ueberspringe(88) }
            if stufeDa[k] { r.ueberspringe(8) }
        }
        _ = r.ue()
        let chroma = r.ue()
        if chroma == 3 { r.ueberspringe(1) }
        var breite = r.ue(), hoehe = r.ue()
        if r.bit() {
            let ex = chroma == 1 || chroma == 2 ? 2 : 1, ey = chroma == 1 ? 2 : 1
            let (l, re, o, u) = (r.ue(), r.ue(), r.ue(), r.ue())
            breite -= ex * (l + re); hoehe -= ey * (o + u)
        }
        let tiefe = r.ue() + 8
        guard !r.ueberlauf, breite > 0, hoehe > 0 else { return nil }
        let vui = HEVC.vui(sps: b)
        let t = vui.farbe.flatMap(\.transfer).map(Int.init)
        var v = StromSpur.Video(breite: breite, hoehe: hoehe, zeilensprung: false, profil: profil, bittiefe: tiefe, transfer: t)
        v.pixel(vui.sar)
        return v
    }

    /// MPEG-1/2-Sequenzkopf bei `s` (hinter `00 00 01`), dazu Sequenz- und erste Bildkodierungs-Erweiterung.
    static func mpeg2(_ b: [UInt8], _ s: Int) -> StromSpur.Video? {
        guard s + 4 < b.count else { return nil }
        var breite = Int(b[s + 1]) << 4 | Int(b[s + 2] >> 4)
        var hoehe = Int(b[s + 2] & 0xF) << 8 | Int(b[s + 3])
        let raten: [Double?] = [nil, 23.976, 24, 25, 29.97, 30, 50, 59.94, 60]
        let code = Int(b[s + 4] & 0xF)
        let seite = Int(b[s + 4] >> 4)          // aspect_ratio_information: 1 quadratisch, 2 4:3, 3 16:9, 4 2,21:1
        var v = StromSpur.Video(bildrate: code < raten.count ? raten[code] : nil, bittiefe: 8)
        var i = s + 1, progressivSequenz: Bool?
        while let e = startcode(b, ab: i), e + 5 < b.count, e - s < 1 << 16 {
            i = e
            if b[e] == 0xB5, b[e + 1] >> 4 == 1 {          // sequence_extension
                v.profil = Int(b[e + 1] & 7)
                progressivSequenz = b[e + 2] & 0x08 != 0
                breite |= (Int(b[e + 2] & 1) << 1 | Int(b[e + 3] >> 7)) << 12
                hoehe |= Int(b[e + 3] >> 5 & 3) << 12
                if progressivSequenz == true { break }
            } else if b[e] == 0xB5, b[e + 1] >> 4 == 8, e + 5 < b.count {   // picture_coding_extension
                v.zeilensprung = b[e + 5] & 0x80 == 0
                break
            }
        }
        if progressivSequenz == true { v.zeilensprung = false }
        v.breite = breite
        v.hoehe = hoehe
        let verhaeltnis: [Int: Double] = [2: 4.0 / 3, 3: 16.0 / 9, 4: 2.21]
        if seite == 1 { (v.anzeigeBreite, v.anzeigeHoehe) = (breite, hoehe) }
        else if let d = verhaeltnis[seite], hoehe > 0 { (v.anzeigeBreite, v.anzeigeHoehe) = (Int((Double(hoehe) * d).rounded()), hoehe) }
        return breite > 0 && hoehe > 0 ? v : nil
    }
}

// MARK: Transportstrom

struct TSLeser {
    let paket: Int
    var pmtPIDs: Set<Int> = []
    var spuren: [Int: StromSpur] = [:]
    var reihe: [Int] = []
    var psi: [Int: [UInt8]] = [:]
    var zeiten: [Int: Strom.Zeiten] = [:]
    /// Nutzdaten vom Anfang je Spur, bis Video bzw. Kanaele gefunden sind.
    var daten: [Int: [UInt8]] = [:]
    var fertig: Set<Int> = []
    var hdmv = false

    init(paket: Int) { self.paket = paket; hdmv = paket == 192 }

    mutating func lies(_ b: [UInt8], ab start: Int, vorn: Bool) {
        let o = paket == 192 ? 4 : 0
        var i = start
        while i + paket <= b.count {
            defer { i += paket }
            let p = i + o
            guard b[p] == 0x47 else { continue }
            let pid = Int(b[p + 1] & 0x1F) << 8 | Int(b[p + 2])
            let anfang = b[p + 1] & 0x40 != 0
            let afc = b[p + 3] >> 4 & 3
            guard afc & 1 != 0 else { continue }
            let nutz = p + 4 + (afc & 2 != 0 ? 1 + Int(b[p + 4]) : 0)
            guard nutz < p + 188 else { continue }
            let stueck = Array(b[nutz..<(p + 188)])
            if pid == 0 || pmtPIDs.contains(pid) {
                if vorn { tabelle(pid, stueck, anfang: anfang) }
            } else if spuren[pid] != nil {
                pes(pid, stueck, anfang: anfang, vorn: vorn)
            }
        }
    }

    /// PSI-Abschnitt zusammensetzen (pointer_field beim Anfang), dann PAT bzw. PMT auswerten.
    mutating func tabelle(_ pid: Int, _ s: [UInt8], anfang: Bool) {
        if anfang {
            let z = Int(s[0])
            guard 1 + z < s.count else { return }
            psi[pid] = Array(s[(1 + z)...])
        } else if psi[pid] != nil { psi[pid]! += s } else { return }
        guard let t = psi[pid], t.count >= 3 else { return }
        let laenge = Int(t[1] & 0xF) << 8 | Int(t[2])
        guard t.count >= 3 + laenge else { return }
        psi[pid] = nil
        let abschnitt = Array(t[0..<(3 + laenge)])
        if pid == 0, abschnitt[0] == 0 { pat(abschnitt) } else if abschnitt[0] == 2 { pmt(abschnitt) }
    }

    mutating func pat(_ a: [UInt8]) {
        var i = 8
        while i + 4 <= a.count - 4 {
            let programm = Int(a[i]) << 8 | Int(a[i + 1])
            let pid = Int(a[i + 2] & 0x1F) << 8 | Int(a[i + 3])
            if programm != 0, pmtPIDs.isEmpty || pmtPIDs.contains(pid) { pmtPIDs.insert(pid); break }
            i += 4
        }
    }

    mutating func pmt(_ a: [UInt8]) {
        guard spuren.isEmpty, a.count >= 16 else { return }
        let infoLaenge = Int(a[10] & 0xF) << 8 | Int(a[11])
        if deskriptoren(a, 12, infoLaenge).registrierung == "HDMV" { hdmv = true }
        var i = 12 + infoLaenge
        while i + 5 <= a.count - 4 {
            let typ = a[i]
            let pid = Int(a[i + 1] & 0x1F) << 8 | Int(a[i + 2])
            let n = Int(a[i + 3] & 0xF) << 8 | Int(a[i + 4])
            let d = deskriptoren(a, i + 5, n)
            i += 5 + n
            let (art, format, kern) = art(typ, d)
            guard art != .sonstige || format != "" else { continue }
            spuren[pid] = StromSpur(kennung: pid, art: art, format: format, sprache: d.sprache, kern: kern)
            reihe.append(pid)
        }
    }

    struct Deskriptoren { var sprache: String?; var registrierung: String?; var tag: Set<UInt8> = [] }

    func deskriptoren(_ a: [UInt8], _ ab: Int, _ n: Int) -> Deskriptoren {
        var d = Deskriptoren(), i = ab
        while i + 2 <= min(a.count, ab + n) {
            let tag = a[i], l = Int(a[i + 1])
            let w = i + 2
            d.tag.insert(tag)
            if tag == 0x0A, l >= 3, w + 3 <= a.count, a[w..<(w + 3)].allSatisfy({ (0x41...0x5A).contains($0 & 0xDF) }) {
                d.sprache = String(decoding: a[w..<(w + 3)], as: UTF8.self).lowercased()
            }
            if tag == 0x05, l >= 4, w + 4 <= a.count { d.registrierung = String(decoding: a[w..<(w + 4)], as: UTF8.self) }
            i = w + l
        }
        return d
    }

    /// stream_type nach ISO/IEC 13818-1 Tabelle 2-34, Blu-ray (HDMV) und ATSC/DVB-Deskriptoren.
    func art(_ typ: UInt8, _ d: Deskriptoren) -> (StromSpur.Art, String, String?) {
        switch typ {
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
            switch typ {
            case 0x80: return (.audio, "pcm", nil)
            case 0x82: return (.audio, "dts", nil)
            case 0x83: return (.audio, "truehd", "ac3")
            case 0x84, 0xA1: return (.audio, "eac3", nil)
            case 0x85, 0x86, 0xA2: return (.audio, "dtshd", "dts")
            case 0x90: return (.untertitel, "pgs", nil)
            case 0x92: return (.untertitel, "textst", nil)
            default: break
            }
        }
        if typ == 0x06 {
            if d.tag.contains(0x6A) || d.registrierung == "AC-3" { return (.audio, "ac3", nil) }
            if d.tag.contains(0x7A) || d.registrierung == "EAC3" { return (.audio, "eac3", nil) }
            if d.tag.contains(0x7B) || d.registrierung?.hasPrefix("DTS") == true { return (.audio, "dts", nil) }
            if d.tag.contains(0x59) { return (.untertitel, "dvbsub", nil) }
            if d.tag.contains(0x56) { return (.untertitel, "teletext", nil) }
        }
        return (.sonstige, "", nil)
    }

    mutating func pes(_ pid: Int, _ s: [UInt8], anfang: Bool, vorn: Bool) {
        var nutz = s[...]
        if anfang {
            guard s.count >= 9, s[0] == 0, s[1] == 0, s[2] == 1 else { return }
            if s[7] & 0x80 != 0, let p = Strom.pts(s, 9) { zeiten[pid, default: .init()].merke(p, vorn: vorn) }
            let kopf = 9 + Int(s[8])
            guard kopf <= s.count else { return }
            nutz = s[kopf...]
        }
        if vorn, anfang, spuren[pid]?.art == .video, koepfe[pid, default: []].count < 120 { koepfe[pid, default: []].append(Array(nutz)) }
        guard vorn, !fertig.contains(pid) else { return }
        // Ein PES ist vollstaendig, wenn das naechste beginnt: dann auswerten und neu sammeln.
        if anfang {
            if let alt = daten[pid], versuche(pid, alt) { return }
            daten[pid] = Array(nutz)
        } else if daten[pid] != nil {
            daten[pid]! += nutz
            if daten[pid]!.count > 1 << 20, versuche(pid, daten[pid]!) { return }
        }
        gesammelt[pid, default: 0] += nutz.count
        if gesammelt[pid]! > 4 << 20 { fertig.insert(pid); daten[pid] = nil }
    }

    var gesammelt: [Int: Int] = [:]
    /// Erstes Paket jedes Video-PES vom Anfang (fuer den Pulldown).
    var koepfe: [Int: [[UInt8]]] = [:]

    func pulldown(_ sp: StromSpur) -> Bool? {
        let k = koepfe[sp.kennung] ?? []
        switch sp.format {
        case "mpeg2": return Strom.mpeg2Pulldown(k.flatMap { $0 })
        case "h264":
            guard let sps = k.lazy.compactMap({ TSDemux.parametersaetze($0, format: "h264").sps }).first,
                  let z = Strom.h264Lesen(Array(sps.dropFirst()))?.1 else { return nil }
            let werte = k.compactMap { Strom.picStruct($0, z) }
            return Strom.pulldown(drei: werte.filter { $0 == 5 || $0 == 6 }.count, alle: werte.count)
        default: return nil
        }
    }

    /// Video bzw. Kanaele aus einem vollstaendigen PES; `true`, wenn die Spur fertig ist.
    mutating func versuche(_ pid: Int, _ d: [UInt8]) -> Bool {
        guard var sp = spuren[pid] else { return true }
        switch sp.art {
        case .video:
            guard let v = Strom.video(d, format: sp.format) else { return false }
            sp.video = v
        case .audio:
            switch sp.format {
            case "ac3", "eac3":
                guard let k = Strom.ac3Kanaele(d) else { return false }
                sp.kanaele = k
                // E-AC-3 auf Blu-ray (0x84): beginnt mit einem AC-3-Rahmen (bsid <= 10), dazu ein
                // abhaengiger E-AC-3-Teilstrom; der AC-3-Teil ist ein Kern wie bei TrueHD
                if sp.format == "eac3", d.count > 5, d[0] == 0x0B, d[1] == 0x77, d[5] >> 3 <= 10 { sp.kern = "ac3" }
            case "dts":
                guard let k = Strom.dtsKanaele(d) else { return false }
                sp.kanaele = k
            case "dtshd":
                // Kern und Erweiterung stehen oft in getrennten PES: auf die Erweiterung warten, den Kern merken
                guard let k = Strom.dtsHDKanaele(d) else {
                    if let k = Strom.dtsKernKanaele(d) { sp.kanaele = k; spuren[pid] = sp }
                    return false
                }
                sp.kanaele = k
            case "truehd":
                // der Major Sync kommt nur alle paar Zugriffe: weiter sammeln
                guard let k = Strom.truehdKanaele(d) else { return false }
                sp.kanaele = k
            case "pcm":
                // HDMV-LPCM: 4 Byte Kopf je PES, channel_assignment im dritten
                guard d.count >= 4 else { return false }
                sp.kanaele = [1: 1, 3: 2, 4: 3, 5: 3, 6: 4, 7: 4, 8: 5, 9: 6, 10: 7, 11: 8][Int(d[2] >> 4)]
            default: break
            }
        default: break
        }
        spuren[pid] = sp
        fertig.insert(pid)
        daten[pid] = nil
        return true
    }

    mutating func ergebnis() -> StromKopf? {
        guard !reihe.isEmpty else { return nil }
        for (pid, d) in daten where !fertig.contains(pid) { _ = versuche(pid, d) }
        var r = StromKopf(format: .transportstrom(paket: paket))
        r.spuren = reihe.compactMap { spuren[$0] }
        if let i = r.spuren.firstIndex(where: { $0.art == .video }) {
            let pid = r.spuren[i].kennung
            if r.spuren[i].video == nil { r.spuren[i].video = StromSpur.Video() }
            if r.spuren[i].video?.bildrate == nil { r.spuren[i].video?.bildrate = zeiten[pid]?.bildrate }
            let pd = pulldown(r.spuren[i]); r.spuren[i].video?.pulldown = pd
            r.dauer = Strom.dauer(zeiten[pid], bildrate: r.spuren[i].video?.bildrate)
        }
        if r.dauer == nil, let s = r.spuren.first(where: { zeiten[$0.kennung]?.erste != nil }) {
            r.dauer = Strom.dauer(zeiten[s.kennung], bildrate: nil)
        }
        return r
    }
}

// MARK: Programmstrom

struct PSLeser {
    var spuren: [Int: StromSpur] = [:]
    var reihe: [Int] = []
    var zeiten: [Int: Strom.Zeiten] = [:]
    var daten: [Int: [UInt8]] = [:]
    var fertig: Set<Int> = []
    var geprueft: [Int: Int] = [:]
    /// Videodaten vom Anfang (fuer den Pulldown).
    var bilder: [Int: [UInt8]] = [:]

    mutating func lies(_ b: [UInt8], vorn: Bool) {
        var i = 0
        while let s = Strom.startcode(b, ab: i) {
            guard s + 3 <= b.count else { break }
            let id = b[s]
            switch id {
            case 0xBA:                                  // Pack-Kopf
                if s + 11 <= b.count, b[s + 1] >> 6 == 1 { i = s + 11 + Int(b[s + 10] & 7) } else { i = s + 9 }
                continue
            case 0xBB, 0xBE, 0xBF, 0xBC:                // Systemkopf, Fuellung, private_stream_2, PSM
                i = s + 3 + (Int(b[s + 1]) << 8 | Int(b[s + 2]))
                continue
            case 0xBD, 0xC0...0xEF:
                let laenge = Int(b[s + 1]) << 8 | Int(b[s + 2])
                let ende = min(b.count, s + 3 + laenge)
                // nur MPEG-2-PES (DVD); im hinteren Stueck schuetzt das vor Treffern mitten in Nutzdaten
                guard laenge > 0, s + 6 <= b.count, b[s + 3] & 0xC0 == 0x80 else { i = s; continue }
                let kopf = s + 6 + Int(b[s + 5])
                guard kopf <= ende else { i = s; continue }
                var kennung = Int(id), nutz = kopf
                if id == 0xBD {
                    guard kopf < ende else { i = ende; continue }
                    kennung = Int(b[kopf])
                    nutz = kopf + (0x20...0x3F ~= kennung ? 1 : 0x80...0x8F ~= kennung ? 4 : 0xA0...0xA7 ~= kennung ? 1 : 4)
                }
                if spuren[kennung] == nil, vorn, let sp = Self.spur(id: id, kennung: kennung) {
                    spuren[kennung] = sp
                    reihe.append(kennung)
                }
                if spuren[kennung] != nil {
                    if b[s + 4] & 0x80 != 0, let p = Strom.pts(b, s + 6) { zeiten[kennung, default: .init()].merke(p, vorn: vorn) }
                    if vorn, nutz < ende {
                        sammle(kennung, Array(b[nutz..<ende]))
                        if spuren[kennung]?.art == .video, bilder[kennung, default: []].count < 512 << 10 { bilder[kennung, default: []] += b[nutz..<ende] }
                    }
                }
                i = ende
            default:
                i = s
            }
        }
    }

    static func spur(id: UInt8, kennung: Int) -> StromSpur? {
        switch id {
        case 0xE0...0xEF: return StromSpur(kennung: kennung, art: .video, format: "mpeg2")
        case 0xC0...0xDF: return StromSpur(kennung: kennung, art: .audio, format: "mp2")
        default: break
        }
        switch kennung {
        case 0x20...0x3F: return StromSpur(kennung: kennung, art: .untertitel, format: "vobsub")
        case 0x80...0x87: return StromSpur(kennung: kennung, art: .audio, format: "ac3")
        case 0x88...0x8F: return StromSpur(kennung: kennung, art: .audio, format: "dts")
        case 0xA0...0xA7: return StromSpur(kennung: kennung, art: .audio, format: "pcm")
        case 0xC0...0xC7: return StromSpur(kennung: kennung, art: .audio, format: "eac3")
        default: return nil
        }
    }

    mutating func sammle(_ k: Int, _ d: [UInt8]) {
        guard !fertig.contains(k), var sp = spuren[k] else { return }
        daten[k, default: []] += d
        let alle = daten[k]!
        switch sp.art {
        case .video:
            if let v = Strom.video(alle, format: "mpeg2", ab: geprueft[k] ?? 0) {
                sp.video = v
                if v.profil == nil { sp.format = "mpeg1" }
            } else if alle.count < 1 << 20 { geprueft[k] = max(0, alle.count - 256); return }
        case .audio:
            switch sp.format {
            case "ac3", "eac3":
                guard alle.count >= 64 else { return }
                sp.kanaele = Strom.ac3Kanaele(alle)
            case "dts":
                guard alle.count >= 64 else { return }
                sp.kanaele = Strom.dtsKanaele(alle)
            case "pcm":
                // DVD-LPCM: Bild-Zaehler, Zeiger (2), dann Emphasis/Quantisierung, Frequenz/Kanaele
                guard alle.count >= 5 else { return }
                sp.kanaele = Int(alle[4] & 7) + 1
            default: break
            }
        default: break
        }
        spuren[k] = sp
        fertig.insert(k)
        daten[k] = nil
    }

    func ergebnis() -> StromKopf? {
        guard !reihe.isEmpty else { return nil }
        var r = StromKopf(format: .programmstrom)
        r.spuren = reihe.sorted { (spuren[$0]!.art == .video ? 0 : 1, $0) < (spuren[$1]!.art == .video ? 0 : 1, $1) }
            .compactMap { spuren[$0] }
        if let i = r.spuren.firstIndex(where: { $0.art == .video }) {
            let v = r.spuren[i]
            r.dauer = Strom.dauer(zeiten[v.kennung], bildrate: v.video?.bildrate)
            r.spuren[i].video?.pulldown = Strom.mpeg2Pulldown(bilder[v.kennung] ?? [])
        }
        if r.dauer == nil, let s = r.spuren.first(where: { zeiten[$0.kennung]?.erste != nil }) {
            r.dauer = Strom.dauer(zeiten[s.kennung], bildrate: nil)
        }
        return r
    }
}
