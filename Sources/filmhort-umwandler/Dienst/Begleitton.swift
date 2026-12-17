import FilmhortProtokoll
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Begleitton (Auftrag Server 70, docs/umwandler.md 13): DTS-, DTS-HD- und TrueHD-Spuren einer Fassung einmal als
/// E-AC-3 in eine reine Tondatei (`.mka`) neben dem Original. Das Bild wird nie kopiert.
///
/// Ablauf:
/// 1. Kanalbelegung jeder Spur aus der Kopfzeile von ffmpeg (`Stream ... Audio: dts (DTS-HD MA), 48000 Hz, 7.1`);
///    7.1 und 6.1 werden ausdruecklich auf 5.1 gemischt (`pan`, je Seite Seiten- und Rueckkanal mit -3 dB), 5.1 bleibt,
///    Mono und Stereo bleiben. Eine unbekannte Belegung mit mehr als 6 Kanaelen ist ein Fehler (kein stilles Weglassen).
/// 2. Je Spur ein Encoder (`ffmpeg -f f32le -i <fifo> -c:a eac3 -b:a 640k -f eac3`), der aus einer benannten Pipe liest.
///    Vor das erste Sample kommen 1280 stille Abtastwerte, ans Ende so viele, dass die Rahmen voll werden; der erste
///    E-AC-3-Rahmen (nur Vorlauf und Encoder-Verzoegerung von 256 Abtastwerten) faellt beim Zusammenfuegen weg
///    (`-skip_initial_bytes`). So beginnt der erste Rahmen der Tondatei bei Zeit 0 mit dem ersten Sample, ohne
///    `CodecDelay`, und ein Decoder braucht keine Vorkenntnis.
/// 3. Je Teil (PlayItem: Bytes des Titelstroms; bei Dateien die ganze Datei) ein Decoder: `-copyts`, je Spur
///    `atrim` von IN bis OUT (Zeit des Clips), Zeit auf 0, `aresample` auf 48 kHz mit harter Korrektur von Luecken
///    ab 1 ms, Mischung, `apad`/`atrim` auf genau so viele Abtastwerte, wie der Teil in der Playlist lang ist (Grenzen
///    aus den aufsummierten 90-kHz-Zeiten, gerundet, also ohne Drift). Er schreibt in die Pipes der Encoder.
/// 4. Zusammenfuegen ohne neu zu rechnen (`-c copy -f matroska`), Sprache und Titel je Spur, Reihenfolge wie in der
///    Quelle.
/// 5. Selbstpruefung (`Begleittonpruefung`), bevor das Ergebnis abgeliefert wird.
enum Begleitton {
    static let abtastrate = 48_000
    /// Abtastwerte je E-AC-3-Rahmen (6 Bloecke zu 256).
    static let rahmen = 1536
    /// Stille vor dem ersten Sample: mit der Verzoegerung des Encoders (256) genau ein Rahmen, der wegfaellt.
    static let vorlauf = 1280
    static let bitrate = "640k"

    struct Spur: Sendable, Equatable {
        var spur: Int
        var codec: String
        var kanaele: Int?
        var sprache: String?
        var bezeichnung: String?
        /// Abbild: PID im Titelstrom.
        var pid: Int?
        /// Datei: Stelle unter den Tonspuren des Containers (ab 0, wie `-map 0:a:<index>`).
        var index: Int?
    }

    /// Ein Eintrag der Einstiegskarte: Zeit des Clips (90 kHz) und Byte im Titelstrom.
    struct Marke: Sendable, Equatable { var pts: Int64; var byte: Int }

    /// Ein PlayItem im Titelstrom.
    struct Teil: Sendable, Equatable {
        /// Bytes `von..<bis` im Titelstrom.
        var von: Int
        var bis: Int
        /// IN und OUT im Clip (90 kHz, wie die PTS).
        var ein: Int64
        var aus: Int64
        /// Beginn in der Playlist (90 kHz).
        var start: Int64
        var marken: [Marke] = []
    }

    struct Plan: Sendable, Equatable {
        var spuren: [Spur]
        /// nil: eine Datei (MKV, M2TS), Zeit des Containers.
        var teile: [Teil]?
        /// Laufzeit in Sekunden (Playlist bzw. Datei).
        var dauer: Double
        /// Abtastwert-Grenzen der Teile in der Tondatei, von 0 bis zur Gesamtzahl.
        var grenzen: [Int]
        var gesamt: Int { grenzen.last ?? 0 }
        var abbild: Bool { teile != nil }
        /// Rahmen der Tondatei (aufgerundet) und ihre Laufzeit in Abtastwerten.
        var rahmenZahl: Int { (gesamt + Begleitton.rahmen - 1) / Begleitton.rahmen }
    }

    // MARK: Plan aus dem Auftrag

