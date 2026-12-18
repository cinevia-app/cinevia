import CineviaProtocol

/// Protocol version and Bonjour TXT names of /api/v1 (app build 18 checks them).
extension LegacyV1 {
    /// The protocol version /api/v1 reports; `/api/v2` reports `WireProtocol.version`.
    static let protocolVersion = "1.0.0-rc.1"

    /// TXT records under their v1 names, next to the v2 names (a TXT record may carry both).
    static func txt(fingerprint: String?) -> [(String, String)] {
        var t = [("protokoll_version", protocolVersion),   // wire-compat for app build 18, remove after 2.0.0
                 ("pfad", "/api/v1")]   // wire-compat for app build 18, remove after 2.0.0
        if let f = fingerprint { t.append(("schluessel_fingerabdruck", f)) }   // wire-compat for app build 18, remove after 2.0.0
        return t
    }

    /// v1 responses report the v1 protocol version (`protocol_versions`, `protocol_version` in v2 names).
    static func v1ProtocolVersion(_ v: JSONValue) -> JSONValue {
        switch v {
        case .object(let o):
            var r: [String: JSONValue] = [:]
            for (k, x) in o {
                if k == "protocol_versions", case .list = x { r[k] = .list([.text(protocolVersion)]) }
                else if k == "protocol_version", case .text = x { r[k] = .text(protocolVersion) }
                else { r[k] = v1ProtocolVersion(x) }
            }
            return .object(r)
        case .list(let l): return .list(l.map(v1ProtocolVersion))
        default: return v
        }
    }
}
