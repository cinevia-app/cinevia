import FilmhortProtokoll
import Foundation

/// Auftrag `hintergrundbild` (Server-Sitzung 73, docs/umwandler.md 12): ein Standbild aus der eigenen Fassung als
/// Hintergrund, wenn der Abgleich keinen hat. Der Server nennt in `parameter.stellen` Byte-Bereiche zwischen 15 und 75 %
/// der Laufzeit (`quelle` ist `/dateien/{id}/stream` oder `/titelstrom`), bei Matroska dazu `kopf` (Datei bis zum ersten
/// Cluster; Kopf und Bereich zusammen sind eine lesbare MKV), `hdr` (`pq`, `hlg`) und `breite` (1920).
///
/// Je Stelle laedt der Umwandler den Bereich und laesst ffmpeg ein Bild waehlen (`thumbnail`), auf quadratische Pixel
/// und hoechstens `breite` skalieren und als PPM ausgeben (HDR mit 16 Bit). Alles Weitere rechnet er selbst, damit es
/// nicht vom ffmpeg-Bau abhaengt (zscale fehlt oft): HDR nach SDR (PQ- bzw. HLG-Kurve, BT.2020 nach BT.709, Hable-Kurve
/// auf die Helligkeit, Farbe im Verhaeltnis mitgefuehrt), die Letterbox ueber alle Kandidaten gemeinsam (eine Zeile oder
/// Spalte am Rand ist Balken, wenn sie in jedem Kandidaten dunkel ist; ein einzelnes dunkles Bild schneidet so nicht
/// falsch), dann je Kandidat im Ausschnitt Helligkeit und Schaerfe (mittlerer Betrag des Laplace-Operators). Zu dunkle,
/// zu helle und unscharfe fallen weg, vom Rest gewinnt der schaerfste. ffmpeg schneidet zu und schreibt das JPEG.
enum Hintergrundbild {
    /// Mittlere Helligkeit (0...255) im Ausschnitt, unter der ein Bild zu dunkel ist (wie die Schwelle des Vorschaubilds,
    /// YAVG 40 im Bereich 16 bis 235), und ueber der es fast weiss ist.
    static let dunkel = 28.0
    static let hell = 225.0
    /// Schaerfe: absolut mindestens, und mindestens dieser Anteil des schaerfsten Kandidaten.
    static let schaerfeMindestens = 1.5
    static let schaerfeAnteil = 0.35
    /// Ein Bild, das im Ganzen flacher ist, stimmt bei der Letterbox nicht mit (grau dekodiertes Bild ohne Referenz,
    /// Schwarzbild mit einem Logo): es koennte die Balken sonst verdecken.
    static let flach = 0.75
    /// Zeilen und Spalten am Rand mit mittlerer Helligkeit darunter sind Balken (wenn in jedem Kandidaten).
    static let balken = 20.0
    /// Belichtung und Spitze (Nits) der Tonkurve fuer HDR.
    static let belichtung = 3.0
    static let spitze = 1000.0

    struct Stelle: Equatable, Sendable {
        var anteil: Double?
        var sekunde: Double?
        var von: Int
        var bis: Int
    }

    /// Ein Bild in 8 Bit RGB, Zeile fuer Zeile.
    struct Bild: Sendable {
        var breite: Int
        var hoehe: Int
        var rgb: [UInt8]

        /// Helligkeit je Pixel (BT.709).
        var luma: [Float] {
            var y = [Float](repeating: 0, count: breite * hoehe)
            rgb.withUnsafeBufferPointer { p in
                for i in 0..<(breite * hoehe) {
                    y[i] = 0.2126 * Float(p[3 * i]) + 0.7152 * Float(p[3 * i + 1]) + 0.0722 * Float(p[3 * i + 2])
                }
            }
            return y
        }
    }

    struct Ausschnitt: Equatable, Sendable, CustomStringConvertible {
        var breite: Int, hoehe: Int, x: Int, y: Int
        var description: String { "\(breite)x\(hoehe)+\(x)+\(y)" }
    }

