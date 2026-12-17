import FilmhortProtokoll
import Foundation

/// `untertitel_erkennen` (Server-Sitzung 46, docs/untertitel-ocr.md): Bild-Untertitel (PGS, VobSub) einer Datei mit
/// tesseract lesen und als WebVTT abliefern. Der Server liefert den Zeitplan (`?format=bilder`) und je Eintrag ein PNG
/// fuer die Texterkennung (`darstellung=ocr`: dunkle Schrift auf Weiss, doppelt so gross); tesseract laeuft nur hier,
/// nie im Server. Der Server prueft das WebVTT und legt es als `Film.de.ocr.vtt` neben die Datei (Spur ab 10001).
enum Texterkennung {
    /// Verstreuter Text (`--psm 11`), Woerter mit Lage und Konfidenz als TSV auf stdout (`tsv`). `--psm 6` (ein Block
    /// gleichmaessiger Zeilen) verlor bei engem Zeilenabstand die Punkte grosser Umlaute am Anfang der zweiten Zeile
    /// ("Ärzte" -> "Arzte"), setzte "_ " vor Dialogzeilen und las in einer leeren Flaeche "nl"; `--psm 11` liest jede
    /// Zeile fuer sich (Textprobe: 11 von 12 Cues fehlerfrei statt 7, Zeichenfehler 0,7 statt 3 %; docs/umwandler.md 11).
    static func argumente(bild: String, sprache: String) -> [String] { [bild, "stdout", "-l", sprache, "--psm", "11", "tsv"] }

    /// Zeilen mit kleinerer mittlerer Wortkonfidenz sind keine Schrift (eine Flaeche, ein Rahmen): echte Untertitel
    /// lagen in der Textprobe bei 83 bis 96, die Fehllesung einer leeren Flaeche bei 4 bis 10.
    static let mindestKonfidenz = 40.0

    /// Text aus der TSV-Ausgabe: Woerter (Ebene 5) je Zeile (Block, Absatz, Zeile) in der Reihenfolge von tesseract,
    /// Zeilen unter `mindestKonfidenz` weg. Ohne TSV-Kopf (aelteres tesseract, ein Ausfuehrer ohne TSV) bleibt der
    /// Text, wie er ist.
    static func ausTSV(_ s: String) -> String {
        let zeilen = s.split(whereSeparator: \.isNewline)
        guard let kopf = zeilen.first, kopf.hasPrefix("level\t") else { return s }
        var folge: [String] = []
        var woerter: [String: (text: [String], konfidenz: [Double])] = [:]
        for z in zeilen.dropFirst() {
            let f = z.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 12, f[0] == "5", let k = Double(f[10]), k >= 0 else { continue }
            let wort = f[11...].joined(separator: "\t").trimmingCharacters(in: .whitespaces)
            guard !wort.isEmpty else { continue }
            let schluessel = "\(f[2]).\(f[3]).\(f[4])"
            if woerter[schluessel] == nil { folge.append(schluessel) }
            woerter[schluessel, default: ([], [])].text.append(wort)
            woerter[schluessel]!.konfidenz.append(k)
        }
        return folge.compactMap { schluessel -> String? in
            guard let w = woerter[schluessel], !w.konfidenz.isEmpty,
                  w.konfidenz.reduce(0, +) / Double(w.konfidenz.count) >= mindestKonfidenz else { return nil }
            return w.text.joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// Sprachen aus `tesseract --list-langs` (die erste Zeile ist eine Ueberschrift, `osd` ist keine Sprache).
    static func sprachen(_ ausgabe: String) -> Set<String> {
        Set(ausgabe.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains(" ") && !$0.hasSuffix(":") && $0 != "osd" })
    }

    /// Version aus der Ausgabe von `tesseract --version` ("tesseract 5.5.0" und Bibliotheken darunter).
    static func version(_ ausgabe: String) -> String? {
        ausgabe.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("tesseract ") }
    }

