/// Der Strom eines Titels in einem Abbild als eine fortlaufende Datei: bei Blu-ray die Clips der
/// PlayItems einer Playlist hintereinander (je von IN bis OUT, Grenzen aus der EP-Map der CLPI), bei
/// DVD die Zellen der Programmkette eines Titels in den VOBs des Titelsatzes. Ergebnis ist eine
/// Karte von Abschnitten im Abbild (wie `Abbildeintrag.abschnitte`), die ein Server per Range
/// ausliefern kann, ohne etwas umzupacken.
///
/// Winkel (Server-Sitzung 28): immer der erste. Blu-ray: der Clip des PlayItems selbst (die weiteren
/// Winkel sind eigene Clips). DVD: von einem Winkelblock nur die erste Zelle; ihre Bytes liegen
/// verschachtelt (ILVU) zwischen denen der anderen Winkel, die Kette der ILVUs steht in der DSI der
/// NAV-Pakete (SML_PBI: Ende dieser ILVU, Beginn der naechsten desselben Winkels). Ebenso verschachtelte
/// Zellen ohne Winkel (nahtlose Verzweigung).
public struct Titelstrom: Sendable, Equatable {
    public enum Art: String, Sendable { case m2ts, mpegPs = "mpeg_ps" }

    /// Ein Stueck des Stroms: ein PlayItem bzw. eine Zelle.
    public struct Teil: Sendable, Equatable {
        /// Lage im zusammengesetzten Strom.
        public var von: UInt64
        public var laenge: UInt64
        /// Blu-ray: Clip, IN und OUT (45 kHz); DVD: leer und 0.
        public var clip: String
        public var inZeit: Int
        public var outZeit: Int
        /// Lage im Clip bzw. im Titelsatz (Byte), wo das Stueck beginnt.
        public var imClip: UInt64
        /// Die Bereiche im Clip bzw. Titelsatz (Byte), in Stromreihenfolge; bei verschachtelten DVD-Zellen
        /// je ILVU einer, sonst `imClip..<imClip+laenge`.
        public var bereiche: [Range<UInt64>]

        public init(von: UInt64, laenge: UInt64, clip: String, inZeit: Int, outZeit: Int, imClip: UInt64, bereiche: [Range<UInt64>]? = nil) {
            self.von = von; self.laenge = laenge; self.clip = clip; self.inZeit = inZeit; self.outZeit = outZeit
            self.imClip = imClip
            self.bereiche = bereiche ?? [imClip..<imClip + laenge]
        }

        /// Byte `b` des Clips bzw. Titelsatzes im zusammengesetzten Strom; nil, wenn es nicht zum Teil gehoert.
        public func lage(_ b: UInt64) -> UInt64? {
            var p = von
            for r in bereiche {
                if r.contains(b) { return p + (b - r.lowerBound) }
                p += UInt64(r.count)
            }
            return nil
        }
    }

    public var art: Art
    public var abschnitte: [Abschnitt]
    public var teile: [Teil]
    public var groesse: UInt64 { abschnitte.reduce(0) { $0 + $1.laenge } }

    public enum Fehler: Error, Equatable, CustomStringConvertible {
        case unbekannt(String), nichtMoeglich(Grund)
        public var description: String {
            switch self {
            case let .unbekannt(w): "\(w) gibt es nicht"
            case let .nichtMoeglich(g): "kein Titelstrom: \(g.text)"
            }
        }
    }

    /// Warum es keinen Titelstrom gibt; `rawValue` ist stabil (Meldungscode `titelstrom_<rawValue>`).
    public enum Grund: String, Sendable, CaseIterable {
        case playlistLeer = "playlist_leer", winkel, verschachtelt, ohneZellen = "ohne_zellen"
        public var text: String {
            switch self {
            case .playlistLeer: "Playlist ohne PlayItems"
            case .winkel: "Playlist mit Winkeln"
            case .verschachtelt: "verschachtelte Zellen (Winkel oder nahtlose Verzweigung)"
            case .ohneZellen: "Titel ohne Zellen"
            }
        }
    }

