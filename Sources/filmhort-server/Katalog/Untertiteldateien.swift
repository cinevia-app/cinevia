import FilmhortKern
import FilmhortProtokoll

/// Untertitel als eigene Datei neben dem Film (Server-Sitzung 39, Auftrag 33 Punkt 3): `Film (2001).srt`,
/// `Film (2001).de.srt`, `Film (2001).en.forced.ass`, `Film (2001).Deutsch.sdh.vtt`. Sie stehen nicht im Katalog;
/// das HLS-Remux findet sie beim Abruf (ein Blick in den Ordner) und liefert sie wie die Textspuren einer MKV als
/// WebVTT-Wiedergabe in der Gruppe `ut` (HLS.swift). Bilduntertitel als Datei (`.sup`, `.idx`/`.sub`) bleiben draussen.
enum Untertiteldateien {
    struct Datei: Sendable, Equatable {
        var pfad: String
        /// Dateiname ohne Ordner
        var name: String
        var format: UntertitelFormat
        /// ISO 639-2/B (`ger`) oder nil, wenn der Name keine Sprache nennt
        var sprache: String?
        var erzwungen: Bool
        /// fuer Hoergeschaedigte (`sdh`, `cc`, `hi`): beschreibt auch Geraeusche und Musik
        var sdh: Bool
        var groesse: UInt64
        var geaendert: Int64
        /// Vom Umwandler erkannt (`untertitel_erkennen`, Merkmal `ocr` im Namen): ein Entwurf, im HLS "(erkannt)".
        var erkannt = false
    }

    /// Groesser liest der Server nicht (ein Spielfilm in SRT hat 50 bis 150 KB).
    static let hoechstensBytes = 8 << 20
    /// Mehr Dateien je Film nennt die Master-Playlist nicht.
    static let hoechstensDateien = 32

    static let endungen: [String: UntertitelFormat] = ["srt": .srt, "ass": .ass, "ssa": .ass, "vtt": .webvtt]

    /// Sprachnamen, die Dateinamen tragen, ausser den Codes selbst.
    static let sprachnamen: [String: String] = [
        "deutsch": "ger", "german": "ger", "englisch": "eng", "english": "eng", "franzoesisch": "fre", "french": "fre",
        "francais": "fre", "français": "fre", "spanisch": "spa", "spanish": "spa", "espanol": "spa", "español": "spa",
        "italienisch": "ita", "italian": "ita", "italiano": "ita", "niederlaendisch": "dut", "dutch": "dut",
        "polnisch": "pol", "polish": "pol", "tuerkisch": "tur", "turkish": "tur", "russisch": "rus", "russian": "rus",
        "japanisch": "jpn", "japanese": "jpn", "portugiesisch": "por", "portuguese": "por", "schwedisch": "swe",
        "swedish": "swe", "daenisch": "dan", "danish": "dan", "norwegisch": "nor", "norwegian": "nor",
        "finnisch": "fin", "finnish": "fin", "tschechisch": "cze", "czech": "cze", "ungarisch": "hun", "hungarian": "hun",
    ]
    static let erzwungenWoerter: Set<String> = ["forced", "erzwungen", "foreign"]
    static let sdhWoerter: Set<String> = ["sdh", "cc", "hi", "hoh"]

    /// Untertiteldateien zum Film `video` (voller Pfad), nach Namen sortiert. Nur regulaere Dateien im selben Ordner,
    /// keine Links (sie koennten aus der Quelle hinaus zeigen), keine versteckten.
    /// `eintraege`: der Inhalt des Ordners, wenn der Aufrufer ihn schon hat (viele Filme in einem Ordner).
    static func finden(video: String, eintraege: [String]? = nil) -> [Datei] {
        guard let strich = video.lastIndex(of: "/") else { return [] }
        let ordner = String(video[..<strich]), name = String(video[video.index(after: strich)...])
        let basis = name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
        guard !basis.isEmpty else { return [] }
        var gefunden: [Datei] = []
        for n in (eintraege ?? Posix.eintraege(ordner)).sorted() where !n.hasPrefix(".") && n != name {
            guard let d = zuordnen(n, basis: basis) else { continue }
            let pfad = ordner + "/" + n
            guard !Posix.istLink(pfad), let info = Posix.info(pfad), info.istDatei, info.groesse <= hoechstensBytes else { continue }
            gefunden.append(Datei(pfad: pfad, name: n, format: d.format, sprache: d.sprache, erzwungen: d.erzwungen, sdh: d.sdh,
                                  groesse: info.groesse, geaendert: info.geaendert, erkannt: erkannt(n, basis: basis)))
            if gefunden.count == hoechstensDateien { break }
        }
        return gefunden
    }

