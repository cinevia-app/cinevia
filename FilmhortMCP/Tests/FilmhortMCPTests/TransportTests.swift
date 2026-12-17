@testable import Beispielkatalog
import FilmhortMCP
import Foundation
import Testing
import FilmhortProtokoll

/// Sammelt, was ein Strom schreibt.
final class Sammler: StromSchreiber, @unchecked Sendable {
    private let sperre = NSLock()
    private var teile: [Data] = []
    var text: String { sperre.withLock { teile.map { String(decoding: $0, as: UTF8.self) }.joined() } }
    func schreibe(_ daten: Data) -> Bool {
        sperre.withLock { teile.append(daten) }
        return true
    }
}

/// Testumgebung: Transport ohne Sockets.
struct Umgebung {
    let transport: StreamableHTTPTransport
    var sitzung = ""

    static func neu(token: String? = nil) async -> Umgebung {
        let k = Katalog(scanSchritt: .zero)
        return Umgebung(transport: await Beispielserver.baue(katalog: k, token: token))
    }

    static let kopf = ["Content-Type": "application/json", "Accept": "application/json, text/event-stream"]

    func post(_ w: JSONWert, kopf extra: [String: String] = [:], mitSitzung: Bool = true) async -> HTTPAntwort {
        var k = Self.kopf.merging(extra) { _, b in b }
        if mitSitzung && !sitzung.isEmpty { k["Mcp-Session-Id"] = sitzung }
        return await transport.bearbeite(HTTPAnfrage(methode: "POST", pfad: "/mcp", kopf: k, koerper: w.daten()))
    }

