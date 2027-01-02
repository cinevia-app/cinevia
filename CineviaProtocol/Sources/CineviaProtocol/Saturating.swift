/// Numbers from outside (requests, sidecar files, stored rows, media files) can have any size. `Int(1e300)`, `Int(.nan)`
/// and `Int.max + 1` end the process; these variants stay at the nearest value that fits.
extension FixedWidthInteger {
    /// Like `Int(x)` (towards zero), but limited to the range of the type; NaN is 0.
    public init(saturating x: Double) {
        if let v = Self(exactly: x.rounded(.towardZero)) { self = v } else { self = x.isNaN ? 0 : x < 0 ? .min : .max }
    }

    /// `self + other`, limited to the range of the type.
    public func addingSaturating(_ other: Self) -> Self {
        let (v, over) = addingReportingOverflow(other)
        return !over ? v : other < 0 ? .min : .max
    }
}