    static func plan(_ a: Auftrag) throws -> Plan {
        let p = a.parameter ?? [:]
        guard let info = p["spurinfo"]?.liste, !info.isEmpty else { throw DienstFehler.auftrag("Begleitton ohne parameter.spurinfo") }
        let spuren: [Spur] = try info.map { w in
            guard let o = w.objekt, let n = o["spur"]?.ganz, let c = o["codec"]?.text else { throw DienstFehler.auftrag("parameter.spurinfo unvollstaendig") }
            return Spur(spur: n, codec: c, kanaele: o["kanaele"]?.ganz, sprache: o["sprache"]?.text, bezeichnung: o["bezeichnung"]?.text,
                        pid: o["pid"]?.ganz, index: o["index"]?.ganz)
        }
        if let roh = p["teile"]?.liste {
            let teile: [Teil] = try roh.map { w in
                guard let o = w.objekt, let von = o["von"]?.ganz, let bis = o["bis"]?.ganz, bis > von,
                      let ein = o["ein"]?.ganz, let aus = o["aus"]?.ganz, aus > ein, let start = o["start"]?.ganz else {
                    throw DienstFehler.auftrag("parameter.teile unvollstaendig")
                }
                let marken = (o["marken"]?.liste ?? []).compactMap { m -> Marke? in
                    guard let l = m.liste, l.count == 2, let t = l[0].ganz, let b = l[1].ganz else { return nil }
                    return Marke(pts: Int64(t), byte: b)
                }
                return Teil(von: von, bis: bis, ein: Int64(ein), aus: Int64(aus), start: Int64(start), marken: marken)
            }
            guard !teile.isEmpty else { throw DienstFehler.auftrag("parameter.teile leer") }
            guard spuren.allSatisfy({ $0.pid != nil }) else { throw DienstFehler.auftrag("Begleitton aus einem Abbild braucht die PID je Spur") }
            // Grenzen aus der aufsummierten Zeit (90 kHz), je auf einen Abtastwert gerundet: kein Drift ueber 3 h
            var g = [0], t: Int64 = 0
            for x in teile { t += x.aus - x.ein; g.append(Int((Double(t) * Double(abtastrate) / 90_000).rounded())) }
            return Plan(spuren: spuren, teile: teile, dauer: Double(t) / 90_000, grenzen: g)
        }
        guard let d = p["dauer"]?.zahl, d > 0 else { throw DienstFehler.auftrag("Begleitton ohne parameter.dauer") }
        guard spuren.allSatisfy({ $0.index != nil }) else { throw DienstFehler.auftrag("Begleitton aus einer Datei braucht den Index je Spur") }
        return Plan(spuren: spuren, teile: nil, dauer: d, grenzen: [0, Int((d * Double(abtastrate)).rounded())])
    }

    // MARK: Kanalbelegung

    /// Was der Decoder liefert und wie es in die Tondatei geht.
    struct Belegung: Sendable, Equatable {
        /// Belegung der Quelle (ffmpeg-Name).
        var quelle: String
        /// Belegung der Tondatei.
        var ziel: String
        var kanaele: Int
        /// `pan`-Filter fuer die Mischung, nil = unveraendert.
        var mischung: String?
    }

    /// Belegungen, die E-AC-3 (ffmpeg) unveraendert traegt.
    static let unveraendert: [String: Int] = [
        "mono": 1, "stereo": 2, "2.1": 3, "3.0": 3, "3.0(back)": 3, "3.1": 4, "4.0": 4, "4.1": 5, "quad": 4, "quad(side)": 4,
        "5.0": 5, "5.0(side)": 5, "5.1": 6, "5.1(side)": 6,
    ]

    static func belegung(_ quelle: String) throws -> Belegung {
        if let n = unveraendert[quelle] { return Belegung(quelle: quelle, ziel: quelle, kanaele: n, mischung: nil) }
        let w = "0.7071"
        let pan: String? = switch quelle {
        // FL FR FC LFE BL BR SL SR
        case "7.1": "FL=FL|FR=FR|FC=FC|LFE=LFE|SL=\(w)*SL+\(w)*BL|SR=\(w)*SR+\(w)*BR"
        // FL FR FC LFE BL BR FLC FRC
        case "7.1(wide)": "FL=FL+\(w)*FLC|FR=FR+\(w)*FRC|FC=FC|LFE=LFE|SL=BL|SR=BR"
        // FL FR FC LFE FLC FRC SL SR
        case "7.1(wide-side)": "FL=FL+\(w)*FLC|FR=FR+\(w)*FRC|FC=FC|LFE=LFE|SL=SL|SR=SR"
        // FL FR FC LFE BC SL SR
        case "6.1": "FL=FL|FR=FR|FC=FC|LFE=LFE|SL=SL+\(w)*BC|SR=SR+\(w)*BC"
        // FL FR FC LFE BC BL BR
        case "6.1(back)": "FL=FL|FR=FR|FC=FC|LFE=LFE|SL=BL+\(w)*BC|SR=BR+\(w)*BC"
        // FL FR FC LFE FLC FRC BC: Mitten wie bei wide, Rueckkanal auf beide Seiten
        case "6.1(front)": "FL=FL+\(w)*FLC|FR=FR+\(w)*FRC|FC=FC|LFE=LFE|SL=\(w)*BC|SR=\(w)*BC"
        default: nil
        }
        guard let pan else {
            throw DienstFehler.auftrag("Kanalbelegung \(quelle) kennt der Begleitton nicht; keine Mischung auf 5.1 ohne Kanaele wegzulassen")
        }
        return Belegung(quelle: quelle, ziel: "5.1(side)", kanaele: 6, mischung: "pan=5.1(side)|" + pan)
    }

