/// Cues und Bloecke einer MKV-Datei, fuer das Umpacken ohne Umkodieren (HLS am Server).
///
/// Zeiten in Ticks der Datei (`MatroskaKopf.timestampScale`, meist 1 ms). Positionen absolut in der
/// Datei.
public struct MatroskaMarke: Sendable, Equatable {
    /// CueTime: Zeit eines Schluesselbilds.
    public var zeit: Int64
    /// Anfang des Clusters, in dem es steht.
    public var cluster: UInt64

    public init(zeit: Int64, cluster: UInt64) {
        self.zeit = zeit
        self.cluster = cluster
    }
}

public struct MatroskaBlock: Sendable, Equatable {
    public var spur: UInt64
    /// Darstellungszeit des ersten Bildes (Cluster-Zeit plus Block-Versatz).
    public var zeit: Int64
    public var schluessel: Bool
    /// Ein Eintrag je Bild; mehr als einer nur bei Lacing.
    public var bilder: [[UInt8]]
    /// BlockDuration, wenn angegeben.
    public var dauer: Int64?
    /// Lage des Blocks in der Datei (Reihenfolge der Dekodierung).
    public var position: UInt64
}

public struct MatroskaSegment: Sendable, Equatable {
    public var start: UInt64
    public var ende: UInt64
}

extension Matroska {
    enum CueID {
        static let cues: UInt32 = 0x1C53BB6B, cuePoint: UInt32 = 0xBB, cueTime: UInt32 = 0xB3
        static let cueTrackPositions: UInt32 = 0xB7, cueTrack: UInt32 = 0xF7, cueClusterPosition: UInt32 = 0xF1
        static let timestamp: UInt32 = 0xE7, simpleBlock: UInt32 = 0xA3, blockGroup: UInt32 = 0xA0
        static let block: UInt32 = 0xA1, blockDuration: UInt32 = 0x9B, referenceBlock: UInt32 = 0xFB
    }

    /// Lage des Segments (Inhalt, ohne Kopfzeile).
    public static func segment(_ l: any Bereichsleser) async throws -> MatroskaSegment {
        guard let eh = try await kopfzeile(l, 0), eh.id == ID.ebml, eh.groesse != EBML.unbekannt else { throw MatroskaFehler.keinEBML }
        var pos = UInt64(eh.kopf) + eh.groesse
        while let h = try await kopfzeile(l, pos) {
            if h.id == ID.segment {
                let start = pos + UInt64(h.kopf)
                return MatroskaSegment(start: start, ende: h.groesse == EBML.unbekannt ? l.groesse : min(l.groesse, start + h.groesse))
            }
            guard h.groesse != EBML.unbekannt else { break }
            pos += UInt64(h.kopf) + h.groesse
        }
        throw MatroskaFehler.fehlt("Segment")
    }

