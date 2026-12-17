import Foundation

/// Kleiner, nur lesender Matroska-Leser fuer den Umwandler: Spuren, Farbangaben, Pakete in Dateireihenfolge.
///
/// Uebergangsloesung: Der gemeinsame Demuxer kommt spaeter aus dem Kern (docs/analyse.md 6.2, Baustein
/// "EBML/Matroska-Demuxer"); dieser Leser kennt weder Cues noch Kapitel noch Anhaenge und springt nicht.
/// Er liest die Datei speicherabgebildet, also ohne sie zu laden.
struct MatroskaDatei {
    enum Fehler: Error, CustomStringConvertible {
        case keinMatroska
        case kaputt(String)
        var description: String {
            switch self {
            case .keinMatroska: return "Keine Matroska-Datei (EBML-Kopf fehlt)"
            case .kaputt(let s): return "Matroska-Struktur unlesbar: \(s)"
            }
        }
    }

    struct Farbe: Equatable {
        var matrix: Int?          // MatrixCoefficients (ISO 23001-8), 9 = BT.2020 nicht-konstant
        var transfer: Int?        // TransferCharacteristics, 16 = PQ (SMPTE ST 2084), 18 = HLG
        var primaries: Int?       // ColourPrimaries, 9 = BT.2020
        var bereich: Int?         // Range: 1 = eingeschraenkt (Video), 2 = voll
        var bitsJeKanal: Int?
        var maxCLL: Int?
        var maxFALL: Int?
        var mastering: Mastering?

        struct Mastering: Equatable {
            var rot = (x: 0.0, y: 0.0), gruen = (x: 0.0, y: 0.0), blau = (x: 0.0, y: 0.0), weiss = (x: 0.0, y: 0.0)
            var leuchtdichteMax = 0.0, leuchtdichteMin = 0.0
            static func == (a: Mastering, b: Mastering) -> Bool {
                a.rot == b.rot && a.gruen == b.gruen && a.blau == b.blau && a.weiss == b.weiss
                    && a.leuchtdichteMax == b.leuchtdichteMax && a.leuchtdichteMin == b.leuchtdichteMin
            }
        }
    }

    struct Spur {
        enum Art: Int { case video = 1, audio = 2, untertitel = 17, sonstige = 0 }
        var nummer: UInt64
        var art: Art
        var codecId: String
        var codecPrivate: Data?
        var sprache: String?
        var standard = true
        var standardDauerNs: UInt64?   // DefaultDuration
        var name: String?
        // Video
        var breite = 0, hoehe = 0
        var farbe: Farbe?
        // Audio
        var abtastrate = 0.0
        var kanaele = 0
        var bitTiefe = 0
    }

    struct Paket {
        var spur: UInt64
        var zeitNs: Int64
        var schluessel: Bool
        var daten: Data
    }

    let daten: Data
    private(set) var zeitskala: UInt64 = 1_000_000
    private(set) var dauerSekunden: Double?
    private(set) var spuren: [Spur] = []
    private(set) var titel: String?
    private var segmentStart = 0, segmentEnde = 0
    private var ersterCluster: Int?

    init(pfad: String) throws {
        daten = try Data(contentsOf: URL(fileURLWithPath: pfad), options: [.alwaysMapped])
        var p = 0
        guard let (id, groesse, kopfEnde) = Self.element(daten, p), id == 0x1A45_DFA3 else { throw Fehler.keinMatroska }
        p = kopfEnde + Int(groesse)
        guard let (segId, segGroesse, segKopf) = Self.element(daten, p), segId == 0x1853_8067 else {
            throw Fehler.kaputt("Segment fehlt")
        }
        segmentStart = segKopf
        segmentEnde = segGroesse == Self.unbekannt ? daten.count : min(daten.count, segKopf + Int(segGroesse))
        p = segmentStart
        // Kopfelemente lesen, beim ersten Cluster aufhoeren; Spuren koennen aber auch nach Clustern liegen (selten).
        while p < segmentEnde, let (eid, eg, ek) = Self.element(daten, p) {
            let ende = eg == Self.unbekannt ? segmentEnde : min(segmentEnde, ek + Int(eg))
            switch eid {
            case 0x1549_A966: leseInfo(ek, ende)
            case 0x1654_AE6B: leseSpuren(ek, ende)
            case 0x1F43_B675:
                if ersterCluster == nil { ersterCluster = p }
                if eg == Self.unbekannt { p = segmentEnde; continue }
            default: break
            }
            if ersterCluster != nil, !spuren.isEmpty { break }
            p = ende
        }
        if spuren.isEmpty { throw Fehler.kaputt("keine Spuren") }
    }