    /// Belegungen aus der Kopfzeile von ffmpeg: je PID (`[0x1100]`) bzw. je Stelle unter den Tonspuren.
    static func belegungen(kopf: String) -> (pid: [Int: String], index: [String]) {
        var pid: [Int: String] = [:], index: [String] = []
        for z in kopf.split(separator: "\n") where z.contains("Stream #") && z.contains(": Audio: ") {
            let teile = z.components(separatedBy: ": Audio: ")
            guard teile.count == 2 else { continue }
            let felder = teile[1].components(separatedBy: ", ")
            // codec (profil), rate Hz, belegung, format[, bitrate] ...
            guard let hz = felder.firstIndex(where: { $0.hasSuffix(" Hz") }), hz + 1 < felder.count else { index.append("?"); continue }
            var b = felder[hz + 1].trimmingCharacters(in: .whitespaces)
            if b.hasSuffix(" channels") { b = "?" + b }
            index.append(b)
            if let auf = teile[0].range(of: "[0x"), let zu = teile[0][auf.upperBound...].firstIndex(of: "]"),
               let n = Int(teile[0][auf.upperBound..<zu], radix: 16) {
                pid[n] = b
            }
        }
        return (pid, index)
    }

    // MARK: Filter

    /// Kette je Spur: von `start` bis `ende` (Sekunden im Strom), Zeit auf 0, 48 kHz mit harter Korrektur, Mischung,
    /// genau `anzahl` Abtastwerte.
    static func kette(start: Double, ende: Double, anzahl: Int, belegung: Belegung) -> String {
        let s = zahl(start), e = zahl(ende)
        var k = "atrim=start=\(s):end=\(e),asetpts=PTS-\(s)/TB,aresample=\(abtastrate):async=1:min_hard_comp=0.001:first_pts=0"
        if let m = belegung.mischung { k += "," + m }
        k += ",aformat=sample_fmts=flt:channel_layouts=\(belegung.ziel),apad=whole_len=\(anzahl),atrim=end_sample=\(anzahl)"
        return k
    }

    /// Eingang einer Spur im Filtergraph.
    static func eingang(_ s: Spur) -> String {
        if let pid = s.pid { return "[0:i:\(pid)]" }
        return "[0:a:\(s.index ?? 0)]"
    }

    static func zahl(_ d: Double) -> String { String(format: "%.6f", d) }

    // MARK: Ausfuehren

    struct Ergebnis: Sendable {
        var pruefung: Begleittonpruefung.Bericht
        var dauer: Double
    }

