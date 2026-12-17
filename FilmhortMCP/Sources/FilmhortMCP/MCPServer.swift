#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

public struct ServerInfo: Sendable {
    public var name: String
    public var titel: String
    public var version: String
    public init(name: String, titel: String, version: String) {
        self.name = name
        self.titel = titel
        self.version = version
    }
}

/// Eine MCP-Sitzung (eine `Mcp-Session-Id`). Haelt die offenen SSE-Stroeme fuer Nachrichten
/// vom Server an den Client (GET-Strom) und die Ressourcen-Abos.
public final class Sitzung: @unchecked Sendable {
    public let id: String
    private let sperre = Sperre()
    private var _protokollVersion: String?
    private var _clientName: String?
    private var _initialisiert = false
    private var _abos: Set<String> = []
    private var _stroeme: [UUID: AsyncStream<Data>.Continuation] = [:]
    private var _ereignisNummer = 0
    private var _zuletzt = Date()

    init(id: String) { self.id = id }

    public var protokollVersion: String? { sperre.withLock { _protokollVersion } }
    public var clientName: String? { sperre.withLock { _clientName } }
    public var initialisiert: Bool { sperre.withLock { _initialisiert } }
    public var abos: Set<String> { sperre.withLock { _abos } }
    public var offeneStroeme: Int { sperre.withLock { _stroeme.count } }
    var zuletzt: Date { sperre.withLock { _zuletzt } }

    func beruehrt() { sperre.withLock { _zuletzt = Date() } }
    func setzeStart(version: String, client: String?) {
        sperre.withLock {
            _protokollVersion = version
            _clientName = client
        }
    }
    func setzeInitialisiert() { sperre.withLock { _initialisiert = true } }
    func abonniere(_ uri: String) { _ = sperre.withLock { _abos.insert(uri) } }
    func kuendige(_ uri: String) { _ = sperre.withLock { _abos.remove(uri) } }

    /// Naechste Ereignis-ID fuer SSE (je Sitzung streng steigend).
    func naechsteEreignisID() -> Int {
        sperre.withLock {
            _ereignisNummer += 1
            return _ereignisNummer
        }
    }

    func oeffneStrom() -> (UUID, AsyncStream<Data>) {
        let (strom, fortsetzung) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let schluessel = UUID()
        sperre.withLock { _stroeme[schluessel] = fortsetzung }
        return (schluessel, strom)
    }

    func schliesseStrom(_ schluessel: UUID) {
        let f = sperre.withLock { _stroeme.removeValue(forKey: schluessel) }
        f?.finish()
    }

    func schliesseAlles() {
        let alle = sperre.withLock {
            let a = Array(_stroeme.values)
            _stroeme.removeAll()
            return a
        }
        alle.forEach { $0.finish() }
    }

    /// Schickt eine JSON-RPC-Nachricht ueber alle offenen GET-Stroeme. Ohne Strom geht sie verloren
    /// (zulaessig: Benachrichtigungen sind ohne Zustellgarantie).
    @discardableResult
    public func sende(_ nachricht: JSONWert) -> Bool {
        let rahmen = SSE.rahmen(id: naechsteEreignisID(), daten: nachricht)
        let ziele = sperre.withLock { Array(_stroeme.values) }
        for z in ziele { z.yield(rahmen) }
        return !ziele.isEmpty
    }
}

enum SSE {
    static func rahmen(id: Int?, daten: JSONWert) -> Data {
        var s = ""
        if let id { s += "id: \(id)\n" }
        s += "event: message\n"
        s += "data: \(daten.jsonText())\n\n"
        return Data(s.utf8)
    }

    static func kommentar(_ text: String) -> Data { Data(": \(text)\n\n".utf8) }
}

/// Protokoll-Aera einer Anfrage (Spezifikation 2026-07-28, "Versioning and Compatibility").
public enum Aera: Sendable, Equatable {
    /// `initialize`-Handschlag und `Mcp-Session-Id` (2025-03-26 bis 2025-11-25).
    case legacy
    /// Zustandslos: Version, Faehigkeiten und Client je Anfrage in `_meta` (ab 2026-07-28).
    case modern
}

/// Was der Server ueber die Herkunft einer Anfrage weiss.
public struct AnfrageUmfeld: Sendable {
    public var aera: Aera
    public var sitzung: Sitzung?
    public var clientName: String?

