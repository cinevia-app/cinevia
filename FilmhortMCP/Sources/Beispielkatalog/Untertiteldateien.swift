import FilmhortProtokoll
import Foundation

/// Untertiteldateien neben dem Film als Spuren ab 10001 (Server-Sitzung 40, Auftrag 34 Punkt 2): wie am Server
/// `GET /dateien/{id}/untertitel` (Spuren der Technik und Dateien), `GET /dateien/{id}/untertitel/{spur}` fuer die
/// Dateien als WebVTT oder Original (`format=roh`), im Aushandeln und in `titel_pruefen`. Spuren der Technik liefert
/// der Beispielserver nicht aus (keine Medien), nur ihre Liste.
enum Untertiteldateien {
    struct Eintrag: Sendable {
        var spur: UntertitelSpur
        var srt: String
        /// Erkannte Dateien (`untertitel_erkennen`, Erkennen.swift) sind schon WebVTT.
        var vtt: String? = nil
    }

    /// The Divide (dat-0001): deutsche SRT und englische erzwungene SRT neben der MKV.
    static let beispiel: [String: [Eintrag]] = [
        "dat-0001": [
            Eintrag(spur: UntertitelSpur(spur: 10001, format: "srt", sprache: "ger", erzwungen: false, standard: false, angeboten: ["webvtt", "roh"],
                                         sdh: false, datei: "The Divide (2011).de.srt"),
                    srt: "1\n00:00:12,000 --> 00:00:14,500\nWo sind die anderen?\n\n2\n00:00:20,000 --> 00:00:22,000\nUnten im Keller.\n"),
            Eintrag(spur: UntertitelSpur(spur: 10002, format: "srt", sprache: "eng", erzwungen: true, standard: false, angeboten: ["webvtt", "roh"],
                                         sdh: false, datei: "The Divide (2011).en.forced.srt"),
                    srt: "1\n00:01:05,000 --> 00:01:07,000\n[Funkspruch auf Russisch]\n"),
        ],
    ]

    /// SRT -> WebVTT: Nummern weg, Komma in den Zeiten zum Punkt.
    static func webvtt(_ srt: String) -> String {
        var out = "WEBVTT\n\n"
        for block in srt.components(separatedBy: "\n\n") {
            let zeilen = block.split(separator: "\n").map(String.init)
            guard let z = zeilen.firstIndex(where: { $0.contains("-->") }) else { continue }
            out += zeilen[z].replacingOccurrences(of: ",", with: ".") + "\n" + zeilen[(z + 1)...].joined(separator: "\n") + "\n\n"
        }
        return out
    }
}

extension Katalog {
    func untertitelDateien(_ id: String) -> [UntertitelSpur] { ((Untertiteldateien.beispiel[id] ?? []) + (erkannt[id] ?? [])).map(\.spur) }

    /// Spuren der Technik und Untertiteldateien; nil, wenn es die Datei nicht gibt.
    public func untertitel(_ id: String) -> [UntertitelSpur]? {
        guard let d = dateien[id] else { return nil }
        return d.technik.untertitel + untertitelDateien(id)
    }

    /// Text einer Untertiteldatei: (Medientyp, Name, Inhalt); nil ohne Datei oder Spur.
    public func untertitelText(_ id: String, spur: Int, format: String) -> (typ: String, name: String, text: String)? {
        guard dateien[id] != nil, let e = ((Untertiteldateien.beispiel[id] ?? []) + (erkannt[id] ?? [])).first(where: { $0.spur.spur == spur }) else { return nil }
        if let vtt = e.vtt { return ("text/vtt; charset=utf-8", e.spur.datei ?? "\(id)-spur\(spur).vtt", vtt) }
        return format == "roh" ? ("application/x-subrip; charset=utf-8", "\(id)-spur\(spur).srt", e.srt)
            : ("text/vtt; charset=utf-8", "\(id)-spur\(spur).vtt", Untertiteldateien.webvtt(e.srt))
    }
}