    /// Rechnet die Tondatei nach `a.ausgabe` (Matroska), prueft sie und liefert den Bericht. Die Eingabe ist bei
    /// Abbildern immer der Titelstrom vom Server, bei Dateien `a.eingabe` (Datei ueber den Mount oder geladen).
    static func ausfuehren(_ a: Arbeit, ffmpeg: String, ordner: String, nice: Bool = true,
                           fortschritt: @escaping @Sendable (Double, String) -> Void,
                           hinweis: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Ergebnis {
        let plan = try plan(a.auftrag)
        let fm = FileManager.default
        try? fm.removeItem(atPath: ordner)
        try fm.createDirectory(atPath: ordner, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: ordner) }
        let quelle = try Quelle(a: a, plan: plan)

        // 1. Kanalbelegung aus der Kopfzeile
        fortschritt(0, "Begleitton: Spuren lesen")
        let kopf = try await quelle.kopf(ffmpeg: ffmpeg)
        let (jePid, jeIndex) = belegungen(kopf: kopf)
        var belegungen: [Belegung] = []
        for s in plan.spuren {
            let b = s.pid.flatMap { jePid[$0] } ?? s.index.flatMap { $0 < jeIndex.count ? jeIndex[$0] : nil }
            guard let b, !b.hasPrefix("?") else {
                throw DienstFehler.auftrag("Spur \(s.spur) (\(s.pid.map { String(format: "PID 0x%04x", $0) } ?? "Index \(s.index ?? -1)")): Kanalbelegung nicht erkannt")
            }
            let x = try belegung(b)
            if let k = s.kanaele, k != Self.kanaeleVon(b), unveraendert[b] == nil || k > 6 {
                hinweis("Spur \(s.spur): Katalog sagt \(k) Kanaele, ffmpeg \(b)")
            }
            belegungen.append(x)
            if x.mischung != nil { hinweis("Spur \(s.spur): \(b) wird 5.1 (\(x.mischung!.dropFirst(14)))") }
        }

        // Liegt eine fertig gerechnete Tondatei zu genau diesem Plan (Pruefung damals gescheitert oder mit falschem
        // Befund): uebernehmen und nur neu pruefen (Server-Sitzung 84; am Pi 16 min Rechnen fuer auf-542)
        let suchorte = [Self.ordnerVon(ordner), Self.ordnerVon(a.ausgabe)]
        if let alt = try Self.vorhandeneTondatei(plan: plan, dateien: a.tondateien, orte: suchorte, ausser: a.ausgabe, ffmpeg: ffmpeg) {
            hinweis("Tondatei \(alt) passt zum Plan (\(plan.rahmenZahl) Rahmen, \(plan.spuren.count) Spuren): uebernommen, nur die Selbstpruefung laeuft")
            try? fm.removeItem(atPath: a.ausgabe)
            // verschieben; geht das nicht (anderer Besitzer, nur lesbar), kopieren
            do {
                try fm.moveItem(atPath: alt, toPath: a.ausgabe)
                try? fm.removeItem(atPath: alt + ".pruefung.json")
                try? fm.removeItem(atPath: alt + ".plan.json")
            } catch {
                try fm.copyItem(atPath: alt, toPath: a.ausgabe)
            }
            return try await selbstpruefung(plan: plan, belegungen: belegungen, a: a, quelle: quelle, ffmpeg: ffmpeg, ordner: ordner,
                                            fortschritt: fortschritt)
        }

        // 2. Encoder je Spur an einer benannten Pipe
        var pipes: [Rohr] = []
        defer { for p in pipes { p.schliessen() } }
        var encoder: [Task<Unterprozess.Ergebnis, Error>] = []
        let vorsatz = nice ? Self.niceVorsatz : []
        for (k, b) in belegungen.enumerated() {
            let r = try Rohr(ordner + "/pcm-\(k + 1)")
            pipes.append(r)
            let args = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-f", "f32le", "-ar", String(abtastrate), "-ch_layout", b.ziel,
                        "-i", r.pfad, "-c:a", "eac3", "-b:a", bitrate, "-f", "eac3", ordner + "/spur-\(k + 1).eac3"]
            let p = Unterprozess(vorsatz.first ?? ffmpeg, vorsatz.isEmpty ? args : Array(vorsatz.dropFirst()) + [ffmpeg] + args)
            encoder.append(Task { try await p.lauf() })
        }
        func encoderAbbrechen() { for e in encoder { e.cancel() } }
        // Waechter: endet ein Encoder, bevor wir seine Pipe geschlossen haben, hat er aufgegeben. Dann alle Pipes
        // aufgeben, damit stille() und der Decoder nicht ewig auf ihn warten, und seinen Fehler melden.
        let rohre = pipes, encoderJetzt = encoder, spuren = plan.spuren.map(\.spur)
        let vorzeitig = Vorzeitig()
        let waechter = Task {
            await withTaskGroup(of: (Int, Unterprozess.Ergebnis?).self) { g in
                for (k, e) in encoderJetzt.enumerated() { g.addTask { (k, try? await e.value) } }
                for await (k, x) in g where !rohre[k].geschlossen {
                    vorzeitig.setze("ffmpeg (Encoder Spur \(spuren[k])) endete vorzeitig"
                                    + (x.map { " \($0.status): \($0.fehlertext.suffix(400))" } ?? ""))
                    for r in rohre { r.aufgeben() }
                    break
                }
            }
        }
        defer { waechter.cancel() }
        do {
            for (k, r) in pipes.enumerated() { try await r.stille(vorlauf, kanaele: belegungen[k].kanaele) }

            // 3. Teile dekodieren
            let teile = plan.teile ?? [Teil(von: 0, bis: 0, ein: 0, aus: Int64((plan.dauer * 90_000).rounded()), start: 0)]
            let beginn = Date()
            for (i, t) in teile.enumerated() {
                try Task.checkCancellation()
                let anzahl = plan.grenzen[i + 1] - plan.grenzen[i]
                let start = plan.abbild ? Double(t.ein) / 90_000 : 0
                let ende = plan.abbild ? Double(t.aus) / 90_000 : plan.dauer
                var graph: [String] = [], ausgaben: [String] = []
                for (k, s) in plan.spuren.enumerated() {
                    graph.append(eingang(s) + kette(start: start, ende: ende, anzahl: anzahl, belegung: belegungen[k]) + "[o\(k + 1)]")
                    ausgaben += ["-map", "[o\(k + 1)]", "-f", "f32le", pipes[k].pfad]
                }
                let bis = plan.grenzen[i]
                let gesamt = plan.gesamt
                let n = teile.count
                let zeile: @Sendable (Int, String) -> Void = { kennung, z in
                    guard kennung == 1, z.hasPrefix("out_time_us="), let us = Double(z.dropFirst(12)) else { return }
                    let pos = Double(bis) + us / 1e6 * Double(abtastrate)
                    let s = pos / Double(abtastrate)
                    let dauer = Date().timeIntervalSince(beginn)
                    let tempo = dauer > 1 ? String(format: ", %.1fx", s / dauer) : ""
                    fortschritt(min(0.9, 0.9 * pos / Double(max(1, gesamt))),
                                "Begleitton: \(Werkzeuge.zeit(s)) von \(Werkzeuge.zeit(Double(gesamt) / Double(abtastrate)))" + (n > 1 ? " (Teil \(i + 1) von \(n))" : "") + tempo)
                }
                let args = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-progress", "pipe:1", "-nostats", "-copyts"]
                    + quelle.eingabeArgumente + ["-filter_complex", graph.joined(separator: ";")] + ausgaben
                let e = try await quelle.lauf(ffmpeg: ffmpeg, teil: plan.abbild ? t : nil, argumente: args, vorsatz: vorsatz, zeile: zeile)
                try Task.checkCancellation()
                guard e.status == 0 else { throw DienstFehler.programm("ffmpeg (Teil \(i + 1)) \(e.status): \(e.fehlertext.suffix(400))") }
            }
            // Rahmen voll machen, Pipes schliessen: die Encoder sehen das Ende
            let auffuellen = plan.rahmenZahl * rahmen - plan.gesamt
            for (k, r) in pipes.enumerated() {
                try await r.stille(auffuellen, kanaele: belegungen[k].kanaele)
                r.schliessen()
            }
        } catch {
            for r in pipes { r.aufgeben() }
            encoderAbbrechen()
            if let grund = vorzeitig.grund { throw DienstFehler.programm(grund) }
            throw error
        }
        // Die Encoder sind eigene Tasks: ein Abbruch des Auftrags erreicht sie hier nur ueber den Handler (sonst liefen
        // sie nach DELETE weiter, bis sie von selbst enden; Pi, auf-541)
        for (k, e) in encoder.enumerated() {
            let x = try await withTaskCancellationHandler { try await e.value } onCancel: {
                for r in rohre { r.aufgeben() }
                for e in encoderJetzt { e.cancel() }
            }
            guard x.status == 0 else { throw DienstFehler.programm("ffmpeg (Encoder Spur \(plan.spuren[k].spur)) \(x.status): \(x.fehlertext.suffix(400))") }
        }
        try Task.checkCancellation()