    public init(aera: Aera, sitzung: Sitzung? = nil, clientName: String? = nil) {
        self.aera = aera
        self.sitzung = sitzung
        self.clientName = clientName
    }

    public static let legacyOhneSitzung = AnfrageUmfeld(aera: .legacy)
}

/// Schluessel in `_meta` (2026-07-28).
public enum Meta {
    public static let protokollVersion = "io.modelcontextprotocol/protocolVersion"
    public static let clientInfo = "io.modelcontextprotocol/clientInfo"
    public static let clientFaehigkeiten = "io.modelcontextprotocol/clientCapabilities"
    public static let logStufe = "io.modelcontextprotocol/logLevel"
    public static let serverInfo = "io.modelcontextprotocol/serverInfo"
    public static let abo = "io.modelcontextprotocol/subscriptionId"
}

/// Ein offener `subscriptions/listen`-Strom (2026-07-28).
final class Zuhoerer: @unchecked Sendable {
    let id: JSONWert
    let uris: Set<String>
    let fortsetzung: AsyncStream<Data>.Continuation
    init(id: JSONWert, uris: Set<String>, fortsetzung: AsyncStream<Data>.Continuation) {
        self.id = id
        self.uris = uris
        self.fortsetzung = fortsetzung
    }
}

final class ZuhoererListe: @unchecked Sendable {
    private let sperre = Sperre()
    private var eintraege: [UUID: Zuhoerer] = [:]

    func fuegeHinzu(_ z: Zuhoerer) -> UUID {
        let s = UUID()
        sperre.withLock { eintraege[s] = z }
        return s
    }

    func entferne(_ s: UUID) {
        let z = sperre.withLock { eintraege.removeValue(forKey: s) }
        z?.fortsetzung.finish()
    }

    func alle() -> [Zuhoerer] { sperre.withLock { Array(eintraege.values) } }
    var anzahl: Int { sperre.withLock { eintraege.count } }
}

/// Protokollkern: verarbeitet JSON-RPC-Nachrichten nach MCP, unabhaengig vom Transport.
/// Dual-Aera: zustandslos nach 2026-07-28 und mit Sitzung nach 2025-11-25 und frueher.
public final class MCPServer: Sendable {
    /// Moderne (zustandslose) Versionen.
    public static let moderneVersionen = ["2026-07-28"]
    /// Versionen mit `initialize`-Handschlag, neueste zuerst.
    public static let legacyVersionen = ["2025-11-25", "2025-06-18", "2025-03-26"]
    /// Alle unterstuetzten Versionen, neueste zuerst.
    public static let protokollVersionen = moderneVersionen + legacyVersionen

    /// Methoden der modernen Aera, die dieser Server kann.
    static let moderneMethoden: Set<String> = [
        "server/discover", "tools/list", "tools/call", "resources/list", "resources/templates/list",
        "resources/read", "subscriptions/listen", "prompts/list", "prompts/get",
    ]

    /// Cache-Hinweise je Methode (2026-07-28 "Caching"): Werkzeuge und Vorlagen sind fuer alle gleich,
    /// Ressourceninhalte haengen am Katalog und aendern sich (Benachrichtigung ueber subscriptions/listen).
    static let cacheHinweise: [String: (ttlMs: Int, scope: String)] = [
        "server/discover": (3_600_000, "public"),
        "tools/list": (300_000, "public"),
        "resources/templates/list": (300_000, "public"),
        "resources/list": (30_000, "private"),
        "resources/read": (0, "private"),
        "prompts/list": (300_000, "public"),
    ]

    public let info: ServerInfo
    public let anweisungen: String?
    public let werkzeuge: [Werkzeug]
    public let ressourcen: (any RessourcenQuelle)?
    public let prompts: (any PromptQuelle)?
    let sitzungen = SitzungsSpeicher()
    let zuhoerer = ZuhoererListe()
    let protokoll: @Sendable (String) -> Void

    public init(
        info: ServerInfo, anweisungen: String? = nil, werkzeuge: [Werkzeug],
        ressourcen: (any RessourcenQuelle)? = nil, prompts: (any PromptQuelle)? = nil,
        protokoll: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.info = info
        self.anweisungen = anweisungen
        self.werkzeuge = werkzeuge
        self.ressourcen = ressourcen
        self.prompts = prompts
        self.protokoll = protokoll
    }

    var serverInfoJSON: JSONWert { ["name": .text(info.name), "title": .text(info.titel), "version": .text(info.version)] }

