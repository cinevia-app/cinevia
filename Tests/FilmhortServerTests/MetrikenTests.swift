import Foundation
import Testing
import FilmhortProtokoll
@testable import filmhort_server

/// `GET /gesundheit` und `GET /metrics` (Server-Sitzung 24).
@Suite("Gesundheit und Metriken", .serialized, .timeLimit(.minutes(3)))
struct MetrikenTests {
    /// Zeilen `name{labels} wert` des Textformats; Kommentare und HELP/TYPE ausgelassen.
    static func werte(_ text: String) -> [String: Double] {
        var r: [String: Double] = [:]
        for zeile in text.split(separator: "\n") where !zeile.hasPrefix("#") {
            guard let leer = zeile.lastIndex(of: " "), let w = Double(zeile[zeile.index(after: leer)...]) else { continue }
            r[String(zeile[..<leer])] = w
        }
        return r
    }

    @Test func textformat() {
        var s = Messwerte.Stand()
        s.anfragen[.init(route: "/titel/{titel_id}", methode: "GET", status: 200)] = 3
        s.anfragen[.init(route: "a\"b\\c\nd", methode: "GET", status: 404)] = 1
        s.bytes = 12345; s.streams = 2; s.abgewiesen = 7; s.katalogBereit = true
        var k = Kennzahlen(titel: 10, dateienDa: 8, dateienFehlt: 2)
        k.nichtVerfuegbar = ["abbild_fehlt": 2, "wird_kopiert": 0, "quelle_nicht_erreichbar": 1]
        k.auftraege = ["video_umwandeln": ["fertig": 2], "neu_art": ["wartet": 1]]
        let t = Messwerte.text(s, .init(version: "0.2.0", laufzeit: 60, kennzahlen: k, loadavg: [0.5, 0.25, 1], iowait: 1.5,
                                         katalogMs: 12, rss: 31_000_000))
        let w = Self.werte(t)
        #expect(w["filmhort_info{version=\"0.2.0\"}"] == 1)
        #expect(w["filmhort_anfragen_total{route=\"/titel/{titel_id}\",methode=\"GET\",status=\"200\"}"] == 3)
        // Label maskiert: Anfuehrungszeichen, Backslash, Zeilenumbruch
        #expect(t.contains("route=\"a\\\"b\\\\c\\nd\""))
        #expect(w["filmhort_gesendet_bytes_total"] == 12345 && w["filmhort_streams_laufend"] == 2)
        #expect(w["filmhort_anfragegrenze_abgewiesen_total"] == 7 && w["filmhort_katalog_bereit"] == 1)
        #expect(w["filmhort_katalog_titel"] == 10 && w["filmhort_katalog_dateien{zustand=\"fehlt\"}"] == 2)
        #expect(w["filmhort_katalog_titel_nicht_verfuegbar{grund=\"abbild_fehlt\"}"] == 2)
        // jede bekannte Art und jeder Status, auch mit 0; unbekannte Arten dazu
        #expect(w["filmhort_auftraege{art=\"video_umwandeln\",status=\"fertig\"}"] == 2)
        #expect(w["filmhort_auftraege{art=\"vorschaubild\",status=\"wartet\"}"] == 0)
        #expect(w["filmhort_auftraege{art=\"neu_art\",status=\"wartet\"}"] == 1)
        #expect(w["filmhort_last_loadavg{minuten=\"15\"}"] == 1 && w["filmhort_last_iowait_prozent"] == 1.5)
        #expect(w["filmhort_katalog_abfrage_sekunden"] == 0.012 && w["filmhort_speicher_rss_bytes"] == 31_000_000)
        // je Metrik genau einmal HELP und TYPE, vor ihren Werten
        let typen = t.split(separator: "\n").filter { $0.hasPrefix("# TYPE ") }.map { $0.split(separator: " ")[2] }
        #expect(Set(typen).count == typen.count)
        #expect(t.hasSuffix("\n"))
    }

    @Test func rssAusStatm() {
        #expect(Messwerte.rss(statm: "12345 7000 300 10 0 900 0\n", seite: 4096) == 7000 * 4096)
        #expect(Messwerte.rss(statm: "kaputt", seite: 4096) == nil)
        #expect(Messwerte.rss() ?? 0 > 1_000_000)
    }

    /// Das Label `route` ist die Pfadvorlage der Beschreibung: fuer jede umgesetzte Zeile der Rechtematrix
    /// fuehrt ihr Beispielpfad zu einem Ziel mit genau dieser Vorlage.
    @Test func routeIstPfadvorlage() {
        for z in Rechtematrix.zeilen where z.anmeldung != .nichtUmgesetzt {
            let ziel = Ziel(uri: "/api/v1" + z.beispiel())
            #expect(ziel?.vorlage == z.pfad, "\(z.methode) \(z.pfad)")
        }
    }

