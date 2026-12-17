import FilmhortProtokoll
import Foundation

/// Auftrag `vorschaubild` (Server-Sitzung 22, docs/umwandler.md 10): ein Bild aus einem DVD-Titel als
/// Poster-Rueckfall. Der Server nennt in `parameter.stellen` Byte-Bereiche des Titelstroms bei 10, 15, 20
/// und 25 % der Laufzeit (je rund 4 MiB; aeltere Server nur `von`/`bis` bei 10 %) und die Breite.
///
/// Je Stelle zwei ffmpeg-Laeufe (Server-Sitzung 23): der erste sucht mit `cropdetect` ueber bis zu 100
/// Bilder die schwarzen Balken (Letterbox, Pillarbox), der zweite schneidet sie weg, laesst `thumbnail`
/// aus 50 Bildern das typischste waehlen, misst dessen mittlere Helligkeit (`signalstats`), rechnet auf
/// quadratische Pixel um (DVD 16:9: 720x576 mit SAR 64:45) und schreibt ein JPEG mit `breite` Pixeln.
/// Ist das Bild zu dunkel (Schwarzvorspann, Blende, Nachtszene), kommt die naechste Stelle dran; sind alle
/// dunkel, gilt das hellste. Das Ergebnis geht als `image/jpeg` an `PUT /auftraege/{id}/ergebnis`.
enum Vorschaubild {
    static let breiteStandard = 600
    /// Mittlere Helligkeit (Y im Bereich 16 bis 235), unter der ein Bild als zu dunkel gilt: rund 11 %
    /// ueber Schwarz. Nachtszenen liegen meist darueber, Schwarzbild und Abblenden bei 16 bis 25.
    static let schwelle = 40.0
    /// So viele Bilder sieht `cropdetect` an (4 s PAL): genug, damit eine dunkle Szene die Balken nicht
    /// groesser erscheinen laesst, als sie sind (die Grenzen wachsen ueber alle Bilder, `reset=0`).
    static let analyseBilder = 100

    struct Stelle: Equatable, Sendable {
        var anteil: Double?
        var sekunde: Double?
        var von: Int
        var bis: Int
    }

    struct Zuschnitt: Equatable, Sendable, CustomStringConvertible {
        var breite: Int, hoehe: Int, x: Int, y: Int
        var description: String { "\(breite)x\(hoehe)+\(x)+\(y)" }
    }

    /// Was der Umwandler genommen hat (fuer Log und `?sekunde=` beim Abliefern).
    struct Wahl: Sendable {
        var stelle: Stelle
        var helligkeit: Double?
        var zuschnitt: Zuschnitt?
        var eingang: (breite: Int, hoehe: Int)?
        /// Wie viele Stellen angesehen wurden.
        var versuche: Int
        var dunkel: Bool

        var beschreibung: String {
            var t: [String] = []
            if let a = stelle.anteil { t.append("Stelle \(Int((a * 100).rounded())) %") }
            if let z = zuschnitt { t.append("Balken weg (\(eingang.map { "\($0.breite)x\($0.hoehe)" } ?? "?") -> \(z.breite)x\(z.hoehe))") }
            if let h = helligkeit { t.append("Helligkeit \(Int(h.rounded()))\(dunkel ? ", alle Stellen dunkel" : "")") }
            return t.joined(separator: ", ")
        }
    }

    /// Stellen aus den Parametern; ohne `stellen` (Server vor Sitzung 23) die eine aus `von`/`bis`.
    static func stellen(_ p: [String: JSONWert]) -> [Stelle] {
        let liste = (p["stellen"]?.liste ?? []).compactMap { s -> Stelle? in
            guard let von = s["von"]?.ganz, let bis = s["bis"]?.ganz, bis > von, von >= 0 else { return nil }
            return Stelle(anteil: s["anteil"]?.zahl, sekunde: s["sekunde"]?.zahl, von: von, bis: bis)
        }
        if !liste.isEmpty { return Array(liste.prefix(8)) }
        guard let von = p["von"]?.ganz, let bis = p["bis"]?.ganz, bis > von, von >= 0 else { return [] }
        return [Stelle(anteil: 0.1, sekunde: p["sekunde"]?.zahl, von: von, bis: bis)]
    }

