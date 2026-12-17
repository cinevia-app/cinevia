/// Bausteine fuer das Umpacken eines Transportstroms (TS, M2TS) nach fMP4: PES-Einheiten je PID,
/// Schluesselbilder, Proben mit Laengenpraefix, avcC/hvcC aus den Parametersaetzen und die Rahmen
/// von AC-3, E-AC-3 und AAC (ADTS).
public struct PESEinheit: Sendable, Equatable {
    public var pid: Int
    public var pts: Int64?
    public var dts: Int64?
    /// Nutzdaten ohne PES-Kopf.
    public var daten: [UInt8]
    /// Dateiposition des ersten Pakets (bei M2TS mit den 4 Byte davor).
    public var position: UInt64
    /// `random_access_indicator` im ersten Paket.
    public var zufall: Bool
    /// `stream_id_extension` bei stream_id `0xFD` (Blu-ray: `0x72` TrueHD, `0x76` dessen AC-3-Kern).
    public var erweiterung: UInt8? = nil
}

public enum TSDemux {
    /// Paketgroesse und Lage des ersten Pakets einer Datei (aus ihrem Anfang).
    public static func paketlage(_ anfang: [UInt8]) -> (paket: Int, start: Int)? {
        Strom.paketgroesse(anfang).map { ($0.0, $0.1) }
    }

    /// `p` auf einen Paketanfang abrunden.
    public static func ausrichten(_ p: UInt64, paket: Int, start: Int) -> UInt64 {
        guard p > UInt64(start) else { return UInt64(start) }
        return UInt64(start) + (p - UInt64(start)) / UInt64(paket) * UInt64(paket)
    }

    /// Vollstaendige PES-Einheiten der `pids` in `b`, das ab Dateiposition `basis` (Paketanfang)
    /// gelesen ist. Eine angeschnittene erste Einheit je PID entfaellt; die letzte nur mit `bisEnde`
    /// nicht (sonst endet eine Einheit erst mit dem Anfang der naechsten derselben PID).
    public static func einheiten(_ b: [UInt8], basis: UInt64, paket: Int, pids: Set<Int>, bisEnde: Bool) -> [PESEinheit] {
        var f = Fortlaufend(paket: paket, pids: pids)
        var r = f.fuettern(b, basis: basis)
        if bisEnde { r += f.ende() }
        return r.sorted { $0.position < $1.position }
    }

    /// PES-Einheiten aus einem Strom, der in Stuecken ankommt (HLS-Segmente am Server mit festem
    /// Lesefenster): offene Einheiten bleiben ueber die Stuecke hinweg stehen. Jedes Stueck beginnt an
    /// einem Paketanfang und schliesst an das vorige an; ein angeschnittenes Paket am Ende entfaellt.
    public struct Fortlaufend: Sendable {
        let paket: Int
        let pids: Set<Int>
        private var offen: [Int: (kopf: PESEinheit, daten: [UInt8])] = [:]

        public init(paket: Int, pids: Set<Int>) {
            self.paket = paket
            self.pids = pids
        }

        /// Bytes, die offene Einheiten gerade halten.
        public var gehalten: Int { offen.values.reduce(0) { $0 + $1.daten.count } }

        /// Die Einheiten, die mit diesem Stueck vollstaendig werden (in der Reihenfolge, in der sie enden).
        public mutating func fuettern(_ b: [UInt8], basis: UInt64) -> [PESEinheit] {
            let o = paket == 192 ? 4 : 0
            var r: [PESEinheit] = []
            var i = 0
            while i + paket <= b.count {
                defer { i += paket }
                let p = i + o
                guard b[p] == 0x47 else { continue }
                let pid = Int(b[p + 1] & 0x1F) << 8 | Int(b[p + 2])
                guard pids.contains(pid) else { continue }
                let anfang = b[p + 1] & 0x40 != 0
                let afc = b[p + 3] >> 4 & 3
                let zufall = afc & 2 != 0 && b[p + 4] > 0 && b[p + 5] & 0x40 != 0
                guard afc & 1 != 0 else { continue }
                let nutz = p + 4 + (afc & 2 != 0 ? 1 + Int(b[p + 4]) : 0)
                guard nutz < p + 188 else { continue }
                if anfang {
                    if let e = abschliessen(pid) { r.append(e) }
                    offen[pid] = (PESEinheit(pid: pid, daten: [], position: basis + UInt64(i), zufall: zufall), Array(b[nutz..<(p + 188)]))
                } else if offen[pid] != nil {
                    offen[pid]!.daten += b[nutz..<(p + 188)]
                }
            }
            return r
        }