    mutating func initialisiere(version: String = "2025-11-25") async throws -> JSONWert {
        let a = await post(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                            "params": ["protocolVersion": .text(version), "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]]])
        #expect(a.status == 200)
        sitzung = try #require(a.kopfzeile("Mcp-Session-Id"))
        let b = await post(["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(b.status == 202)
        return try JSONWert.lies(#require(a.koerper))
    }

    func rufe(_ methode: String, _ params: JSONWert = [:]) async throws -> JSONWert {
        let a = await post(["jsonrpc": "2.0", "id": 7, "method": .text(methode), "params": params])
        #expect(a.status == 200)
        return try JSONWert.lies(#require(a.koerper))
    }

    func werkzeug(_ name: String, _ argumente: JSONWert = [:]) async throws -> JSONWert {
        let r = try await rufe("tools/call", ["name": .text(name), "arguments": argumente])
        return try #require(r["result"])
    }
}

@Suite("Streamable HTTP und JSON-RPC")
struct TransportTests {
    @Test func initializeHandeltVersionAus() async throws {
        var u = await Umgebung.neu()
        let neu = try await u.initialisiere()
        #expect(neu["result"]?["protocolVersion"]?.text == "2025-11-25")
        #expect(neu["result"]?["serverInfo"]?["name"]?.text == "cinevia")
        #expect(neu["result"]?["capabilities"]?["resources"]?["subscribe"]?.bool == true)

        var alt = await Umgebung.neu()
        #expect(try await alt.initialisiere(version: "2025-03-26")["result"]?["protocolVersion"]?.text == "2025-03-26")

        var unbekannt = await Umgebung.neu()
        #expect(try await unbekannt.initialisiere(version: "2099-01-01")["result"]?["protocolVersion"]?.text == "2025-11-25")
    }

    @Test func ohneOderMitFalscherSitzung() async throws {
        let u = await Umgebung.neu()
        let ohne = await u.post(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        #expect(ohne.status == 400)
        let falsch = await u.post(["jsonrpc": "2.0", "id": 2, "method": "tools/list"], kopf: ["Mcp-Session-Id": "gibtsnicht"])
        #expect(falsch.status == 404)
    }

    @Test func parseFehlerUndUnbekannteMethode() async throws {
        var u = await Umgebung.neu()
        _ = try await u.initialisiere()
        let kaputt = await u.transport.bearbeite(HTTPAnfrage(methode: "POST", pfad: "/mcp",
                                                             kopf: Umgebung.kopf.merging(["Mcp-Session-Id": u.sitzung]) { _, b in b },
                                                             koerper: Data("{kaputt".utf8)))
        #expect(kaputt.status == 400)
        #expect(try JSONWert.lies(#require(kaputt.koerper))["error"]?["code"]?.ganz == -32700)
        let r = try await u.rufe("gibt/es/nicht")
        #expect(r["error"]?["code"]?.ganz == -32601)
        #expect(try await u.rufe("ping")["result"] == .objekt([:]))
    }

    @Test func originUndToken() async throws {
        let u = await Umgebung.neu(token: "geheim")
        let ohneToken = await u.post(["jsonrpc": "2.0", "id": 1, "method": "ping"])
        #expect(ohneToken.status == 401)
        #expect(ohneToken.kopfzeile("WWW-Authenticate") == "Bearer")
        let boeseSeite = await u.post(["jsonrpc": "2.0", "id": 1, "method": "ping"], kopf: ["Origin": "https://boese.example", "Authorization": "Bearer geheim"])
        #expect(boeseSeite.status == 403)
        let lokal = await u.post(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]],
                                 kopf: ["Origin": "http://localhost:3000", "Authorization": "Bearer geheim"])
        #expect(lokal.status == 200)
    }

    @Test func getOhneSSEIst405UndDeleteBeendet() async throws {
        var u = await Umgebung.neu()
        _ = try await u.initialisiere()
        let get = await u.transport.bearbeite(HTTPAnfrage(methode: "GET", pfad: "/mcp", kopf: ["Accept": "application/json", "Mcp-Session-Id": u.sitzung]))
        #expect(get.status == 405)
        let del = await u.transport.bearbeite(HTTPAnfrage(methode: "DELETE", pfad: "/mcp", kopf: ["Mcp-Session-Id": u.sitzung]))
        #expect(del.status == 204)
        let danach = await u.post(["jsonrpc": "2.0", "id": 3, "method": "ping"])
        #expect(danach.status == 404)
    }

    @Test func fortschrittKommtAlsSSE() async throws {
        var u = await Umgebung.neu()
        _ = try await u.initialisiere()
        let a = await u.post(["jsonrpc": "2.0", "id": 9, "method": "tools/call",
                              "params": ["name": "quelle_scannen", "arguments": ["quelle_id": "qu-raid-zuhause"], "_meta": ["progressToken": "fs1"]]])
        #expect(a.kopfzeile("Content-Type") == "text/event-stream")
        guard case .strom(let erzeuger) = a.inhalt else { Issue.record("kein Strom"); return }
        let s = Sammler()
        await erzeuger(s)
        let text = s.text
        #expect(text.contains("notifications/progress"))
        #expect(text.contains("\"progressToken\":\"fs1\""))
        // Antwort kommt zuletzt
        let letzte = try #require(text.components(separatedBy: "data: ").last)
        let antwort = try JSONWert.lies(Data(letzte.utf8))
        #expect(antwort["id"]?.ganz == 9)
        #expect(antwort["result"]?["structuredContent"]?["auftrag"]?["status"]?.text == "fertig")
    }

    @Test func aboMeldetAenderungUeberGetStrom() async throws {
        var u = await Umgebung.neu()
        _ = try await u.initialisiere()
        _ = try await u.rufe("resources/subscribe", ["uri": "mediathek://dateien/dat-0003/sidecar"])
        let get = await u.transport.bearbeite(HTTPAnfrage(methode: "GET", pfad: "/mcp", kopf: ["Accept": "text/event-stream", "Mcp-Session-Id": u.sitzung]))
        guard case .strom(let erzeuger) = get.inhalt else { Issue.record("kein Strom"); return }
        let s = Sammler()
        let lauf = Task { await erzeuger(s) }
        try await Task.sleep(for: .milliseconds(50))
        _ = try await u.werkzeug("zuordnung_bestaetigen", ["titel_id": "tit-0002"])
        try await Task.sleep(for: .milliseconds(50))
        // DELETE schliesst den Strom
        _ = await u.transport.bearbeite(HTTPAnfrage(methode: "DELETE", pfad: "/mcp", kopf: ["Mcp-Session-Id": u.sitzung]))
        await lauf.value
        #expect(s.text.contains("notifications/resources/updated"))
        #expect(s.text.contains("mediathek://dateien/dat-0003/sidecar"))
    }
}

@Suite("Werkzeuge gegen den Beispielkatalog")
struct WerkzeugTests {
    func umgebung() async throws -> Umgebung {
        var u = await Umgebung.neu()
        _ = try await u.initialisiere()
        return u
    }

    @Test func werkzeugeOhneProduktnamen() async throws {
        let u = try await umgebung()
        let tools = try await u.rufe("tools/list")["result"]?["tools"]?.liste ?? []
        let namen = Set(tools.compactMap { $0["name"]?.text })
        #expect(namen == ["titel_suchen", "titel_pruefen", "zuordnung_setzen", "zuordnung_bestaetigen", "quelle_scannen",
                          "wiedergabe_starten", "wiedergabe_steuern", "offene_zuordnungen", "auftrag_anlegen", "auftraege_anlegen", "pruefbericht_lesen",
                          "genres_auflisten", "serien_auflisten", "serie_folgen", "versatz_lesen", "versatz_setzen",
                          "gleiche_filme_entscheiden", "merkliste_lesen", "merkliste_setzen", "profile_auflisten", "dvds_einreihen",
                          "einstellungen_lesen", "einstellungen_setzen", "quelle_aufraeumen", "auftraege_uebersicht",
                          "auftrag_abbrechen", "auftrag_wiederholen", "quelle_inhalt", "quelle_befunde", "aktualisierung_pruefen", "aktualisierung_einspielen",
                          "standbilder_offen", "standbild_freigeben", "standbild_verwerfen"])
        let alles = JSONWert.liste(tools).jsonText().lowercased()
        #expect(!alles.contains("filmhort"))
        for t in tools {
            #expect(t["inputSchema"]?["type"]?.text == "object")
            #expect(t["outputSchema"]?["type"]?.text == "object")
        }
    }

    @Test func sucheToleriertTippfehler() async throws {
        let u = try await umgebung()
        let r = try await u.werkzeug("titel_suchen", ["suche": "divde"])
        #expect(r["structuredContent"]?["eintraege"]?.liste?.first?["id"]?.text == "tit-0001")
        let serie = try await u.werkzeug("titel_suchen", ["suche": "thrones"])
        #expect(serie["structuredContent"]?["gesamt"]?.ganz == 2)
        let alle = try await u.werkzeug("titel_suchen")
        #expect(alle["structuredContent"]?["gesamt"]?.ganz == 6)
    }

    @Test func ungueltigeEingabeIstWerkzeugfehler() async throws {
        let u = try await umgebung()
        let r = try await u.werkzeug("titel_suchen", ["limit": "viele", "quatsch": 1])
        #expect(r["isError"]?.bool == true)
        let text = r["content"]?.liste?.first?["text"]?.text ?? ""
        #expect(text.contains("limit"))
        #expect(text.contains("quatsch: unbekanntes Feld"))
        let r2 = try await u.rufe("tools/call", ["name": "gibtsnicht", "arguments": [:]])
        #expect(r2["error"]?["code"]?.ganz == -32602)
    }

    @Test func gesperrterTitelBrauchtEntsperren() async throws {
        let u = try await umgebung()
        let r = try await u.werkzeug("zuordnung_setzen", ["titel_id": "tit-0001", "tmdb_id": 38541])
        #expect(r["isError"]?.bool == true)
        let r2 = try await u.werkzeug("zuordnung_setzen", ["titel_id": "tit-0001", "tmdb_id": 38541, "entsperren": true])
        #expect(r2["isError"]?.bool == false)
        #expect(r2["structuredContent"]?["identitaet"]?["status"]?.text == "vorschlag")
    }

    @Test func offenerTitelZuordnenUndBestaetigen() async throws {
        let u = try await umgebung()
        let vorher = try await u.werkzeug("zuordnung_bestaetigen", ["titel_id": "tit-0004"])
        #expect(vorher["isError"]?.bool == true)
        let setzen = try await u.werkzeug("zuordnung_setzen", ["titel_id": "tit-0004", "titel": "Testfilm", "jahr": 1999])
        #expect(setzen["structuredContent"]?["identitaet"]?["status"]?.text == "vorschlag")
        let ok = try await u.werkzeug("zuordnung_bestaetigen", ["titel_id": "tit-0004"])
        let i = ok["structuredContent"]?["identitaet"]
        #expect(i?["status"]?.text == "bestaetigt")
        #expect(i?["gesperrt"]?.bool == true)
        #expect(i?["gesperrt_von"]?.text == "MCP (test)")
        let offen = try await u.werkzeug("offene_zuordnungen")
        #expect(offen["structuredContent"]?["je_status"]?["offen"]?.ganz == 2)
    }

    @Test func unpassendeBelegeVerhindernBestaetigung() async throws {
        let u = try await umgebung()
        // The Divide auf ein falsches Jahr setzen: Beleg jahr passt nicht
        _ = try await u.werkzeug("zuordnung_setzen", ["titel_id": "tit-0001", "tmdb_id": 38541, "jahr": 2012, "entsperren": true])
        let nein = try await u.werkzeug("zuordnung_bestaetigen", ["titel_id": "tit-0001"])
        #expect(nein["isError"]?.bool == true)
        let ja = try await u.werkzeug("zuordnung_bestaetigen", ["titel_id": "tit-0001", "trotz_widerspruch": true])
        #expect(ja["isError"]?.bool == false)
    }

    @Test func wiedergabeAushandeln() async throws {
        let u = try await umgebung()
        // The Divide auf dem Apple TV (bildrate_glaettung vorab): die geglaettete 60p-Fassung des Umwandlers
        // kommt vor das Original, deutsche AC-3 ist dort Spur 1
        let divide = try await u.werkzeug("wiedergabe_starten", ["titel_id": "tit-0001", "geraet": "Wohnzimmer"])
        #expect(divide["isError"]?.bool == false)
        let an = divide["structuredContent"]?["angebot"]
        #expect(an?["datei_id"]?.text == "dat-0008")
        #expect(an?["art"]?.text == "umwandlung")
        #expect(an?["bildrate"]?.zahl == 59.94)
        #expect(divide["structuredContent"]?["zustand"]?["position"]?.zahl == 2712.4)
        #expect(divide["structuredContent"]?["zustand"]?["audio_spur"]?.ganz == 1)

        // Arbeitszimmer ist nicht verbunden
        let weg = try await u.werkzeug("wiedergabe_starten", ["titel_id": "tit-0001", "geraet": "Arbeitszimmer"])
        #expect(weg["isError"]?.bool == true)

        // DVD (MPEG-2) auf dem Apple TV: nichts passt, Umwandlung vorschlagen
        let dvd = try await u.werkzeug("wiedergabe_starten", ["titel_id": "tit-0004", "geraet": "ger-wohnzimmer"])
        #expect(dvd["isError"]?.bool == true)
        #expect(dvd["content"]?.liste?.first?["text"]?.text?.contains("MPEG-2") == true)

        // Dieselbe DVD auf der Shield: abbild_inhalt (kein ISO, aber MPEG-PS), MPEG-2 in Hardware
        let shield = try await u.werkzeug("wiedergabe_starten", ["titel_id": "tit-0004", "geraet": "Shield"])
        #expect(shield["structuredContent"]?["angebot"]?["art"]?.text == "abbild_inhalt")

        // UHD in Ferienhaus: 68 Mbit/s ueber 40-Mbit-Leitung -> abgelehnt
        let uhd = try await u.werkzeug("wiedergabe_starten", ["titel_id": "tit-0005", "geraet": "Wohnzimmer"])
        #expect(uhd["isError"]?.bool == true)
        #expect(uhd["content"]?.liste?.first?["text"]?.text?.contains("Leitung") == true)
    }

    @Test func steuern() async throws {
        let u = try await umgebung()
        let leer = try await u.werkzeug("wiedergabe_steuern", ["geraet": "Wohnzimmer", "befehl": "pause"])
        #expect(leer["isError"]?.bool == true)
        // GoT hat nur DTS: Apple TV lehnt ab, Shield reicht DTS durch (innere M2TS aus dem Abbild)
        let atv = try await u.werkzeug("wiedergabe_starten", ["titel_id": "tit-0002", "geraet": "Wohnzimmer"])
        #expect(atv["isError"]?.bool == true)
        let start = try await u.werkzeug("wiedergabe_starten", ["titel_id": "tit-0002", "geraet": "Shield", "position": 0])
        #expect(start["structuredContent"]?["angebot"]?["art"]?.text == "abbild_inhalt")
        let p = try await u.werkzeug("wiedergabe_steuern", ["geraet": "Shield", "befehl": "kapitel", "kapitel": 3])
        #expect(p["structuredContent"]?["zustand"]?["position"]?.zahl ?? 0 > 0)
        let falsch = try await u.werkzeug("wiedergabe_steuern", ["geraet": "Shield", "befehl": "audio_spur", "spur": 9])
        #expect(falsch["isError"]?.bool == true)
        let aus = try await u.werkzeug("wiedergabe_steuern", ["geraet": "Shield", "befehl": "untertitel", "spur": .null])
        #expect(aus["isError"]?.bool == false)
        let stopp = try await u.werkzeug("wiedergabe_steuern", ["geraet": "Shield", "befehl": "stopp"])
        #expect(stopp["structuredContent"]?["zustand"]?["status"]?.text == "beendet")
    }

    @Test func auftraege() async throws {
        let u = try await umgebung()
        let a = try await u.werkzeug("auftrag_anlegen", ["art": "umwandlung", "titel_id": "tit-0004", "ziel": ["video": "h264", "audio": "aac", "container": "mp4"]])
        #expect(a["structuredContent"]?["auftrag"]?["datei_id"]?.text == "dat-0005")
        #expect(a["structuredContent"]?["auftrag"]?["status"]?.text == "wartet")
        let ohne = try await u.werkzeug("auftrag_anlegen", ["art": "import"])
        #expect(ohne["isError"]?.bool == true)
    }

    @Test func ressourcen() async throws {
        let u = try await umgebung()
        let liste = try await u.rufe("resources/list")["result"]?["resources"]?.liste ?? []
        #expect(liste.contains { $0["uri"]?.text == "mediathek://katalog" })
        // eine Sidecar je Datei: S01_D1.img mit zwei Folgen zaehlt einmal
        #expect(liste.filter { $0["uri"]?.text?.hasSuffix("/sidecar") == true }.count == 8)
        let vorlagen = try await u.rufe("resources/templates/list")["result"]?["resourceTemplates"]?.liste ?? []
        #expect(vorlagen.count == 2)
        let sc = try await u.rufe("resources/read", ["uri": "mediathek://dateien/dat-0001/sidecar"])
        let text = try #require(sc["result"]?["contents"]?.liste?.first?["text"]?.text)
        let w = try JSONWert.lies(Data(text.utf8))
        #expect(w["titel"]?.liste?.first?["identitaet"]?["tmdb_id"]?.ganz == 38541)
        #expect(w["format"]?.text == "mediathek-sidecar")
        #expect(w["datei"]?["pfade"]?.liste?.first?.text == "Filme/The Divide (2011)/The Divide (2011).mkv")
        // Serien-Abbild: eine Sidecar, beide Folgen mit ihrer Playlist
        let disc = try await u.rufe("resources/read", ["uri": "mediathek://dateien/dat-0004/sidecar"])
        let dw = try JSONWert.lies(Data(try #require(disc["result"]?["contents"]?.liste?.first?["text"]?.text).utf8))
        #expect(dw["titel"]?.liste?.compactMap { $0["playlist"]?.text } == ["00001.mpls", "00002.mpls"])
        #expect(dw["titel"]?.liste?.compactMap { $0["titel_id"]?.text } == ["tit-0002", "tit-0003"])
        let fehlt = try await u.rufe("resources/read", ["uri": "mediathek://titel/tit-9999"])
        #expect(fehlt["error"]?["code"]?.ganz == -32002)
    }
}

@Suite("Bausteine")
struct BausteinTests {
    @Test func jsonWertHaeltGanzeZahlen() throws {
        let w = try JSONWert.lies(Data(#"{"id":1,"x":1.5,"b":true,"n":null,"l":[1,"a"]}"#.utf8))
        #expect(w["id"] == .ganz(1))
        #expect(w["x"] == .zahl(1.5))
        #expect(w["b"] == .bool(true))
        #expect(w["n"] == .null)
        #expect(w.jsonText() == #"{"b":true,"id":1,"l":[1,"a"],"n":null,"x":1.5}"#)
    }

    /// Feldnamen kommen allein aus den CodingKeys der Typen, `aus` wandelt nichts um.
    @Test func ausWandeltKeineNamenUm() throws {
        struct Probe: Encodable { var laufzeitSoll = 1; var frei: [String: Int] = ["camelCase": 1] }
        let w = try JSONWert.aus(Probe())
        #expect(w["laufzeitSoll"] == .ganz(1))
        #expect(w["frei"]?["camelCase"] == .ganz(1))
        #expect(try JSONWert.aus(Fortschritt(titelId: "t", position: 1, gesehen: false, geaendertAm: "z"))["titel_id"] == .text("t"))
    }

    @Test func schemaPruefer() {
        let s: JSONWert = ["type": "object", "required": ["a"], "additionalProperties": false,
                           "properties": ["a": ["type": "integer", "minimum": 1], "b": ["type": ["string", "null"], "enum": ["x", nil]]]]
        #expect(SchemaPruefer.pruefe(["a": 2, "b": "x"], gegen: s).isEmpty)
        #expect(SchemaPruefer.pruefe(["a": 2.0], gegen: s).isEmpty)
        #expect(SchemaPruefer.pruefe(["b": nil], gegen: s) == ["a: fehlt"])
        #expect(SchemaPruefer.pruefe(["a": 0], gegen: s) == ["a: mindestens 1"])
        #expect(SchemaPruefer.pruefe(["a": 1, "b": "y"], gegen: s).count == 1)
    }

    @Test func tippfehlerAbstand() {
        #expect(Titelsuche.treffer(Titelsuche.Anfrage("divde"), Titelsuche.Suchform(titel: "The Divide"))?.grund == .tippfehler)
        #expect(Katalog.normalisiere("Ödön & Söhne") == "odon sohne")
    }

    /// Ersatz fuer Foundation-Funktionen, die es in FoundationEssentials nicht gibt.
    @Test func ersatzOhneFoundation() async {
        #expect(Katalog.normalisiere("Straße") == "strasse")
        #expect(Katalog.normalisiere("Ame\u{301}lie, CRÈME brûlée") == "amelie creme brulee")
        #expect(Katalog.normalisiere("Łódź") == "lodz")
        #expect(hex([0x00, 0x0f, 0xa5, 0xff]) == "000fa5ff")
        let sperre = Sperre()
        final class Zaehler: @unchecked Sendable { var n = 0 }
        let z = Zaehler()
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<100 { g.addTask { for _ in 0..<100 { sperre.withLock { z.n += 1 } } } }
        }
        #expect(z.n == 10_000)
    }
}

@Suite("REST-Schicht des Beispielservers")
struct BeispielrestTests {
    @Test func bereiche() {
        let n: Int64 = 1000
        #expect(Beispielrest.bereich("bytes=0-99", groesse: n)?.map { [$0.0, $0.1] } == [0, 99])
        #expect(Beispielrest.bereich("bytes=990-", groesse: n)?.map { [$0.0, $0.1] } == [990, 999])
        #expect(Beispielrest.bereich("bytes=-10", groesse: n)?.map { [$0.0, $0.1] } == [990, 999])
        #expect(Beispielrest.bereich("bytes=995-5000", groesse: n)?.map { [$0.0, $0.1] } == [995, 999])
        #expect(Beispielrest.bereich("bytes=1000-", groesse: n) == nil, "416")
        #expect(Beispielrest.bereich("bytes=-0", groesse: n) == nil, "416")
        // Unlesbar oder mehrere Bereiche: ganze Datei
        for w in ["bytes=5-1", "items=0-1", "bytes=0-1,5-9", nil] as [String?] {
            #expect(Beispielrest.bereich(w, groesse: n).map { $0 == nil } == true, "\(w ?? "nil")")
        }
    }

    @Test func prozent() {
        #expect(Beispielrest.entschluessele("Die%20Stra%C3%9Fe") == "Die Straße")
        #expect(Beispielrest.entschluessele("a+b", plusIstLeer: true) == "a b")
        #expect(Beispielrest.entschluessele("a+b") == "a+b")
        #expect(Beispielrest.entschluessele("100%") == "100%")
        #expect(Beispielrest.entschluessele("%zz") == "%zz")
    }

    @Test func anmeldungUndMethoden() async throws {
        let r = Beispielrest(katalog: Katalog(), token: "geheim")
        let ohne = await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: "/api/v1/titel"))
        #expect(ohne.status == 401)
        #expect(ohne.kopfzeile("WWW-Authenticate") == "Bearer")
        let mit = await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: "/api/v1/titel?suche=divde", kopf: ["Authorization": "Bearer geheim"]))
        #expect(mit.status == 200)
        let e = try JSONWert.lies(mit.koerper ?? Data()).als(Suchergebnis.self)
        #expect(e.eintraege.first?.id == "tit-0001")
        let falsch = await r.bearbeite(HTTPAnfrage(methode: "PUT", pfad: "/api/v1/server"))
        #expect(falsch.status == 405)
        #expect(falsch.kopfzeile("Allow") == "GET, HEAD")
        let kopf = await r.bearbeite(HTTPAnfrage(methode: "HEAD", pfad: "/api/v1/dateien/dat-0001/stream", kopf: ["Authorization": "Bearer geheim"]))
        #expect(kopf.kopfzeile("Content-Length") == "24614813696")
        #expect(kopf.kopfzeile("Accept-Ranges") == "bytes")
    }

    static let geheim = ["Authorization": "Bearer geheim"]

    static func rufe(_ r: Beispielrest, _ m: String, _ pfad: String, _ koerper: String = "", kopf: [String: String] = geheim) async -> HTTPAntwort {
        await r.bearbeite(HTTPAnfrage(methode: m, pfad: "/api/v1" + pfad, kopf: kopf, koerper: Data(koerper.utf8)))
    }

    static func code(_ a: HTTPAntwort) -> String? { (try? JSONWert.lies(a.koerper ?? Data()))?["code"]?.text }

    @Test func identitaetMitETag() async throws {
        let r = Beispielrest(katalog: Katalog(), token: "geheim")
        let lesen = await Self.rufe(r, "GET", "/titel/tit-0004/identitaet")
        let etag = try #require(lesen.kopfzeile("ETag"))
        #expect(await Self.rufe(r, "GET", "/titel/tit-0004").kopfzeile("ETag") == etag)
        // falscher ETag: 412 mit aktuell
        let alt = await Self.rufe(r, "PUT", "/titel/tit-0004/identitaet", #"{"jahr": 2001}"#, kopf: Self.geheim.merging(["If-Match": "\"x\""]) { a, _ in a })
        #expect(alt.status == 412 && Self.code(alt) == "etag_veraltet")
        #expect((try? JSONWert.lies(alt.koerper ?? Data()))?["aktuell"]?["titel"]?.text == "DVD_0173")
        // richtiger ETag: 200, neuer ETag, alter gilt nicht mehr
        let neu = await Self.rufe(r, "PUT", "/titel/tit-0004/identitaet", #"{"titel": "Der Baader Meinhof Komplex", "jahr": 2008}"#, kopf: Self.geheim.merging(["If-Match": etag]) { a, _ in a })
        #expect(neu.status == 200)
        let etag2 = try #require(neu.kopfzeile("ETag"))
        #expect(etag2 != etag)
        let i = try JSONWert.lies(neu.koerper ?? Data()).als(Identitaet.self)
        #expect(i.jahr == 2008 && i.status == .vorschlag)
        let wieder = await Self.rufe(r, "PUT", "/titel/tit-0004/identitaet", #"{"jahr": 2009}"#, kopf: Self.geheim.merging(["If-Match": etag]) { a, _ in a })
        #expect(wieder.status == 412)
        // bestaetigen sperrt; danach ohne gesperrt:false 409
        let best = await Self.rufe(r, "PUT", "/titel/tit-0004/identitaet", #"{"status": "bestaetigt"}"#)
        #expect(best.status == 200)
        let gesperrt = await Self.rufe(r, "PUT", "/titel/tit-0004/identitaet", #"{"jahr": 2009}"#)
        #expect(gesperrt.status == 409 && Self.code(gesperrt) == "titel_gesperrt")
        let auf = await Self.rufe(r, "PUT", "/titel/tit-0004/identitaet", #"{"jahr": 2008, "gesperrt": false}"#)
        #expect(auf.status == 200)
        // null loescht das Feld
        let ohneJahr = await Self.rufe(r, "PUT", "/titel/tit-0004/identitaet", #"{"jahr": null}"#)
        #expect(ohneJahr.status == 200)
        #expect(try JSONWert.lies(ohneJahr.koerper ?? Data()).als(Identitaet.self).jahr == nil)
        #expect(ohneJahr.kopfzeile("ETag") != auf.kopfzeile("ETag"))
        // ohne Recht pflegen
        #expect(await Self.rufe(r, "PUT", "/titel/tit-0004/identitaet", "{}", kopf: [:]).status == 401)
    }

    /// Wie der echte Server (Hinweis der App-Sitzung, Auftrag 48 Punkt 3): `art`, `serie: null`, offenen Titel per PUT
    /// bestaetigen, Feldfehler mit Grund, `409` mit Meldungscode, je PUT genau ein `zuordnung.geaendert`.
    @Test func identitaetWieDerServer() async throws {
        let k = Katalog()
        let r = Beispielrest(katalog: k, token: "geheim")
        func detail(_ a: HTTPAntwort) -> JSONWert? { try? JSONWert.lies(a.koerper ?? Data()) }
        // Folge wird Film: art und serie: null in einem Aufruf, ein Ereignis mit titel_id und status
        let vorher = Int(await k.letzteEreignisID) ?? 0
        let film = await Self.rufe(r, "PUT", "/titel/tit-0002/identitaet", #"{"art": "film", "serie": null, "titel": "Winter Is Coming"}"#)
        #expect(film.status == 200)
        let i = try JSONWert.lies(film.koerper ?? Data()).als(Identitaet.self)
        #expect(i.serie == nil && i.titel == "Winter Is Coming")
        let alsFilm = await Self.rufe(r, "GET", "/titel/tit-0002")
        #expect(detail(alsFilm)?["art"]?.text == "film")
        let neu = try #require(await k.ereignisse(nach: String(vorher)))
        #expect(neu.map(\.typ) == [.zuordnungGeaendert])
        #expect(neu.first?.daten["titel_id"]?.text == "tit-0002" && neu.first?.daten["status"]?.text == i.status.rawValue)
        // nur art: Film wird Folge, Serie bleibt leer
        let folge = await Self.rufe(r, "PUT", "/titel/tit-0002/identitaet", #"{"art": "folge"}"#)
        let alsFolge = await Self.rufe(r, "GET", "/titel/tit-0002")
        #expect(folge.status == 200 && detail(alsFolge)?["art"]?.text == "folge")
        // offener Titel: PUT bestaetigt ihn (wie der Server; nur das MCP-Werkzeug lehnt offen ab) und sperrt
        let best = await Self.rufe(r, "PUT", "/titel/tit-0005/identitaet", #"{"status": "bestaetigt"}"#)
        #expect(best.status == 200)
        let b = try JSONWert.lies(best.koerper ?? Data()).als(Identitaet.self)
        #expect(b.status == .bestaetigt && b.gesperrt && b.gesperrtVon != nil)
        let zu = await Self.rufe(r, "PUT", "/titel/tit-0005/identitaet", #"{"jahr": 2001}"#)
        #expect(zu.status == 409 && Self.code(zu) == "titel_gesperrt" && detail(zu)?["detail_code"]?.text == "titel_gesperrt_am_von")
        // Feldfehler wie am Server: feld_ungueltig mit Grund, nichts geaendert
        for (koerper, feld, grund) in [(#"{"jahr": 1500}"#, "jahr", "bereich"), (#"{"tmdb_id": 0}"#, "tmdb_id", "positive_zahl"),
                                       (#"{"wikidata_id": "X1"}"#, "wikidata_id", "wikidata_kennung"), (#"{"titel": " "}"#, "titel", "laenge"),
                                       (#"{"art": "serie"}"#, "art", "eins_von"), (#"{"status": "fertig"}"#, "status", "eins_von")] {
            let f = await Self.rufe(r, "PUT", "/titel/tit-0006/identitaet", koerper)
            let d = detail(f)
            #expect(f.status == 400 && d?["detail_code"]?.text == "feld_ungueltig", "\(koerper)")
            #expect(d?["detail_werte"]?["feld"]?.text == feld && d?["detail_werte"]?["meldung_code"]?.text == grund, "\(koerper)")
        }
        let unveraendert = await Self.rufe(r, "GET", "/titel/tit-0006/identitaet")
        #expect(try JSONWert.lies(unveraendert.koerper ?? Data()).als(Identitaet.self).status == .offen)
        // 412 mit Meldungscode und Werten
        let alt = await Self.rufe(r, "PUT", "/titel/tit-0006/identitaet", #"{"jahr": 2001}"#, kopf: Self.geheim.merging(["If-Match": "\"x\""]) { a, _ in a })
        #expect(alt.status == 412 && detail(alt)?["detail_code"]?.text == "etag_veraltet" && detail(alt)?["detail_werte"]?["titel_id"]?.text == "tit-0006")
    }

    @Test func fortschrittMitVeraltet() async throws {
        let r = Beispielrest(katalog: Katalog(), token: "geheim")
        // aus den Beispieldaten
        #expect((try? JSONWert.lies(await Self.rufe(r, "GET", "/fortschritt/tit-0001").koerper ?? Data()))?["position"]?.zahl == 2712.4)
        let neu = await Self.rufe(r, "PUT", "/fortschritt/tit-0001", #"{"position": 600, "geaendert_am": "2026-11-09T20:00:00Z"}"#)
        #expect(neu.status == 200)
        let alt = await Self.rufe(r, "PUT", "/fortschritt/tit-0001", #"{"position": 100, "geaendert_am": "2026-11-09T19:00:00Z"}"#)
        #expect(alt.status == 409 && Self.code(alt) == "fortschritt_veraltet")
        #expect((try? JSONWert.lies(alt.koerper ?? Data()))?["aktuell"]?["position"]?.zahl == 600)
        #expect(await Self.rufe(r, "PUT", "/fortschritt/tit-0001", #"{"position": "x"}"#).status == 400)
        #expect(await Self.rufe(r, "PUT", "/fortschritt/tit-9999", #"{"position": 1, "geaendert_am": "2026-11-09T20:00:00Z"}"#).status == 404)
        #expect(await Self.rufe(r, "DELETE", "/fortschritt/tit-0001").status == 204)
        #expect(await Self.rufe(r, "GET", "/fortschritt/tit-0001").status == 404)
        #expect(await Self.rufe(r, "GET", "/fortschritt/tit-0001", kopf: [:]).status == 401)
    }

    @Test func geraeteUndBefehle() async throws {
        let k = Katalog()
        let r = Beispielrest(katalog: k, token: "geheim")
        let liste = await Self.rufe(r, "GET", "/geraete")
        #expect(liste.status == 200)
        // nicht verbunden: sofort 409
        let weg = await Self.rufe(r, "POST", "/geraete/ger-arbeitszimmer/wiedergabe", #"{"titel_id": "tit-0001"}"#)
        #expect(weg.status == 409 && Self.code(weg) == "geraet_nicht_erreichbar")
        #expect(await Self.rufe(r, "POST", "/geraete/ger-wohnzimmer/wiedergabe", #"{"titel_id": "tit-9999"}"#).status == 404)
        #expect(await Self.rufe(r, "POST", "/geraete/ger-wohnzimmer/befehle", #"{"befehl": "tanzen"}"#).status == 400)
        #expect(await Self.rufe(r, "POST", "/geraete/ger-wohnzimmer/befehle", #"{"befehl": "springen"}"#).status == 400)
        let start = await k.letzteEreignisID
        let ok = await Self.rufe(r, "POST", "/geraete/ger-wohnzimmer/befehle", #"{"befehl": "pause"}"#)
        #expect(ok.status == 202)
        let q = try JSONWert.lies(ok.koerper ?? Data()).als(BefehlQuittung.self)
        let e = try #require(await k.ereignisse(nach: start)?.first { $0.typ == .geraetBefehl })
        #expect(e.daten["befehl_id"]?.text == q.befehlId && e.daten["befehl"]?["befehl"]?.text == "pause")
        // Zustand nur vom Geraet selbst
        let fremd = await Self.rufe(r, "PUT", "/geraete/ger-wohnzimmer/zustand", #"{"status": "pausiert", "zeit": "2026-11-08T20:00:00Z"}"#)
        #expect(fremd.status == 403)
        // PATCH mit verwalten
        let p = await Self.rufe(r, "PATCH", "/geraete/ger-shield", #"{"name": "Shield Keller"}"#)
        #expect(p.status == 200 && (try? JSONWert.lies(p.koerper ?? Data()))?["name"]?.text == "Shield Keller")
        #expect(await Self.rufe(r, "PATCH", "/geraete/ger-shield", #"{"name": ""}"#).status == 400)
    }

    @Test func ereignisFilter() {
        #expect(Beispielrest.passt(.scanFortschritt, ["scan."]))
        #expect(Beispielrest.passt(.scanFortschritt, ["scan"]))
        #expect(!Beispielrest.passt(.titelNeu, ["scan."]))
        #expect(Beispielrest.passt(.titelNeu, ["titel.neu"]))
        #expect(Beispielrest.passt(.stromLuecke, ["scan."]), "Luecke immer")
        #expect(Beispielrest.passt(.titelNeu, []))
        let e = Ereignis(id: "7", typ: .titelNeu, zeit: "2026-11-08T20:00:00Z", daten: ["titel_id": "tit-0001"])
        let text = String(decoding: Beispielrest.sse(e), as: UTF8.self)
        #expect(text.hasPrefix("id: 7\nevent: titel.neu\ndata: {"))
        #expect(text.hasSuffix("}\n\n") && text.components(separatedBy: "\n").count == 5, "data in einer Zeile")
    }

    /// Alter Name `umwandlungen_je_tag` (bis 1.0.0): angenommen, Kopf Deprecation; der neue ohne Kopf.
    @Test func einstellungenAlterName() async throws {
        let r = Beispielrest(katalog: Katalog(), token: "geheim")
        let alt = await Self.rufe(r, "PATCH", "/einstellungen", #"{"umwandlungen_je_tag": 3}"#)
        #expect(alt.status == 200 && alt.kopf.contains { $0.0 == "Deprecation" && $0.1 == Veraltet.kopf })
        let e = try JSONWert.lies(alt.koerper ?? Data())
        #expect(e["umwandlung_je_tag"]?.ganz == 3 && e["umwandlungen_je_tag"]?.ganz == 3)
        let neu = await Self.rufe(r, "PATCH", "/einstellungen", #"{"umwandlung_je_tag": 4}"#)
        #expect(neu.status == 200 && !neu.kopf.contains { $0.0 == "Deprecation" })
        #expect(await Self.rufe(r, "PATCH", "/einstellungen", #"{"umwandlung_je_tag": 4, "umwandlungen_je_tag": 5}"#).status == 400)
    }

    @Test func prueflisteSeiten() async throws {
        let r = Beispielrest(katalog: Katalog(), token: "geheim")
        let a = await Self.rufe(r, "GET", "/pruefen?limit=1")
        let l = try JSONWert.lies(a.koerper ?? Data()).als(Pruefliste.self)
        #expect(l.eintraege.count == 1 && l.weiter == "o1")
        #expect(l.eintraege.first?.titel.status == .offen, "offen vor vorschlag")
        #expect(l.gesamt == (l.jeStatus?.offen ?? 0) + (l.jeStatus?.vorschlag ?? 0))
        let nur = try JSONWert.lies(await Self.rufe(r, "GET", "/pruefen?status=vorschlag").koerper ?? Data()).als(Pruefliste.self)
        #expect(nur.eintraege.allSatisfy { $0.titel.status == .vorschlag })
    }
}
