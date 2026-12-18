#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Constants and encoding of the protocol.
///
/// Field names on the wire are in `snake_case` and are listed in the `CodingKeys` of every type.
/// So work with plain coders (`WireProtocol.encoder`, `WireProtocol.decoder`); a
/// `keyDecodingStrategy` such as `.convertFromSnakeCase` would corrupt the keys.
public enum WireProtocol {
    /// Version of protocol/openapi.yaml these types are built from.
    public static let version = "2.0.0"
    /// Path prefix of the REST API.
    public static let path = "/api/v2"
    /// Bonjour/DNS-SD service.
    public static let bonjourService = "_cinevia._tcp"
    /// Suffix of the sidecar file next to the file: `<file>.cinevia.json`.
    public static let sidecarSuffix = ".cinevia.json"

    /// Compact, keys sorted, `/` not escaped.
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static var decoder: JSONDecoder { JSONDecoder() }

    public static func encode<T: Encodable>(_ value: T) throws -> Data { try encoder.encode(value) }

    public static func decode<T: Decodable>(_ type: T.Type, off data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }

    /// File name of the sidecar for a file, e.g. `The Divide (2011).mkv.cinevia.json`.
    public static func sidecarName(for filename: String) -> String { filename + sidecarSuffix }
}

/// Point in time per RFC 3339 in UTC, e.g. `2026-11-08T14:00:00Z`. Kept as text so it passes
/// through unchanged (fractional seconds, notation).
public typealias Timestamp = String

/// Opaque cursor for the next page.
public typealias Cursor = String

/// Enumeration that accepts unknown values (conformance G2: new values within v1 must not
/// disturb clients). Known values are available as static constants.
public protocol OpenEnum: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible where RawValue == String
{
    init(rawValue: String)
    /// All values the description knows.
    static var known: [Self] { get }
}

extension OpenEnum {
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// `false` for values of a newer protocol version.
    public var isKnown: Bool { Self.known.contains(self) }

    public var description: String { rawValue }
}

/// Page of a list: `{items, next}`. `next` is missing on the last page.
public struct Listing<Element: Codable & Sendable>: Codable, Sendable {
    public var items: [Element]
    public var next: Cursor?

    public init(_ items: [Element], next: Cursor? = nil) {
        self.items = items
        self.next = next
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case items, next }
}

extension Listing: Equatable where Element: Equatable {}

/// Width and height in pixels.
public struct Resolution: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case width, height }
}

/// Name and version of a program (server software, client during pairing).
public struct Program: Codable, Sendable, Equatable {
    public var name: String?
    public var version: String?

    public init(name: String? = nil, version: String? = nil) {
        self.name = name
        self.version = version
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, version }
}

// MARK: - Changeable

/// Field of a change with three states: missing (unchanged), `null` (delete) or a value.
/// Applies only to `IdentityChange`; elsewhere missing and `null` are the same.
public enum Changeable<Value: Codable & Sendable>: Sendable {
    case unchanged
    case delete
    case set(Value)

    public var value: Value? {
        if case .set(let w) = self { return w }
        return nil
    }
}

extension Changeable: Equatable where Value: Equatable {}

extension Changeable: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .delete }
}

extension Changeable: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = c.decodeNil() ? .delete : .set(try c.decode(Value.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .unchanged, .delete: try c.encodeNil()
        case .set(let w): try c.encode(w)
        }
    }
}

// The synthesized coders call these overloads: missing key = unchanged,
// `unchanged` is not written.
extension KeyedDecodingContainer {
    public func decode<W>(_ type: Changeable<W>.Type, forKey key: Key) throws -> Changeable<W> {
        guard contains(key) else { return .unchanged }
        if try decodeNil(forKey: key) { return .delete }
        return .set(try decode(W.self, forKey: key))
    }
}

extension KeyedEncodingContainer {
    public mutating func encode<W>(_ value: Changeable<W>, forKey key: Key) throws {
        switch value {
        case .unchanged: return
        case .delete: try encodeNil(forKey: key)
        case .set(let w): try encode(w, forKey: key)
        }
    }
}
