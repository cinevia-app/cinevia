/// DVD-Video aus `VIDEO_TS`: Titel, Laufzeit, Kapitel, Bild, Ton- und Untertitelspuren aus den
/// IFO-Dateien (DVD-Video Book; Feldlagen wie in libdvdread `ifo_types.h`). Ohne Foundation.
///
/// - `VIDEO_TS.IFO` (VMGI): Titeltabelle TT_SRPT mit Titelsatz, Kapitelzahl und Winkeln je Titel.
/// - `VTS_nn_0.IFO` (VTSI): Attribute fuer Bild, bis 8 Tonspuren und 32 Untertitel, dazu die
///   Kapitel (PTT_SRPT) und die Programmketten (PGCI) mit Laufzeit, Zellen und den Spuren, die
///   eine Kette tatsaechlich benutzt.
///
/// Ist eine IFO nicht lesbar, nimmt der Leser die Sicherung (`.BUP`).
public struct DVDDisc: Sendable {
    public let titel: [DVDTitel]
    /// Titelsatz-Nummer -> Aufbau (Ketten, Zellen, Zeitkarte, VOBU-Adressen), fuer Abspieler ohne
    /// eigenen IFO-Leser.
    public var titelsaetze: [Int: DVDTitelsatz] = [:]

    public static func open(_ provider: any FileProvider) async throws -> DVDDisc {
        var ordner: String?
        for k in ["VIDEO_TS", ""] {
            let p = k.isEmpty ? "VIDEO_TS.IFO" : "\(k)/VIDEO_TS.IFO"
            if try await provider.contents(of: p) != nil { ordner = k; break }
        }
        guard let ordner else { throw DVDFehler.keinVideoTS }
        func pfad(_ n: String) -> String { ordner.isEmpty ? n : "\(ordner)/\(n)" }

        let vmg = try await ifo(provider, pfad("VIDEO_TS"), kennung: "DVDVIDEO-VMG")
        let tabelle = try Titeltabelle.parse(vmg)
        var saetze: [Int: Titelsatz] = [:]
        var aufbau: [Int: DVDTitelsatz] = [:]
        for n in Set(tabelle.map(\.titelsatz)).sorted() {
            let name = "VTS_" + (n < 10 ? "0\(n)" : "\(n)") + "_0"
            // Ein kaputter Titelsatz kostet nur seine Titel
            if let b = try? await ifo(provider, pfad(name), kennung: "DVDVIDEO-VTS"), let s = try? Titelsatz.parse(b) {
                saetze[n] = s
                aufbau[n] = DVDTitelsatz(nummer: n, ketten: s.ketten.mapValues(\.oeffentlich), zeitkarten: Titelsatz.zeitkarten(b),
                                         vobuAdressen: Titelsatz.vobuAdressen(b))
            }
        }
        var titel: [DVDTitel] = []
        for (i, e) in tabelle.enumerated() {
            guard let s = saetze[e.titelsatz], let t = s.titel(e, nummer: i + 1) else { continue }
            titel.append(t)
        }
        return DVDDisc(titel: titel, titelsaetze: aufbau)
    }

    /// IFO lesen und Kennung pruefen; sonst die `.BUP`.
    static func ifo(_ provider: any FileProvider, _ basis: String, kennung: String) async throws -> [UInt8] {
        let k = Array(kennung.utf8)
        for endung in ["IFO", "BUP"] {
            if let b = try? await provider.contents(of: "\(basis).\(endung)"), b.count >= 0x400, b.teil(0, 12) == k { return b }
        }
        throw DVDFehler.defekt("\(basis).IFO und .BUP nicht lesbar")
    }

    /// Hauptfilm: laengste Laufzeit, bei Gleichstand (auf die Sekunde) mehr Kapitel, dann die
    /// kleinere Nummer.
    public var hauptTitel: DVDTitel? {
        titel.filter { $0.dauer > 0 }.max { a, b in
            let da = Int(a.dauer), db = Int(b.dauer)
            if da != db { return da < db }
            if a.kapitel != b.kapitel { return a.kapitel < b.kapitel }
            return a.nummer > b.nummer
        }
    }
}

public enum DVDFehler: Error, Equatable, CustomStringConvertible {
    case keinVideoTS
    case defekt(String)
    public var description: String {
        switch self {
        case .keinVideoTS: "kein VIDEO_TS/VIDEO_TS.IFO"
        case let .defekt(s): "DVD defekt: \(s)"
        }
    }
}

