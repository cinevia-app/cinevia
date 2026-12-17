/// Kopf einer Matroska- oder WebM-Datei: Info, Spuren, Farbangaben, Kapitel, Dauer. Liest nur die
/// Ebene-1-Elemente vor dem ersten Cluster und, ueber den SeekHead, Info/Tracks/Chapters dahinter;
/// Cluster, Cues, Tags und Anhaenge bleiben ungelesen (RFC 9559).
public struct MatroskaKopf: Sendable, Equatable {
    public var docType: String
    public var titel: String?
    public var muxingApp: String?
    public var writingApp: String?
    /// Nanosekunden je Zeiteinheit (Standard 1.000.000 = 1 ms).
    public var timestampScale: UInt64 = 1_000_000
    public var dauer: Nanoseconds?
    public var spuren: [MatroskaSpur] = []
    /// Kapitel der Standard-Edition (sonst der ersten), flach, ohne versteckte und abgeschaltete.
    public var kapitel: [Chapter] = []
    /// Anzahl der Editionen (mehrere: z. B. Kinofassung und Extended in einer Datei).
    public var editionen = 0
}

public struct MatroskaSpur: Sendable, Equatable {
    public init() {}
    public enum Art: Sendable, Equatable { case video, audio, untertitel, sonstige(UInt64) }
    /// `zlib` (ContentCompAlgo 0), `kopf`: jedem Block fehlen diese Bytes vorn (Algo 3), `andere`: bzip2,
    /// lzo1x oder Verschluesselung (100 + Type), nicht lesbar.
    public enum Kompression: Sendable, Equatable { case zlib, kopf([UInt8]), andere(UInt64) }

    public var nummer: UInt64 = 0
    public var uid: UInt64 = 0
    public var art: Art = .sonstige(0)
    public var codecID = ""
    public var codecPrivate: [UInt8]?
    /// ContentEncoding der Bloecke (mkvmerge komprimiert VobSub mit zlib, manche Spuren mit
    /// Kopfabstreifen); `nil` ohne oder bei Verschluesselung.
    public var kompression: Kompression?
    public var name: String?
    /// ISO 639-2 (`Language`), Standard laut Spezifikation "eng".
    public var sprache = "eng"
    public var spracheBCP47: String?
    public var aktiv = true
    public var standard = true
    public var erzwungen = false
    /// `DefaultDuration` in Nanosekunden (bei Video die Bilddauer).
    public var bilddauer: Nanoseconds?
    public var video: Video?
    public var audio: Audio?
    /// BlockAdditionMapping: Typ (z. B. 'dvcC' fuer Dolby Vision) und Zusatzdaten.
    public var zusaetze: [Zusatz] = []

    public struct Video: Sendable, Equatable {
        public init() {}
        public var breite = 0
        public var hoehe = 0
        public var anzeigeBreite: Int?
        public var anzeigeHoehe: Int?
        /// `DisplayUnit`: 0 Pixel (Vorgabe), 1 cm, 2 Zoll, 3 Seitenverhaeltnis.
        public var anzeigeEinheit: UInt64 = 0
        /// `FlagInterlaced`: 0 unbekannt, 1 Zeilensprung, 2 progressiv.
        public var zeilensprung: UInt64 = 0
        public var farbe: Farbe?
    }

    public struct Audio: Sendable, Equatable {
        public init() {}
        public var abtastrate: Double = 8000
        public var kanaele = 1
        public var bittiefe: Int?
    }

    public struct Zusatz: Sendable, Equatable {
        public var typ: UInt64?
        public var wert: UInt64?
        public var daten: [UInt8]?
    }

    /// Bilder je Sekunde aus `DefaultDuration`, auf drei Stellen (23.976, 59.94).
    public var bildrate: Double? {
        guard let d = bilddauer, d > 0 else { return nil }
        return (1_000_000_000 / Double(d) * 1000).rounded() / 1000
    }
}

