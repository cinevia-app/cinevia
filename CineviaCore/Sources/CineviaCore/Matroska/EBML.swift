/// EBML basics (RFC 8794): variable-length integers, element headers and child elements
/// of a fully loaded master element.
enum EBML {
    /// Size "unknown" (all data bits 1), e.g. a segment in a live recording.
    static let unknown = UInt64.max

    /// Length of a vint from its first byte, 0 if invalid.
    static func length(_ first: UInt8) -> Int { first == 0 ? 0 : first.leadingZeroBitCount + 1 }

    /// Element ID with marker bit (0x1A45DFA3 etc.), at most 4 bytes.
    static func id(_ b: [UInt8], _ i: Int) -> (id: UInt32, length: Int)? {
        guard i < b.count else { return nil }
        let n = length(b[i])
        guard n >= 1, n <= 4, i + n <= b.count else { return nil }
        var v: UInt32 = 0
        for k in 0..<n { v = v << 8 | UInt32(b[i + k]) }
        return (v, n)
    }

    /// Size without marker bit; all data bits 1 yields `unknown`.
    static func size(_ b: [UInt8], _ i: Int) -> (value: UInt64, length: Int)? {
        guard i < b.count else { return nil }
        let n = length(b[i])
        guard n >= 1, n <= 8, i + n <= b.count else { return nil }
        let mask = UInt64(0xFF) >> UInt64(n)
        var v = UInt64(b[i]) & mask
        var allOne = v == mask
        for k in 1..<n {
            v = v << 8 | UInt64(b[i + k])
            allOne = allOne && b[i + k] == 0xFF
        }
        return (allOne ? unknown : v, n)
    }
}

/// An element in a loaded buffer.
struct Element {
    var id: UInt32
    var content: Range<Int>
}

/// A fully loaded master element (Info, Tracks, Chapters, SeekHead).
struct EBMLBuffer {
    let b: [UInt8]

    /// Child elements in `range`. A truncated last element is taken with whatever is there.
    func children(_ range: Range<Int>? = nil) throws -> [Element] {
        let range = range ?? 0..<b.count
        var r: [Element] = []
        var i = range.lowerBound
        while i < range.upperBound {
            if b[i] == 0 { break }   // padding bytes at the end
            guard let (id, il) = EBML.id(b, i), let (g, gl) = EBML.size(b, i + il) else {
                throw MatroskaError.broken("EBML number at byte \(i)")
            }
            let start = i + il + gl
            guard start <= range.upperBound else { break }
            if g == EBML.unknown || UInt64(range.upperBound - start) < g {
                if g != EBML.unknown { r.append(Element(id: id, content: start..<range.upperBound)) }
                break
            }
            r.append(Element(id: id, content: start..<(start + Int(g))))
            i = start + Int(g)
        }
        return r
    }

    func uint(_ e: Element) -> UInt64 {
        var v: UInt64 = 0
        for x in b[e.content].prefix(8) { v = v << 8 | UInt64(x) }
        return v
    }

    func float(_ e: Element) -> Double {
        switch e.content.count {
        case 4: Double(Float(bitPattern: UInt32(truncatingIfNeeded: uint(e))))
        case 8: Double(bitPattern: uint(e))
        default: 0
        }
    }

    func text(_ e: Element) -> String {
        let s = b[e.content]
        return String(decoding: s.prefix { $0 != 0 }, as: UTF8.self)
    }

    func bytes(_ e: Element) -> [UInt8] { Array(b[e.content]) }
}

public enum MatroskaError: Error, Equatable, CustomStringConvertible {
    case noEBML
    case docType(String)
    case missing(String)
    case broken(String)
    case tooLarge(String, UInt64)

    public var description: String {
        switch self {
        case .noEBML: "not an EBML file"
        case let .docType(t): "DocType \(t) is not supported"
        case let .missing(s): "missing: \(s)"
        case let .broken(s): "Matroska broken: \(s)"
        case let .tooLarge(s, n): "\(s) too large (\(n) bytes)"
        }
    }
}
