import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_umwandler

/// Ausfuehrer fuer `untertitel_erkennen` ohne tesseract: das Bild `bild-<n>` hat den Text aus `texte[n]`.
struct Leser: Ausfuehrer {
    var texte: [Int: String]
    let sprachen = Merkliste()
    var faehigkeiten: Koennen { Koennen(arten: [.untertitelErkennen], video: [], audio: []) }
    func brauchtDatei(_ art: AuftragArt) -> Bool { false }
    func ausfuehren(_ a: Arbeit, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws {
        throw DienstFehler.auftrag("nur erkennen")
    }
    func erkennen(bild: String, sprache: String) async throws -> String {
        sprachen.dazu(sprache)
        let inhalt = String(decoding: try Data(contentsOf: URL(fileURLWithPath: bild)), as: UTF8.self)
        guard inhalt.hasPrefix("bild-"), let n = Int(inhalt.dropFirst(5).split(separator: "?").first ?? "") else {
            throw DienstFehler.programm("unbekanntes Bild \(inhalt)")
        }
        guard let t = texte[n] else { throw DienstFehler.programm("tesseract: kaputt") }
        return t
    }
}

/// `untertitel_erkennen` im Umwandler (Server-Sitzung 46, docs/untertitel-ocr.md): Zeitplan, Bilder mit
/// `darstellung=ocr`, WebVTT an den Server; tesseract nur hier.
@Suite("Umwandler: Untertitel erkennen", .serialized, .timeLimit(.minutes(3)))
struct TexterkennungTests {
    static func auftrag() -> Auftrag {
        Auftrag(id: "auf-1", art: .untertitelErkennen, status: .laeuft, titelId: "tit-1", dateiId: "dat-1",
                parameter: ["spur": .ganz(3), "sprache": .text("ger"), "tesseract_sprache": .text("deu"), "format": .text("pgs")],
                angelegtAm: "2026-11-11T12:00:00Z")
    }

    static func plan(_ winkel: String = "") -> UntertitelBilder {
        let b = "/api/v1/dateien/dat-1/untertitel/3/bilder"
        return UntertitelBilder(spur: 3, aufloesung: Aufloesung(breite: 1920, hoehe: 1080), eintraege: [
            .init(nummer: 1, start: 1, ende: 3.5, bild: "\(b)/1\(winkel)", x: 400, y: 900, breite: 1100, hoehe: 120),
            .init(nummer: 2, start: 4, ende: 6, bild: "\(b)/2\(winkel)", x: 600, y: 60, breite: 700, hoehe: 80),
            .init(nummer: 3, start: 7, ende: 7, bild: "\(b)/3\(winkel)", x: 400, y: 900, breite: 1100, hoehe: 120),
            .init(nummer: 4, start: 9, ende: 10, bild: "\(b)/4\(winkel)", x: 400, y: 900, breite: 1100, hoehe: 120),
        ])
    }

