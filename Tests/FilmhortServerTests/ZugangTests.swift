import Foundation
import Logging
import Testing
import FilmhortProtokoll
@testable import filmhort_server

/// Sammelt Log-Meldungen, damit Tests den Kopplungscode aus dem Log lesen koennen (wie ein Mensch).
final class Mitschrift: @unchecked Sendable {
    private let sperre = NSLock()
    private var zeilen: [String] = []
    func neu(_ z: String) { sperre.lock(); zeilen.append(z); sperre.unlock() }
    var alle: [String] { sperre.lock(); defer { sperre.unlock() }; return zeilen }
}

struct MitschriftHandler: LogHandler {
    let mitschrift: Mitschrift
    var logLevel: Logger.Level = .info
    var metadata: Logger.Metadata = [:]
    var metadataProvider: Logger.MetadataProvider?
    subscript(metadataKey k: String) -> Logger.Metadata.Value? {
        get { metadata[k] }
        set { metadata[k] = newValue }
    }
    func log(event: LogEvent) { mitschrift.neu("\(event.level): \(event.message)") }
}

@Suite("Zugang: Tokens, Kopplung, Zeitformat", .timeLimit(.minutes(3)))
struct ZugangTests {
    /// Abgleich Zeile 18 / P10: nach dem Loeschen der hoechsten Zeile keine ID zweimal, auch in
    /// Datenbanken, die noch ohne AUTOINCREMENT angelegt wurden.
    @Test func idsNichtNeuVergeben() async throws {
        try await mitTempVerzeichnis { v in
            let pfad = v + "/zugang.sqlite"
            do {
                // alte Form wie vor Schema mit AUTOINCREMENT, mit einem Token tok-1 und tok-2 (geloescht)
                let db = try Datenbank(pfad: pfad)
                try db.mitSperre {
                    try db.ausfuehren("""
                        CREATE TABLE geraet (id INTEGER PRIMARY KEY, name TEXT NOT NULL, art TEXT NOT NULL, plattform TEXT NOT NULL,
                            client TEXT NOT NULL DEFAULT '', angelegt INTEGER NOT NULL);
                        CREATE TABLE token (id INTEGER PRIMARY KEY, name TEXT NOT NULL, geraet INTEGER REFERENCES geraet(id),
                            rechte TEXT NOT NULL, hash TEXT NOT NULL UNIQUE, angelegt INTEGER NOT NULL, zuletzt_benutzt INTEGER, gueltig_bis INTEGER);
                        INSERT INTO token VALUES (1, 'alt', NULL, 'lesen', 'h1', 1, NULL, NULL);
                        INSERT INTO token VALUES (2, 'weg', NULL, 'lesen', 'h2', 1, NULL, NULL);
                        DELETE FROM token WHERE id = 2;
                        """)
                }
            }
            let z = try Zugang(pfad: pfad)
            #expect(try z.tokens().map(\.id) == ["tok-1"])
            let (a, _) = try z.anlegen(name: "neu", rechte: [.lesen], jetzt: 1)
            #expect(a.id == "tok-2")   // die 2 war vor dem Umbau schon frei; das laesst sich nicht nachholen
            try z.widerrufen(nummer: a.nummer)
            let (b, _) = try z.anlegen(name: "danach", rechte: [.lesen], jetzt: 1)
            #expect(b.id == "tok-3")
            let g = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: 1)
            #expect(g.id == "ger-1")
            // zweites Oeffnen: schon umgebaut, nichts passiert
            let z2 = try Zugang(pfad: pfad)
            #expect(try z2.tokens().map(\.id) == ["tok-1", "tok-3"])
        }
    }

    /// Lauf 63 am Pi: `zugang.sqlite-wal` 10,7 MB neben 36 KB Datenbank, weil `pruefen` schrieb, waehrend seine
    /// Abfrage noch offen war (kein automatischer Checkpoint). Nach 2500 Schreibvorgaengen muss das WAL bei rund 1000
    /// Seiten (der Schwelle von SQLite) stehen bleiben, und die Datenbank selbst muss den Stand tragen.
    @Test func walWaechstNichtOhneEnde() async throws {
        try await mitTempVerzeichnis { v in
            let pfad = v + "/zugang.sqlite"
            let z = try Zugang(pfad: pfad)
            let (_, geheimnis) = try z.anlegen(name: "Umwandler", rechte: [.lesen], jetzt: 1000)
            for i in 1...2500 { #expect(try z.pruefen(geheimnis, jetzt: 1000 + Int64(i) * (Zugang.benutztSichern + 1)) != nil) }
            let wal = (try FileManager.default.attributesOfItem(atPath: pfad + "-wal")[.size] as? Int) ?? 0
            #expect(wal > 0 && wal < 1300 * 4200, "WAL \(wal) Bytes nach 2500 Schreibvorgaengen")
            // der stuendliche Checkpoint des Servers uebernimmt den Rest
            let c = try #require(z.db.walUebernehmen())
            #expect(c.saetze == c.uebernommen)
            #expect(try z.token(nummer: 1)?.zuletztBenutzt == 1000 + 2500 * (Zugang.benutztSichern + 1))
        }
    }

    @Test func tokensInSQLite() async throws {
        try await mitTempVerzeichnis { v in
            let z = try Zugang(pfad: v + "/zugang.sqlite")
            #expect(z.serverId.hasPrefix("srv-") && z.serverId.count == 16)
            let (t, geheimnis) = try z.anlegen(name: "Skript", rechte: [.verwalten, .lesen, .lesen], jetzt: 1000)
            #expect(t.id == "tok-1" && t.rechte == [.lesen, .verwalten])
            #expect(geheimnis.hasPrefix("mh1_") && geheimnis.count == 4 + 43 && !geheimnis.contains("+") && !geheimnis.contains("/"))
            #expect(try z.pruefen(geheimnis, jetzt: 1000)?.nummer == 1)
            #expect(try z.pruefen(geheimnis + "x", jetzt: 1000) == nil)
            #expect(try z.pruefen("Bearer", jetzt: 1000) == nil)

            // zuletzt_benutzt nur grob (nicht bei jedem Block-Abruf schreiben)
            #expect(try z.token(nummer: 1)?.zuletztBenutzt == 1000)
            _ = try z.pruefen(geheimnis, jetzt: 1030)
            #expect(try z.token(nummer: 1)?.zuletztBenutzt == 1000)
            _ = try z.pruefen(geheimnis, jetzt: 1061)
            #expect(try z.token(nummer: 1)?.zuletztBenutzt == 1061)

            let (b, kurz) = try z.anlegen(name: "Befristet", rechte: [.lesen], gueltigBis: 2000, jetzt: 1000)
            #expect(try z.pruefen(kurz, jetzt: 1999) != nil)
            #expect(try z.pruefen(kurz, jetzt: 2000) == nil)
            #expect(try z.tokens().map(\.id) == ["tok-1", b.id])

            // Nur der Hash liegt in der Datei, das Geheimnis nicht.
            let roh = try Data(contentsOf: URL(fileURLWithPath: v + "/zugang.sqlite"))
                + ((try? Data(contentsOf: URL(fileURLWithPath: v + "/zugang.sqlite-wal"))) ?? Data())
            #expect(roh.range(of: Data(geheimnis.utf8)) == nil)
            #expect(roh.range(of: Data(Zugang.hash(geheimnis).utf8)) != nil)

            #expect(try z.widerrufen(nummer: 1))
            #expect(try !z.widerrufen(nummer: 1))
            #expect(try z.pruefen(geheimnis, jetzt: 1100) == nil)

            // Server-ID bleibt ueber Neustarts
            let wieder = try Zugang(pfad: v + "/zugang.sqlite")
            #expect(wieder.serverId == z.serverId)
        }
    }

    /// Erstkopplung = Einrichtung: nur solange es kein gueltiges Token mit `verwalten` gibt, bekommt die Kopplung `verwalten`.
    @Test func erstkopplungBekommtVerwalten() async throws {
        try await mitTempVerzeichnis { v in
            let z = try Zugang(pfad: v + "/zugang.sqlite")
            let g = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: 1)
            let (erst, _, istErst) = try z.anlegenNachKopplung(name: "TV", geraet: g.nummer, jetzt: 1)
            #expect(istErst && erst.rechte == [.lesen, .abspielen, .steuern, .verwalten])
            let (zweit, _, istZweit) = try z.anlegenNachKopplung(name: "TV", geraet: g.nummer, jetzt: 2)
            #expect(!istZweit && zweit.rechte == [.lesen, .abspielen, .steuern])
            // Ist das einzige Token mit `verwalten` widerrufen, ist der Server wieder offen (das zweite hat kein `verwalten`).
            try z.widerrufen(nummer: erst.nummer)
            #expect(try !z.eingerichtet(jetzt: 3))
            #expect(try z.anlegenNachKopplung(name: "TV", geraet: g.nummer, jetzt: 3).erstkopplung)
            #expect(try !z.anlegenNachKopplung(name: "TV", geraet: g.nummer, jetzt: 4).erstkopplung)
        }
        try await mitTempVerzeichnis { v in
            // Token am Rechner zuerst: die Kopplung danach ist keine Einrichtung.
            let z = try Zugang(pfad: v + "/zugang.sqlite")
            _ = try z.anlegen(name: "Admin", rechte: [.verwalten], jetzt: 1)
            let g = try z.geraetAnlegen(name: "TV", art: "tv", plattform: "tvos", client: "", jetzt: 1)
            #expect(try z.anlegenNachKopplung(name: "TV", geraet: g.nummer, jetzt: 2).0.rechte == [.lesen, .abspielen, .steuern])
        }
    }

    @Test func kopplungAblaufUndFehlversuche() throws {
        let k = Kopplungen(gueltigkeit: 300, hoechstensWartend: 2, hoechstensVersuche: 3)
        let a = try #require(try k.anfragen(geraetName: "TV", geraetArt: "tv", plattform: "tvos", client: "", jetzt: 0))
        #expect(a.code.count == 6 && a.code.allSatisfy(\.isNumber) && a.gueltigBis == 300 && a.id.hasPrefix("pair-"))
        let falsch = a.code == "000000" ? "000001" : "000000"
        #expect(k.bestaetigen(a.id, code: falsch, jetzt: 10) == .falsch(uebrig: 2))
        #expect(k.bestaetigen(a.id, code: falsch, jetzt: 11) == .falsch(uebrig: 1))
        #expect(k.bestaetigen(a.id, code: falsch, jetzt: 12) == .beendet(.verworfen))
        #expect(k.bestaetigen(a.id, code: a.code, jetzt: 13) == .beendet(.verworfen))

        let b = try #require(try k.anfragen(geraetName: "TV", geraetArt: "tv", plattform: "tvos", client: "", jetzt: 0))
        let c = try #require(try k.anfragen(geraetName: "TV", geraetArt: "tv", plattform: "tvos", client: "", jetzt: 0))
        #expect(try k.anfragen(geraetName: "TV", geraetArt: "tv", plattform: "tvos", client: "", jetzt: 0) == nil)  // 2 warten
        guard case let .richtig(v) = k.bestaetigen(b.id, code: b.code, jetzt: 299) else { Issue.record("b"); return }
        #expect(v.status == .gekoppelt)
        #expect(k.bestaetigen(b.id, code: b.code, jetzt: 299) == .beendet(.gekoppelt))   // nur einmal
        #expect(k.vorgang(c.id, jetzt: 300)?.status == .abgelaufen)
        #expect(k.bestaetigen(c.id, code: c.code, jetzt: 300) == .beendet(.abgelaufen))
        #expect(k.bestaetigen("pair-gibtsnicht", code: "123456", jetzt: 300) == .unbekannt)
        #expect(k.vorgang(c.id, jetzt: 300 + 3600) == nil)   // spaeter vergessen
    }

    /// Ein Geraet allein belegt nicht alle Plaetze (Server-Sitzung 51, boese_anfragen.py: 8 Anfragen einer Adresse
    /// sperrten das Koppeln fuer alle 5 Minuten): je Adresse warten hoechstens 3, eine weitere verdraengt die aelteste
    /// derselben Adresse; andere Adressen behalten ihre Plaetze.
    @Test func kopplungJeAdresseBegrenzt() throws {
        let k = Kopplungen(gueltigkeit: 300, hoechstensWartend: 8, hoechstensVersuche: 3)
        func neu(_ q: String?, _ t: Int64) throws -> Kopplungen.Vorgang? {
            try k.anfragen(geraetName: "TV", geraetArt: "tv", plattform: "tvos", client: "", quelle: q, jetzt: t)
        }
        let fremd = try (0..<20).map { try #require(try neu("10.0.0.66", Int64($0))) }
        #expect(k.wartend(jetzt: 20).map(\.id) == fremd.suffix(3).reversed().map(\.id))
        #expect(k.vorgang(fremd[0].id, jetzt: 20)?.status == .verworfen)
        #expect(k.bestaetigen(fremd[0].id, code: fremd[0].code, jetzt: 20) == .beendet(.verworfen))
        // Andere Geraete koppeln weiter, auch mehrere
        let tv = try #require(try neu("10.0.0.5", 21))
        let telefon = try #require(try neu("10.0.0.6", 22))
        #expect(try neu("10.0.0.66", 23) != nil)
        #expect(k.wartend(jetzt: 23).count == 5)
        guard case .richtig = k.bestaetigen(tv.id, code: tv.code, jetzt: 30) else { Issue.record("tv"); return }
        #expect(k.vorgang(telefon.id, jetzt: 30)?.status == .wartet)
        // Ohne Adresse (Aufrufer ohne Gegenstelle) gilt nur die Gesamtgrenze
        for t in 0..<4 { #expect(try neu(nil, 40 + Int64(t)) != nil) }
        #expect(try neu(nil, 50) == nil)   // 8 warten: 3 + 1 + 4
    }

    @Test func zufallscodeGleichverteilt() throws {
        var ziffern = [Int](repeating: 0, count: 10)
        for _ in 0..<2000 { for z in try Kopplungen.zufallscode() { ziffern[Int(String(z))!] += 1 } }
        #expect(ziffern.allSatisfy { $0 > 1000 && $0 < 1400 }, "\(ziffern)")
        #expect(Kopplungen.gleich("123456", "123456") && !Kopplungen.gleich("123456", "123457") && !Kopplungen.gleich("1", "12"))
    }

    @Test func rfc3339() {
        #expect(Zeitformat.ausISO("1970-01-01T00:00:00Z") == 0)
        #expect(Zeitformat.ausISO("2026-11-08T15:00:00Z") == 1_794_150_000)
        #expect(Zeitformat.ausISO(Zeitformat.iso(1_794_150_000)) == 1_794_150_000)
        #expect(Zeitformat.ausISO("2026-11-08T16:00:00+01:00") == 1_794_150_000)
        #expect(Zeitformat.ausISO("2026-11-08T14:30:00.123-00:30") == 1_794_150_000)
        #expect(Zeitformat.ausISO("2000-02-29T00:00:00Z") == 951_782_400)
        #expect(Zeitformat.ausISO("2026-11-08 15:00:00Z") == nil)
        #expect(Zeitformat.ausISO("2026-11-08T15:00:00") == nil)
        #expect(Zeitformat.ausISO("2026-13-08T15:00:00Z") == nil)
        #expect(Zeitformat.ausISO("2026-11-08T15:00:00Zx") == nil)
        #expect(Zeitformat.ausISO("morgen") == nil)
    }

    @Test func rechteUndBearer() {
        #expect(Recht.liste("verwalten, lesen,lesen") == [.lesen, .verwalten])
        #expect(Recht.liste("lesen,alles") == nil)
        #expect(Zugang.nummer("tok-12", praefix: "tok-") == 12)
        #expect(Zugang.nummer("tok-0", praefix: "tok-") == nil)
        #expect(Zugang.nummer("tok-+1", praefix: "tok-") == nil)
        #expect(Zugang.nummer("12", praefix: "tok-") == nil)
        var h = HTTPHeadersFuerTest.mit("Authorization", "Bearer mh1_abc")
        #expect(AnfrageHandler.bearer(h) == "mh1_abc")
        h = HTTPHeadersFuerTest.mit("authorization", "  bearer   mh1_abc ")
        #expect(AnfrageHandler.bearer(h) == "mh1_abc")
        #expect(AnfrageHandler.bearer(HTTPHeadersFuerTest.mit("Authorization", "Basic eDp5")) == nil)
        #expect(AnfrageHandler.bearer(HTTPHeadersFuerTest.mit("Authorization", "Bearer ")) == nil)
    }
}

import NIOHTTP1
enum HTTPHeadersFuerTest {
    static func mit(_ n: String, _ w: String) -> HTTPHeaders { HTTPHeaders([(n, w)]) }
}

/// Kopplung und Tokens ueber HTTPS wie ein fremder Client.
@Suite("Kopplung und Tokens Ende zu Ende", .serialized, .timeLimit(.minutes(3)))
struct KopplungHTTPTests {
    typealias H = HTTPTests

    static func post(_ u: H.Umgebung, _ pfad: String, _ json: String, token: String? = nil) async throws -> H.Antwort {
        var a = ["-X", "POST", "-H", "content-type: application/json", "--data-binary", json]
        if let token { a += ["-H", "Authorization: Bearer \(token)"] }
        return try await H.curl(u, pfad, a, anmelden: false)
    }

    static func code(_ u: H.Umgebung, _ id: String) throws -> String {
        let zeile = try #require(u.mitschrift.alle.last { $0.contains("Kopplung \(id)") && $0.contains("Code ") })
        let nach = try #require(zeile.range(of: "Code "))
        return String(zeile[nach.upperBound...].prefix(6))
    }

    @Test func anmeldungNoetig() async throws {
        try await H.mitServer { u in
            let stream = "/api/v1/dateien/\(u.ids["klein.mkv"]!)/stream"
            for pfad in ["/api/v1/titel", stream, "/api/v1/tokens"] {
                let r = try await H.curl(u, pfad, anmelden: false)
                #expect(r.status == 401 && r.kopf["www-authenticate"] == "Bearer", "\(pfad)")
                #expect(try H.decoder.decode(Fehler.self, from: Data(r.koerper)).code == "nicht_angemeldet")
            }
            #expect(try await H.curl(u, stream, ["-H", "Authorization: Bearer mh1_falsch"], anmelden: false).status == 401)
            #expect(try await H.curl(u, stream, ["-H", "Authorization: Basic eDp5"], anmelden: false).status == 401)
            // HEAD ohne Token: 401 ohne Koerper
            #expect(try await H.curl(u, stream, ["-I"], anmelden: false).status == 401)

            // Nur `lesen`: Liste ja, Stream nein
            let (_, lesen) = try u.dienste.zugang.anlegen(name: "Nur lesen", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await H.curl(u, "/api/v1/titel", ["-H", "Authorization: Bearer \(lesen)"], anmelden: false).status == 200)
            let r = try await H.curl(u, stream, ["-H", "Authorization: Bearer \(lesen)"], anmelden: false)
            #expect(r.status == 403)
            let p = try H.decoder.decode(Fehler.self, from: Data(r.koerper))
            #expect(p.code == "recht_fehlt" && p.detail == "Fuer diese Aktion ist das Recht 'abspielen' noetig.")
            #expect(try await H.curl(u, "/api/v1/tokens", ["-H", "Authorization: Bearer \(lesen)"], anmelden: false).status == 403)
        }
    }

    @Test func koppelnUndAbspielen() async throws {
        try await H.mitServer { u in
            let anfrage = #"{"geraet_name": "Wohnzimmer", "geraet_art": "tv", "plattform": "tvos", "client": {"name": "Test-Client", "version": "1.0"}, "unbekannt": 1}"#
            let r = try await Self.post(u, "/api/v1/pairing", anfrage)
            #expect(r.status == 201)
            let v = try H.decoder.decode(PairingVorgang.self, from: Data(r.koerper))
            #expect(v.status == "wartet" && v.codeLaenge == 6 && v.geraetName == "Wohnzimmer")
            #expect(v.fingerabdruck == u.dienste.fingerabdruck && r.kopf["location"] == "/api/v1/pairing/\(v.id)")
            #expect(!String(decoding: r.koerper, as: UTF8.self).contains("code\":"))   // Code nie in der Antwort

            let code = try Self.code(u, v.id)
            #expect(u.mitschrift.alle.contains { $0.hasPrefix("notice:") && $0.contains("Wohnzimmer") && $0.contains("Test-Client 1.0") })
            let falsch = code == "000000" ? "000001" : "000000"
            let f = try await Self.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"code": "\#(falsch)"}"#)
            #expect(try f.status == 400 && (try H.decoder.decode(Fehler.self, from: Data(f.koerper)).code) == "code_falsch")
            #expect(try await Self.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"code": "12345"}"#).status == 400)
            #expect(try await Self.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"kode": "123456"}"#).status == 400)
            #expect(try await Self.post(u, "/api/v1/pairing/pair-unbekannt/bestaetigen", #"{"code": "123456"}"#).status == 404)

            let ok = try await Self.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"code": "\#(code)"}"#)
            #expect(ok.status == 200)
            let e = try H.decoder.decode(PairingErgebnis.self, from: Data(ok.koerper))
            #expect(e.rechte == [.lesen, .abspielen, .steuern] && e.geraetId.hasPrefix("ger-") && e.tokenId.hasPrefix("tok-"))
            #expect(e.token.hasPrefix("mh1_") && e.fingerabdruck == u.dienste.fingerabdruck)
            #expect(!u.mitschrift.alle.contains { $0.contains(e.token) })   // Geheimnis nie im Log

            // Zweites Mal: vorbei
            let wieder = try await Self.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"code": "\#(code)"}"#)
            #expect(try wieder.status == 410 && (try H.decoder.decode(Fehler.self, from: Data(wieder.koerper)).code) == "pairing_abgelaufen")
            let stand = try await H.curl(u, "/api/v1/pairing/\(v.id)", anmelden: false)
            #expect(try stand.status == 200 && (try H.decoder.decode(PairingVorgang.self, from: Data(stand.koerper)).status) == "gekoppelt")

            // Mit dem neuen Token abspielen, aber keine Tokens verwalten
            let mit = ["-H", "Authorization: Bearer \(e.token)"]
            let s = try await H.curl(u, "/api/v1/dateien/\(u.ids["klein.mkv"]!)/stream", mit + ["-r", "0-9"], anmelden: false)
            #expect(s.status == 206 && s.koerper == Array(0..<10))
            #expect(try await H.curl(u, "/api/v1/tokens", mit, anmelden: false).status == 403)

            // Eigenes Token widerrufen geht ohne `verwalten`; danach ist es ungueltig.
            let fremd = try await H.curl(u, "/api/v1/tokens/tok-1", mit + ["-X", "DELETE"], anmelden: false)
            #expect(fremd.status == 403)
            let weg = try await H.curl(u, "/api/v1/tokens/\(e.tokenId)", mit + ["-X", "DELETE"], anmelden: false)
            #expect(weg.status == 204 && weg.kopf["content-length"] == nil)
            #expect(try await H.curl(u, "/api/v1/titel", mit, anmelden: false).status == 401)
        }
    }

    @Test func kopplungPruefungen() async throws {
        try await H.mitServer(kopplungen: Kopplungen(hoechstensWartend: 1, hoechstensVersuche: 2)) { u in
            #expect(try await Self.post(u, "/api/v1/pairing", "").status == 400)
            #expect(try await Self.post(u, "/api/v1/pairing", "{kaputt").status == 400)
            let art = try await Self.post(u, "/api/v1/pairing", #"{"geraet_name": "X", "geraet_art": "toaster", "plattform": "linux"}"#)
            #expect(try art.status == 400 && (H.decoder.decode(Fehler.self, from: Data(art.koerper))).detail?.contains("geraet_art") == true)
            let fehlt = try await Self.post(u, "/api/v1/pairing", #"{"geraet_art": "tv", "plattform": "linux"}"#)
            #expect(try H.decoder.decode(Fehler.self, from: Data(fehlt.koerper)).detail == "Feld geraet_name fehlt")
            let gross = "{\"geraet_name\": \"" + String(repeating: "x", count: 70_000) + "\"}"
            #expect(try await Self.post(u, "/api/v1/pairing", gross).status == 413)

            let gut = #"{"geraet_name": "Telefon", "geraet_art": "telefon", "plattform": "ios"}"#
            let r = try await Self.post(u, "/api/v1/pairing", gut)
            #expect(r.status == 201)
            let zuviel = try await Self.post(u, "/api/v1/pairing", gut)
            #expect(zuviel.status == 429 && zuviel.kopf["retry-after"] == "60")

            // Zwei falsche Codes: verworfen, auch der richtige gilt dann nicht mehr
            let v = try H.decoder.decode(PairingVorgang.self, from: Data(r.koerper))
            let code = try Self.code(u, v.id)
            let falsch = code == "000000" ? "000001" : "000000"
            #expect(try await Self.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"code": "\#(falsch)"}"#).status == 400)
            #expect(try await Self.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"code": "\#(falsch)"}"#).status == 410)
            #expect(try await Self.post(u, "/api/v1/pairing/\(v.id)/bestaetigen", #"{"code": "\#(code)"}"#).status == 410)
        }
        try await H.mitServer(pairingOffen: false) { u in
            let r = try await Self.post(u, "/api/v1/pairing", #"{"geraet_name": "X", "geraet_art": "tv", "plattform": "linux"}"#)
            #expect(r.status == 403)
            let a = try H.decoder.decode(ServerAuskunft.self, from: Data(try await H.curl(u, "/api/v1/server", anmelden: false).koerper))
            #expect(a.pairingOffen == false)
        }
    }

    @Test func tokensVerwalten() async throws {
        try await H.mitServer { u in
            let neu = try await Self.post(u, "/api/v1/tokens", #"{"name": "Claude Code", "rechte": ["steuern", "lesen", "pflegen"], "gueltig_bis": "2099-01-01T00:00:00Z"}"#, token: u.token)
            #expect(neu.status == 201)
            let t = try H.decoder.decode(TokenNeu.self, from: Data(neu.koerper))
            #expect(t.name == "Claude Code" && t.rechte == [.lesen, .steuern, .pflegen] && t.gueltigBis == "2099-01-01T00:00:00Z")
            let geheimnis = t.token
            #expect(try await H.curl(u, "/api/v1/titel", ["-H", "Authorization: Bearer \(geheimnis)"], anmelden: false).status == 200)

            #expect(try await Self.post(u, "/api/v1/tokens", #"{"name": "X", "rechte": ["alles"]}"#, token: u.token).status == 400)
            #expect(try await Self.post(u, "/api/v1/tokens", #"{"name": "X", "rechte": []}"#, token: u.token).status == 400)
            #expect(try await Self.post(u, "/api/v1/tokens", #"{"name": "X", "rechte": ["lesen"], "gueltig_bis": "2001-01-01T00:00:00Z"}"#, token: u.token).status == 400)
            #expect(try await Self.post(u, "/api/v1/tokens", #"{"name": "X", "rechte": ["lesen"]}"#, token: geheimnis).status == 403)

            let liste = try await H.curl(u, "/api/v1/tokens")
            #expect(liste.status == 200)
            #expect(!String(decoding: liste.koerper, as: UTF8.self).contains("mh1_"))
            let l = try H.decoder.decode(Liste<Token>.self, from: Data(liste.koerper))
            #expect(l.eintraege.map(\.name) == ["Test", "Claude Code"] && l.eintraege[0].zuletztBenutzt != nil)

            // Fremdes Token mit `verwalten` widerrufen
            #expect(try await H.curl(u, "/api/v1/tokens/\(t.id)", ["-X", "DELETE"]).status == 204)
            #expect(try await H.curl(u, "/api/v1/tokens/\(t.id)", ["-X", "DELETE"]).status == 404)
            #expect(try await H.curl(u, "/api/v1/tokens/xyz", ["-X", "DELETE"]).status == 404)
            #expect(try await H.curl(u, "/api/v1/titel", ["-H", "Authorization: Bearer \(geheimnis)"], anmelden: false).status == 401)
            let get = try await H.curl(u, "/api/v1/tokens/tok-1")
            #expect(get.status == 405 && get.kopf["allow"] == "DELETE")
        }
    }
}
