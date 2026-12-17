import Foundation
import FilmhortProtokoll

/// Bilduntertitel als Zeitplan mit PNG-Bildern (`format=bilder`, Server-Sitzung 26, Auftrag 20 Punkt 3).
///
/// VobSub (DVD): jedes Paket ist eine SPU mit 2-Bit-Lauflaengenbild in zwei Halbbildern und einer
/// Befehlsfolge (Start, Stopp, Farben aus der 16er-Palette der Spur, Deckkraft, Lage). Die Palette und
/// die Bezugsgroesse stehen im `.idx`-Kopf in CodecPrivate (`size:`, `palette:` als RGB). Der Zeitplan
/// braucht nur die Befehle; das Bild wird erst bei `/bilder/{nummer}` dekodiert.
enum Bilduntertitel {
    struct Farbe: Equatable { var r: UInt8, g: UInt8, b: UInt8, a: UInt8 }

    /// Ein SPU-Paket ohne Bild: Zeiten in ns ab Dateibeginn.
    struct Anzeige: Equatable {
        var nummer: Int
        var start: Int64
        var ende: Int64
        var x: Int, y: Int, breite: Int, hoehe: Int
        var erzwungen: Bool
        /// Farben fuer die Pixelwerte 0...3
        var farben: [Farbe]
        /// Versatz der beiden Halbbilder im Paket
        var oben: Int, unten: Int
        /// Ende der Bilddaten (Beginn der Befehle)
        var datenEnde: Int
    }

    struct Kopf: Equatable {
        var breite = 720, hoehe = 576
        var palette: [(UInt8, UInt8, UInt8)] = Kopf.standardPalette
        static func == (a: Kopf, b: Kopf) -> Bool { a.breite == b.breite && a.hoehe == b.hoehe && a.palette.elementsEqual(b.palette, by: ==) }
        /// Ohne `palette:` Grautoene, damit man ueberhaupt etwas sieht
        static let standardPalette: [(UInt8, UInt8, UInt8)] = (0..<16).map { i in let v = UInt8(i * 17); return (v, v, v) }
    }

