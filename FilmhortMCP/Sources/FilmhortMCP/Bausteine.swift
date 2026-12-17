#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

// MARK: - JSON-RPC

/// JSON-RPC-2.0-Fehler. Codes nach Spezifikation; -32002 ist bei MCP "Ressource nicht gefunden".
public struct RPCFehler: Error, Sendable, Equatable {
    public var code: Int
    public var nachricht: String
    public var daten: JSONWert?

    public init(code: Int, nachricht: String, daten: JSONWert? = nil) {
        self.code = code
        self.nachricht = nachricht
        self.daten = daten
    }

    public static func parse(_ text: String) -> RPCFehler { .init(code: -32700, nachricht: text) }
    public static func ungueltigeAnfrage(_ text: String) -> RPCFehler { .init(code: -32600, nachricht: text) }
    public static func unbekannteMethode(_ m: String) -> RPCFehler { .init(code: -32601, nachricht: "Unbekannte Methode: \(m)") }
    public static func ungueltigeParameter(_ text: String) -> RPCFehler { .init(code: -32602, nachricht: text) }
    public static func intern(_ text: String) -> RPCFehler { .init(code: -32603, nachricht: text) }
    /// Bis 2025-11-25 -32002; der Kern macht daraus in der modernen Aera -32602.
    public static func ressourceFehlt(_ uri: String) -> RPCFehler {
        .init(code: -32002, nachricht: "Ressource nicht gefunden", daten: ["uri": .text(uri)])
    }

    // 2026-07-28, Bereich -32020 bis -32099 ist der Spezifikation vorbehalten.
    public static func kopfPasstNicht(_ text: String) -> RPCFehler { .init(code: -32020, nachricht: "Header mismatch: \(text)") }
    public static func versionNichtUnterstuetzt(_ gewuenscht: String) -> RPCFehler {
        .init(code: -32022, nachricht: "Unsupported protocol version",
              daten: ["supported": .liste(MCPServer.protokollVersionen.map { .text($0) }), "requested": .text(gewuenscht)])
    }

    var json: JSONWert {
        var o: [String: JSONWert] = ["code": .ganz(code), "message": .text(nachricht)]
        if let daten { o["data"] = daten }
        return .objekt(o)
    }
}

enum RPC {
    static func antwort(id: JSONWert, ergebnis: JSONWert) -> JSONWert {
        ["jsonrpc": "2.0", "id": id, "result": ergebnis]
    }

    static func fehler(id: JSONWert, _ f: RPCFehler) -> JSONWert {
        ["jsonrpc": "2.0", "id": id, "error": f.json]
    }

    static func benachrichtigung(_ methode: String, _ params: JSONWert) -> JSONWert {
        ["jsonrpc": "2.0", "method": .text(methode), "params": params]
    }
}

// MARK: - Werkzeuge

/// Hinweise an den Client (MCP `annotations`). Nur Hinweise, keine Zusicherung.
public struct WerkzeugHinweise: Sendable {
    public var nurLesend: Bool
    public var zerstoerend: Bool
    public var idempotent: Bool
    public var offeneWelt: Bool

    public init(nurLesend: Bool = false, zerstoerend: Bool = false, idempotent: Bool = false, offeneWelt: Bool = false) {
        self.nurLesend = nurLesend
        self.zerstoerend = zerstoerend
        self.idempotent = idempotent
        self.offeneWelt = offeneWelt
    }

    public static let lesend = WerkzeugHinweise(nurLesend: true, idempotent: true)
}

/// Bild in einem Werkzeugergebnis (MCP `content` mit `type: image`): die Bytes, auf dem Draht Base64
/// in `data`, und der Medientyp in `mimeType` (etwa `image/png`).
public struct WerkzeugBild: Sendable, Equatable {
    public var daten: Data
    public var mimeType: String

    public init(daten: Data, mimeType: String) {
        self.daten = daten
        self.mimeType = mimeType
    }

    /// Bild aus Base64 (etwa von einer API, die PNG schon kodiert liefert); `nil` bei ungueltigem Base64.
    public init?(base64: String, mimeType: String) {
        guard let d = Data(base64Encoded: base64) else { return nil }
        self.init(daten: d, mimeType: mimeType)
    }

    var json: JSONWert { ["type": "image", "data": .text(daten.base64EncodedString()), "mimeType": .text(mimeType)] }
}