public struct DVDTitel: Sendable, Equatable {
    /// Nummer auf der Disc (1 ...), wie im Menue und in `lsdvd`.
    public var nummer: Int
    public var titelsatz: Int
    public var nummerImTitelsatz: Int
    public var kapitel: Int
    public var winkel: Int
    /// Sekunden, Summe der Programmketten des Titels.
    public var dauer: Double
    /// Bytes der Zellen (bei Winkeln nur einer), fuer die Bitrate.
    public var bytes: UInt64
    public var video: DVDVideo
    public var audio: [DVDAudio]
    public var untertitel: [DVDUntertitel]
    /// Beginn jedes Kapitels in Sekunden ab Titelbeginn (PTT_SRPT -> Programm -> Eintrittszelle, Summe
    /// der Zellzeiten davor). Leer, wenn die IFO keine Programmkarte hat.
    public var kapitelStarts: [Double] = []
    /// Nummern der Programmketten (ab 1) in Spielreihenfolge, Schluessel in `DVDTitelsatz.ketten`.
    public var ketten: [Int] = []

    /// Name wie bei Blu-ray-Playlists, fuer Sidecar und `technik.playlist`.
    public var name: String { "titel-\(nummer)" }
}

public struct DVDVideo: Sendable, Equatable {
    public enum Norm: String, Sendable { case ntsc, pal }
    /// 1 oder 2
    public var mpeg: Int
    public var norm: Norm
    public var breite: Int
    public var hoehe: Int
    /// `4:3` oder `16:9`
    public var seitenverhaeltnis: String
    public var bildrate: Double { norm == .pal ? 25 : 29.97 }
}

public struct DVDAudio: Sendable, Equatable {
    public enum Format: String, Sendable { case ac3, mpeg1, mpeg2, lpcm, dts, sdds, unbekannt }
    /// Stromnummer 0 ... 7 der Attribute.
    public var strom: Int
    /// Kennung im Programmstrom (private stream 1 bzw. MPEG-Audio): AC-3 0x80+n, DTS 0x88+n,
    /// LPCM 0xA0+n, MPEG 0xC0+n.
    public var kennung: Int
    public var format: Format
    public var kanaele: Int
    public var abtastrate: Int
    /// ISO 639-1, klein; nil ohne Angabe.
    public var sprache: String?
    /// 1 normal, 2 fuer Sehbehinderte, 3 und 4 Kommentar.
    public var zusatz: Int
}

public struct DVDUntertitel: Sendable, Equatable {
    /// Stromnummer 0 ... 31 der Attribute.
    public var strom: Int
    /// 0x20+n im Programmstrom.
    public var kennung: Int
    public var sprache: String?
    /// 1 normal, 2 gross, 3 Kinder, 5-7 Untertitel fuer Hoergeschaedigte, 9 erzwungen, 13-15 Kommentar.
    public var zusatz: Int
}

// MARK: - Aufbau fuer Abspieler

/// Ein Titelsatz (`VTS_nn`). Sektoren zaehlen ab Beginn von `VTS_nn_1.VOB`, die Teile `_1` bis `_9`
/// hintereinander gelegt (je 1 GiB weniger ein Sektor ist ueblich, aber nicht zwingend).
public struct DVDTitelsatz: Sendable, Equatable {
    public var nummer: Int
    /// PGC-Nummer (ab 1) -> Kette.
    public var ketten: [Int: DVDProgrammkette]
    /// PGC-Nummer (ab 1) -> Zeitkarte (VTS_TMAPTI); fehlt bei Discs ohne Zeitkarte.
    public var zeitkarten: [Int: DVDZeitkarte]
    /// Erster Sektor jeder VOBU des Titelsatzes, aufsteigend (VTS_VOBU_ADMAP).
    public var vobuAdressen: [UInt32]
}

/// Programmkette (PGC) wie in der IFO.
public struct DVDProgrammkette: Sendable, Equatable {
    /// Sekunden laut PGC-Kopf.
    public var dauer: Double
    public var zellen: [DVDZelle]
    /// Je Programm die Eintrittszelle (ab 1); Kapitel zeigen ueber PTT_SRPT auf Programme.
    public var programmkarte: [Int]
    /// 16 Farben der Untertitel-Palette als 0x00YYCrCb.
    public var farbtabelle: [UInt32]
}

