import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

private func json(_ u: H.Umgebung, _ methode: String, _ pfad: String, _ text: String) async throws -> H.Antwort {
    try await H.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", text])
}

private func code(_ a: H.Antwort) -> String? {
    (try? JSONDecoder().decode(Fehler.self, from: Data(a.koerper)))?.detailWerte?["meldung_code"]?.text
}

/// `untertitel_erkennen` am Server (Server-Sitzung 46, docs/untertitel-ocr.md): Auftrag annehmen, nur an Umwandler mit der
/// Art vergeben, WebVTT pruefen und als `.ocr.vtt` neben die Datei legen; Bilder fuer die Texterkennung.
@Suite("Untertitel erkennen", .serialized, .timeLimit(.minutes(3)))
struct UntertitelErkennenTests {
    @Test func auftragErgebnisUndDatei() async throws {
        try await H.mitServer { u in
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(Zugang.nummer(dat, praefix: "dat-"))
            let technik = #"{"container":"mkv","video":{"codec":"h264","breite":720,"hoehe":576,"bildrate":25,"hdr":["sdr"]},"audio":[],"untertitel":[{"spur":3,"format":"vobsub","sprache":"ger"},{"spur":4,"format":"srt","sprache":"eng"},{"spur":5,"format":"pgs"}],"dauer":60}"#
            let k = u.dienste.katalog
            try k.db.ausfuehren("UPDATE fassung SET technik = '\(technik)' WHERE id = \(n)")
            k.vergessen()

            func anlegen(_ p: String) async throws -> H.Antwort {
                try await json(u, "POST", "/api/v1/auftraege", #"{"art": "untertitel_erkennen", "datei_id": "\#(dat)", "parameter": \#(p)}"#)
            }
            #expect(code(try await anlegen(#"{"spur": 4}"#)) == "spur_kein_bild")
            #expect(code(try await anlegen(#"{"spur": 9}"#)) == "spur_unbekannt")
            #expect(try await anlegen(#"{}"#).status == 400)
            #expect(code(try await anlegen(#"{"spur": 3, "sprache": "xx-yy-zz"}"#)) == "sprachcode")
            let a = try await anlegen(#"{"spur": 3}"#)
            #expect(a.status == 201, "\(a.status) \(u.mitschrift.alle.suffix(3))")
            let auftrag = try Protokoll.decoder.decode(Auftrag.self, from: Data(a.koerper))
            #expect(auftrag.parameter?["sprache"] == "ger" && auftrag.parameter?["tesseract_sprache"] == "deu" && auftrag.parameter?["format"] == "vobsub")
            // derselbe noch einmal: 200 mit demselben
            let b = try await anlegen(#"{"spur": 3}"#)
            let gleich = try Protokoll.decoder.decode(Auftrag.self, from: Data(b.koerper))
            #expect(b.status == 200 && gleich.id == auftrag.id)
            // ohne Sprache in der Spur: Englisch fuer tesseract, Sprache und
            let ohne = try Protokoll.decoder.decode(Auftrag.self, from: Data(try await anlegen(#"{"spur": 5, "sprache": "fr"}"#).koerper))
            #expect(ohne.parameter?["sprache"] == "fre" && ohne.parameter?["tesseract_sprache"] == "fra" && ohne.parameter?["format"] == "pgs")
            #expect(try await json(u, "DELETE", "/api/v1/auftraege/\(ohne.id)", "").status == 200)

            // nur an Umwandler, die die Art ausdruecklich koennen
            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {}, "frist": 60}"#).status == 204)
            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"arten": ["vorschaubild"]}, "frist": 60}"#).status == 204)
            let geholt = try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"arten": ["untertitel_erkennen"]}, "frist": 60}"#)
            #expect(geholt.status == 200 && (try? Protokoll.decoder.decode(Auftrag.self, from: Data(geholt.koerper)))?.id == auftrag.id)

            func ergebnis(_ text: String, typ: String = "text/vtt") async throws -> H.Antwort {
                let datei = u.basis + "/ergebnis-\(text.utf8.count).vtt"
                try Data(text.utf8).write(to: URL(fileURLWithPath: datei))
                return try await H.curl(u, "/api/v1/auftraege/\(auftrag.id)/ergebnis", ["-X", "PUT", "-H", "content-type: \(typ)", "--data-binary", "@" + datei])
            }
            #expect(code(try await ergebnis("hallo")) == "untertitel_ungueltig")
            #expect(code(try await ergebnis("WEBVTT\n\n00:00:05.000 --> 00:00:04.000\nfalsch\n")) == "untertitel_ungueltig")
            #expect(code(try await ergebnis("WEBVTT\n\n00:59:00.000 --> 00:59:02.000\nzu spaet\n")) == "untertitel_ungueltig")
            #expect(code(try await ergebnis("WEBVTT\n\n")) == "untertitel_ungueltig")
            let text = "WEBVTT\n\n00:00:01.000 --> 00:00:03.500\nHallo Welt\n\n00:01.000 --> 00:04.000 line:10%\nOben\n\n00:00:10.000 --> 00:00:12.000\nÄrger über Öl\n"
            let ok = try await ergebnis(text)
            #expect(ok.status == 201, "\(String(decoding: ok.koerper, as: UTF8.self))")
            let fertig = try Protokoll.decoder.decode(Auftrag.self, from: Data(ok.koerper))
            #expect(fertig.status == .fertig && fertig.meldung == "Untertitel erkannt: klein.de.ocr.vtt")
            #expect(fertig.meldungCode == "untertitel_erkannt" && fertig.meldungWerte?["datei"]?.text == "klein.de.ocr.vtt")
            let abgelegt = u.basis + "/quelle/klein.de.ocr.vtt"
            #expect(String(decoding: try Data(contentsOf: URL(fileURLWithPath: abgelegt)), as: UTF8.self) == text)
            // fertig: kein zweites Ergebnis
            #expect(try await ergebnis(text).status == 409)

            // die Datei ist danach eine Spur ab 10001
            let spuren = try await H.curl(u, "/api/v1/dateien/\(dat)/untertitel")
            #expect(String(decoding: spuren.koerper, as: UTF8.self).contains(#""datei":"klein.de.ocr.vtt""#), "\(String(decoding: spuren.koerper, as: UTF8.self))")
            // und als erkannt gekennzeichnet (Server-Sitzung 64); Spuren im Container und andere Dateien tragen das Feld nicht
            let liste = try Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: Data(spuren.koerper))
            #expect(liste.eintraege.filter { $0.erkannt == true }.map(\.datei) == ["klein.de.ocr.vtt"])
            #expect(liste.eintraege.filter { $0.datei != "klein.de.ocr.vtt" }.allSatisfy { $0.erkannt == nil })
            // ... und Text: kein zweites Erkennen (S76 mit einem Umwandler, der tesseract hat; Server-Sitzung 50)
            #expect(code(try await anlegen(#"{"spur": 10001}"#)) == "spur_kein_bild")
            #expect(code(try await anlegen(#"{"spur": 10002}"#)) == "spur_unbekannt")
        }
    }

