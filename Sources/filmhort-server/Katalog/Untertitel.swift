import FilmhortKern
import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers

/// Untertitel einer Datei fuer `GET /dateien/{id}/untertitel/{spur}` (protokoll/abgleich.md R3).
///
/// Matroska: Textspuren (SRT, ASS/SSA, WebVTT) als WebVTT, Bildspuren als Bilder oder Rohstrom (PGS als
/// `.sup`, VobSub als `.sub` mit `.idx`). Seit Server-Sitzung 27 auch Bildspuren aus DVD- und
/// Blu-ray-Abbildern, M2TS und MPEG-PS: dort liegen sie verstreut im ganzen Strom, ein Durchlauf im
/// Hintergrund zieht sie aus (Katalog/Stromuntertitel.swift). MP4 liefert nichts.
enum Untertitel {
    struct Eintrag: Sendable, Equatable {
        /// Nanosekunden ab Dateibeginn
        var start: Int64
        var ende: Int64
        var daten: [UInt8]
    }

    struct Spur: Sendable {
        var codecID: String
        var codecPrivate: [UInt8]?
        var sprache: String?
        var eintraege: [Eintrag]

        /// Geschaetzter Speicher: Nutzdaten und je Eintrag Zeiten und Array-Kopf.
        var bytes: Int {
            eintraege.reduce(MemoryLayout<Self>.size + (codecPrivate?.count ?? 0)) { $0 + $1.daten.count + MemoryLayout<Eintrag>.stride + 32 }
        }
    }

    enum Fehler: Error, Equatable { case unbekannteSpur, zuGross(Int) }

    /// PGS oder VobSub (Bilder statt Text).
    static func istBild(_ codecID: String) -> Bool { codecID == "S_HDMV/PGS" || codecID == "S_VOBSUB" }

    /// Eine Spur im Speicher hoechstens (entpackt, Server-Sitzung 28); so viel haelt auch der Zwischenspeicher.
    static let hoechstensSpur = 96 << 20
    /// Antworten aus einer Spur (`.sup`, `.sub`, WebVTT) hoechstens: `.sub` legt jedes Paket in 2048-Byte-Packs,
    /// eine Spur aus winzigen Bloecken wuerde sonst das Vielfache ihrer Groesse.
    static let hoechstensAntwort = 192 << 20

    /// Was `/untertitel/{spur}` fuer diese Spur liefert.
    static func angeboten(_ format: UntertitelFormat, container: Container) -> [UntertitelAusgabe] {
        switch (format, container) {
        case (.srt, .mkv), (.ass, .mkv), (.webvtt, .mkv): [.webvtt]
        case (.vobsub, .mkv), (.pgs, .mkv): [.bilder, .roh]
        case (.vobsub, .iso), (.vobsub, .img), (.vobsub, .mpegPs): [.bilder, .roh]
        case (.pgs, .iso), (.pgs, .img), (.pgs, .m2ts): [.bilder, .roh]
        default: []
        }
    }

    /// Bildspuren eines Strom-Containers (nicht Matroska) liest der Durchlauf in `Stromuntertitel`.
    static func ausStrom(_ c: Container) -> Bool { [.iso, .img, .m2ts, .mpegPs].contains(c) }

