/// Kopf einer MP4-, MOV- oder M4V-Datei (ISO/IEC 14496-12): Spuren, Codecs, Sprache, Aufloesung,
/// Bildrate, Farbe und Dolby Vision aus `moov`. Liest nur die Kaesten der obersten Ebene bis `moov`
/// und dann `moov` selbst; Probendaten (`mdat`) werden nie gelesen. Ohne Foundation.
public struct MP4Kopf: Sendable, Equatable {
    /// `ftyp`: Hauptmarke, z. B. `isom`, `mp42`, `qt  `.
    public var marke: String?
    /// Sekunden laut `mvhd` (bei Fragmenten ohne Dauer nil).
    public var dauer: Double?
    public var spuren: [MP4Spur] = []
    /// Kapitel als Textspur (`chap`-Verweis); nur gezaehlt.
    public var kapitel = 0
}

public struct MP4Spur: Sendable, Equatable {
    public enum Art: Sendable, Equatable { case video, audio, untertitel, sonstige(String) }

    /// `tkhd` track_ID.
    public var nummer: UInt32 = 0
    /// `tkhd` width/height (16.16): Groesse der Anzeige in quadratischen Pixeln, 0 = unbekannt.
    public var anzeigeBreite = 0
    public var anzeigeHoehe = 0
    public var art: Art = .sonstige("")
    /// Vierzeichen-Kennung des ersten Eintrags in `stsd`, z. B. `hvc1`, `avc1`, `mp4a`, `ec-3`.
    public var format = ""
    /// ISO 639-2/T aus `mdhd` (`und` bleibt `und`).
    public var sprache = "und"
    public var zeitskala: UInt32 = 0
    public var dauer: UInt64 = 0
    /// Zahl der Proben laut `stts` und deren Gesamtdauer in `zeitskala`.
    public var proben: UInt64 = 0
    public var probenDauer: UInt64 = 0
    public var aktiv = true
    public var video: Video?
    public var audio: Audio?

    public struct Video: Sendable, Equatable {
        public var breite = 0
        public var hoehe = 0
        /// `general_profile_idc` (HEVC) bzw. `profile_idc` (H.264).
        public var profil: Int?
        /// `colr` nclx/nclc.
        public var primaerfarben: Int?
        public var transfer: Int?
        public var matrix: Int?
        /// Dolby-Vision-Profil aus `dvcC`/`dvvC`/`dvwC`.
        public var doviProfil: Int?
        public var mastering = false
    }

    public struct Audio: Sendable, Equatable {
        public var kanaele = 0
        public var abtastrate: Double = 0
        /// Bei `mp4a`: objectTypeIndication aus `esds` (0x40 AAC, 0x6B MP3, 0xA5 AC-3, 0xA6 E-AC-3).
        public var objektTyp: Int?
    }

    /// Bilder je Sekunde aus `stts`: Zahl der Bilder durch Gesamtdauer. Bei Zeitskalen, die die
    /// Bilddauer nicht ganz teilen (16000 bei 23,976), schwanken die einzelnen Dauern; das Mittel
    /// stimmt. Nahe einer ueblichen Rate (0,1 %) wird darauf gerundet.
    public var bildrate: Double? {
        guard art == .video, zeitskala > 0, proben > 0, probenDauer > 0 else { return nil }
        let r = Double(proben) * Double(zeitskala) / Double(probenDauer)
        for n in [24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 48000.0 / 1001, 48, 50, 60000.0 / 1001, 60, 100, 120000.0 / 1001, 120]
        where abs(r - n) / n < 0.001 {
            return (n * 1000).rounded() / 1000
        }
        return (r * 1000).rounded() / 1000
    }
}

public enum MP4Fehler: Error, Equatable, CustomStringConvertible {
    case keinMP4
    case ohneMoov
    case kaputt(String)

    public var description: String {
        switch self {
        case .keinMP4: "kein MP4 (kein ftyp/moov am Anfang)"
        case .ohneMoov: "kein moov (Datei unvollstaendig?)"
        case let .kaputt(w): "MP4 kaputt: \(w)"
        }
    }
}

public enum MP4 {
    /// Groesster `moov`, der gelesen wird (lange Filme mit vielen Proben: einige MB).
    static let hoechstensMoov: UInt64 = 128 * 1024 * 1024