    @Test func gesundheitOhneTokenMetrikenMitMessen() async throws {
        try await HTTPTests.mitServer { u in
            u.dienste.messwerte.katalogIstBereit()
            let g = try await HTTPTests.curl(u, "/api/v1/gesundheit", anmelden: false)
            #expect(g.status == 200 && g.kopf["cache-control"] == "no-store")
            // jede Antwort mit nosniff (Sicherheitsdurchsicht Server-Sitzung 24), auch Fehler
            #expect(g.kopf["x-content-type-options"] == "nosniff")
            #expect(try await HTTPTests.curl(u, "/api/v1/unbekannt", anmelden: false).kopf["x-content-type-options"] == "nosniff")
            let gesundheit = try HTTPTests.decoder.decode(Gesundheit.self, from: Data(g.koerper))
            #expect(gesundheit.status == "ok" && gesundheit.version == Produkt.version && gesundheit.katalogBereit)
            // nichts ausser den fuenf Feldern (keine Katalog- oder Rechnerdaten ohne Token); `einrichtung` braucht
            // der Web-Client, bevor er ein Token hat
            let o = try JSONSerialization.jsonObject(with: Data(g.koerper)) as? [String: Any]
            #expect(Set(o?.keys.map { $0 } ?? []) == ["status", "version", "laufzeit_sekunden", "katalog_bereit", "einrichtung"])

            // ohne Token 401, mit `lesen` 403, mit `messen` 200
            #expect(try await HTTPTests.curl(u, "/api/v1/metrics", anmelden: false).status == 401)
            let (_, lesen) = try u.dienste.zugang.anlegen(name: "nur lesen", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await HTTPTests.curl(u, "/api/v1/metrics", ["-H", "Authorization: Bearer \(lesen)"], anmelden: false).status == 403)
            let (_, messen) = try u.dienste.zugang.anlegen(name: "Prometheus", rechte: [.messen], jetzt: Posix.jetzt)
            #expect(try await HTTPTests.curl(u, "/api/v1/titel", ["-H", "Authorization: Bearer \(messen)"], anmelden: false).status == 403)

            // ein Stream, damit Bytes zaehlen
            let datei = try #require(u.ids["klein.mkv"])
            let s = try await HTTPTests.curl(u, "/api/v1/dateien/\(datei)/stream")
            #expect(s.status == 200 && s.koerper.count == 1000)

            let m = try await HTTPTests.curl(u, "/api/v1/metrics", ["-H", "Authorization: Bearer \(messen)"], anmelden: false)
            #expect(m.status == 200 && m.kopf["content-type"] == Messwerte.inhaltstyp)
            let w = Self.werte(String(decoding: m.koerper, as: UTF8.self))
            #expect(w["filmhort_anfragen_total{route=\"/gesundheit\",methode=\"GET\",status=\"200\"}"] == 1)
            #expect(w["filmhort_anfragen_total{route=\"/metrics\",methode=\"GET\",status=\"401\"}"] == 1)
            #expect(w["filmhort_anfragen_total{route=\"/metrics\",methode=\"GET\",status=\"403\"}"] == 1)
            #expect(w["filmhort_anfragen_total{route=\"/dateien/{datei_id}/stream\",methode=\"GET\",status=\"200\"}"] == 1)
            #expect(w["filmhort_gesendet_bytes_total"] ?? 0 >= 1000)
            #expect(w["filmhort_streams_laufend"] == 0)
            #expect(w["filmhort_katalog_titel"] ?? 0 >= 1 && w["filmhort_katalog_dateien{zustand=\"da\"}"] ?? 0 >= 3)
            #expect(w["filmhort_katalog_bereit"] == 1 && w["filmhort_speicher_rss_bytes"] ?? 0 > 0)
            #expect(w["filmhort_last_loadavg{minuten=\"1\"}"] != nil)
        }
    }

    @Test func abgewieseneZaehlen() async throws {
        try await HTTPTests.mitServer(anpassen: { d, _ in d.anfragegrenze = Anfragegrenze(jeSekunde: 1, spitze: 2, uhr: { 1000 }) }) { u in
            // ohne Token zaehlt die Verbindung: vier Anfragen ueber eine Verbindung, die letzte abgewiesen
            let p = "/api/v1/gesundheit"
            let a = try await HTTPTests.curl(u, p, [u.url(p), u.url(p), u.url(p)], anmelden: false)
            #expect(a.status == 429)
            #expect(u.dienste.messwerte.momentaufnahme().abgewiesen >= 1)
        }
    }
}