    /// Cue-Punkte der Spur `spur`, nach Zeit sortiert, ohne doppelte. Cues findet der SeekHead
    /// oder, wenn sie vor dem ersten Cluster stehen, die Ebene 1. Ohne Cues: leere Liste.
    public static func marken(_ quelle: any Bereichsleser, spur: UInt64) async throws -> [MatroskaMarke] {
        let l = Zwischenspeicher(quelle, blockgroesse: 64 * 1024, hoechstensBloecke: 64)
        let seg = try await segment(l)
        var cuesAn: UInt64?
        var pos = seg.start
        while pos < seg.ende, cuesAn == nil, let h = try await kopfzeile(l, pos) {
            if h.id == ID.cluster { break }
            if h.id == CueID.cues { cuesAn = pos }
            if h.id == ID.seekHead {
                let p = try await lade(l, h, pos, "SeekHead")
                for s in try p.kinder() where s.id == ID.seek {
                    var id: UInt32?, ziel: UInt64?
                    for e in try p.kinder(s.inhalt) {
                        if e.id == ID.seekID { id = UInt32(truncatingIfNeeded: p.uint(e)) }
                        if e.id == ID.seekPosition { ziel = p.uint(e) }
                    }
                    if id == CueID.cues, let ziel { cuesAn = seg.start &+ ziel }
                }
            }
            guard h.groesse != EBML.unbekannt else { break }
            pos += UInt64(h.kopf) + h.groesse
        }
        guard let an = cuesAn, an < seg.ende, let h = try await kopfzeile(l, an), h.id == CueID.cues else { return [] }
        let p = try await lade(l, h, an, "Cues")
        var r: [MatroskaMarke] = []
        for punkt in try p.kinder() where punkt.id == CueID.cuePoint {
            var zeit: Int64?
            var cluster: UInt64?
            for e in try p.kinder(punkt.inhalt) {
                if e.id == CueID.cueTime { zeit = Int64(truncatingIfNeeded: p.uint(e)) }
                guard e.id == CueID.cueTrackPositions else { continue }
                var s: UInt64?, c: UInt64?
                for x in try p.kinder(e.inhalt) {
                    if x.id == CueID.cueTrack { s = p.uint(x) }
                    if x.id == CueID.cueClusterPosition { c = p.uint(x) }
                }
                if s == spur, let c { cluster = seg.start &+ c }
            }
            if let zeit, let cluster, cluster < seg.ende { r.append(MatroskaMarke(zeit: zeit, cluster: cluster)) }
        }
        r.sort { $0.zeit < $1.zeit }
        var ohneDoppelte: [MatroskaMarke] = []
        for m in r where ohneDoppelte.last?.zeit != m.zeit { ohneDoppelte.append(m) }
        return ohneDoppelte
    }

    /// Bloecke der Spuren `spuren` aus den Clustern, die in `ab..<bis` beginnen, in Dateireihenfolge.
    /// Cluster ohne Groesse (Live-Aufnahmen) liest es nicht.
    public static func bloecke(_ quelle: any Bereichsleser, ab: UInt64, bis: UInt64, spuren: Set<UInt64>) async throws -> [MatroskaBlock] {
        var r: [MatroskaBlock] = []
        try await bloecke(quelle, ab: ab, bis: bis, spuren: spuren) { r.append($0); return true }
        return r
    }

    /// Wie oben, aber ein Block nach dem anderen (ohne alle zu halten); `jeBlock` gibt `false` zurueck,
    /// wenn es keine weiteren braucht.
    public static func bloecke(_ quelle: any Bereichsleser, ab: UInt64, bis: UInt64, spuren: Set<UInt64>,
                               jeBlock: (MatroskaBlock) async throws -> Bool) async throws {
        let l = Zwischenspeicher(quelle, blockgroesse: 1 << 20, hoechstensBloecke: 8)
        var pos = ab
        while pos < min(bis, l.groesse), let h = try await kopfzeile(l, pos) {
            guard h.groesse != EBML.unbekannt else { throw MatroskaFehler.defekt("Cluster ohne Groesse bei Byte \(pos)") }
            let ende = min(l.groesse, pos + UInt64(h.kopf) + h.groesse)
            if h.id == ID.cluster {
                var zeit: Int64 = 0
                var i = pos + UInt64(h.kopf)
                while i < ende, let e = try await kopfzeile(l, i) {
                    guard e.groesse != EBML.unbekannt else { break }
                    let inhalt = i + UInt64(e.kopf)
                    switch e.id {
                    case CueID.timestamp:
                        zeit = Int64(truncatingIfNeeded: try await lade(l, e, i, "Timestamp").uintGanz())
                    case CueID.simpleBlock:
                        let b = try await l.lies(inhalt..<min(ende, inhalt + e.groesse))
                        if let x = try block(b, cluster: zeit, schluessel: nil, an: i), spuren.contains(x.spur) {
                            guard try await jeBlock(x) else { return }
                        }
                    case CueID.blockGroup:
                        let g = try await lade(l, e, i, "BlockGroup")
                        var roh: [UInt8]?, dauer: Int64?, referenz = false
                        for k in try g.kinder() {
                            if k.id == CueID.block { roh = g.bytes(k) }
                            if k.id == CueID.blockDuration { dauer = Int64(truncatingIfNeeded: g.uint(k)) }
                            if k.id == CueID.referenceBlock { referenz = true }
                        }
                        if let roh, var x = try block(roh, cluster: zeit, schluessel: !referenz, an: i), spuren.contains(x.spur) {
                            x.dauer = dauer
                            guard try await jeBlock(x) else { return }
                        }
                    default: break
                    }
                    i = inhalt + e.groesse
                }
            }
            pos = ende
        }
    }

