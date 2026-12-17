import FilmhortProtokoll
import Foundation

/// Selbstpruefung des Begleittons (Auftrag Server 70, Vorgabe 4), bevor die Tondatei gilt: Tondatei und Quelle werden
/// unabhaengig voneinander mit ffmpeg dekodiert, an mindestens 5 Stellen (Anfang, 25/50/75 %, Ende; je 20 s) und an
/// jedem Clip-Wechsel (je 10 s davor und danach). Die Quelle liest dafuer eigens den Bereich um die Stelle (Abbild:
/// ueber die Einstiegskarte des Clips; Datei: `-ss`), die Tondatei ab kurz vor der Stelle; beide schneiden auf genau
/// dieselben Abtastwerte der Zeitachse. Je Spur:
///
/// - Versatz per Kreuzkorrelation (unter 2 kHz, Summe der Kanaele; grob auf 4,8 kHz, dann fein): hoechstens 48
///   Abtastwerte (1 ms);
/// - Fehlerabstand unter 2 kHz je Kanal nach dem Ausrichten (LFE unter 120 Hz; Kanaele unter -60 dBFS zaehlen nicht):
///   mindestens 25 dB;
/// - Pegel (Energie aller Kanaele, volles Band): hoechstens 0,5 dB Abweichung;
/// - keine Uebersteuerung, gemessen an der Quelle: Spitze hoechstens 0,5 dB ueber der der Quelle (ab 0 dBFS); kommt die
///   Quelle nicht ueber 0 dBFS, hoechstens 48 Werte darueber (`uebersteuerung`);
/// - Dauer: die Tondatei hat genau so viele Rahmen, wie die Laufzeit aufgerundet braucht (± 1 Rahmen zur Playlist).
///
/// Stille Stellen (Quelle unter -55 dBFS) messen keinen Versatz; dort muss auch die Tondatei still sein (unter -45
/// dBFS). Eine stille Hauptstelle wird bis zu sechsmal um 30 s verschoben. Es braucht mindestens 5 Stellen mit Signal.
enum Begleittonpruefung {
    static let versatzGrenze = 48
    static let fehlerabstandMindestens = 25.0
    static let pegelGrenze = 0.5
    static let stilleQuelle = -55.0
    static let stilleErgebnis = -45.0
    static let mindestensStellen = 5
    /// Wie weit die Spitze der Tondatei ueber der der Quelle liegen darf (dB), siehe `uebersteuerung`.
    static let spitzeSpielraum = 0.5
    /// Suche des Versatzes: ± 0,25 s.
    static let suchweite = 12_000

    struct Stelle: Sendable, Equatable {
        /// Abtastwerte in der Tondatei.
        var beginn: Int
        var laenge: Int
        /// `anfang`, `verteilt`, `ende`, `clip_vor`, `clip_nach`.
        var art: String
        var teil: Int
    }

    struct Messung: Sendable, Equatable, Codable {
        var versatz: Int?
        /// Kleinster Fehlerabstand ueber die Kanaele mit Signal (dB), je Kanal daneben.
        var fehlerabstand: Double?
        var fehlerabstandKanaele: [Double?]
        /// Ergebnis gegen Quelle (dB).
        var pegel: Double?
        /// Spitze der Tondatei und der Quelle (dBFS).
        var spitze: Double
        var spitzeQuelle: Double
        var ueber: Int
        /// Werte der Quelle ueber 0 dBFS (nil in Berichten von vor Server-Sitzung 84).
        var ueberQuelle: Int? = nil
        var still: Bool
        var pegelQuelle: Double
        var pegelErgebnis: Double

        enum CodingKeys: String, CodingKey {
            case versatz, fehlerabstand, fehlerabstandKanaele = "fehlerabstand_kanaele", pegel, spitze, spitzeQuelle = "spitze_quelle"
            case ueber, ueberQuelle = "ueber_quelle", still, pegelQuelle = "pegel_quelle", pegelErgebnis = "pegel_ergebnis"
        }
    }

    struct SpurStelle: Sendable, Codable {
        var spur: Int
        var messung: Messung
        var befund: String?
    }

