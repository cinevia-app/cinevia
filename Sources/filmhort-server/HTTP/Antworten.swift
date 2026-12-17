#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

import FilmhortProtokoll

/// Die JSON-Formen der API kommen aus FilmhortProtokoll (protokoll/openapi.yaml). Hier stehen nur
/// Zusaetze des Servers, die (noch) nicht in der Beschreibung auf main sind.

/// Ein Protokoll-Typ mit zusaetzlichen Feldern auf derselben Ebene. Fuer `schluessel_fingerabdruck`
/// (docs/offen.md 8), bis FilmhortProtokoll das Feld auf main hat (Zweig protokoll-2).
struct MitZusatz<Wert: Encodable>: Encodable {
    var wert: Wert
    var zusatz: [String: String?]

    struct Schluessel: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    func encode(to encoder: Encoder) throws {
        try wert.encode(to: encoder)
        var c = encoder.container(keyedBy: Schluessel.self)
        for (k, v) in zusatz { try c.encodeIfPresent(v, forKey: Schluessel(stringValue: k)) }
    }
}

extension PairingAnfrage {
    static let geraetArten = Set(GeraetArt.bekannt.map(\.rawValue))
}

extension Token {
    init(_ t: Zugang.Token) {
        self.init(id: t.id, name: t.name, geraetId: t.geraet.map { "ger-\($0)" }, rechte: t.rechte,
                  angelegtAm: Zeitformat.iso(t.angelegt), zuletztBenutzt: t.zuletztBenutzt.map(Zeitformat.iso),
                  gueltigBis: t.gueltigBis.map(Zeitformat.iso))
    }
}

enum Medienart {
    static let video: Set<String> = ["mkv", "mk3d", "mp4", "m4v", "mov", "m2ts", "mts", "ts", "avi", "webm", "vob", "mpg", "mpeg", "wmv"]
    static let abbild: Set<String> = ["iso", "img", "udf"]
    static let ton: Set<String> = ["mka", "flac", "mp3", "m4a", "aac", "ac3", "dts", "wav"]
    static let untertitel: Set<String> = ["srt", "ass", "ssa", "sup", "sub", "idx", "vtt"]

    static func endung(_ name: String) -> String {
        guard let p = name.lastIndex(of: "."), p != name.startIndex else { return "" }
        return name[name.index(after: p)...].lowercased()
    }

    static func art(_ name: String) -> String {
        let e = endung(name)
        if video.contains(e) { return "video" }
        if abbild.contains(e) { return "abbild" }
        if ton.contains(e) { return "ton" }
        if untertitel.contains(e) { return "untertitel" }
        return "sonstige"
    }

    static func inhaltstyp(_ name: String) -> String {
        switch endung(name) {
        case "mkv", "mk3d": "video/x-matroska"
        case "mka": "audio/x-matroska"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "m2ts", "mts", "ts": "video/mp2t"
        case "webm": "video/webm"
        case "avi": "video/x-msvideo"
        case "vob", "mpg", "mpeg": "video/mpeg"
        case "iso": "application/x-iso9660-image"
        case "srt": "application/x-subrip"
        case "vtt": "text/vtt"
        case "flac": "audio/flac"
        case "mp3": "audio/mpeg"
        case "m4a": "audio/mp4"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "json": "application/json"
        case "txt", "nfo": "text/plain; charset=utf-8"
        default: "application/octet-stream"
        }
    }
}

enum JSON {
    static func dekodieren<T: Decodable>(_ typ: T.Type, _ daten: [UInt8]) throws -> T {
        try Protokoll.decoder.decode(typ, from: Data(daten))
    }

    /// Kurze Meldung fuer `detail` statt der langen Beschreibung des Decoders.
    static func meldung(_ f: Error) -> Meldung {
        func pfad(_ p: [CodingKey], _ k: CodingKey? = nil) -> String {
            (p + (k.map { [$0] } ?? [])).map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        }
        switch f as? DecodingError {
        case let .keyNotFound(k, c)?: return Meldung("json_feld_fehlt", ["feld": .text(pfad(c.codingPath, k))])
        case let .typeMismatch(_, c)?, let .valueNotFound(_, c)?:
            return Meldung("json_falscher_typ", ["feld": .text(pfad(c.codingPath))])
        case let .dataCorrupted(c)?:
            return c.codingPath.isEmpty ? Meldung("json_ungueltig") : Meldung("json_wert_ungueltig", ["feld": .text(pfad(c.codingPath))])
        default: return Meldung("json_ungueltig")
        }
    }

    static func kodieren<T: Encodable>(_ wert: T) -> [UInt8] {
        (try? Array(Protokoll.encoder.encode(wert))) ?? Array("{}".utf8)
    }
}
