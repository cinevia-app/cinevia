#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Beliebiger JSON-Wert. Ganze Zahlen bleiben ganze Zahlen (wichtig fuer JSON-RPC-IDs).
public enum JSONWert: Sendable, Hashable {
    case null
    case bool(Bool)
    case ganz(Int)
    case zahl(Double)
    case text(String)
    case liste([JSONWert])
    case objekt([String: JSONWert])
}

// MARK: - Zugriff

extension JSONWert {
    public subscript(schluessel: String) -> JSONWert? {
        if case .objekt(let o) = self { return o[schluessel] }
        return nil
    }

    public var text: String? {
        if case .text(let s) = self { return s }
        return nil
    }

    public var ganz: Int? {
        switch self {
        case .ganz(let i): return i
        case .zahl(let d) where d.rounded() == d && abs(d) < 9.0e15: return Int(d)
        default: return nil
        }
    }

    public var zahl: Double? {
        switch self {
        case .ganz(let i): return Double(i)
        case .zahl(let d): return d
        default: return nil
        }
    }

    public var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var objekt: [String: JSONWert]? {
        if case .objekt(let o) = self { return o }
        return nil
    }

    public var liste: [JSONWert]? {
        if case .liste(let l) = self { return l }
        return nil
    }

    public var istNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// JSON-Schema-Typname dieses Werts.
    public var typName: String {
        switch self {
        case .null: return "null"
        case .bool: return "boolean"
        case .ganz: return "integer"
        case .zahl(let d): return d.rounded() == d ? "integer" : "number"
        case .text: return "string"
        case .liste: return "array"
        case .objekt: return "object"
        }
    }
}

// MARK: - Literale

extension JSONWert: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int) { self = .ganz(value) }
    public init(floatLiteral value: Double) { self = .zahl(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONWert...) { self = .liste(elements) }
    public init(dictionaryLiteral elements: (String, JSONWert)...) {
        self = .objekt(Dictionary(elements, uniquingKeysWith: { _, b in b }))
    }
    public init(nilLiteral: ()) { self = .null }
}

// MARK: - Codable

extension JSONWert: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? c.decode(Int.self) {
            self = .ganz(i)
        } else if let d = try? c.decode(Double.self) {
            self = .zahl(d)
        } else if let s = try? c.decode(String.self) {
            self = .text(s)
        } else if let l = try? c.decode([JSONWert].self) {
            self = .liste(l)
        } else if let o = try? c.decode([String: JSONWert].self) {
            self = .objekt(o)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "kein JSON-Wert")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .ganz(let i): try c.encode(i)
        case .zahl(let d): try c.encode(d)
        case .text(let s): try c.encode(s)
        case .liste(let l): try c.encode(l)
        case .objekt(let o): try c.encode(o)
        }
    }
}

// MARK: - Umwandlung

extension JSONWert {
    /// Liest JSON-Bytes.
    public static func lies(_ daten: Data) throws -> JSONWert {
        try JSONDecoder().decode(JSONWert.self, from: daten)
    }

    /// Kompaktes JSON mit sortierten Schluesseln.
    public func daten(huebsch: Bool = false) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = huebsch ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data("null".utf8)
    }

    public func jsonText(huebsch: Bool = false) -> String {
        String(decoding: daten(huebsch: huebsch), as: UTF8.self)
    }

    /// Wandelt ein Encodable in einen JSON-Wert (Schluessel wie in den CodingKeys).
    public static func aus<T: Encodable>(_ wert: T) throws -> JSONWert {
        try lies(JSONEncoder().encode(wert))
    }

    /// Wandelt diesen Wert in ein Decodable.
    public func als<T: Decodable>(_ typ: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: daten())
    }

    /// Gleichheit mit Zahlen nach Wert: `.ganz(12)` gleich `.zahl(12.0)`. JSON unterscheidet die
    /// Schreibweisen `12` und `12.0` nicht.
    public func gleich(_ anderer: JSONWert) -> Bool {
        switch (self, anderer) {
        case (.ganz, .zahl), (.zahl, .ganz), (.zahl, .zahl), (.ganz, .ganz):
            return zahl == anderer.zahl
        case (.liste(let a), .liste(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.gleich($1) }
        case (.objekt(let a), .objekt(let b)):
            return a.count == b.count && a.allSatisfy { k, v in b[k].map { v.gleich($0) } ?? false }
        default:
            return self == anderer
        }
    }

    /// Erste Abweichung als Pfad, `nil` bei Gleichheit (fuer Testmeldungen).
    public func abweichung(zu anderer: JSONWert, pfad: String = "$") -> String? {
        switch (self, anderer) {
        case (.objekt(let a), .objekt(let b)):
            for k in Set(a.keys).union(b.keys).sorted() {
                guard let x = a[k] else { return "\(pfad).\(k): fehlt links" }
                guard let y = b[k] else { return "\(pfad).\(k): fehlt rechts" }
                if let f = x.abweichung(zu: y, pfad: "\(pfad).\(k)") { return f }
            }
            return nil
        case (.liste(let a), .liste(let b)):
            if a.count != b.count { return "\(pfad): \(a.count) gegen \(b.count) Eintraege" }
            for (i, (x, y)) in zip(a, b).enumerated() {
                if let f = x.abweichung(zu: y, pfad: "\(pfad)[\(i)]") { return f }
            }
            return nil
        default:
            return gleich(anderer) ? nil : "\(pfad): \(jsonText()) gegen \(anderer.jsonText())"
        }
    }
}