/// Zelle der Programmkette: Wiedergabeeintrag (C_PBKT, 24 Bytes) und Lage (C_POSIT, 4 Bytes).
public struct DVDZelle: Sendable, Equatable {
    public enum Block: Int, Sendable { case keiner = 0, erste = 1, mitte = 2, letzte = 3 }
    public var block: Block
    /// Teil eines Winkelblocks (Blocktyp 1): je Winkel eine Zelle, nacheinander.
    public var winkelblock: Bool
    /// Nahtlos an die vorige Zelle (Kategorie Bit 3).
    public var nahtlos: Bool
    /// Verschachtelt (ILVU, Kategorie Bit 2), bei Winkeln und nahtlosen Verzweigungen.
    public var verschachtelt: Bool
    public var dauer: Double
    public var ersterSektor: UInt32
    /// Ende der ersten ILVU (nur bei verschachtelten Zellen, sonst 0).
    public var ersteILVUEnde: UInt32
    /// Beginn der letzten VOBU.
    public var letzteVOBU: UInt32
    public var letzterSektor: UInt32
    public var vobID: Int
    public var zellID: Int
}

/// Zeitkarte einer Kette: alle `einheit` Sekunden der Sektor der VOBU, die diese Zeit enthaelt.
public struct DVDZeitkarte: Sendable, Equatable {
    public struct Eintrag: Sendable, Equatable {
        public var sektor: UInt32
        /// Bit 31: zwischen diesem und dem vorigen Eintrag liegt ein Zellwechsel mit Zeitsprung.
        public var unstetig: Bool
    }
    /// Sekunden je Eintrag.
    public var einheit: Int
    public var eintraege: [Eintrag]
}

// MARK: - Strukturen

/// Eintrag der TT_SRPT in VIDEO_TS.IFO (12 Bytes).
struct Titeleintrag: Equatable {
    var winkel: Int
    var kapitel: Int
    var titelsatz: Int
    var nummerImTitelsatz: Int
}

enum Titeltabelle {
    static let sektor = 2048

    static func parse(_ b: [UInt8]) throws -> [Titeleintrag] {
        let start = Int(b.be32(0xC4)) * sektor
        guard start > 0, start + 8 <= b.count else { throw DVDFehler.defekt("TT_SRPT ausserhalb von VIDEO_TS.IFO") }
        let n = Int(b.be16(start))
        guard n > 0, n <= 99, start + 8 + 12 * n <= b.count else { throw DVDFehler.defekt("TT_SRPT mit \(n) Titeln") }
        return (0..<n).map { i in
            let o = start + 8 + 12 * i
            return Titeleintrag(winkel: Int(b.u8(o + 1)), kapitel: Int(b.be16(o + 2)), titelsatz: Int(b.u8(o + 6)),
                                nummerImTitelsatz: Int(b.u8(o + 7)))
        }
    }
}

/// Eine Programmkette (PGC) mit dem, was der Leser braucht.
struct Programmkette: Equatable {
    var dauer: Double
    var bytes: UInt64
    /// Logische Stromnummer -> physische (Kennung im Programmstrom), fuer die Stroeme, die die Kette benutzt.
    var audio: [Int: Int]
    /// Untertitel: physisch fuer 4:3 und fuer Breitbild.
    var untertitel: [Int: (schmal: Int, breit: Int)]
    /// Spielzeit je Zelle (Sekunden); Winkelzellen ausser der ersten zaehlen 0.
    var zellen: [Double] = []
    /// Je Programm die Eintrittszelle (ab 1).
    var programme: [Int] = []
    /// Fuer `DVDTitelsatz`.
    var oeffentlich = DVDProgrammkette(dauer: 0, zellen: [], programmkarte: [], farbtabelle: [])

    static func == (a: Self, b: Self) -> Bool {
        a.dauer == b.dauer && a.bytes == b.bytes && a.audio == b.audio && a.zellen == b.zellen && a.programme == b.programme
            && a.untertitel.mapValues { [$0.schmal, $0.breit] } == b.untertitel.mapValues { [$0.schmal, $0.breit] }
    }

