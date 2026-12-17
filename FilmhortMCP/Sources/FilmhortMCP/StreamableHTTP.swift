#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// HTTP-Anfrage, wie sie der Transport braucht. Kopfzeilen-Namen klein geschrieben.
public struct HTTPAnfrage: Sendable {
    public var methode: String
    public var pfad: String
    public var kopf: [String: String]
    public var koerper: Data

    public init(methode: String, pfad: String, kopf: [String: String] = [:], koerper: Data = Data()) {
        self.methode = methode.uppercased()
        self.pfad = pfad
        self.kopf = Dictionary(kopf.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.koerper = koerper
    }
}

/// Schreibt Teile eines Stroms. `false` heisst: Gegenstelle ist weg, aufhoeren.
public protocol StromSchreiber: Sendable {
    func schreibe(_ daten: Data) -> Bool
    /// true, wenn die Gegenstelle die Verbindung geschlossen hat, ohne dass geschrieben werden muss
    /// (fuer Ereignisstroeme, die erst beim naechsten Lebenszeichen schreiben wuerden).
    var gegenstelleWeg: Bool { get }
}

extension StromSchreiber {
    public var gegenstelleWeg: Bool { false }
}

public struct HTTPAntwort: Sendable {
    public enum Inhalt: Sendable {
        case daten(Data)
        /// Langlebiger Strom (SSE). Der Erzeuger laeuft, bis er fertig ist oder `schreibe` false liefert.
        case strom(@Sendable (any StromSchreiber) async -> Void)
    }

    public var status: Int
    public var kopf: [(String, String)]
    public var inhalt: Inhalt

    public init(status: Int, kopf: [(String, String)] = [], inhalt: Inhalt = .daten(Data())) {
        self.status = status
        self.kopf = kopf
        self.inhalt = inhalt
    }

    public var koerper: Data? {
        if case .daten(let d) = inhalt { return d }
        return nil
    }

    public func kopfzeile(_ name: String) -> String? {
        kopf.first { $0.0.lowercased() == name.lowercased() }?.1
    }

    static func json(_ status: Int, _ wert: JSONWert, kopf: [(String, String)] = []) -> HTTPAntwort {
        .init(status: status, kopf: [("Content-Type", "application/json")] + kopf, inhalt: .daten(wert.daten()))
    }

    /// Problem Details (RFC 9457) mit `type: about:blank`; `title` ist dann der HTTP-Statustext,
    /// die deutsche Meldung steht in `detail`.
    static func problem(_ status: Int, _ code: String, _ detail: String, kopf: [(String, String)] = []) -> HTTPAntwort {
        let w: JSONWert = [
            "type": .text("about:blank"), "title": .text(statustext(status)), "status": .ganz(status),
            "code": .text(code), "detail": .text(detail),
        ]
        return .init(status: status, kopf: [("Content-Type", "application/problem+json")] + kopf, inhalt: .daten(w.daten()))
    }

    static func statustext(_ status: Int) -> String {
        switch status {
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 415: "Unsupported Media Type"
        default: "Error"
        }
    }

    /// JSON-RPC-Fehler ohne Bezug zu einer Anfrage-ID (etwa Parse-Fehler), als HTTP-Fehler.
    static func rpcFehler(_ status: Int, _ f: RPCFehler) -> HTTPAntwort {
        json(status, RPC.fehler(id: .null, f))
    }
}


/// MCP "Streamable HTTP" an einem Pfad, dual-aera.
///
/// Modern (2026-07-28, zustandslos): jede Anfrage ein POST mit `MCP-Protocol-Version`, `Mcp-Method`,
/// bei `tools/call`/`resources/read` auch `Mcp-Name`, und `_meta` mit Version und Client-Faehigkeiten.
/// Keine Sitzung, kein GET-Strom; Benachrichtigungen ueber den Antwortstrom von `subscriptions/listen`.
///
/// Legacy (2025-03-26 bis 2025-11-25): `initialize` legt eine Sitzung an (`Mcp-Session-Id`),
/// `GET` oeffnet den Strom fuer Server-Nachrichten, `DELETE` beendet die Sitzung.
///
/// Beide: Antwort als `application/json`, oder `text/event-stream`, wenn der Client SSE akzeptiert und
/// ein `progressToken` mitschickt (dann `notifications/progress` vor der Antwort).
/// Sicherheit: `Origin` wird gegen eine Liste geprueft (DNS-Rebinding), optional Bearer-Token.
public final class StreamableHTTPTransport: Sendable {
    public let server: MCPServer
    public let pfad: String
    let token: String?
    let erlaubteOrigins: [String]?
    let lebenszeichen: Duration

