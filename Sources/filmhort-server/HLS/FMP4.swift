/// Fragmentiertes MP4 (ISO/IEC 14496-12) fuer HLS: Init-Segment (`ftyp` + `moov` mit `mvex`) und je
/// Medien-Segment ein `moof` + `mdat`. Eine Spur je Datei (demuxed), wie Apple es fuer mehrere
/// Tonsprachen empfiehlt.
enum FMP4 {
    struct Spur: Sendable {
        enum Art: Sendable { case video(breite: Int, hoehe: Int), audio(abtastrate: Int, kanaele: Int) }
        var art: Art
        /// Zeitbasis der Spur (Video 90000, Ton die Abtastrate).
        var zeitbasis: UInt32
        /// Fertiger Sample-Entry (`avc1`, `hvc1`, `ac-3`, `ec-3`, `mp4a`).
        var eintrag: [UInt8]
        var sprache: String
    }

    struct Probe: Sendable {
        var daten: [UInt8]
        var dauer: UInt32
        /// Darstellung minus Dekodierung, in der Zeitbasis.
        var versatz: Int32
        var schluessel: Bool
    }

    // MARK: Bausteine

    static func box(_ typ: String, _ inhalt: [UInt8]) -> [UInt8] {
        u32(UInt32(8 + inhalt.count)) + Array(typ.utf8) + inhalt
    }

    static func vollBox(_ typ: String, version: UInt8, flags: UInt32, _ inhalt: [UInt8]) -> [UInt8] {
        box(typ, [version, UInt8(flags >> 16 & 0xFF), UInt8(flags >> 8 & 0xFF), UInt8(flags & 0xFF)] + inhalt)
    }

    static func u16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u64(_ v: UInt64) -> [UInt8] { u32(UInt32(v >> 32)) + u32(UInt32(v & 0xFFFF_FFFF)) }
    static let einheitsmatrix: [UInt8] = [0x00010000, 0, 0, 0, 0x00010000, 0, 0, 0, 0x40000000].flatMap { u32(UInt32($0)) }

    /// ISO-639-2/T in drei Buchstaben, gepackt (mdhd).
    static func sprachcode(_ s: String) -> [UInt8] {
        let c = Array((s.count == 3 ? s : "und").lowercased().utf8)
        guard c.count == 3, c.allSatisfy({ (0x61...0x7A).contains($0) }) else { return u16(0x55C4) }   // "und"
        let v = (UInt16(c[0] - 0x60) << 10) | (UInt16(c[1] - 0x60) << 5) | UInt16(c[2] - 0x60)
        return u16(v)
    }

    // MARK: Sample-Entries