/// Ergebnis eines Werkzeugaufrufs.
public struct WerkzeugErgebnis: Sendable {
    /// Strukturierte Ausgabe (passt zu `ausgabeSchema`), wird zusaetzlich als JSON-Text geliefert.
    public var struktur: JSONWert?
    /// Kurzer Text fuer Menschen und Modelle; steht vor den Bildern und dem JSON. Leer und mit Bildern:
    /// kein Textinhalt, nur die Bilder.
    public var text: String
    /// Bilder nach dem Text (etwa ein Bildschirmfoto), je ein `content`-Eintrag `type: image`.
    public var bilder: [WerkzeugBild]
    public var istFehler: Bool

    public init(struktur: JSONWert? = nil, text: String, bilder: [WerkzeugBild] = [], istFehler: Bool = false) {
        self.struktur = struktur
        self.text = text
        self.bilder = bilder
        self.istFehler = istFehler
    }
}

/// Fachlicher Fehler eines Werkzeugs. Wird als Ergebnis mit `isError: true` geliefert, nicht als
/// JSON-RPC-Fehler, damit das Modell die Meldung sieht und sich korrigieren kann.
public struct WerkzeugFehler: Error, Sendable {
    public var meldung: String
    public var daten: JSONWert?
    public init(_ meldung: String, daten: JSONWert? = nil) {
        self.meldung = meldung
        self.daten = daten
    }
}

/// Fortschritt melden: (erledigt, gesamt, Meldung).
public typealias FortschrittMelder = @Sendable (Double, Double?, String?) async -> Void

/// Was ein Werkzeug ueber den Aufruf wissen darf.
public struct AufrufKontext: Sendable {
    public var sitzungID: String?
    public var clientName: String?
    /// Nur gesetzt, wenn der Client ein `progressToken` geschickt hat und der Transport streamt.
    public var fortschritt: FortschrittMelder?

    public init(sitzungID: String? = nil, clientName: String? = nil, fortschritt: FortschrittMelder? = nil) {
        self.sitzungID = sitzungID
        self.clientName = clientName
        self.fortschritt = fortschritt
    }
}

public struct Werkzeug: Sendable {
    public var name: String
    public var titel: String
    public var beschreibung: String
    public var eingabeSchema: JSONWert
    public var ausgabeSchema: JSONWert?
    public var hinweise: WerkzeugHinweise
    public var aktion: @Sendable (JSONWert, AufrufKontext) async throws -> WerkzeugErgebnis

    public init(
        name: String, titel: String, beschreibung: String,
        eingabe: JSONWert, ausgabe: JSONWert? = nil, hinweise: WerkzeugHinweise = .init(),
        aktion: @escaping @Sendable (JSONWert, AufrufKontext) async throws -> WerkzeugErgebnis
    ) {
        self.name = name
        self.titel = titel
        self.beschreibung = beschreibung
        self.eingabeSchema = eingabe
        self.ausgabeSchema = ausgabe
        self.hinweise = hinweise
        self.aktion = aktion
    }

    /// Aus einer gemeinsamen Beschreibung (`Werkzeugdaten.genresAuflisten` usw.).
    public init(_ b: Werkzeugdaten.Beschreibung,
                aktion: @escaping @Sendable (JSONWert, AufrufKontext) async throws -> WerkzeugErgebnis) {
        self.init(name: b.name, titel: b.titel, beschreibung: b.text, eingabe: b.eingabe, ausgabe: b.ausgabe,
                  hinweise: WerkzeugHinweise(nurLesend: b.nurLesend, idempotent: b.idempotent), aktion: aktion)
    }

    var beschreibungJSON: JSONWert {
        var o: [String: JSONWert] = [
            "name": .text(name),
            "title": .text(titel),
            "description": .text(beschreibung),
            "inputSchema": eingabeSchema,
            "annotations": [
                "title": .text(titel),
                "readOnlyHint": .bool(hinweise.nurLesend),
                "destructiveHint": .bool(hinweise.zerstoerend),
                "idempotentHint": .bool(hinweise.idempotent),
                "openWorldHint": .bool(hinweise.offeneWelt),
            ],
        ]
        if let ausgabeSchema { o["outputSchema"] = ausgabeSchema }
        return .objekt(o)
    }
}

// MARK: - Ressourcen

public struct Ressource: Sendable {
    public var uri: String
    public var name: String
    public var titel: String
    public var beschreibung: String
    public var mimeType: String

