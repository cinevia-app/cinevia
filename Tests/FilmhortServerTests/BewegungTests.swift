import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

fileprivate typealias H = HTTPTests

/// Dateien in Bewegung waehrend der Wiedergabe (Server-Sitzung 41, Auftrag 35 Punkt 3, Katalog+Bewegung.swift):
/// umbenennen, verschieben, loeschen, abschneiden, waehrend ein Range-Stream laeuft; danach `503
/// datei_in_bewegung` bis zum Einlesen, dann dieselbe Kennung am neuen Pfad (Umzug) oder 404.
@Suite("Dateien in Bewegung", .serialized, .timeLimit(.minutes(3)))
struct BewegungTests {
    /// Gedrosselter Range-Abruf als curl im Hintergrund: so liest der Server noch, wenn die Datei sich bewegt.
    final class Abruf {
        let p = Process()
        let ziel: String
        fileprivate init(_ u: H.Umgebung, _ pfad: String, bis: Int, rate: String = "16M") throws {
            ziel = u.basis + "/abruf-\(UUID().uuidString)"
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "--max-time", "60",
                           "--limit-rate", rate, "-r", "0-\(bis - 1)", "-o", ziel, "-w", "%{http_code}",
                           "-H", "Authorization: Bearer \(u.token)", u.url(pfad)]
            p.standardOutput = FileHandle.nullDevice
            try p.run()
        }
        var bytes: Int { (try? FileManager.default.attributesOfItem(atPath: ziel)[.size] as? Int) ?? 0 }
        /// Wartet auf das Ende (hoechstens `sekunden`); Exit-Code von curl, nil bei Zeitueberschreitung.
        func ende(sekunden: Double = 60) async -> Int32? {
            let bis = Date().addingTimeInterval(sekunden)
            while p.isRunning, Date() < bis { try? await Task.sleep(nanoseconds: 50_000_000) }
            if p.isRunning { p.terminate(); return nil }
            return p.terminationStatus
        }
        /// Bis der Server die ersten Bytes geschickt hat (Kopf und Datei geoeffnet).
        func laeuft() async -> Bool {
            for _ in 0..<400 where bytes == 0 { try? await Task.sleep(nanoseconds: 25_000_000) }
            return bytes > 0
        }
    }

    fileprivate static func beobachter(_ u: H.Umgebung, ruhe: Int64 = 60) throws -> (Beobachter, [Katalog.Quelle]) {
        let quellen = Katalog.quellen(aus: [u.basis + "/quelle"])
        let b = try #require(Beobachter(ruhe: ruhe, logger: .init(label: "test")))
        b.angleichen(quellen)
        u.dienste.katalog.ausstehend = { [weak b] q, d in b?.ausstehend(quelle: q, datei: d) }
        return (b, quellen)
    }

    fileprivate static func problem(_ a: H.Antwort) throws -> Fehler { try Protokoll.decoder.decode(Fehler.self, from: Data(a.koerper)) }

    /// Umbenennen und in einen Unterordner verschieben, waehrend der Stream laeuft: er liest zu Ende; danach 503
    /// mit Retry-After bis zum Einlesen; das Einlesen erkennt den Umzug, dieselbe Kennung spielt am neuen Pfad.
    @Test func umbenennenWaehrendDesStreams() async throws {
        try await H.mitServer { u in
            let (b, quellen) = try Self.beobachter(u)
            defer { b.beenden() }
            let q = u.basis + "/quelle"
            let dat = try #require(u.ids["gross.m2ts"])
            let ortVorher = try #require(try u.dienste.katalog.ort(fassung: Int64(dat.dropFirst(4))!)).id
            let bis = 64 << 20
            let abruf = try Abruf(u, "/api/v1/dateien/\(dat)/stream", bis: bis)
            #expect(await abruf.laeuft())
            try FileManager.default.createDirectory(atPath: q + "/neu", withIntermediateDirectories: true)
            #expect(rename(q + "/gross.m2ts", q + "/neu/Gross umbenannt.m2ts") == 0)
            #expect(await abruf.ende() == 0)
            #expect(abruf.bytes == bis, "der laufende Stream liest ueber den offenen Deskriptor zu Ende")

            // Neue Anfrage vor dem Einlesen: 503 datei_in_bewegung mit Retry-After (Ruhezeit 60 s + 2)
            let a = try await H.curl(u, "/api/v1/dateien/\(dat)/stream", ["-r", "0-99"])
            #expect(a.status == 503)
            let f = try Self.problem(a)
            #expect(f.code.rawValue == "datei_in_bewegung" && f.detailCode == "datei_in_bewegung")
            let retry = Int(a.kopf["retry-after"] ?? "") ?? 0
            #expect((1...62).contains(retry), "Retry-After \(retry)")
            #expect(try await H.curl(u, "/api/v1/dateien/\(dat)/stream", ["-I"]).status == 503)
            #expect(try await H.curl(u, "/api/v1/dateien/\(dat)/kapitel").status == 503)

            // Einlesen nach der Ruhezeit: Umzug, gleiche Kennung, Stream am neuen Pfad
            u.dienste.katalog.angestossen([q])
            #expect(try await H.curl(u, "/api/v1/dateien/\(dat)/stream", ["-r", "0-99"]).kopf["retry-after"] == "10")
            try await u.dienste.katalog.einlesen(quellen)
            #expect(try u.dienste.katalog.fassungKennungen()["neu/Gross umbenannt.m2ts"] == dat)
            #expect(try u.dienste.katalog.ort(fassung: Int64(dat.dropFirst(4))!)?.id == ortVorher)
            let danach = try await H.curl(u, "/api/v1/dateien/\(dat)/stream", ["-r", "0-99"])
            #expect(danach.status == 206 && danach.koerper.count == 100)
        }
    }

    /// Loeschen waehrend des Streams: er liest zu Ende; 503 bis zum Einlesen, danach 404 (Datei weg).
    @Test func loeschenWaehrendDesStreams() async throws {
        try await H.mitServer { u in
            let (b, quellen) = try Self.beobachter(u)
            defer { b.beenden() }
            let q = u.basis + "/quelle"
            let dat = try #require(u.ids["gross.m2ts"])
            let bis = 64 << 20
            let abruf = try Abruf(u, "/api/v1/dateien/\(dat)/stream", bis: bis)
            #expect(await abruf.laeuft())
            #expect(unlink(q + "/gross.m2ts") == 0)
            #expect(await abruf.ende() == 0)
            #expect(abruf.bytes == bis)
            #expect(try await H.curl(u, "/api/v1/dateien/\(dat)/stream", ["-r", "0-99"]).status == 503)
            try await u.dienste.katalog.einlesen(quellen)
            let a = try await H.curl(u, "/api/v1/dateien/\(dat)/stream", ["-r", "0-99"])
            #expect(a.status == 404, "nach dem Einlesen weiss der Katalog es: \(a.status)")
            #expect(a.kopf["retry-after"] == nil)
        }
    }

    /// Abschneiden waehrend des Streams (eine Kopie ueberschreibt die Datei): die Antwort endet mit Abbruch der
    /// Verbindung (der Kopf nannte die volle Laenge), der Client haengt nicht.
    @Test func abschneidenWaehrendDesStreams() async throws {
        try await H.mitServer { u in
            let q = u.basis + "/quelle"
            let dat = try #require(u.ids["gross.m2ts"])
            let abruf = try Abruf(u, "/api/v1/dateien/\(dat)/stream", bis: 256 << 20, rate: "8M")
            #expect(await abruf.laeuft())
            #expect(truncate(q + "/gross.m2ts", 1 << 20) == 0)
            let code = await abruf.ende(sekunden: 40)
            #expect(code == 18, "curl: partial file (Server schloss die Verbindung), nicht haengen: \(String(describing: code))")
            #expect(abruf.bytes < 256 << 20)
            #expect(u.mitschrift.alle.contains { $0.contains("kuerzer geworden") })
        }
    }

    /// Ohne Beobachter (Netzlaufwerk) kommt kein Einlesen absehbar: wie bisher 404 `datei_fehlt`.
    @Test func ohneBeobachterBleibtEs404() async throws {
        try await H.mitServer { u in
            let q = u.basis + "/quelle"
            let dat = try #require(u.ids["gross.m2ts"])
            #expect(rename(q + "/gross.m2ts", q + "/anders.m2ts") == 0)
            let a = try await H.curl(u, "/api/v1/dateien/\(dat)/stream", ["-r", "0-99"])
            let f = try Self.problem(a)
            #expect(a.status == 404 && f.detailCode == "datei_fehlt")
        }
    }

    /// Der Beobachter sieht den Ordner selbst nach, wenn das Ereignis des Kerns noch nicht abgeholt ist, und
    /// nennt die Restzeit nur fuer die Quelle mit der Aenderung.
    @Test func ausstehendSiehtSelbstNach() throws {
        try Self.mitTemp { v in
            let a = v + "/a", c = v + "/c"
            try schreibe(a + "/unter/film.mkv", [1, 2, 3])
            try schreibe(c + "/film.mkv", [1])
            let quellen = Katalog.quellen(aus: [a, c])
            let b = try #require(Beobachter(ruhe: 60, logger: .init(label: "test")))
            defer { b.beenden() }
            b.angleichen(quellen)
            #expect(b.ausstehend(quelle: a, datei: a + "/unter/film.mkv") == nil)
            #expect(rename(a + "/unter/film.mkv", a + "/film.mkv") == 0)
            let s = try #require(b.ausstehend(quelle: a, datei: a + "/unter/film.mkv"))
            #expect((55...60).contains(s))
            #expect(b.ausstehend(quelle: c, datei: c + "/film.mkv") == nil)
            // ganzer Ordner weg: der naechste beobachtete darueber
            try FileManager.default.removeItem(atPath: a + "/unter")
            #expect(b.ausstehend(quelle: a, datei: a + "/unter/tiefer/x.mkv") != nil)
        }
    }

    /// SHA-256 waehrend des Lesens: umbenannt -> Summe gilt (gleiche Datei ueber den offenen Deskriptor); am Pfad
    /// liegt eine andere Datei gleicher Groesse -> nil; abgeschnitten -> nil.
    @Test func pruefsummeWaehrendDerBewegung() async throws {
        let v = NSTemporaryDirectory() + "bewegung-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        let inhalt = (0..<(3 << 20)).map { UInt8(($0 * 7) % 251) }
        try schreibe(v + "/ref.mkv", inhalt)
        let ri = try #require(Posix.info(v + "/ref.mkv"))
        let soll = try #require(await Katalog.pruefsumme(v + "/ref.mkv", groesse: ri.groesse, geaendert: ri.geaendert) { _ in true })

        func lauf(_ name: String, _ nachErstem: (String) throws -> Void) async throws -> String? {
            let p = v + "/" + name
            try schreibe(p, inhalt)
            let i = try #require(Posix.info(p))
            var erstes = true
            var fehler: Error?
            let r = await Katalog.pruefsumme(p, groesse: i.groesse, geaendert: i.geaendert) { _ in
                if erstes { erstes = false; do { try nachErstem(p) } catch { fehler = error } }
                return true
            }
            if let fehler { throw fehler }
            return r
        }
        let umbenannt = try await lauf("umbenannt.mkv") { p in guard rename(p, v + "/anderswo.mkv") == 0 else { throw POSIXError(.EIO) } }
        #expect(umbenannt == soll)
        let geloescht = try await lauf("geloescht.mkv") { p in guard unlink(p) == 0 else { throw POSIXError(.EIO) } }
        #expect(geloescht == soll)
        let ersetzt = try await lauf("ersetzt.mkv") { p in
            guard rename(p, v + "/alt.mkv") == 0 else { throw POSIXError(.EIO) }
            try schreibe(p, inhalt.reversed())
        }
        #expect(ersetzt == nil)
        let kuerzer = try await lauf("kuerzer.mkv") { p in guard truncate(p, 1 << 20) == 0 else { throw POSIXError(.EIO) } }
        #expect(kuerzer == nil)
    }

    /// Umwandler-Auftrag fuer eine Datei, die verschoben wird: nicht vergeben, solange sie fehlt (`wartet_auf_datei`),
    /// nach dem Einlesen (Umzug, gleiche Kennung) wieder; einmal begonnen zaehlt er nur einmal gegen die Tagesgrenze.
    @Test func auftragWartetAufDieDatei() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let q = u.basis + "/quelle"
            let quellen = Katalog.quellen(aus: [q])
            let dat = try #require(u.ids["gross.m2ts"])
            let fassung = Int64(dat.dropFirst(4))!
            let anlage = #"{"art":"video_umwandeln","datei_id":"\#(dat)","ziel":{"video":"h264","container":"mkv"}}"#
            let n = try k.db.mitSperre { () throws -> Int64 in
                let s = try k.db.anweisung("INSERT INTO auftrag (art, status, titel, fassung, anlage, angelegt) VALUES ('video_umwandeln', 'wartet', (SELECT titel FROM fassung WHERE id = ?1), ?1, ?2, 1700000000)")
                s.binde(1, fassung); s.binde(2, anlage)
                try s.fertig()
                return k.db.letzteZeile
            }
            k.umwandlungEinstellen(nachtfenster: nil, reihenfolge: "angelegt", gleichzeitig: nil, jeTag: 1)
            let jetzt = Posix.jetzt
            #expect(rename(q + "/gross.m2ts", q + "/Gross verschoben.m2ts") == 0)
            #expect(try EinstellungenTests.abholen(k, jetzt: jetzt) == nil)
            let w = try #require(try k.auftrag(n))
            #expect(w.status == .wartet && w.meldungCode == "wartet_auf_datei" && w.meldungWerte?["datei_id"] == .text(dat), "\(w)")
            try await k.einlesen(quellen)
            let a = try #require(try EinstellungenTests.abholen(k, jetzt: jetzt))
            #expect(a.id == "auf-\(n)" && a.dateiId == dat && a.status == .laeuft)
            // Umwandler getrennt, Datei wieder weg und zurueck: derselbe Auftrag, kein zweites Mal gegen je_tag
            _ = try k.auftragMelden(n, AuftragMeldung(status: .wartet, meldung: "getrennt"), token: 1, jetzt: jetzt)
            #expect(try EinstellungenTests.abholen(k, jetzt: jetzt)?.id == "auf-\(n)")
        }
    }

    static func mitTemp(_ arbeit: (String) throws -> Void) throws {
        let v = NSTemporaryDirectory() + "bewegung-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        try arbeit(v)
    }
}
