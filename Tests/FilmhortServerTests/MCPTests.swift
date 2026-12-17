import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server


private let filmDatei = FileManager.default.homeDirectoryForCurrentUser.path + "/Projekte/filmhort-app/Testdaten/h264_aac.mkv"

/// MCP an `/mcp` gegen den echten Katalog, mit curl wie ein Client.
@Suite("MCP am Server", .serialized, .timeLimit(.minutes(3)))
struct MCPTests {
    static let version = "2026-07-28"
    static var meta: [String: Any] { [
        "io.modelcontextprotocol/protocolVersion": version,
        "io.modelcontextprotocol/clientCapabilities": [String: Any](),
        "io.modelcontextprotocol/clientInfo": ["name": "test-client", "version": "1"],
    ] }

    /// Anfrage in der Revision 2026-07-28 (zustandslos): Kopfzeilen und `_meta` je Anfrage.
    static func modern(_ u: HTTPTests.Umgebung, _ methode: String, _ params: [String: Any] = [:], name: String? = nil,
                       token: String? = nil, accept: String = "application/json, text/event-stream") async throws -> HTTPTests.Antwort {
        var p = params
        p["_meta"] = (params["_meta"] as? [String: Any] ?? [:]).merging(meta) { a, _ in a }
        let koerper = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": methode, "params": p])
        var kopf = ["MCP-Protocol-Version: \(version)", "Mcp-Method: \(methode)", "Accept: \(accept)", "Content-Type: application/json"]
        if let name { kopf.append("Mcp-Name: \(name)") }
        return try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "--data-binary", String(decoding: koerper, as: UTF8.self)]
                          + kopf.flatMap { ["-H", $0] } + ["-H", "Authorization: Bearer \(token ?? u.token)"], anmelden: false)
    }

    static func json(_ a: HTTPTests.Antwort) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(a.koerper)) as? [String: Any])
    }

    /// `tools/call`; liefert `result`.
    static func rufe(_ u: HTTPTests.Umgebung, _ werkzeug: String, _ argumente: [String: Any] = [:], token: String? = nil) async throws -> [String: Any] {
        let a = try await modern(u, "tools/call", ["name": werkzeug, "arguments": argumente], name: werkzeug, token: token)
        #expect(a.status == 200)
        return try #require(try await json(a)["result"] as? [String: Any])
    }

    static func struktur(_ r: [String: Any]) -> [String: Any] { r["structuredContent"] as? [String: Any] ?? [:] }
    static func text(_ r: [String: Any]) -> String { ((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }

    static func film(_ q: String) throws {
        try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: filmDatei, toPath: q + "/Film (2020).mkv")
    }

    @Test func anmeldungUndWerkzeugliste() async throws {
        try await HTTPTests.mitServer { u in
            // Ohne oder mit falschem Token: 401 wie REST
            let ohne = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "-H", "content-type: application/json", "--data-binary", "{}"], anmelden: false)
            #expect(ohne.status == 401 && ohne.kopf["www-authenticate"] == "Bearer")
            #expect(try await Self.modern(u, "tools/list", token: "mh1_falsch").status == 401)
            // Fremder Origin (DNS-Rebinding): 403
            let fremd = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "-H", "Origin: https://boese.example", "-H", "content-type: application/json",
                                               "--data-binary", "{}"])
            #expect(fremd.status == 403)

            let d = try Self.json(try await Self.modern(u, "server/discover"))
            let r = try #require(d["result"] as? [String: Any])
            #expect((r["supportedVersions"] as? [String])?.first == Self.version)
            #expect(((r["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: Any])?["name"] as? String == "cinevia")

            let l = try Self.json(try await Self.modern(u, "tools/list"))
            let namen = ((l["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            #expect(Set(namen) == ["titel_suchen", "titel_pruefen", "offene_zuordnungen", "zuordnung_setzen",
                                   "zuordnung_bestaetigen", "quelle_scannen", "auftrag_anlegen", "auftraege_anlegen", "pruefbericht_lesen",
                                   "genres_auflisten", "serien_auflisten", "serie_folgen", "versatz_lesen", "versatz_setzen",
                                   "gleiche_filme_entscheiden", "merkliste_lesen", "merkliste_setzen", "profile_auflisten", "dvds_einreihen",
                                   "einstellungen_lesen", "einstellungen_setzen", "quelle_aufraeumen", "auftraege_uebersicht",
                                   "auftrag_abbrechen", "auftrag_wiederholen", "quelle_inhalt", "quelle_befunde", "aktualisierung_pruefen", "aktualisierung_einspielen",
                                   "standbilder_offen", "standbild_freigeben", "standbild_verwerfen", "diagnose", "bericht_erstellen",
                                   "kopplungen_wartend", "zustand"])

            // Token nur mit lesen: lesen geht, pflegen nicht (als Werkzeugfehler, damit das Modell es sieht)
            let (_, leser) = try u.dienste.zugang.anlegen(name: "Leser", rechte: [.lesen], jetzt: Posix.jetzt)
            let s = try await Self.rufe(u, "titel_suchen", ["suche": "klien"], token: leser)
            #expect(s["isError"] as? Bool == false)
            #expect((Self.struktur(s)["eintraege"] as? [[String: Any]])?.first?["titel"] as? String == "klein")
            let tid = try #require((Self.struktur(s)["eintraege"] as? [[String: Any]])?.first?["id"] as? String)
            let verboten = try await Self.rufe(u, "zuordnung_setzen", ["titel_id": tid, "jahr": 2001], token: leser)
            #expect(verboten["isError"] as? Bool == true && Self.text(verboten).contains("pflegen"))
            let (_, umwandler) = try u.dienste.zugang.anlegen(name: "Umwandler", rechte: [.umwandeln], jetzt: Posix.jetzt)
            #expect(try await Self.modern(u, "tools/list", token: umwandler).status == 403)

            // Ressourcen
            let res = try Self.json(try await Self.modern(u, "resources/list"))
            let uris = ((res["result"] as? [String: Any])?["resources"] as? [[String: Any]])?.compactMap { $0["uri"] as? String } ?? []
            #expect(uris.contains("mediathek://katalog") && uris.contains("mediathek://quellen"))
            let uri = "mediathek://titel/\(tid)"
            let gelesen = try Self.json(try await Self.modern(u, "resources/read", ["uri": uri], name: uri))
            let inhalt = ((gelesen["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            let t = try Protokoll.decoder.decode(Titel.self, from: Data(inhalt.utf8))
            #expect(t.id == tid && t.identitaet.titel == "klein" && t.fassungen.count == 1)
            let fehlt = try await Self.modern(u, "resources/read", ["uri": "mediathek://titel/tit-999"], name: "mediathek://titel/tit-999")
            let fehltJSON = try Self.json(fehlt)
            #expect(fehlt.status == 200 && fehltJSON["error"] != nil)

            // Werkzeug-Eingabe falsch: Fehler mit Meldung, kein Absturz
            let falsch = try await Self.rufe(u, "titel_pruefen", ["titel_id": "tit-999"])
            #expect(falsch["isError"] as? Bool == true && Self.text(falsch).contains("tit-999"))
        }
    }

    /// Genres, Serien, Folgen, Versatz, gleiche Filme und die Filter von titel_suchen (Stand REST).
    @Test func werkzeugeWieREST() async throws {
        try await HTTPTests.mitServer(quelle: { q in
            try schreibe(q + "/Matrix (1999).mkv", [1])
            try schreibe(q + "/archiv/the-matrix/the-matrix.img", [2, 3])
            try schreibe(q + "/Serie/Akte X - S01E01 - Pilot.mkv", [4])
            try schreibe(q + "/Serie/Akte X - S01E02 - Deep Throat.mkv", [5])
        }) { u in
            let g = try await Self.rufe(u, "genres_auflisten", ["sprache": "en"])
            #expect(g["isError"] as? Bool == false && Self.struktur(g)["sprache"] as? String == "eng")
            #expect(try await Self.rufe(u, "genres_auflisten", ["sprache": "fr"])["isError"] as? Bool == true)

            // Merkliste des MCP-Tokens: setzen, lesen, herunternehmen
            let gemerkt = try await Self.rufe(u, "merkliste_setzen", ["titel_id": "tit-1", "gemerkt": true])
            #expect(gemerkt["isError"] as? Bool == false && Self.struktur(gemerkt)["gemerkt"] as? Bool == true)
            let ml = Self.struktur(try await Self.rufe(u, "merkliste_lesen", [:]))
            #expect((ml["eintraege"] as? [[String: Any]])?.first?["titel_id"] as? String == "tit-1")
            #expect(try await Self.rufe(u, "merkliste_setzen", ["titel_id": "tit-999", "gemerkt": true])["isError"] as? Bool == true)
            #expect(Self.struktur(try await Self.rufe(u, "merkliste_setzen", ["titel_id": "tit-1", "gemerkt": false]))["gemerkt"] as? Bool == false)

            let alle = try await Self.rufe(u, "titel_suchen", ["sortierung": "name", "limit": 2])
            #expect((Self.struktur(alle)["eintraege"] as? [[String: Any]])?.count == 2)
            #expect(Self.struktur(alle)["weiter"] != nil)
            let zweite = try await Self.rufe(u, "titel_suchen", ["sortierung": "name", "limit": 2, "ab": 2])
            #expect((Self.struktur(zweite)["eintraege"] as? [[String: Any]])?.isEmpty == false)
            // nach (Cursor weiter, 1.0.0-rc.1) gibt dieselbe Seite wie das veraltete ab
            let weiter = try #require(Self.struktur(alle)["weiter"] as? String)
            let perNach = try await Self.rufe(u, "titel_suchen", ["sortierung": "name", "limit": 2, "nach": weiter])
            #expect(((Self.struktur(perNach)["eintraege"] as? [[String: Any]])?.map { $0["id"] as? String })
                    == ((Self.struktur(zweite)["eintraege"] as? [[String: Any]])?.map { $0["id"] as? String }))
            #expect(try await Self.rufe(u, "titel_suchen", ["nach": "zwei"])["isError"] as? Bool == true)
            let nichtDa = Self.struktur(try await Self.rufe(u, "titel_suchen", ["verfuegbar": false]))
            #expect((nichtDa["eintraege"] as? [[String: Any]])?.allSatisfy { $0["verfuegbar"] as? Bool == false && $0["verfuegbar_grund"] != nil } == true)
            for falsch in [["sortierung": "beliebt"], ["fsk": 7], ["jahr_von": 2000, "jahr_bis": 1990]] as [[String: Any]] {
                #expect(try await Self.rufe(u, "titel_suchen", falsch)["isError"] as? Bool == true, "\(falsch)")
            }

            let serien = try await Self.rufe(u, "serien_auflisten")
            let s = try #require((Self.struktur(serien)["eintraege"] as? [[String: Any]])?.first)
            let sid = try #require(s["id"] as? String)
            let folgen = try await Self.rufe(u, "serie_folgen", ["serie_id": sid, "staffel": 1])
            #expect((Self.struktur(folgen)["eintraege"] as? [[String: Any]])?.count == 2, "\(Self.text(folgen))")
            #expect(try await Self.rufe(u, "serie_folgen", ["serie_id": "ser-n-gibtsnicht"])["isError"] as? Bool == true)

            // Versatz: lesen mit lesen, setzen braucht abspielen
            let matrix = try #require((Self.struktur(try await Self.rufe(u, "titel_suchen", ["suche": "matrix"]))["eintraege"] as? [[String: Any]])?.first?["id"] as? String)
            let p = try await Self.rufe(u, "titel_pruefen", ["titel_id": matrix, "sprache": "en"])
            let did = try #require(((Self.struktur(p)["titel"] as? [String: Any])?["fassungen"] as? [[String: Any]])?.first?["id"] as? String)
            let (_, leser) = try u.dienste.zugang.anlegen(name: "Leser", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(Self.struktur(try await Self.rufe(u, "versatz_lesen", ["datei_id": did], token: leser))["ton_ms"] as? Int == 0)
            let verboten = try await Self.rufe(u, "versatz_setzen", ["datei_id": did, "ton_ms": 120], token: leser)
            #expect(verboten["isError"] as? Bool == true && Self.text(verboten).contains("abspielen"))
            let gesetzt = try await Self.rufe(u, "versatz_setzen", ["datei_id": did, "ton_ms": 120])
            #expect(Self.struktur(gesetzt)["ton_ms"] as? Int == 120 && Self.struktur(gesetzt)["untertitel_ms"] as? Int == 0)
            #expect(try await Self.rufe(u, "versatz_setzen", ["datei_id": did, "ton_ms": 9000])["isError"] as? Bool == true)
            #expect(try u.dienste.katalog.versatz(fassung: try #require(Zugang.nummer(did, praefix: "dat-")), profil: try u.dienste.katalog.wirksamesProfil(nil).nummer)?.tonMs == 120)

            // Gleiche Filme: zwei Matrix-Titel getrennt halten, dann zusammenlegen
            let m = (Self.struktur(try await Self.rufe(u, "titel_suchen", ["suche": "matrix"]))["eintraege"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
            if m.count == 2 {
                let getrennt = try await Self.rufe(u, "gleiche_filme_entscheiden", ["titel_ids": m, "entscheidung": "getrennt"])
                #expect(Self.struktur(getrennt)["entscheidung"] as? String == "getrennt")
                let zusammen = try await Self.rufe(u, "gleiche_filme_entscheiden", ["titel_ids": m, "entscheidung": "zusammenlegen"])
                #expect(Self.struktur(zusammen)["entscheidung"] as? String == "zusammenlegen", "\(Self.text(zusammen))")
                #expect((Self.struktur(zusammen)["entfernt"] as? [String])?.count == 1)
            } else {
                Issue.record("erwartet zwei Matrix-Titel, gefunden \(m)")
            }
            #expect(try await Self.rufe(u, "gleiche_filme_entscheiden", ["titel_ids": [matrix], "entscheidung": "getrennt"])["isError"] as? Bool == true)
        }
    }

    @Test func zuordnungSetzenBestaetigenMitSidecar() async throws {
        try await HTTPTests.mitServer { u in
            let offen = try await Self.rufe(u, "offene_zuordnungen")
            #expect(Self.struktur(offen)["gesamt"] as? Int == 3)
            let eintraege = Self.struktur(offen)["eintraege"] as? [[String: Any]] ?? []
            #expect(eintraege.allSatisfy { ($0["grund"] as? String)?.hasPrefix("Nur Dateiname") == true })
            let klein = try #require(eintraege.first { ($0["titel"] as? [String: Any])?["titel"] as? String == "klein" })
            let tid = try #require((klein["titel"] as? [String: Any])?["id"] as? String)

            // Status offen: bestaetigen lehnt ab
            let zuFrueh = try await Self.rufe(u, "zuordnung_bestaetigen", ["titel_id": tid])
            #expect(zuFrueh["isError"] as? Bool == true && Self.text(zuFrueh).contains("offen"))
            #expect(try await Self.rufe(u, "zuordnung_setzen", ["titel_id": tid])["isError"] as? Bool == true)   // nichts zu setzen

            let gesetzt = try await Self.rufe(u, "zuordnung_setzen", ["titel_id": tid, "titel": "Klein", "jahr": 1999, "notiz": "laut Huelle"])
            let i = try #require(Self.struktur(gesetzt)["identitaet"] as? [String: Any])
            #expect(i["status"] as? String == "vorschlag" && i["jahr"] as? Int == 1999 && i["titel"] as? String == "Klein")
            let sidecar = u.basis + "/quelle/klein.mkv.mediathek.json"
            #expect(FileManager.default.fileExists(atPath: sidecar))

            let b = try await Self.rufe(u, "zuordnung_bestaetigen", ["titel_id": tid])
            let j = try #require(Self.struktur(b)["identitaet"] as? [String: Any])
            #expect(j["status"] as? String == "bestaetigt" && j["gesperrt"] as? Bool == true && j["gesperrt_von"] as? String == "MCP (test-client)")
            #expect(try String(contentsOfFile: sidecar, encoding: .utf8).contains("bestaetigt"))
            // Noch einmal: idempotent
            #expect(try await Self.rufe(u, "zuordnung_bestaetigen", ["titel_id": tid])["isError"] as? Bool == false)
            // Gesperrt: setzen nur mit entsperren
            let gesperrt = try await Self.rufe(u, "zuordnung_setzen", ["titel_id": tid, "jahr": 2000])
            #expect(gesperrt["isError"] as? Bool == true && Self.text(gesperrt).contains("entsperren"))
            let wieder = try await Self.rufe(u, "zuordnung_setzen", ["titel_id": tid, "jahr": 2000, "entsperren": true])
            let k = try #require(Self.struktur(wieder)["identitaet"] as? [String: Any])
            #expect(k["status"] as? String == "vorschlag" && k["gesperrt"] as? Bool == false && k["jahr"] as? Int == 2000)

            let pr = try await Self.rufe(u, "titel_pruefen", ["titel_id": tid])
            #expect(((Self.struktur(pr)["bewertung"] as? [String: Any])?["status"] as? String) == "vorschlag")
            #expect(Self.struktur(try await Self.rufe(u, "offene_zuordnungen", ["status": ["vorschlag"]]))["gesamt"] as? Int == 1)
        }
    }

    @Test func quelleScannenMitFortschritt() async throws {
        try await HTTPTests.mitServer { u in
            #expect(try await Self.rufe(u, "quelle_scannen", ["quelle_id": "qu-gibtsnicht"])["isError"] as? Bool == true)
            try schreibe(u.basis + "/quelle/Neu (2024).mkv", [1, 2, 3])
            // Mit progressToken und SSE: erst notifications/progress, dann die Antwort
            let a = try await Self.modern(u, "tools/call", ["name": "quelle_scannen", "arguments": ["quelle_id": "qu-quelle"],
                                                      "_meta": ["progressToken": "p1"]], name: "quelle_scannen")
            #expect(a.status == 200 && a.kopf["content-type"]?.hasPrefix("text/event-stream") == true)
            let text = String(decoding: a.koerper, as: UTF8.self)
            #expect(text.contains("notifications/progress") && text.contains("\"result\""))
            #expect(text.contains("1 neu") && text.contains("1 Titel neu"))
            let s = try await Self.rufe(u, "titel_suchen", ["suche": "neu"])
            #expect((Self.struktur(s)["eintraege"] as? [[String: Any]])?.first?["jahr"] as? Int == 2024)
            let q = try Self.json(try await Self.modern(u, "resources/read", ["uri": "mediathek://quellen"], name: "mediathek://quellen"))
            let qtext = ((q["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            let quellen = try Protokoll.decoder.decode(Liste<Quelle>.self, from: Data(qtext.utf8))
            #expect(quellen.eintraege.map(\.id) == ["qu-quelle"] && quellen.eintraege.first?.dateien == 4 && quellen.eintraege.first?.erreichbar == true)
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: filmDatei)))
    func auftragAnlegen() async throws {
        try await HTTPTests.mitServer(quelle: Self.film) { u in
            let s = try await Self.rufe(u, "titel_suchen", ["suche": "film 2020"])
            let tid = try #require((Self.struktur(s)["eintraege"] as? [[String: Any]])?.first?["id"] as? String)
            let a = try await Self.rufe(u, "auftrag_anlegen", ["art": "glaetten", "titel_id": tid])
            let auftrag = try #require(Self.struktur(a)["auftrag"] as? [String: Any])
            #expect(a["isError"] as? Bool == false && auftrag["status"] as? String == "wartet" && auftrag["art"] as? String == "glaetten")
            #expect((auftrag["parameter"] as? [String: Any])?["bildrate"] as? Int == 60)
            #expect(Self.text(try await Self.rufe(u, "auftrag_anlegen", ["art": "glaetten", "titel_id": tid])).contains("gab es schon"))
            let ton = try await Self.rufe(u, "auftrag_anlegen", ["art": "ton_umwandeln", "titel_id": tid, "ziel": ["audio": "eac3"]])
            #expect(ton["isError"] as? Bool == true && Self.text(ton).contains("keine Spur"))   // nur AAC
            #expect(try await Self.rufe(u, "auftrag_anlegen", ["art": "scan", "titel_id": tid])["isError"] as? Bool == true)

            // Warteschlange, Abbrechen, Wiederholen (wie REST; MCP-Paritaet 1.0.0-rc.1)
            let ue = try await Self.rufe(u, "auftraege_uebersicht")
            #expect(ue["isError"] as? Bool == false && (Self.struktur(ue)["anzahl"] as? [String: Any])?["wartet"] as? Int == 1)
            let aid = try #require(auftrag["id"] as? String)
            #expect(try await Self.rufe(u, "auftrag_wiederholen", ["auftrag_id": aid])["isError"] as? Bool == true)   // wartet
            let ab = try await Self.rufe(u, "auftrag_abbrechen", ["auftrag_id": aid])
            #expect((Self.struktur(ab)["auftrag"] as? [String: Any])?["status"] as? String == "abgebrochen", "\(Self.text(ab))")
            #expect(Self.text(try await Self.rufe(u, "auftrag_abbrechen", ["auftrag_id": aid])).contains("schon abgebrochen"))
            let wd = try await Self.rufe(u, "auftrag_wiederholen", ["auftrag_id": aid])
            #expect(Self.struktur(wd)["neu"] as? Bool == true && (Self.struktur(wd)["auftrag"] as? [String: Any])?["id"] as? String != aid, "\(Self.text(wd))")
            #expect(Self.struktur(try await Self.rufe(u, "auftrag_wiederholen", ["auftrag_id": aid]))["neu"] as? Bool == false)
            #expect(try await Self.rufe(u, "auftrag_abbrechen", ["auftrag_id": "auf-999999"])["isError"] as? Bool == true)

            // Legacy-Aera mit Sitzung: initialize, dann dieselben Werkzeuge
            let ini = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"alt","version":"1"}}}"#
            let i = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "-H", "content-type: application/json", "-H", "Accept: application/json, text/event-stream",
                                           "--data-binary", ini])
            #expect(i.status == 200)
            let sitzung = try #require(i.kopf["mcp-session-id"])
            let ruf = #"{"jsonrpc":"2.0","id":2,"method":"resources/read","params":{"uri":"mediathek://auftraege"}}"#
            let r = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "-H", "content-type: application/json", "-H", "Accept: application/json",
                                           "-H", "Mcp-Session-Id: \(sitzung)", "-H", "MCP-Protocol-Version: 2025-06-18", "--data-binary", ruf])
            #expect(r.status == 200 && String(decoding: r.koerper, as: UTF8.self).contains("glaetten"))
            #expect(try await HTTPTests.curl(u, "/mcp", ["-X", "DELETE", "-H", "Mcp-Session-Id: \(sitzung)"]).status == 204)
        }
    }

    /// Auftrag 77: diagnose und bericht_erstellen am laufenden Server (Recht verwalten), ohne Geheimnisse.
    @Test func diagnoseUndBericht() async throws {
        try await HTTPTests.mitServer { u in
            let r = try await Self.rufe(u, "diagnose")
            let s = Self.struktur(r)
            #expect(s["version"] as? String == Produkt.version, "\(r)")
            let punkte = (s["punkte"] as? [[String: Any]]) ?? []
            #expect(punkte.contains { $0["bereich"] as? String == "dienst" && $0["stand"] as? String == "ok" })
            #expect(punkte.contains { $0["bereich"] as? String == "ordner" && $0["name"] as? String == "daten" && $0["stand"] as? String == "ok" })
            #expect(punkte.contains { $0["name"] as? String == "quelle_1" })
            #expect(!Self.text(r).contains("mh1_"))
            let b = try await Self.rufe(u, "bericht_erstellen", ["beschreibung": "Mein Token mh1_geheim123 geht nicht"])
            let text = Self.struktur(b)["text"] as? String ?? ""
            #expect(text.contains("## Diagnose") && text.contains("mh1_***") && !text.contains("geheim123"), "\(text)")
            #expect((Self.struktur(b)["titel"] as? String)?.hasPrefix("Cinevia") == true)
        }
    }

    /// Auftrag 87: zustand, Prompts und Hilfe-Ressourcen mit dem Recht lesen, ohne Geheimnisse.
    @Test func einfuehrungZustandUndHilfe() async throws {
        try await HTTPTests.mitServer { u in
            let (_, leser) = try u.dienste.zugang.anlegen(name: "Leser", rechte: [.lesen], jetzt: Posix.jetzt)
            let z = try await Self.rufe(u, "zustand", token: leser)
            #expect(z["isError"] as? Bool == false, "\(z)")
            let s = Self.struktur(z)
            #expect(s["version"] as? String == Produkt.version && s["einrichtung"] as? String == "fertig")
            #expect((s["quellen"] as? [[String: Any]])?.count == 1 && (s["titel"] as? Int ?? 0) >= 1, "\(s)")
            #expect(s["kopplungen_wartend"] as? Int == 0)
            #expect(!((s["naechste_schritte"] as? [String]) ?? []).isEmpty)
            #expect(Self.text(z).hasPrefix("Cinevia \(Produkt.version): eingerichtet"), "\(Self.text(z))")
            #expect(!Self.text(z).contains("mh1_"))
            let en = try await Self.rufe(u, "zustand", ["sprache": "en"], token: leser)
            #expect(Self.text(en).contains("set up") && Self.text(en).contains("Next steps"), "\(Self.text(en))")

            // Prompts
            let l = try Self.json(try await Self.modern(u, "prompts/list", token: leser))
            let namen = ((l["result"] as? [String: Any])?["prompts"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            #expect(namen == ["cinevia_einfuehrung", "cinevia_fehlersuche"])
            let ein = try Self.json(try await Self.modern(u, "prompts/get", ["name": "cinevia_einfuehrung", "arguments": ["sprache": "en"]],
                                                          name: "cinevia_einfuehrung", token: leser))
            let einText = (((ein["result"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["text"] as? String ?? ""
            #expect(einText.contains("Cinevia") && einText.contains("cinevia://hilfe/koppeln") && einText.contains("Current state"), "\(ein)")
            let fs = try Self.json(try await Self.modern(u, "prompts/get", ["name": "cinevia_fehlersuche",
                                                                           "arguments": ["beschreibung": "Token mh1_geheim42 geht nicht"]],
                                                         name: "cinevia_fehlersuche", token: leser))
            let fsText = (((fs["result"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["text"] as? String ?? ""
            #expect(fsText.contains("diagnose") && fsText.contains("bericht_erstellen") && !fsText.contains("geheim42"), "\(fsText)")
            // Lese-Token ohne verwalten: der Prompt nennt den Weg am Server
            #expect(fsText.contains("sudo cinevia-server diagnose"))
            let unbekannt = try Self.json(try await Self.modern(u, "prompts/get", ["name": "gibts_nicht"], name: "gibts_nicht"))
            #expect((unbekannt["error"] as? [String: Any])?["code"] as? Int == -32602)

            // Hilfe-Ressourcen
            let res = try Self.json(try await Self.modern(u, "resources/list", token: leser))
            let liste = ((res["result"] as? [String: Any])?["resources"] as? [[String: Any]]) ?? []
            for t in ["koppeln", "quellen", "begleitton", "sicherung", "aktualisierung", "datenschutz"] {
                #expect(liste.contains { $0["uri"] as? String == "cinevia://hilfe/\(t)" && $0["mimeType"] as? String == "text/markdown" }, "\(t)")
            }
            let vorlagen = try Self.json(try await Self.modern(u, "resources/templates/list", token: leser))
            #expect((((vorlagen["result"] as? [String: Any])?["resourceTemplates"] as? [[String: Any]]) ?? []).contains { $0["uriTemplate"] as? String == "cinevia://hilfe/{thema}" })
            func lies(_ uri: String) async throws -> String? {
                let r = try Self.json(try await Self.modern(u, "resources/read", ["uri": uri], name: uri, token: leser))
                return (((r["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String)
            }
            #expect(try await lies("cinevia://hilfe/koppeln")?.hasPrefix("# Geraet koppeln") == true)
            #expect(try await lies("cinevia://hilfe/koppeln?sprache=en")?.hasPrefix("# Pairing a device") == true)
            #expect(try await lies("cinevia://hilfe/gibts_nicht") == nil)
        }
    }

    /// Accept-Language waehlt die Sprache von Hilfe und zustand, wenn kein Argument kommt.
    @Test func hilfeNachAcceptLanguage() async throws {
        try await HTTPTests.mitServer { u in
            let uri = "cinevia://hilfe/datenschutz"
            let koerper = #"{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"\#(uri)","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"t","version":"1"}}}}"#
            let kopf = ["MCP-Protocol-Version: 2026-07-28", "Mcp-Method: resources/read", "Mcp-Name: \(uri)",
                        "Accept: application/json, text/event-stream", "Content-Type: application/json",
                        "Accept-Language: en-GB,en;q=0.9,de;q=0.5", "Authorization: Bearer \(u.token)"]
            let a = try await HTTPTests.curl(u, "/mcp", ["-X", "POST", "--data-binary", koerper] + kopf.flatMap { ["-H", $0] }, anmelden: false)
            let r = try Self.json(a)
            let text = (((r["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            #expect(text.hasPrefix("# Privacy"), "\(r)")
        }
    }
}
