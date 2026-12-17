import FilmhortProtokoll

/// PGS (Blu-ray) als Bilder (Server-Sitzung 26). Jeder Matroska-Block ist ein Display Set aus Segmenten
/// (Typ, Laenge 16 Bit): PCS 0x16 (Groesse, Objekte mit Lage, erzwungen, Ausschnitt), WDS 0x17, PDS
/// 0x14 (Palette: Eintrag, Y, Cr, Cb, Alpha), ODS 0x15 (Objekt in Teilen, Lauflaengen mit 8-Bit-Farben),
/// END 0x80. Paletten und Objekte gelten weiter, bis ein neues sie ersetzt (Epoche); ein Display Set mit
/// Objekten zeigt sie, das naechste Display Set beendet die Anzeige.
enum PGS {
    struct Objekt: Equatable {
        var breite = 0, hoehe = 0
        var daten: [UInt8] = []
    }

    struct Teil: Equatable {
        /// Lage auf der Videoflaeche
        var x: Int, y: Int
        /// Ausschnitt des Objekts
        var ax: Int, ay: Int, breite: Int, hoehe: Int
        var objekt: Objekt
    }

    struct Anzeige: Equatable {
        var nummer: Int
        var start: Int64
        var ende: Int64
        var x: Int, y: Int, breite: Int, hoehe: Int
        var erzwungen: Bool
        var palette: [Bilduntertitel.Farbe]
        var teile: [Teil]
    }

    static func be16(_ d: ArraySlice<UInt8>, _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }

    /// YCbCr (begrenzter Bereich) nach RGB; BT.709 ab 720 Zeilen, sonst BT.601.
    static func rgb(y: UInt8, cr: UInt8, cb: UInt8, a: UInt8, hd: Bool) -> Bilduntertitel.Farbe {
        let l = 1.164 * (Double(y) - 16), u = Double(cb) - 128, v = Double(cr) - 128
        let (r, g, b) = hd ? (l + 1.793 * v, l - 0.213 * u - 0.533 * v, l + 2.112 * u)
            : (l + 1.596 * v, l - 0.392 * u - 0.813 * v, l + 2.017 * u)
        func k(_ x: Double) -> UInt8 { UInt8(max(0, min(255, x.rounded()))) }
        return .init(r: k(r), g: k(g), b: k(b), a: a)
    }

    /// Alle Anzeigen; `nummer` ist der Index des Blocks in der Spur. Groesse aus der ersten PCS.
    /// `bild`: nur fuer diese Nummer Palette und Objektdaten behalten (PNG); sonst tragen die Anzeigen nur
    /// Lage und Groesse, damit der Zeitplan einer Spur mit vielen Paletten nicht je Anzeige 1 KB haelt.
    static func anzeigen(_ s: Untertitel.Spur, bild: Int? = nil) -> (aufloesung: Aufloesung, anzeigen: [Anzeige]) {
        var aufloesung: Aufloesung?
        var paletten: [Int: [Bilduntertitel.Farbe]] = [:]
        var objekte: [Int: Objekt] = [:]
        var r: [Anzeige] = []
        for (n, e) in s.eintraege.enumerated() {
            let d = e.daten[...]
            var i = 0
            // Fortsetzungen eines Objekts nur im selben Display Set (Server-Sitzung 28): sonst wuechse ein
            // Objekt ueber viele Bloecke, und jede Anzeige davor hielte eine eigene Kopie
            var begonnen = Set<Int>()
            var pcs: (paletteId: Int, teile: [(id: Int, x: Int, y: Int, erzwungen: Bool, ausschnitt: (Int, Int, Int, Int)?)])?
            while i + 3 <= d.count {
                let typ = d[i], laenge = be16(d, i + 1)
                let a = i + 3, ende = min(d.count, a + laenge)
                let seg = d[a..<ende]
                switch typ {
                case 0x16 where seg.count >= 11:
                    let b = be16(seg, a), h = be16(seg, a + 2)
                    if aufloesung == nil, b > 0, h > 0 { aufloesung = Aufloesung(breite: b, hoehe: h) }
                    if seg[a + 7] & 0xC0 != 0 { objekte = [:]; paletten = [:] }   // Epochenbeginn oder Erholungspunkt
                    var teile: [(id: Int, x: Int, y: Int, erzwungen: Bool, ausschnitt: (Int, Int, Int, Int)?)] = []
                    var j = a + 11
                    for _ in 0..<Int(seg[a + 10]) {
                        guard j + 8 <= ende else { break }
                        let flags = seg[j + 3]
                        var ausschnitt: (Int, Int, Int, Int)?
                        if flags & 0x80 != 0, j + 16 <= ende { ausschnitt = (be16(seg, j + 8), be16(seg, j + 10), be16(seg, j + 12), be16(seg, j + 14)) }
                        teile.append((be16(seg, j), be16(seg, j + 4), be16(seg, j + 6), flags & 0x40 != 0, ausschnitt))
                        j += flags & 0x80 != 0 ? 16 : 8
                    }
                    pcs = (Int(seg[a + 9]), teile)
                case 0x14 where seg.count >= 2:
                    let hd = (aufloesung?.hoehe ?? 1080) >= 720
                    var p = paletten[Int(seg[a])] ?? [Bilduntertitel.Farbe](repeating: .init(r: 0, g: 0, b: 0, a: 0), count: 256)
                    var j = a + 2
                    while j + 5 <= ende {
                        p[Int(seg[j])] = rgb(y: seg[j + 1], cr: seg[j + 2], cb: seg[j + 3], a: seg[j + 4], hd: hd)
                        j += 5
                    }
                    paletten[Int(seg[a])] = p
                case 0x15 where seg.count >= 4:
                    let id = be16(seg, a), folge = seg[a + 3]
                    if folge & 0x80 != 0 {
                        guard seg.count >= 11 else { break }
                        let o = Objekt(breite: be16(seg, a + 7), hoehe: be16(seg, a + 9), daten: Array(seg[(a + 11)...]))
                        guard Bilduntertitel.passt(o.breite, o.hoehe) else { objekte[id] = nil; break }
                        objekte[id] = o
                        begonnen.insert(id)
                    } else if begonnen.contains(id) {
                        objekte[id]?.daten += seg[(a + 4)...]
                    }
                default: break
                }
                i = ende
            }
            guard let pcs, !pcs.teile.isEmpty, let palette = paletten[pcs.paletteId] else { continue }
            let teile: [Teil] = pcs.teile.compactMap { t in
                guard let o = objekte[t.id], o.breite > 0, o.hoehe > 0 else { return nil }
                let (ax, ay, b, h) = t.ausschnitt ?? (0, 0, o.breite, o.hoehe)
                guard ax >= 0, ay >= 0, b > 0, h > 0, ax + b <= o.breite, ay + h <= o.hoehe else { return nil }
                return Teil(x: t.x, y: t.y, ax: ax, ay: ay, breite: b, hoehe: h, objekt: o)
            }
            guard !teile.isEmpty else { continue }
            let x0 = teile.map(\.x).min()!, y0 = teile.map(\.y).min()!
            let x1 = teile.map { $0.x + $0.breite }.max()!, y1 = teile.map { $0.y + $0.hoehe }.max()!
            guard Bilduntertitel.passt(x1 - x0, y1 - y0) else { continue }
            // Ende: der naechste Block (der die Anzeige leert oder ersetzt), sonst das Blockende
            let ende = n + 1 < s.eintraege.count ? s.eintraege[n + 1].start : e.ende
            let mitBild = bild == nil || bild == n
            r.append(Anzeige(nummer: n, start: e.start, ende: max(e.start, ende), x: x0, y: y0, breite: x1 - x0, hoehe: y1 - y0,
                             erzwungen: pcs.teile.contains(where: \.erzwungen), palette: mitBild ? palette : [],
                             teile: mitBild ? teile : []))
        }
        return (aufloesung ?? Aufloesung(breite: 1920, hoehe: 1080), r)
    }