    struct StelleBericht: Sendable, Codable {
        var beginn: Double
        var laenge: Double
        var art: String
        var teil: Int
        var spuren: [SpurStelle]
    }

    struct SpurBericht: Sendable, Codable {
        var spur: Int
        var sprache: String?
        var belegungQuelle: String
        var belegungZiel: String
        var versatzMax: Int?
        var fehlerabstandMin: Double?
        var pegelMax: Double?
        var spitze: Double?
        var stellen: Int
        var gemessen: Int

        enum CodingKeys: String, CodingKey {
            case spur, sprache, belegungQuelle = "belegung_quelle", belegungZiel = "belegung_ziel", versatzMax = "versatz_max"
            case fehlerabstandMin = "fehlerabstand_min", pegelMax = "pegel_max", spitze, stellen, gemessen
        }
    }

    struct Bericht: Sendable, Codable {
        var bestanden: Bool
        var dauerSoll: Double
        var dauerIst: Double
        var rahmen: Int
        var teile: Int
        var spuren: [SpurBericht]
        var stellen: [StelleBericht]
        var befunde: [String]
        var grenzen: [String: Double]

        enum CodingKeys: String, CodingKey {
            case bestanden, dauerSoll = "dauer_soll", dauerIst = "dauer_ist", rahmen, teile, spuren, stellen, befunde, grenzen
        }

        /// Kurzfassung fuer `meldung_werte` und `Auftrag.ergebnis.pruefung` (unter 16 KiB).
        var zusammenfassung: [String: JSONWert] {
            var r: [String: JSONWert] = [
                "bestanden": .bool(bestanden), "dauer_soll": .zahl(r3(dauerSoll)), "dauer_ist": .zahl(r3(dauerIst)),
                "stellen": .ganz(stellen.count), "teile": .ganz(teile),
                "befunde": .liste(befunde.prefix(10).map { .text(String($0.prefix(300))) }),
            ]
            r["spuren"] = .liste(spuren.map { s in
                var o: [String: JSONWert] = ["spur": .ganz(s.spur), "belegung": .text(s.belegungQuelle + " -> " + s.belegungZiel),
                                             "gemessen": .ganz(s.gemessen), "stellen": .ganz(s.stellen)]
                if let v = s.versatzMax { o["versatz_max"] = .ganz(v) }
                if let f = s.fehlerabstandMin { o["fehlerabstand_min"] = .zahl(r1(f)) }
                if let p = s.pegelMax { o["pegel_max"] = .zahl(r3(p)) }
                if let x = s.spitze { o["spitze"] = .zahl(r1(x)) }
                if let l = s.sprache { o["sprache"] = .text(l) }
                return .objekt(o)
            })
            return r
        }
    }

    static func r1(_ d: Double) -> Double { (d * 10).rounded() / 10 }
    static func r3(_ d: Double) -> Double { (d * 1000).rounded() / 1000 }

    // MARK: Stellen

    /// Hauptstellen (Anfang, 25/50/75 %, Ende) und je Clip-Wechsel eine Stelle davor und danach, jede innerhalb eines
    /// Teils.
    static func stellen(_ grenzen: [Int], laenge: Int = 20 * Begleitton.abtastrate, clip: Int = 10 * Begleitton.abtastrate) -> [Stelle] {
        let gesamt = grenzen.last ?? 0
        guard gesamt > 0 else { return [] }
        var r: [Stelle] = []
        let l = min(laenge, gesamt)
        for (art, mitte) in [("anfang", -1.0), ("verteilt", 0.25), ("verteilt", 0.5), ("verteilt", 0.75), ("ende", 2.0)] {
            let beginn = mitte < 0 ? 0 : mitte > 1 ? gesamt - l : Int(Double(gesamt) * mitte) - l / 2
            r.append(inTeil(beginn, l, art, grenzen))
        }
        for k in 1..<max(1, grenzen.count - 1) {
            let b = grenzen[k]
            let vor = min(clip, b - grenzen[k - 1]), nach = min(clip, grenzen[k + 1] - b)
            if vor > 0 { r.append(Stelle(beginn: b - vor, laenge: vor, art: "clip_vor", teil: k - 1)) }
            if nach > 0 { r.append(Stelle(beginn: b, laenge: nach, art: "clip_nach", teil: k)) }
        }
        return r
    }