    // MARK: Blu-ray

    /// Byte-Bereich eines PlayItems im Clip: ab dem letzten Einstieg (EP) der Videospur bis IN, bis vor
    /// den ersten Einstieg ab OUT; ohne EP-Map der ganze Clip. Ist es der erste Einstieg, ab Byte 0
    /// (davor stehen PAT und PMT).
    public static func bereich(_ i: BlurayPlayItem, _ c: BlurayClipInfo?, clipGroesse: UInt64) -> Range<UInt64> {
        guard let c, let video = c.streams.first(where: { $0.kind == .video })?.pid ?? c.entryPoints.keys.min(),
              let eps = c.entryPoints[video], !eps.isEmpty else { return 0..<clipGroesse }
        let ein = Int64(i.inTime) * 2, aus = Int64(i.outTime) * 2
        let erster = eps.lastIndex { $0.pts <= ein } ?? 0
        let start = erster == 0 ? 0 : eps[erster].spn
        let ende = eps.first { $0.pts >= aus }.map { $0.spn * 192 }.map(UInt64.init) ?? clipGroesse
        let von = min(UInt64(start) * 192, clipGroesse)
        return von..<max(von, min(ende, clipGroesse))
    }

    /// `winkel` ab 1: `clip` ist Winkel 1, die weiteren Winkel sind eigene Clips mit denselben Zeiten;
    /// PlayItems mit weniger Winkeln spielen ihren eigenen Clip.
    public static func bluray(_ dateien: AbbildDateien, _ disc: BlurayDisc, playlist: BlurayPlaylist, winkel: Int = 1) async throws -> Titelstrom {
        guard !playlist.items.isEmpty else { throw Fehler.nichtMoeglich(.playlistLeer) }
        var abschnitte: [Abschnitt] = [], teile: [Teil] = []
        var pos: UInt64 = 0
        for i in playlist.items {
            let clip = i.clip(winkel: winkel)
            let pfad = disc.path("STREAM/\(clip).m2ts")
            guard let e = dateien.eintrag(pfad) else { throw Fehler.unbekannt(pfad) }
            let c = try await disc.clipInfo(clip)
            let b = bereich(i, c, clipGroesse: e.groesse)
            abschnitte += Self.teil(e.abschnitte, b)
            teile.append(Teil(von: pos, laenge: UInt64(b.count), clip: clip, inZeit: i.inTime, outZeit: i.outTime, imClip: b.lowerBound))
            pos += UInt64(b.count)
        }
        return Titelstrom(art: .m2ts, abschnitte: zusammenfassen(abschnitte), teile: teile)
    }

    // MARK: DVD