    @Test func nichtInAbbildern() async throws {
        try await H.mitServer { u in
            let dat = try #require(u.ids["klein.mkv"])
            let n = try #require(Zugang.nummer(dat, praefix: "dat-"))
            let technik = #"{"container":"iso","untertitel":[{"spur":32,"format":"vobsub","sprache":"ger"}],"audio":[]}"#
            try u.dienste.katalog.db.ausfuehren("UPDATE fassung SET technik = '\(technik)' WHERE id = \(n)")
            u.dienste.katalog.vergessen()
            let a = try await json(u, "POST", "/api/v1/auftraege", #"{"art": "untertitel_erkennen", "datei_id": "\#(dat)", "parameter": {"spur": 32}}"#)
            #expect(code(a) == "untertitel_erkennen_nur_datei")
        }
    }

    @Test func namenNeuUndErkannt() async throws {
        try await mitTempVerzeichnis { v in
            let film = v + "/Film (2001).mkv"
            try schreibe(film, [1])
            #expect(Katalog.erkanntPfad(video: film, sprache: "ger") == v + "/Film (2001).de.ocr.vtt")
            #expect(Katalog.erkanntPfad(video: film, sprache: "und") == v + "/Film (2001).ocr.vtt")
            try schreibe(v + "/Film (2001).de.ocr.vtt", [1])
            #expect(Katalog.erkanntPfad(video: film, sprache: "ger") == v + "/Film (2001).de.ocr-2.vtt")
            // nie ueber eine vorhandene Datei
            #expect(throws: (any Error).self) { try Posix.schreibeNeu(v + "/Film (2001).de.ocr.vtt", [2]) }
            try Posix.schreibeNeu(v + "/Film (2001).de.ocr-2.vtt", Array("WEBVTT\n".utf8))
            let d = Untertiteldateien.finden(video: film)
            #expect(d.map(\.name) == ["Film (2001).de.ocr-2.vtt", "Film (2001).de.ocr.vtt"])
            #expect(d.allSatisfy { $0.erkannt && $0.sprache == "ger" && $0.format == .webvtt })
            #expect(!Untertiteldateien.erkannt("Film (2001).de.srt", basis: "Film (2001)"))
        }
    }

    /// Dunkle Schrift auf Weiss, deckend, doppelt so gross; das Durchsichtige und der dunkle Rand werden weiss.
    @Test func bildFuerDieTexterkennung() {
        let farben: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)] = [(0, 0, 0, 0), (255, 255, 255, 255), (0, 0, 0, 255), (255, 255, 255, 128)]
        let t = PNG.texterkennung(breite: 2, hoehe: 1, farben: farben, pixel: [1, 0])
        #expect(t.breite == 4 && t.hoehe == 2 && t.pixel == [1, 1, 0, 0, 1, 1, 0, 0])
        #expect(t.farben.map(\.r) == [255, 0, 255, 127] && t.farben.allSatisfy { $0.a == 255 && $0.r == $0.g && $0.g == $0.b })
        let png = PNG.palette(breite: 2, hoehe: 1, farben: farben, pixel: [1, 0], ocr: true)
        // IHDR: 4 x 2
        #expect(Array(png[16..<24]) == [0, 0, 0, 4, 0, 0, 0, 2])