    // MARK: Pakete

    /// Ruft `besuch` fuer jedes Paket in Dateireihenfolge; `false` bricht ab.
    func pakete(_ besuch: (Paket) throws -> Bool) throws {
        guard var p = ersterCluster else { return }
        while p < segmentEnde, let (id, g, k) = Self.element(daten, p) {
            let ende = g == Self.unbekannt ? segmentEnde : min(segmentEnde, k + Int(g))
            if id == 0x1F43_B675 {
                var clusterZeit: UInt64 = 0
                var q = k
                while q < ende, let (cid, cg, ck) = Self.element(daten, q) {
                    if cg == Self.unbekannt { throw Fehler.kaputt("unbekannte Groesse im Cluster") }
                    let cende = min(ende, ck + Int(cg))
                    // Bei Cluster mit unbekannter Groesse: naechster Cluster beendet diesen.
                    if g == Self.unbekannt, cid == 0x1F43_B675 { break }
                    switch cid {
                    case 0xE7: clusterZeit = Self.uint(daten, ck, cende)
                    case 0xA3:
                        if try !bloecke(ck, cende, clusterZeit, schluesselAusFlag: true, besuch) { return }
                    case 0xA0:
                        // BlockGroup: Block + optional ReferenceBlock (dann kein Schluesselbild)
                        var r = ck
                        var block: (Int, Int)?
                        var referenz = false
                        while r < cende, let (bid, bg, bk) = Self.element(daten, r) {
                            let bende = min(cende, bk + Int(bg))
                            if bid == 0xA1 { block = (bk, bende) }
                            if bid == 0xFB { referenz = true }
                            r = bende
                        }
                        if let (a, e) = block {
                            if try !bloecke(a, e, clusterZeit, schluesselAusFlag: false, besuch, schluessel: !referenz) { return }
                        }
                    default: break
                    }
                    q = cende
                }
                p = g == Self.unbekannt ? q : ende
            } else {
                p = ende
            }
        }
    }

    private func bloecke(_ start: Int, _ ende: Int, _ clusterZeit: UInt64, schluesselAusFlag: Bool,
                         _ besuch: (Paket) throws -> Bool, schluessel: Bool = true) throws -> Bool {
        var p = start
        guard let (spur, n) = Self.vint(daten, p, ende) else { throw Fehler.kaputt("Block ohne Spurnummer") }
        p += n
        guard p + 3 <= ende else { throw Fehler.kaputt("Block zu kurz") }
        let rel = Int16(bitPattern: UInt16(daten[p]) << 8 | UInt16(daten[p + 1]))
        let flags = daten[p + 2]
        p += 3
        let istSchluessel = schluesselAusFlag ? (flags & 0x80) != 0 : schluessel
        let lacing = (flags >> 1) & 0x03
        let zeitNs = (Int64(clusterZeit) + Int64(rel)) * Int64(zeitskala)
        var groessen: [Int] = []
        if lacing == 0 {
            groessen = [ende - p]
        } else {
            guard p < ende else { throw Fehler.kaputt("Lacing ohne Anzahl") }
            let anzahl = Int(daten[p]) + 1
            p += 1
            switch lacing {
            case 1: // Xiph
                for _ in 0..<(anzahl - 1) {
                    var s = 0
                    while true {
                        guard p < ende else { throw Fehler.kaputt("Xiph-Lacing") }
                        let b = Int(daten[p]); p += 1; s += b
                        if b != 255 { break }
                    }
                    groessen.append(s)
                }
            case 3: // EBML
                guard let (erste, n1) = Self.vint(daten, p, ende) else { throw Fehler.kaputt("EBML-Lacing") }
                p += n1
                groessen.append(Int(erste))
                var letzte = Int(erste)
                for _ in 1..<(anzahl - 1) {
                    guard let (roh, nn) = Self.vint(daten, p, ende) else { throw Fehler.kaputt("EBML-Lacing") }
                    p += nn
                    let diff = Int(roh) - ((1 << (7 * nn - 1)) - 1)
                    letzte += diff
                    groessen.append(letzte)
                }
            case 2: // fest
                let rest = ende - p
                groessen = Array(repeating: rest / anzahl, count: anzahl - 1)
            default: break
            }
            let summe = groessen.reduce(0, +)
            groessen.append(ende - p - summe)
        }
        let dauer = spuren.first { $0.nummer == spur }?.standardDauerNs ?? 0
        for (i, g) in groessen.enumerated() {
            guard g >= 0, p + g <= ende else { throw Fehler.kaputt("Lace-Groesse") }
            let paket = Paket(spur: spur, zeitNs: zeitNs + Int64(i) * Int64(dauer), schluessel: istSchluessel && i == 0,
                              daten: daten.subdata(in: p..<(p + g)))
            if try !besuch(paket) { return false }
            p += g
        }
        return true
    }