        /// Der Strom ist zu Ende: die offenen Einheiten gelten als vollstaendig.
        public mutating func ende() -> [PESEinheit] {
            offen.keys.sorted().compactMap { abschliessen($0) }
        }

        private mutating func abschliessen(_ pid: Int) -> PESEinheit? {
            guard let e = offen.removeValue(forKey: pid) else { return nil }
            let d = e.daten
            guard d.count >= 9, d[0] == 0, d[1] == 0, d[2] == 1 else { return nil }
            let kopf = 9 + Int(d[8])
            guard kopf <= d.count else { return nil }
            var x = e.kopf
            if d[7] & 0x80 != 0 { x.pts = Strom.pts(d, 9) }
            if d[7] & 0x40 != 0 { x.dts = Strom.pts(d, 14) }
            if d[3] == 0xFD { x.erweiterung = TSDemux.streamIdErweiterung(d, kopf: kopf) }
            x.daten = Array(d[kopf...])
            return x
        }
    }

    // MARK: Video

    /// NAL-Einheiten (ohne Startcode) eines Annex-B-Stroms.
    public static func nals(_ b: [UInt8]) -> [ArraySlice<UInt8>] {
        var r: [ArraySlice<UInt8>] = []
        var anfang = Strom.startcode(b, ab: 0)
        while let a = anfang {
            let n = Strom.startcode(b, ab: a)
            var ende = n.map { $0 - 3 } ?? b.count
            // 4-Byte-Startcode: die Null davor gehoert nicht zur NAL; Nullen am Ende auch nicht
            while ende > a, b[ende - 1] == 0 { ende -= 1 }
            if ende > a { r.append(b[a..<ende]) }
            anfang = n
        }
        return r
    }

    static func typ(_ nal: ArraySlice<UInt8>, hevc: Bool) -> Int {
        guard let k = nal.first else { return -1 }
        return hevc ? Int(k >> 1 & 0x3F) : Int(k & 0x1F)
    }

    /// Beginnt der Zugriff mit einem Bild, ab dem man dekodieren kann? H.264: IDR oder I-Slice
    /// (Blu-ray setzt Einstiege auch auf Nicht-IDR-I-Bilder); HEVC: IRAP (BLA, IDR, CRA).
    public static func schluesselbild(_ daten: [UInt8], format: String) -> Bool {
        let hevc = format == "hevc"
        for n in nals(daten) {
            let t = typ(n, hevc: hevc)
            if hevc {
                if (16...21).contains(t) { return true }
                if t < 16 { return false }
            } else {
                if t == 5 { return true }
                if t == 1 {
                    // first_mb_in_slice, slice_type: 2 oder 7 = I
                    var r = Bitleser(Array(n.dropFirst().prefix(8)))
                    _ = r.ue()
                    let s = r.ue()
                    return s == 2 || s == 7
                }
            }
        }
        return false
    }

    /// Parametersaetze im Zugriff (mit NAL-Kopf, wie sie in avcC/hvcC gehoeren).
    public static func parametersaetze(_ daten: [UInt8], format: String) -> (vps: [UInt8]?, sps: [UInt8]?, pps: [UInt8]?) {
        let hevc = format == "hevc"
        var v: [UInt8]?, s: [UInt8]?, p: [UInt8]?
        for n in nals(daten) {
            switch (hevc, typ(n, hevc: hevc)) {
            case (true, 32): v = v ?? Array(n)
            case (true, 33), (false, 7): s = s ?? Array(n)
            case (true, 34), (false, 8): p = p ?? Array(n)
            default: break
            }
        }
        return (v, s, p)
    }