    /// Was der Durchlauf fuer diese Datei lesen soll: Titelstrom (Blu-ray-Playlist, DVD-Titel) oder die
    /// ganze Datei, die Abschnitte mit ihrer Zeitbasis und alle Bildspuren der Technik.
    static func auftrag(pfad: String, technik t: Technik, winkel: Int = 1) async throws -> Stromuntertitel.Auftrag {
        let datei = try LokaleDatei(pfad: pfad)
        let pgs = t.untertitel.filter { $0.format == .pgs }.map {
            Stromuntertitel.Spurangabe(kennung: $0.spur, codecID: "S_HDMV/PGS", sprache: $0.sprache)
        }
        let breite = t.video?.breite ?? 720, hoehe = t.video?.hoehe ?? 576
        func vobsub(_ palette: [UInt32]?) -> [Stromuntertitel.Spurangabe] {
            var kopf = "size: \(breite)x\(hoehe)\n"
            if let palette, palette.count == 16 {
                kopf += "palette: " + palette.map { c -> String in
                    let f = PGS.rgb(y: UInt8(c >> 16 & 0xFF), cr: UInt8(c >> 8 & 0xFF), cb: UInt8(c & 0xFF), a: 255, hd: false)
                    return [f.r, f.g, f.b].map { let h = String($0, radix: 16); return h.count == 1 ? "0" + h : h }.joined()
                }.joined(separator: ", ") + "\n"
            }
            return t.untertitel.filter { $0.format == .vobsub }.map {
                Stromuntertitel.Spurangabe(kennung: $0.spur, codecID: "S_VOBSUB", codecPrivate: Array(kopf.utf8), sprache: $0.sprache)
            }
        }
        switch t.container {
        case .iso, .img:
            let dateien = try await AbbildDateien.oeffnen(try await Abbild.oeffnen(datei))
            if let disc = try? await BlurayDisc.open(dateien) {
                let name = t.playlist?.name.lowercased()
                guard let p = name.flatMap({ n in disc.playlists.first { $0.name.lowercased() == n } }) ?? disc.mainPlaylist else {
                    throw Titelstrom.Fehler.unbekannt("Playlist \(t.playlist?.name ?? "")")
                }
                let strom = try await Titelstrom.bluray(dateien, disc, playlist: p, winkel: winkel)
                var start: Int64 = 0
                let abschnitte = strom.teile.map { teil -> Stromuntertitel.Abschnitt in
                    defer { start += Int64(teil.outZeit - teil.inZeit) * 200_000 / 9 }   // 45 kHz -> ns
                    let ein = Int64(teil.inZeit) * 2, aus = Int64(teil.outZeit) * 2
                    return .init(von: teil.von, bis: teil.von + teil.laenge, startNs: start, ursprung: ein, ein: ein, aus: aus)
                }
                return .init(leser: strom.leser(datei), art: .ts(paket: 192, start: 0), abschnitte: abschnitte, spuren: pgs)
            }
            let dvd = try await DVDDisc.open(dateien)
            guard let titel = t.playlist.flatMap({ p in dvd.titel.first { $0.name == p.name } }) ?? dvd.hauptTitel else {
                throw Titelstrom.Fehler.unbekannt(t.playlist?.name ?? "DVD-Titel")
            }
            let strom = try await Titelstrom.dvd(dateien, dvd, titel: titel, winkel: winkel)
            let kette = titel.ketten.first.flatMap { dvd.titelsaetze[titel.titelsatz]?.ketten[$0] }
            // Dieselben Zellen wie im Titelstrom (aus Winkelbloecken die des Winkels), Beginn wie die Kapitel
            let zellen = Titelstrom.zellen(kette?.zellen ?? [], winkel: winkel).filter { $0.letzterSektor >= $0.ersterSektor }
            var start: Int64 = 0
            let abschnitte = strom.teile.enumerated().map { i, teil -> Stromuntertitel.Abschnitt in
                defer { if i < zellen.count { start += Int64((zellen[i].dauer * 1e9).rounded()) } }
                return .init(von: teil.von, bis: teil.von + teil.laenge, startNs: start)
            }
            return .init(leser: strom.leser(datei), art: .ps, abschnitte: abschnitte, spuren: vobsub(kette?.farbtabelle))
        case .m2ts:
            let anfang = try await datei.lies(0..<min(datei.groesse, 4096))
            guard let (paket, start) = TSDemux.paketlage(anfang) else { throw Titelstrom.Fehler.unbekannt("Transportstrom") }
            return .init(leser: datei, art: .ts(paket: paket, start: start), abschnitte: [.init(von: 0, bis: datei.groesse, startNs: 0)], spuren: pgs)
        default:
            return .init(leser: datei, art: .ps, abschnitte: [.init(von: 0, bis: datei.groesse, startNs: 0)], spuren: vobsub(nil))
        }
    }

    /// Ohne Angabe der Dauer bleibt ein Text so lange stehen, hoechstens bis zum naechsten.
    static let standardDauer: Int64 = 4_000_000_000

