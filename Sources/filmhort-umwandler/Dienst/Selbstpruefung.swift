import FilmhortProtokoll
import Foundation

/// Selbstpruefung nach dem Zusammenfuegen (`video_umwandeln`, docs/umwandler.md 9): der Umwandler prueft
/// sein Ergebnis, bevor er `fertig` meldet (Befund am Pi an `dat-995`: 0,24 s Luecke und doppelter
/// Ton-Zeitstempel je Fuge, die App blieb an der Fuge stehen).
///
/// - Dauer des Bildes gegen die Quelle (`plan.ziel`, aus der IFO bzw. `nur_sekunden`): hoechstens eine
///   Bilddauer je Fuge Abweichung, dazu eine fuer die Enden;
/// - Bilderzahl gegen Dauer der Quelle durch Bilddauer, mit derselben Grenze in Bildern;
/// - Zeitstempel je Strom (Bild und jede Tonspur) wie `pruefen/werkzeuge/fugen.py`: doppelte (oder
///   rueckwaertige) ueberall, Luecken und zu dichte Pakete in 3 s um jede Fuge. Ausserhalb der Fugen
///   liegt, was die Quelle mitbringt (Zellgrenzen der DVD), das geht nur ins Log;
/// - ein Dekodierlauf ueber je 4 s um jede Fuge (`ffmpeg -v error`), ohne Meldung.
/// Die Pakete liest ffmpeg selbst (`-c copy -f framecrc`), ffprobe braucht der Umwandler nicht.
enum Selbstpruefung {
    struct Paket: Equatable, Sendable { var pts: Double; var dauer: Double }
    struct Strom: Equatable, Sendable { var index: Int; var video: Bool; var pakete: [Paket] }

    /// Ein Befund mit Einzelheiten (`meldung_werte.einzelheiten` des Auftrags).
    struct Befund: Equatable, Sendable {
        /// `dauer`, `bilder`, `luecke`, `zu_dicht`, `doppelt`, `dekodieren`, `kein_bild`.
        var art: String
        var text: String
        /// Fuge k liegt zwischen Abschnitt k und k+1 (ab 1).
        var fuge: Int?
        var spur: String?
        var zeit: Double?
        var wert: Double?
        var erwartet: Double?

        var json: JSONWert {
            var o: [String: JSONWert] = ["art": .text(art), "text": .text(text)]
            if let fuge { o["fuge"] = .ganz(fuge) }
            if let spur { o["spur"] = .text(spur) }
            if let zeit { o["zeit"] = .zahl(Self.ms(zeit)) }
            if let wert { o["wert"] = .zahl(Self.ms(wert)) }
            if let erwartet { o["erwartet"] = .zahl(Self.ms(erwartet)) }
            return .objekt(o)
        }

        static func ms(_ s: Double) -> Double { (s * 1000).rounded() / 1000 }
    }

    struct Ergebnis: Equatable, Sendable {
        var befunde: [Befund] = []
        /// Unregelmaessigkeiten ausserhalb der Fugen (Quelle), nur fuers Log.
        var hinweise: [String] = []
        var bilder = 0
        var dauer = 0.0
    }

    /// Abstand um eine Fuge, in dem Luecken der Zeitstempel als Befund zaehlen (Sekunden je Seite, wie
    /// `fugen.py --abschnitt`); dekodiert wird `dekodierbereich` Sekunden um die Fuge.
    static let umkreis = 3.0
    static let dekodierbereich = 4.0
    /// Toleranz der Paketabstaende (Matroska rundet auf Millisekunden), wie fugen.py.
    static let toleranz = 0.002
    /// Ein Halbbild NTSC (1001/60000 s): so weit darf bei harter Telecine das Bild an einer Fuge vom
    /// Raster abweichen.
    static let halbbildNTSC = 1001.0 / 60000

    // MARK: Pakete lesen

