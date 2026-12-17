/// Grundbausteine von EBML (RFC 8794): Zahlen variabler Laenge, Elementkoepfe und Kindelemente
/// eines ganz geladenen Master-Elements.
enum EBML {
    /// Groesse "unbekannt" (alle Datenbits 1), z. B. ein Segment beim Live-Mitschnitt.
    static let unbekannt = UInt64.max

    /// Laenge einer vint aus ihrem ersten Byte, 0 wenn ungueltig.
    static func laenge(_ erstes: UInt8) -> Int { erstes == 0 ? 0 : erstes.leadingZeroBitCount + 1 }

    /// Element-ID mit Markerbit (0x1A45DFA3 usw.), hoechstens 4 Byte.
    static func id(_ b: [UInt8], _ i: Int) -> (id: UInt32, laenge: Int)? {
        guard i < b.count else { return nil }
        let n = laenge(b[i])
        guard n >= 1, n <= 4, i + n <= b.count else { return nil }
        var v: UInt32 = 0
        for k in 0..<n { v = v << 8 | UInt32(b[i + k]) }
        return (v, n)
    }

    /// Groesse ohne Markerbit; alle Datenbits 1 ergibt `unbekannt`.
    static func groesse(_ b: [UInt8], _ i: Int) -> (wert: UInt64, laenge: Int)? {
        guard i < b.count else { return nil }
        let n = laenge(b[i])
        guard n >= 1, n <= 8, i + n <= b.count else { return nil }
        let maske = UInt64(0xFF) >> UInt64(n)
        var v = UInt64(b[i]) & maske
        var alleEins = v == maske
        for k in 1..<n {
            v = v << 8 | UInt64(b[i + k])
            alleEins = alleEins && b[i + k] == 0xFF
        }
        return (alleEins ? unbekannt : v, n)
    }
}

/// Ein Element in einem geladenen Puffer.
struct Element {
    var id: UInt32
    var inhalt: Range<Int>
}

/// Ein ganz geladenes Master-Element (Info, Tracks, Chapters, SeekHead).
struct EBMLPuffer {
    let b: [UInt8]

    /// Kindelemente in `bereich`. Ein abgeschnittenes letztes Element wird mit dem genommen, was da ist.
    func kinder(_ bereich: Range<Int>? = nil) throws -> [Element] {
        let bereich = bereich ?? 0..<b.count
        var r: [Element] = []
        var i = bereich.lowerBound
        while i < bereich.upperBound {
            if b[i] == 0 { break }   // Fuellbytes am Ende
            guard let (id, il) = EBML.id(b, i), let (g, gl) = EBML.groesse(b, i + il) else {
                throw MatroskaFehler.defekt("EBML-Zahl bei Byte \(i)")
            }
            let start = i + il + gl
            guard start <= bereich.upperBound else { break }
            if g == EBML.unbekannt || UInt64(bereich.upperBound - start) < g {
                if g != EBML.unbekannt { r.append(Element(id: id, inhalt: start..<bereich.upperBound)) }
                break
            }
            r.append(Element(id: id, inhalt: start..<(start + Int(g))))
            i = start + Int(g)
        }
        return r
    }

    func uint(_ e: Element) -> UInt64 {
        var v: UInt64 = 0
        for x in b[e.inhalt].prefix(8) { v = v << 8 | UInt64(x) }
        return v
    }

    func float(_ e: Element) -> Double {
        switch e.inhalt.count {
        case 4: Double(Float(bitPattern: UInt32(truncatingIfNeeded: uint(e))))
        case 8: Double(bitPattern: uint(e))
        default: 0
        }
    }

    func text(_ e: Element) -> String {
        let s = b[e.inhalt]
        return String(decoding: s.prefix { $0 != 0 }, as: UTF8.self)
    }

    func bytes(_ e: Element) -> [UInt8] { Array(b[e.inhalt]) }
}

public enum MatroskaFehler: Error, Equatable, CustomStringConvertible {
    case keinEBML
    case docType(String)
    case fehlt(String)
    case defekt(String)
    case zuGross(String, UInt64)

    public var description: String {
        switch self {
        case .keinEBML: "keine EBML-Datei"
        case let .docType(t): "DocType \(t) wird nicht unterstuetzt"
        case let .fehlt(s): "fehlt: \(s)"
        case let .defekt(s): "Matroska defekt: \(s)"
        case let .zuGross(s, n): "\(s) zu gross (\(n) Byte)"
        }
    }
}
