/// Evaluation of the Range header (RFC 9110, 14.1.2 and 14.2) as a pure function.
///
/// Several ranges are merged if they overlap or touch. If more than one remains after that,
/// the server answers only with the part that contains the first satisfiable range of the
/// request (206; RFC 9110 14.2 allows this, docs/offen.md item 7).
/// No known player needs multipart/byteranges, and the whole file with 200 would be the most
/// expensive response for 50 GB disc images.
enum RangeRequest: Equatable {
    /// No or invalid Range header: 200, whole file.
    case whole
    /// One satisfiable range: 206 with Content-Range. Bounds inclusive.
    case part(ClosedRange<UInt64>)
    /// Syntactically valid, but no range satisfiable: 416 with `Content-Range: bytes */size`.
    case unsatisfiable

    static func evaluate(_ header: String?, size: UInt64) -> RangeRequest {
        guard let header else { return .whole }
        let t = header.withoutBorder(" \t")
        guard let equal = t.firstIndex(of: "="),
              t[..<equal].withoutBorder(" \t").lowercased() == "bytes" else { return .whole }
        var ranges: [ClosedRange<UInt64>] = []   // satisfiable ones, in request order
        var syntacticallyValid = false
        for raw in t[t.index(after: equal)...].split(separator: ",", omittingEmptySubsequences: false) {
            let s = raw.withoutBorder(" \t")
            if s.isEmpty { continue }   // empty list elements are allowed
            guard let dash = s.firstIndex(of: "-") else { return .whole }
            let left = String(s[..<dash]), right = String(s[s.index(after: dash)...])
            if left.isEmpty {
                // Suffix: the last n bytes
                guard let n = number(right) else { return .whole }
                syntacticallyValid = true
                if n == 0 || size == 0 { continue }
                ranges.append((size - min(n, size))...(size - 1))
            } else {
                guard let a = number(left) else { return .whole }
                let b: UInt64?
                if right.isEmpty { b = nil } else {
                    guard let z = number(right) else { return .whole }
                    b = z
                }
                if let b, b < a { return .whole }   // last < first makes the whole header invalid
                syntacticallyValid = true
                if a >= size { continue }
                ranges.append(a...min(b ?? (size - 1), size - 1))
            }
        }
        guard syntacticallyValid else { return .whole }
        guard let earliest = ranges.first else { return .unsatisfiable }
        let together = summarize(ranges)
        return .part(together.first { $0.contains(earliest.lowerBound) } ?? earliest)
    }

    /// Digits only; numbers that are too large become UInt64.max (bounds are clamped anyway).
    static func number(_ s: String) -> UInt64? {
        guard !s.isEmpty, s.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return UInt64(s) ?? .max
    }

    static func summarize(_ b: [ClosedRange<UInt64>]) -> [ClosedRange<UInt64>] {
        var r: [ClosedRange<UInt64>] = []
        for x in b.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            // Overlapping or directly adjacent (l.upperBound < size, so no overflow)
            if let l = r.last, x.lowerBound <= l.upperBound + 1 {
                r[r.count - 1] = l.lowerBound...max(l.upperBound, x.upperBound)
                continue
            }
            r.append(x)
        }
        return r
    }
}

extension StringProtocol {
    func withoutBorder(_ characters: String) -> String {
        var s = Substring(self)
        while let f = s.first, characters.contains(f) { s.removeFirst() }
        while let l = s.last, characters.contains(l) { s.removeLast() }
        return String(s)
    }
}
