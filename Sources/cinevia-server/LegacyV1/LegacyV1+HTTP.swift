import CineviaProtocol
import Foundation

/// `/api/v1` as a thin layer over `/api/v2`: the request is rewritten to v2 names (path segments, query
/// keys and values, JSON body), handled by the v2 router, and the JSON response is rewritten back to v1
/// names with the German message texts. All names come from `LegacyV1+Map.swift`.
extension LegacyV1 {
    static let v1Prefix = "/api/v1"   // wire-compat for app build 18, remove after 2.0.0
    static let v2Prefix = "/api/v2"

    /// v2 -> v1, built once from the v1 -> v2 maps.
    static let segmentsBack = reversed(segments)
    static let toolsBack = reversed(tools)

    static func reversed(_ m: [String: String]) -> [String: String] {
        Dictionary(m.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    }

    static func isV1(_ uri: String) -> Bool {
        uri == v1Prefix || uri.hasPrefix(v1Prefix + "/") || uri.hasPrefix(v1Prefix + "?")
    }

    // MARK: Requests (v1 -> v2)

    /// `/api/v1/titel/tit-1?suche=a` -> `/api/v2/titles/tit-1?search=a`.
    static func requestURI(_ uri: String) -> String {
        let parts = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts[0].dropFirst(v1Prefix.count))
        var r = v2Prefix + path.split(separator: "/", omittingEmptySubsequences: false)
            .map { segments[String($0)] ?? values[String($0)] ?? String($0) }.joined(separator: "/")
        if parts.count > 1 {
            r += "?" + parts[1].split(separator: "&", omittingEmptySubsequences: false).map { item -> String in
                let kv = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = keys[String(kv[0])] ?? String(kv[0])
                guard kv.count > 1 else { return key }
                return key + "=" + queryValue(String(kv[1]), values)
            }.joined(separator: "&")
        }
        return r
    }

    /// A query value: a list (`a,b`), each item with an optional `-` (descending sort).
    static func queryValue(_ v: String, _ map: [String: String]) -> String {
        v.split(separator: ",", omittingEmptySubsequences: false).map { item -> String in
            let s = String(item)
            if s.hasPrefix("-"), let m = map[String(s.dropFirst())] { return "-" + m }
            return map[s] ?? s
        }.joined(separator: ",")
    }

    static func requestBody(_ body: [UInt8]) -> [UInt8] {
        guard !body.isEmpty, let v = try? JSON.decode(JSONValue.self, body) else { return body }
        return JSON.encode(translate(v, keys: keys, values: values))
    }

    // MARK: Responses (v2 -> v1)

    static func isJSON(_ contentType: String?) -> Bool {
        guard let c = contentType?.lowercased() else { return false }
        return c.hasPrefix("application/json") || c.hasPrefix("application/problem+json")
    }

    static func responseBody(_ body: [UInt8]) -> [UInt8] {
        guard !body.isEmpty, let v = try? JSON.decode(JSONValue.self, body) else { return body }
        return JSON.encode(response(v))
    }

    /// German texts first (they are rendered from v2 codes and values), then the names.
    static func response(_ v: JSONValue) -> JSONValue {
        translate(germanTexts(withoutNew(v1ProtocolVersion(v))), keys: keysBack, values: valuesBack, paths: true)
    }

    /// Fields added after v1 was frozen (damaged files, HD DVD, 2.1.0): app build 18 never sees them. HD DVD stays `bluray` there.
    /// The same for inviting from a device and own devices away from home.
    static let newKeys: Set<String> = ["integrity", "damaged", "disc_format", "encrypted", "may_invite", "away_allowed", "guest", "away"]

    static func withoutNew(_ v: JSONValue) -> JSONValue {
        switch v {
        case .object(let o): .object(o.filter { !newKeys.contains($0.key) }.reduce(into: [:]) { r, e in
                r[e.key] = switch e.key {
                case "formats": knownFormats(e.value)
                case "permissions": knownPermissions(e.value)
                case "extensions": knownExtensions(e.value)
                default: withoutNew(e.value)
                }
            })
        case .list(let l): .list(l.map(withoutNew))
        default: v
        }
    }

    private static func knownPermissions(_ v: JSONValue) -> JSONValue {
        guard case .list(let l) = v else { return withoutNew(v) }
        return .list(l.filter { $0 != .text("invite") })
    }

    /// The kids area came after v1 was frozen
    private static func knownExtensions(_ v: JSONValue) -> JSONValue {
        guard case .list(let l) = v else { return v }
        return .list(l.filter { $0 != .text(Extension.kidsArea.rawValue) })
    }

    private static func knownFormats(_ v: JSONValue) -> JSONValue {
        guard case .list(let l) = v, l.contains(.text("hddvd")) else { return v }
        return .list(l.contains(.text("bluray")) ? l.filter { $0 != .text("hddvd") } : l.map { $0 == .text("hddvd") ? .text("bluray") : $0 })
    }

