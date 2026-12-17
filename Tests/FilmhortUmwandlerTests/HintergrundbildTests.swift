import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_umwandler

private let ffmpeg = Unterprozess.suchen("ffmpeg")

/// Auftrag `hintergrundbild` (Server-Sitzung 73): Tonkurve, PPM, gemeinsame Letterbox, Auswahl.
@Suite("Hintergrundbild im Umwandler", .timeLimit(.minutes(3)))
struct HintergrundbildUmwandlerTests {
    typealias HB = Hintergrundbild

    /// Licht in Nits nach PQ-Signal (inverse Kurve), fuer Pruefwerte.
    static func pq(_ nits: Double) -> Float {
        let m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875
        let y = pow(nits / 10000, m1)
        return Float(pow((c1 + c2 * y) / (1 + c3 * y), m2))
    }

    @Test func pqKurveUndTonkarte() {
        let k = HB.Tonkarte(hdr: "pq")
        // Hin und zurueck
        for n in [0.5, 18.0, 100.0, 1000.0, 4000.0] { #expect(abs(Double(k.nits(Self.pq(n))) - n) / n < 0.01, "\(n)") }
        let schwarz = k.sdr(0, 0, 0)
        #expect(schwarz == (0, 0, 0))
        // Graustufen: steigend, 100 Nits deutlich hell, aber nicht ausgebrannt; 18 Nits Mittelgrau
        let grau = [1.0, 18.0, 100.0, 203.0, 1000.0, 4000.0].map { n -> Int in let p = Self.pq(n); return Int(k.sdr(p, p, p).0) }
        // bis zur Spitze (1000 Nits) streng steigend, darueber Weiss
        #expect(grau == grau.sorted() && Set(grau.prefix(5)).count == 5 && grau[4] == 255, "\(grau)")
        #expect((90...135).contains(grau[1]) && (170...215).contains(grau[2]) && grau[5] >= 240, "\(grau)")
        // Grau bleibt grau
        let g = k.sdr(Self.pq(100), Self.pq(100), Self.pq(100))
        #expect(g.0 == g.1 && g.1 == g.2)
        // Satte Farbe (BT.709-Rot in BT.2020 umgerechnet) bleibt satt: keine ausgewaschenen Farben
        let r = (0.6274 * 100.0, 0.0691 * 100.0, 0.0164 * 100.0)
        let rot = k.sdr(Self.pq(r.0), Self.pq(r.1), Self.pq(r.2))
        #expect(rot.0 > 150 && rot.1 < 40 && rot.2 < 40, "\(rot)")
    }

    @Test func hlgKurve() {
        let k = HB.Tonkarte(hdr: "hlg")
        #expect(k.nits(0) == 0 && abs(k.nits(1) - 1000) < 1)
        // Referenzweiss (75 % Signal) wird hell, Schwarz bleibt schwarz
        let w = k.sdr(0.75, 0.75, 0.75)
        #expect(w.0 > 150 && w.0 == w.1, "\(w)")
        #expect(k.sdr(0, 0, 0) == (0, 0, 0))
    }

    @Test func ppm() {
        let acht = Array("P6\n# Kommentar\n2 1\n255\n".utf8) + [255, 0, 0, 0, 0, 255]
        let b = HB.lesen(acht, hdr: nil)
        #expect(b?.breite == 2 && b?.hoehe == 1 && b?.rgb == [255, 0, 0, 0, 0, 255])
        // 16 Bit ohne HDR: auf 8 Bit
        let sechzehn = Array("P6 1 1 65535\n".utf8) + [0xFF, 0xFF, 0x80, 0x00, 0x00, 0x00]
        #expect(HB.lesen(sechzehn, hdr: nil)?.rgb.first == 255)
        #expect(HB.ppmKopf(Array("P5 1 1 255\n".utf8) + [0]) == nil)
        #expect(HB.ppmKopf(Array("P6 4 4 255\n".utf8) + [0, 0]) == nil)   // zu kurz
        let zurueck = HB.lesen(HB.ppmSchreiben(HB.Bild(breite: 1, hoehe: 1, rgb: [1, 2, 3])), hdr: nil)
        #expect(zurueck?.rgb == [1, 2, 3])
    }

    static func profil(breite: Int, hoehe: Int, balken: Int, inhalt: Float) -> (zeilen: [Float], spalten: [Float]) {
        let z = (0..<hoehe).map { $0 < balken || $0 >= hoehe - balken ? Float(2) : inhalt }
        let s = [Float](repeating: inhalt * Float(hoehe - 2 * balken) / Float(hoehe), count: breite)
        return (z, s)
    }

    @Test func gemeinsameLetterbox() {
        let w = 1920, h = 1080
        let hell = Self.profil(breite: w, hoehe: h, balken: 140, inhalt: 100)
        let dunkel = Self.profil(breite: w, hoehe: h, balken: 140, inhalt: 6)   // Nachtszene: alles unter der Balkenschwelle
        let a = HB.ausschnitt([hell, dunkel, hell], breite: w, hoehe: h)
        #expect(a == HB.Ausschnitt(breite: 1920, hoehe: 796, x: 0, y: 142), "\(String(describing: a))")
        // nur dunkle Kandidaten: nicht schneiden (sonst bliebe zu wenig)
        #expect(HB.ausschnitt([dunkel, dunkel], breite: w, hoehe: h) == nil)
        // keine Balken
        #expect(HB.ausschnitt([Self.profil(breite: w, hoehe: h, balken: 0, inhalt: 90)], breite: w, hoehe: h) == nil)
        #expect(HB.ausschnitt([], breite: w, hoehe: h) == nil)
    }

    @Test func auswahl() {
        let w: [HB.Wertung] = [
            .init(helligkeit: 10, schaerfe: 9), .init(helligkeit: 240, schaerfe: 9), .init(helligkeit: 100, schaerfe: 1.0),
            .init(helligkeit: 120, schaerfe: 6), .init(helligkeit: 90, schaerfe: 2), .init(helligkeit: 80, schaerfe: 4),
        ]
        let (g, r) = HB.waehlen(w)
        #expect(g == 3)
        #expect(r.map(\.grund) == ["dunkel", "hell", "unscharf", nil, "unscharf", nil])
        #expect(HB.waehlen([.init(helligkeit: 5, schaerfe: 3)]).gewinner == nil)
    }

    @Test func wertungSchaerfe() {
        // Schachbrett ist scharf, Flaeche nicht
        let w = 64, h = 64
        let brett = (0..<(w * h)).map { i -> Float in ((i % w) / 4 + (i / w) / 4) % 2 == 0 ? 20 : 200 }
        let flaeche = [Float](repeating: 110, count: w * h)
        let a = HB.wertung(brett, breite: w, hoehe: h, ausschnitt: nil), b = HB.wertung(flaeche, breite: w, hoehe: h, ausschnitt: nil)
        #expect(a.schaerfe > 10 && b.schaerfe == 0 && abs(b.helligkeit - 110) < 0.01)
    }

    @Test func argumente() {
        let sdr = HB.argumente(eingabe: "e.mkv", ausgabe: "a.ppm", breite: 1920, hdr: false).joined(separator: " ")
        #expect(sdr.contains("thumbnail=12") && sdr.contains("rgb24") && !sdr.contains("bt2020") && sdr.contains("min(1920,iw)"))
        let hdr = HB.argumente(eingabe: "e.mkv", ausgabe: "a.ppm", breite: 1920, hdr: true).joined(separator: " ")
        #expect(hdr.contains("rgb48be") && hdr.contains("in_color_matrix=bt2020"))
        let j = HB.jpegArgumente(eingabe: "a.ppm", ausgabe: "b.jpg", ausschnitt: .init(breite: 1920, hoehe: 800, x: 0, y: 140)).joined(separator: " ")
        #expect(j.contains("crop=1920:800:0:140") && j.contains("mjpeg"))
        let stellen = HB.stellen(["stellen": .liste([.objekt(["von": .ganz(0), "bis": .ganz(10), "anteil": .zahl(0.15)]), .objekt(["von": .ganz(5), "bis": .ganz(5)])])])
        #expect(stellen == [HB.Stelle(anteil: 0.15, sekunde: nil, von: 0, bis: 10)])
    }

    /// Mit echtem ffmpeg: ein Testbild 2,39:1 mit Balken in 16:9, als MKV; das PPM des Umwandlers hat die Groesse, die
    /// Letterbox wird gefunden, das JPEG ist quer.
    @Test(.enabled(if: ffmpeg != nil))
    func mitFFmpeg() async throws {
        let ff = try #require(ffmpeg)
        let tmp = NSTemporaryDirectory() + "hintergrund-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let film = tmp + "/film.mkv"
        let e = try await Unterprozess(ff, ["-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1280x536:rate=24:duration=2",
                                            "-vf", "pad=1280:720:0:92:black", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-y", film]).lauf()
        try #require(e.status == 0, "\(e.fehlertext)")
        let ppm = tmp + "/a.ppm"
        let d = try await Unterprozess(ff, HB.argumente(eingabe: film, ausgabe: ppm, breite: 1920, hdr: false)).lauf()
        try #require(d.status == 0, "\(d.fehlertext)")
        let b = try #require(HB.lesen(Array(try Data(contentsOf: URL(fileURLWithPath: ppm))), hdr: nil))
        #expect(b.breite == 1280 && b.hoehe == 720)
        let y = b.luma
        let a = try #require(HB.ausschnitt([HB.profile(y, breite: b.breite, hoehe: b.hoehe)], breite: b.breite, hoehe: b.hoehe))
        #expect(a.y >= 92 && a.y <= 96 && a.hoehe >= 528 && a.hoehe <= 536 && a.breite == 1280, "\(a)")
        let w = HB.wertung(y, breite: b.breite, hoehe: b.hoehe, ausschnitt: a)
        #expect(w.helligkeit > HB.dunkel && w.schaerfe > HB.schaerfeMindestens, "\(w)")
        let sdr = tmp + "/b.ppm", jpg = tmp + "/c.jpg"
        try Data(HB.ppmSchreiben(b)).write(to: URL(fileURLWithPath: sdr))
        let j = try await Unterprozess(ff, HB.jpegArgumente(eingabe: sdr, ausgabe: jpg, ausschnitt: a)).lauf()
        #expect(j.status == 0 && FileManager.default.fileExists(atPath: jpg))
    }
}