    /// Stelle `beginn..<beginn+laenge` in einen Teil schieben (und hoechstens auf dessen Laenge kuerzen).
    static func inTeil(_ beginn: Int, _ laenge: Int, _ art: String, _ g: [Int]) -> Stelle {
        let gesamt = g.last ?? 0
        let b0 = max(0, min(beginn, gesamt - laenge))
        let k = max(0, (g.lastIndex { $0 <= b0 } ?? 0).clampedTeil(g.count))
        let von = g[k], bis = g[k + 1]
        let l = min(laenge, bis - von)
        let b = min(max(b0, von), bis - l)
        return Stelle(beginn: b, laenge: l, art: art, teil: k)
    }

    // MARK: Pruefen

    static func pruefen(plan: Begleitton.Plan, belegungen: [Begleitton.Belegung], tondatei: String, quelle: Begleitton.Quelle,
                        ffmpeg: String, ordner: String, fortschritt: @escaping @Sendable (Double, String) -> Void) async throws -> Bericht {
        var befunde: [String] = []
        let rahmen = try Begleitton.rahmenLesenMatroska(tondatei, ffmpeg: ffmpeg)
        let dauerIst = Double(plan.rahmenZahl * Begleitton.rahmen) / Double(Begleitton.abtastrate)
        let dauerSoll = Double(plan.gesamt) / Double(Begleitton.abtastrate)
        for (k, n) in rahmen.enumerated() where n != plan.rahmenZahl {
            befunde.append("Spur \(plan.spuren[k].spur): \(n) Rahmen in der Tondatei, erwartet \(plan.rahmenZahl) (Dauer \(Werkzeuge.zeit(dauerSoll)))")
        }
        if abs(dauerIst - dauerSoll) * Double(Begleitton.abtastrate) >= Double(Begleitton.rahmen) {
            befunde.append(String(format: "Dauer %.3f s statt %.3f s", dauerIst, dauerSoll))
        }

        var offen = stellen(plan.grenzen)
        var berichte: [StelleBericht] = []
        var verschoben: [Int: Int] = [:]
        var i = 0
        while i < offen.count {
            try Task.checkCancellation()
            let s = offen[i]
            fortschritt(Double(i) / Double(max(1, offen.count)), "Stelle \(i + 1) von \(offen.count) (\(Werkzeuge.zeit(Double(s.beginn) / 48_000)))")
            // Technischer Fehler an einer Stelle (Laden, ffmpeg): einmal wiederholen, bevor die Pruefung aufgibt
            let messungen: [Messung]
            do {
                messungen = try await messeStelle(s, plan: plan, belegungen: belegungen, tondatei: tondatei, quelle: quelle,
                                                  ffmpeg: ffmpeg, ordner: ordner)
            } catch where !(error is CancellationError) && !Task.isCancelled {
                fortschritt(Double(i) / Double(max(1, offen.count)), "Stelle \(i + 1) noch einmal (\(error))")
                messungen = try await messeStelle(s, plan: plan, belegungen: belegungen, tondatei: tondatei, quelle: quelle,
                                                  ffmpeg: ffmpeg, ordner: ordner)
            }
            let allesStill = messungen.allSatisfy(\.still)
            // stille Hauptstelle: bis zu sechsmal 30 s weiter (Clip-Wechsel liegen oft in der Stille, die bleiben)
            if allesStill, ["anfang", "verteilt", "ende"].contains(s.art), verschoben[i, default: 0] < 6 {
                let schritt = 30 * Begleitton.abtastrate * (s.art == "ende" ? -1 : 1)
                let neu = inTeil(s.beginn + schritt, s.laenge, s.art, plan.grenzen)
                if neu.beginn != s.beginn {
                    verschoben[i, default: 0] += 1
                    offen[i] = neu
                    continue
                }
            }
            var spuren: [SpurStelle] = []
            for (k, m) in messungen.enumerated() {
                let b = bewerte(m)
                if let b { befunde.append("Spur \(plan.spuren[k].spur) bei \(Werkzeuge.zeit(Double(s.beginn) / 48_000)) (\(s.art)): \(b)") }
                spuren.append(SpurStelle(spur: plan.spuren[k].spur, messung: m, befund: b))
            }
            berichte.append(StelleBericht(beginn: r3(Double(s.beginn) / 48_000), laenge: r3(Double(s.laenge) / 48_000), art: s.art,
                                          teil: s.teil + 1, spuren: spuren))
            i += 1
        }
        var spurBerichte: [SpurBericht] = []
        for (k, sp) in plan.spuren.enumerated() {
            let ms = berichte.map { $0.spuren[k].messung }
            let gemessen = ms.filter { !$0.still }
            spurBerichte.append(SpurBericht(spur: sp.spur, sprache: sp.sprache, belegungQuelle: belegungen[k].quelle,
                                            belegungZiel: belegungen[k].ziel,
                                            versatzMax: gemessen.compactMap(\.versatz).map(abs).max(),
                                            fehlerabstandMin: gemessen.compactMap(\.fehlerabstand).min(),
                                            pegelMax: gemessen.compactMap(\.pegel).max { abs($0) < abs($1) },
                                            spitze: ms.map(\.spitze).max(), stellen: ms.count, gemessen: gemessen.count))
            if gemessen.count < mindestensStellen {
                befunde.append("Spur \(sp.spur): nur \(gemessen.count) Stellen mit Signal, mindestens \(mindestensStellen)")
            }
        }
        return Bericht(bestanden: befunde.isEmpty, dauerSoll: r3(dauerSoll), dauerIst: r3(dauerIst), rahmen: plan.rahmenZahl,
                       teile: plan.teile?.count ?? 1, spuren: spurBerichte, stellen: berichte, befunde: befunde,
                       grenzen: ["versatz": Double(versatzGrenze), "fehlerabstand": fehlerabstandMindestens, "pegel": pegelGrenze,
                                 "spitze_ueber_quelle_db": spitzeSpielraum, "stille_quelle_db": stilleQuelle])
    }

