/// Alle Bloecke einer Spur (Untertitel), ohne die ganze Datei zu lesen, wo es geht.
///
/// mkvmerge und ffmpeg legen fuer jeden Untertitelblock einen Cue mit `CueRelativePosition` an; dann
/// liest der Kern genau diese Bloecke (je Block eine Kopfzeile des Clusters und der Block). Ohne solche
/// Cues laeuft er ueber alle Cluster und liest dabei nur Kopfzeilen und die ersten Bytes jedes Blocks.
extension Matroska {
    enum CueID2 {
        static let cueRelativePosition: UInt32 = 0xF0, cueDuration: UInt32 = 0xB2
        static let crc32: UInt32 = 0xBF, void: UInt32 = 0xEC
    }

    struct CueOrt { var zeit: Int64; var cluster: UInt64; var relativ: UInt64? }

    /// Alle Cue-Eintraege der Spur, unsortiert, mit Relativposition, wenn angegeben.
    static func cueOrte(_ l: any Bereichsleser, spur: UInt64) async throws -> [CueOrt] {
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
        var r: [CueOrt] = []
        for punkt in try p.kinder() where punkt.id == CueID.cuePoint {
            var zeit: Int64?
            var orte: [(UInt64, UInt64?)] = []
            for e in try p.kinder(punkt.inhalt) {
                if e.id == CueID.cueTime { zeit = Int64(truncatingIfNeeded: p.uint(e)) }
                guard e.id == CueID.cueTrackPositions else { continue }
                var s: UInt64?, c: UInt64?, rel: UInt64?
                for x in try p.kinder(e.inhalt) {
                    if x.id == CueID.cueTrack { s = p.uint(x) }
                    if x.id == CueID.cueClusterPosition { c = p.uint(x) }
                    if x.id == CueID2.cueRelativePosition { rel = p.uint(x) }
                }
                if s == spur, let c, seg.start &+ c < seg.ende { orte.append((seg.start &+ c, rel)) }
            }
            if let zeit { for (c, rel) in orte { r.append(CueOrt(zeit: zeit, cluster: c, relativ: rel)) } }
        }
        return r
    }

    /// Alle Bloecke der Spur in Zeitreihenfolge.
    public static func spurBloecke(_ quelle: any Bereichsleser, spur: UInt64) async throws -> [MatroskaBlock] {
        let l = Zwischenspeicher(quelle, blockgroesse: 16 * 1024, hoechstensBloecke: 64)
        let orte = try await cueOrte(l, spur: spur)
        if !orte.isEmpty, orte.allSatisfy({ $0.relativ != nil }), let r = try await ueberCues(l, orte, spur: spur) { return r }
        return try await lauf(l, spur: spur)
    }

    /// Bloecke an den Relativpositionen der Cues; nil, wenn ein Cue nicht auf einen Block der Spur zeigt.
    static func ueberCues(_ l: any Bereichsleser, _ orte: [CueOrt], spur: UInt64) async throws -> [MatroskaBlock]? {
        var clusterZeit: [UInt64: (daten: UInt64, zeit: Int64)] = [:]
        var gesehen = Set<UInt64>()
        var r: [MatroskaBlock] = []
        var summe = Summe()
        for o in orte {
            guard let rel = o.relativ else { return nil }
            if clusterZeit[o.cluster] == nil {
                guard let h = try await kopfzeile(l, o.cluster), h.id == ID.cluster else { return nil }
                let daten = o.cluster + UInt64(h.kopf)
                // ffmpeg schreibt vor den Timestamp ein CRC-32 (0xBF), andere ein Void (0xEC)
                var an = daten
                var t = try await kopfzeile(l, an)
                var uebersprungen = 0
                while let x = t, x.id == CueID2.crc32 || x.id == CueID2.void, x.groesse < 1 << 16, uebersprungen < 4 {
                    an += UInt64(x.kopf) + x.groesse
                    uebersprungen += 1
                    t = try await kopfzeile(l, an)
                }
                guard let t, t.id == CueID.timestamp else { return nil }
                let b = try await l.lies(an + UInt64(t.kopf)..<an + UInt64(t.kopf) + min(t.groesse, 8))
                clusterZeit[o.cluster] = (daten, Int64(truncatingIfNeeded: EBMLPuffer(b: b).uintGanz()))
            }
            let (daten, zeit) = clusterZeit[o.cluster]!
            // CueRelativePosition ist eine 64-Bit-Zahl aus der Datei: ohne Pruefung lief `daten + rel` ueber
            // (Absturz, Fuzz-Fund Server-Sitzung 28)
            guard rel < l.groesse, daten < l.groesse - rel else { return nil }
            let an = daten + rel
            guard gesehen.insert(an).inserted else { continue }
            guard let e = try await kopfzeile(l, an), let x = try await element(l, e, an, cluster: zeit), x.spur == spur else { return nil }
            try summe.zaehle(x)
            r.append(x)
        }
        return r.sorted { ($0.zeit, $0.position) < ($1.zeit, $1.position) }
    }