    /// Meldet allen Abonnenten von `uri` eine Aenderung: Sitzungen (GET-Strom) und `subscriptions/listen`.
    public func ressourceGeaendert(_ uri: String) {
        for s in sitzungen.alle() where s.abos.contains(uri) {
            s.sende(RPC.benachrichtigung("notifications/resources/updated", ["uri": .text(uri)]))
        }
        for z in zuhoerer.alle() where z.uris.contains(uri) {
            let n = RPC.benachrichtigung("notifications/resources/updated", ["_meta": .objekt([Meta.abo: z.id]), "uri": .text(uri)])
            z.fortsetzung.yield(SSE.rahmen(id: nil, daten: n))
        }
    }

    /// Beendet alle `subscriptions/listen`-Stroeme geordnet (z. B. beim Herunterfahren): erst die
    /// Antwort auf die Listen-Anfrage, dann Ende des Stroms (2026-07-28 "Graceful Closure").
    public func beendeZuhoerer() {
        for z in zuhoerer.alle() {
            let ende = RPC.antwort(id: z.id, ergebnis: [
                "resultType": "complete",
                "_meta": .objekt([Meta.abo: z.id, Meta.serverInfo: serverInfoJSON]),
            ])
            z.fortsetzung.yield(SSE.rahmen(id: nil, daten: ende))
            z.fortsetzung.finish()
        }
    }

    /// Schickt eine Log-Meldung an alle Sitzungen (notifications/message, nur Legacy:
    /// in 2026-07-28 gibt es Log-Meldungen nur je Anfrage mit `logLevel`).
    public func melde(_ text: String, stufe: String = "info") {
        for s in sitzungen.alle() {
            s.sende(RPC.benachrichtigung("notifications/message", ["level": .text(stufe), "logger": "mediathek", "data": .text(text)]))
        }
    }

    /// Verarbeitet eine einzelne Anfrage (`method` + `id`). Liefert die fertige JSON-RPC-Antwort.
    public func bearbeiteAnfrage(_ n: JSONWert, sitzung: Sitzung?, sende: (@Sendable (JSONWert) async -> Void)? = nil) async -> JSONWert {
        await bearbeiteAnfrage(n, umfeld: AnfrageUmfeld(aera: .legacy, sitzung: sitzung, clientName: sitzung?.clientName), sende: sende)
    }

    public func bearbeiteAnfrage(_ n: JSONWert, umfeld: AnfrageUmfeld, sende: (@Sendable (JSONWert) async -> Void)? = nil) async -> JSONWert {
        let id = n["id"] ?? .null
        guard let methode = n["method"]?.text else {
            return RPC.fehler(id: id, .ungueltigeAnfrage("method fehlt"))
        }
        let params = n["params"] ?? .objekt([:])
        umfeld.sitzung?.beruehrt()
        do {
            var ergebnis = try await rufe(methode, params, umfeld: umfeld, sende: sende)
            if umfeld.aera == .modern { ergebnis = modernisiere(ergebnis, methode: methode) }
            return RPC.antwort(id: id, ergebnis: ergebnis)
        } catch let f as RPCFehler {
            return RPC.fehler(id: id, f)
        } catch {
            return RPC.fehler(id: id, .intern(String(describing: error)))
        }
    }

    /// 2026-07-28: `resultType`, Server-Kennung in `_meta`, Cache-Hinweise.
    func modernisiere(_ e: JSONWert, methode: String) -> JSONWert {
        guard case .objekt(var o) = e else { return e }
        o["resultType"] = "complete"
        var meta = o["_meta"]?.objekt ?? [:]
        meta[Meta.serverInfo] = serverInfoJSON
        o["_meta"] = .objekt(meta)
        if let c = Self.cacheHinweise[methode] {
            o["ttlMs"] = .ganz(c.ttlMs)
            o["cacheScope"] = .text(c.scope)
        }
        return .objekt(o)
    }

    /// Verarbeitet eine Benachrichtigung (ohne `id`).
    public func bearbeiteBenachrichtigung(_ n: JSONWert, sitzung: Sitzung?) {
        let methode = n["method"]?.text ?? ""
        switch methode {
        case "notifications/initialized": sitzung?.setzeInitialisiert()
        case "notifications/cancelled": protokoll("abgebrochen: \(n["params"]?["requestId"]?.jsonText() ?? "?")")
        default: break
        }
    }