    static func lies(_ l: any Bereichsleser, spur: Int) async throws -> Spur {
        let kopf = try await Matroska.kopf(l)
        guard let s = kopf.spuren.first(where: { $0.nummer == UInt64(spur) && $0.art == .untertitel }) else { throw Fehler.unbekannteSpur }
        let tick = Int64(clamping: kopf.timestampScale)
        let bloecke = try await Matroska.spurBloecke(l, spur: s.nummer)
        var r: [Eintrag] = []
        var summe = 0
        for (i, b) in bloecke.enumerated() {
            let start = b.zeit &* tick
            let naechster = i + 1 < bloecke.count ? bloecke[i + 1].zeit &* tick : Int64.max
            let ende = b.dauer.map { start &+ $0 &* tick } ?? min(naechster, start &+ standardDauer)
            let daten = try b.bilder.flatMap { try entpackt($0, s.kompression) }
            // zlib-Bomben: je Block hoechstens 1 MB, die Spur zusammen hoechstens `hoechstensSpur`
            summe += daten.count
            guard summe <= hoechstensSpur else { throw Fehler.zuGross(summe) }
            r.append(Eintrag(start: start, ende: max(start, ende), daten: daten))
        }
        return Spur(codecID: s.codecID, codecPrivate: s.codecPrivate, sprache: s.spracheBCP47 ?? s.sprache, eintraege: r)
    }