    /// Uebersteuerung gemessen an der Quelle (Server-Sitzung 84; vorher pauschal ueber +0,5 dBFS oder mehr als 48 Werte
    /// ueber 0 dBFS). Am Pi lag die Quelle (DTS, als Gleitkomma dekodiert) bei +0,11 dBFS, die Tondatei bei +0,27 dBFS:
    /// der Kodierfehler an einer Spitze hebt sie etwas an (Overshoot). Bei einem Fehlerabstand von mindestens 25 dB ist der
    /// Fehler hoechstens rund 5,6 % des Signals, an einer Spitze also hoechstens 20·log10(1,056) ≈ 0,47 dB. Daher:
    /// - Befund, wenn die Spitze der Tondatei mehr als `spitzeSpielraum` (0,5 dB) ueber der Spitze der Quelle liegt, gerechnet
    ///   ab mindestens 0 dBFS (unter 0 dBFS uebersteuert nichts);
    /// - Befund, wenn die Quelle nicht ueber 0 dBFS kommt, die Tondatei aber mehr als 48 Werte darueber hat (dort wuerde
    ///   eine Wiedergabe in Ganzzahlen abschneiden, die Quelle nicht).
    static func uebersteuerung(_ m: Messung) -> String? {
        let bezug = max(m.spitzeQuelle, 0)
        if m.spitze > bezug + spitzeSpielraum {
            return String(format: "Uebersteuerung (Spitze %+.1f dBFS, Quelle %+.1f dBFS, %d Werte ueber 0 dBFS)", m.spitze, m.spitzeQuelle, m.ueber)
        }
        if m.spitzeQuelle <= 0, m.ueber > versatzGrenze {
            return String(format: "Uebersteuerung (%d Werte ueber 0 dBFS, Quelle nicht ueber 0 dBFS; Spitze %+.1f dBFS)", m.ueber, m.spitze)
        }
        return nil
    }