    /// Every `<field>` next to `<field>_code` gets the German text of the code.
    static func germanTexts(_ v: JSONValue) -> JSONValue {
        switch v {
        case .object(let o):
            var r = o.mapValues(germanTexts)
            for (k, c) in o where k.hasSuffix("_code") {
                let field = String(k.dropLast(5))
                guard case let .text(code) = c, r[field] != nil else { continue }
                var values: [String: JSONValue] = [:]
                if case let .object(w)? = o[field + "_values"] { values = w }
                if let text = germanText(code, v1Values(values)) { r[field] = .text(text) }
            }
            return .object(r)
        case .list(let l):
            return .list(l.map(germanTexts))
        default:
            return v
        }
    }

    static func germanText(_ code: String, _ values: [String: JSONValue]) -> String? {
        guard let template = germanCatalog[code] else { return nil }
        var text = MessageCatalog.text(code, values, catalog: germanCatalog, style: germanStyle, partText: { germanText($0, v1Values($1)) ?? $0 })
        // The trust of a review reason was appended outside the template in v1.
        if case let .whole(t)? = values["trust"], !template.contains("{trust}") { text += ", Vertrauen \(t) %" }   // wire-compat for app build 18, remove after 2.0.0
        return text
    }

    /// Values of a message as v1 wrote them (names kept v2: the German templates use the v2 placeholders).
    static func v1Values(_ values: [String: JSONValue]) -> [String: JSONValue] {
        var r: [String: JSONValue] = [:]
        for (k, v) in values {
            if k.hasSuffix("_values") || k.hasSuffix("_code") { r[k] = v; continue }
            r[k] = valueBack(v, keyNames: fieldKeys.contains(k))
        }
        return r
    }

    /// Message values that name a field: their text is a key name.
    static let fieldKeys: Set<String> = ["field", "fields"]

    static func valueBack(_ v: JSONValue, keyNames: Bool) -> JSONValue {
        switch v {
        case .text(let s):
            if s.hasPrefix(v2Prefix + "/") { return .text(v1Path(s)) }
            return .text((keyNames ? keysBack[s] : nil) ?? valuesBack[s] ?? s)
        case .list(let l): return .list(l.map { valueBack($0, keyNames: keyNames) })
        default: return v
        }
    }

    // MARK: JSON

    /// Keys through `keys` (also `<field>_code` and `<field>_values`), strings through `values`.
    /// With `paths`, `/api/v2/...` strings become `/api/v1/...` paths.
    static func translate(_ v: JSONValue, keys: [String: String], values: [String: String], paths: Bool = false) -> JSONValue {
        switch v {
        case .object(let o):
            var r: [String: JSONValue] = [:]
            // RFC 9457 problem: `type`, `title` and `status` are the same in v1 and v2
            let problem = o["type"] == .text("about:blank")
            for (k, x) in o {
                if problem, k == "title" || k == "type" { r[k] = x; continue }
                if paths, fieldKeys.contains(k) { r[key(k, keys)] = valueBack(x, keyNames: true); continue }
                r[key(k, keys)] = translate(x, keys: keys, values: values, paths: paths)
            }
            return .object(r)
        case .list(let l):
            return .list(l.map { translate($0, keys: keys, values: values, paths: paths) })
        case .text(let t):
            let s = paths ? (v1DVDTitleName(t) ?? v1JobIds(t)) : t
            if paths, s.hasPrefix(v2Prefix + "/") { return .text(v1Path(s)) }
            return .text(values[s] ?? s)
        default:
            return v
        }
    }

    static func key(_ k: String, _ keys: [String: String]) -> String {
        if let m = keys[k] { return m }
        for suffix in ["_code", "_values", "_werte"] where k.hasSuffix(suffix) {   // wire-compat for app build 18, remove after 2.0.0
            let base = String(k.dropLast(suffix.count))
            let s = keys[suffix.dropFirst().description].map { "_" + $0 } ?? suffix
            return (keys[base] ?? base) + s
        }
        return k
    }

    /// `/api/v2/files/dat-1/stream?access=x` -> `/api/v1/dateien/dat-1/stream?zugang=x`.
    static func v1Path(_ s: String) -> String {
        let parts = s.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var r = v1Prefix + parts[0].dropFirst(v2Prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            .map { segmentsBack[String($0)] ?? valuesBack[String($0)] ?? String($0) }.joined(separator: "/")
        if parts.count > 1 {
            r += "?" + parts[1].split(separator: "&", omittingEmptySubsequences: false).map { item -> String in
                let kv = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = keysBack[String(kv[0])] ?? String(kv[0])
                return kv.count > 1 ? key + "=" + queryValue(String(kv[1]), valuesBack) : key
            }.joined(separator: "&")
        }
        return r
    }
}