    static let sseKopf: [(String, String)] = [
        ("Content-Type", "text/event-stream"), ("Cache-Control", "no-cache"), ("X-Accel-Buffering", "no"),
    ]

    /// - Parameters:
    ///   - token: Wenn gesetzt, muss jede Anfrage `Authorization: Bearer <token>` tragen.
    ///   - erlaubteOrigins: `nil` = nur localhost/127.0.0.1/[::1] (beliebiger Port). Anfragen ohne
    ///     `Origin` (keine Browser) sind immer erlaubt.
    public init(server: MCPServer, pfad: String = "/mcp", token: String? = nil, erlaubteOrigins: [String]? = nil,
                lebenszeichen: Duration = .seconds(15)) {
        self.server = server
        self.pfad = pfad
        self.token = token
        self.erlaubteOrigins = erlaubteOrigins
        self.lebenszeichen = lebenszeichen
    }

    public func bearbeite(_ a: HTTPAnfrage) async -> HTTPAntwort {
        let reinerPfad = a.pfad.split(separator: "?", maxSplits: 1).first.map(String.init) ?? a.pfad
        guard reinerPfad == pfad else {
            return .problem(404, "nicht_gefunden", "Hier gibt es nur \(pfad).")
        }
        if let origin = a.kopf["origin"], !originErlaubt(origin) {
            return .problem(403, "origin_abgelehnt", "Origin \(origin) ist nicht erlaubt.")
        }
        if let token {
            let erwartet = "Bearer \(token)"
            guard a.kopf["authorization"] == erwartet else {
                return .problem(401, "nicht_angemeldet", "Bearer-Token fehlt oder ist falsch.",
                                kopf: [("WWW-Authenticate", "Bearer")])
            }
        }
        switch a.methode {
        case "POST": return await post(a)
        case "GET": return get(a)
        case "DELETE": return loesche(a)
        case "OPTIONS": return .init(status: 204, kopf: [("Allow", "GET, POST, DELETE, OPTIONS")])
        default: return .init(status: 405, kopf: [("Allow", "GET, POST, DELETE")])
        }
    }

    // MARK: POST

    private func post(_ a: HTTPAnfrage) async -> HTTPAntwort {
        let accept = a.kopf["accept"]?.lowercased() ?? "*/*"
        let nimmtJSON = accept.contains("application/json") || accept.contains("*/*")
        let nimmtSSE = accept.contains("text/event-stream")
        guard nimmtJSON || nimmtSSE else {
            return .rpcFehler(406, .ungueltigeAnfrage("Accept muss application/json und text/event-stream enthalten"))
        }
        if let ct = a.kopf["content-type"], !ct.lowercased().hasPrefix("application/json") {
            return .rpcFehler(415, .ungueltigeAnfrage("Content-Type muss application/json sein"))
        }
        let nachricht: JSONWert
        do { nachricht = try JSONWert.lies(a.koerper) } catch {
            return .rpcFehler(400, .parse("JSON nicht lesbar"))
        }
        if case .objekt = nachricht, Self.istModern(nachricht, a) {
            return await modernPost(nachricht, a, nimmtJSON: nimmtJSON, nimmtSSE: nimmtSSE)
        }
        return await legacyPost(nachricht, a, nimmtJSON: nimmtJSON, nimmtSSE: nimmtSSE)
    }

    /// Aera einer Nachricht: `initialize` ist Legacy; `_meta` mit Protokollversion, die nur modern
    /// vorhandenen Methoden oder ein moderner Versionskopf ohne Sitzung sind modern.
    static func istModern(_ n: JSONWert, _ a: HTTPAnfrage) -> Bool {
        let m = n["method"]?.text
        if m == "initialize" { return false }
        if n["params"]?["_meta"]?[Meta.protokollVersion] != nil { return true }
        if m == "server/discover" || m == "subscriptions/listen" { return true }
        if a.kopf["mcp-session-id"] == nil, let v = a.kopf["mcp-protocol-version"], MCPServer.moderneVersionen.contains(v) {
            return true
        }
        return false
    }