    /// SimpleBlock bzw. Block: Spurnummer, Versatz (Int16), Flags, dann die Bilder (Lacing).
    /// `schluessel` nil: aus dem Flag des SimpleBlock.
    static func block(_ b: [UInt8], cluster: Int64, schluessel: Bool?, an: UInt64) throws -> MatroskaBlock? {
        guard let (spur, sl) = EBML.groesse(b, 0), b.count >= sl + 3 else { throw MatroskaFehler.defekt("Block bei Byte \(an)") }
        let versatz = Int16(bitPattern: UInt16(b[sl]) << 8 | UInt16(b[sl + 1]))
        let flags = b[sl + 2]
        var i = sl + 3
        let nutzlast: [[UInt8]]
        switch (flags >> 1) & 3 {
        case 0:
            nutzlast = [Array(b[i...])]
        default:
            guard i < b.count else { throw MatroskaFehler.defekt("Lacing bei Byte \(an)") }
            let anzahl = Int(b[i]) + 1
            i += 1
            var groessen: [Int] = []
            switch (flags >> 1) & 3 {
            case 1:   // Xiph
                for _ in 0..<(anzahl - 1) {
                    var g = 0
                    while true {
                        guard i < b.count else { throw MatroskaFehler.defekt("Xiph-Lacing bei Byte \(an)") }
                        g += Int(b[i]); i += 1
                        if b[i - 1] != 255 { break }
                    }
                    groessen.append(g)
                }
            case 3:   // EBML: erste Groesse als vint, dann vorzeichenbehaftete Differenzen
                guard let (erste, el) = EBML.groesse(b, i) else { throw MatroskaFehler.defekt("EBML-Lacing bei Byte \(an)") }
                i += el
                // Groessen hoechstens so gross wie der Block (verfaelschte Laengen, unbekannte Groesse 0xFF..)
                guard erste <= UInt64(b.count) else { throw MatroskaFehler.defekt("EBML-Lacing bei Byte \(an)") }
                var g = Int(erste)
                groessen.append(g)
                for _ in 1..<max(1, anzahl - 1) where anzahl > 2 {
                    guard let (roh, dl) = EBML.groesse(b, i), dl <= 8, roh <= UInt64(Int64.max) else { throw MatroskaFehler.defekt("EBML-Lacing bei Byte \(an)") }
                    i += dl
                    let bias = (Int64(1) << (7 * dl - 1)) - 1
                    let d = Int64(roh) - bias
                    guard abs(d) <= Int64(b.count) else { throw MatroskaFehler.defekt("EBML-Lacing bei Byte \(an)") }
                    g += Int(d)
                    groessen.append(g)
                }
            default:  // fest: gleiche Groessen
                let rest = b.count - i
                guard rest % anzahl == 0 else { throw MatroskaFehler.defekt("Fixed-Lacing bei Byte \(an)") }
                groessen = Array(repeating: rest / anzahl, count: anzahl - 1)
            }
            let summe = groessen.reduce(0, +)
            guard summe >= 0, i + summe <= b.count, groessen.allSatisfy({ $0 >= 0 }) else { throw MatroskaFehler.defekt("Lacing bei Byte \(an)") }
            var teile: [[UInt8]] = []
            for g in groessen { teile.append(Array(b[i..<(i + g)])); i += g }
            teile.append(Array(b[i...]))
            nutzlast = teile
        }
        return MatroskaBlock(spur: spur, zeit: cluster &+ Int64(versatz), schluessel: schluessel ?? (flags & 0x80 != 0),
                             bilder: nutzlast, dauer: nil, position: an)
    }
}

extension EBMLPuffer {
    /// Ganzer Puffer als vorzeichenlose Zahl (Inhalt eines einzeln geladenen Elements).
    func uintGanz() -> UInt64 {
        var v: UInt64 = 0
        for x in b.prefix(8) { v = v << 8 | UInt64(x) }
        return v
    }
}
