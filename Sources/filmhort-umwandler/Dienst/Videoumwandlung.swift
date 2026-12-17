import FilmhortProtokoll
import Foundation

/// Auftrag `video_umwandeln` (docs/umwandler.md 9): ein DVD-Titel als H.264 in MKV.
///
/// Der Server nennt in `parameter` alles aus der IFO (Ton, Untertitel, Farbtabelle, Kapitel, Abschnitte des
/// Titelstroms). Je Abschnitt (etwa 5 Minuten, an VOBU-Grenzen):
/// 1. den Byte-Bereich aus `GET /dateien/{id}/titelstrom` in den Arbeitsordner laden,
/// 2. die Untertitel-Sektoren (private stream 1, 0x20+n) selbst herauslesen (ffmpeg sieht Untertitel,
///    die spaet beginnen, beim Abtasten nicht, und kopiert sie ohne Farbtabelle),
/// 3. Video mit libx264 (High, CRF) und den Ton (AC-3, DTS, MPEG kopiert; LPCM als FLAC) mit ffmpeg
///    in `teil-k.mkv` rechnen.
/// Fugen (Server-Sitzung 16, Befund am Pi): Jeder Abschnitt wird mit `ueberlappung` Bytes davor und
/// danach geladen und am Zeitstempel geschnitten, nicht am Byte: die Grenze ist der erste Video-PTS ab
/// dem Byte `von` (bei einer VOBU das I-Bild), beide Nachbarn benutzen denselben Wert. Video endet mit
/// dem letzten Bild vor der Grenze, Ton (kopiert) mit dem letzten ganzen Rahmen davor; der naechste
/// Abschnitt beginnt genau dort (`-copyts`, `-ss`/`-to` am Ausgang), concat bekommt die Laenge aus
/// den Grenzen statt aus der Datei. Vorher endete der Ton mit einem Teilrahmen hinter dem letzten Bild,
/// die Dateilaenge war 0,24 s laenger, und jede Fuge hatte eine Zeitluecke und doppelte Ton-Zeitstempel.
/// Fertige Abschnitte bleiben im Arbeitsordner liegen; bricht der Umwandler ab (Strg-C, Neustart),
/// macht er beim selben Auftrag mit dem naechsten Abschnitt weiter. Am Ende: Abschnitte aneinander
/// (concat, ohne neu zu rechnen), Untertitel als VobSub (`.idx`/`.sub` mit der Farbtabelle), Kapitel
/// und Sprachen dazu.
enum Videoumwandlung {
    /// Bytes, die vor und nach einem Abschnitt mitgeladen werden (Ton liegt im Programmstrom bis etwa
    /// eine Sekunde neben dem Bild; offene GOPs brauchen das Bild davor).
    static let ueberlappung = 4 << 20
    struct Abschnitt: Sendable, Equatable { var von: Int; var bis: Int; var start: Double }
    struct Spur: Sendable, Equatable { var strom: Int; var codec: String; var sprache: String?; var erzwungen = false }

    struct Plan: Sendable {
        var abschnitte: [Abschnitt]
        var dauer: Double
        /// Bis hierhin rechnen (`nur_sekunden`, sonst `dauer`).
        var ziel: Double
        var ton: [Spur]
        var untertitel: [Spur]
        var farbtabelle: [String]
        var kapitel: [Double]
        var seitenverhaeltnis: String
        var bild: String
        var crf: Int
        var preset: String
        var breite = 720, hoehe = 576

        init(_ a: Auftrag) throws {
            guard let p = a.parameter, let ab = p["abschnitte"]?.liste, !ab.isEmpty else {
                throw DienstFehler.auftrag("parameter.abschnitte fehlt (Server zu alt?)")
            }
            abschnitte = ab.compactMap { x in
                guard let v = x["von"]?.ganz, let b = x["bis"]?.ganz else { return nil }
                return Abschnitt(von: v, bis: b, start: x["start"]?.zahl ?? 0)
            }
            let d = p["dauer"]?.zahl ?? 0
            dauer = d
            ziel = p["nur_sekunden"]?.zahl.map { min($0, d > 0 ? d : $0) } ?? d
            func spuren(_ l: [JSONWert]?) -> [Spur] {
                (l ?? []).compactMap { x in
                    x["strom"]?.ganz.map { Spur(strom: $0, codec: x["codec"]?.text ?? "", sprache: x["sprache"]?.text, erzwungen: x["erzwungen"] == .bool(true)) }
                }
            }
            ton = spuren(p["ton"]?.liste)
            untertitel = spuren(p["untertitel"]?.liste)
            farbtabelle = p["farbtabelle"]?.liste?.compactMap(\.text) ?? []
            kapitel = p["kapitel"]?.liste?.compactMap(\.zahl) ?? []
            seitenverhaeltnis = p["seitenverhaeltnis"]?.text ?? "4:3"
            bild = p["bild"]?.text ?? "progressiv"
            crf = p["crf"]?.ganz ?? 18
            #if os(macOS)
            preset = p["preset"]?.text ?? "medium"
            #else
            preset = p["preset"]?.text ?? "veryfast"   // Pi und andere kleine Rechner
            #endif
            if p["norm"]?.text == "ntsc" { hoehe = 480 }
            guard !abschnitte.isEmpty, ziel > 0 else { throw DienstFehler.auftrag("parameter: keine Abschnitte oder Dauer") }
        }

        /// Abschnitte, die bis `ziel` gerechnet werden; der letzte mit Laenge (fuer `-t`).
        var zuRechnen: [(nummer: Int, abschnitt: Abschnitt, laenge: Double?)] {
            abschnitte.enumerated().filter { $0.element.start < ziel }.map { i, a in
                let naechster = i + 1 < abschnitte.count ? abschnitte[i + 1].start : dauer
                return (i, a, naechster > ziel || i + 1 >= abschnitte.count && ziel < dauer ? ziel - a.start : nil)
            }
        }
    }

    // MARK: Untertitel aus dem Programmstrom

    /// Sektoren eines Untertitelstroms und die Zeitpunkte, an denen ein Untertitel beginnt.
    struct Untertitelteil: Codable, Equatable {
        /// Byte im `.sub` dieses Abschnitts -> PTS (90 kHz).
        var eintraege: [[Int64]] = []
    }