    static func parse(_ b: [UInt8], _ o: Int) -> Programmkette? {
        guard o > 0, o + 0xEC <= b.count else { return nil }
        let zellen = Int(b.u8(o + 3))
        var bytes: UInt64 = 0
        var zeiten: [Double] = []
        var liste: [DVDZelle] = []
        let zo = Int(b.be16(o + 0xE8)), lo = Int(b.be16(o + 0xEA))
        if zo > 0 {
            for i in 0..<zellen {
                let c = o + zo + 24 * i
                guard c + 24 <= b.count else { break }
                let modus = b.u8(c) >> 6, typ = (b.u8(c) >> 4) & 3
                let l = o + lo + 4 * i
                let lage = lo > 0 && l + 4 <= b.count
                liste.append(DVDZelle(block: DVDZelle.Block(rawValue: Int(modus)) ?? .keiner, winkelblock: typ == 1,
                                      nahtlos: b.u8(c) & 0x08 != 0, verschachtelt: b.u8(c) & 0x04 != 0,
                                      dauer: zeit(b.teil(c + 4, 4)), ersterSektor: b.be32(c + 8), ersteILVUEnde: b.be32(c + 12),
                                      letzteVOBU: b.be32(c + 16), letzterSektor: b.be32(c + 20),
                                      vobID: lage ? Int(b.be16(l)) : 0, zellID: lage ? Int(b.u8(l + 3)) : 0))
                // Winkel-Bloecke (Typ 1): nur die erste Zelle des Blocks zaehlt
                if typ == 1, modus >= 2 { zeiten.append(0); continue }
                zeiten.append(zeit(b.teil(c + 4, 4)))
                let erste = UInt64(b.be32(c + 8)), letzte = UInt64(b.be32(c + 20))
                if letzte >= erste { bytes += (letzte - erste + 1) * 2048 }
            }
        }
        var programme: [Int] = []
        let po = Int(b.be16(o + 0xE6))
        if po > 0 {
            for i in 0..<Int(b.u8(o + 2)) where o + po + i < b.count { programme.append(Int(b.u8(o + po + i))) }
        }
        var audio: [Int: Int] = [:], untertitel: [Int: (schmal: Int, breit: Int)] = [:]
        for i in 0..<8 {
            let x = b.be16(o + 0x0C + 2 * i)
            if x & 0x8000 != 0 { audio[i] = Int((x >> 8) & 7) }
        }
        for i in 0..<32 {
            let x = b.be32(o + 0x1C + 4 * i)
            if x & 0x8000_0000 != 0 { untertitel[i] = (Int((x >> 24) & 0x1F), Int((x >> 16) & 0x1F)) }
        }
        let farben = (0..<16).map { b.be32(o + 0xA4 + 4 * $0) & 0x00FF_FFFF }
        let dauer = zeit(b.teil(o + 4, 4))
        return Programmkette(dauer: dauer, bytes: bytes, audio: audio, untertitel: untertitel, zellen: zeiten, programme: programme,
                             oeffentlich: DVDProgrammkette(dauer: dauer, zellen: liste, programmkarte: programme, farbtabelle: farben))
    }

    /// Spielzeit: BCD Stunden, Minuten, Sekunden, dann Bildrate (Bits 7-6: 1 = 25, 3 = 29,97) und Bilder.
    static func zeit(_ z: [UInt8]) -> Double {
        guard z.count == 4 else { return 0 }
        func bcd(_ x: UInt8) -> Double { Double((x >> 4) * 10 + (x & 0x0F)) }
        let rate: Double = (z[3] >> 6) == 1 ? 25 : (z[3] >> 6) == 3 ? 29.97 : 0
        let bilder = bcd(z[3] & 0x3F)
        return bcd(z[0]) * 3600 + bcd(z[1]) * 60 + bcd(z[2]) + (rate > 0 ? bilder / rate : 0)
    }
}

struct Titelsatz {
    var video: DVDVideo
    var audio: [DVDAudio]
    var untertitel: [DVDUntertitel]
    /// Je Titel im Satz: die Nummern der Programmketten seiner Kapitel, in Reihenfolge.
    var kapitelKetten: [[Int]] { kapitel.map { $0.map(\.kette) } }
    /// Je Titel im Satz: Kapitel als (Programmkette, Programm), beide ab 1.
    var kapitel: [[(kette: Int, programm: Int)]]
    /// PGC-Nummer (ab 1) -> Kette.
    var ketten: [Int: Programmkette]

    static let sektor = 2048