    /// Meldet beim Lesen die hoechste erreichte Stelle als Fortschritt: ueber die Cues liest der Server die
    /// Cluster einer Spur in Dateireihenfolge, die Stelle ist also ein brauchbares Mass.
    struct Fortschrittsleser: Bereichsleser {
        let innen: any Bereichsleser
        let stand: Stromuntertitel.Stand
        private let hoechste = NIOLockedValueBox<UInt64>(0)
        init(_ innen: any Bereichsleser, _ stand: Stromuntertitel.Stand) {
            self.innen = innen
            self.stand = stand
            stand.setze(0, innen.groesse)
        }
        var groesse: UInt64 { innen.groesse }
        func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
            let r = try await innen.lies(bereich)
            let h = hoechste.withLockedValue { $0 = max($0, bereich.upperBound); return $0 }
            stand.setze(h, innen.groesse)
            return r
        }
    }

    /// Blockinhalt ohne ContentEncoding: zlib entpacken, abgestreiften Kopf wieder davor. Andere
    /// Verfahren (bzip2, lzo, verschluesselt) bleiben, wie sie sind; die Bilder werden dann leer.
    static func entpackt(_ b: [UInt8], _ k: MatroskaSpur.Kompression?) throws -> [UInt8] {
        switch k {
        case .zlib: (try? Inflate.zlib(b, grenze: 1 << 20)) ?? []
        case .kopf(let vorn): vorn + b
        case .andere, nil: b
        }
    }

    /// Zuletzt gelesene Spuren (je Pfad, Groesse, Aenderungszeit und Spur). Fragen mehrere zugleich
    /// nach derselben Spur (Zeitplan und erste Bilder), liest der Server sie nur einmal. Bildspuren aus
    /// Strom-Containern kommen aus der Ablage auf der Platte (`strom`, Stromuntertitel+Ablage.swift).
    actor Ablage: Zwischenablage {
        /// Hoechstens so viele Spuren und Bytes (eine PGS-Spur einer Blu-ray hat 20 bis 40 MB); die zuletzt
        /// gelesene bleibt immer. Bildspuren liegen auch in der Ablage auf der Platte, eine verdraengte ist
        /// also schnell wieder da (Server-Sitzung 29: vorher 96 MB, im Soak-Test der groesste Posten).
        static let hoechstensSpuren = 8, hoechstensBytes = 48 << 20
        private var eintraege: [(schluessel: String, spur: Spur, bytes: Int)] = []
        private var laufend: [String: Task<Spur, any Error>] = [:]
        private var zuletzt = Anfragegrenze.uhr()
        /// Liest Spur `nummer` aus der Datei `pfad`; meldet den Fortschritt an den Stand, wenn einer da ist.
        typealias Lesen = @Sendable (String, Int, Stromuntertitel.Stand?) async throws -> Spur
        private let lesen: Lesen
        nonisolated let strom: Stromuntertitel.Ablage

        /// `warten`: so lange wartet eine Anfrage auf das Lesen einer Bildspur, bevor sie
        /// `untertitel_wird_gelesen` bekommt (Abbilder, Transportstroeme und seit Server-Sitzung 30 MKV).
        init(ordner: String? = nil, warten: Duration = .seconds(2), lesen: @escaping Lesen = { pfad, nummer, stand in
            let datei = try LokaleDatei(pfad: pfad)
            return try await Untertitel.lies(stand.map { Fortschrittsleser(datei, $0) } ?? datei, spur: nummer)
        }) {
            self.lesen = lesen
            strom = Stromuntertitel.Ablage(ordner: ordner ?? (NSTemporaryDirectory() + "filmhort-untertitel-\(getpid())"), warten: warten)
        }

        /// `winkel` (ab 1): bei Abbildern mit Winkeln der Strom dieses Winkels (Zeiten und Lage seiner Anzeigen).
        func spur(_ pfad: String, groesse: UInt64, geaendert: Int64, nummer: Int, technik: Technik? = nil, winkel: Int = 1) async throws -> Spur {
            let ausStrom = technik.map { Untertitel.ausStrom($0.container) } ?? false
            // Bildspur aus MKV laut Technik: im Hintergrund lesen wie ein Durchlauf (Server-Sitzung 30, Befund 8)
            let bildspur = !ausStrom && technik?.untertitel.first { $0.spur == nummer }.map { $0.format == .pgs || $0.format == .vobsub } == true
            let titel = "\(pfad)|\(groesse)|\(geaendert)|\(ausStrom ? technik?.playlist?.name ?? "" : "")" + (ausStrom && winkel != 1 ? "|w\(winkel)" : "")
            let s = titel + "|\(nummer)"
            zuletzt = Anfragegrenze.uhr()
            if let i = eintraege.firstIndex(where: { $0.schluessel == s }) {
                let e = eintraege.remove(at: i)
                eintraege.append(e)
                return e.spur
            }
            if let t = laufend[s] { return try await t.value }
            let lesen = self.lesen, strom = self.strom
            let t = Task {
                guard ausStrom, let technik else {
                    // Bildspuren aus MKV: einmal ueber die Cues lesen, dann aus der Ablage
                    if let a = strom.abgelegt(s, kennung: nummer) { return a }
                    if bildspur { return try await strom.spur(s, kennung: nummer) { stand in try await lesen(pfad, nummer, stand) } }
                    let neu = try await lesen(pfad, nummer, nil)
                    if Untertitel.istBild(neu.codecID) { await strom.ablegen(s, kennung: nummer, neu) }
                    return neu
                }
                return try await strom.spur(titel, kennung: nummer) { try await Untertitel.auftrag(pfad: pfad, technik: technik, winkel: winkel) }
            }
            laufend[s] = t
            defer { laufend[s] = nil }
            let neu = try await t.value
            if !eintraege.contains(where: { $0.schluessel == s }) {
                eintraege.append((s, neu, neu.bytes))
                func bytes() -> Int { eintraege.reduce(0) { $0 + $1.bytes } }
                while eintraege.count > Self.hoechstensSpuren || (eintraege.count > 1 && bytes() > Self.hoechstensBytes) { eintraege.removeFirst() }
            }
            zuletzt = Anfragegrenze.uhr()
            return neu
        }

        func speicherstaende(jetzt: Double) -> [Speicherstand] {
            [Speicherstand(name: "untertitel_spuren", eintraege: eintraege.count, bytes: eintraege.reduce(0) { $0 + $1.bytes },
                           grenzeEintraege: Self.hoechstensSpuren, grenzeBytes: Self.hoechstensBytes,
                           leerlauf: eintraege.isEmpty ? nil : jetzt - zuletzt)]
        }

        func leeren(nachLeerlauf sekunden: Double, jetzt: Double) -> Int {
            guard !eintraege.isEmpty, jetzt - zuletzt >= sekunden else { return 0 }
            let r = eintraege.reduce(0) { $0 + $1.bytes }
            eintraege = []
            return r
        }
    }

    // MARK: WebVTT

    /// Ganze Spur oder nur die Texte, die in `von..<bis` (ns) hineinreichen; `kopf` sind Zeilen nach `WEBVTT`.
    static func webvtt(_ s: Spur, von: Int64 = .min, bis: Int64 = .max, kopf: [String] = []) -> String {
        var out = (["WEBVTT"] + kopf).joined(separator: "\n") + "\n\n"
        for e in s.eintraege where e.ende > von && e.start < bis {
            // Maskieren macht aus einem Zeichen bis zu fuenf; darueber bricht die Spur ab
            guard out.utf8.count <= hoechstensAntwort else { break }
            let roh = String(decoding: e.daten, as: UTF8.self)
            let text: String = switch s.codecID {
            case "S_TEXT/ASS", "S_TEXT/SSA", "S_ASS", "S_SSA": vttText(assText(roh))
            case "S_TEXT/WEBVTT": roh
            default: vttText(srtText(roh))
            }
            // `vttText` maskiert `>`, ein `-->` kann im Text also nicht stehen
            let zeilen = text.split(separator: "\n", omittingEmptySubsequences: true)
            guard !zeilen.isEmpty, e.ende > e.start else { continue }
            out += "\(zeit(e.start)) --> \(zeit(e.ende))\n" + zeilen.joined(separator: "\n") + "\n\n"
        }
        return out
    }

    /// hh:mm:ss.mmm
    static func zeit(_ ns: Int64) -> String {
        let ms = max(0, ns) / 1_000_000
        func z(_ v: Int64, _ n: Int) -> String { let s = String(v); return String(repeating: "0", count: max(0, n - s.count)) + s }
        return "\(z(ms / 3_600_000, 2)):\(z(ms / 60_000 % 60, 2)):\(z(ms / 1000 % 60, 2)).\(z(ms % 1000, 3))"
    }

    /// SRT-Text: Zeilenenden vereinheitlichen, `<font ...>` faellt weg (WebVTT kennt nur i, b, u).
    static func srtText(_ s: String) -> String {
        var t = s.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        while let a = t.firstRange(of: "<font"), let b = t[a.upperBound...].firstIndex(of: ">") { t.removeSubrange(a.lowerBound...b) }
        return t.replacing("</font>", with: "")
    }

    /// ASS-Ereignis in Matroska: `ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text`.
    /// Override-Tags in `{...}` fallen weg, `\N` wird Zeilenumbruch, `\h` Leerzeichen.
    static func assText(_ s: String) -> String {
        var rest = Substring(s)
        for _ in 0..<8 {
            guard let k = rest.firstIndex(of: ",") else { break }
            rest = rest[rest.index(after: k)...]
        }
        var t = ""
        var inTag = false
        for c in rest {
            if c == "{" { inTag = true; continue }
            if c == "}" { inTag = false; continue }
            if !inTag { t.append(c) }
        }
        return t.replacing("\\N", with: "\n").replacing("\\n", with: "\n").replacing("\\h", with: " ")
    }

    /// Fuer WebVTT: `&` und `<` maskieren, ausser in den erlaubten Tags i, b, u.
    static func vttText(_ s: String) -> String {
        var out = ""
        var i = s.startIndex
        let erlaubt = ["<i>", "</i>", "<b>", "</b>", "<u>", "</u>"]
        while i < s.endIndex {
            // nur die naechsten vier Zeichen klein schreiben (vorher der ganze Rest je Zeichen: quadratisch)
            let rest = s[i...].prefix(4).lowercased()
            if let tag = erlaubt.first(where: { rest.hasPrefix($0) }) {
                out += tag
                i = s.index(i, offsetBy: tag.count)
                continue
            }
            switch s[i] {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(s[i])
            }
            i = s.index(after: i)
        }
        return out
    }

    // MARK: PGS (.sup)

    /// `.sup`: jedes Segment eines Blocks mit `PG`, PTS und DTS (90 kHz, DTS 0) davor.
    static func sup(_ s: Spur) throws -> [UInt8] {
        var out: [UInt8] = []
        for e in s.eintraege {
            guard out.count <= hoechstensAntwort else { throw Fehler.zuGross(out.count) }
            let pts = UInt32(truncatingIfNeeded: e.start / 100_000 * 9)   // ns -> 90 kHz
            var i = 0
            let d = e.daten
            while i + 3 <= d.count {
                let laenge = Int(d[i + 1]) << 8 | Int(d[i + 2])
                let ende = min(d.count, i + 3 + laenge)
                out += [0x50, 0x47] + be32(pts) + [0, 0, 0, 0] + d[i..<ende]
                i = ende
            }
        }
        return out
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    // MARK: VobSub (.sub und .idx)

    /// `.sub`: jedes SPU-Paket in 2048-Byte-Packs (MPEG-2 PS, private stream 1, Unterstrom 0x20), das
    /// erste mit PTS. `.idx`: Kopf aus CodecPrivate (Groesse, Palette), dann je Paket Zeit und Lage.
    static func vobsub(_ s: Spur) throws -> (sub: [UInt8], idx: String) {
        var sub: [UInt8] = []
        var idx = String(decoding: s.codecPrivate ?? [], as: UTF8.self).replacing("\r\n", with: "\n")
        if !idx.isEmpty && !idx.hasSuffix("\n") { idx += "\n" }
        let id = s.sprache.flatMap { Sprachcode.zweiBuchstaben($0) ?? ($0.count == 2 ? $0 : nil) } ?? "en"
        idx += "\nid: \(id), index: 0\n"
        for e in s.eintraege where !e.daten.isEmpty {
            guard sub.count <= hoechstensAntwort else { throw Fehler.zuGross(sub.count) }
            let pts = UInt64(max(0, e.start)) / 100_000 * 9
            idx += "timestamp: \(idxZeit(e.start)), filepos: \(hex9(sub.count))\n"
            var rest = e.daten[...]
            var erstes = true
            while !rest.isEmpty {
                var pack = packKopf(scr: pts)
                let kopfLaenge = erstes ? 5 : 0
                let platz = 2048 - pack.count - 6 - 3 - kopfLaenge - 1
                let stueck = rest.prefix(platz)
                rest = rest.dropFirst(stueck.count)
                let fuellung = platz - stueck.count < 6 ? platz - stueck.count : 0   // kleine Luecke: Stopfbytes im PES-Kopf
                let pesLaenge = 3 + kopfLaenge + fuellung + 1 + stueck.count
                pack += [0, 0, 1, 0xBD, UInt8(pesLaenge >> 8), UInt8(pesLaenge & 0xFF), 0x81, erstes ? 0x80 : 0x00, UInt8(kopfLaenge + fuellung)]
                if erstes { pack += ptsFeld(pts) }
                pack += [UInt8](repeating: 0xFF, count: fuellung) + [0x20] + stueck
                let frei = 2048 - pack.count
                if frei >= 6 { pack += [0, 0, 1, 0xBE, UInt8((frei - 6) >> 8), UInt8((frei - 6) & 0xFF)] + [UInt8](repeating: 0xFF, count: frei - 6) }
                sub += pack
                erstes = false
            }
        }
        return (sub, idx)
    }

    /// MPEG-2-Pack-Kopf (14 Bytes) mit SCR, Mux-Rate 10,08 Mbit/s.
    static func packKopf(scr: UInt64) -> [UInt8] {
        let s = scr & 0x1_FFFF_FFFF
        return [0, 0, 1, 0xBA,
                UInt8(0x44 | (s >> 27 & 0x38) | 0x04 | (s >> 28 & 0x03)),
                UInt8(s >> 20 & 0xFF),
                UInt8((s >> 12 & 0xF8) | 0x04 | (s >> 13 & 0x03)),
                UInt8(s >> 5 & 0xFF),
                UInt8((s << 3 & 0xF8) | 0x04),
                0x01,                    // SCR-Erweiterung 0, Marker
                0x01, 0x89, 0xC3,        // Mux-Rate 25200 (x 50 Byte/s), zwei Marker
                0xF8]                    // reserviert, keine Stopfbytes
    }

    static func ptsFeld(_ p: UInt64) -> [UInt8] {
        [UInt8(0x21 | (p >> 29 & 0x0E)), UInt8(p >> 22 & 0xFF), UInt8((p >> 14 & 0xFE) | 1), UInt8(p >> 7 & 0xFF), UInt8((p << 1 & 0xFE) | 1)]
    }

    static func idxZeit(_ ns: Int64) -> String {
        let t = zeit(ns)   // hh:mm:ss.mmm
        return t.replacing(".", with: ":")
    }

    static func hex9(_ v: Int) -> String {
        let s = String(v, radix: 16)
        return String(repeating: "0", count: max(0, 9 - s.count)) + s
    }
}