        // Mit Rand (Server-Sitzung 51): das erste Weiss der Palette (hier das Durchsichtige), das Bild in der Mitte
        let r = PNG.texterkennung(breite: 2, hoehe: 1, farben: farben, pixel: [1, 0], rand: 1)
        #expect(r.breite == 6 && r.hoehe == 4 && r.farben.count == 4)
        let w: UInt8 = 0
        // Ohne Weiss in der Palette (helle Schrift wird schwarz): angehaengt
        let ohneWeiss = PNG.texterkennung(breite: 1, hoehe: 1, farben: [(255, 255, 255, 255)], pixel: [0], rand: 1)
        #expect(ohneWeiss.farben.count == 2 && ohneWeiss.farben[1].r == 255 && ohneWeiss.pixel[0] == 1 && ohneWeiss.pixel[5] == 0 && ohneWeiss.farben[0].r == 0)
        #expect(r.pixel == [w, w, w, w, w, w,
                            w, 1, 1, 0, 0, w,
                            w, 1, 1, 0, 0, w,
                            w, w, w, w, w, w])
        let mitRand = PNG.palette(breite: 2, hoehe: 1, farben: farben, pixel: [1, 0], ocr: true, rand: 16)
        #expect(Array(mitRand[16..<24]) == [0, 0, 0, 36, 0, 0, 0, 34])
        // Volle Palette: kein Platz fuer eine neue Farbe, der Rand nimmt die hellste
        let voll = (0..<256).map { i -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) in (UInt8(i), UInt8(i), UInt8(i), 255) }
        let v = PNG.texterkennung(breite: 1, hoehe: 1, farben: voll, pixel: [200], rand: 2)
        #expect(v.farben.count == 256 && v.farben[Int(v.pixel[0])].r == 255 && v.pixel[2 * 6 + 2] == 200)
        // Ueber der Grenze gekappt
        #expect(PNG.texterkennung(breite: 1, hoehe: 1, farben: farben, pixel: [1], rand: 1000).breite == 2 + 2 * PNG.hoechstensRand)
    }

    /// `?rand=` nur mit `darstellung=ocr` und nur 0 bis 64; das Bild waechst um zweimal den Rand.
    @Test func bildMitRandUeberHTTP() async throws {
        // VobSub in Matroska, im Test erzeugt (die Testmedien fehlen auf dem CI-Runner)
        try await HTTPTests.mitServer(quelle: { q in try schreibe(q + "/Bildprobe.mkv", FuzzLeserTests.untertitelMKV(algo: 0)) }) { u in
            let d = try #require(u.ids["Bildprobe.mkv"])
            let liste = try await HTTPTests.curl(u, "/api/v1/dateien/\(d)/untertitel")
            let spur = try #require(((try? JSONSerialization.jsonObject(with: Data(liste.koerper)) as? [String: Any])?["eintraege"] as? [[String: Any]])?
                .first?["spur"] as? Int, "\(String(decoding: liste.koerper, as: UTF8.self))")
            let pfad = "/api/v1/dateien/\(d)/untertitel/\(spur)/bilder/"
            let plan = try await HTTPTests.curl(u, "/api/v1/dateien/\(d)/untertitel/\(spur)?format=bilder")
            guard plan.status == 200, let nummer = (try? JSONSerialization.jsonObject(with: Data(plan.koerper)) as? [String: Any])
                .flatMap({ ($0["eintraege"] as? [[String: Any]])?.first?["nummer"] as? Int }) else {
                Issue.record("Zeitplan: \(plan.status)"); return
            }
            func masse(_ a: HTTPTests.Antwort) -> [UInt8] { Array(a.koerper[16..<24]) }
            func zahl(_ b: ArraySlice<UInt8>) -> Int { b.reduce(0) { $0 << 8 | Int($1) } }
            let ocr = try await HTTPTests.curl(u, pfad + "\(nummer)?darstellung=ocr")
            let rand = try await HTTPTests.curl(u, pfad + "\(nummer)?darstellung=ocr&rand=16")
            #expect(ocr.status == 200 && rand.status == 200)
            let o = masse(ocr), r = masse(rand)
            #expect(zahl(r[0..<4]) == zahl(o[0..<4]) + 32 && zahl(r[4..<8]) == zahl(o[4..<8]) + 32)
            #expect(try await HTTPTests.curl(u, pfad + "\(nummer)?rand=16").status == 400)
            #expect(try await HTTPTests.curl(u, pfad + "\(nummer)?darstellung=ocr&rand=65").status == 400)
            #expect(try await HTTPTests.curl(u, pfad + "\(nummer)?darstellung=ocr&rand=-1").status == 400)
        }
    }

    @Test func webvttPruefen() throws {
        #expect(throws: (any Error).self) { try Katalog.webvttPruefen([0xFF, 0xFE] + Array("WEBVTT\n".utf8), dauer: nil) }
        #expect(throws: (any Error).self) { try Katalog.webvttPruefen(Array("WEBVTT\n\n00:00:02.000 --> 00:00:03.000\nb\n\n00:00:01.000 --> 00:00:04.000\na\n".utf8), dauer: nil) }
        let mitBOM = try Katalog.webvttPruefen([0xEF, 0xBB, 0xBF] + Array("WEBVTT\r\n\r\n00:00:01.000 --> 00:00:02.000\r\nx\r\n".utf8), dauer: 10)
        #expect(mitBOM.hasPrefix("WEBVTT"))
        #expect(Katalog.zeit("01:02:03.500") == 3723.5 && Katalog.zeit("02:03.250") == 123.25 && Katalog.zeit("1:60.000") == nil)
    }
}