    /// Alle verschiedenen Parametersaetze aus mehreren Zugriffen, je ID der erste (H.264: SPS- und
    /// PPS-ID; HEVC: VPS- und PPS-ID, SPS nach Inhalt). Blu-ray-H.264 hat oft mehrere PPS (etwa fuer
    /// I- und B-Bilder). `neuDefiniert`: dieselbe ID kommt mit anderem Inhalt wieder (manche Discs
    /// definieren PPS 0 alle paar Bilder neu); dann gehoeren die Parametersaetze in die Proben.
    public static func alleParametersaetze(_ zugriffe: [[UInt8]], format: String)
        -> (vps: [[UInt8]], sps: [[UInt8]], pps: [[UInt8]], neuDefiniert: Bool) {
        let hevc = format == "hevc"
        var v: [[UInt8]] = [], s: [[UInt8]] = [], p: [[UInt8]] = []
        var ids: [String: [UInt8]] = [:]
        var neu = false
        func id(_ n: ArraySlice<UInt8>, _ t: Int) -> String {
            var b = Bitleser(HEVC.ohneEmulation(Array(n.dropFirst(hevc ? 2 : 1).prefix(16))))
            switch (hevc, t) {
            case (true, 32): return "v\(b.bits(4))"
            case (true, 34): return "p\(b.ue())"
            case (true, _): return "s" + n.map { String($0, radix: 16) }.joined()
            case (false, 7): b.ueberspringe(24); return "s\(b.ue())"
            default: return "p\(b.ue())"
            }
        }
        for d in zugriffe {
            for n in nals(d) {
                let t = typ(n, hevc: hevc)
                guard hevc ? [32, 33, 34].contains(t) : [7, 8].contains(t), n.count > (hevc ? 2 : 1) else { continue }
                let k = id(n, t)
                if let alt = ids[k] { if !alt.elementsEqual(n) { neu = true }; continue }
                ids[k] = Array(n)
                switch t {
                case 32: v.append(Array(n))
                case 33, 7: s.append(Array(n))
                default: p.append(Array(n))
                }
            }
        }
        return (v, s, p, neu)
    }

    /// Probe fuer `avc1`/`hvc1`: NAL-Einheiten mit 4 Byte Laenge, ohne Trenner, Parametersaetze und Fueller.
    /// `parameter`: Parametersaetze in der Probe lassen (wie `ffmpeg -c copy`).
    public static func probe(_ daten: [UInt8], format: String, parameter: Bool = false) -> [UInt8] {
        let hevc = format == "hevc"
        let weg: Set<Int> = hevc ? (parameter ? [35, 38] : [32, 33, 34, 35, 38]) : (parameter ? [9, 12] : [7, 8, 9, 12])
        var r: [UInt8] = []
        r.reserveCapacity(daten.count + 16)
        for n in nals(daten) where !weg.contains(typ(n, hevc: hevc)) {
            let l = UInt32(n.count)
            r += [UInt8(l >> 24), UInt8(l >> 16 & 0xFF), UInt8(l >> 8 & 0xFF), UInt8(l & 0xFF)]
            r += n
        }
        return r
    }

    /// Laenge als 16 Bit big-endian (eigene Funktion: aeltere Swift-Compiler leiten aus
    /// `[UInt8(..), UInt8(..)] + x` sonst `[Any]` ab, etwa Xcode 26 auf den GitHub-Runnern).
    static func laenge16(_ n: Int) -> [UInt8] { [UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] }

    /// AVCDecoderConfigurationRecord (ISO/IEC 14496-15, 5.3.3.1), Laengen mit 4 Byte.
    public static func avcC(sps: [UInt8], pps: [UInt8]) -> [UInt8]? { avcC(sps: [sps], pps: [pps]) }

    /// avcC mit mehreren SPS und PPS (Profil und Level aus dem ersten SPS).
    public static func avcC(sps alle: [[UInt8]], pps: [[UInt8]]) -> [UInt8]? {
        guard let sps = alle.first, sps.count >= 4, !pps.isEmpty, alle.count < 32, pps.count < 256 else { return nil }
        var r: [UInt8] = [1, sps[1], sps[2], sps[3], 0xFF, 0xE0 | UInt8(alle.count)]
        for x in alle { r += Self.laenge16(x.count); r += x }
        r.append(UInt8(pps.count))
        for x in pps { r += Self.laenge16(x.count); r += x }
        if [100, 110, 122, 144].contains(sps[1]), let v = Strom.h264(Array(sps.dropFirst())) {
            let t = UInt8((v.bittiefe ?? 8) - 8)
            r += [0xFC | 1, 0xF8 | t, 0xF8 | t, 0]     // 4:2:0, Bittiefe Luma und Chroma, keine SPS-Erweiterung
        }
        return r
    }