    /// Passt `name` zum Film `basis` (Name ohne Endung)? Dann Format, Sprache und Merkmale aus den Teilen dazwischen.
    static func zuordnen(_ name: String, basis: String) -> (format: UntertitelFormat, sprache: String?, erzwungen: Bool, sdh: Bool)? {
        guard let punkt = name.lastIndex(of: "."), let format = endungen[name[name.index(after: punkt)...].lowercased()] else { return nil }
        let ohne = name[..<punkt]
        // genau der Film oder der Film, ein Punkt und Merkmale (nicht "Film 2.srt" zu "Film")
        guard ohne == basis || ohne.hasPrefix(basis + ".") else { return nil }
        var sprache: String?, erzwungen = false, sdh = false
        for teil in ohne.dropFirst(basis.count).split(separator: ".") {
            let t = teil.lowercased()
            if erzwungenWoerter.contains(t) { erzwungen = true; continue }
            if sdhWoerter.contains(t) { sdh = true; continue }
            if istErkannt(t) { continue }
            if sprache == nil, let s = sprachcode(t) { sprache = s }
        }
        return (format, sprache, erzwungen, sdh)
    }

    /// Merkmal `ocr` oder `ocr-2` bis `ocr-9` (Katalog.erkanntPfad).
    static func istErkannt(_ t: String) -> Bool { t == "ocr" || (t.count == 5 && t.hasPrefix("ocr-") && t.last!.isNumber) }

    /// Traegt der Name das Merkmal `ocr` (Ergebnis von `untertitel_erkennen`)?
    static func erkannt(_ name: String, basis: String) -> Bool {
        guard let punkt = name.lastIndex(of: "."), name.hasPrefix(basis + ".") else { return false }
        return name[name.index(name.startIndex, offsetBy: basis.count)..<punkt].split(separator: ".").contains { istErkannt($0.lowercased()) }
    }

    /// `de`, `ger`, `deu`, `de-DE`, `pt_BR`, `deutsch` -> ISO 639-2/B; sonst nil (kein Sprachteil).
    static func sprachcode(_ t: String) -> String? {
        if let s = sprachnamen[t] { return s }
        let kopf = t.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? t
        guard (2...3).contains(kopf.count), kopf.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        guard let n = Sprachcode.normalisiere(kopf), Sprachcode.zweiBuchstaben(n) != nil || Sprachcode.sonder.contains(n) else { return nil }
        return n
    }

    // MARK: Als Spuren (Server-Sitzung 40)

    /// Die Dateien als Spuren fuer `/untertitel` und das Aushandeln: Nummern ab `UntertitelSpur.ersteDateiSpur` in der
    /// Reihenfolge von `finden` (dieselbe wie `s<n>` im HLS), ausserhalb der Nummern der Technik (Matroska-Spuren,
    /// PIDs bis 8191, VobSub-Unterstroeme). Geliefert als WebVTT und als Original (`roh`).
    static func spuren(_ dateien: [Datei]) -> [UntertitelSpur] {
        dateien.enumerated().map { i, d in
            UntertitelSpur(spur: UntertitelSpur.ersteDateiSpur + i, format: d.format, sprache: d.sprache, erzwungen: d.erzwungen,
                           standard: false, angeboten: [.webvtt, .roh], sdh: d.sdh, datei: d.name, erkannt: d.erkannt ? true : nil)
        }
    }

    /// Die Datei zur Spurnummer, nil ausserhalb der Dateispuren.
    static func datei(spur: Int, in dateien: [Datei]) -> Datei? {
        let i = spur - UntertitelSpur.ersteDateiSpur
        return dateien.indices.contains(i) ? dateien[i] : nil
    }

    /// Medientyp des Originals fuer `format=roh`.
    static func medientyp(_ f: UntertitelFormat) -> String {
        switch f {
        case .ass: "text/x-ssa; charset=utf-8"
        case .webvtt: "text/vtt; charset=utf-8"
        default: "application/x-subrip; charset=utf-8"
        }
    }

    // MARK: Lesen

    enum Fehler: Error, Equatable { case nichtLesbar(String) }