    /// nil = bestanden, sonst der Grund.
    static func bewerte(_ m: Messung) -> String? {
        var r: [String] = []
        if m.still {
            if m.pegelErgebnis > stilleErgebnis { r.append(String(format: "Quelle still, Tondatei %.1f dBFS", m.pegelErgebnis)) }
        } else {
            if let v = m.versatz, abs(v) > versatzGrenze { r.append("Versatz \(v) Abtastwerte (\(String(format: "%.2f", Double(v) / 48)) ms)") }
            if m.versatz == nil { r.append("Versatz nicht messbar") }
            if let f = m.fehlerabstand, f < fehlerabstandMindestens { r.append(String(format: "Fehlerabstand %.1f dB", f)) }
            if let p = m.pegel, abs(p) > pegelGrenze { r.append(String(format: "Pegel %+.2f dB", p)) }
        }
        if let u = uebersteuerung(m) { r.append(u) }
        return r.isEmpty ? nil : r.joined(separator: ", ")
    }

    /// Quelle und Tondatei an einer Stelle dekodieren und je Spur messen.
    static func messeStelle(_ s: Stelle, plan: Begleitton.Plan, belegungen: [Begleitton.Belegung], tondatei: String,
                            quelle: Begleitton.Quelle, ffmpeg: String, ordner: String) async throws -> [Messung] {
        let fm = FileManager.default
        let beginnS = Double(s.beginn) / Double(Begleitton.abtastrate)
        let laengeS = Double(s.laenge) / Double(Begleitton.abtastrate)
        // E-AC-3 traegt im LFE nur bis 120 Hz (DTS ebenso, eine verlustfreie Quelle aber mehr): dort vergleicht der
        // Fehlerabstand nur, was unter 120 Hz liegt
        func graph(_ eingaenge: [String], _ ketten: [String], _ praefix: String) -> (String, [String]) {
            var g: [String] = [], aus: [String] = []
            for k in eingaenge.indices {
                let lfe = belegungen[k].ziel.contains(".1") ? ",lowpass=f=120:p=2:c=LFE,lowpass=f=120:p=2:c=LFE" : ""
                g.append("\(eingaenge[k])\(ketten[k]),asplit=2[v\(k)][t\(k)];[t\(k)]lowpass=f=2000:p=2,lowpass=f=2000:p=2\(lfe)[l\(k)]")
                aus += ["-map", "[v\(k)]", "-f", "f32le", "\(ordner)/\(praefix)-voll-\(k).f32", "-map", "[l\(k)]", "-f", "f32le", "\(ordner)/\(praefix)-tief-\(k).f32"]
            }
            return (g.joined(separator: ";"), aus)
        }
        // Quelle
        var teil: Begleitton.Teil?
        var qStart = beginnS, qVorsatz: [String] = []
        if let teile = plan.teile {
            let t = teile[s.teil]
            qStart = Double(t.ein) / 90_000 + Double(s.beginn - plan.grenzen[s.teil]) / Double(Begleitton.abtastrate)
            let vonPts = Int64((qStart - 2) * 90_000), bisPts = Int64((qStart + laengeS + 2) * 90_000)
            let von = t.marken.last { $0.pts <= vonPts }?.byte ?? t.von
            let bis = t.marken.first { $0.pts >= bisPts }?.byte ?? t.bis
            teil = Begleitton.Teil(von: max(t.von, min(von, t.bis - 1)), bis: min(t.bis, max(bis, von + 1)), ein: t.ein, aus: t.aus, start: t.start)
        } else {
            qVorsatz = ["-ss", Begleitton.zahl(max(0, qStart - 3))]
        }
        let ketten = belegungen.map { Begleitton.kette(start: qStart, ende: qStart + laengeS, anzahl: s.laenge, belegung: $0) }
        let (qg, qa) = graph(plan.spuren.map(Begleitton.eingang), ketten, "q")
        var qArgs = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-copyts"]
        if case let .datei(p) = quelle.art { qArgs += qVorsatz + ["-i", p] } else { qArgs += quelle.eingabeArgumente }
        qArgs += ["-filter_complex", qg] + qa
        let q = try await quelle.lauf(ffmpeg: ffmpeg, teil: teil, argumente: qArgs)
        guard q.status == 0 else { throw DienstFehler.programm("ffmpeg (Pruefung, Quelle bei \(Werkzeuge.zeit(beginnS))) \(q.status): \(q.fehlertext.suffix(300))") }
        // Tondatei
        let zKetten = belegungen.map { b in
            Begleitton.kette(start: beginnS, ende: beginnS + laengeS, anzahl: s.laenge,
                             belegung: Begleitton.Belegung(quelle: b.ziel, ziel: b.ziel, kanaele: b.kanaele, mischung: nil))
        }
        let (zg, za) = graph(plan.spuren.indices.map { "[0:a:\($0)]" }, zKetten, "z")
        let zArgs = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-copyts", "-ss", Begleitton.zahl(max(0, beginnS - 1)), "-i", tondatei,
                     "-filter_complex", zg] + za
        let z = try await Unterprozess(ffmpeg, zArgs).lauf()
        guard z.status == 0 else { throw DienstFehler.programm("ffmpeg (Pruefung, Tondatei bei \(Werkzeuge.zeit(beginnS))) \(z.status): \(z.fehlertext.suffix(300))") }
        var r: [Messung] = []
        for k in plan.spuren.indices {
            let namen = ["q-voll", "z-voll", "q-tief", "z-tief"].map { "\(ordner)/\($0)-\(k).f32" }
            defer { for n in namen { try? fm.removeItem(atPath: n) } }
            let d = try namen.map(lesen)
            r.append(messen(quelle: d[0], ergebnis: d[1], quelleTief: d[2], ergebnisTief: d[3], kanaele: belegungen[k].kanaele))
        }
        return r
    }

    static func lesen(_ pfad: String) throws -> [Float] {
        let d = try Data(contentsOf: URL(fileURLWithPath: pfad))
        return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    // MARK: Messen

    static func db(_ x: Double) -> Double { x > 0 ? 10 * log10(x) : -200 }

    /// Versatz, Fehlerabstand, Pegel und Spitze einer Spur an einer Stelle; Werte verschachtelt (f32le, `kanaele` je
    /// Abtastwert). Positiver Versatz: die Tondatei ist spaeter als die Quelle.
    static func messen(quelle q: [Float], ergebnis e: [Float], quelleTief qt: [Float], ergebnisTief et: [Float], kanaele c: Int,
                       suchweite: Int = suchweite) -> Messung {
        // Ueber Puffer-Zeiger: dieselbe Rechnung ohne Grenzpruefung je Zugriff (im Debug-Bau der Tests sonst Minuten je
        // Pruefung, unter Linux ueber 300 s fuer einen Test; Server-Sitzung 79)
        q.withUnsafeBufferPointer { q in
            e.withUnsafeBufferPointer { e in
                qt.withUnsafeBufferPointer { qt in
                    et.withUnsafeBufferPointer { et in
                        messen(q, e, qt, et, kanaele: c, suchweite: suchweite)
                    }
                }
            }
        }
    }

    private static func messen(_ q: UnsafeBufferPointer<Float>, _ e: UnsafeBufferPointer<Float>, _ qt: UnsafeBufferPointer<Float>,
                               _ et: UnsafeBufferPointer<Float>, kanaele c: Int, suchweite: Int) -> Messung {
        let n = min(q.count, e.count, qt.count, et.count) / c
        func energie(_ x: UnsafeBufferPointer<Float>, _ von: Int, _ bis: Int) -> Double {
            var s = 0.0
            for i in (von * c)..<(bis * c) { s += Double(x[i]) * Double(x[i]) }
            return s / Double(max(1, (bis - von) * c))
        }
        var spitze: Float = 0, spitzeQ: Float = 0, ueber = 0, ueberQ = 0
        for i in 0..<(n * c) {
            let a = abs(e[i]); if a > spitze { spitze = a }; if a > 1 { ueber += 1 }
            let b = abs(q[i]); if b > spitzeQ { spitzeQ = b }; if b > 1 { ueberQ += 1 }
        }
        let pq = db(energie(q, 0, n)), pe = db(energie(e, 0, n))
        let still = pq < stilleQuelle
        var m = Messung(versatz: nil, fehlerabstand: nil, fehlerabstandKanaele: Array(repeating: nil, count: c), pegel: nil,
                        spitze: 20 * log10(Double(max(spitze, 1e-10))), spitzeQuelle: 20 * log10(Double(max(spitzeQ, 1e-10))),
                        ueber: ueber, ueberQuelle: ueberQ, still: still, pegelQuelle: r1(pq), pegelErgebnis: r1(pe))
        guard !still, n > 2 * suchweite / 4 else { return m }
        // Summe der Kanaele unter 2 kHz
        var mq = [Double](repeating: 0, count: n), me = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var a = 0.0, b = 0.0
            for k in 0..<c { a += Double(qt[i * c + k]); b += Double(et[i * c + k]) }
            mq[i] = a; me[i] = b
        }
        // Ausschnitt: die Mitte, so dass die Suche in die Stelle passt
        let w = min(suchweite, n / 4)
        let seg0 = w, seg1 = n - w
        let best = mq.withUnsafeBufferPointer { q in
            me.withUnsafeBufferPointer { e in
                func korrelation(_ lag: Int, schritt: Int) -> Double {
                    var s = 0.0, ee = 0.0, i = seg0
                    while i < seg1 { let j = i + lag; let x = e[j]; s += q[i] * x; ee += x * x; i += schritt }
                    return ee > 0 ? s / ee.squareRoot() : -.infinity
                }
                var best = 0, bestWert = -Double.infinity
                var lag = -w
                while lag <= w { let v = korrelation(lag, schritt: 10); if v > bestWert { bestWert = v; best = lag }; lag += 10 }
                let grob = best
                bestWert = -.infinity
                for l in max(-w, grob - 15)...min(w, grob + 15) { let v = korrelation(l, schritt: 1); if v > bestWert { bestWert = v; best = l } }
                return best
            }
        }
        m.versatz = best
        // Fehlerabstand je Kanal (ausgerichtet), Pegel ueber alle Kanaele (volles Band)
        let von = max(0, -best), bis = min(n, n - best)
        var kleinster: Double?
        for k in 0..<c {
            var p = 0.0, f = 0.0
            for i in von..<bis {
                let a = Double(qt[i * c + k]), b = Double(et[(i + best) * c + k])
                p += a * a; f += (a - b) * (a - b)
            }
            guard db(p / Double(max(1, bis - von))) > -60 else { continue }
            let x = r1(db(p / max(f, 1e-30)))
            m.fehlerabstandKanaele[k] = x
            kleinster = min(kleinster ?? x, x)
        }
        m.fehlerabstand = kleinster
        var pa = 0.0, pb = 0.0
        for i in von..<bis { for k in 0..<c { let a = Double(q[i * c + k]), b = Double(e[(i + best) * c + k]); pa += a * a; pb += b * b } }
        m.pegel = r3(db(pb) - db(pa))
        return m
    }
}

