#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// Small subset of JSON Schema 2020-12, enough for tool inputs:
/// type (also as a list), enum, const, required, properties, additionalProperties (bool),
/// items, minimum, maximum, minLength, maxLength, minItems, maxItems, anyOf.
/// Everything else is ignored (better too lenient than wrongly rejecting).
public enum SchemaChecker {
    /// Returns the list of violations, empty if valid.
    public static func check(_ value: JSONValue, against schema: JSONValue, path: String = "") -> [String] {
        guard case .object(let s) = schema else { return [] }
        var failure: [String] = []
        let place = path.isEmpty ? "input" : path

        if let anyOf = s["anyOf"]?.list {
            let matches = anyOf.contains { check(value, against: $0, path: path).isEmpty }
            if !matches { failure.append("\(place): matches none of the allowed forms") }
        }

        if let type = s["type"] {
            let allowed: [String] = type.list?.compactMap(\.text) ?? [type.text].compactMap { $0 }
            if !allowed.isEmpty && !matchesType(value, allowed) {
                failure.append("\(place): \(allowed.joined(separator: " or ")) expected, got \(value.typeName)")
                return failure
            }
        }
        if let e = s["enum"]?.list, !e.contains(where: { equal($0, value) }) {
            let values = e.map { $0.jsonText() }.joined(separator: ", ")
            failure.append("\(place): allowed are \(values)")
        }
        if let c = s["const"], !equal(c, value) {
            failure.append("\(place): must be \(c.jsonText())")
        }
        if let z = value.number {
            if let min = s["minimum"]?.number, z < min { failure.append("\(place): at least \(format(min))") }
            if let max = s["maximum"]?.number, z > max { failure.append("\(place): at most \(format(max))") }
        }
        if let t = value.text {
            if let min = s["minLength"]?.whole, t.count < min { failure.append("\(place): at least \(min) characters") }
            if let max = s["maxLength"]?.whole, t.count > max { failure.append("\(place): at most \(max) characters") }
        }
        if let l = value.list {
            if let min = s["minItems"]?.whole, l.count < min { failure.append("\(place): at least \(min) items") }
            if let max = s["maxItems"]?.whole, l.count > max { failure.append("\(place): at most \(max) items") }
            if let items = s["items"] {
                for (i, el) in l.enumerated() { failure += check(el, against: items, path: "\(place)[\(i)]") }
            }
        }
        if let o = value.object {
            let properties = s["properties"]?.object ?? [:]
            for name in s["required"]?.list?.compactMap(\.text) ?? [] where o[name] == nil {
                failure.append("\(path.isEmpty ? name : path + "." + name): missing")
            }
            for (name, el) in o.sorted(by: { $0.key < $1.key }) {
                let subpath = path.isEmpty ? name : path + "." + name
                if let it = properties[name] {
                    failure += check(el, against: it, path: subpath)
                } else if s["additionalProperties"]?.bool == false {
                    failure.append("\(subpath): unknown field")
                }
            }
        }
        return failure
    }

    static func matchesType(_ w: JSONValue, _ types: [String]) -> Bool {
        types.contains { t in
            switch (t, w) {
            case ("null", .null), ("boolean", .bool), ("string", .text), ("array", .list), ("object", .object): return true
            case ("number", .whole), ("number", .number): return true
            case ("integer", _): return w.whole != nil
            default: return false
            }
        }
    }

    static func equal(_ a: JSONValue, _ b: JSONValue) -> Bool {
        if let x = a.number, let y = b.number { return x == y }
        return a == b
    }

    static func format(_ d: Double) -> String {
        d.rounded() == d ? String(Int(saturating: d)) : String(d)
    }
}