        // 4. Zusammenfuegen ohne den ersten Rahmen
        fortschritt(0.9, "Begleitton: zusammenfuegen")
        var args = ["-nostdin", "-hide_banner", "-v", "error", "-y"]
        for k in plan.spuren.indices {
            let datei = ordner + "/spur-\(k + 1).eac3"
            let rahmenInfo = try Self.rahmenLesen(datei)
            guard rahmenInfo.anzahl == plan.rahmenZahl + 1 else {
                throw DienstFehler.programm("Encoder Spur \(plan.spuren[k].spur): \(rahmenInfo.anzahl) Rahmen statt \(plan.rahmenZahl + 1)")
            }
            args += ["-skip_initial_bytes", String(rahmenInfo.erster), "-f", "eac3", "-i", datei]
        }
        for k in plan.spuren.indices { args += ["-map", "\(k):a"] }
        args += ["-c", "copy"]
        for (k, s) in plan.spuren.enumerated() {
            args += ["-metadata:s:a:\(k)", "language=\(Sprachcode.normalisiere(s.sprache ?? "") ?? "und")"]
            args += ["-metadata:s:a:\(k)", "title=\(titel(s, belegungen[k]))"]
            args += ["-disposition:a:\(k)", k == 0 ? "default" : "0"]
        }
        args += ["-metadata", "title=Begleitton", "-f", "matroska", a.ausgabe]
        let m = try await Unterprozess(ffmpeg, args).lauf()
        try Task.checkCancellation()
        guard m.status == 0 else { throw DienstFehler.programm("ffmpeg (zusammenfuegen) \(m.status): \(m.fehlertext.suffix(400))") }

        // Plan neben die Tondatei: scheitert die Pruefung, erkennt ein spaeterer Auftrag daran, ob er sie uebernehmen kann
        try? Self.planVermerk(plan).write(to: URL(fileURLWithPath: a.ausgabe + ".plan.json"))