    // MARK: Kopf

    private mutating func leseInfo(_ start: Int, _ ende: Int) {
        var p = start
        while p < ende, let (id, g, k) = Self.element(daten, p) {
            let e = min(ende, k + Int(g))
            switch id {
            case 0x2AD7_B1: zeitskala = Self.uint(daten, k, e)
            case 0x4489: dauerSekunden = Self.float(daten, k, e)
            case 0x7BA9: titel = Self.string(daten, k, e)
            default: break
            }
            p = e
        }
        if let d = dauerSekunden { dauerSekunden = d * Double(zeitskala) / 1e9 }
    }

    private mutating func leseSpuren(_ start: Int, _ ende: Int) {
        var p = start
        while p < ende, let (id, g, k) = Self.element(daten, p) {
            let e = min(ende, k + Int(g))
            if id == 0xAE { spuren.append(leseSpur(k, e)) }
            p = e
        }
    }

    private func leseSpur(_ start: Int, _ ende: Int) -> Spur {
        var s = Spur(nummer: 0, art: .sonstige, codecId: "")
        var p = start
        while p < ende, let (id, g, k) = Self.element(daten, p) {
            let e = min(ende, k + Int(g))
            switch id {
            case 0xD7: s.nummer = Self.uint(daten, k, e)
            case 0x83: s.art = Spur.Art(rawValue: Int(Self.uint(daten, k, e))) ?? .sonstige
            case 0x86: s.codecId = Self.string(daten, k, e)
            case 0x63A2: s.codecPrivate = daten.subdata(in: k..<e)
            case 0x22B5_9C: if s.sprache == nil { s.sprache = Self.string(daten, k, e) }
            case 0x22B5_9D: s.sprache = Self.string(daten, k, e)
            case 0x88: s.standard = Self.uint(daten, k, e) != 0
            case 0x23E3_83: s.standardDauerNs = Self.uint(daten, k, e)
            case 0x536E: s.name = Self.string(daten, k, e)
            case 0xE0:
                var q = k
                while q < e, let (vid, vg, vk) = Self.element(daten, q) {
                    let ve = min(e, vk + Int(vg))
                    switch vid {
                    case 0xB0: s.breite = Int(Self.uint(daten, vk, ve))
                    case 0xBA: s.hoehe = Int(Self.uint(daten, vk, ve))
                    case 0x55B0: s.farbe = leseFarbe(vk, ve)
                    default: break
                    }
                    q = ve
                }
            case 0xE1:
                var q = k
                while q < e, let (aid, ag, ak) = Self.element(daten, q) {
                    let ae = min(e, ak + Int(ag))
                    switch aid {
                    case 0xB5: s.abtastrate = Self.float(daten, ak, ae)
                    case 0x9F: s.kanaele = Int(Self.uint(daten, ak, ae))
                    case 0x6264: s.bitTiefe = Int(Self.uint(daten, ak, ae))
                    default: break
                    }
                    q = ae
                }
            default: break
            }
            p = e
        }
        return s
    }