    struct Zerlegung: Codable, Equatable {
        /// Kleinster PTS des Abschnitts (Video, Ton, Untertitel): Nullpunkt, wie ffmpeg ihn setzt.
        var nullpunkt: Int64?
        var stroeme: [Int: Untertitelteil] = [:]
        /// Erster Video-PTS ab dem Anfang des Abschnitts: hier beginnt er (90 kHz).
        var grenze: Int64?
        /// Erster Video-PTS ab dem Ende des Abschnitts (in der Ueberlappung): hier beginnt der naechste.
        var naechste: Int64?
        /// Laenge in Sekunden, mit der concat den Abschnitt anhaengt.
        var laenge: Double?
        /// `telecine`, wenn der Abschnitt mit `fieldmatch,decimate` gerechnet ist (fuer die Selbstpruefung
        /// nach einer Wiederaufnahme, die keinen Abschnitt mehr rechnet).
        var bild: String?
    }

    /// Liest die 2048-Byte-Packs einer DVD-Programmstromdatei; Packs mit Untertiteln (0x20+n) gehen
    /// unveraendert nach `<ordner>/sub-<strom>.sub`.
    static func zerlegen(_ pfad: String, ordner: String, bereich: Range<Int>? = nil) throws -> Zerlegung {
        guard let h = FileHandle(forReadingAtPath: pfad) else { throw DienstFehler.programm("\(pfad) nicht lesbar") }
        defer { try? h.close() }
        var z = Zerlegung()
        var ausgaben: [Int: FileHandle] = [:]
        var lage: [Int: Int64] = [:]
        defer { for a in ausgaben.values { try? a.close() } }
        var stelle = 0   // Byte des Packs in der Datei
        while true {
            let block = try h.read(upToCount: 1 << 20) ?? Data()
            if block.isEmpty { break }
            let b = [UInt8](block)
            var i = 0
            while i + 2048 <= b.count {
                let pack = Array(b[i..<(i + 2048)])
                defer { i += 2048; stelle += 2048 }
                if let r = bereich {
                    if z.grenze == nil, stelle >= r.lowerBound, let v = videoPTS(pack) { z.grenze = v }
                    if z.naechste == nil, stelle >= r.upperBound, let v = videoPTS(pack) { z.naechste = v }
                    guard r.contains(stelle) else { continue }
                }
                if let (pts, sub) = packLesen(pack) {
                    if let pts { z.nullpunkt = min(z.nullpunkt ?? pts, pts) }
                    if let sub {
                        if ausgaben[sub] == nil {
                            let p = ordner + "/sub-\(sub).sub"
                            FileManager.default.createFile(atPath: p, contents: nil)
                            ausgaben[sub] = FileHandle(forWritingAtPath: p)
                            lage[sub] = 0
                        }
                        if let pts { z.stroeme[sub, default: Untertitelteil()].eintraege.append([lage[sub]!, pts]) }
                        try ausgaben[sub]!.write(contentsOf: Data(pack))
                        lage[sub]! += 2048
                    }
                }
            }
        }
        return z
    }

    // MARK: Zeitachse ueber Zellen

    /// Ein Sprung der Zeitachse: ab Pack `pack` (Index im geladenen Bereich) gilt `versatz` (90 kHz).
    struct Sprung: Equatable { var pack: Int; var versatz: Int64 }

    /// Zellen mit eigenem Zeitnullpunkt (Server-Sitzung 17): springt der PTS zwischen zwei Packs
    /// (Video oder Ton mehr als 2,5 s hinter oder 3 s vor dem bisher hoechsten Video-PTS), zaehlt die
    /// Zeitachse weiter: alle PTS, DTS und SCR ab dem Sprung werden so verschoben, dass das erste Bild
    /// der neuen Zelle (kleinster Video-PTS ihrer ersten 30 Bilder) eine Bilddauer nach dem letzten der
    /// alten liegt. Danach geht der Schnitt am Zeitstempel auch ueber solche Zellen. Liefert die Spruenge.
    @discardableResult
    static func zeitachseGlaetten(_ pfad: String) throws -> [Sprung] {
        guard let h = FileHandle(forUpdatingAtPath: pfad) else { throw DienstFehler.programm("\(pfad) nicht lesbar") }
        defer { try? h.close() }
        let daten = [UInt8](try h.readToEnd() ?? Data())
        let n = daten.count / 2048
        // je Pack: Video-PTS und Ton-PTS (roh)
        var video = [Int64?](repeating: nil, count: n), ton = [Int64?](repeating: nil, count: n)
        for k in 0..<n {
            for (id, pts, _) in pesZeiten(daten, k * 2048) {
                if id == 0xE0 { if video[k] == nil { video[k] = pts } }
                else if id != 0xBF, ton[k] == nil { ton[k] = pts }
            }
        }
        // Bilddauer: haeufigster kleinster Abstand der Video-PTS (PAL 3600, NTSC 3003)
        let sortiert = Array(Set(video.compactMap { $0 }.prefix(200))).sorted()
        let abstaende = zip(sortiert, sortiert.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }
        let bild = abstaende.min().map { max(1500, min($0, 3754)) } ?? 3600
        var spruenge: [Sprung] = []
        var versatz: Int64 = 0
        var hoechst: Int64?
        var k = 0
        while k < n {
            let roh = video[k] ?? ton[k]
            if let r = roh, let m = hoechst {
                let q = r + versatz
                if q < m - 225_000 || q > m + 270_000 {
                    // erste Bilder der neuen Zelle (roh), nahe beim ersten nach dem Sprung
                    let neue = video[k...].lazy.compactMap { $0 }.prefix(30)
                    if let erstes = neue.first {
                        let start = neue.filter { abs($0 - erstes) < 180_000 }.min() ?? erstes
                        versatz = m + bild - start
                        spruenge.append(Sprung(pack: k, versatz: versatz))
                    }
                }
            }
            if let v = video[k] { hoechst = max(hoechst ?? (v + versatz), v + versatz) }
            k += 1
        }
        guard !spruenge.isEmpty else { return [] }
        // Schreiben: ab jedem Sprung der Versatz bis zum naechsten
        var neu = daten
        for (i, sp) in spruenge.enumerated() {
            let bis = i + 1 < spruenge.count ? spruenge[i + 1].pack : n
            for k in sp.pack..<bis { verschiebe(&neu, k * 2048, sp.versatz) }
        }
        try h.seek(toOffset: 0)
        try h.write(contentsOf: Data(neu))
        return spruenge
    }