    /// HEVCDecoderConfigurationRecord (ISO/IEC 14496-15, 8.3.3.1), Laengen mit 4 Byte.
    public static func hvcC(vps: [UInt8], sps: [UInt8], pps: [UInt8]) -> [UInt8]? { hvcC(vps: [vps], sps: [sps], pps: [pps]) }

    /// hvcC mit mehreren Parametersaetzen je Art (Profil und Level aus dem ersten SPS).
    public static func hvcC(vps: [[UInt8]], sps alle: [[UInt8]], pps: [[UInt8]]) -> [UInt8]? {
        guard let sps = alle.first, !vps.isEmpty, !pps.isEmpty else { return nil }
        let s = HEVC.ohneEmulation(Array(sps.dropFirst(2)))
        guard s.count >= 13, let v = Strom.hevc(Array(sps.dropFirst(2))) else { return nil }
        let maxSub = Int(s[0] >> 1 & 7), verschachtelt = s[0] & 1
        var r: [UInt8] = [1] + Array(s[1...12])                 // Profil, Kompatibilitaet, Einschraenkungen, Level
        let t = UInt8((v.bittiefe ?? 8) - 8)
        r += [0xF0, 0x00, 0xFC, 0xFC | 1, 0xF8 | t, 0xF8 | t, 0, 0]
        r += [UInt8((maxSub + 1) << 3) | verschachtelt << 2 | 3, 3]
        for (typ, liste) in [(UInt8(32), vps), (33, alle), (34, pps)] {
            r += [0x80 | typ, UInt8(liste.count >> 8), UInt8(liste.count & 0xFF)]
            for n in liste { r += Self.laenge16(n.count); r += n }
        }
        return r
    }

    // MARK: Ton

    /// AC-3-Rahmengroesse in 16-Bit-Woertern je frmsizecod/2 fuer 48, 44,1 und 32 kHz (A/52 Tabelle 5.18).
    static let ac3Woerter: [[Int]] = [
        [64, 69, 96], [80, 87, 120], [96, 104, 144], [112, 121, 168], [128, 139, 192], [160, 174, 240],
        [192, 208, 288], [224, 243, 336], [256, 278, 384], [320, 348, 480], [384, 417, 576], [448, 487, 672],
        [512, 557, 768], [640, 696, 960], [768, 835, 1152], [896, 975, 1344], [1024, 1114, 1536],
        [1152, 1253, 1728], [1280, 1393, 1920],
    ]

    public struct DolbyRahmen: Sendable, Equatable {
        public var daten: [UInt8]
        /// AC-3 oder unabhaengiger E-AC-3-Teilstrom (beginnt eine Probe).
        public var unabhaengig: Bool
        /// Abtastwerte je Rahmen (AC-3 1536, E-AC-3 256 je Block).
        public var proben: Int
        public var abtastrate: Int
    }

    /// PES-Einheit einer Blu-ray-Spur mit AC-3-Kern, die ein Kernrahmen ist. `stream_id_extension`:
    /// TrueHD (stream_type 0x83) 0x76 fuer den Kern, 0x72 fuer TrueHD; E-AC-3 (0x84) 0x71 fuer den
    /// Kern, 0x72 fuer den abhaengigen Teilstrom. Ohne Erweiterung entscheidet der Anfang: AC-3-Sync
    /// `0B 77` mit gueltigem AC-3-Kopf (bsid <= 10); TrueHD beginnt mit Pruefnibble und Laenge,
    /// E-AC-3 hat bsid 16.
    public static func ac3Kern(_ e: PESEinheit) -> Bool {
        if let x = e.erweiterung { return x == 0x76 || x == 0x71 }
        let b = e.daten
        return b.count >= 6 && b[0] == 0x0B && b[1] == 0x77 && b[5] >> 3 <= 10 && b[4] >> 6 < 3
    }