    /// Bewertung eines Kandidaten.
    struct Wertung: Sendable, Equatable {
        var helligkeit: Double
        var schaerfe: Double
        var grund: String?
    }

    /// Was der Umwandler genommen hat (Log und `?sekunde=`).
    struct Wahl: Sendable {
        var stelle: Stelle
        var wertung: Wertung
        var ausschnitt: Ausschnitt?
        var eingang: (breite: Int, hoehe: Int)
        var kandidaten: Int
        var verworfen: [String]

        var beschreibung: String {
            var t: [String] = []
            if let a = stelle.anteil { t.append("Stelle \(Int((a * 100).rounded())) %") }
            if let z = ausschnitt { t.append("Balken weg (\(eingang.breite)x\(eingang.hoehe) -> \(z.breite)x\(z.hoehe))") }
            t.append("Helligkeit \(Int(wertung.helligkeit.rounded())), Schaerfe \(String(format: "%.1f", wertung.schaerfe))")
            t.append("\(kandidaten) Kandidaten" + (verworfen.isEmpty ? "" : ", verworfen: " + verworfen.joined(separator: ", ")))
            return t.joined(separator: ", ")
        }
    }

    static func stellen(_ p: [String: JSONWert]) -> [Stelle] {
        Array((p["stellen"]?.liste ?? []).compactMap { s -> Stelle? in
            guard let von = s["von"]?.ganz, let bis = s["bis"]?.ganz, bis > von, von >= 0 else { return nil }
            return Stelle(anteil: s["anteil"]?.zahl, sekunde: s["sekunde"]?.zahl, von: von, bis: bis)
        }.prefix(12))
    }

    // MARK: ffmpeg

    /// Ein Bild aus dem Bereich: typischstes von bis zu 12 (`thumbnail`), quadratische Pixel, hoechstens `breite` breit,
    /// PPM (8 Bit, bei HDR 16 Bit ohne Umrechnung der Kurve; BT.2020-Matrix fuer YUV nach RGB).
    static func argumente(eingabe: String, ausgabe: String, breite: Int, hdr: Bool) -> [String] {
        let matrix = hdr ? ":in_color_matrix=bt2020" : ""
        return ["-nostdin", "-hide_banner", "-v", "error", "-probesize", "32M", "-analyzeduration", "20M", "-fflags", "+genpts+discardcorrupt",
                "-y", "-i", eingabe, "-map", "0:v:0", "-an", "-sn", "-dn",
                "-vf", "thumbnail=12,scale=w=trunc(iw*sar/2)*2:h=ih\(matrix),scale=w='min(\(breite),iw)':h=-2:flags=lanczos\(matrix),setsar=1,"
                    + "format=\(hdr ? "rgb48be" : "rgb24")",
                "-frames:v", "1", "-c:v", "ppm", "-f", "image2", ausgabe]
    }