private extension Int {
    /// Index eines Teils (Grenzen haben einen Eintrag mehr als Teile).
    func clampedTeil(_ grenzen: Int) -> Int { Swift.min(self, grenzen - 2) }
}

extension Begleitton {
    /// Rahmen je Spur der fertigen Tondatei (Pakete, `ffmpeg -c copy -f framecrc`).
    static func rahmenLesenMatroska(_ pfad: String, ffmpeg: String) throws -> [Int] {
        // Zeilenweise zaehlen, nicht die ganze Ausgabe: `Unterprozess` behaelt hoechstens 1 MiB, das sind rund 18 000
        // Zeilen; am Pi zaehlte die Pruefung so 6025 statt 323615 Rahmen je Spur (auf-542, Server-Sitzung 84)
        let zaehler = Ablage<[Int: Int]>()
        let e = try Unterprozess(ffmpeg, ["-nostdin", "-hide_banner", "-v", "error", "-i", pfad, "-map", "0:a", "-c", "copy", "-f", "framecrc", "-"])
            .warten { kennung, z in
                guard kennung == 1, !z.hasPrefix("#"), let k = Int(z.prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)) else { return }
                zaehler.aendere { var d = $0 ?? [:]; d[k, default: 0] += 1; $0 = d }
            }
        guard e.status == 0 else { throw DienstFehler.programm("ffmpeg (Rahmen zaehlen) \(e.status): \(e.fehlertext.suffix(300))") }
        let je = zaehler.wert ?? [:]
        return je.keys.sorted().map { je[$0]! }
    }
}