/// Farbangaben nach ISO/IEC 23091-2 (wie in der VUI von H.264/HEVC). Aus `Colour` im Container,
/// sonst aus der VUI des HEVC-SPS in CodecPrivate.
public struct Farbe: Sendable, Equatable {
    public var matrix: UInt64?
    public var bitsJeKanal: UInt64?
    /// 1 eingeschraenkt (TV), 2 voll
    public var bereich: UInt64?
    /// 1 BT.709, 16 PQ (SMPTE ST 2084), 18 HLG
    public var transfer: UInt64?
    /// 1 BT.709, 9 BT.2020
    public var primaerfarben: UInt64?
    public var maxCLL: UInt64?
    public var maxFALL: UInt64?
    public var mastering = false
    /// Woher die Angaben stammen.
    public var ausBitstrom = false

    public init(matrix: UInt64? = nil, bitsJeKanal: UInt64? = nil, bereich: UInt64? = nil, transfer: UInt64? = nil,
                primaerfarben: UInt64? = nil, maxCLL: UInt64? = nil, maxFALL: UInt64? = nil, mastering: Bool = false,
                ausBitstrom: Bool = false) {
        self.matrix = matrix; self.bitsJeKanal = bitsJeKanal; self.bereich = bereich; self.transfer = transfer
        self.primaerfarben = primaerfarben; self.maxCLL = maxCLL; self.maxFALL = maxFALL; self.mastering = mastering
        self.ausBitstrom = ausBitstrom
    }
}

public enum Matroska {
    /// Groesstes Element, das ganz geladen wird (Tracks mit grossem CodecPrivate, viele Kapitel).
    static let hoechstensElement: UInt64 = 16 << 20
    /// Alle Bloecke einer Spur zusammen (`spurBloecke`, Untertitel; Server-Sitzung 28): eine PGS-Spur einer
    /// Blu-ray hat 20 bis 40 MB, mehr laedt der Kern nicht in den Speicher.
    public static let hoechstensSpur: UInt64 = 96 << 20
    /// Hoechstens so viele Bloecke je Spur (ein Film hat einige Tausend Untertitel).
    public static let hoechstensBloecke = 500_000
    /// Abgestreifter Kopf (ContentCompAlgo 3): mkvmerge streift wenige Bytes ab; mehr gilt als unbekannt.
    static let hoechstensKopf = 256

    enum ID {
        static let ebml: UInt32 = 0x1A45DFA3, docType: UInt32 = 0x4282
        static let segment: UInt32 = 0x18538067, seekHead: UInt32 = 0x114D9B74, info: UInt32 = 0x1549A966
        static let tracks: UInt32 = 0x1654AE6B, chapters: UInt32 = 0x1043A770, cluster: UInt32 = 0x1F43B675
        static let seek: UInt32 = 0x4DBB, seekID: UInt32 = 0x53AB, seekPosition: UInt32 = 0x53AC
        static let timestampScale: UInt32 = 0x2AD7B1, duration: UInt32 = 0x4489, title: UInt32 = 0x7BA9
        static let muxingApp: UInt32 = 0x4D80, writingApp: UInt32 = 0x5741
        static let trackEntry: UInt32 = 0xAE, trackNumber: UInt32 = 0xD7, trackUID: UInt32 = 0x73C5
        static let trackType: UInt32 = 0x83, flagEnabled: UInt32 = 0xB9, flagDefault: UInt32 = 0x88
        static let flagForced: UInt32 = 0x55AA, defaultDuration: UInt32 = 0x23E383, name: UInt32 = 0x536E
        static let language: UInt32 = 0x22B59C, languageBCP47: UInt32 = 0x22B59D, codecID: UInt32 = 0x86
        static let codecPrivate: UInt32 = 0x63A2
        static let contentEncodings: UInt32 = 0x6D80, contentEncoding: UInt32 = 0x6240, contentEncodingScope: UInt32 = 0x5032
        static let contentEncodingType: UInt32 = 0x5033, contentCompression: UInt32 = 0x5034
        static let contentCompAlgo: UInt32 = 0x4254, contentCompSettings: UInt32 = 0x4255
        static let blockAdditionMapping: UInt32 = 0x41E4, blockAddIDValue: UInt32 = 0x41F0
        static let blockAddIDType: UInt32 = 0x41E7, blockAddIDExtraData: UInt32 = 0x41ED
        static let video: UInt32 = 0xE0, pixelWidth: UInt32 = 0xB0, pixelHeight: UInt32 = 0xBA
        static let displayWidth: UInt32 = 0x54B0, displayHeight: UInt32 = 0x54BA, displayUnit: UInt32 = 0x54B2, flagInterlaced: UInt32 = 0x9A
        static let colour: UInt32 = 0x55B0, matrixCoefficients: UInt32 = 0x55B1, bitsPerChannel: UInt32 = 0x55B2
        static let range: UInt32 = 0x55B9, transferCharacteristics: UInt32 = 0x55BA, primaries: UInt32 = 0x55BB
        static let maxCLL: UInt32 = 0x55BC, maxFALL: UInt32 = 0x55BD, masteringMetadata: UInt32 = 0x55D0
        static let audio: UInt32 = 0xE1, samplingFrequency: UInt32 = 0xB5, channels: UInt32 = 0x9F
        static let bitDepth: UInt32 = 0x6264
        static let editionEntry: UInt32 = 0x45B9, editionFlagDefault: UInt32 = 0x45DB
        static let chapterAtom: UInt32 = 0xB6, chapterUID: UInt32 = 0x73C4, chapterTimeStart: UInt32 = 0x91
        static let chapterTimeEnd: UInt32 = 0x92, chapterFlagHidden: UInt32 = 0x98, chapterFlagEnabled: UInt32 = 0x4598
        static let chapterDisplay: UInt32 = 0x80, chapString: UInt32 = 0x85, chapLanguage: UInt32 = 0x437C
    }