    /// PES im Pack ab `o` mit PTS: (Strom-ID, PTS, Lage des PTS-Felds).
    static func pesZeiten(_ p: [UInt8], _ o: Int) -> [(UInt8, Int64, Int)] {
        guard o + 14 <= p.count, p[o] == 0, p[o + 1] == 0, p[o + 2] == 1, p[o + 3] == 0xBA, (p[o + 4] & 0xC0) == 0x40 else { return [] }
        let ende = min(p.count, o + 2048)
        var i = o + 14 + Int(p[o + 13] & 7)
        var r: [(UInt8, Int64, Int)] = []
        while i + 6 <= ende, p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
            let id = p[i + 3]
            let laenge = Int(p[i + 4]) << 8 | Int(p[i + 5])
            let pesEnde = min(ende, i + 6 + laenge)
            if id == 0xE0 || id == 0xBD || (0xC0...0xDF).contains(id), i + 14 <= pesEnde, p[i + 7] & 0x80 != 0 {
                r.append((id, zeit(p, i + 9), i + 9))
            }
            if id == 0xBA || laenge == 0 { break }
            i = pesEnde
        }
        return r
    }

    static func zeit(_ p: [UInt8], _ q: Int) -> Int64 {
        (Int64(p[q] & 0x0E) << 29) | (Int64(p[q + 1]) << 22) | (Int64(p[q + 2] & 0xFE) << 14) | (Int64(p[q + 3]) << 7) | (Int64(p[q + 4]) >> 1)
    }

    /// 33-Bit-Zeit an `q` schreiben, das Praefix (obere vier Bits) bleibt.
    static func setzeZeit(_ p: inout [UInt8], _ q: Int, _ wert: Int64) {
        let v = wert & ((1 << 33) - 1)
        p[q] = (p[q] & 0xF0) | UInt8((v >> 29) & 0x0E) | 1
        p[q + 1] = UInt8((v >> 22) & 0xFF)
        p[q + 2] = UInt8((v >> 14) & 0xFE) | 1
        p[q + 3] = UInt8((v >> 7) & 0xFF)
        p[q + 4] = UInt8((v << 1) & 0xFE) | 1
    }

    /// PTS, DTS und SCR des Packs ab `o` um `versatz` verschieben (MPEG-2-Packs).
    static func verschiebe(_ p: inout [UInt8], _ o: Int, _ versatz: Int64) {
        guard o + 14 <= p.count, p[o] == 0, p[o + 1] == 0, p[o + 2] == 1, p[o + 3] == 0xBA, (p[o + 4] & 0xC0) == 0x40 else { return }
        // SCR-Basis: 3 + 15 + 15 Bits in Byte 4 bis 8, Marker dazwischen
        let b = (4...8).map { Int64(p[o + $0]) }
        var scr = ((b[0] & 0x38) << 27) | ((b[0] & 0x03) << 28) | (b[1] << 20) | ((b[2] & 0xF8) << 12) | ((b[2] & 0x03) << 13) | (b[3] << 5) | (b[4] >> 3)
        scr = (scr + versatz) & ((1 << 33) - 1)
        p[o + 4] = (p[o + 4] & 0xC4) | UInt8((scr >> 27) & 0x38) | UInt8((scr >> 28) & 0x03)
        p[o + 5] = UInt8((scr >> 20) & 0xFF)
        p[o + 6] = (p[o + 6] & 0x04) | UInt8((scr >> 12) & 0xF8) | UInt8((scr >> 13) & 0x03)
        p[o + 7] = UInt8((scr >> 5) & 0xFF)
        p[o + 8] = (p[o + 8] & 0x07) | UInt8((scr << 3) & 0xF8)
        for (_, pts, q) in pesZeiten(p, o) {
            setzeZeit(&p, q, pts + versatz)
            // DTS folgt, wenn beide Flags gesetzt sind (PTS_DTS_flags = 11)
            if p[q - 2] & 0xC0 == 0xC0, q + 10 <= p.count { setzeZeit(&p, q + 5, zeit(p, q + 5) + versatz) }
        }
    }

    /// PTS des ersten Video-PES (0xE0) im Pack, wenn er einen traegt.
    static func videoPTS(_ p: [UInt8]) -> Int64? {
        guard p.count >= 14, p[0] == 0, p[1] == 0, p[2] == 1, p[3] == 0xBA else { return nil }
        var i = (p[4] & 0xC0) == 0x40 ? 14 + Int(p[13] & 7) : 12
        while i + 6 <= p.count, p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
            let id = p[i + 3]
            let laenge = Int(p[i + 4]) << 8 | Int(p[i + 5])
            let ende = min(p.count, i + 6 + laenge)
            if id == 0xE0, i + 14 <= ende, p[i + 7] & 0x80 != 0 {
                let q = i + 9
                return (Int64(p[q] & 0x0E) << 29) | (Int64(p[q + 1]) << 22) | (Int64(p[q + 2] & 0xFE) << 14)
                    | (Int64(p[q + 3]) << 7) | (Int64(p[q + 4]) >> 1)
            }
            if id == 0xBA || laenge == 0 { break }
            i = ende
        }
        return nil
    }

    /// PTS des ersten PES im Pack (Video 0xE0, private stream 1, MPEG-Ton 0xC0-0xDF) und die
    /// Untertitelnummer (0x20+n), wenn das Pack einen Untertitel traegt.
    static func packLesen(_ p: [UInt8]) -> (pts: Int64?, untertitel: Int?)? {
        guard p.count >= 14, p[0] == 0, p[1] == 0, p[2] == 1, p[3] == 0xBA else { return nil }
        var i = (p[4] & 0xC0) == 0x40 ? 14 + Int(p[13] & 7) : 12   // MPEG-2 bzw. MPEG-1
        var pts: Int64?, sub: Int?
        while i + 6 <= p.count, p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
            let id = p[i + 3]
            let laenge = Int(p[i + 4]) << 8 | Int(p[i + 5])
            let ende = min(p.count, i + 6 + laenge)
            if id == 0xE0 || id == 0xBD || (0xC0...0xDF).contains(id), i + 9 <= ende {
                let kopf = Int(p[i + 8])
                if p[i + 7] & 0x80 != 0, i + 14 <= ende {
                    let q = i + 9
                    let wert = (Int64(p[q] & 0x0E) << 29) | (Int64(p[q + 1]) << 22) | (Int64(p[q + 2] & 0xFE) << 14)
                        | (Int64(p[q + 3]) << 7) | (Int64(p[q + 4]) >> 1)
                    if pts == nil { pts = wert }
                }
                let nutz = i + 9 + kopf
                if id == 0xBD, nutz < ende, (0x20...0x3F).contains(p[nutz]) { sub = Int(p[nutz]) }
            }
            if id == 0xBA || laenge == 0 { break }
            i = ende
        }
        return (pts, sub)
    }

    // MARK: ffmpeg

    /// Argumente fuer einen Abschnitt: Video nach H.264, Ton kopiert (LPCM als FLAC), ohne Untertitel.
    /// `schnitt`: Grenzen in Sekunden der Quelle (PTS / 90000); mit `-copyts` bleiben die Zeitstempel die der
    /// Quelle, `-ss`/`-to` am Ausgang schneiden Bild genau und Ton an ganzen Rahmen. Ohne: `laenge` (`-t`).
    static func abschnittArgumente(_ plan: Plan, eingabe: String, ausgabe: String, laenge: Double?, bild: Bildfilter,
                                   schnitt: (von: Double, bis: Double?)? = nil, tonZeiten: Bool = true) -> [String] {
        var a = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-progress", "pipe:1", "-nostats"]
        if schnitt != nil { a += ["-copyts"] }
        a += ["-probesize", "50M", "-analyzeduration", "60M", "-fflags", "+genpts", "-i", eingabe, "-map", "0:v:0"]
        for t in plan.ton { a += ["-map", "0:i:0x" + String(t.strom, radix: 16)] }
        a += ["-c:v", "libx264", "-profile:v", "high", "-preset", plan.preset, "-crf", String(plan.crf), "-pix_fmt", "yuv420p",
              "-aspect", plan.seitenverhaeltnis]
        // setfield=prog: das Ergebnis ist progressiv, auch wenn die DVD Halbbilder kennzeichnet
        if plan.bild == "weicher_pulldown" { a += ["-vf", "fps=24000/1001,setfield=prog"] }
        else { a += ["-vf", bild.filter] }
        for (k, t) in plan.ton.enumerated() {
            a += ["-c:a:\(k)", t.codec == "pcm" ? "flac" : "copy"]
            // ffmpeg liest DVD-Ton mit einem Paket je ~21 Rahmen auf dem PTS seines Nachfolgers (Sprung
            // 64 ms, dann 0); das gibt doppelte Zeitstempel. Solche Pakete eine Rahmendauer frueher.
            if tonZeiten, t.codec != "pcm" { a += ["-bsf:a:\(k)", "setts=ts=if(eq(PTS\\,NEXT_PTS)\\,PTS-DURATION\\,PTS)"] }
        }
        if let schnitt {
            a += ["-ss", String(format: "%.6f", schnitt.von), "-copypriorss", "0"]
            if let bis = schnitt.bis { a += ["-to", String(format: "%.6f", bis)] }
        } else if let laenge { a += ["-t", String(format: "%.3f", laenge)] }
        a += ["-dn", "-sn", "-f", "matroska", ausgabe]
        return a
    }

    /// Was mit Bildern geschieht, die als Zeilensprung gekennzeichnet sind.
    enum Bildfilter: Equatable, Sendable {
        /// progressiv trotz Kennzeichen (viele PAL-Filme)
        case keiner
        /// echter Zeilensprung: `bwdif` auf Bilder mit Kennzeichen
        case deinterlace
        /// harte Telecine (NTSC-Film mit eingebrannten 3:2-Halbbildern): Halbbilder wieder zu Filmbildern
        /// zusammensetzen, uebrige Kaemme mit `bwdif`, jedes fuenfte (doppelte) Bild weg, 23,976 Bilder/s
        case telecine

        var filter: String {
            switch self {
            case .keiner: "setfield=prog"
            case .deinterlace: "bwdif=mode=send_frame:deint=interlaced,setfield=prog"
            case .telecine: "fieldmatch=combmatch=full,bwdif=mode=send_frame:deint=interlaced,decimate,setfield=prog"
            }
        }
    }

    /// Ab diesem Anteil von Bildern mit wiederholtem Halbbild gilt eine Probe als harte Telecine (3:2
    /// ergibt 2 von 5 = 40 %; echter Zeilensprung und progressive Bilder fast 0, Standbilder ausgenommen).
    static let telecineAnteil = 0.2

    /// Bildfilter aus der Ausgabe von ffmpeg `idet` (letzte Zeilen "Repeated Fields" und "Multi frame
    /// detection"); dazu ein Text fuer Fortschritt und Log.
    static func bildfilter(idet text: String) -> (Bildfilter, String) {
        let zeilen = text.split(separator: "\n")
        func werte(_ kopf: String) -> [String: Int]? {
            guard let z = zeilen.last(where: { $0.contains(kopf) }), let r = z.range(of: kopf) else { return nil }
            var w: [String: Int] = [:]
            let teile = z[r.upperBound...].split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            // "TFF", "  12 BFF", "  0 Progressive", ... : Zahl am Anfang des folgenden Teils
            for (name, folgend) in zip(teile, teile.dropFirst()) {
                let n = name.split(separator: " ").last.map(String.init) ?? name
                w[n] = Int(folgend.prefix { $0.isNumber })
            }
            return w
        }
        guard let multi = werte("Multi frame detection:") else { return (.deinterlace, "idet ohne Ergebnis") }
        let halb = (multi["TFF"] ?? 0) + (multi["BFF"] ?? 0), voll = multi["Progressive"] ?? 0
        if let w = werte("Repeated Fields:") {
            let wiederholt = (w["Top"] ?? 0) + (w["Bottom"] ?? 0), alle = wiederholt + (w["Neither"] ?? 0)
            if alle > 0, Double(wiederholt) / Double(alle) >= telecineAnteil {
                return (.telecine, "idet: \(wiederholt) von \(alle) Bildern mit wiederholtem Halbbild")
            }
        }
        return (halb > voll ? .deinterlace : .keiner, "idet: \(halb) Halbbild-, \(voll) Vollbilder")
    }

    /// Zeilensprung, harte Telecine oder progressiv? ffmpeg `idet` ueber 1500 Bilder einer Probe (viele
    /// DVDs mit Filmen in PAL tragen das Zeilensprung-Kennzeichen, sind aber progressiv; NTSC-Filme mit
    /// eingebrannten Halbbildern wiederholen in 2 von 5 Bildern ein Halbbild).
    static func bildfilter(_ ffmpeg: String, probe: String) async throws -> (Bildfilter, String) {
        let e = try await Unterprozess(ffmpeg, ["-nostdin", "-hide_banner", "-nostats", "-i", probe, "-map", "0:v:0", "-frames:v", "1500",
                                                "-vf", "idet", "-f", "null", "-"]).lauf()
        return bildfilter(idet: e.fehlertext)
    }

    /// Ab dieser relativen Abweichung der IFO-Dauer vom Strom gilt der Strom (Auftrag 13, offen.md 63 (3)):
    /// Standbilder mit Zellzeit oder eine falsche PGC-Spielzeit sollen den Auftrag nicht aufhalten; Luecken
    /// an Fugen (bisher hoechstens 0,1 %) misst die Selbstpruefung weiter gegen die IFO.
    static let ifoAbweichung = 0.01

    /// Dauer, gegen die die Selbstpruefung prueft, und ein Hinweis fuers Log, wenn es nicht die IFO ist.
    /// `ifo`: `plan.ziel` (Dauer der IFO bzw. `nur_sekunden`), `strom`: Summe der Abschnitte.
    static func sollDauer(ifo: Double, strom: Double) -> (Double, String?) {
        guard strom > 0 else { return (ifo, nil) }
        guard ifo > 0 else { return (strom, "Dauer der IFO unbekannt; Selbstpruefung gegen den Strom (\(Selbstpruefung.sekunden(strom)))") }
        let abweichung = abs(strom - ifo) / ifo
        guard abweichung > ifoAbweichung else { return (ifo, nil) }
        let prozent = String(format: "%.1f", abweichung * 100)
        return (strom, "Dauer der IFO \(Selbstpruefung.sekunden(ifo)) weicht um \(prozent) % vom Strom (\(Selbstpruefung.sekunden(strom))) ab; "
                + "Selbstpruefung gegen den Strom")
    }

    /// Dauer einer Datei laut ffmpeg ("Duration: 00:05:00.04").
    static func dauer(_ ffmpeg: String, _ pfad: String) async throws -> Double {
        let e = try await Unterprozess(ffmpeg, ["-nostdin", "-hide_banner", "-i", pfad]).lauf()
        guard let r = e.fehlertext.range(of: "Duration: ") else { throw DienstFehler.programm("Dauer von \(pfad) unbekannt") }
        let t = e.fehlertext[r.upperBound...].prefix { $0 != "," }.split(separator: ":")
        guard t.count == 3, let h = Double(t[0]), let m = Double(t[1]), let s = Double(t[2]) else { throw DienstFehler.programm("Dauer von \(pfad) unlesbar") }
        return h * 3600 + m * 60 + s
    }

    static func zeitstempel(_ s: Double) -> String {
        let ms = Int((s * 1000).rounded())
        return String(format: "%02d:%02d:%02d:%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// VobSub-Index fuer einen Strom (Groesse, Farbtabelle, Sprache, Zeitpunkte mit Lage im `.sub`).
    /// `index` ist die Nummer des Unterstroms (0x20 + n): der vobsub-Leser von ffmpeg nimmt nur Packs
    /// dieses Unterstroms aus dem `.sub`.
    static func idx(_ plan: Plan, strom: Int, sprache: String?, eintraege: [(Int64, Double)]) -> String {
        var z = ["# VobSub index file, v7 (do not modify this line!)", "size: \(plan.breite)x\(plan.hoehe)"]
        if plan.farbtabelle.count == 16 { z.append("palette: " + plan.farbtabelle.joined(separator: ", ")) }
        z.append("id: \(sprache.flatMap(Sprachcode.zweiBuchstaben) ?? "xx"), index: \(strom & 0x1F)")
        for (lage, zeit) in eintraege {
            z.append("timestamp: \(zeitstempel(zeit)), filepos: \(String(format: "%09llx", lage))")
        }
        return z.joined(separator: "\n") + "\n"
    }

    static func kapiteldatei(_ kapitel: [Double], bis: Double) -> String {
        var z = [";FFMETADATA1"]
        let k = kapitel.filter { $0 < bis }
        for (i, s) in k.enumerated() {
            let ende = i + 1 < k.count ? k[i + 1] : bis
            z += ["[CHAPTER]", "TIMEBASE=1/1000", "START=\(Int((s * 1000).rounded()))", "END=\(Int((ende * 1000).rounded()))", "title=Kapitel \(i + 1)"]
        }
        return z.joined(separator: "\n") + "\n"
    }

    // MARK: Ablauf

    struct Rueckmeldung: Sendable {
        var fortschritt: @Sendable (Double, String) -> Void
        var restzeit: @Sendable (Int?) -> Void
        var hinweis: @Sendable (String) -> Void = { _ in }
        /// Fortschritt und Log (einmalige Ereignisse).
        func beides(_ f: Double, _ text: String) { fortschritt(f, text); hinweis(text) }
    }

    /// Stand der Abschnitte eines Auftrags, auch wenn mehrere gleichzeitig rechnen (`--parallel`): Filmsekunden
    /// je laufendem Abschnitt, die gemessenen Zeiten der fertigen, daraus Fortschritt und Restzeit.
    final class Abschnittsstand: @unchecked Sendable {
        private let sperre = NSLock()
        let ziel: Double, anzahl: Int, parallel: Int, beginn: Date
        /// Filmsekunden aus frueheren Laeufen (Wiederaufnahme) und fertigen Abschnitten dieses Laufs.
        private var fertigFilm: Double
        /// Gemessen in diesem Lauf: Summe Rechenzeit (laden bis fertig) und Summe Film der fertigen Abschnitte.
        private var gemesseneZeit = 0.0, gemessenerFilm = 0.0
        private var laufend: [Int: (film: Double, gerechnet: Double)] = [:]
        private var offenFilm: Double

        init(ziel: Double, anzahl: Int, parallel: Int, schonFertig: Double, offen: Double, beginn: Date = Date()) {
            self.ziel = ziel; self.anzahl = anzahl; self.parallel = max(1, parallel); self.beginn = beginn
            fertigFilm = schonFertig; offenFilm = offen
        }

        func beginne(_ nummer: Int, film: Double) { sperre.lock(); laufend[nummer] = (film, 0); sperre.unlock() }
        func rechnet(_ nummer: Int, _ s: Double) {
            sperre.lock(); if let l = laufend[nummer] { laufend[nummer] = (l.film, min(l.film, s)) }; sperre.unlock()
        }
        func fertig(_ nummer: Int, sekunden: Double) {
            sperre.lock(); defer { sperre.unlock() }
            guard let l = laufend.removeValue(forKey: nummer) else { return }
            fertigFilm += l.film; offenFilm -= l.film
            gemesseneZeit += sekunden; gemessenerFilm += l.film
        }

        /// Anteil 0...1 und die laufenden Abschnitte (1-basiert, aufsteigend).
        var stand: (anteil: Double, laufend: [Int], film: Double) {
            sperre.lock(); defer { sperre.unlock() }
            let film = fertigFilm + laufend.values.reduce(0) { $0 + $1.gerechnet }
            return (ziel > 0 ? min(1, film / ziel) : 0, laufend.keys.sorted().map { $0 + 1 }, film)
        }

        /// Zusammenfuegen und Selbstpruefung lesen das Ergebnis zweimal; gemessen (Gattaca, Mac) rund 5 % der
        /// Rechenzeit, am Pi weniger. Als Anteil der geschaetzten Rechenzeit des ganzen Auftrags.
        static let abschlussAnteil = 0.04

        /// Restzeit in Sekunden: aus den gemessenen Abschnittszeiten dieses Auftrags (Rechenzeit je
        /// Filmsekunde eines Abschnitts, geteilt durch die Abschnitte, die gleichzeitig rechnen koennen),
        /// dazu Zusammenfuegen und Selbstpruefung. Solange keiner fertig ist: nacheinander aus dem Durchsatz
        /// seit Beginn, parallel nil (die ersten Abschnitte teilen sich die Kerne erst, Messung Sitzung 22:
        /// 291 s geschaetzt bei 140 s Rest). nil, wenn noch nichts zu messen ist.
        func restzeit(jetzt: Date = Date()) -> Int? {
            sperre.lock(); defer { sperre.unlock() }
            let laufendRest = laufend.values.reduce(0) { $0 + ($1.film - $1.gerechnet) }
            let rest = offenFilm - laufend.values.reduce(0) { $0 + $1.gerechnet }
            guard rest > 0 else { return 0 }
            if gemessenerFilm > 0 {
                let jeFilm = gemesseneZeit / gemessenerFilm
                // Abschnitte, die noch anfangen: so viele, wie Film uebrig ist, hoechstens `parallel` zugleich
                let breite = Double(min(parallel, max(1, laufend.count + Int(((rest - laufendRest) / max(1, mittlereLaenge)).rounded(.up)))))
                let abschluss = Self.abschlussAnteil * ziel * jeFilm / Double(parallel)
                return Int((rest * jeFilm / breite + abschluss).rounded())
            }
            guard parallel == 1 else { return nil }
            let lauf = jetzt.timeIntervalSince(beginn), film = laufend.values.reduce(0) { $0 + $1.gerechnet }
            guard film > 5, lauf > 5 else { return nil }
            return Int((rest * lauf / film).rounded())
        }

        private var mittlereLaenge: Double { anzahl > 0 ? ziel / Double(anzahl) : ziel }
    }

    /// Ein Abschnitt: laden (falls nicht schon fuer `idet` geladen), Zeitachse glaetten, Untertitel herauslesen,
    /// rechnen, `teil-k.mkv` und `teil-k.json` ablegen. Laeuft mit `--parallel` neben anderen Abschnitten.
    static func abschnittRechnen(_ nummer: Int, _ ab: Abschnitt, _ laenge: Double?, plan: Plan, ffmpeg: String, server: Serververbindung,
                                 strom: String, ordner: String, bild bildfilter: Bildfilter, bildText text: String, geladen: Bool,
                                 film: Double, stand: Abschnittsstand, melde: Rueckmeldung) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let fertig = ordner + "/teil-\(nummer).json", mkv = ordner + "/teil-\(nummer).mkv", vob = ordner + "/teil-\(nummer).vob"
        let beginn = Date()
        let ende = laenge.map { ab.start + $0 } ?? (nummer + 1 < plan.abschnitte.count ? plan.abschnitte[nummer + 1].start : plan.dauer)
        let anzahl = stand.anzahl
        stand.beginne(nummer, film: film)
        let ladeVon = max(0, ab.von - ueberlappung), ladeBis = min(plan.abschnitte.last!.bis, ab.bis + ueberlappung)
        if !geladen || !fm.fileExists(atPath: vob) {
            melde.fortschritt(stand.stand.anteil, "Abschnitt \(nummer + 1) von \(anzahl): laden")
            try await server.bereichLaden(strom, von: ladeVon, bis: ladeBis, nach: vob)
        }
        let teilordner = ordner + "/teil-\(nummer)"
        try? fm.removeItem(atPath: teilordner)
        try fm.createDirectory(atPath: teilordner, withIntermediateDirectories: true)
        // Zellen mit eigenem Zeitnullpunkt: Zeitachse im geladenen Bereich weiterzaehlen
        let spruenge = try zeitachseGlaetten(vob)
        if !spruenge.isEmpty {
            melde.beides(stand.stand.anteil, "Abschnitt \(nummer + 1): \(spruenge.count) Zeitsprung\(spruenge.count == 1 ? "" : "e") weitergezaehlt")
        }
        var z = try zerlegen(vob, ordner: teilordner, bereich: (ab.von - ladeVon)..<(ab.bis - ladeVon))
        // Schnitt am Zeitstempel; springt der PTS im Abschnitt (Zellen mit eigenem Nullpunkt), am Byte wie frueher
        let erwartet = (nummer + 1 < plan.abschnitte.count ? plan.abschnitte[nummer + 1].start : plan.dauer) - ab.start
        var schnitt: (von: Double, bis: Double?)?
        if let g = z.grenze {
            var bis: Double? = z.naechste.map { Double($0) / 90000 }
            if let n = z.naechste, n <= g || abs(Double(n - g) / 90000 - erwartet) > 5 {
                melde.beides(stand.stand.anteil, "Abschnitt \(nummer + 1): Zeitsprung im Programmstrom, Schnitt am Byte")
                bis = nil
                z.grenze = nil
            } else {
                if let laenge { bis = Double(g) / 90000 + laenge }
                schnitt = (Double(g) / 90000, bis)
            }
        }
        let dauerTeil = max(1, ende - ab.start)
        let zeile: @Sendable (Int, String) -> Void = { kennung, zeile in
            guard kennung == 1, zeile.hasPrefix("out_time_us="), let us = Double(zeile.dropFirst(12)) else { return }
            stand.rechnet(nummer, min(dauerTeil, max(0, us / 1e6)))
            let st = stand.stand
            let wer = st.laufend.count > 1 ? "Abschnitte \(st.laufend.map(String.init).joined(separator: ", "))" : "Abschnitt \(nummer + 1)"
            melde.fortschritt(st.anteil, "\(wer) von \(anzahl), \(Werkzeuge.zeit(st.film)) von \(Werkzeuge.zeit(plan.ziel)), \(text)")
            if let r = stand.restzeit() { melde.restzeit(r) }
        }
        var e = try await Unterprozess(ffmpeg, abschnittArgumente(plan, eingabe: vob, ausgabe: mkv + ".teil", laenge: laenge,
                                                                   bild: bildfilter, schnitt: schnitt)).lauf(zeile: zeile)
        try Task.checkCancellation()
        if e.status != 0, e.fehlertext.contains("setts") || e.fehlertext.contains("NEXT_PTS") {
            // aelteres ffmpeg ohne setts/NEXT_PTS: ohne Korrektur der Ton-Zeitstempel
            melde.beides(stand.stand.anteil, "Abschnitt \(nummer + 1): ffmpeg ohne setts, Ton-Zeitstempel wie gelesen")
            e = try await Unterprozess(ffmpeg, abschnittArgumente(plan, eingabe: vob, ausgabe: mkv + ".teil", laenge: laenge,
                                                                  bild: bildfilter, schnitt: schnitt, tonZeiten: false)).lauf(zeile: zeile)
            try Task.checkCancellation()
        }
        guard e.status == 0 else { throw DienstFehler.programm("ffmpeg \(e.status) in Abschnitt \(nummer + 1): \(e.fehlertext.suffix(400))") }
        try fm.moveItem(atPath: mkv + ".teil", toPath: mkv)
        try? fm.removeItem(atPath: vob)
        // Laenge fuer concat: von Grenze zu Grenze; der letzte (und ohne Schnitt) aus der Datei
        if let s = schnitt, let b = s.bis { z.laenge = b - s.von } else { z.laenge = try await dauer(ffmpeg, mkv) }
        if bildfilter == .telecine { z.bild = "telecine" }
        try Protokoll.encoder.encode(z).write(to: URL(fileURLWithPath: fertig))
        stand.fertig(nummer, sekunden: Date().timeIntervalSince(beginn))
        if let r = stand.restzeit() { melde.restzeit(r) }
    }

    static func ausfuehren(_ a: Arbeit, ffmpeg: String, server: Serververbindung, ordner: String, melde: Rueckmeldung,
                           parallel: Int = 1) async throws {
        let plan = try Plan(a.auftrag)
        let fm = FileManager.default
        try fm.createDirectory(atPath: ordner, withIntermediateDirectories: true)
        let strom = "/dateien/\(a.auftrag.dateiId ?? "")/titelstrom"
        let teile = plan.zuRechnen

        // Wiederaufnahme: fertige Abschnitte (mit Grenze; ohne stammen sie von einem Umwandler vor dem Schnitt
        // am Zeitstempel) bleiben, der Rest rechnet
        func ende(_ nummer: Int, _ ab: Abschnitt, _ laenge: Double?) -> Double {
            laenge.map { ab.start + $0 } ?? (nummer + 1 < plan.abschnitte.count ? plan.abschnitte[nummer + 1].start : plan.dauer)
        }
        let offen = teile.filter { t in
            let mkv = ordner + "/teil-\(t.nummer).mkv"
            guard fm.fileExists(atPath: mkv), let d = fm.contents(atPath: ordner + "/teil-\(t.nummer).json") else { return true }
            return (try? Protokoll.decoder.decode(Zerlegung.self, from: d))?.laenge == nil
        }
        let filmJe = { (t: (nummer: Int, abschnitt: Abschnitt, laenge: Double?)) in max(0, ende(t.nummer, t.abschnitt, t.laenge) - t.abschnitt.start) }
        let gesamt = teile.reduce(0) { $0 + filmJe($1) }, offenFilm = offen.reduce(0) { $0 + filmJe($1) }
        let breite = max(1, min(parallel, offen.count))
        let stand = Abschnittsstand(ziel: plan.ziel, anzahl: teile.count, parallel: breite, schonFertig: max(0, gesamt - offenFilm), offen: offenFilm)
        if breite > 1 { melde.hinweis("\(offen.count) Abschnitte, \(breite) gleichzeitig") }

        // Zeilensprung einmal an der ersten Probe entscheiden (vor dem Verteilen, alle Abschnitte rechnen gleich)
        var bildfilter = Bildfilter.keiner
        var bildMeldung = plan.bild
        if let erster = offen.first {
            let vob = ordner + "/teil-\(erster.nummer).vob"
            melde.fortschritt(stand.stand.anteil, "Abschnitt \(erster.nummer + 1) von \(teile.count): laden")
            let ladeVon = max(0, erster.abschnitt.von - ueberlappung), ladeBis = min(plan.abschnitte.last!.bis, erster.abschnitt.bis + ueberlappung)
            try await server.bereichLaden(strom, von: ladeVon, bis: ladeBis, nach: vob)
            if plan.bild == "zeilensprung" {
                let (f, text) = try await Self.bildfilter(ffmpeg, probe: vob)
                bildfilter = f
                bildMeldung = switch f {
                case .deinterlace: "Zeilensprung (\(text)), bwdif"
                case .telecine: "harte Telecine (\(text)), fieldmatch,decimate"
                case .keiner: "progressiv trotz Kennzeichen (\(text))"
                }
                if f == .telecine { melde.beides(stand.stand.anteil, "Bild: \(bildMeldung)") }
            }
        }
        let filter = bildfilter, text = bildMeldung
        let schonGeladen = offen.first?.nummer
        struct Teil: Sendable { var nummer: Int; var abschnitt: Abschnitt; var laenge: Double?; var film: Double }
        let auftragsteile = offen.map { Teil(nummer: $0.nummer, abschnitt: $0.abschnitt, laenge: $0.laenge, film: filmJe($0)) }

        // Hoechstens `breite` Abschnitte zugleich; Reihenfolge der Dateien bleibt (teil-k), concat danach
        try await withThrowingTaskGroup(of: Void.self) { gruppe in
            var naechste = auftragsteile.makeIterator()
            func starte() {
                guard let t = naechste.next() else { return }
                gruppe.addTask {
                    try await abschnittRechnen(t.nummer, t.abschnitt, t.laenge, plan: plan, ffmpeg: ffmpeg, server: server, strom: strom,
                                               ordner: ordner, bild: filter, bildText: text, geladen: t.nummer == schonGeladen,
                                               film: t.film, stand: stand, melde: melde)
                }
            }
            for _ in 0..<breite { starte() }
            while try await gruppe.next() != nil { starte() }
        }
        try Task.checkCancellation()

        // Zusammenfuegen
        melde.fortschritt(0.99, "Abschnitte zusammenfuegen")
        var liste = "ffconcat version 1.0\n"
        var versatz: [Double] = []
        var summe = 0.0
        var zerlegungen: [Zerlegung] = []
        for (nummer, _, _) in teile {
            let z = try Protokoll.decoder.decode(Zerlegung.self, from: Data(contentsOf: URL(fileURLWithPath: ordner + "/teil-\(nummer).json")))
            zerlegungen.append(z)
            var l = z.laenge ?? 0
            if z.laenge == nil { l = try await dauer(ffmpeg, ordner + "/teil-\(nummer).mkv") }
            liste += "file 'teil-\(nummer).mkv'\nduration \(String(format: "%.6f", l))\n"
            versatz.append(summe)
            summe += l
        }
        try liste.write(toFile: ordner + "/liste.txt", atomically: true, encoding: .utf8)
        // Massstab fuer Kapitel, Untertitel und Selbstpruefung: die IFO, ausser sie weicht um mehr als 1 %
        // vom Strom ab (Summe der Abschnitte, Grenzen aus den Zeitstempeln der Quelle)
        let (soll, ifoHinweis) = Self.sollDauer(ifo: plan.ziel, strom: summe)
        if let ifoHinweis { melde.hinweis(ifoHinweis) }
        try kapiteldatei(plan.kapitel, bis: min(summe, soll)).write(toFile: ordner + "/kapitel.txt", atomically: true, encoding: .utf8)
        // Untertitel je Strom: die .sub der Abschnitte aneinander, Zeitpunkte mit dem Versatz des Abschnitts
        var unterEingaben: [(Spur, String)] = []
        for u in plan.untertitel {
            let sub = ordner + "/sub-\(u.strom).sub"
            fm.createFile(atPath: sub, contents: nil)
            guard let aus = FileHandle(forWritingAtPath: sub) else { continue }
            var eintraege: [(Int64, Double)] = []
            var lage: Int64 = 0
            for (i, (nummer, _, _)) in teile.enumerated() {
                let z = zerlegungen[i]
                let teilSub = ordner + "/teil-\(nummer)/sub-\(u.strom).sub"
                // Nullpunkt: die Grenze (dort beginnt der Abschnitt), ohne Schnitt der kleinste PTS
                guard let daten = fm.contents(atPath: teilSub), let null = z.grenze ?? z.nullpunkt else { continue }
                for e in z.stroeme[u.strom]?.eintraege ?? [] where e.count == 2 {
                    let t = versatz[i] + Double(e[1] - null) / 90000
                    if t >= 0, t < min(summe, soll) { eintraege.append((lage + e[0], t)) }
                }
                try aus.write(contentsOf: daten)
                lage += Int64(daten.count)
            }
            try aus.close()
            guard !eintraege.isEmpty else { try? fm.removeItem(atPath: sub); continue }
            let idxPfad = ordner + "/sub-\(u.strom).idx"
            try idx(plan, strom: u.strom, sprache: u.sprache, eintraege: eintraege).write(toFile: idxPfad, atomically: true, encoding: .utf8)
            unterEingaben.append((u, idxPfad))
        }
        var args = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", ordner + "/liste.txt"]
        for (_, p) in unterEingaben { args += ["-i", p] }
        args += ["-f", "ffmetadata", "-i", ordner + "/kapitel.txt", "-map", "0:v", "-map", "0:a"]
        for i in unterEingaben.indices { args += ["-map", "\(i + 1):s"] }
        args += ["-map_metadata", "-1", "-map_chapters", "\(unterEingaben.count + 1)", "-c", "copy"]
        // Vorgabe nur die erste Tonspur; Untertitel ohne Vorgabe, erzwungene als forced
        args += ["-disposition:a", "0", "-disposition:a:0", "default", "-disposition:s", "0"]
        for (k, t) in plan.ton.enumerated() { args += ["-metadata:s:a:\(k)", "language=\(t.sprache ?? "und")"] }
        for (k, (u, _)) in unterEingaben.enumerated() {
            args += ["-metadata:s:s:\(k)", "language=\(u.sprache ?? "und")"]
            if u.erzwungen { args += ["-disposition:s:\(k)", "forced"] }
        }
        args += ["-f", "matroska", a.ausgabe]
        let e = try await Unterprozess(ffmpeg, args).lauf()
        try Task.checkCancellation()
        guard e.status == 0 else { throw DienstFehler.programm("ffmpeg beim Zusammenfuegen \(e.status): \(e.fehlertext.suffix(400))") }
        // Selbstpruefung vor `fertig`: Dauer, Bilderzahl, Zeitstempel je Strom, Dekodieren ueber jede Fuge
        melde.fortschritt(0.995, "Ergebnis pruefen")
        let pruefbeginn = Date()
        // Harte Telecine: an der Fuge liegt das Filmbild auf Halbbildern der Quelle (2 oder 3 je Bild),
        // `decimate` legt es erst im Abschnitt auf das Raster; bis zu ein Halbbild Versatz ist echt
        let telecine = zerlegungen.contains { $0.bild == "telecine" }
        let p = try await Selbstpruefung.ausfuehren(ffmpeg: ffmpeg, pfad: a.ausgabe, soll: soll, fugen: Array(versatz.dropFirst()), ordner: ordner,
                                                    bildFuge: telecine ? Selbstpruefung.halbbildNTSC : nil)
        for h in p.hinweise { melde.hinweis(h) }
        guard p.befunde.isEmpty else { throw DienstFehler.pruefung(Selbstpruefung.meldung(p.befunde)) }
        melde.hinweis("Selbstpruefung: \(p.bilder) Bilder, \(Selbstpruefung.sekunden(p.dauer)), \(versatz.count - 1) Fuge\(versatz.count == 2 ? "" : "n") ohne Befund (\(Werkzeuge.zeit(Date().timeIntervalSince(pruefbeginn))))")
        melde.restzeit(0)
    }
}