    /// Die Datei als Spur wie aus einer MKV: SRT als `S_TEXT/UTF8`, ASS/SSA als `S_TEXT/ASS` (Ereignisse in der
    /// Matroska-Form, `Untertitel.assText`), WebVTT als `S_TEXT/WEBVTT`. Zeiten in ns ab Filmbeginn.
    static func lesen(_ d: Datei) throws -> Untertitel.Spur {
        guard let b = Posix.lesen(d.pfad, hoechstens: hoechstensBytes) else { throw Fehler.nichtLesbar(d.name) }
        let text = Self.text(b)
        let eintraege: [Untertitel.Eintrag]
        let codec: String
        switch d.format {
        case .ass: (codec, eintraege) = ("S_TEXT/ASS", ass(text))
        case .webvtt: (codec, eintraege) = ("S_TEXT/WEBVTT", cues(text))
        default: (codec, eintraege) = ("S_TEXT/UTF8", cues(text))
        }
        return Untertitel.Spur(codecID: codec, codecPrivate: nil, sprache: d.sprache, eintraege: eintraege.sorted { $0.start < $1.start })
    }

    /// UTF-8 (mit oder ohne BOM), UTF-16 mit BOM, sonst Windows-1252 (aeltere SRT aus Europa). Ohne Foundation-
    /// Kodierungen, die im statischen Linux-Bau ICU braeuchten.
    static func text(_ b: [UInt8]) -> String {
        if b.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: b.dropFirst(3), as: UTF8.self) }
        if b.starts(with: [0xFF, 0xFE]) || b.starts(with: [0xFE, 0xFF]) {
            let le = b[0] == 0xFF
            var einheiten: [UInt16] = []
            einheiten.reserveCapacity(b.count / 2)
            var i = 2
            while i + 1 < b.count { einheiten.append(le ? UInt16(b[i]) | UInt16(b[i + 1]) << 8 : UInt16(b[i]) << 8 | UInt16(b[i + 1])); i += 2 }
            return String(decoding: einheiten, as: UTF16.self)
        }
        // gueltiges UTF-8 kommt unveraendert zurueck (String(validating:) erst ab macOS 15)
        let utf8 = String(decoding: b, as: UTF8.self)
        if utf8.utf8.elementsEqual(b) { return utf8 }
        var s = ""
        s.unicodeScalars.reserveCapacity(b.count)
        for x in b {
            let u: UInt32 = (0x80...0x9F).contains(x) ? cp1252[Int(x - 0x80)] : UInt32(x)
            s.unicodeScalars.append(Unicode.Scalar(u) ?? "\u{FFFD}")
        }
        return s
    }

    /// Windows-1252 0x80 bis 0x9F (undefinierte Stellen wie Latin-1).
    static let cp1252: [UInt32] = [0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152,
                                   0x8D, 0x017D, 0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122,
                                   0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178]

    /// SRT und WebVTT: eine Zeile mit `-->` beginnt einen Eintrag, die Zeilen bis zur naechsten Leerzeile sind sein Text.
    /// Nummern, Kopf (`WEBVTT`), `NOTE`-, `STYLE`- und `REGION`-Bloecke fallen weg; Einstellungen hinter der Endzeit auch.
    static func cues(_ text: String) -> [Untertitel.Eintrag] {
        var out: [Untertitel.Eintrag] = []
        var zeilen = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)[...]
        while let z = zeilen.popFirst() {
            guard let pfeil = z.firstRange(of: "-->") else { continue }
            let rechts = z[pfeil.upperBound...].trimmingPrefix(while: { $0 == " " || $0 == "\t" })
            guard let von = zeit(z[..<pfeil.lowerBound]), let bis = zeit(rechts.prefix { $0 != " " && $0 != "\t" }) else { continue }
            var inhalt: [Substring] = []
            while let n = zeilen.first, !n.trimmingPrefix(while: { $0 == " " || $0 == "\t" }).isEmpty {
                // ein fehlender Leerraum vor dem naechsten Eintrag: dort aufhoeren
                if n.contains("-->") { break }
                inhalt.append(n); zeilen.removeFirst()
            }
            guard bis > von, !inhalt.isEmpty else { continue }
            out.append(.init(start: von, ende: bis, daten: Array(inhalt.joined(separator: "\n").utf8)))
        }
        return out
    }

    /// `hh:mm:ss,mmm`, `hh:mm:ss.mmm`, `mm:ss.mmm` (WebVTT), Stunden auch einstellig oder mehrstellig -> ns.
    static func zeit<S: StringProtocol>(_ roh: S) -> Int64? {
        let t = roh.ohneRand(" \t")
        let teile = t.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(teile.count) else { return nil }
        let sek = teile.last!.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "," || $0 == "." })
        guard (1...2).contains(sek.count), let s = Int64(sek[0]), s < 60 else { return nil }
        var ms: Int64 = 0
        if sek.count == 2 {
            let f = sek[1].prefix(3)
            guard !f.isEmpty, let w = Int64(f) else { return nil }
            ms = w * [100, 10, 1][f.count - 1]
        }
        let zahlen = teile.dropLast().map { Int64($0) }
        guard zahlen.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        let h = teile.count == 3 ? zahlen[0]! : 0, m = zahlen.last!!
        guard m < 60 else { return nil }
        return ((h * 3600 + m * 60 + s) * 1000 + ms) * 1_000_000
    }

    /// ASS/SSA: `Dialogue:`-Zeilen im Abschnitt `[Events]` nach der `Format:`-Zeile (Standard: Layer, Start, End,
    /// Style, Name, MarginL, MarginR, MarginV, Effect, Text). Der Text behaelt seine Kommas.
    static func ass(_ text: String) -> [Untertitel.Eintrag] {
        var format = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        var out: [Untertitel.Eintrag] = []
        var events = false
        for zeile in text.replacing("\r\n", with: "\n").replacing("\r", with: "\n").split(separator: "\n") {
            let z = zeile.trimmingPrefix(while: { $0 == " " || $0 == "\t" })
            if z.hasPrefix("[") { events = z.lowercased().hasPrefix("[events]"); continue }
            guard events, let doppel = z.firstIndex(of: ":") else { continue }
            let art = z[..<doppel].lowercased(), rest = z[z.index(after: doppel)...]
            if art == "format" {
                format = rest.split(separator: ",").map { $0.ohneRand(" \t").lowercased() }
                continue
            }
            guard art == "dialogue", let iText = format.firstIndex(of: "text"), let iStart = format.firstIndex(of: "start"),
                  let iEnde = format.firstIndex(of: "end") else { continue }
            let felder = rest.split(separator: ",", maxSplits: iText, omittingEmptySubsequences: false)
            guard felder.count == iText + 1, let von = assZeit(felder[iStart]), let bis = assZeit(felder[iEnde]), bis > von else { continue }
            // Matroska-Form fuer `Untertitel.assText`: acht Felder vor dem Text
            out.append(.init(start: von, ende: bis, daten: Array(("0,0,,,,,,," + felder[iText]).utf8)))
        }
        return out
    }

    /// `h:mm:ss.cc` (Hundertstel)
    static func assZeit(_ roh: Substring) -> Int64? { zeit(roh) }
}