    /// Liest den Kopf. Wenige Lesezugriffe am Dateianfang (64-KiB-Bloecke), dazu je ein Sprung fuer
    /// Elemente, die erst hinter den Clustern stehen.
    public static func kopf(_ quelle: any Bereichsleser) async throws -> MatroskaKopf {
        let l = Zwischenspeicher(quelle, blockgroesse: 64 * 1024, hoechstensBloecke: 16)
        guard let eh = try await kopfzeile(l, 0), eh.id == ID.ebml, eh.groesse != EBML.unbekannt else { throw MatroskaFehler.keinEBML }
        var k = MatroskaKopf(docType: "matroska")
        let ebml = try await lade(l, eh, 0, "EBML-Kopf")
        for e in try ebml.kinder() where e.id == ID.docType { k.docType = ebml.text(e) }
        guard k.docType == "matroska" || k.docType == "webm" else { throw MatroskaFehler.docType(k.docType) }

        // Segment suchen
        var pos = UInt64(eh.kopf) + eh.groesse
        var segment: Kopfzeile?
        while let h = try await kopfzeile(l, pos) {
            if h.id == ID.segment { segment = h; break }
            guard h.groesse != EBML.unbekannt else { break }
            pos += UInt64(h.kopf) + h.groesse
        }
        guard let seg = segment else { throw MatroskaFehler.fehlt("Segment") }
        let segStart = pos + UInt64(seg.kopf)
        let segEnde = seg.groesse == EBML.unbekannt ? l.groesse : min(l.groesse, segStart + seg.groesse)

        var gelesen = Set<UInt32>()
        var ziele: [(UInt32, UInt64)] = []
        var seekHeads = Set<UInt64>()
        func verarbeite(_ h: Kopfzeile, _ an: UInt64) async throws {
            switch h.id {
            case ID.seekHead:
                guard seekHeads.insert(an).inserted else { return }
                let p = try await lade(l, h, an, "SeekHead")
                for s in try p.kinder() where s.id == ID.seek {
                    var id: UInt32?, ziel: UInt64?
                    for e in try p.kinder(s.inhalt) {
                        if e.id == ID.seekID { id = UInt32(truncatingIfNeeded: p.uint(e)) }
                        if e.id == ID.seekPosition { ziel = p.uint(e) }
                    }
                    if let id, let ziel, [ID.info, ID.tracks, ID.chapters, ID.seekHead].contains(id) {
                        ziele.append((id, segStart &+ ziel))
                    }
                }
            case ID.info:
                guard gelesen.insert(h.id).inserted else { return }
                try info(try await lade(l, h, an, "Info"), &k)
            case ID.tracks:
                guard gelesen.insert(h.id).inserted else { return }
                k.spuren = try spuren(try await lade(l, h, an, "Tracks"))
            case ID.chapters:
                guard gelesen.insert(h.id).inserted else { return }
                (k.kapitel, k.editionen) = try kapitel(try await lade(l, h, an, "Chapters"))
            default: break
            }
        }

        // Ebene 1 bis zum ersten Cluster
        pos = segStart
        while pos < segEnde, let h = try await kopfzeile(l, pos) {
            if h.id == ID.cluster { break }
            try await verarbeite(h, pos)
            guard h.groesse != EBML.unbekannt else { break }
            pos += UInt64(h.kopf) + h.groesse
        }
        // Was hinter den Clustern liegt, ueber den SeekHead
        var besucht = Set<UInt64>()
        while !ziele.isEmpty {
            let (id, an) = ziele.removeFirst()
            guard an < segEnde, besucht.insert(an).inserted, id == ID.seekHead || !gelesen.contains(id) else { continue }
            guard let h = try await kopfzeile(l, an), h.id == id else { continue }
            try await verarbeite(h, an)
        }
        guard gelesen.contains(ID.tracks) else { throw MatroskaFehler.fehlt("Tracks") }
        return k
    }