        // 5. Selbstpruefung
        return try await selbstpruefung(plan: plan, belegungen: belegungen, a: a, quelle: quelle, ffmpeg: ffmpeg, ordner: ordner,
                                        fortschritt: fortschritt)
    }

    static func selbstpruefung(plan: Plan, belegungen: [Belegung], a: Arbeit, quelle: Quelle, ffmpeg: String, ordner: String,
                               fortschritt: @escaping @Sendable (Double, String) -> Void) async throws -> Ergebnis {
        fortschritt(0.92, "Begleitton: Selbstpruefung")
        // Scheitert die Pruefung selbst (nicht ihr Befund), bleibt die fertig gerechnete Tondatei als `.teil` liegen wie bei
        // einem Befund (Server-Sitzung 82: am Pi gingen sonst 20 min Rechnen verloren); Abbruch bleibt Abbruch.
        let bericht: Begleittonpruefung.Bericht
        do {
            bericht = try await Begleittonpruefung.pruefen(plan: plan, belegungen: belegungen, tondatei: a.ausgabe, quelle: quelle,
                                                       ffmpeg: ffmpeg, ordner: ordner) { f, t in fortschritt(0.92 + 0.07 * f, "Begleitton: Selbstpruefung, " + t) }
        } catch where !(error is CancellationError) && !Task.isCancelled {
            throw DienstFehler.pruefung(Meldung("begleitton_pruefung", ["grund": .text("Selbstpruefung nicht durchgelaufen: \(error)"),
                                                                        "anzahl": .ganz(0)]))
        }
        return Ergebnis(pruefung: bericht, dauer: Double(plan.rahmenZahl * rahmen) / Double(abtastrate))
    }

    /// `<tondatei>.plan.json`: woran `vorhandeneTondatei` erkennt, dass eine Tondatei zu einem Plan gehoert (Felder wie im
    /// Pruefbericht).
    static func planVermerk(_ plan: Plan) -> Data {
        let o: [String: Any] = ["rahmen": plan.rahmenZahl, "teile": plan.teile?.count ?? 1, "dauer_soll": plan.dauer,
                                "spuren": plan.spuren.map { ["spur": $0.spur] }]
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
    }

    static func ordnerVon(_ pfad: String) -> String {
        guard let i = pfad.lastIndex(of: "/") else { return "." }
        return String(pfad[..<i])
    }

    /// Eine liegengebliebene Tondatei (`*.mka.teil` mit `.pruefung.json`) in `orte`, die zu `plan` passt: im Bericht
    /// dieselbe Rahmenzahl, dieselben Teile und Spuren, und in der Datei je Spur genau `plan.rahmenZahl` Rahmen. Ob der
    /// Inhalt stimmt, entscheidet danach die Selbstpruefung gegen die Quelle (Versatz, Fehlerabstand, Pegel).
    ///
    /// `dateien` (ausdruecklich genannt, `dienen --tondatei`): ohne Pruefbericht, es zaehlen Spuren und Rahmen in der Datei.
    static func vorhandeneTondatei(plan: Plan, dateien: [String] = [], orte: [String], ausser: String, ffmpeg: String) throws -> String? {
        let fm = FileManager.default
        func passt(_ p: String) -> Bool {
            guard let rahmen = try? Begleitton.rahmenLesenMatroska(p, ffmpeg: ffmpeg) else { return false }
            return rahmen.count == plan.spuren.count && rahmen.allSatisfy { $0 == plan.rahmenZahl }
        }
        for p in dateien where p != ausser && fm.isReadableFile(atPath: p) && passt(p) { return p }
        var gesehen = Set<String>()
        for ort in orte where gesehen.insert(ort).inserted {
            guard let namen = try? fm.contentsOfDirectory(atPath: ort) else { continue }
            for n in namen.sorted() where n.hasSuffix(".mka.teil") {
                let p = ort + "/" + n
                guard p != ausser, let d = fm.contents(atPath: p + ".plan.json") ?? fm.contents(atPath: p + ".pruefung.json"),
                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      j["rahmen"] as? Int == plan.rahmenZahl, j["teile"] as? Int == (plan.teile?.count ?? 1),
                      let sp = j["spuren"] as? [[String: Any]], sp.compactMap({ $0["spur"] as? Int }) == plan.spuren.map(\.spur)
                else { continue }
                if passt(p) { return p }
            }
        }
        return nil
    }

    static func kanaeleVon(_ belegung: String) -> Int? {
        if let n = unveraendert[belegung] { return n }
        return ["7.1": 8, "7.1(wide)": 8, "7.1(wide-side)": 8, "6.1": 7, "6.1(back)": 7, "6.1(front)": 7][belegung]
    }

    /// Titel der Spur in der Tondatei: der der Quelle (Container), sonst Codec und Belegung, immer mit "Begleitton".
    static func titel(_ s: Spur, _ b: Belegung) -> String {
        let namen = ["dts": "DTS", "dtshd": "DTS-HD", "truehd": "TrueHD", "flac": "FLAC", "pcm": "PCM"]
        let quelle = s.bezeichnung.flatMap { $0.isEmpty ? nil : $0 } ?? "\(namen[s.codec] ?? s.codec.uppercased()) \(b.quelle)"
        return "\(quelle) (Begleitton E-AC-3 \(b.ziel == "5.1(side)" ? "5.1" : b.ziel))"
    }

    /// `nice -n 10` (und `ionice -c 3` auf Linux), wenn vorhanden: der Begleitton laeuft im Hintergrund.
    static let niceVorsatz: [String] = {
        var r: [String] = []
        #if os(Linux)
        if let io = Unterprozess.suchen("ionice") { r += [io, "-c", "3"] }
        #endif
        if let n = Unterprozess.suchen("nice") { r += [n, "-n", "10"] }
        return r
    }()

    /// E-AC-3-Rahmen einer rohen Datei: Zahl und Groesse des ersten (Syncwort 0x0B77, `frmsiz` in 16-Bit-Woertern).
    static func rahmenLesen(_ pfad: String) throws -> (anzahl: Int, erster: Int) {
        guard let h = FileHandle(forReadingAtPath: pfad) else { throw DienstFehler.programm("\(pfad) fehlt") }
        defer { try? h.close() }
        var anzahl = 0, erster = 0, pos: UInt64 = 0
        while true {
            try h.seek(toOffset: pos)
            guard let k = try h.read(upToCount: 4), k.count == 4 else { break }
            let b = [UInt8](k)
            guard b[0] == 0x0B, b[1] == 0x77 else { throw DienstFehler.programm("\(pfad): kein E-AC-3-Rahmen bei Byte \(pos)") }
            let groesse = ((Int(b[2]) & 7) << 8 | Int(b[3])) + 1
            if anzahl == 0 { erster = groesse * 2 }
            anzahl += 1
            pos += UInt64(groesse * 2)
        }
        return (anzahl, erster)
    }
}