    static func parse(_ b: [UInt8]) throws -> Titelsatz {
        let v0 = b.u8(0x200), v1 = b.u8(0x201)
        let norm: DVDVideo.Norm = (v0 >> 4) & 3 == 1 ? .pal : .ntsc
        let breite = [720, 704, 352, 352][Int((v1 >> 2) & 3)]
        let hoehe = (norm == .pal ? 576 : 480) / ((v1 >> 2) & 3 == 3 ? 2 : 1)
        let video = DVDVideo(mpeg: (v0 >> 6) == 0 ? 1 : 2, norm: norm, breite: breite, hoehe: hoehe,
                             seitenverhaeltnis: (v0 >> 2) & 3 == 3 ? "16:9" : "4:3")

        let na = min(Int(b.be16(0x202)), 8)
        let audio = (0..<na).map { i -> DVDAudio in
            let o = 0x204 + 8 * i
            let f: DVDAudio.Format = switch b.u8(o) >> 5 {
            case 0: .ac3
            case 2: .mpeg1
            case 3: .mpeg2
            case 4: .lpcm
            case 6: .dts
            case 7: .sdds
            default: .unbekannt
            }
            // Kennung vorlaeufig mit der logischen Nummer; die Kette sagt die physische (titel(_:nummer:))
            let k = Self.basis(f) + i
            let rate = (b.u8(o + 1) >> 4) & 3 == 1 ? 96000 : 48000
            return DVDAudio(strom: i, kennung: k, format: f, kanaele: Int(b.u8(o + 1) & 7) + 1, abtastrate: rate,
                            sprache: (b.u8(o) >> 2) & 3 == 1 ? sprache(b.u8(o + 2), b.u8(o + 3)) : nil, zusatz: Int(b.u8(o + 5)))
        }
        let nu = min(Int(b.be16(0x254)), 32)
        let untertitel = (0..<nu).map { i -> DVDUntertitel in
            let o = 0x256 + 6 * i
            return DVDUntertitel(strom: i, kennung: 0x20 + i, sprache: b.u8(o) & 3 == 1 ? sprache(b.u8(o + 2), b.u8(o + 3)) : nil,
                                 zusatz: Int(b.u8(o + 5)))
        }

        // PGCI: Ketten der Titel
        let pgci = Int(b.be32(0xCC)) * sektor
        guard pgci > 0, pgci + 8 <= b.count else { throw DVDFehler.defekt("VTS_PGCI ausserhalb der IFO") }
        var ketten: [Int: Programmkette] = [:]
        let nk = Int(b.be16(pgci))
        for i in 0..<nk {
            let e = pgci + 8 + 8 * i
            guard e + 8 <= b.count else { break }
            if let k = Programmkette.parse(b, pgci + Int(b.be32(e + 4))) { ketten[i + 1] = k }
        }

        // PTT_SRPT: je Titel die Kapitel (PGC-Nummer, Programm)
        let ptt = Int(b.be32(0xC8)) * sektor
        guard ptt > 0, ptt + 8 <= b.count else { throw DVDFehler.defekt("VTS_PTT_SRPT ausserhalb der IFO") }
        let nt = Int(b.be16(ptt))
        let ende = Int(b.be32(ptt + 4)) + 1
        let versatz = (0..<nt).map { Int(b.be32(ptt + 8 + 4 * $0)) }
        let kapitel = (0..<nt).map { i -> [(kette: Int, programm: Int)] in
            // Ende hoechstens bis zum Ende der IFO: ein verfaelschtes Ende (bis 2^32) liefe sonst
            // Milliarden Runden ohne Eintrag (FuzzTests, Server-Sitzung 14)
            let von = versatz[i], bis = min(i + 1 < nt ? versatz[i + 1] : ende, b.count - ptt)
            guard von >= 8, bis >= von else { return [] }
            return stride(from: von, to: bis, by: 4).compactMap { p in
                ptt + p + 4 <= b.count ? (Int(b.be16(ptt + p)), Int(b.be16(ptt + p + 2))) : nil
            }
        }
        return Titelsatz(video: video, audio: audio, untertitel: untertitel, kapitel: kapitel, ketten: ketten)
    }

    /// VTS_TMAPTI (Zeiger bei 0xD4): Anzahl, reserviert, letztes Byte, dann je Kette ein Versatz; jede
    /// Karte: Einheit (s), reserviert, Anzahl, je Eintrag 4 Bytes.
    static func zeitkarten(_ b: [UInt8]) -> [Int: DVDZeitkarte] {
        let t = Int(b.be32(0xD4)) * sektor
        guard t > 0, t + 8 <= b.count else { return [:] }
        var r: [Int: DVDZeitkarte] = [:]
        for i in 0..<Int(b.be16(t)) {
            let p = t + 8 + 4 * i
            guard p + 4 <= b.count else { break }
            let m = t + Int(b.be32(p))
            guard m + 4 <= b.count else { continue }
            let n = min(Int(b.be16(m + 2)), (b.count - m - 4) / 4)
            let e = (0..<n).map { k -> DVDZeitkarte.Eintrag in
                let x = b.be32(m + 4 + 4 * k)
                return .init(sektor: x & 0x7FFF_FFFF, unstetig: x & 0x8000_0000 != 0)
            }
            r[i + 1] = DVDZeitkarte(einheit: Int(b.u8(m)), eintraege: e)
        }
        return r
    }

