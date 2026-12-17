import Beispielkatalog
import FilmhortMCP
import Foundation
import Testing
import FilmhortProtokoll

/// Zustandsloser Weg nach MCP 2026-07-28.
struct Modern {
    let transport: StreamableHTTPTransport

    static func neu() async -> Modern {
        Modern(transport: await Beispielserver.baue(katalog: Katalog(scanSchritt: .zero)))
    }

    static let meta: JSONWert = [
        "io.modelcontextprotocol/protocolVersion": "2026-07-28",
        "io.modelcontextprotocol/clientInfo": ["name": "test-modern", "version": "1"],
        "io.modelcontextprotocol/clientCapabilities": [:],
    ]

    /// Baut eine korrekte Anfrage samt Kopfzeilen; `aendern` darf Kopf und Koerper verfaelschen.
    func anfrage(_ methode: String, _ params: JSONWert = [:], id: JSONWert = 1, progress: JSONWert? = nil,
                 aendern: (inout [String: String], inout JSONWert) -> Void = { _, _ in }) async -> HTTPAntwort {
        var p = params.objekt ?? [:]
        var m = Self.meta.objekt!
        if let progress { m["progressToken"] = progress }
        p["_meta"] = .objekt(m)
        var koerper: JSONWert = ["jsonrpc": "2.0", "id": id, "method": .text(methode), "params": .objekt(p)]
        var kopf = ["Content-Type": "application/json", "Accept": "application/json, text/event-stream",
                    "MCP-Protocol-Version": "2026-07-28", "Mcp-Method": methode]
        if methode == "tools/call", let n = params["name"]?.text { kopf["Mcp-Name"] = n }
        if methode == "resources/read", let u = params["uri"]?.text { kopf["Mcp-Name"] = u }
        aendern(&kopf, &koerper)
        return await transport.bearbeite(HTTPAnfrage(methode: "POST", pfad: "/mcp", kopf: kopf, koerper: koerper.daten()))
    }