extension Untertiteldateien {
    /// Gelesene Dateien im Speicher (je Pfad, Groesse und Aenderungszeit), leer nach Leerlauf wie die anderen.
    actor Ablage: Zwischenablage {
        static let hoechstens = 8
        private var eintraege: [(schluessel: String, spur: Untertitel.Spur)] = []
        private var zuletzt = Anfragegrenze.uhr()

        func spur(_ d: Datei) throws -> Untertitel.Spur {
            let s = "\(d.pfad)|\(d.groesse)|\(d.geaendert)"
            zuletzt = Anfragegrenze.uhr()
            if let i = eintraege.firstIndex(where: { $0.schluessel == s }) {
                let e = eintraege.remove(at: i)
                eintraege.append(e)
                return e.spur
            }
            let neu = try Untertiteldateien.lesen(d)
            eintraege.append((s, neu))
            if eintraege.count > Self.hoechstens { eintraege.removeFirst() }
            return neu
        }

        func speicherstaende(jetzt: Double) -> [Speicherstand] {
            [Speicherstand(name: "untertitel_dateien", eintraege: eintraege.count, bytes: eintraege.reduce(0) { $0 + $1.spur.bytes },
                           grenzeEintraege: Self.hoechstens, leerlauf: eintraege.isEmpty ? nil : jetzt - zuletzt)]
        }

        func leeren(nachLeerlauf sekunden: Double, jetzt: Double) -> Int {
            guard !eintraege.isEmpty, jetzt - zuletzt >= sekunden else { return 0 }
            let r = eintraege.reduce(0) { $0 + $1.spur.bytes }
            eintraege = []
            return r
        }
    }
}
