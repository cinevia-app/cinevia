import Foundation
import Testing
import FilmhortProtokoll
@testable import filmhort_server

/// Koppeln am Server einfach machen (Server-Sitzung 86): Freigabe am Server (`POST /pairing/{id}/freigeben`), Kennung,
/// Schluessel der Kommandozeile (`ort.schluessel`), `kopplung` und `web-link`, Hinweis in `diagnose`.
struct KopplungFreigabeTests {
    static func json(_ s: String) -> [String] { ["-H", "Content-Type: application/json", "--data", s] }
    static let anfrage = #"{"geraet_name":"Wohnzimmer","geraet_art":"tv","plattform":"tvos"}"#

    @Test func freigebenNurWartendUndKennung() throws {
        let k = Kopplungen()
        let v = try #require(try k.anfragen(geraetName: "TV", geraetArt: "tv", plattform: "tvos", client: "", jetzt: 1000))
        #expect(v.kennung == String(v.id.suffix(4)).uppercased() && v.kennung.count == 4)
        #expect(k.freigeben("pair-gibtsnicht", jetzt: 1000) == .unbekannt)
        guard case let .freigegeben(f) = k.freigeben(v.id, jetzt: 1001) else { Issue.record("nicht freigegeben"); return }
        #expect(f.freigegeben && k.vorgang(v.id, jetzt: 1001)?.freigegeben == true)
        // gekoppelt: beendet
        #expect(k.bestaetigen(v.id, code: v.code, jetzt: 1002) == .richtig(f.mitStatus(.gekoppelt)))
        #expect(k.freigeben(v.id, jetzt: 1003) == .beendet(.gekoppelt))
        // nach Ablauf nicht mehr
        let w = try #require(try k.anfragen(geraetName: "TV2", geraetArt: "tv", plattform: "tvos", client: "", jetzt: 1000))
        #expect(k.freigeben(w.id, jetzt: 1000 + k.gueltigkeit) == .beendet(.abgelaufen))
    }

    @Test func freigabeAmServerGibtDemGeraetDenCode() async throws {
        try await HTTPTests.mitServer { u in
            let p = try await HTTPTests.curl(u, "/api/v1/pairing", Self.json(Self.anfrage), anmelden: false)
            let v = try HTTPTests.decoder.decode(PairingVorgang.self, from: Data(p.koerper))
            #expect(v.kennung == String(v.id.suffix(4)).uppercased() && v.code == nil && v.freigegeben == nil)
            // vor der Freigabe kein Code im Stand
            let vorher = try HTTPTests.decoder.decode(PairingVorgang.self, from: Data(try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)", anmelden: false).koerper))
            #expect(vorher.code == nil && vorher.freigegeben == nil)
            // ohne Token und ohne verwalten nicht
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)/freigeben", ["-X", "POST"], anmelden: false).status == 401)
            let (_, leser) = try u.dienste.zugang.anlegen(name: "Leser", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)/freigeben", ["-X", "POST", "-H", "Authorization: Bearer \(leser)"], anmelden: false).status == 403)
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing/pair-gibtsnicht/freigeben", ["-X", "POST"]).status == 404)
            let f = try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)/freigeben", ["-X", "POST"])
            #expect(f.status == 200)
            let w = try HTTPTests.decoder.decode(PairingWartend.self, from: Data(f.koerper))
            #expect(w.freigegeben == true && w.kennung == v.kennung)
            // das Geraet fragt ab: freigegeben mit Code, bestaetigt selbst
            let stand = try HTTPTests.decoder.decode(PairingVorgang.self, from: Data(try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)", anmelden: false).koerper))
            #expect(stand.freigegeben == true && stand.code == w.code && stand.status == .wartet)
            let b = try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)/bestaetigen", Self.json(#"{"code":"\#(w.code)"}"#), anmelden: false)
            #expect(b.status == 200)
            // danach kein Code mehr im Stand, und kein zweites Mal
            let ende = try HTTPTests.decoder.decode(PairingVorgang.self, from: Data(try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)", anmelden: false).koerper))
            #expect(ende.status == .gekoppelt && ende.code == nil)
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing/\(v.id)/freigeben", ["-X", "POST"]).status == 410)
            #expect(u.dienste.audit.eintraege(limit: 50).contains { $0.art == "kopplung_freigegeben" && $0.ziel == v.id })
            let server = try HTTPTests.decoder.decode(ServerAuskunft.self, from: Data(try await HTTPTests.curl(u, "/api/v1/server", anmelden: false).koerper))
            #expect(server.erweiterungen.contains(.pairingFreigabe))
        }
    }