    /// Die Zellen der ersten Programmkette des Titels in `VTS_nn_1.VOB` bis `_9`; aus einem Winkelblock die
    /// Zelle des Winkels `winkel` (ab 1; die k-te Zelle des Blocks).
    public static func dvd(_ dateien: AbbildDateien, _ disc: DVDDisc, titel: DVDTitel, winkel: Int = 1) async throws -> Titelstrom {
        guard let satz = disc.titelsaetze[titel.titelsatz], let kette = titel.ketten.first.flatMap({ satz.ketten[$0] }) else {
            throw Fehler.unbekannt("Programmkette von \(titel.name)")
        }
        // Die VOBs des Titelsatzes hintereinander; Sektor 0 ist der Anfang von VTS_nn_1.VOB
        let nn = titel.titelsatz < 10 ? "0\(titel.titelsatz)" : "\(titel.titelsatz)"
        var vobs: [Abschnitt] = []
        for k in 1...9 {
            guard let e = ["VIDEO_TS/", ""].lazy.compactMap({ dateien.eintrag("\($0)VTS_\(nn)_\(k).VOB") }).first else { break }
            vobs += e.abschnitte
        }
        guard !vobs.isEmpty else { throw Fehler.unbekannt("VTS_\(nn)_1.VOB") }
        let gesamt = vobs.reduce(0) { $0 + $1.laenge }
        let titelsatz = dateien.dateisystem.datei(Abbildeintrag(name: "VTS_\(nn)", istVerzeichnis: false, groesse: gesamt, abschnitte: vobs))
        var abschnitte: [Abschnitt] = [], teile: [Teil] = []
        var pos: UInt64 = 0
        for z in Self.zellen(kette.zellen, winkel: winkel) {
            let von = UInt64(z.ersterSektor) * 2048, bis = min(gesamt, (UInt64(z.letzterSektor) + 1) * 2048)
            guard bis > von else { continue }
            let bereiche = z.verschachtelt ? try await ilvus(titelsatz, von: von, bis: bis) : [von..<bis]
            let laenge = bereiche.reduce(UInt64(0)) { $0 + UInt64($1.count) }
            for b in bereiche { abschnitte += Self.teil(vobs, b) }
            teile.append(Teil(von: pos, laenge: laenge, clip: "", inZeit: 0, outZeit: 0, imClip: von, bereiche: bereiche))
            pos += laenge
        }
        guard !teile.isEmpty else { throw Fehler.nichtMoeglich(.ohneZellen) }
        return Titelstrom(art: .mpegPs, abschnitte: zusammenfassen(abschnitte), teile: teile)
    }

    /// Die Zellen eines Winkels (ab 1): ausserhalb von Winkelbloecken alle, aus einem Block die k-te.
    public static func zellen(_ zellen: [DVDZelle], winkel: Int) -> [DVDZelle] {
        var imBlock = 0
        return zellen.filter { z in
            guard z.winkelblock else { return true }
            imBlock = z.block == .erste ? 1 : imBlock + 1
            return imBlock == winkel
        }
    }

    /// Die ILVUs eines Winkels in `von..<bis` (Bytes des Titelsatzes), in Wiedergabereihenfolge. Je ILVU
    /// liest der Kern das NAV-Paket an ihrem Anfang: DSI (PES 0xBF, Unterstrom 1), darin SML_PBI ab Byte 32
    /// mit Kategorie (Bit 14: ILVU, Bit 12: Ende der Einheit), ILVU_EA (letzter Sektor der ILVU) und
    /// NXT_ILVU_SA (naechste ILVU desselben Winkels, 0x7FFFFFFF am Ende), beides relativ zum NAV-Paket.
    /// Steht NXT_ILVU_SA erst in der letzten VOBU der ILVU, geht er ueber VOBU_EA dorthin.
    static func ilvus(_ l: any Bereichsleser, von: UInt64, bis: UInt64) async throws -> [Range<UInt64>] {
        struct DSI { var vobuEnde: UInt64; var kategorie: Int; var ilvuEnde: UInt64; var naechste: UInt32 }
        func dsi(_ sektor: UInt64) async throws -> DSI {
            let a = sektor * 2048
            guard a + 2048 <= bis else { throw Fehler.nichtMoeglich(.verschachtelt) }
            let d = try await l.lies(a..<a + 2048)
            // Pack-Kopf, dann PES-Pakete bis zur DSI (0xBF mit Unterstrom 1)
            guard d.count == 2048, d[0] == 0, d[1] == 0, d[2] == 1, d[3] == 0xBA else { throw Fehler.nichtMoeglich(.verschachtelt) }
            var i = 14 + Int(d[13] & 7)
            while i + 7 <= d.count, d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 {
                let n = Int(d[i + 4]) << 8 | Int(d[i + 5])
                if d[i + 3] == 0xBF, d[i + 6] == 1, i + 7 + 46 <= d.count {
                    let o = i + 7
                    func be32(_ k: Int) -> UInt32 { UInt32(d[o + k]) << 24 | UInt32(d[o + k + 1]) << 16 | UInt32(d[o + k + 2]) << 8 | UInt32(d[o + k + 3]) }
                    return DSI(vobuEnde: UInt64(be32(8)), kategorie: Int(d[o + 32]) << 8 | Int(d[o + 33]),
                               ilvuEnde: UInt64(be32(34)), naechste: be32(38))
                }
                i += 6 + n
            }
            throw Fehler.nichtMoeglich(.verschachtelt)
        }
        // abgeschnittenes VOB: nur ganze Sektoren (bis / 2048 - 1 liefe sonst unter null, Fuzz-Fund)
        guard bis / 2048 > von / 2048 else { throw Fehler.nichtMoeglich(.verschachtelt) }
        let erster = von / 2048, letzter = bis / 2048 - 1
        var r: [Range<UInt64>] = []
        var s = erster
        var lesungen = 0
        while s <= letzter {
            let d = try await dsi(s)
            lesungen += 1
            guard d.kategorie & 0x4000 != 0, d.ilvuEnde > 0, s + d.ilvuEnde <= letzter else { throw Fehler.nichtMoeglich(.verschachtelt) }
            let ende = s + d.ilvuEnde
            r.append(s * 2048..<(ende + 1) * 2048)
            // NXT_ILVU_SA aus dieser VOBU oder, wenn leer, aus der letzten der ILVU
            var naechste = d.naechste, v = s, k = d
            while naechste == 0, k.kategorie & 0x1000 == 0, v + k.vobuEnde < ende, lesungen < 1_000_000 {
                v += k.vobuEnde + 1
                k = try await dsi(v)
                lesungen += 1
                naechste = k.naechste
            }
            guard naechste != 0, naechste != 0x7FFF_FFFF else { break }
            let n = v + UInt64(naechste & 0x3FFF_FFFF)
            guard n > ende, n <= letzter else { break }
            s = n
        }
        guard !r.isEmpty else { throw Fehler.nichtMoeglich(.verschachtelt) }
        return r
    }