// MARK: Quelle

extension Begleitton {
    /// Woher die Bytes kommen: Titelstrom vom Server (Abbild, je Teil ein Bereich) oder eine lokale Datei.
    struct Quelle: Sendable {
        enum Art: Sendable { case titelstrom(Serververbindung, pfad: String), datei(String) }
        var art: Art

        init(art: Art) { self.art = art }

        init(a: Arbeit, plan: Plan) throws {
            if plan.abbild {
                guard let s = a.server, let d = a.auftrag.dateiId else { throw DienstFehler.auftrag("Begleitton aus einem Abbild braucht den Server") }
                art = .titelstrom(s, pfad: "/dateien/\(d)/titelstrom")
            } else {
                guard case let .datei(p) = a.eingabe else { throw DienstFehler.auftrag("Begleitton aus einer Datei braucht die Datei (Mount oder geladen)") }
                art = .datei(p)
            }
        }

        var eingabeArgumente: [String] {
            switch art {
            case .titelstrom: ["-f", "mpegts", "-probesize", "50000000", "-analyzeduration", "20000000", "-i", "pipe:0"]
            case let .datei(p): ["-i", p]
            }
        }

        /// Kopfzeilen von ffmpeg (Spuren mit Belegung): ersten 48 MiB des ersten Teils bzw. die Datei.
        func kopf(ffmpeg: String) async throws -> String {
            let args = ["-nostdin", "-hide_banner"] + eingabeArgumente
            switch art {
            case let .titelstrom(s, pfad):
                let rohr = try Unterprozess.Rohrpaar()
                let curl = s.bereich(pfad, von: 0, bis: 48 << 20)
                let ff = Unterprozess(ffmpeg, args)
                async let laden = curl.lauf(eingabe: .daten(s.konfig), ausgabe: .rohr(rohr))
                async let lesen = ff.lauf(eingabe: .rohr(rohr))
                let (_, e) = try await (laden, lesen)
                return e.fehlertext
            case .datei:
                return try await Unterprozess(ffmpeg, args).lauf().fehlertext
            }
        }

        /// ffmpeg mit `argumente` ueber den Teil (Bereich des Titelstroms nach stdin) bzw. die Datei.
        func lauf(ffmpeg: String, teil: Teil?, argumente: [String], vorsatz: [String] = [],
                  zeile: (@Sendable (Int, String) -> Void)? = nil) async throws -> Unterprozess.Ergebnis {
            let ff = Unterprozess(vorsatz.first ?? ffmpeg, vorsatz.isEmpty ? argumente : Array(vorsatz.dropFirst()) + [ffmpeg] + argumente)
            switch art {
            case let .titelstrom(s, pfad):
                guard let teil else { throw DienstFehler.auftrag("Titelstrom ohne Teil") }
                let rohr = try Unterprozess.Rohrpaar()
                let curl = s.bereich(pfad, von: teil.von, bis: teil.bis)
                async let laden = curl.lauf(eingabe: .daten(s.konfig), ausgabe: .rohr(rohr))
                async let wandeln = ff.lauf(eingabe: .rohr(rohr), zeile: zeile)
                let (l, w) = try await (laden, wandeln)
                if l.status != 0, w.status == 0, !l.leserFertig {
                    throw DienstFehler.beimLaden("Titelstrom \(teil.von)-\(teil.bis - 1)", datei: Serververbindung.dateiAus(pfad), l)
                }
                return w
            case .datei:
                return try await ff.lauf(zeile: zeile)
            }
        }
    }

