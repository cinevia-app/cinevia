/// Liest Byte-Bereiche aus einer Quelle fester Groesse: lokale Datei, Datei in einem Abbild,
/// spaeter HTTP Range. Alle Leser im Disc-Kern arbeiten nur gegen dieses Protokoll.
public protocol Bereichsleser: Sendable {
    /// Gesamtgroesse in Bytes.
    var groesse: UInt64 { get }

    /// Liest genau `bereich`. Ein Bereich ueber das Ende hinaus ist ein Fehler
    /// (`LeseFehler.ausserhalb`); Aufrufer kuerzen vorher selbst.
    func lies(_ bereich: Range<UInt64>) async throws -> [UInt8]
}

/// Leser, der einen Bereich im Voraus anfordern kann: das Betriebssystem liest ihn in den Seitencache, ohne dass der
/// Aufrufer wartet (Linux `posix_fadvise` WILLNEED, macOS `F_RDADVISE`). Der Server nutzt das beim Start eines
/// HLS-Streams: unter fremder Last wartet sonst jedes Lesefenster einzeln in der Warteschlange der Platte.
/// Ein Hinweis, kein Lesen: Fehler und Bereiche ueber das Ende hinaus bleiben ohne Folgen.
public protocol Vorlesbar: Sendable {
    func vorlesen(_ bereich: Range<UInt64>)
}

public enum LeseFehler: Error, Equatable, CustomStringConvertible {
    case ausserhalb(Range<UInt64>, groesse: UInt64)
    case kurzGelesen(erwartet: Int, erhalten: Int)
    case system(String, code: Int32)

    public var description: String {
        switch self {
        case let .ausserhalb(b, g): "Bereich \(b) ausserhalb der Groesse \(g)"
        case let .kurzGelesen(e, h): "nur \(h) von \(e) Bytes gelesen"
        case let .system(was, code): "\(was): Fehler \(code)"
        }
    }
}

extension Bereichsleser {
    /// Liest ab `position` hoechstens `anzahl` Bytes (am Ende entsprechend weniger).
    public func lies(ab position: UInt64, hoechstens anzahl: Int) async throws -> [UInt8] {
        guard position < groesse else { return [] }
        let ende = min(groesse, position + UInt64(anzahl))
        return try await lies(position..<ende)
    }

    func pruefe(_ bereich: Range<UInt64>) throws {
        if bereich.upperBound > groesse { throw LeseFehler.ausserhalb(bereich, groesse: groesse) }
    }
}

/// Bytes im Speicher, vor allem fuer Tests und kleine Strukturen.
public struct Speicherleser: Bereichsleser {
    public let bytes: [UInt8]
    public init(_ bytes: [UInt8]) { self.bytes = bytes }
    public var groesse: UInt64 { UInt64(bytes.count) }
    public func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        try pruefe(bereich)
        return Array(bytes[Int(bereich.lowerBound)..<Int(bereich.upperBound)])
    }
}

/// Teilbereich eines anderen Lesers, z. B. ein zusammenhaengender Abschnitt.
public struct Ausschnitt: Bereichsleser {
    public let basis: any Bereichsleser
    public let start: UInt64
    public let groesse: UInt64
    public init(_ basis: any Bereichsleser, start: UInt64, groesse: UInt64) {
        self.basis = basis; self.start = start; self.groesse = groesse
    }
    public func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        try pruefe(bereich)
        return try await basis.lies((start + bereich.lowerBound)..<(start + bereich.upperBound))
    }
}