    /// Ausgabe von `ffmpeg -c copy -f framecrc`: Kopf `#tb n: 1/1000`, `#media_type n: video`, dann je Paket
    /// `strom, dts, pts, dauer, groesse, pruefsumme`.
    static func lesen(_ d: Data) -> [Strom] {
        var basis: [Int: Double] = [:], video: [Int: Bool] = [:], pakete: [Int: [Paket]] = [:]
        var reihenfolge: [Int] = []
        for zeile in d.split(separator: 10, omittingEmptySubsequences: true) {
            guard let erstes = zeile.first else { continue }
            if erstes == UInt8(ascii: "#") {
                let t = String(decoding: zeile, as: UTF8.self)
                func kopf(_ name: String) -> (Int, String)? {
                    guard t.hasPrefix("#" + name + " "), let p = t.firstIndex(of: ":") else { return nil }
                    let n = Int(t[t.index(t.startIndex, offsetBy: name.count + 2)..<p].trimmingCharacters(in: .whitespaces))
                    return n.map { ($0, t[t.index(after: p)...].trimmingCharacters(in: .whitespaces)) }
                }
                if let (n, w) = kopf("tb") {
                    let teile = w.split(separator: "/").compactMap { Double($0) }
                    if teile.count == 2, teile[1] > 0 { basis[n] = teile[0] / teile[1] }
                } else if let (n, w) = kopf("media_type") {
                    video[n] = w == "video"
                    if w == "video" || w == "audio" { reihenfolge.append(n) }
                }
                continue
            }
            // strom, dts, pts, dauer: ganze Zahlen, durch Komma und Leerzeichen getrennt
            var felder: [Int64] = [], wert: Int64 = 0, negativ = false, inZahl = false
            for b in zeile {
                if b >= 48, b <= 57 { wert = wert * 10 + Int64(b - 48); inZahl = true }
                else if b == UInt8(ascii: "-") { negativ = true }
                else if b == UInt8(ascii: ",") {
                    felder.append(inZahl ? (negativ ? -wert : wert) : Int64.min)
                    wert = 0; negativ = false; inZahl = false
                    if felder.count == 4 { break }
                }
            }
            guard felder.count == 4, felder[2] != Int64.min, let tb = basis[Int(felder[0])] else { continue }
            pakete[Int(felder[0]), default: []].append(Paket(pts: Double(felder[2]) * tb, dauer: Double(max(0, felder[3])) * tb))
        }
        return reihenfolge.map { Strom(index: $0, video: video[$0] ?? false, pakete: (pakete[$0] ?? []).sorted { $0.pts < $1.pts }) }
    }

    // MARK: Pruefen

    /// Haeufigster Abstand (Median der positiven Abstaende; ohne Abstaende der Median der Dauern).
    static func schritt(_ p: [Paket]) -> Double {
        var a = zip(p, p.dropFirst()).map { $1.pts - $0.pts }.filter { $0 > 0.0005 }
        if a.isEmpty { a = p.map(\.dauer).filter { $0 > 0 } }
        guard !a.isEmpty else { return 0 }
        a.sort()
        return a[a.count / 2]
    }

    /// Uebliche Bilddauern (23,976, 24, 25, 29,97, 30, 50, 59,94, 60 Bilder/s).
    static let bilddauern: [Double] = [1001.0 / 24000, 1.0 / 24, 1.0 / 25, 1001.0 / 30000, 1.0 / 30, 1.0 / 50, 1001.0 / 60000, 1.0 / 60]

    /// Bilddauer des Bildstroms fuer Dauer- und Bildzahl-Pruefung. Matroska rundet Zeitstempel auf
    /// Millisekunden: bei 23,976 Bildern/s ist der Median der Abstaende 42 statt 41,708 ms, das gaebe 0,7 %
    /// zu wenig erwartete Bilder (Handprobe Sitzung 19: "240 Bilder statt 238"). Deshalb der mittlere
    /// Abstand aller Abstaende hoechstens `toleranz` neben dem Median (Rundungen heben sich auf, Luecken und
    /// doppelte fallen heraus), eingerastet auf eine uebliche Bilddauer, wenn eine auf 0,2 ms passt.
    static func bilddauer(_ p: [Paket]) -> Double {
        let median = schritt(p)
        let nahe = zip(p, p.dropFirst()).map { $1.pts - $0.pts }.filter { abs($0 - median) <= toleranz + 1e-9 }
        guard median > 0, !nahe.isEmpty else { return median }
        let mittel = nahe.reduce(0, +) / Double(nahe.count)
        let naechste = bilddauern.min { abs($0 - mittel) < abs($1 - mittel) }!
        return abs(naechste - mittel) < 0.0002 ? naechste : mittel
    }

    static func sekunden(_ s: Double) -> String { String(format: "%.3f s", s) }
    static func millis(_ s: Double) -> String { String(format: "%.1f ms", s * 1000) }