    public static func kopf(_ q: any Bereichsleser) async throws -> MP4Kopf {
        var k = MP4Kopf()
        var pos: UInt64 = 0
        var erster = true
        while pos + 8 <= q.groesse {
            let h = try await q.lies(ab: pos, hoechstens: 16)
            guard h.count >= 8 else { break }
            let typ = String(decoding: h[4..<8], as: UTF8.self)
            var groesse = UInt64(be32(h, 0))
            var kopf: UInt64 = 8
            if groesse == 1 {
                guard h.count >= 16 else { throw MP4Fehler.kaputt("64-Bit-Groesse abgeschnitten") }
                groesse = be64(h, 8); kopf = 16
            } else if groesse == 0 {
                groesse = q.groesse - pos
            }
            if erster {
                guard ["ftyp", "moov", "free", "skip", "wide", "mdat", "pnot", "uuid"].contains(typ), groesse >= kopf else { throw MP4Fehler.keinMP4 }
                erster = false
            }
            // Vergleiche ohne pos + groesse: eine 64-Bit-Groesse nahe 2^64 liefe sonst ueber (FuzzTests)
            guard groesse >= kopf, groesse <= q.groesse - pos || typ == "mdat" else { throw MP4Fehler.kaputt("Kasten \(typ) zu gross") }
            // mdat ueber das Dateiende hinaus (abgeschnittene Datei): dahinter kann nichts mehr kommen
            if groesse > q.groesse - pos { break }
            switch typ {
            case "ftyp":
                let f = try await q.lies(ab: pos + kopf, hoechstens: 4)
                if f.count == 4 { k.marke = String(decoding: f, as: UTF8.self) }
            case "moov":
                guard groesse - kopf <= hoechstensMoov else { throw MP4Fehler.kaputt("moov groesser als \(hoechstensMoov) Bytes") }
                let m = try await q.lies((pos + kopf)..<(pos + groesse))
                try moov(m[...], &k)
                return k
            default: break
            }
            pos += groesse
        }
        throw erster ? MP4Fehler.keinMP4 : MP4Fehler.ohneMoov
    }

    // MARK: Kaesten