    private func leseFarbe(_ start: Int, _ ende: Int) -> Farbe {
        var f = Farbe()
        var p = start
        while p < ende, let (id, g, k) = Self.element(daten, p) {
            let e = min(ende, k + Int(g))
            let u = Int(Self.uint(daten, k, e))
            switch id {
            case 0x55B1: f.matrix = u
            case 0x55B2: f.bitsJeKanal = u
            case 0x55B9: f.bereich = u
            case 0x55BA: f.transfer = u
            case 0x55BB: f.primaries = u
            case 0x55BC: f.maxCLL = u
            case 0x55BD: f.maxFALL = u
            case 0x55D0:
                var m = Farbe.Mastering()
                var q = k
                while q < e, let (mid, mg, mk) = Self.element(daten, q) {
                    let me = min(e, mk + Int(mg))
                    let v = Self.float(daten, mk, me)
                    switch mid {
                    case 0x55D1: m.rot.x = v
                    case 0x55D2: m.rot.y = v
                    case 0x55D3: m.gruen.x = v
                    case 0x55D4: m.gruen.y = v
                    case 0x55D5: m.blau.x = v
                    case 0x55D6: m.blau.y = v
                    case 0x55D7: m.weiss.x = v
                    case 0x55D8: m.weiss.y = v
                    case 0x55D9: m.leuchtdichteMax = v
                    case 0x55DA: m.leuchtdichteMin = v
                    default: break
                    }
                    q = me
                }
                f.mastering = m
            default: break
            }
            p = e
        }
        return f
    }

    // MARK: EBML-Grundbausteine

    static let unbekannt = UInt64.max

    /// Liest Kennung und Groesse eines Elements; liefert (Kennung, Groesse, Datenanfang).
    static func element(_ d: Data, _ p: Int) -> (UInt64, UInt64, Int)? {
        guard p < d.count else { return nil }
        let erste = d[p]
        guard erste != 0 else { return nil }
        let idLaenge = erste.leadingZeroBitCount + 1
        guard idLaenge <= 4, p + idLaenge <= d.count else { return nil }
        var id: UInt64 = 0
        for i in 0..<idLaenge { id = id << 8 | UInt64(d[p + i]) }
        guard let (groesse, n) = vint(d, p + idLaenge, d.count) else { return nil }
        // Alle Einsen = unbekannte Groesse
        let alleEinsen = (UInt64(1) << (7 * UInt64(n))) - 1
        return (id, groesse == alleEinsen ? unbekannt : groesse, p + idLaenge + n)
    }

    /// VINT ohne Markierungsbit; liefert (Wert, Laenge).
    static func vint(_ d: Data, _ p: Int, _ ende: Int) -> (UInt64, Int)? {
        guard p < ende else { return nil }
        let erste = d[p]
        guard erste != 0 else { return nil }
        let n = erste.leadingZeroBitCount + 1
        guard n <= 8, p + n <= ende else { return nil }
        var v = UInt64(erste) & (0xFF >> n)
        for i in 1..<n { v = v << 8 | UInt64(d[p + i]) }
        return (v, n)
    }

    static func uint(_ d: Data, _ a: Int, _ e: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in a..<min(e, a + 8) { v = v << 8 | UInt64(d[i]) }
        return v
    }

    static func float(_ d: Data, _ a: Int, _ e: Int) -> Double {
        switch e - a {
        case 4: return Double(Float(bitPattern: UInt32(uint(d, a, e))))
        case 8: return Double(bitPattern: uint(d, a, e))
        default: return 0
        }
    }

    static func string(_ d: Data, _ a: Int, _ e: Int) -> String {
        var s = d.subdata(in: a..<e)
        if let nul = s.firstIndex(of: 0) { s = s.subdata(in: s.startIndex..<nul) }
        return String(decoding: s, as: UTF8.self)
    }
}

extension MatroskaDatei.Spur {
    var istVideo: Bool { art == .video }
    var istAudio: Bool { art == .audio }

    /// Kurzname des Codecs wie im Protokoll (`VideoCodec`, `AudioCodec` in protokoll/openapi.yaml).
    var codecKurz: String {
        switch codecId {
        case "V_MPEGH/ISO/HEVC": return "hevc"
        case "V_MPEG4/ISO/AVC": return "h264"
        case "V_MPEG2": return "mpeg2"
        case "V_MS/VFW/FOURCC": return "vc1"
        case "V_AV1": return "av1"
        case "A_AC3": return "ac3"
        case "A_EAC3": return "eac3"
        case "A_DTS": return "dts"
        case "A_TRUEHD": return "truehd"
        case "A_FLAC": return "flac"
        case "A_OPUS": return "opus"
        case "A_MPEG/L2": return "mp2"
        case let c where c.hasPrefix("A_AAC"): return "aac"
        case let c where c.hasPrefix("A_PCM"): return "pcm"
        case let c where c.hasPrefix("A_DTS"): return "dts"
        default: return codecId
        }
    }
}