    struct Kopfzeile { var id: UInt32; var kopf: Int; var groesse: UInt64 }

    static func kopfzeile(_ l: any Bereichsleser, _ an: UInt64) async throws -> Kopfzeile? {
        let b = try await l.lies(ab: an, hoechstens: 12)
        guard !b.isEmpty else { return nil }
        guard let (id, il) = EBML.id(b, 0), let (g, gl) = EBML.groesse(b, il) else {
            throw MatroskaFehler.defekt("Elementkopf bei Byte \(an)")
        }
        return Kopfzeile(id: id, kopf: il + gl, groesse: g)
    }

    static func lade(_ l: any Bereichsleser, _ h: Kopfzeile, _ an: UInt64, _ was: String) async throws -> EBMLPuffer {
        guard h.groesse != EBML.unbekannt else { throw MatroskaFehler.defekt("\(was) ohne Groesse") }
        guard h.groesse <= hoechstensElement else { throw MatroskaFehler.zuGross(was, h.groesse) }
        let start = an + UInt64(h.kopf)
        guard start <= l.groesse else { throw MatroskaFehler.defekt("\(was) hinter dem Dateiende") }
        // Abgeschnittene Datei (Kopie laeuft noch): was da ist
        return EBMLPuffer(b: try await l.lies(start..<min(l.groesse, start + h.groesse)))
    }

    // MARK: Ebene-1-Elemente

    static func info(_ p: EBMLPuffer, _ k: inout MatroskaKopf) throws {
        var dauer: Double?
        for e in try p.kinder() {
            switch e.id {
            // 1 ns bis 1000 s je Tick (ueblich 1 ms): groessere Werte passten nicht in Int64, und Server
            // und HLS rechnen damit (Fuzz-Fund Server-Sitzung 28)
            case ID.timestampScale: k.timestampScale = min(max(1, p.uint(e)), 1_000_000_000_000)
            case ID.duration: dauer = p.float(e)
            case ID.title: k.titel = p.text(e)
            case ID.muxingApp: k.muxingApp = p.text(e)
            case ID.writingApp: k.writingApp = p.text(e)
            default: break
            }
        }
        // verfaelschte Dauer oder TimestampScale: nur uebernehmen, was in Int64 passt (rund 292 Jahre)
        if let dauer, dauer.isFinite, dauer >= 0 {
            let ns = (dauer * Double(k.timestampScale)).rounded()
            if ns.isFinite, ns < 9.2e18 { k.dauer = Nanoseconds(ns) }
        }
    }