    /// Kinder eines Kastens: (Typ, Inhalt ohne Kopf).
    static func kinder(_ b: ArraySlice<UInt8>) throws -> [(String, ArraySlice<UInt8>)] {
        var r: [(String, ArraySlice<UInt8>)] = []
        var i = b.startIndex
        while i + 8 <= b.endIndex {
            var groesse = Int(be32(b, i))
            let typ = String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self)
            var kopf = 8
            if groesse == 1 {
                guard i + 16 <= b.endIndex else { throw MP4Fehler.kaputt("\(typ): 64-Bit-Groesse abgeschnitten") }
                let g = be64(b, i + 8)
                guard g <= UInt64(Int.max) else { throw MP4Fehler.kaputt("\(typ) zu gross") }
                groesse = Int(g); kopf = 16
            } else if groesse == 0 {
                groesse = b.endIndex - i
            }
            guard groesse >= kopf, groesse <= b.endIndex - i else { throw MP4Fehler.kaputt("\(typ) ueber das Ende") }
            r.append((typ, b[(i + kopf)..<(i + groesse)]))
            i += groesse
        }
        return r
    }

    static func moov(_ m: ArraySlice<UInt8>, _ k: inout MP4Kopf) throws {
        var kapitelSpuren: Set<UInt32> = []
        for (typ, inhalt) in try kinder(m) {
            switch typ {
            case "mvhd":
                guard let v = inhalt.first else { continue }
                let (skala, dauer): (UInt32, UInt64) = v == 1
                    ? (inhalt.count >= 32 ? be32(inhalt, inhalt.startIndex + 20) : 0, inhalt.count >= 32 ? be64(inhalt, inhalt.startIndex + 24) : 0)
                    : (inhalt.count >= 20 ? be32(inhalt, inhalt.startIndex + 12) : 0, inhalt.count >= 20 ? UInt64(be32(inhalt, inhalt.startIndex + 16)) : 0)
                if skala > 0, dauer > 0, dauer != UInt64(UInt32.max), dauer != UInt64.max {
                    k.dauer = (Double(dauer) / Double(skala) * 1000).rounded() / 1000
                }
            case "trak":
                let (s, kapitel) = try trak(inhalt)
                k.spuren.append(s)
                kapitelSpuren.formUnion(kapitel)
            default: break
            }
        }
        // Kapitelspuren (QuickTime `chap`) sind Textspuren, keine Untertitel.
        if !kapitelSpuren.isEmpty {
            for i in k.spuren.indices where kapitelSpuren.contains(k.spuren[i].nummer) {
                k.kapitel = Int(k.spuren[i].proben)
                k.spuren[i].art = .sonstige("kapitel")
            }
        }
    }

    static func trak(_ t: ArraySlice<UInt8>) throws -> (MP4Spur, Set<UInt32>) {
        var s = MP4Spur()
        var kapitel: Set<UInt32> = []
        for (typ, inhalt) in try kinder(t) {
            switch typ {
            case "tkhd":
                guard let v = inhalt.first, inhalt.count >= 4 else { continue }
                s.aktiv = inhalt[inhalt.startIndex + 3] & 1 != 0
                let ab = inhalt.startIndex + (v == 1 ? 20 : 12)
                if ab + 4 <= inhalt.endIndex { s.nummer = be32(inhalt, ab) }
                // width und height stehen am Ende (v0: 84 Bytes, v1: 96 Bytes)
                if inhalt.count >= (v == 1 ? 96 : 84) {
                    s.anzeigeBreite = Int(be32(inhalt, inhalt.endIndex - 8) >> 16)
                    s.anzeigeHoehe = Int(be32(inhalt, inhalt.endIndex - 4) >> 16)
                }
            case "tref":
                for (art, ids) in try kinder(inhalt) where art == "chap" {
                    var i = ids.startIndex
                    while i + 4 <= ids.endIndex { kapitel.insert(be32(ids, i)); i += 4 }
                }
            case "mdia":
                try mdia(inhalt, &s)
            default: break
            }
        }
        return (s, kapitel)
    }

    static func mdia(_ m: ArraySlice<UInt8>, _ s: inout MP4Spur) throws {
        for (typ, inhalt) in try kinder(m) {
            switch typ {
            case "mdhd":
                guard let v = inhalt.first else { continue }
                let b = inhalt.startIndex
                if v == 1, inhalt.count >= 34 {
                    s.zeitskala = be32(inhalt, b + 20); s.dauer = be64(inhalt, b + 24); s.sprache = sprache(be16(inhalt, b + 32))
                } else if inhalt.count >= 22 {
                    s.zeitskala = be32(inhalt, b + 12); s.dauer = UInt64(be32(inhalt, b + 16)); s.sprache = sprache(be16(inhalt, b + 20))
                }
            case "hdlr":
                guard inhalt.count >= 12 else { continue }
                let h = String(decoding: inhalt[(inhalt.startIndex + 8)..<(inhalt.startIndex + 12)], as: UTF8.self)
                s.art = switch h {
                case "vide": .video
                case "soun": .audio
                case "sbtl", "subt", "text", "clcp": .untertitel
                default: .sonstige(h)
                }
            case "minf":
                for (t2, i2) in try kinder(inhalt) where t2 == "stbl" {
                    for (t3, i3) in try kinder(i2) {
                        if t3 == "stsd" { try stsd(i3, &s) }
                        if t3 == "stts" { stts(i3, &s) }
                    }
                }
            default: break
            }
        }
    }

    /// Mac-Sprachcodes (QuickTime, Werte unter 0x400) als ISO 639-2/T, in der Reihenfolge der Codes.
    static let macSprachen = ["eng", "fra", "deu", "ita", "nld", "swe", "spa", "dan", "por", "nor", "heb", "jpn", "ara", "fin",
                              "ell", "isl", "mlt", "tur", "hrv", "zho", "urd", "hin", "tha", "kor", "lit", "pol", "hun", "est",
                              "lav", "sme", "fao", "fas", "rus", "zho", "nld", "gle", "sqi", "ron", "ces", "slk", "slv", "yid",
                              "srp", "mkd", "bul", "ukr", "bel"]

    /// Gepackte Sprache aus `mdhd`: drei 5-Bit-Zeichen (+0x60), bei MOV auch ein Mac-Code.
    static func sprache(_ c: UInt16) -> String {
        if c == 0x7FFF { return "und" }
        if c < 0x400 { return Int(c) < macSprachen.count ? macSprachen[Int(c)] : "und" }
        let z = [(c >> 10) & 0x1F, (c >> 5) & 0x1F, c & 0x1F].map { UInt8($0 + 0x60) }
        guard z.allSatisfy({ (0x61...0x7A).contains($0) }) else { return "und" }
        return String(decoding: z, as: UTF8.self)
    }

    static func stts(_ b: ArraySlice<UInt8>, _ s: inout MP4Spur) {
        guard b.count >= 8 else { return }
        let n = Int(be32(b, b.startIndex + 4))
        var i = b.startIndex + 8
        for _ in 0..<n {
            guard i + 8 <= b.endIndex else { break }
            let anzahl = UInt64(be32(b, i)), dauer = be32(b, i + 4)
            s.proben += anzahl
            s.probenDauer += anzahl * UInt64(dauer)
            i += 8
        }
    }

    static func stsd(_ b: ArraySlice<UInt8>, _ s: inout MP4Spur) throws {
        guard b.count >= 16 else { return }
        let eintraege = try kinder(b[(b.startIndex + 8)...])
        guard let (format, e) = eintraege.first else { return }
        s.format = format
        let a = e.startIndex
        switch s.art {
        case .video:
            // SampleEntry (8) + VisualSampleEntry (70), dann Kinder.
            guard e.count >= 78 else { return }
            var v = MP4Spur.Video(breite: Int(be16(e, a + 24)), hoehe: Int(be16(e, a + 26)))
            for (t, i) in (try? kinder(e[(a + 78)...])) ?? [] {
                switch t {
                case "hvcC" where i.count >= 2: v.profil = Int(i[i.startIndex + 1] & 0x1F)
                case "avcC" where i.count >= 2: v.profil = Int(i[i.startIndex + 1])
                case "colr" where i.count >= 10:
                    let art = String(decoding: i[i.startIndex..<(i.startIndex + 4)], as: UTF8.self)
                    if art == "nclx" || art == "nclc" {
                        v.primaerfarben = Int(be16(i, i.startIndex + 4)); v.transfer = Int(be16(i, i.startIndex + 6)); v.matrix = Int(be16(i, i.startIndex + 8))
                    }
                case "dvcC", "dvvC", "dvwC":
                    // dv_version_major, dv_version_minor, dann 7 Bit Profil
                    if i.count >= 3 { v.doviProfil = Int(i[i.startIndex + 2] >> 1) }
                case "mdcv", "SmDm": v.mastering = true
                default: break
                }
            }
            s.video = v
        case .audio:
            // SampleEntry (8) + AudioSampleEntry: Version (QuickTime 0/1/2), ..., Kanaele, Bits, ..., Rate 16.16
            guard e.count >= 28 else { return }
            let version = be16(e, a + 8)
            var au = MP4Spur.Audio(kanaele: Int(be16(e, a + 16)), abtastrate: Double(be32(e, a + 24) >> 16))
            var kinderAb = a + 28
            if version == 1 { kinderAb += 16 }
            if version == 2, e.count >= 64 {
                kinderAb += 36
                // Rate als Float64 und Kanaele als UInt32 in der v2-Beschreibung
                au.abtastrate = Double(bitPattern: be64(e, a + 32))
                au.kanaele = Int(be32(e, a + 40))
            }
            if kinderAb <= e.endIndex {
                for (t, i) in (try? kinder(e[kinderAb...])) ?? [] {
                    if t == "esds" { au.objektTyp = esdsObjektTyp(i) }
                    if t == "wave" {
                        for (t2, i2) in (try? kinder(i)) ?? [] where t2 == "esds" { au.objektTyp = esdsObjektTyp(i2) }
                    }
                }
            }
            s.audio = au
        default: break
        }
    }

    /// objectTypeIndication im DecoderConfigDescriptor (Tag 4) des ES_Descriptor (Tag 3).
    static func esdsObjektTyp(_ b: ArraySlice<UInt8>) -> Int? {
        var i = b.startIndex + 4   // Version und Flags
        func laenge() -> Int? {
            var n = 0
            for _ in 0..<4 {
                guard i < b.endIndex else { return nil }
                let x = b[i]; i += 1
                n = n << 7 | Int(x & 0x7F)
                if x & 0x80 == 0 { return n }
            }
            return n
        }
        guard i < b.endIndex, b[i] == 3 else { return nil }
        i += 1
        guard laenge() != nil, i + 3 <= b.endIndex else { return nil }
        let flags = b[i + 2]
        i += 3
        if flags & 0x80 != 0 { i += 2 }
        if flags & 0x40 != 0 { guard i < b.endIndex else { return nil }; i += 1 + Int(b[i]) }
        if flags & 0x20 != 0 { i += 2 }
        guard i < b.endIndex, b[i] == 4 else { return nil }
        i += 1
        guard laenge() != nil, i < b.endIndex else { return nil }
        return Int(b[i])
    }

}

// MARK: Zahlen (grosse Byte-Reihenfolge, absolute Indizes; ausserhalb = 0, damit kaputte Kaesten nicht abstuerzen)

@inline(__always) private func be16<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt16 where C.Element == UInt8, C.Index == Int {
    guard i >= b.startIndex, i + 2 <= b.endIndex else { return 0 }
    return UInt16(b[i]) << 8 | UInt16(b[i + 1])
}

@inline(__always) private func be32<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt32 where C.Element == UInt8, C.Index == Int {
    UInt32(be16(b, i)) << 16 | UInt32(be16(b, i + 2))
}

@inline(__always) private func be64<C: RandomAccessCollection>(_ b: C, _ i: Int) -> UInt64 where C.Element == UInt8, C.Index == Int {
    UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4))
}
