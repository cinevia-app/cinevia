/// Job IDs before 2.0 were `auf-12`; 2.0 hands out `job-12`. The old form is still accepted in requests, and
/// `/api/v1` keeps answering with it.
extension LegacyV1 {
    static let jobPrefix = "auf-"   // wire-compat for app build 18, remove after 2.0.0

    /// `auf-12` -> 12; anything else nil.
    static func jobNumber(_ id: String) -> Int64? { AccessGrant.number(id, prefix: jobPrefix) }

    /// Every v2 job ID inside a v1 text (IDs, paths, messages): `job-12` -> `auf-12`. Only where `job-` starts a
    /// word and digits follow.
    static func v1JobIds(_ s: String) -> String {
        guard s.contains("job-") else { return s }
        let c = Array(s)
        var out = "", i = 0
        while i < c.count {
            let starts = i + 4 < c.count && c[i] == "j" && c[i + 1] == "o" && c[i + 2] == "b" && c[i + 3] == "-" && c[i + 4].isASCII && c[i + 4].isNumber
            let wordStart = i == 0 || !(c[i - 1].isLetter || c[i - 1].isNumber || c[i - 1] == "_" || c[i - 1] == "-")
            if starts && wordStart { out += jobPrefix; i += 4 } else { out.append(c[i]); i += 1 }
        }
        return out
    }

    /// `Location` of a v1 response: v1 path and v1 job ID.
    static func location(_ l: String) -> String {
        let s = v1JobIds(l)
        return s.hasPrefix(v2Prefix + "/") ? v1Path(s) : s
    }
}