    static func spuren(_ p: EBMLPuffer) throws -> [MatroskaSpur] {
        try p.kinder().filter { $0.id == ID.trackEntry }.map { eintrag in
            var s = MatroskaSpur()
            for e in try p.kinder(eintrag.inhalt) {
                switch e.id {
                case ID.trackNumber: s.nummer = p.uint(e)
                case ID.trackUID: s.uid = p.uint(e)
                case ID.trackType:
                    s.art = switch p.uint(e) { case 1: .video; case 2: .audio; case 17: .untertitel; case let x: .sonstige(x) }
                case ID.flagEnabled: s.aktiv = p.uint(e) != 0
                case ID.flagDefault: s.standard = p.uint(e) != 0
                case ID.flagForced: s.erzwungen = p.uint(e) != 0
                case ID.defaultDuration: s.bilddauer = Nanoseconds(clamping: p.uint(e))
                case ID.name: s.name = p.text(e)
                case ID.language: s.sprache = p.text(e)
                case ID.languageBCP47: s.spracheBCP47 = p.text(e)
                case ID.codecID: s.codecID = p.text(e)
                case ID.codecPrivate: s.codecPrivate = p.bytes(e)
                case ID.contentEncodings: s.kompression = try kompression(p, e)
                case ID.video: s.video = try video(p, e)
                case ID.audio: s.audio = try audio(p, e)
                case ID.blockAdditionMapping:
                    var z = MatroskaSpur.Zusatz()
                    for c in try p.kinder(e.inhalt) {
                        switch c.id {
                        case ID.blockAddIDType: z.typ = p.uint(c)
                        case ID.blockAddIDValue: z.wert = p.uint(c)
                        case ID.blockAddIDExtraData: z.daten = p.bytes(c)
                        default: break
                        }
                    }
                    s.zusaetze.append(z)
                default: break
                }
            }
            // HDR nur im Bitstrom: VUI des HEVC-SPS als Rueckfall
            if s.art == .video, s.video?.farbe?.transfer == nil, s.codecID == "V_MPEGH/ISO/HEVC",
               let cp = s.codecPrivate, let vui = HEVC.farbe(hvcC: cp) {
                var f = s.video?.farbe ?? Farbe()
                f.transfer = vui.transfer
                f.primaerfarben = f.primaerfarben ?? vui.primaerfarben
                f.matrix = f.matrix ?? vui.matrix
                f.bereich = f.bereich ?? vui.bereich
                f.bitsJeKanal = f.bitsJeKanal ?? vui.bitsJeKanal
                f.ausBitstrom = true
                s.video?.farbe = f
            }
            return s
        }
    }

    /// Nur die erste Kodierung mit Bereich Bloecke (Scope Bit 1) und Art Kompression (Type 0).
    static func kompression(_ p: EBMLPuffer, _ k: Element) throws -> MatroskaSpur.Kompression? {
        for c in try p.kinder(k.inhalt) where c.id == ID.contentEncoding {
            var scope: UInt64 = 1, typ: UInt64 = 0, algo: UInt64 = 0, einstellung: [UInt8] = []
            for e in try p.kinder(c.inhalt) {
                switch e.id {
                case ID.contentEncodingScope: scope = p.uint(e)
                case ID.contentEncodingType: typ = p.uint(e)
                case ID.contentCompression:
                    for x in try p.kinder(e.inhalt) {
                        if x.id == ID.contentCompAlgo { algo = p.uint(x) }
                        if x.id == ID.contentCompSettings { einstellung = p.bytes(x) }
                    }
                default: break
                }
            }
            guard scope & 1 != 0 else { continue }
            guard typ == 0 else { return .andere(100 &+ min(typ, 1 << 32)) }   // typ aus der Datei: kein Ueberlauf (Fuzz-Fund)
            return switch algo {
            case 0: .zlib
            case 3 where einstellung.count <= hoechstensKopf: .kopf(einstellung)
            default: .andere(algo)
            }
        }
        return nil
    }