    /// Benannte Pipe; der Umwandler haelt eine Schreibseite offen, damit der Encoder erst am Ende EOF sieht, und
    /// schreibt Vorlauf und Auffuellung selbst.
    ///
    /// Weil der Umwandler die Pipe mit O_RDWR offen haelt, ist er selbst auch Leser: endet der Encoder vorzeitig,
    /// bekaeme kein Schreiber je EPIPE. Deshalb schreibt `stille` nicht blockierend (alle 200 ms schauen, ob
    /// aufgegeben ist), und `aufgeben` schliesst die eigene Seite, damit auch der Decoder (ffmpeg schreibt hinein)
    /// mit EPIPE endet statt ewig zu warten (Linux-Befund Server-Sitzung 78).
    final class Rohr: @unchecked Sendable {
        let pfad: String
        private var fd: Int32 = -1
        private var schreibende = 0
        private var aufgegeben = false
        private var zu = false
        private let sperre = NSLock()

        init(_ pfad: String) throws {
            self.pfad = pfad
            unlink(pfad)
            guard mkfifo(pfad, 0o600) == 0 else { throw DienstFehler.programm("mkfifo \(pfad): \(String(cString: strerror(errno)))") }
            // O_RDWR blockiert nicht, auch bevor der Encoder liest; O_CLOEXEC: kein Kind (anderer Encoder, Decoder,
            // curl) darf diese Schreibseite erben, sonst saehe der Encoder nie EOF (Linux-Befund Server-Sitzung 80)
            fd = open(pfad, O_RDWR | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw DienstFehler.programm("open \(pfad): \(String(cString: strerror(errno)))") }
        }

        /// Von uns geschlossen (der Encoder hat sein EOF bekommen); ein Encoder, der vorher endet, hat aufgegeben.
        var geschlossen: Bool { sperre.withLock { zu } }

        /// `anzahl` stille Abtastwerte mit `kanaele` Kanaelen (f32le) schreiben; wartet, bis der Encoder liest.
        func stille(_ anzahl: Int, kanaele: Int) async throws {
            guard anzahl > 0 else { return }
            let daten = [UInt8](repeating: 0, count: anzahl * kanaele * 4)
            let f: Int32 = try sperre.withLock {
                guard fd >= 0, !aufgegeben else { throw DienstFehler.programm("\(pfad) schon geschlossen") }
                schreibende += 1
                return fd
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                    Faden.starte("rohr") {
                        let e = self.schreibe(daten, f)
                        self.sperre.withLock {
                            self.schreibende -= 1
                            if self.aufgegeben || self.zu { self.zumachen() }
                        }
                        k.resume(with: e)
                    }
                }
            } onCancel: {
                self.aufgeben()
            }
        }

        private func schreibe(_ daten: [UInt8], _ f: Int32) -> Result<Void, Error> {
            var pos = 0
            while pos < daten.count {
                if sperre.withLock({ aufgegeben }) { return .failure(DienstFehler.programm("\(pfad): der Encoder liest nicht mehr")) }
                let n = daten.withUnsafeBytes { write(f, $0.baseAddress! + pos, daten.count - pos) }
                if n > 0 { pos += n; continue }
                if n < 0, errno == EINTR { continue }
                if n < 0, errno == EAGAIN {
                    var p = pollfd(fd: f, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&p, 1, 200)
                    continue
                }
                return .failure(DienstFehler.programm("Schreiben in \(pfad): \(String(cString: strerror(errno)))"))
            }
            return .success(())
        }

        /// Ende fuer den Encoder: die eigene Seite zu (sobald kein `stille` mehr schreibt).
        func schliessen() {
            sperre.withLock {
                zu = true
                if schreibende == 0 { zumachen() }
            }
        }

        /// Abbrechen: laufende `stille` enden mit Fehler, die eigene Seite geht zu (Decoder bekommt EPIPE).
        func aufgeben() {
            sperre.withLock {
                aufgegeben = true
                if schreibende == 0 { zumachen() }
            }
        }

        /// Nur unter `sperre`.
        private func zumachen() {
            if fd >= 0 { close(fd); fd = -1 }
        }

        deinit {
            if fd >= 0 { close(fd) }
            unlink(pfad)
        }
    }
}

/// Grund, aus dem der Waechter in `Begleitton.ausfuehren` abgebrochen hat.
private final class Vorzeitig: @unchecked Sendable {
    private let sperre = NSLock()
    private var text: String?
    func setze(_ t: String) { sperre.withLock { if text == nil { text = t } } }
    var grund: String? { sperre.withLock { text } }
}

extension Serververbindung {
    /// curl, das die Bytes `von..<bis` von `pfad` nach stdout schreibt; Aufrufer startet ihn.
    func bereich(_ pfad: String, von: Int, bis: Int) -> Unterprozess {
        Unterprozess(curl, grundargumente + ["-f", "-r", "\(von)-\(bis - 1)", url(pfad)])
    }
}
