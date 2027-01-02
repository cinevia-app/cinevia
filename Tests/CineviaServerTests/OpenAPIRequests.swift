import CineviaProtocol
import Foundation

/// Requests with one extreme number each, built from `protocol/openapi.yaml`: for every operation with a JSON body
/// every numeric field, for every operation its numeric query and path parameters.
struct OpenAPIRequests {
    /// As JSON text: Foundation would round them or refuse to write them.
    static let extremes = ["1e300", "-1e300", "-1", "9223372036854775807", "-9223372036854775808", "9223372036854775808", "5e-324", "1e19"]

    struct Call { var method: String; var path: String; var body: String? }
    struct Operation { var name: String; var calls: [Call] }

    struct UnreadLine: Error { var text: String }

    let root: JSONValue

    init() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("protocol/openapi.yaml")
        var y = YAML(try String(contentsOf: file, encoding: .utf8))
        root = y.node(indent: 0)
        // A notation the reader does not know would silently leave out everything behind it
        if y.i < y.lines.count { throw UnreadLine(text: String(y.lines[y.i].text)) }
    }

    // MARK: Operations

    /// `replace`: IDs for the path parameters, e.g. `title_id`.
    func operations(ids: [String: String]) -> [Operation] {
        var r: [Operation] = []
        for (path, item) in (root["paths"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
            for method in ["get", "put", "post", "patch", "delete"] {
                guard let op = item[method] else { continue }
                let all = ((item["parameters"]?.list ?? []) + (op["parameters"]?.list ?? [])).map(resolved)
                func filled(_ number: String?, only: String? = nil) -> String {
                    var p = path
                    for x in all where x["in"]?.text == "path" {
                        guard let name = x["name"]?.text else { continue }
                        let numeric = x["schema"].map(isNumber) == true
                        let value = name == only ? number! : ids[name] ?? (numeric ? "1" : "x")
                        p = p.replacingOccurrences(of: "{\(name)}", with: value)
                    }
                    return "/api/v2" + p
                }
                var calls: [Call] = []
                for x in all {
                    guard let name = x["name"]?.text, let s = x["schema"], isNumber(s) || ["after", "file_id", "title_id"].contains(name) else { continue }
                    for n in Self.extremes {
                        if x["in"]?.text == "query" {
                            calls.append(.init(method: method, path: filled(nil) + "?\(name)=\(name == "after" ? "s" : "")\(n)", body: nil))
                        } else if x["in"]?.text == "path" {
                            calls.append(.init(method: method, path: filled((ids[name].map { $0.prefix { !$0.isNumber } }.map(String.init) ?? "") + n, only: name), body: nil))
                        }
                    }
                }
                if let s = op["requestBody"]?["content"]?["application/json"]?["schema"] {
                    calls += bodies(s, ids).map { .init(method: method, path: filled(nil), body: $0) }
                }
                if !calls.isEmpty { r.append(.init(name: "\(method.uppercased()) \(path)", calls: calls)) }
            }
        }
        return r
    }

    /// Every GET route with its path filled from `ids` (`{title_id}` ...); a parameter without a value fails loudly as `{name}`.
    func reads(ids: [String: String]) -> [(route: String, path: String)] {
        (root["paths"]?.object ?? [:]).filter { $0.value["get"] != nil }.keys.sorted().map { route in
            (route, ids.reduce(route) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) })
        }
    }

    // MARK: Bodies

    /// One body per numeric field, extreme value and value of an enumeration on the same level (`command`, `kind`): the
    /// required fields are filled, so that the number is what the server has to judge.
    func bodies(_ schema: JSONValue, _ ids: [String: String]) -> [String] {
        variants(schema, name: "", ids: ids, depth: 0).flatMap { v in Self.extremes.map { v.replacingOccurrences(of: Self.mark, with: $0) } }
    }

    private static let mark = "\u{1}"

    /// JSON texts with exactly one `mark` in place of a number.
    private func variants(_ raw: JSONValue, name: String, ids: [String: String], depth: Int) -> [String] {
        guard depth < 6 else { return [] }
        let s = resolved(raw)
        if isNumber(s) { return [Self.mark] }
        for k in ["oneOf", "anyOf", "allOf"] {
            if let l = s[k]?.list { return l.flatMap { variants($0, name: name, ids: ids, depth: depth) } }
        }
        if let i = s["items"] { return variants(i, name: name, ids: ids, depth: depth + 1).map { "[\($0)]" } }
        guard var fields = s["properties"]?.object else { return [] }
        // The description leaves the content open; these are the numbers the server reads from it
        if fields["parameter"] != nil {
            fields["parameter"] = ["type": "object", "properties": .object(Dictionary(uniqueKeysWithValues:
                ["frame_rate", "track", "channels", "bitrate", "second", "duration"].map { ($0, ["type": "number"]) }))]
        }
        let required = Set(s["required"]?.list?.compactMap(\.text) ?? [])
        var base = fields.filter { required.contains($0.key) }.mapValues { sample($0, name: "", ids: ids, depth: depth) }
        for k in base.keys { base[k] = sample(fields[k]!, name: k, ids: ids, depth: depth) }
        // Values of the enumeration that says what the numbers mean
        let kinds = ["command", "kind", "status"].compactMap { k in fields[k].flatMap { resolved($0)["enum"]?.list }.map { (k, $0.compactMap(\.text)) } }.first
        var r: [String] = []
        for (k, f) in fields.sorted(by: { $0.key < $1.key }) {
            for v in variants(f, name: k, ids: ids, depth: depth + 1) {
                for x in kinds?.1 ?? [""] {
                    var o = base
                    if let kinds { o[kinds.0] = "\"\(x)\"" }
                    for id in ["title_id", "file_id", "source_id"] where fields[id] != nil && o[id] == nil { o[id] = sample(fields[id]!, name: id, ids: ids, depth: depth) }
                    o[k] = v
                    r.append(Self.object(o))
                }
            }
        }
        return r
    }

    private static func object(_ o: [String: String]) -> String {
        "{" + o.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",") + "}"
    }

    /// A plausible value.
    private func sample(_ raw: JSONValue, name: String, ids: [String: String], depth: Int) -> String {
        let s = resolved(raw)
        if let id = ids[name] { return "\"\(id)\"" }
        if let e = s["enum"]?.list?.first?.text { return "\"\(e)\"" }
        if let e = (s["oneOf"] ?? s["anyOf"] ?? s["allOf"])?.list?.first { return sample(e, name: name, ids: ids, depth: depth + 1) }
        if isNumber(s) { return "\(s["minimum"]?.whole ?? 1)" }
        if types(s).contains("boolean") { return "true" }
        if s["format"]?.text == "date-time" { return "\"2026-11-08T21:02:11Z\"" }
        if let i = s["items"] { return depth < 6 ? "[\(sample(i, name: "", ids: ids, depth: depth + 1))]" : "[]" }
        if let p = s["properties"]?.object {
            let required = s["required"]?.list?.compactMap(\.text) ?? []
            guard depth < 6 else { return "{}" }
            return Self.object(Dictionary(uniqueKeysWithValues: required.compactMap { k in p[k].map { (k, sample($0, name: k, ids: ids, depth: depth + 1)) } }))
        }
        if types(s).contains("object") { return "{}" }
        return "\"x\""
    }

    private func types(_ s: JSONValue) -> [String] { s["type"]?.text.map { [$0] } ?? s["type"]?.list?.compactMap(\.text) ?? [] }
    private func isNumber(_ raw: JSONValue) -> Bool { !Set(types(resolved(raw))).isDisjoint(with: ["integer", "number"]) }

    private func resolved(_ s: JSONValue) -> JSONValue {
        guard let r = s["$ref"]?.text else { return s }
        return r.split(separator: "/").dropFirst().reduce(root) { $0[String($1)] ?? .null }
    }

    // MARK: YAML

    /// As much YAML as `openapi.yaml` uses: maps, lists and scalars by indentation, `[]`/`{}`; long texts are skipped.
    private struct YAML {
        var lines: [(indent: Int, text: Substring)]
        var i = 0

        init(_ t: String) {
            lines = t.split(separator: "\n").compactMap { l in
                let s = l.drop { $0 == " " }
                return s.isEmpty || s.first == "#" ? nil : (l.count - s.count, s)
            }
        }

        mutating func node(indent: Int) -> JSONValue {
            guard i < lines.count, lines[i].indent >= indent else { return .null }
            return isItem(lines[i].text) ? list(lines[i].indent) : map(lines[i].indent)
        }

        private func isItem(_ s: Substring) -> Bool { s == "-" || s.hasPrefix("- ") }

        private mutating func list(_ n: Int) -> JSONValue {
            var r: [JSONValue] = []
            while i < lines.count, lines[i].indent == n, isItem(lines[i].text) {
                let rest = lines[i].text.dropFirst().drop { $0 == " " }
                if Self.key(rest) != nil {
                    lines[i] = (n + lines[i].text.count - rest.count, rest)
                    r.append(map(lines[i].indent))
                } else {
                    i += 1
                    r.append(Self.scalar(rest))
                    skip(deeper: n)
                }
            }
            return .list(r)
        }

        private mutating func map(_ n: Int) -> JSONValue {
            var r: [String: JSONValue] = [:]
            while i < lines.count, lines[i].indent == n, !isItem(lines[i].text), let (k, v) = Self.key(lines[i].text) {
                i += 1
                if v.isEmpty {
                    let next = i < lines.count ? lines[i] : (0, "")
                    if next.0 > n || next.0 == n && isItem(next.1) { r[k] = node(indent: next.0) } else { r[k] = .null }
                } else {
                    r[k] = Self.scalar(v)
                    skip(deeper: n)
                }
            }
            return .object(r)
        }

        private mutating func skip(deeper n: Int) { while i < lines.count, lines[i].indent > n { i += 1 } }

        /// `key: value` or `"key": value`
        private static func key(_ s: Substring) -> (String, Substring)? {
            if let q = s.first, q == "\"" || q == "'" {
                guard let e = s.dropFirst().firstIndex(of: q), s[s.index(after: e)...].hasPrefix(":") else { return nil }
                return (String(s[s.index(after: s.startIndex)..<e]), s[s.index(e, offsetBy: 2)...].drop { $0 == " " })
            }
            guard let d = s.firstIndex(of: ":"), s.index(after: d) == s.endIndex || s[s.index(after: d)] == " " else { return nil }
            return (String(s[..<d]), s[s.index(after: d)...].drop { $0 == " " })
        }

        private static func scalar(_ s: Substring) -> JSONValue {
            if let q = s.first, q == "\"" || q == "'" { return .text(String(s.dropFirst().prefix { $0 != q })) }
            if s == "[]" { return .list([]) }
            if s == "{}" { return .object([:]) }
            if s == "true" || s == "false" { return .bool(s == "true") }
            if let n = Int(s) { return .whole(n) }
            if let d = Double(s) { return .number(d) }
            return .text(String(s))
        }
    }
}