    static func video(_ p: EBMLPuffer, _ v: Element) throws -> MatroskaSpur.Video {
        var r = MatroskaSpur.Video()
        for e in try p.kinder(v.inhalt) {
            switch e.id {
            case ID.pixelWidth: r.breite = Int(clamping: p.uint(e))
            case ID.pixelHeight: r.hoehe = Int(clamping: p.uint(e))
            case ID.displayWidth: r.anzeigeBreite = Int(clamping: p.uint(e))
            case ID.displayHeight: r.anzeigeHoehe = Int(clamping: p.uint(e))
            case ID.displayUnit: r.anzeigeEinheit = p.uint(e)
            case ID.flagInterlaced: r.zeilensprung = p.uint(e)
            case ID.colour:
                var f = Farbe()
                for c in try p.kinder(e.inhalt) {
                    switch c.id {
                    case ID.matrixCoefficients: f.matrix = p.uint(c)
                    case ID.bitsPerChannel: f.bitsJeKanal = p.uint(c)
                    case ID.range: f.bereich = p.uint(c)
                    case ID.transferCharacteristics: f.transfer = p.uint(c)
                    case ID.primaries: f.primaerfarben = p.uint(c)
                    case ID.maxCLL: f.maxCLL = p.uint(c)
                    case ID.maxFALL: f.maxFALL = p.uint(c)
                    case ID.masteringMetadata: f.mastering = true
                    default: break
                    }
                }
                // Werte 2 heissen "nicht angegeben" (ISO/IEC 23091-2)
                if f.transfer == 2 { f.transfer = nil }
                if f.primaerfarben == 2 { f.primaerfarben = nil }
                if f.matrix == 2 { f.matrix = nil }
                r.farbe = f
            default: break
            }
        }
        return r
    }

    static func audio(_ p: EBMLPuffer, _ a: Element) throws -> MatroskaSpur.Audio {
        var r = MatroskaSpur.Audio()
        for e in try p.kinder(a.inhalt) {
            switch e.id {
            case ID.samplingFrequency: r.abtastrate = p.float(e)
            case ID.channels: r.kanaele = Int(clamping: p.uint(e))
            case ID.bitDepth: r.bittiefe = Int(clamping: p.uint(e))
            default: break
            }
        }
        return r
    }

    /// Kapitel der Standard-Edition (sonst der ersten), flach; dazu die Zahl der Editionen.
    static func kapitel(_ p: EBMLPuffer) throws -> ([Chapter], Int) {
        func atom(_ a: Element, _ tiefe: Int) throws -> Chapter {
            var c = Chapter(uid: 0, start: 0)
            for e in try p.kinder(a.inhalt) {
                switch e.id {
                case ID.chapterUID: c.uid = p.uint(e)
                case ID.chapterTimeStart: c.start = Nanoseconds(clamping: p.uint(e))
                case ID.chapterTimeEnd: c.end = Nanoseconds(clamping: p.uint(e))
                case ID.chapterFlagHidden: c.isHidden = p.uint(e) != 0
                case ID.chapterFlagEnabled: c.isEnabled = p.uint(e) != 0
                case ID.chapterDisplay where c.title == nil:
                    for d in try p.kinder(e.inhalt) {
                        if d.id == ID.chapString { c.title = p.text(d) }
                        if d.id == ID.chapLanguage { c.language = p.text(d) }
                    }
                case ID.chapterAtom where tiefe < 8: c.children.append(try atom(e, tiefe + 1))
                default: break
                }
            }
            return c
        }
        var editionen: [(standard: Bool, kapitel: [Chapter])] = []
        for ed in try p.kinder() where ed.id == ID.editionEntry {
            var standard = false
            var liste: [Chapter] = []
            for e in try p.kinder(ed.inhalt) {
                if e.id == ID.editionFlagDefault { standard = p.uint(e) != 0 }
                if e.id == ID.chapterAtom { liste.append(try atom(e, 0)) }
            }
            editionen.append((standard, liste))
        }
        func flach(_ l: [Chapter]) -> [Chapter] {
            l.flatMap { c -> [Chapter] in
                guard !c.isHidden, c.isEnabled else { return [] }
                var oben = c
                oben.children = []
                return [oben] + flach(c.children)
            }
        }
        let wahl = editionen.first { $0.standard } ?? editionen.first
        return (flach(wahl?.kapitel ?? []).sorted { $0.start < $1.start }, editionen.count)
    }
}
