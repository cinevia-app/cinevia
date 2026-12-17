#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortProtokoll

/// `<Datei>.mediathek.json` in der Form von Zweig protokoll-2 (eine Datei je Abbild oder Film, Liste
/// `titel`). Liest auch die alte Form von main (`titel_id`, `dateien`). Entfaellt, sobald
/// FilmhortProtokoll auf main die neue Form hat (docs/offen.md 19).
struct SidecarJeDatei: Codable, Sendable, Equatable {
    struct DateiTeil: Codable, Sendable, Equatable {
        var art: DateiArt
        var groesse: Int64
        var sha256: String?
        var pfade: [String]
        /// Fehlt = `original`.
        var herkunft: Dateiherkunft? = nil
        var umwandlung: Umwandlung? = nil
        /// Technik der einzigen Fassung (nicht bei Abbildern mit mehreren Titeln), nur zur Auskunft.
        var technik: Technik? = nil
        enum CodingKeys: String, CodingKey { case art, groesse, sha256, pfade, herkunft, umwandlung, technik }
    }

    /// Bei `herkunft: umwandler`: damit ein spaeteres Neurechnen weiss, was hier liegt.
    struct Umwandlung: Codable, Sendable, Equatable {
        var art: AuftragArt
        /// Pfad des Originals relativ zur Quelle.
        var quelle: String
        var ziel: JSONWert?
        var parameter: [String: JSONWert]?
        var umwandler: String?
        var erzeugtAm: Zeitpunkt?
        enum CodingKeys: String, CodingKey { case art, quelle, ziel, parameter, umwandler, erzeugtAm = "erzeugt_am" }
    }

    struct TitelTeil: Codable, Sendable, Equatable {
        var titelId: String
        var art: TitelArt
        var playlist: String?
        var dauer: Double?
        var identitaet: Identitaet
        enum CodingKeys: String, CodingKey { case titelId = "titel_id", art, playlist, dauer, identitaet }
    }

    var format = Sidecar.formatName
    var version = 1
    var datei: DateiTeil
    var titel: [TitelTeil]
    var geschriebenAm: Zeitpunkt

    enum CodingKeys: String, CodingKey { case format, version, datei, titel, geschriebenAm = "geschrieben_am" }

    init(datei: DateiTeil, titel: [TitelTeil], geschriebenAm: Zeitpunkt) {
        self.datei = datei; self.titel = titel; self.geschriebenAm = geschriebenAm
    }

    static func pfad(zu datei: String) -> String { datei + Protokoll.sidecarEndung }

    /// nil, wenn es keine gibt; Fehler, wenn sie da, aber nicht lesbar ist (dann nicht ueberschreiben).
    static func lesen(zu datei: String) throws -> SidecarJeDatei? {
        let p = pfad(zu: datei)
        guard Posix.info(p)?.istDatei == true else { return nil }
        guard let b = Posix.lesen(p, hoechstens: 1 << 20) else { throw SidecarFehler.unlesbar(p) }
        let d = Data(b)
        if let neu = try? Protokoll.decoder.decode(SidecarJeDatei.self, from: d), neu.format == Sidecar.formatName { return neu }
        if let alt = try? Protokoll.decoder.decode(AlteSidecar.self, from: d), alt.format == Sidecar.formatName {
            let erste = alt.dateien.first
            return SidecarJeDatei(
                datei: DateiTeil(art: erste?.art ?? Technikleser.dateiArt(datei), groesse: erste?.groesse ?? 0,
                                 sha256: erste?.sha256, pfade: erste?.pfade ?? []),
                titel: [TitelTeil(titelId: alt.titelId, art: alt.art, playlist: erste?.playlist, dauer: erste?.dauer,
                                  identitaet: alt.identitaet)],
                geschriebenAm: alt.geschriebenAm)
        }
        throw SidecarFehler.unlesbar(p)
    }

    /// Schreibt ueber eine temporaere Datei und `rename`, damit Leser nie eine halbe Datei sehen.
    func schreiben(zu datei: String) throws {
        let e = Protokoll.encoder
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        let b = Array(try e.encode(self)) + [0x0A]
        let ziel = Self.pfad(zu: datei)
        try Posix.schreibeAtomar(ziel, b, wie: datei)
    }
}

/// Alte Form von main (ein Titel, Liste `dateien`), nur noch zum Lesen. `FilmhortProtokoll.Sidecar`
/// hat seit protokoll-2 die neue Form; dieser Typ haelt die alte bis zur Umstellung (docs/offen.md 19).
private struct AlteSidecar: Decodable {
    struct SidecarDatei: Decodable {
        var art: DateiArt
        var groesse: Int64
        var dauer: Double?
        var sha256: String?
        var playlist: String?
        var pfade: [String]
    }

    var format: String
    var titelId: String
    var art: TitelArt
    var identitaet: Identitaet
    var dateien: [SidecarDatei]
    var geschriebenAm: Zeitpunkt

    enum CodingKeys: String, CodingKey {
        case format, titelId = "titel_id", art, identitaet, dateien, geschriebenAm = "geschrieben_am"
    }
}

enum SidecarFehler: Error, CustomStringConvertible {
    case unlesbar(String)
    var description: String { switch self { case let .unlesbar(p): "Sidecar \(p) ist nicht lesbar" } }
}