    /// Faehigkeiten fuer `initialize` (Legacy) und `server/discover` (modern).
    func faehigkeiten(_ aera: Aera) -> JSONWert {
        var f: [String: JSONWert] = ["tools": ["listChanged": false]]
        if aera == .legacy { f["logging"] = .objekt([:]) }
        if ressourcen != nil { f["resources"] = ["subscribe": true, "listChanged": false] }
        if prompts != nil { f["prompts"] = ["listChanged": false] }
        return .objekt(f)
    }

    // MARK: Methoden

    private func rufe(_ methode: String, _ p: JSONWert, umfeld: AnfrageUmfeld, sende: (@Sendable (JSONWert) async -> Void)?) async throws -> JSONWert {
        let modern = umfeld.aera == .modern
        if modern && !Self.moderneMethoden.contains(methode) { throw RPCFehler.unbekannteMethode(methode) }
        switch methode {
        case "initialize" where !modern: return initialisiere(p, sitzung: umfeld.sitzung)
        case "server/discover":
            var e: [String: JSONWert] = [
                "supportedVersions": .liste(Self.protokollVersionen.map { .text($0) }),
                "capabilities": faehigkeiten(.modern),
            ]
            if let anweisungen { e["instructions"] = .text(anweisungen) }
            return .objekt(e)
        case "ping": return .objekt([:])
        case "tools/list": return ["tools": .liste(werkzeuge.map(\.beschreibungJSON))]
        case "tools/call": return try await rufeWerkzeug(p, umfeld: umfeld, sende: sende)
        case "resources/list":
            let liste = await ressourcen?.ressourcen() ?? []
            return ["resources": .liste(liste.map(\.json))]
        case "resources/templates/list":
            let liste = await ressourcen?.vorlagen() ?? []
            return ["resourceTemplates": .liste(liste.map(\.json))]
        case "resources/read":
            guard let uri = p["uri"]?.text else { throw RPCFehler.ungueltigeParameter("uri fehlt") }
            do {
                guard let ressourcen else { throw RPCFehler.ressourceFehlt(uri) }
                let inhalte = try await ressourcen.lies(uri: uri)
                return ["contents": .liste(inhalte.map(\.json))]
            } catch var f as RPCFehler where f.code == -32002 && modern {
                // 2026-07-28: Ressource unbekannt ist -32602 (vorher -32002).
                f.code = -32602
                throw f
            }
        case "resources/subscribe" where !modern, "resources/unsubscribe" where !modern:
            guard let uri = p["uri"]?.text else { throw RPCFehler.ungueltigeParameter("uri fehlt") }
            guard let sitzung = umfeld.sitzung else { throw RPCFehler.ungueltigeAnfrage("Abos brauchen eine Sitzung") }
            if methode == "resources/subscribe" { sitzung.abonniere(uri) } else { sitzung.kuendige(uri) }
            return .objekt([:])
        case "prompts/list":
            let liste = await prompts?.prompts() ?? []
            return ["prompts": .liste(liste.map(\.json))]
        case "prompts/get":
            guard let name = p["name"]?.text else { throw RPCFehler.ungueltigeParameter("name fehlt") }
            guard let prompts else { throw RPCFehler.ungueltigeParameter("Unbekannter Prompt: \(name)") }
            var argumente: [String: String] = [:]
            for (k, v) in p["arguments"]?.objekt ?? [:] {
                guard let t = v.text else { throw RPCFehler.ungueltigeParameter("Argument \(k) muss Text sein") }
                argumente[k] = t
            }
            if let vorlage = await prompts.prompts().first(where: { $0.name == name }) {
                let fehlt = vorlage.argumente.filter { $0.pflicht && (argumente[$0.name] ?? "").isEmpty }.map(\.name)
                if !fehlt.isEmpty { throw RPCFehler.ungueltigeParameter("Pflicht-Argument fehlt: \(fehlt.joined(separator: ", "))") }
            } else {
                throw RPCFehler.ungueltigeParameter("Unbekannter Prompt: \(name)")
            }
            protokoll("prompts/get \(name)")
            return try await prompts.hole(name: name, argumente: argumente).json
        case "logging/setLevel" where !modern:
            return .objekt([:])
        default:
            throw RPCFehler.unbekannteMethode(methode)
        }
    }

