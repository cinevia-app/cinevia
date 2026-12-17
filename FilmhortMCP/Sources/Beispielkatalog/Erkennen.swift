import FilmhortProtokoll
import Foundation

/// Ein simulierter Umwandler fuer `untertitel_erkennen` (Server-Sitzung 48, Auftrag 42 Punkt 3): mit
/// `mcp-beispielserver --umwandler-demo` holt er jeden neuen Auftrag `untertitel_erkennen` ab, meldet Fortschritt in
/// fuenf Schritten und legt das Ergebnis wie der Server als Untertiteldatei `<name>.<sprache>.ocr.vtt` ab, die als
/// Spur ab 10001 erscheint (`GET /dateien/{id}/untertitel`, WebVTT). Mit `--umwandler-ohne-tesseract` meldet er
/// `fehlt: ["tesseract"]` in `GET /auftraege/uebersicht` und nimmt `untertitel_erkennen` nicht: der Auftrag wartet,
/// wie am Server ohne passenden Umwandler. Andere Arten bearbeitet er nicht (sie warten wie bisher).
public struct UmwandlerDemo: Sendable {
    public var name: String
    public var tesseract: Bool
    public var schritt: Duration

    public init(name: String = "Beispiel-Umwandler", tesseract: Bool = true, schritt: Duration = .milliseconds(600)) {
        self.name = name
        self.tesseract = tesseract
        self.schritt = schritt
    }

    /// Wie der echte Umwandler: ohne tesseract alle Arten ausser `untertitel_erkennen`.
    public var arten: [AuftragArt] {
        [.tonUmwandeln, .videoUmwandeln, .vorschaubild] + (tesseract ? [.untertitelErkennen] : [])
    }
}

extension Katalog {
    public func umwandlerDemoSetzen(_ u: UmwandlerDemo?) { umwandlerDemo = u }

    /// Stand des simulierten Umwandlers fuer `GET /auftraege/uebersicht` (`umwandler`).
    func umwandlerStaende() -> [Umwandlerstand]? {
        guard let u = umwandlerDemo else { return nil }
        return [Umwandlerstand(name: u.name, umwandler: Programm(name: "mcp-beispielserver", version: Beispielserver.version),
                               zuletzt: jetzt(), arten: u.arten, fehlt: u.tesseract ? nil : ["tesseract"])]
    }

    /// Parameter wie am Server (`Katalog.erkennenParameter`): nur Dateien, die selbst die Fassung sind, eine Bildspur
    /// (PGS, VobSub), Sprache aus der Spur oder `parameter.sprache`, dazu `format` und `tesseract_sprache`.
    func erkennenParameter(_ d: Datei, _ p: [String: JSONWert]?) throws -> [String: JSONWert] {
        guard ![.iso, .img].contains(d.technik.container) else { throw ungueltig("datei_id", Meldung("untertitel_erkennen_nur_datei")) }
        guard let n = p?["spur"]?.ganz else { throw ungueltig("parameter.spur", Meldung("ganzzahl_ab", ["von": .ganz(0)])) }
        guard let spur = d.technik.untertitel.first(where: { $0.spur == n }) else {
            throw ungueltig("parameter.spur", Meldung("spur_unbekannt", ["spur": .ganz(n)]))
        }
        guard [.pgs, .vobsub].contains(spur.format) else {
            throw ungueltig("parameter.spur", Meldung("spur_kein_bild", ["spur": .ganz(n), "format": .text(spur.format.rawValue)]))
        }
        var sprache = spur.sprache ?? "und"
        if let s = p?["sprache"] {
            guard let t = s.text, let norm = Sprachcode.normalisiere(t), norm.count == 3, norm.allSatisfy({ $0.isLetter }) else {
                throw ungueltig("parameter.sprache", Meldung("sprachcode"))
            }
            sprache = norm
        }
        return ["spur": .ganz(n), "sprache": .text(sprache), "format": .text(spur.format.rawValue),
                "tesseract_sprache": .text(Self.tesseractSprache(sprache))]
    }

    /// ISO 639-2/B nach dem Namen der Sprachdaten von tesseract, wie am Server.
    static func tesseractSprache(_ b: String) -> String {
        let t: [String: String] = ["ger": "deu", "fre": "fra", "cze": "ces", "dut": "nld", "chi": "chi_sim", "gre": "ell", "per": "fas",
                                   "rum": "ron", "slo": "slk", "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "geo": "kat",
                                   "ice": "isl", "mac": "mkd", "may": "msa", "tib": "bod", "wel": "cym", "und": "eng", "mul": "eng", "zxx": "eng"]
        return t[b] ?? b
    }