    /// Zuschneiden und als JPEG schreiben.
    static func jpegArgumente(eingabe: String, ausgabe: String, ausschnitt: Ausschnitt?) -> [String] {
        let crop = ausschnitt.map { "crop=\($0.breite):\($0.hoehe):\($0.x):\($0.y)," } ?? ""
        return ["-nostdin", "-hide_banner", "-v", "error", "-y", "-i", eingabe, "-vf", crop + "format=yuvj420p",
                "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "2", "-f", "image2", ausgabe]
    }

    // MARK: PPM

    /// P6 mit Maxwert bis 65535; 16 Bit sind big-endian. Liefert Breite, Hoehe, Maxwert und den Beginn der Pixel.
    static func ppmKopf(_ d: [UInt8]) -> (breite: Int, hoehe: Int, max: Int, start: Int)? {
        guard d.count > 2, d[0] == 0x50, d[1] == 0x36 else { return nil }
        var i = 2, zahlen: [Int] = []
        while zahlen.count < 3, i < d.count {
            while i < d.count, [0x20, 0x0A, 0x0D, 0x09].contains(d[i]) { i += 1 }
            if i < d.count, d[i] == 0x23 { while i < d.count, d[i] != 0x0A { i += 1 }; continue }
            var z = 0, ziffern = 0
            while i < d.count, (0x30...0x39).contains(d[i]) { z = z * 10 + Int(d[i] - 0x30); i += 1; ziffern += 1 }
            guard ziffern > 0 else { return nil }
            zahlen.append(z)
        }
        guard zahlen.count == 3, i < d.count, zahlen[0] > 0, zahlen[1] > 0, (1...65535).contains(zahlen[2]) else { return nil }
        let start = i + 1
        let bytes = zahlen[0] * zahlen[1] * 3 * (zahlen[2] > 255 ? 2 : 1)
        guard d.count >= start + bytes else { return nil }
        return (zahlen[0], zahlen[1], zahlen[2], start)
    }

    /// PPM lesen; `hdr` (`pq`, `hlg`) rechnet 16-Bit-Werte nach SDR um.
    static func lesen(_ d: [UInt8], hdr: String?) -> Bild? {
        guard let k = ppmKopf(d) else { return nil }
        let n = k.breite * k.hoehe * 3
        var rgb = [UInt8](repeating: 0, count: n)
        if k.max <= 255 {
            for i in 0..<n { rgb[i] = UInt8(min(255, Int(d[k.start + i]) * 255 / k.max)) }
            return Bild(breite: k.breite, hoehe: k.hoehe, rgb: rgb)
        }
        let m = Float(k.max)
        let karte = Tonkarte(hdr: hdr)
        d.withUnsafeBufferPointer { p in
            for px in 0..<(k.breite * k.hoehe) {
                let o = k.start + px * 6
                let r = Float(UInt16(p[o]) << 8 | UInt16(p[o + 1])) / m
                let g = Float(UInt16(p[o + 2]) << 8 | UInt16(p[o + 3])) / m
                let b = Float(UInt16(p[o + 4]) << 8 | UInt16(p[o + 5])) / m
                let (x, y, z) = karte.sdr(r, g, b)
                rgb[3 * px] = x; rgb[3 * px + 1] = y; rgb[3 * px + 2] = z
            }
        }
        return Bild(breite: k.breite, hoehe: k.hoehe, rgb: rgb)
    }

    static func ppmSchreiben(_ b: Bild) -> [UInt8] {
        Array("P6\n\(b.breite) \(b.hoehe)\n255\n".utf8) + b.rgb
    }

    // MARK: HDR nach SDR

    /// Kurven fuer PQ (SMPTE ST 2084) und HLG (ARIB STD-B67), ohne Kurve wie 8 Bit.
    struct Tonkarte: Sendable {
        var hdr: String?
        // PQ
        static let m1: Float = 0.1593017578125, m2: Float = 78.84375, c1: Float = 0.8359375, c2: Float = 18.8515625, c3: Float = 18.6875
        // HLG
        static let a: Float = 0.17883277, b: Float = 0.28466892, c: Float = 0.55991073

        /// Signal 0...1 nach Licht in Nits.
        func nits(_ e: Float) -> Float {
            switch hdr {
            case "pq":
                let p = powf(max(e, 0), 1 / Self.m2)
                return powf(max(p - Self.c1, 0) / (Self.c2 - Self.c3 * p), 1 / Self.m1) * 10000
            case "hlg":
                let s = e <= 0.5 ? e * e / 3 : (expf((e - Self.c) / Self.a) + Self.b) / 12
                return s * 1000
            default:
                return powf(max(e, 0), 2.4) * 100
            }
        }

        static func hable(_ x: Float) -> Float {
            let a: Float = 0.15, b: Float = 0.5, c: Float = 0.1, d: Float = 0.2, e: Float = 0.02, f: Float = 0.3
            return (x * (a * x + c * b) + d * e) / (x * (a * x + b) + d * f) - e / f
        }

        static let weiss = hable(Float(belichtung * spitze / 100))

        /// sRGB-Kurve (linear 0...1 nach Signal 0...1).
        static func srgb(_ l: Float) -> Float {
            l <= 0.0031308 ? 12.92 * l : 1.055 * powf(l, 1 / 2.4) - 0.055
        }

        func sdr(_ r: Float, _ g: Float, _ b: Float) -> (UInt8, UInt8, UInt8) {
            var (lr, lg, lb) = (nits(r), nits(g), nits(b))
            if hdr == "hlg" {
                // Systemgamma 1,2 auf die Helligkeit der Szene (OOTF bei 1000 Nits)
                let ys = (0.2627 * lr + 0.6780 * lg + 0.0593 * lb) / 1000
                let f = ys > 0 ? powf(ys, 0.2) : 0
                lr *= f; lg *= f; lb *= f
            }
            // BT.2020 nach BT.709 (linear)
            let r7 = max(0, 1.6605 * lr - 0.5876 * lg - 0.0728 * lb)
            let g7 = max(0, -0.1246 * lr + 1.1329 * lg - 0.0083 * lb)
            let b7 = max(0, -0.0182 * lr - 0.1006 * lg + 1.1187 * lb)
            let y = 0.2126 * r7 + 0.7152 * g7 + 0.0722 * b7
            guard y > 0 else { return (0, 0, 0) }
            // Tonkurve auf die Helligkeit, Farben im Verhaeltnis (keine ausgewaschenen Farben)
            let ziel = Self.hable(Float(belichtung) * y / 100) / Self.weiss
            var (x1, x2, x3) = (r7 * ziel / y, g7 * ziel / y, b7 * ziel / y)
            let m = max(x1, x2, x3)
            if m > 1 {
                // ueber Weiss: zur Helligkeit hin entsaettigen statt den Farbton zu kippen
                let t = (m - 1) / max(m - ziel, 1e-6)
                x1 += (ziel - x1) * t; x2 += (ziel - x2) * t; x3 += (ziel - x3) * t
            }
            func q(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (Self.srgb(min(max(v, 0), 1)) * 255).rounded()))) }
            return (q(x1), q(x2), q(x3))
        }
    }

    // MARK: Auswerten

    /// Mittlere Helligkeit je Zeile und je Spalte.
    static func profile(_ y: [Float], breite: Int, hoehe: Int) -> (zeilen: [Float], spalten: [Float]) {
        var z = [Float](repeating: 0, count: hoehe), s = [Float](repeating: 0, count: breite)
        for r in 0..<hoehe {
            var summe: Float = 0
            for c in 0..<breite { let v = y[r * breite + c]; summe += v; s[c] += v }
            z[r] = summe / Float(breite)
        }
        for c in 0..<breite { s[c] /= Float(hoehe) }
        return (z, s)
    }

    /// Gemeinsame Letterbox: vom Rand her die Zeilen (Spalten), die in jedem Kandidaten dunkel sind, plus 2 Pixel
    /// Sicherheit; gerade Masse. Nil, wenn nichts zu schneiden ist oder der Rest zu klein waere (unter 30 % der Hoehe
    /// oder der halben Breite: dann sind alle Kandidaten dunkel, nicht die Balken).
    static func ausschnitt(_ profile: [(zeilen: [Float], spalten: [Float])], breite: Int, hoehe: Int) -> Ausschnitt? {
        guard !profile.isEmpty else { return nil }
        func dunkel(_ i: Int, _ zeile: Bool) -> Bool { profile.allSatisfy { Double(zeile ? $0.zeilen[i] : $0.spalten[i]) < balken } }
        var oben = 0, unten = hoehe, links = 0, rechts = breite
        while oben < hoehe, dunkel(oben, true) { oben += 1 }
        while unten > oben, dunkel(unten - 1, true) { unten -= 1 }
        while links < breite, dunkel(links, false) { links += 1 }
        while rechts > links, dunkel(rechts - 1, false) { rechts -= 1 }
        if oben > 0 { oben += 2 }
        if unten < hoehe { unten -= 2 }
        if links > 0 { links += 2 }
        if rechts < breite { rechts -= 2 }
        oben += oben % 2; links += links % 2
        let h = (unten - oben) / 2 * 2, w = (rechts - links) / 2 * 2
        guard h * 10 >= hoehe * 3, w * 2 >= breite else { return nil }
        guard hoehe - h > 8 || breite - w > 8 else { return nil }
        return Ausschnitt(breite: w, hoehe: h, x: links, y: oben)
    }

    /// Helligkeit und Schaerfe im Ausschnitt (jedes zweite Pixel; Schaerfe: mittlerer Betrag des Laplace-Operators).
    static func wertung(_ y: [Float], breite: Int, hoehe: Int, ausschnitt a: Ausschnitt?) -> Wertung {
        let x0 = a?.x ?? 0, y0 = a?.y ?? 0, w = a?.breite ?? breite, h = a?.hoehe ?? hoehe
        var hell: Double = 0, lap: Double = 0, n = 0, m = 0
        var r = y0 + 1
        while r < y0 + h - 1 {
            var c = x0 + 1
            while c < x0 + w - 1 {
                let i = r * breite + c
                let v = y[i]
                hell += Double(v); n += 1
                lap += Double(abs(4 * v - y[i - 1] - y[i + 1] - y[i - breite] - y[i + breite])); m += 1
                c += 2
            }
            r += 2
        }
        return Wertung(helligkeit: n > 0 ? hell / Double(n) : 0, schaerfe: m > 0 ? lap / Double(m) : 0)
    }

    /// Welche Kandidaten bleiben (dunkel, hell, unscharf mit Grund) und welcher gewinnt (der schaerfste).
    static func waehlen(_ w: [Wertung]) -> (gewinner: Int?, wertungen: [Wertung]) {
        let maxS = w.filter { $0.helligkeit >= dunkel && $0.helligkeit <= hell }.map(\.schaerfe).max() ?? 0
        let r = w.map { x -> Wertung in
            var x = x
            if x.helligkeit < dunkel { x.grund = "dunkel" }
            else if x.helligkeit > hell { x.grund = "hell" }
            else if x.schaerfe < schaerfeMindestens || x.schaerfe < schaerfeAnteil * maxS { x.grund = "unscharf" }
            return x
        }
        let g = r.indices.filter { r[$0].grund == nil }.max { r[$0].schaerfe < r[$1].schaerfe }
        return (g, r)
    }

    // MARK: Ablauf

    @discardableResult
    static func ausfuehren(_ a: Arbeit, ffmpeg: String, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws -> Wahl {
        guard let server = a.server, let p = a.auftrag.parameter, let quelle = p["quelle"]?.text else {
            throw DienstFehler.auftrag("hintergrundbild ohne parameter.quelle (Server zu alt?)")
        }
        let liste = stellen(p)
        guard !liste.isEmpty else { throw DienstFehler.auftrag("hintergrundbild ohne parameter.stellen") }
        let breite = min(1920, max(320, p["breite"]?.ganz ?? 1920))
        let hdr = p["hdr"]?.text
        let fm = FileManager.default
        var reste: [String] = []
        defer { for r in reste { try? fm.removeItem(atPath: r) } }
        // Matroska: der Kopf bis zum ersten Cluster einmal
        var kopf: Data?
        if let k = p["kopf"], let von = k["von"]?.ganz, let bis = k["bis"]?.ganz, bis > von {
            let pfad = a.ausgabe + ".kopf"
            reste.append(pfad)
            fortschritt(0, "Kopf laden")
            try await server.bereichLaden(quelle, von: von, bis: bis, nach: pfad)
            kopf = try Data(contentsOf: URL(fileURLWithPath: pfad))
        }
        let endung = p["format"]?.text == "mkv" ? "mkv" : p["format"]?.text == "mpeg_ps" ? "mpg" : "ts"
        var bilder: [(stelle: Stelle, pfad: String, y: [Float])] = []
        var groesse: (breite: Int, hoehe: Int)?
        var fehler: [String] = []
        for (i, s) in liste.enumerated() {
            let name = s.anteil.map { "\(Int(($0 * 100).rounded())) %" } ?? "\(i + 1)"
            let anteil = Double(i) / Double(liste.count) * 0.85
            let stueck = a.ausgabe + ".\(i).\(endung)", ppm = a.ausgabe + ".\(i).ppm", sdr = a.ausgabe + ".\(i).sdr.ppm"
            reste += [stueck, stueck + ".teil", ppm, sdr]
            fortschritt(anteil, "Bereich laden (\(name))")
            if let kopf {
                let roh = stueck + ".roh"
                reste.append(roh)
                try await server.bereichLaden(quelle, von: s.von, bis: s.bis, nach: roh)
                var d = kopf
                d.append(try Data(contentsOf: URL(fileURLWithPath: roh)))
                try d.write(to: URL(fileURLWithPath: stueck))
                try? fm.removeItem(atPath: roh)
            } else {
                try await server.bereichLaden(quelle, von: s.von, bis: s.bis, nach: stueck)
            }
            fortschritt(anteil + 0.4 / Double(liste.count), "Bild ziehen (\(name))")
            let e = try await Unterprozess(ffmpeg, argumente(eingabe: stueck, ausgabe: ppm, breite: breite, hdr: hdr != nil)).lauf()
            try Task.checkCancellation()
            try? fm.removeItem(atPath: stueck)
            guard e.status == 0, let d = fm.contents(atPath: ppm), let b = lesen(Array(d), hdr: hdr) else {
                fehler.append("\(name): ffmpeg \(e.status) \(e.fehlertext.suffix(200))")
                continue
            }
            try? fm.removeItem(atPath: ppm)
            if let g = groesse, g.breite != b.breite || g.hoehe != b.hoehe { fehler.append("\(name): andere Groesse"); continue }
            groesse = (b.breite, b.hoehe)
            try Data(ppmSchreiben(b)).write(to: URL(fileURLWithPath: sdr))
            bilder.append((s, sdr, b.luma))
        }
        guard let g = groesse, !bilder.isEmpty else {
            throw DienstFehler.programm("kein Bild entstanden: \(fehler.prefix(3).joined(separator: "; "))")
        }
        fortschritt(0.9, "Auswerten")
        let waehler = bilder.filter { wertung($0.y, breite: g.breite, hoehe: g.hoehe, ausschnitt: nil).schaerfe >= flach }
        let aus = ausschnitt(waehler.map { profile($0.y, breite: g.breite, hoehe: g.hoehe) }, breite: g.breite, hoehe: g.hoehe)
        let (gewinner, wertungen) = waehlen(bilder.map { wertung($0.y, breite: g.breite, hoehe: g.hoehe, ausschnitt: aus) })
        let verworfen = zip(bilder, wertungen).compactMap { b, w in
            w.grund.map { "\(b.stelle.anteil.map { "\(Int(($0 * 100).rounded())) %" } ?? "?") \($0)" }
        }
        guard let gi = gewinner else {
            throw DienstFehler.programm("kein brauchbares Standbild (\(verworfen.joined(separator: ", ")))")
        }
        let w = aus.map { $0.breite } ?? g.breite, h = aus.map { $0.hoehe } ?? g.hoehe
        guard w > h else { throw DienstFehler.programm("Standbild nicht quer (\(w)x\(h))") }
        fortschritt(0.95, "JPEG schreiben")
        try? fm.removeItem(atPath: a.ausgabe)
        let j = try await Unterprozess(ffmpeg, jpegArgumente(eingabe: bilder[gi].pfad, ausgabe: a.ausgabe, ausschnitt: aus)).lauf()
        guard j.status == 0, fm.fileExists(atPath: a.ausgabe) else {
            throw DienstFehler.programm("ffmpeg \(j.status) beim JPEG: \(j.fehlertext.suffix(300))")
        }
        let wahl = Wahl(stelle: bilder[gi].stelle, wertung: wertungen[gi], ausschnitt: aus, eingang: g, kandidaten: bilder.count, verworfen: verworfen)
        a.hintergrundGewaehlt?(wahl)
        return wahl
    }
}
