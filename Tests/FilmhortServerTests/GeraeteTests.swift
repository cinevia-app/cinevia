import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

private func mit(_ token: String) -> [String] { ["-H", "Authorization: Bearer \(token)"] }

private func json(_ u: H.Umgebung, _ methode: String, _ pfad: String, _ text: String, token: String) async throws -> H.Antwort {
    try await H.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", text] + mit(token), anmelden: false)
}

private func lies<T: Decodable>(_ t: T.Type, _ a: H.Antwort) throws -> T { try Protokoll.decoder.decode(t, from: Data(a.koerper)) }

/// Ereignisstrom als curl im Hintergrund; `ereignisse` liest, was bisher kam. Auch in TitelTests: auf ein
/// Ereignis warten statt `curl --max-time 2` (das war unter Last zu kurz, CI 28680 und 29530).
final class Strom {
    let p = Process()
    let datei: String

    init(_ u: HTTPTests.Umgebung, token: String, pfad: String = "/api/v1/ereignisse", kopf: [String] = [], sekunden: Int = 15) throws {
        datei = u.basis + "/strom-\(UUID().uuidString).txt"
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "-N", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "--max-time", String(sekunden),
                       "-D", datei + ".kopf", "-o", datei] + mit(token) + kopf.flatMap { ["-H", $0] } + [u.url(pfad)]
        try p.run()
    }

    /// Der Server hat den Kopf geschickt; das Abo steht dann schon (es entsteht direkt danach).
    var verbunden: Bool { ((try? String(contentsOfFile: datei + ".kopf", encoding: .utf8)) ?? "").contains(" 200") }

    var text: String { (try? String(contentsOfFile: datei, encoding: .utf8)) ?? "" }

    /// (id, event, data) je Block.
    var ereignisse: [(id: String?, typ: String?, daten: [String: Any])] {
        text.components(separatedBy: "\n\n").compactMap { block in
            var id: String?, typ: String?, daten: [String: Any] = [:]
            for z in block.split(separator: "\n") {
                if z.hasPrefix("id: ") { id = String(z.dropFirst(4)) }
                if z.hasPrefix("event: ") { typ = String(z.dropFirst(7)) }
                if z.hasPrefix("data: "), let d = try? JSONSerialization.jsonObject(with: Data(z.dropFirst(6).utf8)) as? [String: Any] {
                    daten = d["daten"] as? [String: Any] ?? [:]
                }
            }
            return typ == nil ? nil : (id, typ, daten)
        }
    }

    func warte(_ bedingung: () async -> Bool, sekunden: Double = 10) async -> Bool {
        let ende = Date().addingTimeInterval(sekunden)
        while Date() < ende {
            if await bedingung() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await bedingung()
    }

    /// Ohne `waitUntilExit()`: das hing im vollen Lauf in einem Mutex von NSConcreteTask und hielt
    /// dabei einen Thread des kooperativen Pools (Stichprobe mit `sample`, Sitzung 4 Block 2).
    func schliesse() async { if p.isRunning { p.terminate() }; await p.beendet() }
    var laeuft: Bool { p.isRunning }
}