    private func initialisiere(_ p: JSONWert, sitzung: Sitzung?) -> JSONWert {
        let gewuenscht = p["protocolVersion"]?.text ?? ""
        // Kann der Server die gewuenschte Version, antwortet er mit ihr, sonst mit seiner neuesten Legacy-Version.
        let version = Self.legacyVersionen.contains(gewuenscht) ? gewuenscht : Self.legacyVersionen[0]
        let client = p["clientInfo"]?["name"]?.text
        sitzung?.setzeStart(version: version, client: client)
        protokoll("initialize: Client \(client ?? "?") will \(gewuenscht), bekommt \(version)")
        var e: [String: JSONWert] = [
            "protocolVersion": .text(version),
            "capabilities": faehigkeiten(.legacy),
            "serverInfo": serverInfoJSON,
        ]
        if let anweisungen { e["instructions"] = .text(anweisungen) }
        return .objekt(e)
    }

    private func rufeWerkzeug(_ p: JSONWert, umfeld: AnfrageUmfeld, sende: (@Sendable (JSONWert) async -> Void)?) async throws -> JSONWert {
        guard let name = p["name"]?.text else { throw RPCFehler.ungueltigeParameter("name fehlt") }
        guard let w = werkzeuge.first(where: { $0.name == name }) else {
            throw RPCFehler.ungueltigeParameter("Unbekanntes Werkzeug: \(name)")
        }
        let argumente = p["arguments"] ?? .objekt([:])
        let verstoesse = SchemaPruefer.pruefe(argumente, gegen: w.eingabeSchema)
        if !verstoesse.isEmpty {
            protokoll("tools/call \(name): Eingabe ungueltig: \(verstoesse.joined(separator: "; "))")
            return ergebnisJSON(.init(text: "Ungueltige Eingabe: " + verstoesse.joined(separator: "; "), istFehler: true))
        }

        var kontext = AufrufKontext(sitzungID: umfeld.sitzung?.id, clientName: umfeld.clientName)
        if let token = p["_meta"]?["progressToken"], let sende {
            kontext.fortschritt = { erledigt, gesamt, meldung in
                var q: [String: JSONWert] = ["progressToken": token, "progress": .zahl(erledigt)]
                if let gesamt { q["total"] = .zahl(gesamt) }
                if let meldung { q["message"] = .text(meldung) }
                await sende(RPC.benachrichtigung("notifications/progress", .objekt(q)))
            }
        }
        do {
            let e = try await w.aktion(argumente, kontext)
            protokoll("tools/call \(name)\(e.istFehler ? " -> Fehler: " + e.text : " -> ok")")
            return ergebnisJSON(e)
        } catch let f as WerkzeugFehler {
            protokoll("tools/call \(name) -> Fehler: \(f.meldung)")
            return ergebnisJSON(.init(struktur: nil, text: f.meldung, istFehler: true))
        }
    }

    private func ergebnisJSON(_ e: WerkzeugErgebnis) -> JSONWert {
        var inhalt: [JSONWert] = e.text.isEmpty && !e.bilder.isEmpty ? [] : [["type": "text", "text": .text(e.text)]]
        inhalt += e.bilder.map(\.json)
        var o: [String: JSONWert] = ["isError": .bool(e.istFehler)]
        if let s = e.struktur {
            // Rueckwaertskompatibel: strukturierte Ausgabe zusaetzlich als JSON-Text.
            inhalt.append(["type": "text", "text": .text(s.jsonText(huebsch: true))])
            o["structuredContent"] = s
        }
        o["content"] = .liste(inhalt)
        return .objekt(o)
    }
}

/// Sitzungen nach ID.
final class SitzungsSpeicher: @unchecked Sendable {
    private let sperre = Sperre()
    private var sitzungen: [String: Sitzung] = [:]

    func neu() -> Sitzung {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        let id = hex(bytes)
        let s = Sitzung(id: id)
        sperre.withLock { sitzungen[id] = s }
        return s
    }

    func finde(_ id: String) -> Sitzung? { sperre.withLock { sitzungen[id] } }

    func entferne(_ id: String) -> Sitzung? { sperre.withLock { sitzungen.removeValue(forKey: id) } }

    func alle() -> [Sitzung] { sperre.withLock { Array(sitzungen.values) } }

    /// Raeumt Sitzungen ohne Aktivitaet und ohne offenen Strom weg.
    func raeumeAuf(aelterAls sekunden: TimeInterval) {
        let grenze = Date().addingTimeInterval(-sekunden)
        let alt = sperre.withLock { sitzungen.values.filter { $0.zuletzt < grenze && $0.offeneStroeme == 0 } }
        for s in alt { _ = entferne(s.id) }
    }
}