    /// `stream_id_extension` aus der PES-Erweiterung (ISO 13818-1, 2.4.3.7), oder `nil`.
    static func streamIdErweiterung(_ d: [UInt8], kopf: Int) -> UInt8? {
        let f = d[7]
        guard f & 1 != 0 else { return nil }
        var i = 9
        if f & 0xC0 == 0x80 { i += 5 } else if f & 0xC0 == 0xC0 { i += 10 }
        if f & 0x20 != 0 { i += 6 }
        if f & 0x10 != 0 { i += 3 }
        if f & 0x08 != 0 { i += 1 }
        if f & 0x04 != 0 { i += 1 }
        if f & 0x02 != 0 { i += 2 }
        guard i < kopf else { return nil }
        let e = d[i]
        i += 1
        if e & 0x80 != 0 { i += 16 }
        if e & 0x40 != 0 { guard i < kopf else { return nil }; i += 1 + Int(d[i]) }
        if e & 0x20 != 0 { i += 2 }
        if e & 0x10 != 0 { i += 2 }
        guard e & 0x01 != 0, i + 1 < kopf, d[i + 1] & 0x80 == 0 else { return nil }
        return d[i + 1] & 0x7F
    }

    /// Syncframes von AC-3 und E-AC-3 hintereinander.
    public static func dolbyRahmen(_ b: [UInt8]) -> [DolbyRahmen] {
        var r: [DolbyRahmen] = []
        var i = 0
        while i + 6 <= b.count {
            guard b[i] == 0x0B, b[i + 1] == 0x77 else { i += 1; continue }
            let bsid = b[i + 5] >> 3
            var laenge = 0, unabhaengig = true, proben = 1536, rate = 48000
            if bsid <= 10 {
                let fscod = Int(b[i + 4] >> 6), code = Int(b[i + 4] & 0x3F)
                guard fscod < 3, code / 2 < ac3Woerter.count else { i += 1; continue }
                var w = ac3Woerter[code / 2][fscod]
                if fscod == 1, code & 1 == 1 { w += 1 }
                laenge = w * 2
                rate = [48000, 44100, 32000][fscod]
            } else if bsid <= 16 {
                let strmtyp = b[i + 2] >> 6
                laenge = ((Int(b[i + 2] & 7) << 8 | Int(b[i + 3])) + 1) * 2
                unabhaengig = strmtyp != 1
                let fscod = Int(b[i + 4] >> 6)
                let bloecke = fscod == 3 ? 6 : [1, 2, 3, 6][Int(b[i + 4] >> 4 & 3)]
                proben = 256 * bloecke
                rate = fscod == 3 ? [24000, 22050, 16000, 0][Int(b[i + 4] >> 4 & 3)] : [48000, 44100, 32000][fscod]
            } else { i += 1; continue }
            guard laenge > 6, i + laenge <= b.count else { break }
            r.append(DolbyRahmen(daten: Array(b[i..<(i + laenge)]), unabhaengig: unabhaengig, proben: proben, abtastrate: rate))
            i += laenge
        }
        return r
    }

    public struct ADTSRahmen: Sendable, Equatable {
        public var roh: [UInt8]
        /// Audio Object Type (profile + 1), Index der Abtastrate, Kanalkonfiguration.
        public var objektTyp: Int
        public var rateIndex: Int
        public var kanaele: Int
    }

    public static let aacRaten = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// AAC-Rahmen aus ADTS (ISO/IEC 13818-7, 6.2), ohne die Koepfe.
    public static func adts(_ b: [UInt8]) -> [ADTSRahmen] {
        var r: [ADTSRahmen] = []
        var i = 0
        while i + 7 <= b.count {
            guard b[i] == 0xFF, b[i + 1] & 0xF6 == 0xF0 else { i += 1; continue }
            let ohneCRC = b[i + 1] & 1 == 1
            let laenge = Int(b[i + 3] & 3) << 11 | Int(b[i + 4]) << 3 | Int(b[i + 5] >> 5)
            let kopf = ohneCRC ? 7 : 9
            guard laenge > kopf, i + laenge <= b.count else { break }
            r.append(ADTSRahmen(roh: Array(b[(i + kopf)..<(i + laenge)]), objektTyp: Int(b[i + 2] >> 6) + 1,
                                rateIndex: Int(b[i + 2] >> 2 & 0xF), kanaele: Int(b[i + 2] & 1) << 2 | Int(b[i + 3] >> 6)))
            i += laenge
        }
        return r
    }
}
