import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests
private let gattaca = NSHomeDirectory() + "/Testdaten/gattaca.img"

private func json(_ u: H.Umgebung, _ methode: String, _ pfad: String, _ text: String) async throws -> H.Antwort {
    try await H.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", text])
}

/// Kleinstes JPEG, das der Server annimmt: SOI, APP0, SOF0 mit Breite und Hoehe, EOI (Bilddaten prueft er nicht).
func jpegKopf(breite: Int, hoehe: Int, fuellung: Int = 0) -> [UInt8] {
    var b: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 2, 0, 0, 1, 0, 1, 0, 0]
    b += [0xFF, 0xC0, 0x00, 0x11, 0x08, UInt8(hoehe >> 8), UInt8(hoehe & 0xFF), UInt8(breite >> 8), UInt8(breite & 0xFF), 0x03,
          0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01]
    b += Array(repeating: 0, count: fuellung)
    return b + [0xFF, 0xD9]
}

/// Auftrag `vorschaubild` (Server-Sitzung 22): Bild bei 10 % der Laufzeit als Poster-Rueckfall.
@Suite("Auftrag vorschaubild", .serialized, .timeLimit(.minutes(5)))
struct VorschaubildTests {
    @Test func parameterBeiZehnProzent() {
        // 4 Abschnitte zu 300 s und 100 MB, Dauer 1200 s: 120 s liegt bei 40 % des ersten Abschnitts
        let ab: [JSONWert] = (0..<4).map { k in .objekt(["von": .ganz(k * 100_000_000), "bis": .ganz((k + 1) * 100_000_000), "start": .zahl(Double(k) * 300)]) }
        let p = Katalog.vorschauParameter(["abschnitte": .liste(ab), "dauer": .zahl(1200), "dvd_titel": .ganz(3), "norm": .text("pal")])
        #expect(p?["sekunde"]?.zahl == 120 && p?["dvd_titel"]?.ganz == 3 && p?["breite"]?.ganz == 600)
        let von = p?["von"]?.ganz ?? -1, bis = p?["bis"]?.ganz ?? -1
        #expect(von == 40_000_000 - 40_000_000 % 2048 && bis == von + Katalog.vorschauBytes && von % 2048 == 0)
        // Kurzer Titel: der Bereich endet am Strom und beginnt dann frueher
        let kurz = Katalog.vorschauParameter(["abschnitte": .liste([.objekt(["von": .ganz(0), "bis": .ganz(3_000_000), "start": .zahl(0)])]), "dauer": .zahl(10)])
        #expect(kurz?["von"]?.ganz == 0 && kurz?["bis"]?.ganz == 3_000_000)
        #expect(Katalog.vorschauParameter(["dauer": .zahl(10)]) == nil)
        // Sitzung 23: Stellen bei 10, 15, 20, 25 %; die erste gleich von/bis/sekunde, 300 s am Anfang von Abschnitt 2
        let st = (p?["stellen"]?.liste ?? []).map { ($0["anteil"]?.zahl ?? -1, $0["sekunde"]?.zahl ?? -1, $0["von"]?.ganz ?? -1, $0["bis"]?.ganz ?? -1) }
        #expect(st.map(\.1) == [120, 180, 240, 300] && st.map(\.0) == [0.1, 0.15, 0.2, 0.25], "\(st)")
        #expect(st.first?.2 == von && st.first?.3 == bis)
        #expect(st.last?.2 == 100_000_000 - 100_000_000 % 2048 && st.allSatisfy { $0.3 - $0.2 == Katalog.vorschauBytes && $0.2 % 2048 == 0 })
    }

    @Test func jpegMasse() {
        #expect(Katalog.jpegMasse(jpegKopf(breite: 600, hoehe: 338)).map { [$0.breite, $0.hoehe] } == [600, 338])
        #expect(Katalog.jpegMasse([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0]) == nil)
        #expect(Katalog.jpegMasse([0xFF, 0xD8, 0xFF, 0xD9]) == nil)
    }

