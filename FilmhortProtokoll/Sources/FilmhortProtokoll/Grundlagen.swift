#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Konstanten und Kodierung des Protokolls.
///
/// Feldnamen auf dem Draht sind deutsch in `snake_case` und stehen in den `CodingKeys` jedes Typs.
/// Deshalb mit einfachen Codern arbeiten (`Protokoll.encoder`, `Protokoll.decoder`); eine
/// `keyDecodingStrategy` wie `.convertFromSnakeCase` wuerde die Schluessel verfaelschen.
public enum Protokoll {
    /// Version von protokoll/openapi.yaml, nach der diese Typen gebaut sind.
    public static let version = "1.0.0-rc.1"
    /// Pfad-Praefix der REST-API.
    public static let pfad = "/api/v1"
    /// Bonjour/DNS-SD-Dienst.
    public static let bonjourDienst = "_filmhort._tcp"
    /// Endung der Sidecar-Datei neben der Datei: `<Datei>.mediathek.json`.
    public static let sidecarEndung = ".mediathek.json"

    /// Kompakt, Schluessel sortiert, `/` nicht maskiert.
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static var decoder: JSONDecoder { JSONDecoder() }

    public static func kodiere<T: Encodable>(_ wert: T) throws -> Data { try encoder.encode(wert) }

    public static func dekodiere<T: Decodable>(_ typ: T.Type, aus daten: Data) throws -> T {
        try decoder.decode(typ, from: daten)
    }

    /// Dateiname der Sidecar zu einer Datei, z. B. `The Divide (2011).mkv.mediathek.json`.
    public static func sidecarName(zu dateiname: String) -> String { dateiname + sidecarEndung }
}

/// Zeitpunkt nach RFC 3339 in UTC, z. B. `2026-11-08T14:00:00Z`. Als Text gefuehrt, damit er
/// unveraendert durchlaeuft (Nachkommastellen, Schreibweise).
public typealias Zeitpunkt = String

/// Undurchsichtiger Cursor fuer die naechste Seite.
public typealias Cursor = String

/// Aufzaehlung, die unbekannte Werte annimmt (Konformitaet G2: neue Werte innerhalb von v1 duerfen
/// Clients nicht stoeren). Bekannte Werte stehen als statische Konstanten bereit.
public protocol OffeneAufzaehlung: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible where RawValue == String
{
    init(rawValue: String)
    /// Alle Werte, die die Beschreibung kennt.
    static var bekannt: [Self] { get }
}

extension OffeneAufzaehlung {
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// `false` fuer Werte einer neueren Protokollversion.
    public var istBekannt: Bool { Self.bekannt.contains(self) }

    public var description: String { rawValue }
}

/// Seite einer Liste: `{eintraege, weiter}`. `weiter` fehlt auf der letzten Seite.
public struct Liste<Element: Codable & Sendable>: Codable, Sendable {
    public var eintraege: [Element]
    public var weiter: Cursor?

    public init(_ eintraege: [Element], weiter: Cursor? = nil) {
        self.eintraege = eintraege
        self.weiter = weiter
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case eintraege, weiter }
}

extension Liste: Equatable where Element: Equatable {}

/// Breite und Hoehe in Pixeln.
public struct Aufloesung: Codable, Sendable, Equatable {
    public var breite: Int
    public var hoehe: Int

    public init(breite: Int, hoehe: Int) {
        self.breite = breite
        self.hoehe = hoehe
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case breite, hoehe }
}

/// Name und Version eines Programms (Server-Software, Client beim Pairing).
public struct Programm: Codable, Sendable, Equatable {
    public var name: String?
    public var version: String?

    public init(name: String? = nil, version: String? = nil) {
        self.name = name
        self.version = version
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, version }
}

// MARK: - Aenderbar

/// Feld einer Aenderung mit drei Zustaenden: fehlt (unveraendert), `null` (loeschen) oder Wert.
/// Gilt nur fuer `IdentitaetAenderung`; sonst sind fehlend und `null` gleich.
public enum Aenderbar<Wert: Codable & Sendable>: Sendable {
    case unveraendert
    case loeschen
    case setzen(Wert)

    public var wert: Wert? {
        if case .setzen(let w) = self { return w }
        return nil
    }
}

extension Aenderbar: Equatable where Wert: Equatable {}

extension Aenderbar: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .loeschen }
}

extension Aenderbar: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = c.decodeNil() ? .loeschen : .setzen(try c.decode(Wert.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .unveraendert, .loeschen: try c.encodeNil()
        case .setzen(let w): try c.encode(w)
        }
    }
}

// Die synthetisierten Coder rufen diese Ueberladungen auf: fehlender Schluessel = unveraendert,
// `unveraendert` wird nicht geschrieben.
extension KeyedDecodingContainer {
    public func decode<W>(_ typ: Aenderbar<W>.Type, forKey key: Key) throws -> Aenderbar<W> {
        guard contains(key) else { return .unveraendert }
        if try decodeNil(forKey: key) { return .loeschen }
        return .setzen(try decode(W.self, forKey: key))
    }
}

extension KeyedEncodingContainer {
    public mutating func encode<W>(_ wert: Aenderbar<W>, forKey key: Key) throws {
        switch wert {
        case .unveraendert: return
        case .loeschen: try encodeNil(forKey: key)
        case .setzen(let w): try encode(w, forKey: key)
        }
    }
}