    /// `soll`: Dauer der Quelle in Sekunden; `fugen`: Lage der Fugen im Ergebnis (Sekunden ab dem
    /// ersten Bild).
    /// `bildFuge`: erlaubte Abweichung des Bildes an Fugen (harte Telecine), darunter nur ein Hinweis.
    static func pruefen(_ stroeme: [Strom], soll: Double, fugen: [Double], bildFuge: Double? = nil) -> Ergebnis {
        var r = Ergebnis()
        guard let bild = stroeme.first(where: \.video), let erstes = bild.pakete.first, let letztes = bild.pakete.last else {
            r.befunde.append(Befund(art: "kein_bild", text: "kein Bild im Ergebnis"))
            return r
        }
        let bilddauer = bilddauer(bild.pakete)
        let lage = fugen.map { erstes.pts + $0 }
        let grenze = Double(fugen.count + 1)
        r.bilder = bild.pakete.count
        r.dauer = letztes.pts + (letztes.dauer > 0 ? letztes.dauer : bilddauer) - erstes.pts
        if bilddauer > 0, abs(r.dauer - soll) > grenze * bilddauer + 0.001 {
            r.befunde.append(Befund(art: "dauer", text: "Dauer \(sekunden(r.dauer)) statt \(sekunden(soll)) (erlaubt \(millis(grenze * bilddauer)))",
                                    wert: r.dauer, erwartet: soll))
        }
        if bilddauer > 0 {
            let erwartet = (soll / bilddauer).rounded()
            if abs(Double(r.bilder) - erwartet) > grenze {
                r.befunde.append(Befund(art: "bilder", text: "\(r.bilder) Bilder statt \(Int(erwartet)) (erlaubt \(Int(grenze)) mehr oder weniger)",
                                        wert: Double(r.bilder), erwartet: erwartet))
            }
        }
        var ton = 0
        for s in stroeme {
            let name: String
            if s.video { guard s.index == bild.index else { continue }; name = "Bild" } else { ton += 1; name = "Ton \(ton)" }
            let soll = schritt(s.pakete)
            var quelle = 0
            for (a, b) in zip(s.pakete, s.pakete.dropFirst()) {
                let d = b.pts - a.pts
                guard abs(d - soll) > toleranz else { continue }
                let fuge = lage.firstIndex { abs($0 - a.pts) <= umkreis || abs($0 - b.pts) <= umkreis }.map { $0 + 1 }
                let art = d < 0.0005 ? "doppelt" : (d > soll ? "luecke" : "zu_dicht")
                let wort = ["doppelt": "doppelter Zeitstempel", "luecke": "Luecke", "zu_dicht": "zu dicht"][art]!
                let wo = fuge.map { "Fuge \($0) bei \(sekunden(lage[$0 - 1] - erstes.pts)): " } ?? ""
                let text = "\(wo)\(name) \(wort) \(String(format: "%.3f", a.pts)) -> \(String(format: "%.3f", b.pts)) (\(millis(d)) statt \(millis(soll)))"
                if let erlaubt = bildFuge, s.video, fuge != nil, art != "doppelt", abs(d - soll) <= erlaubt + toleranz {
                    r.hinweise.append("Telecine: \(text), bis ein Halbbild erlaubt")
                } else if fuge != nil || art == "doppelt" {
                    r.befunde.append(Befund(art: art, text: text, fuge: fuge, spur: name, zeit: a.pts, wert: d, erwartet: soll))
                } else {
                    quelle += 1
                    if quelle <= 3 { r.hinweise.append("Quelle: " + text) }
                }
            }
            if quelle > 3 { r.hinweise.append("Quelle: \(name) \(quelle) Unregelmaessigkeiten ausserhalb der Fugen") }
        }
        return r
    }

    // MARK: Ablauf

    /// Pakete lesen, pruefen, ueber jede Fuge dekodieren. `ordner`: fuer die Paketliste (wird geloescht).
    static func ausfuehren(ffmpeg: String, pfad: String, soll: Double, fugen: [Double], ordner: String, bildFuge: Double? = nil) async throws -> Ergebnis {
        let liste = ordner + "/pakete.framecrc"
        defer { try? FileManager.default.removeItem(atPath: liste) }
        let e = try await Unterprozess(ffmpeg, ["-nostdin", "-hide_banner", "-v", "error", "-y", "-i", pfad, "-map", "0:v:0", "-map", "0:a?",
                                                "-c", "copy", "-f", "framecrc", liste]).lauf()
        try Task.checkCancellation()
        guard e.status == 0 else { throw DienstFehler.programm("ffmpeg beim Pruefen \(e.status): \(e.fehlertext.suffix(400))") }
        let stroeme = lesen(try Data(contentsOf: URL(fileURLWithPath: liste), options: .mappedIfSafe))
        var r = pruefen(stroeme, soll: soll, fugen: fugen, bildFuge: bildFuge)
        let start = stroeme.first(where: \.video)?.pakete.first?.pts ?? 0
        for (i, f) in fugen.enumerated() {
            let von = max(0, start + f - dekodierbereich / 2)
            let d = try await Unterprozess(ffmpeg, ["-nostdin", "-hide_banner", "-v", "error", "-ss", String(format: "%.3f", von), "-i", pfad,
                                                    "-t", String(format: "%.3f", dekodierbereich), "-map", "0:v:0", "-map", "0:a?", "-f", "null", "-"]).lauf()
            try Task.checkCancellation()
            let zeilen = d.fehlertext.split(separator: "\n").map(String.init)
            if d.status != 0 || !zeilen.isEmpty {
                let erste = zeilen.first ?? "Status \(d.status)"
                r.befunde.append(Befund(art: "dekodieren", text: "Fuge \(i + 1) bei \(sekunden(f)): ffmpeg: \(erste)"
                                        + (zeilen.count > 1 ? " (und \(zeilen.count - 1) weitere)" : ""), fuge: i + 1, zeit: f))
            }
        }
        return r
    }

    /// Meldung fuer den Auftrag (`fehler`, `meldung_code` `ergebnis_unstimmig`).
    static func meldung(_ befunde: [Befund]) -> Meldung {
        Meldung("ergebnis_unstimmig", ["anzahl": .ganz(befunde.count),
                                       "befunde": .liste(befunde.prefix(5).map { .text($0.text) }),
                                       "einzelheiten": .liste(befunde.prefix(50).map(\.json))])
    }
}