    // MARK: POST modern (2026-07-28)

    private func modernPost(_ n: JSONWert, _ a: HTTPAnfrage, nimmtJSON: Bool, nimmtSSE: Bool) async -> HTTPAntwort {
        guard let methode = n["method"]?.text else {
            return .rpcFehler(400, .ungueltigeAnfrage("Ab 2026-07-28 schickt der Client keine JSON-RPC-Antworten"))
        }
        guard let id = n["id"], !id.istNull else {
            // Benachrichtigung: in 2026-07-28 ueber HTTP keine definiert; annehmen und ignorieren.
            return .init(status: 202)
        }
        func fehler(_ status: Int, _ f: RPCFehler) -> HTTPAntwort {
            server.protokoll("modern \(methode): \(status) \(f.code) \(f.nachricht)")
            return .json(status, RPC.fehler(id: id, f))
        }
        let meta = n["params"]?["_meta"]
        guard let kopfVersion = a.kopf["mcp-protocol-version"] else {
            return fehler(400, .kopfPasstNicht("MCP-Protocol-Version fehlt"))
        }
        guard let metaVersion = meta?[Meta.protokollVersion]?.text else {
            return fehler(400, .ungueltigeParameter("_meta[\(Meta.protokollVersion)] fehlt"))
        }
        guard kopfVersion == metaVersion else {
            return fehler(400, .kopfPasstNicht("MCP-Protocol-Version '\(kopfVersion)' passt nicht zu _meta '\(metaVersion)'"))
        }
        guard let kopfMethode = a.kopf["mcp-method"] else { return fehler(400, .kopfPasstNicht("Mcp-Method fehlt")) }
        guard kopfMethode == methode else {
            return fehler(400, .kopfPasstNicht("Mcp-Method '\(kopfMethode)' passt nicht zu method '\(methode)'"))
        }
        if ["tools/call", "resources/read", "prompts/get"].contains(methode) {
            let koerperName = methode == "resources/read" ? n["params"]?["uri"]?.text : n["params"]?["name"]?.text
            guard let roh = a.kopf["mcp-name"] else { return fehler(400, .kopfPasstNicht("Mcp-Name fehlt")) }
            guard let kopfName = Self.dekodiereKopfwert(roh) else { return fehler(400, .kopfPasstNicht("Mcp-Name unlesbar")) }
            guard kopfName == koerperName else {
                return fehler(400, .kopfPasstNicht("Mcp-Name '\(kopfName)' passt nicht zu '\(koerperName ?? "-")'"))
            }
        }
        guard MCPServer.moderneVersionen.contains(metaVersion) else {
            return fehler(400, .versionNichtUnterstuetzt(metaVersion))
        }
        guard meta?[Meta.clientFaehigkeiten]?.objekt != nil else {
            return fehler(400, .ungueltigeParameter("_meta[\(Meta.clientFaehigkeiten)] fehlt"))
        }
        guard MCPServer.moderneMethoden.contains(methode) else {
            return fehler(404, .unbekannteMethode(methode))
        }

        let umfeld = AnfrageUmfeld(aera: .modern, clientName: meta?[Meta.clientInfo]?["name"]?.text)
        if methode == "subscriptions/listen" { return lausche(n, id: id) }
        let willFortschritt = meta?["progressToken"] != nil
        if nimmtSSE && (willFortschritt || !nimmtJSON) {
            return sseAntwort([n], einzeln: true, umfeld: umfeld, kopf: [])
        }
        return .json(200, await server.bearbeiteAnfrage(n, umfeld: umfeld))
    }