    /// Ueber HTTP mit Gattaca (im Test ohne Abgleich, also ohne Poster): Einreihen zaehlt den Titel,
    /// Anlegen nennt den Bereich, Abholen nur mit `arten: [vorschaubild]`, ein PNG wird abgelehnt, das JPEG
    /// schliesst den Auftrag ab; danach liefert `bilder/poster` das Bild, Liste und Detail nennen es.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func ueberHTTP() async throws {
        try await H.mitServer(quelle: { q in
            try FileManager.default.copyItem(atPath: gattaca, toPath: q + "/Gattaca (1997).img")  // APFS: Klon; ein Link aus der Quelle heraus zaehlt nicht mehr
        }, anpassen: { d, _ in d.abholenWarten = 1 }) { u in
            let titel = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?suche=gattaca").koerper)).eintraege
            let g = try #require(titel.first)
            #expect(g.poster == nil)
            let tmp = NSTemporaryDirectory() + "vorschau-" + UUID().uuidString
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: tmp) }
            #expect(try await H.curl(u, "/api/v1/titel/\(g.id)/bilder/poster").status == 404)
            // Einreihen (Probe): ein Vorschaubild moeglich, ohne Videoauftraege anzulegen
            let probe = try await json(u, "POST", "/api/v1/auftraege/einreihen?probe=1", #"{"vorschaubilder": true}"#)
            let e = try Protokoll.decoder.decode(Einreihung.self, from: Data(probe.koerper))
            #expect(probe.status == 200 && e.vorschaubilder == 1 && e.neu == 1, "\(String(decoding: probe.koerper, as: UTF8.self))")

            let a = try await json(u, "POST", "/api/v1/auftraege", #"{"art": "vorschaubild", "titel_id": "\#(g.id)"}"#)
            #expect(a.status == 201, "\(String(decoding: a.koerper, as: UTF8.self))")
            let auftrag = try Protokoll.decoder.decode(Auftrag.self, from: Data(a.koerper))
            let sekunde = try #require(auftrag.parameter?["sekunde"]?.zahl), dauer = try #require(auftrag.parameter?["dauer"]?.zahl)
            #expect(abs(sekunde - dauer / 10) < 0.01 && auftrag.ziel == nil)
            #expect((auftrag.parameter?["bis"]?.ganz ?? 0) - (auftrag.parameter?["von"]?.ganz ?? 0) == Katalog.vorschauBytes)
            // offen: Einreihen zaehlt ihn nicht noch einmal
            let probe2 = try Protokoll.decoder.decode(Einreihung.self, from: Data(try await json(u, "POST", "/api/v1/auftraege/einreihen?probe=1", #"{"vorschaubilder": true}"#).koerper))
            #expect(probe2.vorschaubilder == 0)

            // ohne arten (Standard) und mit nur video_umwandeln: nichts
            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {}, "frist": 60}"#).status == 204)
            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["h264"], "arten": ["video_umwandeln"]}, "frist": 60}"#).status == 204)
            let geholt = try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"arten": ["vorschaubild"]}, "frist": 60}"#)
            #expect(geholt.status == 200 && (try? Protokoll.decoder.decode(Auftrag.self, from: Data(geholt.koerper)))?.id == auftrag.id)

            func bild(_ b: [UInt8], typ: String = "image/jpeg", abfrage: String = "") async throws -> H.Antwort {
                let datei = tmp + "/bild-\(b.count)"
                try Data(b).write(to: URL(fileURLWithPath: datei))
                return try await H.curl(u, "/api/v1/auftraege/\(auftrag.id)/ergebnis" + abfrage, ["-X", "PUT", "-H", "content-type: \(typ)", "--data-binary", "@" + datei])
            }
            #expect(auftrag.parameter?["stellen"]?.liste?.count == 4)
            let zweite = try #require(auftrag.parameter?["stellen"]?.liste?[1]["sekunde"]?.zahl)
            let png = try await bild([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0, count: 100))
            #expect(png.status == 400 && (try? JSONDecoder().decode(Fehler.self, from: Data(png.koerper)))?.detailWerte?["meldung_code"] == .text("bild_ungueltig"), "\(String(decoding: png.koerper, as: UTF8.self))")
            let gross = try await bild(jpegKopf(breite: 4000, hoehe: 2000))
            #expect(gross.status == 400)
            let jpeg = jpegKopf(breite: 600, hoehe: 338, fuellung: 70_000)   // ueber der JSON-Grenze von 64 KiB
            // ?sekunde= ausserhalb der Laufzeit oder keine Zahl: 400
            #expect(try await bild(jpeg, abfrage: "?sekunde=\(dauer + 10)").status == 400)
            #expect(try await bild(jpeg, abfrage: "?sekunde=x").status == 400)
            let ok = try await bild(jpeg, abfrage: "?sekunde=\(zweite)")
            #expect(try u.dienste.katalog.db.mitSperre { () throws -> Double? in
                let q = try u.dienste.katalog.db.anweisung("SELECT sekunde FROM vorschaubild WHERE titel = ?")
                q.binde(1, Int64(g.id.dropFirst(4))!)
                return try q.zeile() ? q.kommazahlOderNil(0) : nil
            } == zweite)
            #expect(ok.status == 201, "\(String(decoding: ok.koerper, as: UTF8.self))")
            let fertig = try Protokoll.decoder.decode(Auftrag.self, from: Data(ok.koerper))
            #expect(fertig.status == .fertig && fertig.meldung == "Vorschaubild 600x338")
            // zweites Mal: Auftrag ist fertig
            #expect(try await bild(jpeg).status == 409)

            let poster = try await H.curl(u, "/api/v1/titel/\(g.id)/bilder/poster")
            #expect(poster.status == 200 && poster.koerper == jpeg)
            let detail = try Protokoll.decoder.decode(Titel.self, from: Data(try await H.curl(u, "/api/v1/titel/\(g.id)").koerper))
            #expect(detail.bilder?.poster == "/api/v1/titel/\(g.id)/bilder/poster")
            let liste = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?suche=gattaca").koerper)).eintraege
            #expect(liste.first?.poster == "/api/v1/titel/\(g.id)/bilder/poster")
            // mit Vorschaubild kein Kandidat mehr
            let probe3 = try Protokoll.decoder.decode(Einreihung.self, from: Data(try await json(u, "POST", "/api/v1/auftraege/einreihen?probe=1", #"{"vorschaubilder": true}"#).koerper))
            #expect(probe3.vorschaubilder == 0)

            // Ein Bild an einen video_umwandeln: abgelehnt
            let v = try await json(u, "POST", "/api/v1/auftraege", #"{"art": "video_umwandeln", "titel_id": "\#(g.id)", "parameter": {"nur_sekunden": 60}}"#)
            let va = try Protokoll.decoder.decode(Auftrag.self, from: Data(v.koerper))
            u.dienste.katalog.umwandlungNachtfenster = nil
            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["h264"], "arten": ["video_umwandeln"]}, "frist": 60}"#).status == 200)
            let datei = tmp + "/bild-v"
            try Data(jpeg).write(to: URL(fileURLWithPath: datei))
            let falsch = try await H.curl(u, "/api/v1/auftraege/\(va.id)/ergebnis", ["-X", "PUT", "-H", "content-type: image/jpeg", "--data-binary", "@" + datei])
            #expect(falsch.status == 400 && (try? JSONDecoder().decode(Fehler.self, from: Data(falsch.koerper)))?.detailWerte?["meldung_code"] == .text("bild_nur_vorschaubild"), "\(String(decoding: falsch.koerper, as: UTF8.self))")
        }
    }
}
