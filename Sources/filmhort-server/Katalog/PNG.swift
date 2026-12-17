/// PNG ohne zlib (Server-Sitzung 26, Bilduntertitel): Palettenbild (Farbtyp 3, 8 Bit) mit `tRNS` fuer
/// die Transparenz. Komprimiert mit Deflate in festen Huffman-Codes (RFC 1951 3.2.6) und einer einfachen
/// LZ77-Suche ueber eine Hash-Kette: Untertitelbilder sind fast ganz durchsichtig und bestehen aus langen
/// Laeufen, dafuer reicht das (ein 720x576-Bild mit einer Zeile Text unter 10 KB).
enum PNG {
    /// Groesster Rand fuer `texterkennung` (Bildpunkte je Seite).
    static let hoechstensRand = 64

    /// `pixel`: je Bildpunkt ein Index in `farben` (RGBA), zeilenweise. `ocr`: fuer die Texterkennung (`texterkennung`),
    /// `rand` nur dort.
    static func palette(breite: Int, hoehe: Int, farben: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)], pixel: [UInt8], ocr: Bool = false,
                        rand: Int = 0) -> [UInt8] {
        if ocr {
            let t = texterkennung(breite: breite, hoehe: hoehe, farben: farben, pixel: pixel, rand: rand)
            return palette(breite: t.breite, hoehe: t.hoehe, farben: t.farben, pixel: t.pixel)
        }
        precondition(pixel.count == breite * hoehe && !farben.isEmpty && farben.count <= 256)
        var roh: [UInt8] = []
        roh.reserveCapacity((breite + 1) * hoehe)
        for y in 0..<hoehe {
            roh.append(0)   // Filter: keiner
            roh += pixel[y * breite..<(y + 1) * breite]
        }
        var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        out += chunk("IHDR", be32(UInt32(breite)) + be32(UInt32(hoehe)) + [8, 3, 0, 0, 0])
        out += chunk("PLTE", farben.flatMap { [$0.r, $0.g, $0.b] })
        out += chunk("tRNS", farben.map(\.a))
        out += chunk("IDAT", zlib(roh))
        out += chunk("IEND", [])
        return out
    }

    /// Fuer die Texterkennung im Umwandler (`untertitel_erkennen`, Server-Sitzung 46, `?darstellung=ocr`): dunkle Schrift auf
    /// weissem, deckendem Grund in doppelter Groesse. Untertitel sind helle Schrift mit dunklem Rand auf Durchsichtigem;
    /// tesseract liest dunkle Schrift auf Weiss deutlich besser und braucht Zeichen von rund 30 Bildpunkten Hoehe (DVD:
    /// 15 bis 25). Je Farbe: Helligkeit mal Deckkraft, umgekehrt; der Rand (dunkel) und das Durchsichtige werden weiss.
    /// Nur die Palette und die Groesse aendern sich, kein Dekodieren ausser dem, was die PNGs ohnehin brauchen.
    /// `rand` (Server-Sitzung 51, `?rand=`): so viele weisse Bildpunkte je Seite um das doppelt so grosse Bild. Bilder von
    /// Blu-rays sind auf die Schrift zugeschnitten; tesseract verlor Zeichen, die den Rand beruehren ("here" statt "Where",
    /// der Punkt am Zeilenende). Fuer den Rand gilt das erste Weiss der Palette, sonst ein angehaengtes, bei voller Palette
    /// die hellste Farbe.
    static func texterkennung(breite: Int, hoehe: Int, farben: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)], pixel: [UInt8], rand: Int = 0)
        -> (breite: Int, hoehe: Int, farben: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)], pixel: [UInt8]) {
        var grau = farben.map { f -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) in
            let hell = (299 * Int(f.r) + 587 * Int(f.g) + 114 * Int(f.b)) / 1000 * Int(f.a) / 255
            let g = UInt8(255 - min(255, hell))
            return (g, g, g, 255)
        }
        let r = max(0, min(rand, hoechstensRand))
        var weiss = UInt8(0)
        if r > 0 {
            if let w = grau.firstIndex(where: { $0.r == 255 }) {
                weiss = UInt8(w)
            } else if grau.count < 256 {
                weiss = UInt8(grau.count)
                grau.append((255, 255, 255, 255))
            } else {
                weiss = UInt8(grau.indices.max { grau[$0].r < grau[$1].r }!)
            }
        }
        let b2 = breite * 2 + 2 * r, h2 = hoehe * 2 + 2 * r
        var neu = [UInt8](repeating: weiss, count: b2 * h2)
        for y in 0..<hoehe {
            for x in 0..<breite {
                let p = pixel[y * breite + x], z = (2 * y + r) * b2 + 2 * x + r
                neu[z] = p; neu[z + 1] = p
                neu[z + b2] = p; neu[z + b2 + 1] = p
            }
        }
        return (b2, h2, grau, neu)
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    static func chunk(_ typ: String, _ daten: [UInt8]) -> [UInt8] {
        let t = Array(typ.utf8)
        return be32(UInt32(daten.count)) + t + daten + be32(crc32(t + daten))
    }

    private static let crcTabelle: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d { c = crcTabelle[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    static func adler32(_ d: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for x in d { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        return b << 16 | a
    }

    /// zlib-Strom (RFC 1950): Kopf, Deflate, Adler-32.
    static func zlib(_ d: [UInt8]) -> [UInt8] { [0x78, 0x01] + deflate(d) + be32(adler32(d)) }

    // MARK: Deflate mit festen Codes

    private struct Bits {
        var out: [UInt8] = []
        var puffer: UInt32 = 0
        var anzahl: UInt32 = 0
        /// `n` Bits von `wert`, niedrigstes zuerst (Zusatzbits, Kopf).
        mutating func schreibe(_ wert: UInt32, _ n: UInt32) {
            puffer |= wert << anzahl
            anzahl += n
            while anzahl >= 8 { out.append(UInt8(puffer & 0xFF)); puffer >>= 8; anzahl -= 8 }
        }
        /// Huffman-Code: hoechstes Bit zuerst.
        mutating func code(_ c: UInt32, _ n: UInt32) {
            var r: UInt32 = 0
            for i in 0..<n where c & (1 << i) != 0 { r |= 1 << (n - 1 - i) }
            schreibe(r, n)
        }
        mutating func fertig() -> [UInt8] {
            if anzahl > 0 { out.append(UInt8(puffer & 0xFF)) }
            return out
        }
    }

    private static func literal(_ b: inout Bits, _ x: Int) {
        switch x {
        case 0...143: b.code(UInt32(0x30 + x), 8)
        case 144...255: b.code(UInt32(0x190 + x - 144), 9)
        case 256...279: b.code(UInt32(x - 256), 7)
        default: b.code(UInt32(0xC0 + x - 280), 8)
        }
    }

    private static let laengeBasis: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let laengeExtra: [UInt32] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let abstandBasis: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073,
                                              4097, 6145, 8193, 12289, 16385, 24577]
    private static let abstandExtra: [UInt32] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    private static func treffer(_ b: inout Bits, laenge: Int, abstand: Int) {
        var i = laengeBasis.count - 1
        while laengeBasis[i] > laenge { i -= 1 }
        literal(&b, 257 + i)
        b.schreibe(UInt32(laenge - laengeBasis[i]), laengeExtra[i])
        var j = abstandBasis.count - 1
        while abstandBasis[j] > abstand { j -= 1 }
        b.code(UInt32(j), 5)
        b.schreibe(UInt32(abstand - abstandBasis[j]), abstandExtra[j])
    }

    /// Ein Block mit festen Codes; LZ77 gierig ueber eine Hash-Kette (Fenster 32 KB, hoechstens 32
    /// Kandidaten je Stelle). Die Kette ist ein Ring ueber das Fenster wie in zlib: der Speicher bleibt
    /// fest (zwei mal 32 K Eintraege), auch fuer ein 4096x2048-Bild (Server-Sitzung 28).
    static func deflate(_ d: [UInt8]) -> [UInt8] {
        var b = Bits()
        b.schreibe(1, 1)   // letzter Block
        b.schreibe(1, 2)   // feste Codes
        let n = d.count
        let fenster = 1 << 15
        var kopf = [Int](repeating: -1, count: 1 << 15)
        var kette = [Int](repeating: -1, count: fenster)
        func hash(_ i: Int) -> Int { (Int(d[i]) << 10 ^ Int(d[i + 1]) << 5 ^ Int(d[i + 2])) & 0x7FFF }
        func merke(_ i: Int) {
            guard i + 2 < n else { return }
            let h = hash(i)
            kette[i & (fenster - 1)] = kopf[h]
            kopf[h] = i
        }
        var i = 0
        while i < n {
            var besteLaenge = 0, besterAbstand = 0
            if i + 2 < n {
                var k = kopf[hash(i)], versuche = 0
                let grenze = min(258, n - i)
                // k < i: ein ueberschriebener Ringeintrag zeigt nie hinter die Stelle
                while k >= 0, k < i, i - k <= 32768, versuche < 32 {
                    if d[k + besteLaenge < n ? k + besteLaenge : k] == d[i + besteLaenge < n ? i + besteLaenge : i] {
                        var l = 0
                        while l < grenze, d[k + l] == d[i + l] { l += 1 }
                        if l > besteLaenge { besteLaenge = l; besterAbstand = i - k; if l == grenze { break } }
                    }
                    k = kette[k & (fenster - 1)]
                    versuche += 1
                }
            }
            if besteLaenge >= 3 {
                treffer(&b, laenge: besteLaenge, abstand: besterAbstand)
                for j in i..<i + besteLaenge { merke(j) }
                i += besteLaenge
            } else {
                literal(&b, Int(d[i]))
                merke(i)
                i += 1
            }
        }
        literal(&b, 256)
        return b.fertig()
    }
}
