#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Any JSON value. Integers stay integers (important for JSON-RPC IDs).
public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case whole(Int)
    case number(Double)
    case text(String)
    case list([JSONValue])
    case object([String: JSONValue])
}

// MARK: - Access

extension JSONValue {
    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var text: String? {
        if case .text(let s) = self { return s }
        return nil
    }

    public var whole: Int? {
        switch self {
        case .whole(let i): return i
        case .number(let d) where d.rounded() == d && abs(d) < 9.0e15: return Int(d)
        default: return nil
        }
    }

    public var number: Double? {
        switch self {
        case .whole(let i): return Double(i)
        case .number(let d): return d
        default: return nil
        }
    }

    public var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var object: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var list: [JSONValue]? {
        if case .list(let l) = self { return l }
        return nil
    }

    public var isZero: Bool {
        if case .null = self { return true }
        return false
    }

    /// JSON Schema type name of this value.
    public var typeName: String {
        switch self {
        case .null: return "null"
        case .bool: return "boolean"
        case .whole: return "integer"
        case .number(let d): return d.rounded() == d ? "integer" : "number"
        case .text: return "string"
        case .list: return "array"
        case .object: return "object"
        }
    }
}

// MARK: - Literals

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int) { self = .whole(value) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .list(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, b in b }))
    }
    public init(nilLiteral: ()) { self = .null }
}

// MARK: - Codable

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? c.decode(Int.self) {
            self = .whole(i)
        } else if let d = try? c.decode(Double.self) {
            self = .number(d)
        } else if let s = try? c.decode(String.self) {
            self = .text(s)
        } else if let l = try? c.decode([JSONValue].self) {
            self = .list(l)
        } else if let o = try? c.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .whole(let i): try c.encode(i)
        case .number(let d): try c.encode(d)
        case .text(let s): try c.encode(s)
        case .list(let l): try c.encode(l)
        case .object(let o): try c.encode(o)
        }
    }
}

// MARK: - Conversion

extension JSONValue {
    /// Reads JSON bytes.
    public static func readInto(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Compact JSON with sorted keys.
    public func data(pretty: Bool = false) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data("null".utf8)
    }

    public func jsonText(pretty: Bool = false) -> String {
        String(decoding: data(pretty: pretty), as: UTF8.self)
    }

    /// Converts an Encodable into a JSON value (keys as in the CodingKeys).
    public static func off<T: Encodable>(_ value: T) throws -> JSONValue {
        try readInto(JSONEncoder().encode(value))
    }

    /// Converts this value into a Decodable.
    public func asValue<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: data())
    }

    /// Equality with numbers compared by value: `.whole(12)` equals `.number(12.0)`. JSON does not
    /// distinguish the notations `12` and `12.0`.
    public func equal(_ other: JSONValue) -> Bool {
        switch (self, other) {
        case (.whole, .number), (.number, .whole), (.number, .number), (.whole, .whole):
            return number == other.number
        case (.list(let a), .list(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.equal($1) }
        case (.object(let a), .object(let b)):
            return a.count == b.count && a.allSatisfy { k, v in b[k].map { v.equal($0) } ?? false }
        default:
            return self == other
        }
    }

    /// First deviation as a path, `nil` if equal (for test messages).
    public func deviation(from other: JSONValue, path: String = "$") -> String? {
        switch (self, other) {
        case (.object(let a), .object(let b)):
            for k in Set(a.keys).union(b.keys).sorted() {
                guard let x = a[k] else { return "\(path).\(k): missing on the left" }
                guard let y = b[k] else { return "\(path).\(k): missing on the right" }
                if let f = x.deviation(from: y, path: "\(path).\(k)") { return f }
            }
            return nil
        case (.list(let a), .list(let b)):
            if a.count != b.count { return "\(path): \(a.count) vs. \(b.count) items" }
            for (i, (x, y)) in zip(a, b).enumerated() {
                if let f = x.deviation(from: y, path: "\(path)[\(i)]") { return f }
            }
            return nil
        default:
            return equal(other) ? nil : "\(path): \(jsonText()) vs. \(other.jsonText())"
        }
    }
}
