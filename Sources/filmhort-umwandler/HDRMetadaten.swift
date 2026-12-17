import Foundation

/// Statische HDR10-Metadaten, wie sie im HEVC-Strom (SEI), in Matroska (Colour) und in MP4 (colr, mdcv, clli) stehen.
struct HDRMetadaten: Equatable, CustomStringConvertible {
    /// ISO/IEC 23001-8 Kennziffern: 9 = BT.2020, 1 = BT.709
    var primaries: Int
    /// 16 = PQ (SMPTE ST 2084), 18 = HLG, 1 = BT.709
    var transfer: Int
    /// 9 = BT.2020 nicht-konstant, 1 = BT.709
    var matrix: Int
    var vollerBereich = false
    var mastering: MasteringDisplay?
    var lichtpegel: Lichtpegel?

    struct MasteringDisplay: Equatable {
        /// Chromatizitaeten als (x, y) in 0.00002-Schritten (SEI-Einheit)
        var gruen: (UInt16, UInt16), blau: (UInt16, UInt16), rot: (UInt16, UInt16), weiss: (UInt16, UInt16)
        /// Leuchtdichte in 0.0001 cd/m2
        var max: UInt32, min: UInt32
        static func == (a: MasteringDisplay, b: MasteringDisplay) -> Bool {
            a.gruen == b.gruen && a.blau == b.blau && a.rot == b.rot && a.weiss == b.weiss && a.max == b.max && a.min == b.min
        }

        /// 24 Byte, Big-Endian, Reihenfolge G, B, R, Weiss, Max, Min wie im SEI D.2.28 (so erwarten es
        /// kCVImageBufferMasteringDisplayColorVolumeKey und kVTCompressionPropertyKey_MasteringDisplayColorVolume).
        var seiNutzlast: Data {
            var d = Data()
            for (x, y) in [gruen, blau, rot, weiss] { d.be16(x); d.be16(y) }
            d.be32(max); d.be32(min)
            return d
        }

        init?(seiNutzlast d: Data) {
            guard d.count == 24 else { return nil }
            func w(_ i: Int) -> UInt16 { UInt16(d[d.startIndex + i]) << 8 | UInt16(d[d.startIndex + i + 1]) }
            func l(_ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(d[d.startIndex + i + $1]) } }
            gruen = (w(0), w(2)); blau = (w(4), w(6)); rot = (w(8), w(10)); weiss = (w(12), w(14))
            max = l(16); min = l(20)
        }

        init(gruen: (UInt16, UInt16), blau: (UInt16, UInt16), rot: (UInt16, UInt16), weiss: (UInt16, UInt16), max: UInt32, min: UInt32) {
            self.gruen = gruen; self.blau = blau; self.rot = rot; self.weiss = weiss; self.max = max; self.min = min
        }

        var text: String {
            func c(_ p: (UInt16, UInt16)) -> String { String(format: "(%.4f, %.4f)", Double(p.0) * 0.00002, Double(p.1) * 0.00002) }
            return "R\(c(rot)) G\(c(gruen)) B\(c(blau)) W\(c(weiss)) " + String(format: "%.0f/%.4f cd/m2", Double(max) * 0.0001, Double(min) * 0.0001)
        }
    }

    struct Lichtpegel: Equatable {
        var maxCLL: UInt16, maxFALL: UInt16
        var seiNutzlast: Data { var d = Data(); d.be16(maxCLL); d.be16(maxFALL); return d }
        init?(seiNutzlast d: Data) {
            guard d.count == 4 else { return nil }
            maxCLL = UInt16(d[d.startIndex]) << 8 | UInt16(d[d.startIndex + 1])
            maxFALL = UInt16(d[d.startIndex + 2]) << 8 | UInt16(d[d.startIndex + 3])
        }
        init(maxCLL: UInt16, maxFALL: UInt16) { self.maxCLL = maxCLL; self.maxFALL = maxFALL }
    }

    var istHDR: Bool { transfer == 16 || transfer == 18 }
    var istPQ: Bool { transfer == 16 }

    /// Aus den Matroska-Colour-Angaben einer Videospur; fehlt alles, BT.709 annehmen.
    init(matroska f: MatroskaDatei.Farbe?) {
        primaries = f?.primaries ?? 2
        transfer = f?.transfer ?? 2
        matrix = f?.matrix ?? 2
        if primaries == 2 { primaries = 1 }
        if transfer == 2 { transfer = 1 }
        if matrix == 2 { matrix = 1 }
        vollerBereich = f?.bereich == 2
        if let m = f?.mastering, m.leuchtdichteMax > 0 {
            func s(_ p: (x: Double, y: Double)) -> (UInt16, UInt16) { (UInt16((p.x / 0.00002).rounded()), UInt16((p.y / 0.00002).rounded())) }
            mastering = MasteringDisplay(gruen: s(m.gruen), blau: s(m.blau), rot: s(m.rot), weiss: s(m.weiss),
                                         max: UInt32((m.leuchtdichteMax / 0.0001).rounded()), min: UInt32((m.leuchtdichteMin / 0.0001).rounded()))
        }
        if let cll = f?.maxCLL, let fall = f?.maxFALL, cll > 0 || fall > 0 {
            lichtpegel = Lichtpegel(maxCLL: UInt16(clamping: cll), maxFALL: UInt16(clamping: fall))
        }
    }

    init(primaries: Int, transfer: Int, matrix: Int, vollerBereich: Bool = false, mastering: MasteringDisplay? = nil, lichtpegel: Lichtpegel? = nil) {
        self.primaries = primaries; self.transfer = transfer; self.matrix = matrix
        self.vollerBereich = vollerBereich; self.mastering = mastering; self.lichtpegel = lichtpegel
    }

    var description: String {
        var t = "Primaries \(Self.name(primaries: primaries)), Transfer \(Self.name(transfer: transfer)), Matrix \(Self.name(matrix: matrix))"
        t += vollerBereich ? ", voller Bereich" : ", Videobereich"
        if let m = mastering { t += "\n  Mastering Display: \(m.text)" }
        if let l = lichtpegel { t += "\n  Content Light Level: MaxCLL \(l.maxCLL), MaxFALL \(l.maxFALL)" }
        return t
    }

    static func name(primaries p: Int) -> String {
        switch p { case 1: return "BT.709"; case 9: return "BT.2020"; case 12: return "P3-D65"; default: return "Kennziffer \(p)" }
    }
    static func name(transfer t: Int) -> String {
        switch t { case 1: return "BT.709"; case 16: return "PQ"; case 18: return "HLG"; default: return "Kennziffer \(t)" }
    }
    static func name(matrix m: Int) -> String {
        switch m { case 1: return "BT.709"; case 9: return "BT.2020 (nicht-konstant)"; case 10: return "BT.2020 (konstant)"; default: return "Kennziffer \(m)" }
    }
}

extension Data {
    mutating func be16(_ v: UInt16) { append(UInt8(v >> 8)); append(UInt8(v & 0xFF)) }
    mutating func be32(_ v: UInt32) { for s in [24, 16, 8, 0] { append(UInt8((v >> UInt32(s)) & 0xFF)) } }
}