    /// `Mcp-Name`/`Mcp-Param-*`: Klartext oder `=?base64?...?=` (UTF-8).
    static func dekodiereKopfwert(_ s: String) -> String? {
        guard s.hasPrefix("=?base64?"), s.hasSuffix("?="), s.count >= 11 else { return s }
        let innen = String(s.dropFirst(9).dropLast(2))
        guard let d = Data(base64Encoded: innen) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// `subscriptions/listen`: Bestaetigung, dann Aenderungen der abonnierten Ressourcen, bis der
    /// Client den Strom schliesst (das ist zugleich die Kuendigung).
    private func lausche(_ n: JSONWert, id: JSONWert) -> HTTPAntwort {
        let filter = n["params"]?["notifications"]
        let uris = filter?["resourceSubscriptions"]?.liste?.compactMap(\.text) ?? []
        var bestaetigt: [String: JSONWert] = [:]
        // Werkzeug- und Ressourcenliste aendern sich hier nie; nur Ressourcen-Abos werden bestaetigt.
        if !uris.isEmpty { bestaetigt["resourceSubscriptions"] = .liste(uris.map { .text($0) }) }
        let bestaetigtFilter = JSONWert.objekt(bestaetigt)
        let server = self.server
        let takt = lebenszeichen
        server.protokoll("subscriptions/listen \(id.jsonText()): \(uris.joined(separator: ", "))")
        return .init(status: 200, kopf: Self.sseKopf, inhalt: .strom { schreiber in
            let (strom, fortsetzung) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(256))
            let schluessel = server.zuhoerer.fuegeHinzu(Zuhoerer(id: id, uris: Set(uris), fortsetzung: fortsetzung))
            defer { server.zuhoerer.entferne(schluessel) }
            let ack = RPC.benachrichtigung("notifications/subscriptions/acknowledged",
                                           ["_meta": .objekt([Meta.abo: id]), "notifications": bestaetigtFilter])
            guard schreiber.schreibe(SSE.rahmen(id: nil, daten: ack)) else { return }
            await Self.leite(strom, an: schreiber, takt: takt) { server.zuhoerer.entferne(schluessel) }
        })
    }