    @Test func ortsschluesselNurVomRechnerUndNurFuerKopplungen() async throws {
        try await HTTPTests.mitServer(anpassen: { d, v in
            d.ortsschluessel = try Ortsschluessel.anlegen(v, adresse: "https://127.0.0.1:1")
        }) { u in
            let s = try #require(u.dienste.ortsschluessel)
            let gelesen = try #require(Ortsschluessel.lesen(u.basis))
            #expect(gelesen.schluessel == s && gelesen.adresse == "https://127.0.0.1:1")
            #expect(Posix.dateistatus(u.basis + "/" + Ortsschluessel.dateiname).map { $0.st_mode & 0o777 } == 0o600)
            let mit = ["-H", "Authorization: Bearer \(s)"]
            _ = try await HTTPTests.curl(u, "/api/v1/pairing", Self.json(Self.anfrage), anmelden: false)
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing", mit, anmelden: false).status == 200)
            // andere Endpunkte nicht, falscher Schluessel nicht, hinter einem Proxy nicht
            #expect(try await HTTPTests.curl(u, "/api/v1/titel", mit, anmelden: false).status == 401)
            #expect(try await HTTPTests.curl(u, "/api/v1/tokens", mit, anmelden: false).status == 401)
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing", ["-H", "Authorization: Bearer \(Ortsschluessel.praefix)\(String(repeating: "0", count: 64))"], anmelden: false).status == 401)
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing", mit + ["-H", "X-Forwarded-For: 192.0.2.7"], anmelden: false).status == 401)
            #expect(try await HTTPTests.curl(u, "/api/v1/pairing", mit + ["-H", "Forwarded: for=192.0.2.7"], anmelden: false).status == 401)
            #expect(Ortsschluessel.vomSelbenRechner(gegenstelle: "127.0.0.1", eigene: "192.168.1.2"))
            #expect(Ortsschluessel.vomSelbenRechner(gegenstelle: "::1", eigene: "::1"))
            #expect(Ortsschluessel.vomSelbenRechner(gegenstelle: "192.168.1.2", eigene: "192.168.1.2"))
            #expect(!Ortsschluessel.vomSelbenRechner(gegenstelle: "192.168.1.3", eigene: "192.168.1.2"))
            #expect(!Ortsschluessel.vomSelbenRechner(gegenstelle: nil, eigene: "192.168.1.2"))
        }
    }