    static func videoEintrag(_ typ: String, breite: Int, hoehe: Int, konfiguration: [UInt8]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 6) + u16(1)                 // reserviert, data_reference_index
        b += [UInt8](repeating: 0, count: 16)                             // pre_defined, reserviert
        b += u16(UInt16(breite)) + u16(UInt16(hoehe))
        b += u32(0x00480000) + u32(0x00480000) + u32(0) + u16(1)          // 72 dpi, reserviert, frame_count
        b += [UInt8](repeating: 0, count: 32)                             // compressorname
        b += u16(0x0018) + u16(0xFFFF)                                    // depth, pre_defined
        return box(typ, b + konfiguration)
    }

    static func audioEintrag(_ typ: String, kanaele: Int, abtastrate: Int, konfiguration: [UInt8]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 6) + u16(1)
        b += [UInt8](repeating: 0, count: 8)
        b += u16(UInt16(min(kanaele, 2))) + u16(16) + u16(0) + u16(0)     // ISO: channelcount 2
        b += u32(UInt32(min(abtastrate, 65535)) << 16)
        return box(typ, b + konfiguration)
    }

    /// `esds` fuer AAC mit AudioSpecificConfig.
    static func esds(_ asc: [UInt8], bitrate: UInt32) -> [UInt8] {
        func deskriptor(_ tag: UInt8, _ inhalt: [UInt8]) -> [UInt8] {
            [tag, 0x80, 0x80, 0x80, UInt8(inhalt.count)] + inhalt
        }
        let dsi = deskriptor(0x05, asc)
        let dcd = deskriptor(0x04, [0x40, 0x15, 0, 0, 0] + u32(bitrate) + u32(bitrate) + dsi)
        let sl = deskriptor(0x06, [0x02])
        return vollBox("esds", version: 0, flags: 0, deskriptor(0x03, u16(1) + [0] + dcd + sl))
    }

    // MARK: Init-Segment

    static func initSegment(_ s: Spur, spurId: UInt32 = 1) -> [UInt8] {
        let ftyp = box("ftyp", Array("iso6".utf8) + u32(0) + Array("iso6mp41cmfc".utf8))
        let mvhd = vollBox("mvhd", version: 0, flags: 0, u32(0) + u32(0) + u32(1000) + u32(0) + u32(0x00010000) + u16(0x0100)
                           + [UInt8](repeating: 0, count: 10) + einheitsmatrix + [UInt8](repeating: 0, count: 24) + u32(spurId + 1))
        let istVideo: Bool
        let breite: Int, hoehe: Int
        switch s.art {
        case let .video(b, h): (istVideo, breite, hoehe) = (true, b, h)
        case .audio: (istVideo, breite, hoehe) = (false, 0, 0)
        }
        let tkhd = vollBox("tkhd", version: 0, flags: 3, u32(0) + u32(0) + u32(spurId) + u32(0) + u32(0) + [UInt8](repeating: 0, count: 8)
                           + u16(0) + u16(0) + u16(istVideo ? 0 : 0x0100) + u16(0) + einheitsmatrix
                           + u32(UInt32(breite) << 16) + u32(UInt32(hoehe) << 16))
        let mdhd = vollBox("mdhd", version: 0, flags: 0, u32(0) + u32(0) + u32(s.zeitbasis) + u32(0) + sprachcode(s.sprache) + u16(0))
        let hdlr = vollBox("hdlr", version: 0, flags: 0, u32(0) + Array((istVideo ? "vide" : "soun").utf8) + [UInt8](repeating: 0, count: 12)
                           + Array((istVideo ? "Video" : "Ton").utf8) + [0])
        let kopf = istVideo ? vollBox("vmhd", version: 0, flags: 1, [UInt8](repeating: 0, count: 8))
                            : vollBox("smhd", version: 0, flags: 0, [UInt8](repeating: 0, count: 4))
        let dinf = box("dinf", vollBox("dref", version: 0, flags: 0, u32(1) + vollBox("url ", version: 0, flags: 1, [])))
        let stbl = box("stbl", vollBox("stsd", version: 0, flags: 0, u32(1) + s.eintrag)
                       + vollBox("stts", version: 0, flags: 0, u32(0)) + vollBox("stsc", version: 0, flags: 0, u32(0))
                       + vollBox("stsz", version: 0, flags: 0, u32(0) + u32(0)) + vollBox("stco", version: 0, flags: 0, u32(0)))
        let trak = box("trak", tkhd + box("mdia", mdhd + hdlr + box("minf", kopf + dinf + stbl)))
        let mvex = box("mvex", vollBox("trex", version: 0, flags: 0, u32(spurId) + u32(1) + u32(0) + u32(0) + u32(0)))
        return ftyp + box("moov", mvhd + trak + mvex)
    }

    // MARK: Medien-Segment

    /// Was `trun` je Probe braucht, ohne die Daten (HLS/HLS+Stueckweise.swift).
    struct Probenkopf: Sendable, Equatable {
        var dauer: UInt32
        var groesse: Int
        var versatz: Int32
        var schluessel: Bool
    }

    /// `moof` + `mdat` mit allen Proben ab Dekodierzeit `beginn`.
    static func segment(nummer: UInt32, spurId: UInt32 = 1, beginn: UInt64, proben: [Probe]) -> [UInt8] {
        let koepfe = proben.map { Probenkopf(dauer: $0.dauer, groesse: $0.daten.count, versatz: $0.versatz, schluessel: $0.schluessel) }
        var aus = segmentKopf(nummer: nummer, spurId: spurId, beginn: beginn, proben: koepfe)
        aus.reserveCapacity(aus.count + koepfe.reduce(0) { $0 + $1.groesse })
        for p in proben { aus += p.daten }
        return aus
    }

    /// `moof` und der Kopf von `mdat`; dahinter folgen die Daten der Proben in derselben Reihenfolge.
    static func segmentKopf(nummer: UInt32, spurId: UInt32 = 1, beginn: UInt64, proben: [Probenkopf]) -> [UInt8] {
        let mfhd = vollBox("mfhd", version: 0, flags: 0, u32(nummer))
        let tfhd = vollBox("tfhd", version: 0, flags: 0x020000, u32(spurId))     // default-base-is-moof
        let tfdt = vollBox("tfdt", version: 1, flags: 0, u64(beginn))
        // trun v1: data-offset, Dauer, Groesse, Flags, Versatz (mit Vorzeichen) je Probe
        func trun(_ offset: UInt32) -> [UInt8] {
            var t = u32(UInt32(proben.count)) + u32(offset)
            for p in proben {
                t += u32(p.dauer) + u32(UInt32(p.groesse))
                t += u32(p.schluessel ? 0x0200_0000 : 0x0101_0000)
                t += u32(UInt32(bitPattern: p.versatz))
            }
            return vollBox("trun", version: 1, flags: 0x000F01, t)
        }
        let ohneOffset = box("moof", mfhd + box("traf", tfhd + tfdt + trun(0)))
        let moof = box("moof", mfhd + box("traf", tfhd + tfdt + trun(UInt32(ohneOffset.count + 8))))
        let nutzlast = proben.reduce(0) { $0 + $1.groesse }
        return moof + u32(UInt32(8 + nutzlast)) + Array("mdat".utf8)
    }
}