    /// VTS_VOBU_ADMAP (Zeiger bei 0xE4): letztes Byte der Tabelle, dann je VOBU der erste Sektor.
    static func vobuAdressen(_ b: [UInt8]) -> [UInt32] {
        let a = Int(b.be32(0xE4)) * sektor
        guard a > 0, a + 4 <= b.count else { return [] }
        let n = min((Int(b.be32(a)) + 1 - 4) / 4, (b.count - a - 4) / 4)
        return n > 0 ? (0..<n).map { b.be32(a + 4 + 4 * $0) } : []
    }

    static func basis(_ f: DVDAudio.Format) -> Int {
        switch f { case .dts: 0x88; case .lpcm: 0xA0; case .mpeg1, .mpeg2: 0xC0; default: 0x80 }
    }

    static func sprache(_ a: UInt8, _ b: UInt8) -> String? {
        func klein(_ z: UInt8) -> UInt8? {
            switch z {
            case 0x41...0x5A: z + 0x20
            case 0x61...0x7A: z
            default: nil
            }
        }
        guard let x = klein(a), let y = klein(b) else { return nil }
        return String(decoding: [x, y], as: UTF8.self)
    }

    /// Titel aus dem Eintrag der TT_SRPT; nil, wenn der Satz ihn nicht kennt.
    func titel(_ e: Titeleintrag, nummer: Int) -> DVDTitel? {
        guard e.nummerImTitelsatz >= 1, e.nummerImTitelsatz <= kapitelKetten.count else { return nil }
        var folge: [Int] = []
        for k in kapitelKetten[e.nummerImTitelsatz - 1] where !folge.contains(k) { folge.append(k) }
        let k = folge.compactMap { ketten[$0] }
        guard !k.isEmpty else { return nil }
        // Physische Nummern aus der ersten Kette, die den Strom benutzt
        var a: [Int: Int] = [:], u: [Int: Int] = [:]
        for x in k {
            for (l, p) in x.audio where a[l] == nil { a[l] = p }
            for (l, p) in x.untertitel where u[l] == nil { u[l] = video.seitenverhaeltnis == "16:9" ? p.breit : p.schmal }
        }
        let audio = audio.compactMap { s -> DVDAudio? in
            guard let p = a[s.strom] else { return nil }
            var s = s
            s.kennung = Self.basis(s.format) + p
            return s
        }
        let untertitel = untertitel.compactMap { s -> DVDUntertitel? in
            guard let p = u[s.strom] else { return nil }
            var s = s
            s.kennung = 0x20 + p
            return s
        }
        // Kapitelbeginn: Versatz der Kette im Titel plus die Zellen vor der Eintrittszelle des Programms
        var versatz: [Int: Double] = [:]
        var summe = 0.0
        for nr in folge { versatz[nr] = summe; summe += ketten[nr]?.dauer ?? 0 }
        let starts = kapitel[e.nummerImTitelsatz - 1].compactMap { c -> Double? in
            guard let x = ketten[c.kette], let v = versatz[c.kette], c.programm >= 1, c.programm <= x.programme.count else { return nil }
            return v + x.zellen.prefix(max(0, x.programme[c.programm - 1] - 1)).reduce(0, +)
        }
        return DVDTitel(nummer: nummer, titelsatz: e.titelsatz, nummerImTitelsatz: e.nummerImTitelsatz,
                        kapitel: e.kapitel > 0 ? e.kapitel : kapitelKetten[e.nummerImTitelsatz - 1].count,
                        winkel: max(1, e.winkel), dauer: k.reduce(0) { $0 + $1.dauer }, bytes: k.reduce(0) { $0 + $1.bytes },
                        video: video, audio: audio, untertitel: untertitel,
                        kapitelStarts: starts.count == kapitel[e.nummerImTitelsatz - 1].count ? starts : [], ketten: folge)
    }
}