// Grenze unter voller Testlast: auf macOS 233 s fuer steuernUeberDenServer, im Container neben einem GitLab-Runner ueber 180 s (Server-Sitzung 83)
@Suite("Geraete und Steuerung", .serialized, .timeLimit(.minutes(8)))
struct GeraeteTests {
    /// Konformitaet S25 bis S31 und die Luecken der App (docs/offen.md der App, Steuerung).
    @Test func steuernUeberDenServer() async throws {
        try await H.mitServer { u in
            let z = u.dienste.zugang
            let jetzt = Posix.jetzt
            let tv = try z.geraetAnlegen(name: "Wohnzimmer", art: "tv", plattform: "tvos", client: "", jetzt: jetzt)
            let (_, tvToken, _) = try z.anlegenNachKopplung(name: "Wohnzimmer", geraet: tv.nummer, jetzt: jetzt)
            let fern = try z.geraetAnlegen(name: "Telefon", art: "telefon", plattform: "ios", client: "", jetzt: jetzt)
            let (_, fernToken, _) = try z.anlegenNachKopplung(name: "Telefon", geraet: fern.nummer, jetzt: jetzt)
            let (_, nurLesen) = try z.anlegen(name: "lesen", rechte: [.lesen], jetzt: jetzt)
            let titel = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel")).eintraege[0].id

            // S25: Liste, eins, unbekannt
            let liste = try lies(Liste<Geraet>.self, try await H.curl(u, "/api/v1/geraete", mit(fernToken), anmelden: false))
            #expect(liste.eintraege.map(\.id) == [tv.id, fern.id] && liste.eintraege.allSatisfy { !$0.verbunden })
            let eins = try lies(Geraet.self, try await H.curl(u, "/api/v1/geraete/\(tv.id)"))
            #expect(eins.name == "Wohnzimmer" && eins.art == .tv && eins.steuerbar == true && eins.zuletztVerbunden == nil)
            #expect(try await H.curl(u, "/api/v1/geraete/ger-gibtesnicht").status == 404)
            #expect(try await H.curl(u, "/api/v1/geraete/ger-999").status == 404)

            // S26: PATCH eigenes Geraet; fremdes nur mit verwalten; leer 400
            let f = #"{"faehigkeiten": {"container": ["mkv"], "video": ["hevc", "h264"], "audio": ["eac3"]}}"#
            let p = try await json(u, "PATCH", "/api/v1/geraete/\(tv.id)", f, token: tvToken)
            #expect(p.status == 200)
            #expect(try lies(Geraet.self, p).faehigkeiten?.video == [.hevc, .h264])
            #expect(try await json(u, "PATCH", "/api/v1/geraete/\(tv.id)", "{}", token: tvToken).status == 400)
            #expect(try await json(u, "PATCH", "/api/v1/geraete/\(tv.id)", #"{"name": "Kino"}"#, token: fernToken).status == 403)
            let umbenannt = try await json(u, "PATCH", "/api/v1/geraete/\(tv.id)", #"{"name": "Kino"}"#, token: u.token)
            #expect(try lies(Geraet.self, umbenannt).name == "Kino" && (try lies(Geraet.self, umbenannt).faehigkeiten?.audio) == [.eac3])

            // S27: nicht verbunden -> sofort 409; ohne steuern 403
            let start = #"{"titel_id": "\#(titel)"}"#
            let nicht = try await json(u, "POST", "/api/v1/geraete/\(tv.id)/wiedergabe", start, token: fernToken)
            #expect(try nicht.status == 409 && (try lies(Fehler.self, nicht).code) == "geraet_nicht_erreichbar")
            #expect(try await json(u, "POST", "/api/v1/geraete/\(tv.id)/befehle", #"{"befehl": "pause"}"#, token: nurLesen).status == 403)

            // S28: Strom mit dem Geraete-Token -> verbunden, geraet.verbunden beim Beobachter
            // Unter Last (voller Lauf, CI) verband sich der Beobachter spaeter als das Geraet und verpasste
            // geraet.verbunden; deshalb auf seinen Kopf warten und ihm genug Laufzeit geben
            // Stroeme leben so lange wie der Test darf (Suite 8 min): auf GitHub-Runnern dauerte er 227 s, mit 90 s war
            // `beob` vor dem Warten auf geraet.getrennt schon zu (curl --max-time)
            let beob = try Strom(u, token: fernToken, sekunden: 480)
            #expect(await beob.warte { beob.verbunden })
            let geraetStrom = try Strom(u, token: tvToken, sekunden: 480)
            #expect(await beob.warte { beob.ereignisse.contains { $0.typ == "geraet.verbunden" && $0.daten["geraet_id"] as? String == tv.id } })
            #expect(try lies(Geraet.self, try await H.curl(u, "/api/v1/geraete/\(tv.id)")).verbunden)

            // S29: Start und Befehl kommen nur beim Geraet an
            let q = try await json(u, "POST", "/api/v1/geraete/\(tv.id)/wiedergabe", start, token: fernToken)
            #expect(q.status == 202)
            let quittung = try lies(BefehlQuittung.self, q)
            #expect(quittung.geraetId == tv.id && quittung.befehlId.hasPrefix("bef-"))
            #expect(await geraetStrom.warte { geraetStrom.ereignisse.contains { $0.daten["befehl_id"] as? String == quittung.befehlId } })
            let b = try #require(geraetStrom.ereignisse.first { $0.daten["befehl_id"] as? String == quittung.befehlId })
            let befehl = b.daten["befehl"] as? [String: Any]
            #expect(b.typ == "geraet.befehl" && b.id != nil && befehl?["befehl"] as? String == "starten")
            #expect(befehl?["titel_id"] as? String == titel && befehl?["position"] as? Double == 0)   // kein Fortschritt: von vorn
            let pause = try await json(u, "POST", "/api/v1/geraete/\(tv.id)/befehle", #"{"befehl": "pause"}"#, token: fernToken)
            #expect(pause.status == 202)
            let pq = try lies(BefehlQuittung.self, pause)
            #expect(await geraetStrom.warte { geraetStrom.ereignisse.contains { $0.daten["befehl_id"] as? String == pq.befehlId } })
            for falsch in [#"{"befehl": "gibtesnicht"}"#, #"{"befehl": "springen"}"#, #"{"befehl": "lautstaerke", "wert": 2}"#] {
                let a = try await json(u, "POST", "/api/v1/geraete/\(tv.id)/befehle", falsch, token: fernToken)
                #expect(try a.status == 400 && (try lies(Fehler.self, a).code) == "ungueltige_anfrage", "\(falsch)")
            }
            #expect(try await json(u, "POST", "/api/v1/geraete/\(tv.id)/wiedergabe", #"{"titel_id": "tit-999"}"#, token: fernToken).status == 404)
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(!beob.ereignisse.contains { $0.typ == "geraet.befehl" })

            // S30: Zustand nur mit dem eigenen Token, Ereignis und GET
            let zustand = #"{"status": "pausiert", "titel_id": "\#(titel)", "position": 12.5, "zeit": "2026-11-08T20:00:00Z"}"#
            #expect(try await json(u, "PUT", "/api/v1/geraete/\(tv.id)/zustand", zustand, token: fernToken).status == 403)
            #expect(try await json(u, "PUT", "/api/v1/geraete/\(tv.id)/zustand", zustand, token: tvToken).status == 204)
            #expect(await beob.warte { beob.ereignisse.contains { $0.typ == "wiedergabe.zustand" && $0.daten["geraet_id"] as? String == tv.id } })
            #expect(try lies(Geraet.self, try await H.curl(u, "/api/v1/geraete/\(tv.id)")).zustand?.position == 12.5)

            // S31/S33: Nachlieferung mit Filter; geraet.befehl nur fuer das Geraet
            // Frueher `curl --max-time 2` und dann lesen: unter Last (CI 28680, 29530) kam in 2 s nicht einmal der
            // Kopf, der Text war leer. Jetzt Strom im Hintergrund und auf das Ereignis warten. Der Server schreibt
            // die Nachlieferung in einem Block vor jedem neuen Ereignis (`abonnieren` unter der Sperre), in der
            // Reihenfolge der IDs; ist das letzte erwartete Ereignis da, ist alles davor auch da.
            let erste = try #require(beob.ereignisse.first { $0.id != nil }?.id)
            let nach = try Strom(u, token: u.token, pfad: "/api/v1/ereignisse?typen=wiedergabe.,geraet.", kopf: ["Last-Event-ID: \(erste)"], sekunden: 60)
            #expect(await nach.warte({ nach.text.contains("event: wiedergabe.zustand") }, sekunden: 30))
            let text = nach.text
            #expect(text.contains("event: wiedergabe.zustand") && !text.contains("geraet.befehl") && !text.contains("strom.luecke"))
            await nach.schliesse()
            let nachTv = try Strom(u, token: tvToken, pfad: "/api/v1/ereignisse?typen=geraet.befehl", kopf: ["Last-Event-ID: \(erste)"], sekunden: 60)
            #expect(await nachTv.warte({ nachTv.ereignisse.filter { $0.typ == "geraet.befehl" }.count >= 2 }, sekunden: 30))
            #expect(nachTv.text.components(separatedBy: "event: geraet.befehl").count == 3)
            await nachTv.schliesse()

            // Strom zu -> getrennt
            await geraetStrom.schliesse()
            #expect(await beob.warte { beob.ereignisse.contains { $0.typ == "geraet.getrennt" } })
            let getrennt = try lies(Geraet.self, try await H.curl(u, "/api/v1/geraete/\(tv.id)"))
            #expect(!getrennt.verbunden && getrennt.zuletztVerbunden != nil)

            // Entkoppeln: fremd 403, eigenes 204, Strom des Geraets endet, Token danach 401
            // CI 29622: der Strom lebte nur 10 s und das Warten auf `verbunden` ebenso; unter Last (Test 95 s)
            // kam der Kopf spaet, curl war schon beendet. Jetzt wie beim Beobachter: lange Laufzeit, erst auf den
            // Kopf warten, dann auf den Zustand. Das Ende nach dem Entkoppeln (unten) beweist so der Server, nicht
            // die Laufzeit von curl.
            let wieder = try Strom(u, token: tvToken, sekunden: 480)
            #expect(await wieder.warte({ wieder.verbunden }, sekunden: 30))
            #expect(await wieder.warte({ (try? lies(Geraet.self, try await H.curl(u, "/api/v1/geraete/\(tv.id)")).verbunden) == true }, sekunden: 30))
            #expect(try await H.curl(u, "/api/v1/geraete/\(tv.id)", ["-X", "DELETE"] + mit(fernToken), anmelden: false).status == 403)
            let weg = try await H.curl(u, "/api/v1/geraete/\(tv.id)", ["-X", "DELETE"] + mit(tvToken), anmelden: false)
            #expect(weg.status == 204)
            #expect(await wieder.warte({ !wieder.laeuft }, sekunden: 10))   // curl liefe 90 s: endet nur durch den Server
            #expect(try await H.curl(u, "/api/v1/ereignisse", mit(tvToken) + ["--max-time", "20"], anmelden: false).status == 401)   // 401 kommt sofort; 20 s nur gegen Last
            #expect(try await H.curl(u, "/api/v1/geraete/\(tv.id)").status == 404)
            #expect(try await H.curl(u, "/api/v1/geraete/\(fern.id)", ["-X", "DELETE"]).status == 204)   // mit verwalten
            await beob.schliesse()
            await wieder.schliesse()
        }
    }

    /// R6 (docs/offen.md 34): letztes Token weg -> Geraet bleibt `entkoppelt`, DELETE entfernt es.
    @Test func entkoppeltBleibtStehen() async throws {
        try await H.mitServer { u in
            let z = u.dienste.zugang
            let jetzt = Posix.jetzt
            let tel = try z.geraetAnlegen(name: "Telefon", art: "telefon", plattform: "ios", client: "", jetzt: jetzt)
            let (t1, g1, _) = try z.anlegenNachKopplung(name: "Telefon", geraet: tel.nummer, jetzt: jetzt)
            let (t2, _) = try z.anlegen(name: "Telefon 2", rechte: [.lesen], geraet: tel.nummer, jetzt: jetzt)
            let alt = try z.geraetAnlegen(name: "Alt", art: "tv", plattform: "tvos", client: "", jetzt: jetzt)
            _ = try z.anlegen(name: "Alt", rechte: [.lesen], geraet: alt.nummer, gueltigBis: jetzt - 10, jetzt: jetzt - 100)

            func status(_ id: String) async throws -> Geraet { try lies(Geraet.self, try await H.curl(u, "/api/v1/geraete/\(id)")) }
            let st = try await status(tel.id)
            #expect(st.status == .gekoppelt && st.steuerbar == true)
            // abgelaufen zaehlt wie widerrufen
            let sa = try await status(alt.id)
            #expect(sa.status == .entkoppelt && sa.steuerbar == false)

            // eines von zwei Tokens weg: noch gekoppelt; das letzte (eigenes) weg: entkoppelt
            #expect(try await H.curl(u, "/api/v1/tokens/\(t2.id)", ["-X", "DELETE"]).status == 204)
            #expect(try await status(tel.id).status == .gekoppelt)
            #expect(try await H.curl(u, "/api/v1/tokens/\(t1.id)", ["-X", "DELETE"] + mit(g1), anmelden: false).status == 204)
            let e = try await status(tel.id)
            #expect(e.status == .entkoppelt && e.name == "Telefon" && e.steuerbar == false)
            let liste = try lies(Liste<Geraet>.self, try await H.curl(u, "/api/v1/geraete"))
            #expect(liste.eintraege.map(\.id) == [tel.id, alt.id] && liste.eintraege.allSatisfy { $0.status == .entkoppelt })

            // erst DELETE entfernt
            #expect(try await H.curl(u, "/api/v1/geraete/\(tel.id)", ["-X", "DELETE"]).status == 204)
            #expect(try await H.curl(u, "/api/v1/geraete/\(tel.id)").status == 404)
            #expect(try lies(Liste<Geraet>.self, try await H.curl(u, "/api/v1/geraete")).eintraege.map(\.id) == [alt.id])
        }
    }

    /// `/dateien/{id}/versatz`: Ton- und Untertitel-Versatz, Grenzen, fehlende Felder, Ereignis.
    @Test func versatzJeFassung() async throws {
        try await H.mitServer { u in
            let z = u.dienste.zugang
            let tv = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: Posix.jetzt)
            let (_, tvToken, _) = try z.anlegenNachKopplung(name: "TV", geraet: tv.nummer, jetzt: Posix.jetzt)
            let titel = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel")).eintraege[0].id
            let fassungen = try JSONSerialization.jsonObject(with: Data(try await H.curl(u, "/api/v1/titel/\(titel)/fassungen").koerper)) as? [String: Any]
            let datei = try #require(((fassungen?["eintraege"] as? [[String: Any]])?.first)?["id"] as? String)
            let pfad = "/api/v1/dateien/\(datei)/versatz"

            // nie gesetzt: 0 und 0 ohne geaendert_am
            let std = try u.dienste.katalog.wirksamesProfil(nil).id
            #expect(try lies(Versatz.self, try await H.curl(u, pfad)) == Versatz(dateiId: datei, profilId: std))
            let strom = try Strom(u, token: u.token, pfad: "/api/v1/ereignisse?typen=versatz.")
            #expect(await strom.warte { strom.text.contains(":") || !strom.laeuft })
            let a = try await json(u, "PUT", pfad, #"{"ton_ms": -120, "untertitel_ms": 500}"#, token: tvToken)
            #expect(a.status == 200)
            let v = try lies(Versatz.self, a)
            #expect(v.tonMs == -120 && v.untertitelMs == 500 && v.geraetId == tv.id && v.geaendertAm != nil)
            // fehlendes Feld behaelt den Wert; gelesen wie gesetzt
            let b = try lies(Versatz.self, try await json(u, "PUT", pfad, #"{"untertitel_ms": 0}"#, token: u.token))
            #expect(b.tonMs == -120 && b.untertitelMs == 0 && b.geraetId == nil)
            #expect(try lies(Versatz.self, try await H.curl(u, pfad)) == b)
            #expect(await strom.warte { strom.ereignisse.filter { $0.typ == "versatz.geaendert" }.count == 2 })
            #expect(strom.ereignisse.first { $0.typ == "versatz.geaendert" }?.daten["ton_ms"] as? Int == -120)
            await strom.schliesse()
            // Grenzen: plus/minus 5000, ganze Zahlen
            #expect(try await json(u, "PUT", pfad, #"{"ton_ms": 5000, "untertitel_ms": -5000}"#, token: tvToken).status == 200)
            let zuViel = try await json(u, "PUT", pfad, #"{"ton_ms": 5001}"#, token: tvToken)
            let f = try lies(Fehler.self, zuViel)
            #expect(zuViel.status == 400 && f.detailCode == "feld_ungueltig" && f.detailWerte?["feld"] == .text("ton_ms"))
            #expect(f.detailWerte?["meldung_code"] == .text("bereich"))
            #expect(try await json(u, "PUT", pfad, #"{"untertitel_ms": 1.5}"#, token: tvToken).status == 400)
            #expect(try await json(u, "PUT", pfad, #"{"ton_ms": "10"}"#, token: tvToken).status == 400)
            #expect(try lies(Versatz.self, try await H.curl(u, pfad)).tonMs == 5000)
            // unbekannte Fassung
            #expect(try await H.curl(u, "/api/v1/dateien/dat-999/versatz").status == 404)
            #expect(try await json(u, "PUT", "/api/v1/dateien/dat-999/versatz", #"{"ton_ms": 1}"#, token: tvToken).status == 404)
            #expect(try await H.curl(u, pfad, anmelden: false).status == 401)
        }
    }

    /// Merkliste je Konto: zwei Geraete, gemerkt in GET /titel, Ereignis, Aufraeumen beim Entfernen.
    @Test func merklisteJeKonto() async throws {
        try await H.mitServer { u in
            let z = u.dienste.zugang
            let tv = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: Posix.jetzt)
            let (_, tvToken, _) = try z.anlegenNachKopplung(name: "TV", geraet: tv.nummer, jetzt: Posix.jetzt)
            let handy = try z.geraetAnlegen(name: "Handy", art: "telefon", plattform: "ios", client: "", jetzt: Posix.jetzt)
            let (_, handyToken, _) = try z.anlegenNachKopplung(name: "Handy", geraet: handy.nummer, jetzt: Posix.jetzt)
            // Listen gehoeren dem Profil: das Handy nutzt ein eigenes, das TV das Standardprofil
            guard case let .ok(kinder) = try u.dienste.katalog.profilAnlegen(ProfilAnlage(name: "Kinder"), jetzt: 1) else { Issue.record("Profil"); return }
            try z.profilWaehlen(geraet: handy.nummer, kinder.nummer)
            let std = try u.dienste.katalog.wirksamesProfil(nil)
            let alle = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel")).eintraege
            let titel = alle[0].id
            let pfad = "/api/v1/listen/merkliste/\(titel)"
            let strom = try Strom(u, token: tvToken)

            #expect(try await H.curl(u, pfad, mit(tvToken), anmelden: false).status == 404)
            let a = try await json(u, "PUT", pfad, "", token: tvToken)
            #expect(a.status == 201)
            let e = try lies(ListenEintrag.self, a)
            #expect(e.titelId == titel && e.liste == "merkliste")
            let b = try await json(u, "PUT", pfad, "", token: tvToken)
            let b2 = try lies(ListenEintrag.self, b)
            #expect(b.status == 200 && b2.hinzugefuegtAm == e.hinzugefuegtAm)
            #expect(try await H.curl(u, pfad, mit(tvToken), anmelden: false).status == 200)
            // anderes Profil: eigene Liste
            let fremd = try await H.curl(u, pfad, mit(handyToken), anmelden: false)
            let fremdFehler = try lies(Fehler.self, fremd)
            #expect(fremd.status == 404 && fremdFehler.detailCode == "nicht_auf_liste")
            let mitTV = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel", mit(tvToken), anmelden: false)).eintraege
            #expect(mitTV.first { $0.id == titel }?.gemerkt == true && mitTV.filter { $0.gemerkt == true }.count == 1)
            #expect(try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel", mit(handyToken), anmelden: false)).eintraege.allSatisfy { $0.gemerkt == false })
            // Detailansicht: gemerkt je Profil, der ETag unterscheidet die Profile
            #expect(try lies(Titel.self, try await H.curl(u, "/api/v1/titel/\(titel)", mit(tvToken), anmelden: false)).gemerkt == true)
            #expect(try lies(Titel.self, try await H.curl(u, "/api/v1/titel/\(titel)", mit(handyToken), anmelden: false)).gemerkt == false)
            let liste = try lies(Liste<ListenEintrag>.self, try await H.curl(u, "/api/v1/listen/merkliste", mit(tvToken), anmelden: false))
            #expect(liste.eintraege.map(\.titelId) == [titel] && liste.eintraege.first?.titel?.gemerkt == true)
            #expect(try lies(Liste<ListenEintrag>.self, try await H.curl(u, "/api/v1/listen/merkliste", mit(handyToken), anmelden: false)).eintraege.isEmpty)
            // Ereignis mit Konto
            #expect(await strom.warte { strom.ereignisse.contains { $0.typ == "liste.geaendert" && $0.daten["konto"] as? String == std.id && $0.daten["enthalten"] as? Bool == true } })
            #expect(strom.ereignisse.filter { $0.typ == "liste.geaendert" }.count == 1)   // zweites PUT ohne Ereignis
            // Fehlerfaelle
            let unbekannt = try await H.curl(u, "/api/v1/listen/favoriten", mit(tvToken), anmelden: false)
            let unbekanntFehler = try lies(Fehler.self, unbekannt)
            #expect(unbekannt.status == 404 && unbekanntFehler.detailCode == "liste_unbekannt")
            #expect(try await json(u, "PUT", "/api/v1/listen/merkliste/tit-999", "", token: tvToken).status == 404)
            let (_, nurLesen) = try z.anlegen(name: "Lesen", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await json(u, "PUT", pfad, "", token: nurLesen).status == 403)
            #expect(try await H.curl(u, "/api/v1/listen/merkliste", mit(nurLesen), anmelden: false).status == 200)
            // entfernen: 204, auch doppelt, mit Ereignis
            #expect(try await H.curl(u, pfad, ["-X", "DELETE"] + mit(tvToken), anmelden: false).status == 204)
            #expect(try await H.curl(u, pfad, ["-X", "DELETE"] + mit(tvToken), anmelden: false).status == 204)
            #expect(await strom.warte { strom.ereignisse.contains { $0.typ == "liste.geaendert" && $0.daten["enthalten"] as? Bool == false } })
            await strom.schliesse()
            // Geraet entfernen laesst die Liste des Profils stehen; Profil loeschen raeumt sie ab
            #expect(try await json(u, "PUT", "/api/v1/listen/merkliste/\(alle[1].id)", "", token: handyToken).status == 201)
            #expect(try u.dienste.katalog.listenTitel("merkliste", konto: kinder.id).count == 1)
            #expect(try await H.curl(u, "/api/v1/geraete/\(handy.id)", ["-X", "DELETE"] + mit(u.token), anmelden: false).status == 204)
            #expect(try u.dienste.katalog.listenTitel("merkliste", konto: kinder.id).count == 1)
            #expect(try await H.curl(u, "/api/v1/profile/\(kinder.id)", ["-X", "DELETE"] + mit(u.token), anmelden: false).status == 204)
            #expect(try u.dienste.katalog.listenTitel("merkliste", konto: kinder.id).isEmpty)
            // Start: Profile, die es nicht gibt, fallen weg
            _ = try u.dienste.katalog.listeAufnehmen("merkliste", konto: "pro-9999", titel: 1, jetzt: 1)
            #expect(try u.dienste.katalog.listenBehalten(konten: [std.id]) == 1)
        }
    }

    @Test func fortschrittUndPruefliste() async throws {
        try await H.mitServer { u in
            let z = u.dienste.zugang
            let tv = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: Posix.jetzt)
            let (_, tvToken, _) = try z.anlegenNachKopplung(name: "TV", geraet: tv.nummer, jetzt: Posix.jetzt)
            let alle = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel")).eintraege
            let titel = alle[0].id
            let pfad = "/api/v1/fortschritt/\(titel)"

            #expect(try await H.curl(u, pfad).status == 404)
            let a = try await json(u, "PUT", pfad, #"{"position": 100, "dauer": 1000, "geaendert_am": "2026-11-08T20:00:00Z"}"#, token: tvToken)
            #expect(a.status == 200)
            let f = try lies(Fortschritt.self, a)
            #expect(f.position == 100 && !f.gesehen && f.geraetId == tv.id && f.titelId == titel)
            // aelter: 409 mit dem gueltigen Stand
            let alt = try await json(u, "PUT", pfad, #"{"position": 5, "geaendert_am": "2026-11-08T19:00:00Z"}"#, token: tvToken)
            #expect(alt.status == 409)
            let fe = try lies(Fehler.self, alt)
            #expect(fe.code == "fortschritt_veraltet" && fe.aktuell?["position"]?.zahl == 100)
            // 92 %: gesehen
            let g = try lies(Fortschritt.self, try await json(u, "PUT", pfad, #"{"position": 930, "dauer": 1000, "geaendert_am": "2026-11-08T21:00:00Z"}"#, token: u.token))
            #expect(g.gesehen && g.geraetId == nil)
            #expect(try await json(u, "PUT", pfad, #"{"position": -1, "geaendert_am": "2026-11-08T21:00:00Z"}"#, token: tvToken).status == 400)
            #expect(try await json(u, "PUT", "/api/v1/fortschritt/tit-999", #"{"position": 1, "geaendert_am": "2026-11-08T21:00:00Z"}"#, token: tvToken).status == 404)
            let liste = try lies(Liste<Fortschritt>.self, try await H.curl(u, "/api/v1/fortschritt?gesehen=true"))
            #expect(liste.eintraege.map(\.titelId) == [titel])
            #expect(try lies(Liste<Fortschritt>.self, try await H.curl(u, "/api/v1/fortschritt?gesehen=false")).eintraege.isEmpty)

            // Start ohne position: ab gespeichertem Stand
            let strom = try Strom(u, token: tvToken)
            #expect(await strom.warte { (try? lies(Geraet.self, try await H.curl(u, "/api/v1/geraete/\(tv.id)")).verbunden) == true })
            #expect(try await json(u, "POST", "/api/v1/geraete/\(tv.id)/wiedergabe", #"{"titel_id": "\#(titel)"}"#, token: u.token).status == 202)
            #expect(await strom.warte { strom.ereignisse.contains { ($0.daten["befehl"] as? [String: Any])?["position"] as? Double == 930 } })
            await strom.schliesse()

            #expect(try await H.curl(u, pfad, ["-X", "DELETE"] + mit(tvToken), anmelden: false).status == 204)
            #expect(try await H.curl(u, pfad).status == 404)

            // Pruefliste: alle Titel sind offen (nur Dateiname), Seiten ohne Doppelte
            let p = try lies(Pruefliste.self, try await H.curl(u, "/api/v1/pruefen"))
            #expect(p.gesamt == alle.count && p.eintraege.allSatisfy { $0.titel.status == .offen && !$0.grund.isEmpty })
            #expect(p.jeStatus?.offen == alle.count && p.jeStatus?.vorschlag == 0)
            var ids: [String] = [], nach: String?
            repeat {
                let s = try lies(Pruefliste.self, try await H.curl(u, "/api/v1/pruefen?limit=1" + (nach.map { "&nach=\($0)" } ?? "")))
                ids += s.eintraege.map(\.titel.id)
                nach = s.weiter
            } while nach != nil
            #expect(ids == p.eintraege.map(\.titel.id))
            #expect(try lies(Pruefliste.self, try await H.curl(u, "/api/v1/pruefen?status=vorschlag")).eintraege.isEmpty)
            #expect(try await H.curl(u, "/api/v1/pruefen?status=bestaetigt").status == 400)
            // Nachtrag d: nur bestimmte Titel
            let zwei = Array(p.eintraege.prefix(2).map(\.titel.id))
            let nur = try lies(Pruefliste.self, try await H.curl(u, "/api/v1/pruefen?" + zwei.map { "titel=\($0)" }.joined(separator: "&")))
            #expect(nur.eintraege.map(\.titel.id) == zwei && nur.gesamt == zwei.count)
            #expect(try lies(Pruefliste.self, try await H.curl(u, "/api/v1/pruefen?titel=tit-999")).eintraege.isEmpty)
            // Nachtrag c: GET /ich
            let ich = try lies(Ich.self, try await H.curl(u, "/api/v1/ich", mit(tvToken), anmelden: false))
            #expect(ich.geraetId == tv.id && ich.rechte.contains(.abspielen) && !ich.rechte.contains(.verwalten) && ich.tokenId.hasPrefix("tok-"))
            #expect(try await H.curl(u, "/api/v1/ich", anmelden: false).status == 401)

            // Aushandeln (P1): Container mkv reicht fuer die Testdateien ohne lesbaren Kopf
            let fk = #"{"container": ["mkv", "m2ts"], "video": ["hevc"], "audio": ["eac3"]}"#
            let an = try await json(u, "POST", "/api/v1/wiedergabe/aushandeln", #"{"titel_id": "\#(titel)", "faehigkeiten": \#(fk)}"#, token: tvToken)
            #expect(an.status == 200)
            let antwort = try lies(AushandelnAntwort.self, an)
            #expect(antwort.titelId == titel && antwort.angebote.count + antwort.abgelehnt.count >= 1)
            // Kurzlebiger Zugang in der URL: ohne Kopfzeile abspielbar, nur fuer diese Datei
            let o = try #require(antwort.angebote.first)
            #expect(o.url.hasPrefix("/api/v1/dateien/\(o.dateiId)/stream?zugang=z1_"))
            #expect(try await H.curl(u, o.url, ["-r", "0-9"], anmelden: false).status == 206)
            let mz = String(o.url.split(separator: "=").last!)
            #expect(try await H.curl(u, "/api/v1/dateien/dat-99999/stream?zugang=\(mz)", anmelden: false).status == 401)
            #expect(try await H.curl(u, "/api/v1/dateien/\(o.dateiId)/stream?zugang=\(mz.dropLast())x", anmelden: false).status == 401)
            #expect(try await H.curl(u, "/api/v1/titel?zugang=\(mz)", anmelden: false).status == 401)
            // Regeln aus protokoll-3: unlesbar heisst 400
            #expect(try await json(u, "POST", "/api/v1/wiedergabe/aushandeln",
                             #"{"titel_id": "\#(titel)", "faehigkeiten": {"container": ["mkv"], "video": [], "audio": [], "regeln": [{"nur": {}}]}}"#,
                             token: tvToken).status == 400)
            #expect(try await json(u, "POST", "/api/v1/wiedergabe/aushandeln", #"{"titel_id": "tit-999", "faehigkeiten": \#(fk)}"#, token: tvToken).status == 404)
            #expect(try await json(u, "POST", "/api/v1/wiedergabe/aushandeln", #"{"titel_id": "\#(titel)"}"#, token: tvToken).status == 400)
        }
    }
}

/// `profil.geaendert` (hier wegen des Ereignisstroms).
@Suite("Profile: Ereignis") struct ProfilEreignisTests {
    @Test func ereignisBeimAnlegen() async throws {
        try await H.mitServer { u in
            // Unter Last (voller Lauf, 86 s) reichten 15 s fuer curl und 10 s Warten nicht
            let strom = try Strom(u, token: u.token, pfad: "/api/v1/ereignisse?typen=profil.", sekunden: 90)
            #expect(await strom.warte({ (strom.verbunden && strom.text.contains(":")) || !strom.laeuft }, sekunden: 40))
            let p = try lies(Profil.self, try await json(u, "POST", "/api/v1/profile", #"{"name": "Oma"}"#, token: u.token))
            #expect(await strom.warte({ strom.ereignisse.contains { $0.typ == "profil.geaendert" && $0.daten["profil_id"] as? String == p.id && $0.daten["art"] as? String == "angelegt" } }, sekunden: 40))
            await strom.schliesse()
        }
    }
}