    static let eingangsoptionen = ["-nostdin", "-hide_banner", "-probesize", "10M", "-analyzeduration", "10M", "-fflags", "+genpts"]

    /// Erster Lauf: Balken suchen. `-v info`, damit stderr die Groesse des Eingangs nennt.
    static func analyseArgumente(eingabe: String) -> [String] {
        eingangsoptionen + ["-nostats", "-v", "info", "-i", eingabe, "-map", "0:v:0", "-an", "-sn", "-dn",
                            "-vf", "cropdetect=limit=24:round=2:reset=0:skip=0,metadata=mode=print:file=-",
                            "-frames:v", "\(analyseBilder)", "-f", "null", "-"]
    }

    /// Zweiter Lauf: zuschneiden, Bild waehlen, Helligkeit nach stdout, JPEG.
    static func argumente(eingabe: String, ausgabe: String, breite: Int, zuschnitt: Zuschnitt? = nil) -> [String] {
        let crop = zuschnitt.map { "crop=\($0.breite):\($0.hoehe):\($0.x):\($0.y)," } ?? ""
        return eingangsoptionen + ["-v", "error", "-y", "-i", eingabe, "-map", "0:v:0", "-an", "-sn", "-dn",
            "-vf", crop + "thumbnail=50,signalstats,metadata=mode=print:key=lavfi.signalstats.YAVG:file=-,"
                + "scale=w=trunc(iw*sar/2)*2:h=ih,scale=w=\(breite):h=-2:out_range=full,setsar=1,format=yuvj420p",
            "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "3", "-f", "image2", ausgabe]
    }

    /// Breite und Hoehe des Videostroms aus der Zeile `Stream #0:0...: Video: mpeg2video ..., 720x576 [SAR ...`.
    static func eingangsgroesse(_ stderr: String) -> (breite: Int, hoehe: Int)? {
        for zeile in stderr.split(whereSeparator: \.isNewline) where zeile.contains("Video:") {
            for teil in zeile.split(whereSeparator: { $0 == "," || $0 == " " }) {
                let z = teil.split(separator: "x")
                if z.count == 2, let b = Int(z[0]), let h = Int(z[1]), b >= 16, h >= 16 { return (b, h) }
            }
        }
        return nil
    }

    /// Letzte Werte von `lavfi.<praefix>.<schluessel>=` auf stdout.
    static func werte(_ stdout: String, praefix: String) -> [String: String] {
        var w: [String: String] = [:]
        for zeile in stdout.split(whereSeparator: \.isNewline) where zeile.hasPrefix(praefix) {
            let kv = zeile.dropFirst(praefix.count).split(separator: "=", maxSplits: 1)
            if kv.count == 2 { w[String(kv[0])] = String(kv[1]) }
        }
        return w
    }

    /// Der Zuschnitt aus `cropdetect` (Vereinigung ueber alle Bilder), nur wenn er plausibel ist: er nimmt
    /// mehr als 8 Pixel weg, laesst mindestens die halbe Breite und 30 % der Hoehe stehen (2,76:1 in 16:9
    /// laesst 64 %) und liegt im Bild. Sonst nil (ganz schwarz, nichts zu schneiden, Groesse unbekannt).
    static func zuschnitt(stdout: String, eingang: (breite: Int, hoehe: Int)?) -> Zuschnitt? {
        let w = werte(stdout, praefix: "lavfi.cropdetect.")
        guard let e = eingang, let b = w["w"].flatMap(Int.init), let h = w["h"].flatMap(Int.init),
              let x = w["x"].flatMap(Int.init), let y = w["y"].flatMap(Int.init),
              b > 0, h > 0, x >= 0, y >= 0, x + b <= e.breite, y + h <= e.hoehe,
              b * 2 >= e.breite, h * 10 >= e.hoehe * 3 else { return nil }
        guard e.breite - b > 8 || e.hoehe - h > 8 else { return nil }
        return Zuschnitt(breite: b, hoehe: h, x: x, y: y)
    }

    /// Stellen nacheinander ansehen, bis eine hell genug ist; das JPEG liegt danach in `a.ausgabe`.
    @discardableResult
    static func ausfuehren(_ a: Arbeit, ffmpeg: String, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws -> Wahl {
        guard let server = a.server, let p = a.auftrag.parameter else {
            throw DienstFehler.auftrag("vorschaubild ohne parameter (Server zu alt?)")
        }
        let liste = stellen(p)
        guard !liste.isEmpty else { throw DienstFehler.auftrag("vorschaubild ohne parameter.stellen oder von/bis (Server zu alt?)") }
        let breite = min(1920, max(64, p["breite"]?.ganz ?? breiteStandard))
        let fm = FileManager.default
        var beste: (wahl: Wahl, bild: String)?
        var reste: [String] = []
        var angesehen = 0
        defer { for r in reste { try? fm.removeItem(atPath: r) } }
        for (i, s) in liste.enumerated() {
            let anteil = Double(i) / Double(liste.count)
            let name = s.anteil.map { "\(Int(($0 * 100).rounded())) %" } ?? "\(i + 1)"
            angesehen = i + 1
            let vob = a.ausgabe + ".\(i).vob", bild = a.ausgabe + ".\(i).jpg"
            reste += [vob, bild]
            fortschritt(anteil, "Bereich laden (\(name))")
            try await server.bereichLaden("/dateien/\(a.auftrag.dateiId ?? "")/titelstrom", von: s.von, bis: s.bis, nach: vob)
            fortschritt(anteil + 0.3 / Double(liste.count), "Balken suchen (\(name))")
            let an = try await Unterprozess(ffmpeg, analyseArgumente(eingabe: vob)).lauf()
            try Task.checkCancellation()
            let eingang = eingangsgroesse(an.fehlertext)
            let z = an.status == 0 ? zuschnitt(stdout: String(decoding: an.stdout, as: UTF8.self), eingang: eingang) : nil
            fortschritt(anteil + 0.6 / Double(liste.count), "Bild ziehen (\(name))")
            let e = try await Unterprozess(ffmpeg, argumente(eingabe: vob, ausgabe: bild, breite: breite, zuschnitt: z)).lauf()
            try Task.checkCancellation()
            try? fm.removeItem(atPath: vob)
            guard e.status == 0, fm.fileExists(atPath: bild) else {
                throw DienstFehler.programm("ffmpeg \(e.status) beim Vorschaubild (\(name)): \(e.fehlertext.suffix(400))")
            }
            let hell = werte(String(decoding: e.stdout, as: UTF8.self), praefix: "lavfi.signalstats.").first { $0.key == "YAVG" }
                .flatMap { Double($0.value) }
            let w = Wahl(stelle: s, helligkeit: hell, zuschnitt: z, eingang: eingang, versuche: i + 1, dunkel: false)
            if let b = beste, (b.wahl.helligkeit ?? .infinity) >= (hell ?? .infinity) {
                try? fm.removeItem(atPath: bild)
            } else {
                if let b = beste { try? fm.removeItem(atPath: b.bild) }
                beste = (w, bild)
            }
            // ohne Messwert (ffmpeg ohne signalstats) nicht weitersuchen
            guard let h = hell, h < schwelle else { break }
            if i + 1 < liste.count { a.hinweis?("Vorschaubild bei \(name) zu dunkel (Helligkeit \(Int(h.rounded()))), naechste Stelle") }
        }
        guard var b = beste else { throw DienstFehler.programm("kein Bild entstanden") }
        b.wahl.versuche = angesehen
        b.wahl.dunkel = (b.wahl.helligkeit ?? schwelle) < schwelle
        try? fm.removeItem(atPath: a.ausgabe)
        try fm.moveItem(atPath: b.bild, toPath: a.ausgabe)
        a.vorschauGewaehlt?(b.wahl)
        return b.wahl
    }
}

/// Ein Wert, den ein Rueckruf aus einem anderen Thread setzt.
final class Ablage<T: Sendable>: @unchecked Sendable {
    private let sperre = NSLock()
    private var w: T?
    func setze(_ x: T) { sperre.lock(); w = x; sperre.unlock() }
    var wert: T? { sperre.lock(); defer { sperre.unlock() }; return w }
    func aendere(_ f: (inout T?) -> Void) { sperre.lock(); f(&w); sperre.unlock() }
}