    /// `size: 720x576` und `palette: 000000, ffffff, ...` aus dem `.idx`-Kopf.
    static func kopf(_ codecPrivate: [UInt8]?) -> Kopf {
        var k = Kopf()
        for zeile in String(decoding: codecPrivate ?? [], as: UTF8.self).split(whereSeparator: \.isNewline) {
            let z = zeile.ohneRand(" \t")
            if z.lowercased().hasPrefix("size:") {
                let teile = z.dropFirst(5).ohneRand(" \t").lowercased().split(separator: "x")
                if teile.count == 2, let b = Int(teile[0].ohneRand(" \t")), let h = Int(teile[1].ohneRand(" \t")),
                   (1...8192).contains(b), (1...8192).contains(h) { (k.breite, k.hoehe) = (b, h) }
            } else if z.lowercased().hasPrefix("palette:") {
                let farben = z.dropFirst(8).split(separator: ",").compactMap { teil -> (UInt8, UInt8, UInt8)? in
                    guard let v = UInt32(teil.ohneRand(" \t"), radix: 16) else { return nil }
                    return (UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF))
                }
                if farben.count == 16 { k.palette = farben }
            }
        }
        return k
    }

    static func be16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }

    /// Groesstes Bild (Server-Sitzung 28): je Seite 4096, zusammen 2^23 Bildpunkte (UHD passt). Dekoder und
    /// PNG halten je Bildpunkt einige Bytes; ein PGS-Objekt von 65535x65535 haette 4 GB verlangt.
    static let hoechstensSeite = 4096, hoechstensFlaeche = 1 << 23

    /// VobSub hoechstens 2^21 Bildpunkte: DVDs haben 720x576, aus Blu-rays umgesetzte VobSub 1920x1080.
    static let hoechstensFlaecheSPU = 1 << 21

    static func passt(_ breite: Int, _ hoehe: Int, flaeche: Int = hoechstensFlaeche) -> Bool {
        breite > 0 && hoehe > 0 && breite <= hoechstensSeite && hoehe <= hoechstensSeite && breite * hoehe <= flaeche
    }

    /// Hoechstens so viele Befehlsfolgen je SPU (DVDs haben zwei oder drei); jede wird bis zum Ende gelesen.
    static let hoechstensFolgen = 16

    /// SPU-Verzoegerung (1024/90000 s) in ns.
    static func verzoegerung(_ v: Int) -> Int64 { Int64(v) * 1024 * 100_000 / 9 }

    /// Befehle eines SPU-Pakets; `nil`, wenn es kein Bild zeigt (nur Stopp, kaputt, leere Flaeche).
    /// Stopp 0xFFFF heisst unbekannt (so schreibt ffmpeg Untertitel ohne Ende); das Ende liegt hoechstens
    /// beim `naechster` Paket, das die Anzeige ersetzt.
    static func anzeige(_ e: Untertitel.Eintrag, nummer: Int, kopf: Kopf, naechster: Int64? = nil) -> Anzeige? {
        let d = e.daten
        guard d.count >= 4 else { return nil }
        let groesse = min(d.count, be16(d, 0))
        var o = be16(d, 2)
        guard o >= 4, o + 4 <= groesse else { return nil }
        var start: Int64?, stopp: Int64?
        var erzwungen = false
        var p = [0, 0, 0, 0], alpha = [0, 0, 0, 0]
        var x1 = 0, x2 = -1, y1 = 0, y2 = -1, oben = 0, unten = 0, hatLage = false, hatBild = false
        var besucht = Set<Int>()
        while besucht.count < hoechstensFolgen, besucht.insert(o).inserted, o + 4 <= groesse {
            let zeit = verzoegerung(be16(d, o))
            let naechste = be16(d, o + 2)
            var i = o + 4
            befehle: while i < groesse {
                let c = d[i]
                i += 1
                switch c {
                case 0x00: erzwungen = true; start = start ?? zeit
                case 0x01: start = start ?? zeit
                case 0x02 where be16(d, o) != 0xFFFF: stopp = stopp ?? zeit
                case 0x02: break
                case 0x03:
                    guard i + 2 <= groesse else { break befehle }
                    p = [Int(d[i + 1] & 0xF), Int(d[i + 1] >> 4), Int(d[i] & 0xF), Int(d[i] >> 4)]
                    i += 2
                case 0x04:
                    guard i + 2 <= groesse else { break befehle }
                    alpha = [Int(d[i + 1] & 0xF), Int(d[i + 1] >> 4), Int(d[i] & 0xF), Int(d[i] >> 4)]
                    i += 2
                case 0x05:
                    guard i + 6 <= groesse else { break befehle }
                    x1 = Int(d[i]) << 4 | Int(d[i + 1]) >> 4
                    x2 = Int(d[i + 1] & 0xF) << 8 | Int(d[i + 2])
                    y1 = Int(d[i + 3]) << 4 | Int(d[i + 4]) >> 4
                    y2 = Int(d[i + 4] & 0xF) << 8 | Int(d[i + 5])
                    hatLage = true
                    i += 6
                case 0x06:
                    guard i + 4 <= groesse else { break befehle }
                    oben = be16(d, i)
                    unten = be16(d, i + 2)
                    hatBild = true
                    i += 4
                case 0x07:
                    guard i + 2 <= groesse else { break befehle }
                    i += be16(d, i)
                default: break befehle   // 0xFF und Unbekanntes: Ende der Folge
                }
            }
            if naechste == o { break }
            o = naechste
        }
        let breite = x2 - x1 + 1, hoehe = y2 - y1 + 1
        let datenEnde = be16(d, 2)
        guard hatLage, hatBild, passt(breite, hoehe, flaeche: hoechstensFlaecheSPU),
              oben >= 4, unten >= 4, oben < datenEnde, unten < datenEnde, alpha.contains(where: { $0 > 0 }) else { return nil }
        let farben = (0..<4).map { v in
            let (r, g, b) = kopf.palette[p[v]]
            return Farbe(r: r, g: g, b: b, a: UInt8(alpha[v] * 17))
        }
        let s = e.start + (start ?? 0)
        let ende = min(stopp.map { e.start + $0 } ?? e.ende, naechster ?? .max)
        return Anzeige(nummer: nummer, start: s, ende: max(s, ende), x: x1, y: y1, breite: breite, hoehe: hoehe,
                       erzwungen: erzwungen, farben: farben, oben: oben, unten: unten, datenEnde: datenEnde)
    }

    /// Alle Anzeigen einer VobSub-Spur; `nummer` ist der Index des Pakets in der Spur.
    static func vobsub(_ s: Untertitel.Spur) -> (kopf: Kopf, anzeigen: [Anzeige]) {
        let k = kopf(s.codecPrivate)
        let e = s.eintraege
        return (k, e.indices.compactMap { anzeige(e[$0], nummer: $0, kopf: k, naechster: $0 + 1 < e.count ? e[$0 + 1].start : nil) })
    }

    /// Lauflaengen der beiden Halbbilder: Codes aus 1 bis 4 Nibbles, Lauf `v >> 2`, Farbe `v & 3`, Lauf 0
    /// bis Zeilenende; jede Zeile beginnt auf einer Bytegrenze. Pixelwerte 0...3.
    static func pixel(_ a: Anzeige, _ d: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: a.breite * a.hoehe)
        let ende = min(d.count, a.datenEnde)
        for (feld, versatz) in [(0, a.oben), (1, a.unten)] {
            var nibble = versatz * 2
            func lies() -> Int? {
                guard nibble / 2 < ende else { return nil }
                let b = d[nibble / 2]
                defer { nibble += 1 }
                return Int(nibble % 2 == 0 ? b >> 4 : b & 0xF)
            }
            var y = feld
            zeilen: while y < a.hoehe {
                var x = 0
                while x < a.breite {
                    var v = 0, t = 1
                    while v < t && t <= 0x40 {
                        guard let n = lies() else { break zeilen }
                        v = v << 4 | n
                        t <<= 2
                    }
                    let farbe = UInt8(v & 3)
                    let lauf = v < 4 ? a.breite - x : min(v >> 2, a.breite - x)
                    if farbe != 0 { for i in 0..<lauf { out[y * a.breite + x + i] = farbe } }
                    x += lauf
                }
                if nibble % 2 == 1 { nibble += 1 }
                y += 2
            }
        }
        return out
    }

    /// PNG einer Anzeige (Palettenbild mit Deckkraft).
    static func png(_ a: Anzeige, _ e: Untertitel.Eintrag, ocr: Bool = false, rand: Int = 0) -> [UInt8] {
        PNG.palette(breite: a.breite, hoehe: a.hoehe, farben: a.farben.map { ($0.r, $0.g, $0.b, $0.a) }, pixel: pixel(a, e.daten), ocr: ocr, rand: rand)
    }

    static func istPGS(_ s: Untertitel.Spur) -> Bool { s.codecID == "S_HDMV/PGS" }

    /// Zeitplan fuer `format=bilder` (VobSub oder PGS); Zeiten in Sekunden.
    /// `anhang`: Abfrage fuer jede Bild-URL (`?winkel=2`), damit das Bild aus demselben Strom kommt.
    static func zeitplan(_ s: Untertitel.Spur, spur: Int, basis: String, anhang: String = "") -> UntertitelBilder {
        func eintrag(_ n: Int, _ start: Int64, _ ende: Int64, _ x: Int, _ y: Int, _ b: Int, _ h: Int, _ erzwungen: Bool) -> UntertitelBilder.Eintrag {
            .init(nummer: n, start: sekunden(start), ende: sekunden(ende), bild: "\(basis)/\(n)\(anhang)", x: x, y: y, breite: b, hoehe: h,
                  erzwungen: erzwungen ? true : nil)
        }
        if istPGS(s) {
            let (aufloesung, anzeigen) = PGS.anzeigen(s, bild: -1)
            return UntertitelBilder(spur: spur, aufloesung: aufloesung, eintraege: anzeigen.map {
                eintrag($0.nummer, $0.start, $0.ende, $0.x, $0.y, $0.breite, $0.hoehe, $0.erzwungen)
            })
        }
        let (k, anzeigen) = vobsub(s)
        return UntertitelBilder(spur: spur, aufloesung: Aufloesung(breite: k.breite, hoehe: k.hoehe), eintraege: anzeigen.map {
            eintrag($0.nummer, $0.start, $0.ende, $0.x, $0.y, $0.breite, $0.hoehe, $0.erzwungen)
        })
    }

    /// PNG des Blocks `nummer`; nil, wenn er kein Bild zeigt. `ocr`: fuer die Texterkennung (`PNG.texterkennung`).
    static func png(_ s: Untertitel.Spur, nummer: Int, ocr: Bool = false, rand: Int = 0) -> [UInt8]? {
        guard nummer >= 0, nummer < s.eintraege.count else { return nil }
        if istPGS(s) {
            // Paletten und Objekte koennen aus frueheren Bloecken stammen: bis zur Nummer lesen
            let teil = Untertitel.Spur(codecID: s.codecID, codecPrivate: s.codecPrivate, sprache: s.sprache, eintraege: Array(s.eintraege[...nummer]))
            return PGS.anzeigen(teil, bild: nummer).anzeigen.last.flatMap { $0.nummer == nummer ? PGS.png($0, ocr: ocr, rand: rand) : nil }
        }
        let e = s.eintraege[nummer]
        return anzeige(e, nummer: nummer, kopf: kopf(s.codecPrivate)).map { png($0, e, ocr: ocr, rand: rand) }
    }

    /// ns in Sekunden auf Millisekunden gerundet.
    static func sekunden(_ ns: Int64) -> Double { Double((max(0, ns) + 500_000) / 1_000_000) / 1000 }

    /// Fertige PNGs (je Datei, Groesse, Aenderungszeit, Spur, Nummer), hoechstens 4 MB.
    actor Bilder: Zwischenablage {
        static let hoechstensBytes = 4 << 20
        private var eintraege: [(schluessel: String, png: [UInt8])] = []
        private var bytes = 0
        private var zuletzt = Anfragegrenze.uhr()
        func png(_ schluessel: String, _ machen: () -> [UInt8]?) -> [UInt8]? {
            zuletzt = Anfragegrenze.uhr()
            if let i = eintraege.firstIndex(where: { $0.schluessel == schluessel }) {
                let e = eintraege.remove(at: i)
                eintraege.append(e)
                return e.png
            }
            guard let neu = machen() else { return nil }
            eintraege.append((schluessel, neu))
            bytes += neu.count
            while bytes > Self.hoechstensBytes, eintraege.count > 1 { bytes -= eintraege.removeFirst().png.count }
            return neu
        }

        func speicherstaende(jetzt: Double) -> [Speicherstand] {
            [Speicherstand(name: "untertitel_bilder", eintraege: eintraege.count, bytes: bytes + eintraege.count * Speicher.jeEintrag,
                           grenzeBytes: Self.hoechstensBytes, leerlauf: eintraege.isEmpty ? nil : jetzt - zuletzt)]
        }

        func leeren(nachLeerlauf sekunden: Double, jetzt: Double) -> Int {
            guard !eintraege.isEmpty, jetzt - zuletzt >= sekunden else { return 0 }
            let r = bytes + eintraege.count * Speicher.jeEintrag
            eintraege = []
            bytes = 0
            return r
        }
    }
}