    /// Die Sprache fuer tesseract: die gewuenschte, wenn ihre Daten da sind, sonst Englisch, sonst irgendeine.
    static func sprache(_ gewuenscht: String, vorhanden: Set<String>) -> String {
        if vorhanden.isEmpty || vorhanden.contains(gewuenscht) { return gewuenscht }
        return vorhanden.contains("eng") ? "eng" : vorhanden.sorted().first ?? gewuenscht
    }

    /// Ausgabe von tesseract als Cue-Text: TSV zu Zeilen (`ausTSV`), Seitenvorschub weg, Zeilen getrimmt, leere Zeilen weg (sie beendeten den Cue),
    /// `&` und `<` maskiert, `-->` entschaerft.
    static func bereinigen(_ s: String) -> String {
        ausTSV(s).replacingOccurrences(of: "\u{0C}", with: "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "-->", with: "->") }
            .joined(separator: "\n")
    }

    struct Cue: Sendable, Equatable {
        var start: Double
        var ende: Double
        var text: String
        /// Im oberen Drittel des Bildes (Uebersetzung von Schildern, Sprecherangaben): `line:10%`.
        var oben = false
    }

    /// `hh:mm:ss.mmm`.
    static func zeit(ms: Int) -> String {
        String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// WebVTT mit aufsteigenden Zeiten; ein Cue ohne Dauer bekommt zwei Sekunden (der Server lehnt Ende <= Beginn ab).
    static func webvtt(_ cues: [Cue]) -> String {
        var t = "WEBVTT\n"
        for c in cues.sorted(by: { $0.start < $1.start }) {
            let von = max(0, Int((c.start * 1000).rounded()))
            var bis = Int((c.ende * 1000).rounded())
            if bis <= von { bis = von + 2000 }
            t += "\n\(zeit(ms: von)) --> \(zeit(ms: bis))\(c.oben ? " line:10%" : "")\n\(c.text)\n"
        }
        return t
    }

    /// Weisser Rand um das Bild in Bildpunkten (`rand`, Server-Sitzung 51). Bilder von Blu-rays sind auf die Schrift
    /// zugeschnitten; ohne Rand verlor tesseract Zeichen am Bildrand (Blade Runner 2049, 15 Minuten: 14 englische Zeilen
    /// ohne ersten Buchstaben, "here do" statt "Where do"; ab 4 Bildpunkten richtig). 24 las beide Proben am besten:
    /// Blu-ray ab 12 gleich gut, die Textprobe mit 0 bis 12 und 24, 32 fehlerfrei, mit 16 einmal "Apfel" statt "Äpfel".
    /// Ein Server ohne `rand` (vor Server-Sitzung 51) uebergeht es; dann bleibt es beim Bild ohne Rand.
    static let rand = 24

    /// Pfad eines Bildes aus dem Zeitplan (`/api/v1/...`) relativ zur API, mit `darstellung=ocr` und `rand`.
    static func bildpfad(_ bild: String) -> String {
        let p = bild.hasPrefix(Serververbindung.api) ? String(bild.dropFirst(Serververbindung.api.count)) : bild
        return p + (p.contains("?") ? "&" : "?") + "darstellung=ocr&rand=\(rand)"
    }
}

extension Dienst {
    /// `untertitel_erkennen`: Zeitplan laden (waehrend der Server eine Spur aus einem Transportstrom noch liest, 503:
    /// warten), jedes Bild erkennen, WebVTT abliefern. Der Server antwortet mit dem abgeschlossenen Auftrag.
    func untertitelErkennen(_ a: Auftrag, _ stand: Stand) async throws -> Auftrag {
        guard let dateiId = a.dateiId, let spur = a.parameter?["spur"]?.ganz else {
            throw DienstFehler.auftrag("Auftrag ohne datei_id oder parameter.spur")
        }
        let sprache = a.parameter?["tesseract_sprache"]?.text ?? "eng"
        let server = self.server
        stand.setze(0, "Zeitplan der Untertitel laden")
        let plan = try await untertitelZeitplan("/dateien/\(dateiId)/untertitel/\(spur)?format=bilder")
        guard !plan.eintraege.isEmpty else { throw DienstFehler.auftrag("Spur \(spur) hat keine Bilder") }

        let ordner = server.arbeitsordner + "/\(a.id).ocr"
        stand.merke(ordner)
        try? FileManager.default.removeItem(atPath: ordner)
        try FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
        var cues: [Texterkennung.Cue] = []
        var fehler = 0
        var letzterFehler: Error?
        let n = plan.eintraege.count
        for (i, e) in plan.eintraege.enumerated() {
            try Task.checkCancellation()
            stand.setze(0.02 + 0.9 * Double(i) / Double(n), "Bild \(i + 1) von \(n)")
            let bild = ordner + "/\(e.nummer).png"
            try? FileManager.default.removeItem(atPath: bild)
            try await mitWiederholung("\(a.id): Bild \(e.nummer) laden") {
                try await server.herunterladen(Texterkennung.bildpfad(e.bild), nach: bild, groesse: nil)
            }
            do {
                let text = Texterkennung.bereinigen(try await ausfuehrer.erkennen(bild: bild, sprache: sprache))
                if !text.isEmpty {
                    let oben = plan.aufloesung.hoehe > 0 && (e.y + e.hoehe / 2) * 3 < plan.aufloesung.hoehe
                    cues.append(.init(start: e.start, ende: e.ende, text: text, oben: oben))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                fehler += 1
                letzterFehler = error
            }
            try? FileManager.default.removeItem(atPath: bild)
        }
        if fehler > 0 { protokoll("\(a.id): \(fehler) von \(n) Bildern nicht erkannt, zuletzt: \(letzterFehler.map { "\($0)" } ?? "")") }
        guard !cues.isEmpty else {
            if let letzterFehler { throw letzterFehler }
            throw DienstFehler.auftrag("in \(n) Bildern kein Text erkannt (tesseract, Sprache \(sprache))")
        }

        stand.setze(0.95, "Untertitel abliefern")
        let ausgabe = ordner + "/erkannt.vtt"
        try Data(Texterkennung.webvtt(cues).utf8).write(to: URL(fileURLWithPath: ausgabe))
        let r = try await mitWiederholung("\(a.id): Untertitel abliefern") {
            let r = try await server.hochladen("/auftraege/\(a.id)/ergebnis", datei: ausgabe, typ: "text/vtt")
            if r.status >= 500 { throw DienstFehler.server(status: r.status, r.detail) }
            return r
        }
        guard r.status == 201 else { throw DienstFehler.server(status: r.status, "Untertitel abgelehnt: \(r.detail)") }
        protokoll("\(a.id): \(cues.count) von \(n) Bildern erkannt")
        return try Protokoll.decoder.decode(Auftrag.self, from: r.daten)
    }

    /// Zeitplan der Bilder; `503` (Spur wird noch gelesen) heisst warten, hoechstens eine Stunde.
    private func untertitelZeitplan(_ pfad: String) async throws -> UntertitelBilder {
        let beginn = Date(), server = self.server
        var warte = pause
        while true {
            let r = try await mitWiederholung("Zeitplan \(pfad)") { try await server.anfrage("GET", pfad) }
            switch r.status {
            case 200:
                do { return try Protokoll.decoder.decode(UntertitelBilder.self, from: r.daten) } catch {
                    throw DienstFehler.server(status: 200, "Zeitplan unlesbar: \(error)")
                }
            case 503 where Date().timeIntervalSince(beginn) < 3600:
                try await Task.sleep(nanoseconds: UInt64(warte * 1e9))
                warte = min(warte * 2, 30)
            default:
                throw DienstFehler.server(status: r.status, r.detail)
            }
        }
    }
}
