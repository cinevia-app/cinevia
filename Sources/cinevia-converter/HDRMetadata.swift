import CineviaProtocol
import Foundation

/// Static HDR10 metadata as found in the HEVC stream (SEI), in Matroska (Colour) and in MP4 (colr, mdcv, clli).
struct HDRMetadata: Equatable, CustomStringConvertible {
    /// ISO/IEC 23001-8 code points: 9 = BT.2020, 1 = BT.709
    var primaries: Int
    /// 16 = PQ (SMPTE ST 2084), 18 = HLG, 1 = BT.709
    var transfer: Int
    /// 9 = BT.2020 non-constant, 1 = BT.709
    var matrix: Int
    var fullRange = false
    var mastering: MasteringDisplay?
    var lightLevel: LightLevel?

    struct MasteringDisplay: Equatable {
        /// Chromaticities as (x, y) in steps of 0.00002 (SEI unit)
        var green: (UInt16, UInt16), blue: (UInt16, UInt16), red: (UInt16, UInt16), white: (UInt16, UInt16)
        /// Luminance in 0.0001 cd/m2
        var max: UInt32, min: UInt32
        static func == (a: MasteringDisplay, b: MasteringDisplay) -> Bool {
            a.green == b.green && a.blue == b.blue && a.red == b.red && a.white == b.white && a.max == b.max && a.min == b.min
        }

        /// 24 bytes, big-endian, order G, B, R, white, max, min as in SEI D.2.28 (as expected by
        /// kCVImageBufferMasteringDisplayColorVolumeKey and kVTCompressionPropertyKey_MasteringDisplayColorVolume).
        var seiPayload: Data {
            var d = Data()
            for (x, y) in [green, blue, red, white] { d.be16(x); d.be16(y) }
            d.be32(max); d.be32(min)
            return d
        }

        init?(seiPayload d: Data) {
            guard d.count == 24 else { return nil }
            func w(_ i: Int) -> UInt16 { UInt16(d[d.startIndex + i]) << 8 | UInt16(d[d.startIndex + i + 1]) }
            func l(_ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(d[d.startIndex + i + $1]) } }
            green = (w(0), w(2)); blue = (w(4), w(6)); red = (w(8), w(10)); white = (w(12), w(14))
            max = l(16); min = l(20)
        }

        init(green: (UInt16, UInt16), blue: (UInt16, UInt16), red: (UInt16, UInt16), white: (UInt16, UInt16), max: UInt32, min: UInt32) {
            self.green = green; self.blue = blue; self.red = red; self.white = white; self.max = max; self.min = min
        }

        var text: String {
            func c(_ p: (UInt16, UInt16)) -> String { String(format: "(%.4f, %.4f)", Double(p.0) * 0.00002, Double(p.1) * 0.00002) }
            return "R\(c(red)) G\(c(green)) B\(c(blue)) W\(c(white)) " + String(format: "%.0f/%.4f cd/m2", Double(max) * 0.0001, Double(min) * 0.0001)
        }
    }

    struct LightLevel: Equatable {
        var maxCLL: UInt16, maxCase: UInt16
        var seiPayload: Data { var d = Data(); d.be16(maxCLL); d.be16(maxCase); return d }
        init?(seiPayload d: Data) {
            guard d.count == 4 else { return nil }
            maxCLL = UInt16(d[d.startIndex]) << 8 | UInt16(d[d.startIndex + 1])
            maxCase = UInt16(d[d.startIndex + 2]) << 8 | UInt16(d[d.startIndex + 3])
        }
        init(maxCLL: UInt16, maxCase: UInt16) { self.maxCLL = maxCLL; self.maxCase = maxCase }
    }

    var isHDR: Bool { transfer == 16 || transfer == 18 }
    var isPQ: Bool { transfer == 16 }

    /// From the Matroska Colour elements of a video track; if all are missing, assume BT.709.
    init(matroska f: MatroskaFile.Color?) {
        primaries = f?.primaries ?? 2
        transfer = f?.transfer ?? 2
        matrix = f?.matrix ?? 2
        if primaries == 2 { primaries = 1 }
        if transfer == 2 { transfer = 1 }
        if matrix == 2 { matrix = 1 }
        fullRange = f?.range == 2
        if let m = f?.mastering, m.luminanceMax > 0 {
            func s(_ p: (x: Double, y: Double)) -> (UInt16, UInt16) { (UInt16(saturating: (p.x / 0.00002).rounded()), UInt16(saturating: (p.y / 0.00002).rounded())) }
            mastering = MasteringDisplay(green: s(m.green), blue: s(m.blue), red: s(m.red), white: s(m.white),
                                         max: UInt32(saturating: (m.luminanceMax / 0.0001).rounded()), min: UInt32(saturating: (m.luminanceMin / 0.0001).rounded()))
        }
        if let cll = f?.maxCLL, let caseItem = f?.maxCase, cll > 0 || caseItem > 0 {
            lightLevel = LightLevel(maxCLL: UInt16(clamping: cll), maxCase: UInt16(clamping: caseItem))
        }
    }

    init(primaries: Int, transfer: Int, matrix: Int, fullRange: Bool = false, mastering: MasteringDisplay? = nil, lightLevel: LightLevel? = nil) {
        self.primaries = primaries; self.transfer = transfer; self.matrix = matrix
        self.fullRange = fullRange; self.mastering = mastering; self.lightLevel = lightLevel
    }

    var description: String {
        var t = "Primaries \(Self.name(primaries: primaries)), Transfer \(Self.name(transfer: transfer)), Matrix \(Self.name(matrix: matrix))"
        t += fullRange ? ", full range" : ", video range"
        if let m = mastering { t += "\n  Mastering Display: \(m.text)" }
        if let l = lightLevel { t += "\n  Content Light Level: MaxCLL \(l.maxCLL), MaxFALL \(l.maxCase)" }
        return t
    }

    static func name(primaries p: Int) -> String {
        switch p { case 1: return "BT.709"; case 9: return "BT.2020"; case 12: return "P3-D65"; default: return "code point \(p)" }
    }
    static func name(transfer t: Int) -> String {
        switch t { case 1: return "BT.709"; case 16: return "PQ"; case 18: return "HLG"; default: return "code point \(t)" }
    }
    static func name(matrix m: Int) -> String {
        switch m { case 1: return "BT.709"; case 9: return "BT.2020 (non-constant)"; case 10: return "BT.2020 (constant)"; default: return "code point \(m)" }
    }
}

extension Data {
    mutating func be16(_ v: UInt16) { append(UInt8(v >> 8)); append(UInt8(v & 0xFF)) }
    mutating func be32(_ v: UInt32) { for s in [24, 16, 8, 0] { append(UInt8((v >> UInt32(s)) & 0xFF)) } }
}