    /// Ueber alle Cluster: Kopfzeilen lesen, nur Bloecke der Spur ganz.
    static func lauf(_ l: any Bereichsleser, spur: UInt64) async throws -> [MatroskaBlock] {
        let seg = try await segment(l)
        var r: [MatroskaBlock] = []
        var summe = Summe()
        var pos = seg.start
        while pos < seg.ende, let h = try await kopfzeile(l, pos) {
            guard h.groesse != EBML.unbekannt else { throw MatroskaFehler.defekt("Element ohne Groesse bei Byte \(pos)") }
            let ende = min(seg.ende, pos + UInt64(h.kopf) + h.groesse)
            if h.id == ID.cluster {
                var zeit: Int64 = 0
                var i = pos + UInt64(h.kopf)
                while i < ende, let e = try await kopfzeile(l, i) {
                    guard e.groesse != EBML.unbekannt else { break }
                    let inhalt = i + UInt64(e.kopf)
                    switch e.id {
                    case CueID.timestamp:
                        let b = try await l.lies(inhalt..<inhalt + min(e.groesse, 8))
                        zeit = Int64(truncatingIfNeeded: EBMLPuffer(b: b).uintGanz())
                    case CueID.simpleBlock:
                        let kopf = try await l.lies(ab: inhalt, hoechstens: 8)
                        if let (s, _) = EBML.groesse(kopf, 0), s == spur, let x = try await element(l, e, i, cluster: zeit) { try summe.zaehle(x); r.append(x) }
                    case CueID.blockGroup:
                        // Block steht fast immer zuerst; seine Spur entscheidet, ob die Gruppe geladen wird
                        if let k = try await kopfzeile(l, inhalt), k.id == CueID.block {
                            let kopf = try await l.lies(ab: inhalt + UInt64(k.kopf), hoechstens: 8)
                            guard let (s, _) = EBML.groesse(kopf, 0), s == spur else { break }
                        }
                        if let x = try await element(l, e, i, cluster: zeit), x.spur == spur { try summe.zaehle(x); r.append(x) }
                    default: break
                    }
                    i = inhalt + e.groesse
                }
            }
            pos = ende
        }
        return r.sorted { ($0.zeit, $0.position) < ($1.zeit, $1.position) }
    }

    /// Zaehlt Bloecke und Bytes einer Spur gegen `hoechstensSpur` und `hoechstensBloecke`: Cues koennen auf
    /// ueberlappende Stellen zeigen, ein Block kann so oft gelesen werden, wie es Cues gibt.
    struct Summe {
        var bytes: UInt64 = 0, bloecke = 0
        mutating func zaehle(_ x: MatroskaBlock) throws {
            bytes += x.bilder.reduce(UInt64(0)) { $0 + UInt64($1.count) }
            bloecke += 1
            guard bytes <= hoechstensSpur else { throw MatroskaFehler.zuGross("Spur", bytes) }
            guard bloecke <= hoechstensBloecke else { throw MatroskaFehler.zuGross("Bloecke der Spur", UInt64(bloecke)) }
        }
    }

    /// SimpleBlock oder BlockGroup an `an` als Block (mit BlockDuration).
    static func element(_ l: any Bereichsleser, _ e: Kopfzeile, _ an: UInt64, cluster zeit: Int64) async throws -> MatroskaBlock? {
        let inhalt = an + UInt64(e.kopf)
        switch e.id {
        case CueID.simpleBlock:
            guard e.groesse <= hoechstensElement else { throw MatroskaFehler.zuGross("SimpleBlock", e.groesse) }
            return try block(try await l.lies(inhalt..<inhalt + e.groesse), cluster: zeit, schluessel: nil, an: an)
        case CueID.blockGroup:
            let g = try await lade(l, e, an, "BlockGroup")
            var roh: [UInt8]?, dauer: Int64?, referenz = false
            for k in try g.kinder() {
                if k.id == CueID.block { roh = g.bytes(k) }
                if k.id == CueID.blockDuration { dauer = Int64(truncatingIfNeeded: g.uint(k)) }
                if k.id == CueID.referenceBlock { referenz = true }
            }
            guard let roh, var x = try block(roh, cluster: zeit, schluessel: !referenz, an: an) else { return nil }
            x.dauer = dauer
            return x
        default:
            return nil
        }
    }
}