    func json(_ a: HTTPAntwort) throws -> JSONWert { try JSONWert.lies(#require(a.koerper)) }
}

@Suite("MCP 2026-07-28 (zustandslos)")
struct ModernTests {
    @Test func discoverOhneSitzung() async throws {
        let m = await Modern.neu()
        let a = await m.anfrage("server/discover")
        #expect(a.status == 200)
        #expect(a.kopfzeile("Mcp-Session-Id") == nil)
        let r = try #require(try m.json(a)["result"])
        #expect(r["resultType"]?.text == "complete")
        #expect(r["supportedVersions"]?.liste?.first?.text == "2026-07-28")
        #expect(r["supportedVersions"]?.liste?.contains("2025-11-25") == true)
        #expect(r["capabilities"]?["tools"] != nil)
        #expect(r["capabilities"]?["logging"] == nil)
        #expect(r["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"]?.text == "cinevia")
        #expect(r["ttlMs"]?.ganz == 3_600_000)
        #expect(r["cacheScope"]?.text == "public")
        #expect(r["instructions"]?.text?.isEmpty == false)
    }

    @Test func werkzeugaufrufMitKopfzeilen() async throws {
        let m = await Modern.neu()
        let liste = try m.json(await m.anfrage("tools/list"))["result"]
        #expect(liste?["tools"]?.liste?.count == Werkzeugdaten.Name.alle.count)
        #expect(liste?["ttlMs"]?.ganz == 300_000)
        let a = await m.anfrage("tools/call", ["name": "zuordnung_bestaetigen", "arguments": ["titel_id": "tit-0002"]])
        #expect(a.status == 200)
        let r = try m.json(a)["result"]
        #expect(r?["resultType"]?.text == "complete")
        #expect(r?["ttlMs"] == nil)
        #expect(r?["structuredContent"]?["identitaet"]?["gesperrt_von"]?.text == "MCP (test-modern)")
    }

    @Test func kopfzeilenWerdenGeprueft() async throws {
        let m = await Modern.neu()
        let ohneVersion = await m.anfrage("tools/list") { k, _ in k["MCP-Protocol-Version"] = nil }
        #expect(ohneVersion.status == 400)
        #expect(try m.json(ohneVersion)["error"]?["code"]?.ganz == -32020)

        let ohneMethode = await m.anfrage("tools/list") { k, _ in k["Mcp-Method"] = nil }
        #expect(try m.json(ohneMethode)["error"]?["code"]?.ganz == -32020)

        let falscheMethode = await m.anfrage("tools/list") { k, _ in k["Mcp-Method"] = "tools/call" }
        #expect(try m.json(falscheMethode)["error"]?["code"]?.ganz == -32020)

        let falscherName = await m.anfrage("tools/call", ["name": "titel_suchen", "arguments": [:]]) { k, _ in k["Mcp-Name"] = "titel_pruefen" }
        #expect(falscherName.status == 400)
        #expect(try m.json(falscherName)["error"]?["code"]?.ganz == -32020)
        #expect(try m.json(falscherName)["id"]?.ganz == 1)

        // Base64-Waechter: =?base64?dGl0ZWxfc3VjaGVu?= ist "titel_suchen"
        let kodiert = await m.anfrage("tools/call", ["name": "titel_suchen", "arguments": [:]]) { k, _ in k["Mcp-Name"] = "=?base64?dGl0ZWxfc3VjaGVu?=" }
        #expect(kodiert.status == 200)

        let versionUngleich = await m.anfrage("tools/list") { k, _ in k["MCP-Protocol-Version"] = "2026-01-01" }
        #expect(try m.json(versionUngleich)["error"]?["code"]?.ganz == -32020)
    }

    @Test func metaFehltOderVersionUnbekannt() async throws {
        let m = await Modern.neu()
        let ohneFaehigkeiten = await m.anfrage("tools/list") { _, b in
            guard case .objekt(var o) = b, case .objekt(var p) = o["params"]!, case .objekt(var me) = p["_meta"]! else { return }
            me["io.modelcontextprotocol/clientCapabilities"] = nil
            p["_meta"] = .objekt(me); o["params"] = .objekt(p); b = .objekt(o)
        }
        #expect(ohneFaehigkeiten.status == 400)
        #expect(try m.json(ohneFaehigkeiten)["error"]?["code"]?.ganz == -32602)

        let zukunft = await m.anfrage("tools/list") { k, b in
            k["MCP-Protocol-Version"] = "2099-01-01"
            guard case .objekt(var o) = b, case .objekt(var p) = o["params"]!, case .objekt(var me) = p["_meta"]! else { return }
            me["io.modelcontextprotocol/protocolVersion"] = "2099-01-01"
            p["_meta"] = .objekt(me); o["params"] = .objekt(p); b = .objekt(o)
        }
        #expect(zukunft.status == 400)
        let f = try m.json(zukunft)["error"]
        #expect(f?["code"]?.ganz == -32022)
        #expect(f?["data"]?["requested"]?.text == "2099-01-01")
        #expect(f?["data"]?["supported"]?.liste?.contains("2026-07-28") == true)
    }

    @Test func unbekannteUndAlteMethodenSind404() async throws {
        let m = await Modern.neu()
        for methode in ["gibt/es/nicht", "ping", "resources/subscribe", "logging/setLevel"] {
            let a = await m.anfrage(methode)
            #expect(a.status == 404, "\(methode)")
            #expect(try m.json(a)["error"]?["code"]?.ganz == -32601)
        }
    }

    @Test func ressourceUnbekanntIst32602() async throws {
        let m = await Modern.neu()
        let a = await m.anfrage("resources/read", ["uri": "mediathek://titel/tit-9999"])
        #expect(try m.json(a)["error"]?["code"]?.ganz == -32602)
        let ok = try m.json(await m.anfrage("resources/read", ["uri": "mediathek://katalog"]))["result"]
        #expect(ok?["cacheScope"]?.text == "private")
        #expect(ok?["ttlMs"]?.ganz == 0)
    }

    @Test func fortschrittOhneEreignisIDs() async throws {
        let m = await Modern.neu()
        let a = await m.anfrage("tools/call", ["name": "quelle_scannen", "arguments": ["quelle_id": "qu-ferienhaus"]], progress: "f1")
        #expect(a.kopfzeile("Content-Type") == "text/event-stream")
        #expect(a.kopfzeile("X-Accel-Buffering") == "no")
        guard case .strom(let erzeuger) = a.inhalt else { Issue.record("kein Strom"); return }
        let s = Sammler()
        await erzeuger(s)
        #expect(s.text.contains("notifications/progress"))
        #expect(!s.text.contains("id: "))
        #expect(s.text.contains("\"resultType\":\"complete\""))
    }

    @Test func subscriptionsListen() async throws {
        let m = await Modern.neu()
        let uri = "mediathek://dateien/dat-0004/sidecar"
        let a = await m.anfrage("subscriptions/listen", ["notifications": ["resourceSubscriptions": [.text(uri)], "toolsListChanged": true]], id: "abo-7")
        #expect(a.status == 200)
        guard case .strom(let erzeuger) = a.inhalt else { Issue.record("kein Strom"); return }
        let s = Sammler()
        let lauf = Task { await erzeuger(s) }
        try await Task.sleep(for: .milliseconds(50))
        _ = await m.anfrage("tools/call", ["name": "zuordnung_bestaetigen", "arguments": ["titel_id": "tit-0003"]])
        try await Task.sleep(for: .milliseconds(50))
        m.transport.server.beendeZuhoerer()
        await lauf.value
        let zeilen = s.text.components(separatedBy: "data: ").dropFirst().compactMap { try? JSONWert.lies(Data(($0.components(separatedBy: "\n").first ?? "").utf8)) }
        let ack = try #require(zeilen.first)
        #expect(ack["method"]?.text == "notifications/subscriptions/acknowledged")
        #expect(ack["params"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"]?.text == "abo-7")
        #expect(ack["params"]?["notifications"]?["resourceSubscriptions"]?.liste == [.text(uri)])
        #expect(ack["params"]?["notifications"]?["toolsListChanged"] == nil)
        let update = try #require(zeilen.first { $0["method"]?.text == "notifications/resources/updated" })
        #expect(update["params"]?["uri"]?.text == uri)
        #expect(update["params"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"]?.text == "abo-7")
        // Geordnetes Ende: Antwort auf subscriptions/listen
        let ende = try #require(zeilen.last)
        #expect(ende["id"]?.text == "abo-7")
        #expect(ende["result"]?["resultType"]?.text == "complete")
    }

    @Test func getOhneSitzungIst405() async throws {
        let m = await Modern.neu()
        let a = await m.transport.bearbeite(HTTPAnfrage(methode: "GET", pfad: "/mcp", kopf: ["Accept": "text/event-stream"]))
        #expect(a.status == 405)
        let d = await m.transport.bearbeite(HTTPAnfrage(methode: "DELETE", pfad: "/mcp"))
        #expect(d.status == 405)
    }

    @Test func legacyClientBleibtLegacy() async throws {
        // Ein Client nach 2025-11-25 mit initialize bekommt weiterhin eine Sitzung.
        var u = await Umgebung.neu()
        let r = try await u.initialisiere()
        #expect(r["result"]?["protocolVersion"]?.text == "2025-11-25")
        #expect(!u.sitzung.isEmpty)
        let t = try await u.rufe("tools/list")
        #expect(t["result"]?["resultType"] == nil)
        // Legacy mit Versionskopf 2026-07-28, aber Sitzung: bleibt Legacy
        let alt = await u.post(["jsonrpc": "2.0", "id": 3, "method": "ping"], kopf: ["MCP-Protocol-Version": "2025-11-25"])
        #expect(alt.status == 200)
    }
}