    // MARK: Karten

    /// Der Teil `bereich` einer Datei, deren Bytes in `karte` liegen.
    public static func teil(_ karte: [Abschnitt], _ bereich: Range<UInt64>) -> [Abschnitt] {
        var r: [Abschnitt] = []
        var p: UInt64 = 0
        for a in karte {
            let ende = p + a.laenge
            if ende > bereich.lowerBound, p < bereich.upperBound {
                let von = max(p, bereich.lowerBound), bis = min(ende, bereich.upperBound)
                r.append(Abschnitt(position: a.position.map { $0 + (von - p) }, laenge: bis - von))
            }
            p = ende
            if p >= bereich.upperBound { break }
        }
        return r
    }

    /// Aneinanderliegende Abschnitte zusammenlegen.
    static func zusammenfassen(_ a: [Abschnitt]) -> [Abschnitt] {
        var r: [Abschnitt] = []
        for x in a where x.laenge > 0 {
            if let l = r.last, let lp = l.position, let xp = x.position, lp + l.laenge == xp {
                r[r.count - 1].laenge += x.laenge
            } else if let l = r.last, l.position == nil, x.position == nil {
                r[r.count - 1].laenge += x.laenge
            } else {
                r.append(x)
            }
        }
        return r
    }

    /// Leser ueber den zusammengesetzten Strom (fuer Remux und Tests).
    public func leser(_ abbild: any Bereichsleser) -> any Bereichsleser {
        DateiImAbbild(leser: abbild, eintrag: Abbildeintrag(name: "titel", istVerzeichnis: false, groesse: groesse, abschnitte: abschnitte))
    }
}

extension AbbildDateien {
    /// Eintrag einer Datei (ohne Beachtung der Gross-/Kleinschreibung), nil wenn es sie nicht gibt.
    public func eintrag(_ pfad: String) -> Abbildeintrag? { dateien[Self.schluessel(pfad)] }
}