    /// Offener gleicher Auftrag (dieselbe Datei und Spur): `POST /auftraege` antwortet dann `200` mit ihm.
    func offenesErkennen(_ datei: String, spur: Int?) -> Auftrag? {
        auftraege.first { $0.art == .untertitelErkennen && $0.dateiId == datei && $0.parameter?["spur"]?.ganz == spur
            && [.wartet, .laeuft].contains($0.status) }
    }

    /// Der simulierte Umwandler: abholen, Fortschritt in fuenf Schritten, Ergebnis ablegen, fertig mit
    /// `meldung_code: untertitel_erkannt` und `{datei}`. Ein Abbruch dazwischen beendet ihn.
    func erkenneSimuliert(_ id: String) async {
        guard let u = umwandlerDemo, u.tesseract else { return }
        try? await Task.sleep(for: u.schritt)
        guard auftrag(id)?.status == .wartet else { return }
        _ = aktualisiereAuftrag(id) {
            $0.status = .laeuft
            $0.bearbeiter = u.name
            $0.begonnenAm = jetzt()
            $0.fortschritt = 0
            $0.meldung = "Vergeben an \(u.name)"
            $0.meldungCode = nil
            $0.meldungWerte = nil
        }
        // wie der echte Umwandler (Server-Sitzung 52): Empfang sofort mit der ersten Meldung bestaetigen
        _ = aktualisiereAuftrag(id) { $0.meldung = "Angenommen" }
        for n in 1...4 {
            try? await Task.sleep(for: u.schritt)
            guard auftrag(id)?.status == .laeuft else { return }
            _ = aktualisiereAuftrag(id) { $0.fortschritt = Double(n) / 5 }
        }
        try? await Task.sleep(for: u.schritt)
        guard let a = auftrag(id), a.status == .laeuft, let d = a.dateiId, let datei = dateien[d] else { return }
        let name = erkanntAblegen(datei, sprache: a.parameter?["sprache"]?.text ?? "und", spur: a.parameter?["spur"]?.ganz ?? 0)
        let m = Meldung("untertitel_erkannt", ["datei": .text(name)])
        _ = aktualisiereAuftrag(id) {
            $0.status = .fertig
            $0.fortschritt = 1
            $0.beendetAm = jetzt()
            $0.meldung = m.text
            $0.meldungCode = m.code
            $0.meldungWerte = m.werte
        }
    }

    /// Legt die erkannte Datei neben der Datei ab (nur im Speicher): Name wie am Server (`.ocr`, dann `.ocr-2` bis
    /// `.ocr-9`), Spur nach den vorhandenen Untertiteldateien. Gibt den Dateinamen zurueck.
    func erkanntAblegen(_ d: Datei, sprache: String, spur: Int) -> String {
        let pfad = d.speicherorte.first?.pfad ?? d.id
        let datei = pfad.split(separator: "/").last.map(String.init) ?? pfad
        let basis = datei.lastIndex(of: ".").map { String(datei[..<$0]) } ?? datei
        let s = sprache == "und" ? "" : "." + (Sprachcode.zweiBuchstaben(sprache) ?? sprache)
        let vorhanden = Set(untertitelDateien(d.id).compactMap(\.datei))
        let name = (1...9).map { "\(basis)\(s).\($0 == 1 ? "ocr" : "ocr-\($0)").vtt" }.first { !vorhanden.contains($0) } ?? "\(basis)\(s).ocr-9.vtt"
        let nummer = max(10_000, untertitelDateien(d.id).map(\.spur).max() ?? 10_000) + 1
        let text = """
            WEBVTT

            00:00:01.000 --> 00:00:03.500
            Erkannter Text aus Spur \(spur) (Beispiel)

            00:00:05.000 --> 00:00:07.000
            Zweite Zeile, vom simulierten Umwandler

            """
        erkannt[d.id, default: []].append(Untertiteldateien.Eintrag(
            spur: UntertitelSpur(spur: nummer, format: "webvtt", sprache: sprache, erzwungen: false, standard: false, angeboten: ["webvtt", "roh"],
                                 sdh: false, datei: name, erkannt: true),
            srt: "", vtt: text))
        geaendert(["mediathek://auftraege"])
        return name
    }
}