    public init(uri: String, name: String, titel: String, beschreibung: String, mimeType: String = "application/json") {
        self.uri = uri
        self.name = name
        self.titel = titel
        self.beschreibung = beschreibung
        self.mimeType = mimeType
    }

    var json: JSONWert {
        ["uri": .text(uri), "name": .text(name), "title": .text(titel), "description": .text(beschreibung), "mimeType": .text(mimeType)]
    }
}

public struct RessourcenVorlage: Sendable {
    public var uriVorlage: String
    public var name: String
    public var titel: String
    public var beschreibung: String
    public var mimeType: String

    public init(uriVorlage: String, name: String, titel: String, beschreibung: String, mimeType: String = "application/json") {
        self.uriVorlage = uriVorlage
        self.name = name
        self.titel = titel
        self.beschreibung = beschreibung
        self.mimeType = mimeType
    }

    var json: JSONWert {
        ["uriTemplate": .text(uriVorlage), "name": .text(name), "title": .text(titel), "description": .text(beschreibung), "mimeType": .text(mimeType)]
    }
}

public struct RessourcenInhalt: Sendable {
    public var uri: String
    public var mimeType: String
    public var text: String

    public init(uri: String, mimeType: String = "application/json", text: String) {
        self.uri = uri
        self.mimeType = mimeType
        self.text = text
    }

    var json: JSONWert { ["uri": .text(uri), "mimeType": .text(mimeType), "text": .text(text)] }
}

/// Liefert Ressourcen. `lies` wirft `RPCFehler.ressourceFehlt`, wenn es die URI nicht gibt.
public protocol RessourcenQuelle: Sendable {
    func ressourcen() async -> [Ressource]
    func vorlagen() async -> [RessourcenVorlage]
    func lies(uri: String) async throws -> [RessourcenInhalt]
}

// MARK: - Prompts

/// Argument eines Prompts (MCP `prompts/list`, `arguments[]`).
public struct PromptArgument: Sendable {
    public var name: String
    public var beschreibung: String
    public var pflicht: Bool

    public init(name: String, beschreibung: String, pflicht: Bool = false) {
        self.name = name
        self.beschreibung = beschreibung
        self.pflicht = pflicht
    }

    var json: JSONWert { ["name": .text(name), "description": .text(beschreibung), "required": .bool(pflicht)] }
}

/// Ein Prompt (Vorlage fuer ein Gespraech, die der Nutzer im Client waehlt, z. B. als Slash-Befehl).
public struct Prompt: Sendable {
    public var name: String
    public var titel: String
    public var beschreibung: String
    public var argumente: [PromptArgument]

    public init(name: String, titel: String, beschreibung: String, argumente: [PromptArgument] = []) {
        self.name = name
        self.titel = titel
        self.beschreibung = beschreibung
        self.argumente = argumente
    }

    var json: JSONWert {
        ["name": .text(name), "title": .text(titel), "description": .text(beschreibung), "arguments": .liste(argumente.map(\.json))]
    }
}

/// Eine Nachricht eines Prompts; nur Text (Rolle `user` oder `assistant`).
public struct PromptNachricht: Sendable, Equatable {
    public enum Rolle: String, Sendable { case user, assistant }
    public var rolle: Rolle
    public var text: String

    public init(_ rolle: Rolle, _ text: String) {
        self.rolle = rolle
        self.text = text
    }

    var json: JSONWert { ["role": .text(rolle.rawValue), "content": ["type": "text", "text": .text(text)]] }
}

/// Ergebnis von `prompts/get`.
public struct PromptErgebnis: Sendable {
    public var beschreibung: String?
    public var nachrichten: [PromptNachricht]

    public init(beschreibung: String? = nil, nachrichten: [PromptNachricht]) {
        self.beschreibung = beschreibung
        self.nachrichten = nachrichten
    }

    var json: JSONWert {
        var o: [String: JSONWert] = ["messages": .liste(nachrichten.map(\.json))]
        if let beschreibung { o["description"] = .text(beschreibung) }
        return .objekt(o)
    }
}

/// Liefert Prompts. `hole` wirft `RPCFehler.ungueltigeParameter`, wenn es den Prompt nicht gibt oder ein Pflicht-Argument
/// fehlt (Spezifikation: -32602).
public protocol PromptQuelle: Sendable {
    func prompts() async -> [Prompt]
    func hole(name: String, argumente: [String: String]) async throws -> PromptErgebnis
}