    @Test func erkennenUndAbliefern() async throws {
        try await DienstTests.mitOrdner { v in
            let x = Attrappe(auftrag: Self.auftrag(), datei: DienstTests.datei("Filme/Film (2020).mkv", groesse: 10), original: Data())
            x.zeitplan = Self.plan("?winkel=2")
            x.zeitplan503 = 1
            let leser = Leser(texte: [1: "Hallo <Welt> & mehr\n\n\u{0C}", 2: "  SCHILD  \n", 3: "Kurz", 4: " \n\u{0C}"])
            try await DienstTests.mitServer(x) { url in
                try await DienstTests.dienst(url, v, leser).lauf(einmal: true)
            }
            #expect(x.abholungen.first.flatMap { ($0["kann"] as? [String: Any])?["arten"] as? [String] } == ["untertitel_erkennen"])
            #expect(x.bilder == (1...4).map { "/api/v1/dateien/dat-1/untertitel/3/bilder/\($0)?winkel=2&darstellung=ocr&rand=24" })
            #expect(Set(leser.sprachen.alle) == ["deu"])
            let vtt = String(decoding: try #require(x.hochgeladen), as: UTF8.self)
            #expect(vtt == """
                WEBVTT

                00:00:01.000 --> 00:00:03.500
                Hallo &lt;Welt> &amp; mehr

                00:00:04.000 --> 00:00:06.000 line:10%
                SCHILD

                00:00:07.000 --> 00:00:09.000
                Kurz

                """)
            // das Ergebnis schliesst den Auftrag ab: kein eigenes fertig, kein fehler
            #expect(!x.meldungen.contains { $0.status != .laeuft })
            #expect(x.vergeben?.status == .fertig)
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/arbeit").filter { !$0.hasPrefix(".") }.isEmpty)
        }
    }

    @Test func keinTextIstEinFehler() async throws {
        try await DienstTests.mitOrdner { v in
            let x = Attrappe(auftrag: Self.auftrag(), datei: DienstTests.datei("Filme/Film (2020).mkv", groesse: 10), original: Data())
            x.zeitplan = Self.plan()
            try await DienstTests.mitServer(x) { url in
                try await DienstTests.dienst(url, v, Leser(texte: [1: "\u{0C}", 2: "", 3: " "])).lauf(einmal: true)
            }
            #expect(x.hochgeladen == nil)
            // Bild 4 scheitert (tesseract), die anderen sind leer: der letzte Fehler geht an den Server
            #expect(x.meldungen.last?.status == .fehler && x.meldungen.last?.meldung?.contains("tesseract: kaputt") == true)

            let y = Attrappe(auftrag: Self.auftrag(), datei: DienstTests.datei("Filme/Film (2020).mkv", groesse: 10), original: Data())
            y.zeitplan = Self.plan()
            try await DienstTests.mitServer(y) { url in
                try await DienstTests.dienst(url, v, Leser(texte: [1: "", 2: "", 3: "", 4: ""])).lauf(einmal: true)
            }
            #expect(y.meldungen.last?.status == .fehler && y.meldungen.last?.meldung?.contains("kein Text erkannt") == true)
        }
    }

    @Test func ohneTesseractNichtAbholen() {
        #expect(!Werkzeuge(ffmpeg: "/x/ffmpeg", selbst: nil).faehigkeiten.arten.contains(.untertitelErkennen))
        // tesseract ohne Sprachdaten kann nichts
        #expect(!Werkzeuge(ffmpeg: nil, selbst: nil, tesseract: "/x/tesseract").faehigkeiten.arten.contains(.untertitelErkennen))
        let w = Werkzeuge(ffmpeg: nil, selbst: nil, tesseract: "/x/tesseract", tesseractSprachen: ["eng", "deu"])
        #expect(w.faehigkeiten.arten == [.untertitelErkennen] && !w.brauchtDatei(.untertitelErkennen))
        #expect(w.fehlt == ["ffmpeg"] && Werkzeuge(ffmpeg: "/x/ffmpeg", selbst: nil).fehlt == ["tesseract"])
    }

    /// Beim Start meldet der Umwandler tesseract mit Version und Sprachen (Server-Sitzung 59; am Pi 5.5.0 mit deu, eng).
    @Test func tesseractBeimStart() {
        #expect(Texterkennung.version("tesseract 5.5.0\n leptonica-1.84.1\n  libgif 5.2.2\n") == "tesseract 5.5.0")
        #expect(Texterkennung.version("Warnung\ntesseract 4.1.1\n") == "tesseract 4.1.1" && Texterkennung.version("") == nil)
        let w = Werkzeuge(ffmpeg: nil, selbst: nil, tesseract: "/usr/bin/tesseract", tesseractSprachen: ["eng", "deu"], tesseractVersion: "tesseract 5.5.0")
        #expect(w.tesseractMeldung == "tesseract 5.5.0 unter /usr/bin/tesseract, Sprachen deu, eng: untertitel_erkennen an")
        #expect(Werkzeuge(ffmpeg: nil, selbst: nil, tesseract: "/usr/bin/tesseract").tesseractMeldung?.hasSuffix("ohne Sprachdaten: untertitel_erkennen aus") == true)
        #expect(Werkzeuge(ffmpeg: "/x/ffmpeg", selbst: nil).tesseractMeldung?.hasPrefix("tesseract fehlt") == true)
    }

    /// Ohne tesseract nennt die normale Abholung `fehlt: ["tesseract"]` neben den Arten (docs/umwandler.md 11).
    @Test func fehltInDerAbholung() async throws {
        try await DienstTests.mitOrdner { v in
            let x = Attrappe(auftrag: Self.auftrag(), datei: DienstTests.datei("Filme/Film (2020).mkv", groesse: 10), original: Data())
            x.auftrag = nil
            try await DienstTests.mitServer(x) { url in
                try await DienstTests.dienst(url, v, Werkzeuge(ffmpeg: "/x/ffmpeg", selbst: nil)).lauf(einmal: true)
            }
            let ab = try #require(x.abholungen.first)
            #expect(ab["fehlt"] as? [String] == ["tesseract"])
            #expect(((ab["kann"] as? [String: Any])?["arten"] as? [String])?.contains("vorschaubild") == true)
        }
    }

    @Test func bausteine() {
        #expect(Texterkennung.sprachen("List of available languages in \"/usr/share/tesseract-ocr/5/tessdata/\" (3):\ndeu\neng\nosd\n") == ["deu", "eng"])
        #expect(Texterkennung.sprache("fra", vorhanden: ["deu", "eng"]) == "eng")
        #expect(Texterkennung.sprache("deu", vorhanden: ["deu", "eng"]) == "deu")
        #expect(Texterkennung.sprache("deu", vorhanden: ["spa"]) == "spa")
        #expect(Texterkennung.bereinigen(" a --> b \n\n c\u{0C}") == "a -> b\nc")
        #expect(Texterkennung.zeit(ms: 3_723_456) == "01:02:03.456")
        #expect(Texterkennung.bildpfad("/api/v1/dateien/dat-1/untertitel/3/bilder/7") == "/dateien/dat-1/untertitel/3/bilder/7?darstellung=ocr&rand=24")
        #expect(Texterkennung.argumente(bild: "b.png", sprache: "deu") == ["b.png", "stdout", "-l", "deu", "--psm", "11", "tsv"])
        // TSV: Woerter je Zeile, Zeilen unter der Mindestkonfidenz weg, ohne Kopf bleibt der Text
        let kopf = "level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext\n"
        let tsv = kopf + "1\t1\t0\t0\t0\t0\t0\t0\t600\t100\t-1\t\n"
            + "5\t1\t1\t1\t1\t1\t0\t0\t10\t10\t94.1\t-\n5\t1\t1\t1\t1\t2\t0\t0\t10\t10\t95\tKommst\n"
            + "5\t1\t1\t1\t1\t3\t0\t0\t10\t10\t93\tdu & ich?\n"
            + "5\t1\t2\t1\t1\t1\t0\t0\t10\t10\t9.5\tnl\n"
            + "4\t1\t3\t1\t1\t0\t0\t0\t10\t10\t-1\t\n5\t1\t3\t1\t1\t1\t0\t0\t10\t10\t96\tÄh,\n5\t1\t3\t1\t1\t2\t0\t0\t10\t10\t70\tnein.\n"
        #expect(Texterkennung.bereinigen(tsv) == "- Kommst du &amp; ich?\nÄh, nein.")
        #expect(Texterkennung.bereinigen(kopf + "5\t1\t1\t1\t1\t1\t0\t0\t10\t10\t9.5\tnl\n").isEmpty)
        #expect(Texterkennung.ausTSV("a\nb") == "a\nb")
        // Zeiten aufsteigend, auch wenn der Zeitplan es nicht ist
        #expect(Texterkennung.webvtt([.init(start: 5, ende: 6, text: "b"), .init(start: 1, ende: 2, text: "a")])
                == "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\na\n\n00:00:05.000 --> 00:00:06.000\nb\n")
    }

    /// Mit echtem tesseract, wenn er da ist (in der CI nicht; lokal `brew install tesseract tesseract-lang`): zwei
    /// Bilder mit `darstellung=ocr` aus der Textprobe (pruefen/werkzeuge/textprobe.py), ein Dialog mit grossen Umlauten
    /// am Anfang der zweiten Zeile und eine Flaeche ohne Schrift (mit `--psm 6` las tesseract dort "nl").
    @Test(.enabled(if: Unterprozess.suchen("tesseract") != nil)) func echterTesseract() async throws {
        let w = Werkzeuge.ermitteln(ffmpeg: nil)
        #expect(w.faehigkeiten.arten.contains(.untertitelErkennen))
        let bilder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Bilder").path
        if w.tesseractSprachen.contains("deu") {
            let dialog = Texterkennung.bereinigen(try await w.erkennen(bild: bilder + "/dialog.png", sprache: "deu"))
            #expect(dialog == "- Kommst du mit?\n- Äh, nein. Übermorgen.")
        }
        #expect(Texterkennung.bereinigen(try await w.erkennen(bild: bilder + "/flaeche.png", sprache: "eng")).isEmpty)
    }
}