    /// Was `kopplung`, `kopplung bestaetigen` und `web-link` mit dem laufenden Server tun (ohne den Prozess zu starten).
    @Test func kommandozeileListetGibtFreiUndLegtEinmalLinkAn() async throws {
        try await HTTPTests.mitServer(anpassen: { d, v in d.ortsschluessel = try Ortsschluessel.anlegen(v, adresse: "") }) { u in
            let port = try #require(u.kanal.localAddress?.port)
            let s = LokalerServer(basis: "https://127.0.0.1:\(port)/api/v1", schluessel: try #require(u.dienste.ortsschluessel), tls: true, port: port)
            #expect(try await s.wartende().isEmpty)
            #expect(KopplungBefehl.text([], jetzt: Posix.jetzt).contains("kopplung --warten"))
            _ = try await HTTPTests.curl(u, "/api/v1/pairing", Self.json(Self.anfrage), anmelden: false)
            let l = try await s.wartende()
            #expect(l.count == 1 && l[0].geraetName == "Wohnzimmer")
            let text = KopplungBefehl.text(l, jetzt: Posix.jetzt)
            #expect(text.contains("\"Wohnzimmer\" (Fernseher, tvos)"))
            #expect(text.contains("Code:     \(KopplungBefehl.code(l[0].code))"))
            #expect(text.contains("Kennung:  \(l[0].kennung ?? "?")"))
            #expect(text.contains("noch 5 Minuten") && text.contains("kopplung bestaetigen \(l[0].code)"))
            // freigeben wie `kopplung bestaetigen`
            let f = try await s.anfrage("/pairing/\(l[0].id)/freigeben", methode: .POST, koerper: [])
            #expect(f.status == 200)
            #expect(try await s.wartende().first?.freigegeben == true)
            // Einmal-Link: Token mit 15 Minuten Laufzeit; im Audit unter der Kommandozeile
            let t = try await s.anfrage("/tokens", methode: .POST, koerper: JSON.kodieren(
                TokenAnlage(name: "Einmal-Link (web-link)", rechte: Zugang.rechteEinrichtung, gueltigBis: Zeitformat.iso(Posix.jetzt + 900))))
            #expect(t.status == 201)
            let neu = try JSON.dekodieren(TokenNeu.self, t.koerper)
            #expect(neu.gueltigBis != nil && neu.rechte.contains(.verwalten))
            #expect(u.dienste.audit.eintraege(limit: 50).contains { $0.art == "token_angelegt" && $0.von == "tok-0" })
        }
    }

    /// Weg A: `kopplungen_wartend` per Vorgabe aus (Werkzeugfehler mit dem Weg zum Einschalten), an mit Code und Audit.
    @Test func mcpKopplungenWartend() async throws {
        try await HTTPTests.mitServer { u in
            let aus = try await MCPTests.rufe(u, "kopplungen_wartend")
            #expect(aus["isError"] as? Bool == true && MCPTests.text(aus).contains("mcpKopplung"))
        }
        try await HTTPTests.mitServer(anpassen: { d, _ in
            d.mcp = MCPAnbindung.transport(katalog: d.katalog, zugang: d.zugang, pool: d.pool, ereignisse: d.ereignisse, logger: d.logger,
                                           audit: d.audit, kopplungen: d.kopplungen, fingerabdruck: d.fingerabdruck)
        }) { u in
            let leer = try await MCPTests.rufe(u, "kopplungen_wartend")
            #expect(leer["isError"] as? Bool == false && MCPTests.text(leer).contains("Kein Geraet"))
            _ = try await HTTPTests.curl(u, "/api/v1/pairing", Self.json(Self.anfrage), anmelden: false)
            let r = try await MCPTests.rufe(u, "kopplungen_wartend")
            let e = try #require((MCPTests.struktur(r)["eintraege"] as? [[String: Any]])?.first)
            let v = try #require(u.dienste.kopplungen.wartend(jetzt: Posix.jetzt).first)
            #expect(e["code"] as? String == v.code && e["kennung"] as? String == v.kennung && e["geraet_name"] as? String == "Wohnzimmer")
            #expect(MCPTests.text(r).contains("Code \(v.code), Kennung \(v.kennung)"))
            #expect(u.dienste.audit.eintraege(limit: 50).contains { $0.art == "kopplungen_gelesen_mcp" && $0.text.contains(v.kennung) })
            // ohne verwalten nicht
            let (_, leser) = try u.dienste.zugang.anlegen(name: "Leser", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await MCPTests.rufe(u, "kopplungen_wartend", token: leser)["isError"] as? Bool == true)
        }
    }

    @Test func diagnoseNenntWartendeKopplungOhneCode() {
        var lage = Diagnose.Lage(datenverzeichnis: "/tmp/x", konfiguration: Konfiguration(), konfigurationsdatei: "/tmp/x/k.json",
                                 quellen: [], sicherungOrdner: nil)
        #expect(Diagnose.erheben(lage).punkte.first { $0.name == "kopplung" } == nil)
        lage.kopplungen = [.init(geraet: "\"Wohnzimmer\" (Fernseher, tvos)", rest: 240)]
        let p = try? #require(Diagnose.erheben(lage).punkte.first { $0.name == "kopplung" })
        #expect(p?.stand == .hinweis && p?.text.contains("Wohnzimmer") == true && p?.text.contains("4 Minuten") == true)
        #expect(p?.naechsterSchritt?.contains("kopplung") == true)
    }

    @Test func restzeitUndCode() {
        #expect(KopplungBefehl.code("381204") == "381 204")
        #expect(KopplungBefehl.restzeit(299) == "5 Minuten" && KopplungBefehl.restzeit(61) == "1 Minute" && KopplungBefehl.restzeit(12) == "12 Sekunden")
    }
}

extension Kopplungen.Vorgang {
    func mitStatus(_ s: Kopplungen.Status) -> Self { var v = self; v.status = s; return v }
}