    /// Lauflaengen eines Objekts: Byte != 0 ein Bildpunkt; 0, dann 0 Zeilenende, 00LLLLLL L mal 0,
    /// 01LLLLLL LLLLLLLL L mal 0, 10LLLLLL C L mal C, 11LLLLLL LLLLLLLL C L mal C.
    static func pixel(_ o: Objekt) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: o.breite * o.hoehe)
        let d = o.daten
        var i = 0, x = 0, y = 0
        func setze(_ farbe: UInt8, _ n: Int) {
            guard y < o.hoehe else { return }
            let lauf = min(n, o.breite - x)
            if farbe != 0, lauf > 0 { for k in 0..<lauf { out[y * o.breite + x + k] = farbe } }
            x += max(0, lauf)
        }
        while i < d.count, y < o.hoehe {
            let b = d[i]; i += 1
            if b != 0 { setze(b, 1); continue }
            guard i < d.count else { break }
            let f = d[i]; i += 1
            if f == 0 { x = 0; y += 1; continue }
            var n = Int(f & 0x3F)
            if f & 0x40 != 0 { guard i < d.count else { break }; n = n << 8 | Int(d[i]); i += 1 }
            var farbe: UInt8 = 0
            if f & 0x80 != 0 { guard i < d.count else { break }; farbe = d[i]; i += 1 }
            setze(farbe, n)
        }
        return out
    }

    /// PNG der Anzeige: alle Teile in ihr Rechteck; zwischen den Teilen ein durchsichtiger Eintrag der
    /// Palette. Die Palette ist auf die benutzten Eintraege gekuerzt.
    static func png(_ a: Anzeige, ocr: Bool = false, rand: Int = 0) -> [UInt8] {
        var palette = a.palette
        let leer = palette.firstIndex { $0.a == 0 } ?? 255
        palette[leer].a = 0
        var bild = [UInt8](repeating: UInt8(leer), count: a.breite * a.hoehe)
        for t in a.teile {
            let p = pixel(t.objekt)
            for zy in 0..<t.hoehe {
                let quelle = (t.ay + zy) * t.objekt.breite + t.ax, ziel = (t.y - a.y + zy) * a.breite + t.x - a.x
                for zx in 0..<t.breite { bild[ziel + zx] = p[quelle + zx] }
            }
        }
        let hoechster = Int(bild.max() ?? 0)
        return PNG.palette(breite: a.breite, hoehe: a.hoehe, farben: palette[0...hoechster].map { ($0.r, $0.g, $0.b, $0.a) }, pixel: bild, ocr: ocr, rand: rand)
    }
}