    /// Leitet einen Strom an den Schreiber weiter, mit Lebenszeichen; endet, wenn der Strom endet
    /// oder die Gegenstelle weg ist.
    static func leite(_ strom: AsyncStream<Data>, an schreiber: any StromSchreiber, takt: Duration,
                      beiAbbruch: @escaping @Sendable () -> Void) async {
        let puls = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: takt)
                if Task.isCancelled { break }
                if !schreiber.schreibe(SSE.kommentar("lebt")) { beiAbbruch(); break }
            }
        }
        defer { puls.cancel() }
        for await rahmen in strom {
            if !schreiber.schreibe(rahmen) { break }
        }
    }

    // MARK: POST legacy (2025-03-26 bis 2025-11-25)

    private func legacyPost(_ nachricht: JSONWert, _ a: HTTPAnfrage, nimmtJSON: Bool, nimmtSSE: Bool) async -> HTTPAntwort {
        if let v = a.kopf["mcp-protocol-version"], !MCPServer.protokollVersionen.contains(v) {
            return .rpcFehler(400, .ungueltigeAnfrage("Nicht unterstuetzte MCP-Protokollversion \(v)"))
        }
        let einzeln: Bool
        let nachrichten: [JSONWert]
        switch nachricht {
        case .liste(let l) where !l.isEmpty:
            einzeln = false
            nachrichten = l
        case .objekt:
            einzeln = true
            nachrichten = [nachricht]
        default:
            return .rpcFehler(400, .ungueltigeAnfrage("JSON-RPC-Objekt erwartet"))
        }
        for n in nachrichten where n["jsonrpc"]?.text != "2.0" {
            return .rpcFehler(400, .ungueltigeAnfrage("jsonrpc muss \"2.0\" sein"))
        }

        // Sitzung: initialize legt eine an, alles andere braucht Mcp-Session-Id.
        let istInit = nachrichten.contains { $0["method"]?.text == "initialize" }
        let sitzung: Sitzung
        var antwortKopf: [(String, String)] = []
        if istInit {
            guard einzeln else { return .rpcFehler(400, .ungueltigeAnfrage("initialize darf nicht im Batch stehen")) }
            server.sitzungen.raeumeAuf(aelterAls: 3600)
            sitzung = server.sitzungen.neu()
            antwortKopf.append(("Mcp-Session-Id", sitzung.id))
        } else {
            guard let id = a.kopf["mcp-session-id"] else {
                return .rpcFehler(400, .ungueltigeAnfrage("Mcp-Session-Id fehlt (erst initialize)"))
            }
            guard let s = server.sitzungen.finde(id) else {
                return .rpcFehler(404, .ungueltigeAnfrage("Sitzung unbekannt oder abgelaufen, bitte neu initialisieren"))
            }
            sitzung = s
        }

        let anfragen = nachrichten.filter { $0["method"] != nil && $0["id"] != nil }
        for n in nachrichten where n["method"] != nil && n["id"] == nil {
            server.bearbeiteBenachrichtigung(n, sitzung: sitzung)
        }
        // Antworten des Clients auf Server-Anfragen: dieser Server stellt keine, also ignorieren.
        if anfragen.isEmpty { return .init(status: 202, kopf: antwortKopf) }

        let umfeld = AnfrageUmfeld(aera: .legacy, sitzung: sitzung, clientName: sitzung.clientName)
        let willFortschritt = anfragen.contains { $0["params"]?["_meta"]?["progressToken"] != nil }
        if nimmtSSE && (willFortschritt || !nimmtJSON) {
            return sseAntwort(anfragen, einzeln: einzeln, umfeld: umfeld, kopf: antwortKopf)
        }
        var antworten: [JSONWert] = []
        for n in anfragen { antworten.append(await server.bearbeiteAnfrage(n, umfeld: umfeld)) }
        return .json(200, einzeln ? antworten[0] : .liste(antworten), kopf: antwortKopf)
    }

    /// Antwort als SSE: erst Benachrichtigungen (Fortschritt), dann die Antwort(en), dann Ende.
    /// Ereignis-IDs nur in der Legacy-Aera (2026-07-28 hat keine Wiederaufnahme mehr).
    private func sseAntwort(_ anfragen: [JSONWert], einzeln: Bool, umfeld: AnfrageUmfeld, kopf: [(String, String)]) -> HTTPAntwort {
        let server = self.server
        let sitzung = umfeld.sitzung
        return .init(
            status: 200,
            kopf: Self.sseKopf + kopf,
            inhalt: .strom { schreiber in
                let sende: @Sendable (JSONWert) async -> Void = { n in
                    _ = schreiber.schreibe(SSE.rahmen(id: sitzung?.naechsteEreignisID(), daten: n))
                }
                var antworten: [JSONWert] = []
                for n in anfragen { antworten.append(await server.bearbeiteAnfrage(n, umfeld: umfeld, sende: sende)) }
                let ergebnis: JSONWert = einzeln ? antworten[0] : .liste(antworten)
                _ = schreiber.schreibe(SSE.rahmen(id: sitzung?.naechsteEreignisID(), daten: ergebnis))
            })
    }

    // MARK: GET (nur Legacy)

    private func get(_ a: HTTPAnfrage) -> HTTPAntwort {
        guard a.kopf["accept"]?.lowercased().contains("text/event-stream") == true else {
            return .init(status: 405, kopf: [("Allow", "POST, DELETE")])
        }
        // 2026-07-28 kennt kein GET; ohne Sitzung also 405 (Legacy-Clients haben immer eine).
        guard let id = a.kopf["mcp-session-id"] else { return .init(status: 405, kopf: [("Allow", "POST")]) }
        guard let sitzung = server.sitzungen.finde(id) else {
            return .rpcFehler(404, .ungueltigeAnfrage("Sitzung unbekannt oder abgelaufen"))
        }
        let takt = lebenszeichen
        return .init(
            status: 200,
            kopf: Self.sseKopf + [("Mcp-Session-Id", sitzung.id)],
            inhalt: .strom { schreiber in
                let (schluessel, strom) = sitzung.oeffneStrom()
                defer { sitzung.schliesseStrom(schluessel) }
                guard schreiber.schreibe(SSE.kommentar("verbunden")) else { return }
                await Self.leite(strom, an: schreiber, takt: takt) { sitzung.schliesseStrom(schluessel) }
            })
    }

    // MARK: DELETE (nur Legacy)

    private func loesche(_ a: HTTPAnfrage) -> HTTPAntwort {
        guard let id = a.kopf["mcp-session-id"] else { return .init(status: 405, kopf: [("Allow", "POST")]) }
        guard let s = server.sitzungen.entferne(id) else {
            return .rpcFehler(404, .ungueltigeAnfrage("Sitzung unbekannt"))
        }
        s.schliesseAlles()
        return .init(status: 204)
    }

    // MARK: Origin

    func originErlaubt(_ origin: String) -> Bool {
        if let erlaubteOrigins { return erlaubteOrigins.contains(origin) }
        guard let url = URL(string: origin), let host = url.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }
}
