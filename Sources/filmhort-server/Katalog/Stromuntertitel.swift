/// Bilduntertitel aus Programm- und Transportstroemen (Server-Sitzung 27, Auftrag 21 Punkt 2): VobSub aus
/// DVD-Titeln und losen VOBs (PES 0xBD, Unterstrom 0x20...0x3F), PGS aus Blu-ray-Playlists und M2TS
/// (PID 0x1200...). Die Untertitel liegen verstreut im ganzen Strom; der Zerleger bekommt ihn deshalb in
/// Stuecken, behaelt nur angefangene Pakete und gibt fertige SPUs bzw. Display Sets mit ihrer PTS heraus.
///
/// Zeitbasis wie die Kapitel: jeder Abschnitt (DVD-Zelle, Blu-ray-PlayItem, ganze Datei) beginnt bei
/// `startNs`; seine PTS zaehlen ab `ursprung` (Blu-ray: IN der Playlist) oder, wenn der fehlt, ab dem ersten
/// Zeitanker im Abschnitt (DVD: `vobu_s_ptm` des ersten NAV-Pakets, sonst die erste Video-PTS).
enum Stromuntertitel {
    struct Abschnitt: Sendable, Equatable {
        /// Lage im Strom
        var von: UInt64, bis: UInt64
        /// Beginn in ns ab Titelbeginn
        var startNs: Int64
        /// PTS (90 kHz) bei `startNs`; nil: erster Anker im Abschnitt
        var ursprung: Int64? = nil
        /// Blu-ray: nur PTS in `ein..<aus` (90 kHz); spaetere leere Display Sets enden am Abschnittsende
        var ein: Int64? = nil, aus: Int64? = nil
    }

    enum Art: Sendable, Equatable { case ps, ts(paket: Int, start: Int) }

    /// Eine fertige SPU bzw. ein Display Set.
    struct Fund: Sendable, Equatable {
        var spur: Int
        var pts: Int64
        var abschnitt: Int
        var daten: [UInt8]
    }

    static let ptsMaske: Int64 = (1 << 33) - 1

    /// Grenzen des Zerlegers (Server-Sitzung 28): ein PES ohne Laengenangabe sammelt hoechstens 1 MB, ein
    /// Display Set ohne END hoechstens 8 MB (ein Vollbild-Objekt in 1080p hat unter 3 MB). Darueber faellt
    /// das Angefangene weg, statt ueber einen ganzen Film zu wachsen.
    static let hoechstensPES = 1 << 20, hoechstensSatz = 8 << 20

    /// `b - a` in 90 kHz ueber den Ueberlauf der 33-Bit-PTS hinweg.
    static func abstand(_ a: Int64, _ b: Int64) -> Int64 {
        let d = (b - a) & ptsMaske
        return d >= 1 << 32 ? d - (1 << 33) : d
    }

    static func be16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }

    /// 33-Bit-PTS aus fuenf Bytes ab `i` (mit Markerbits).
    static func pts(_ b: [UInt8], _ i: Int) -> Int64? {
        guard i + 5 <= b.count, b[i] & 1 == 1, b[i + 2] & 1 == 1, b[i + 4] & 1 == 1 else { return nil }
        return Int64(b[i] >> 1 & 7) << 30 | Int64(b[i + 1]) << 22 | Int64(b[i + 2] >> 1) << 15 | Int64(b[i + 3]) << 7 | Int64(b[i + 4] >> 1)
    }

    /// PTS aus einem MPEG-2-PES-Kopf (`d[i]` ist der Anfang `00 00 01`), wenn vorhanden.
    static func pesPTS(_ d: [UInt8], _ i: Int, _ ende: Int) -> Int64? {
        guard i + 14 <= ende, d[i + 6] & 0xC0 == 0x80, d[i + 7] & 0x80 != 0 else { return nil }
        return Stromuntertitel.pts(d, i + 9)
    }

    struct Zerleger {
        let art: Art
        /// PS: Unterstroeme 0x20...0x3F; TS: PIDs
        let spuren: Set<Int>
        let abschnitte: [Abschnitt]
        /// Erster Anker je Abschnitt (NAV vor Video)
        private(set) var anker: [Int64?]
        private var navAnker: [Bool]
        private var aktuell = 0
        private var rest: [UInt8] = []
        private var restAb: UInt64 = 0
        private var spu: [Int: (pts: Int64, abschnitt: Int, groesse: Int, daten: [UInt8])] = [:]
        private var pes: [Int: [UInt8]] = [:]
        private var satz: [Int: (pts: Int64, abschnitt: Int, daten: [UInt8])] = [:]
        private var videoPID: Int?

        init(art: Art, spuren: Set<Int>, abschnitte: [Abschnitt]) {
            self.art = art
            self.spuren = spuren
            self.abschnitte = abschnitte
            anker = abschnitte.map(\.ursprung)
            navAnker = abschnitte.map { $0.ursprung != nil }
        }

        /// Index des Abschnitts an `pos` (Positionen kommen aufsteigend); nil zwischen oder hinter den Abschnitten.
        private mutating func abschnitt(_ pos: UInt64) -> Int? {
            while aktuell < abschnitte.count, pos >= abschnitte[aktuell].bis { aktuell += 1 }
            guard aktuell < abschnitte.count, pos >= abschnitte[aktuell].von else { return nil }
            return aktuell
        }

        private mutating func setzeAnker(_ a: Int, _ pts: Int64, nav: Bool) {
            if nav, !navAnker[a] { anker[a] = pts; navAnker[a] = true }
            else if anker[a] == nil { anker[a] = pts }
        }

        /// `b` beginnt bei Strombyte `ab` und schliesst an das letzte Stueck an.
        mutating func futter(_ b: [UInt8], ab: UInt64) -> [Fund] {
            let d: [UInt8]
            let basis: UInt64
            if rest.isEmpty { d = b; basis = ab } else { d = rest + b; basis = restAb }
            var r: [Fund] = []
            let weiter: Int
            switch art {
            case .ps: weiter = ps(d, basis, &r)
            case let .ts(paket, start): weiter = ts(d, basis, paket: paket, start: start, &r)
            }
            rest = weiter < d.count ? Array(d[weiter...]) : []
            restAb = basis + UInt64(weiter)
            return r
        }

        /// Bytes, die der Zerleger zwischen zwei Stuecken haelt (Tests der Grenzen).
        var gepuffert: Int {
            rest.count + spu.values.reduce(0) { $0 + $1.daten.count } + pes.values.reduce(0) { $0 + $1.count }
                + satz.values.reduce(0) { $0 + $1.daten.count }
        }

        /// Am Ende: Display Sets ohne END fallen weg, halbe SPUs auch.
        mutating func ende() -> [Fund] {
            var r: [Fund] = []
            for pid in pes.keys.sorted() { if let d = pes.removeValue(forKey: pid) { pgsPES(pid, d, &r) } }
            return r
        }

        // MARK: Programmstrom

        private mutating func ps(_ d: [UInt8], _ basis: UInt64, _ r: inout [Fund]) -> Int {
            var i = 0
            let n = d.count
            while i + 4 <= n {
                guard d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 else { i += 1; continue }
                let id = d[i + 3]
                if id == 0xBA {
                    guard i + 14 <= n else { break }
                    i += d[i + 4] & 0xC0 == 0x40 ? 14 + Int(d[i + 13] & 7) : 12
                    continue
                }
                if id == 0xB9 { i += 4; continue }
                guard id > 0xB9 else { i += 1; continue }
                guard i + 6 <= n else { break }
                let laenge = 6 + be16(d, i + 4)
                guard i + laenge <= n else { break }
                if let a = abschnitt(basis + UInt64(i)) { psPaket(d, i, i + laenge, id, a, &r) }
                i += laenge
            }
            return min(i, n)
        }

        private mutating func psPaket(_ d: [UInt8], _ i: Int, _ ende: Int, _ id: UInt8, _ a: Int, _ r: inout [Fund]) {
            switch id {
            case 0xBF:
                // NAV: PCI (Unterstrom 0) mit vobu_s_ptm; ffmpeg laesst ihn leer (0), dann zaehlt das Video
                guard i + 6 + 17 <= ende, d[i + 6] == 0 else { return }
                let p = i + 7 + 12
                let pts = Int64(d[p]) << 24 | Int64(d[p + 1]) << 16 | Int64(d[p + 2]) << 8 | Int64(d[p + 3])
                if pts != 0 { setzeAnker(a, pts, nav: true) }
            case 0xE0...0xEF:
                if let pts = pesPTS(d, i, ende) { setzeAnker(a, pts, nav: false) }
            case 0xBD:
                guard i + 9 <= ende, d[i + 6] & 0xC0 == 0x80 else { return }
                let nutz = i + 9 + Int(d[i + 8])
                guard nutz < ende else { return }
                let unter = Int(d[nutz])
                guard spuren.contains(unter) else { return }
                let teil = Array(d[(nutz + 1)..<ende])
                if let pts = pesPTS(d, i, ende) {
                    // Neue SPU; eine unfertige davor faellt weg. Unter 4 Bytes ist keine SPU, sie wuerde
                    // nie fertig und sammelte bis zum Ende des Stroms
                    let groesse = teil.count >= 2 ? Stromuntertitel.be16(teil, 0) : 0
                    spu[unter] = groesse >= 4 ? (pts, a, groesse, teil) : nil
                } else if spu[unter] != nil {
                    spu[unter]!.daten += teil
                }
                if let s = spu[unter], s.groesse >= 4, s.daten.count >= s.groesse {
                    r.append(Fund(spur: unter, pts: s.pts, abschnitt: s.abschnitt, daten: Array(s.daten.prefix(s.groesse))))
                    spu[unter] = nil
                }
            default:
                break
            }
        }

        // MARK: Transportstrom

        private mutating func ts(_ d: [UInt8], _ basis: UInt64, paket: Int, start: Int, _ r: inout [Fund]) -> Int {
            let o = paket == 192 ? 4 : 0
            // Erstes Stueck: ab dem ersten Paket; danach liegt `basis` immer auf einem Paketanfang
            var i = basis == 0 ? start : 0
            while i + paket <= d.count {
                defer { i += paket }
                let p = i + o
                guard d[p] == 0x47 else { continue }
                let pid = Int(d[p + 1] & 0x1F) << 8 | Int(d[p + 2])
                let anfang = d[p + 1] & 0x40 != 0
                let afc = d[p + 3] >> 4 & 3
                guard afc & 1 != 0 else { continue }
                let nutz = p + 4 + (afc & 2 != 0 ? 1 + Int(d[p + 4]) : 0)
                guard nutz < p + 188 else { continue }
                if spuren.contains(pid) {
                    if anfang, let alt = pes.removeValue(forKey: pid) { pgsPES(pid, alt, &r) }
                    guard anfang || pes[pid] != nil else { continue }
                    if anfang, let a = abschnitt(basis + UInt64(i)) {
                        pes[pid] = Array(d[nutz..<(p + 188)])
                        satzAbschnitt[pid] = a
                    } else if !anfang {
                        pes[pid]! += d[nutz..<(p + 188)]
                        if pes[pid]!.count > Stromuntertitel.hoechstensPES { pes[pid] = nil; continue }
                    }
                    // Mit Laengenangabe gleich fertig
                    if let x = pes[pid], x.count >= 6, Stromuntertitel.be16(x, 4) > 0, x.count >= 6 + Stromuntertitel.be16(x, 4) {
                        pes[pid] = nil
                        pgsPES(pid, Array(x.prefix(6 + Stromuntertitel.be16(x, 4))), &r)
                    }
                } else if anfang, videoPID == nil || videoPID == pid, nutz + 14 <= p + 188,
                          d[nutz] == 0, d[nutz + 1] == 0, d[nutz + 2] == 1, (0xE0...0xEF).contains(d[nutz + 3]) {
                    videoPID = pid
                    if let a = abschnitt(basis + UInt64(i)), let pts = pesPTS(d, nutz, p + 188) { setzeAnker(a, pts, nav: false) }
                }
            }
            return min(i, d.count)
        }

        private var satzAbschnitt: [Int: Int] = [:]

        /// PES einer PGS-Spur: Segmente (Typ, Laenge 16 Bit); PCS beginnt ein Display Set, END schliesst es.
        private mutating func pgsPES(_ pid: Int, _ d: [UInt8], _ r: inout [Fund]) {
            guard d.count >= 9, d[0] == 0, d[1] == 0, d[2] == 1, d[6] & 0xC0 == 0x80 else { return }
            let pts = d[7] & 0x80 != 0 && d.count >= 14 ? Stromuntertitel.pts(d, 9) : nil
            var i = 9 + Int(d[8])
            let a = satzAbschnitt[pid] ?? 0
            while i + 3 <= d.count {
                let typ = d[i], laenge = Stromuntertitel.be16(d, i + 1)
                let ende = min(d.count, i + 3 + laenge)
                let seg = d[i..<ende]
                if typ == 0x16 {
                    satz[pid] = (pts ?? satz[pid]?.pts ?? 0, a, Array(seg))
                } else if satz[pid] != nil {
                    satz[pid]!.daten += seg
                    if satz[pid]!.daten.count > Stromuntertitel.hoechstensSatz { satz[pid] = nil }
                }
                if typ == 0x80, let s = satz.removeValue(forKey: pid) {
                    r.append(Fund(spur: pid, pts: s.pts, abschnitt: s.abschnitt, daten: s.daten))
                }
                i = ende
            }
        }
    }

    // MARK: Zeiten

    /// Ein Eintrag mit Titelzeit; nil, wenn er ausserhalb seines Abschnitts liegt.
    static func zeit(_ f: Fund, _ abschnitte: [Abschnitt], anker: [Int64?], ersatz: Int64?) -> Int64? {
        let a = abschnitte[f.abschnitt]
        guard let u = anker[f.abschnitt] ?? ersatz else { return nil }
        var d = abstand(u, f.pts)
        if let ein = a.ein, abstand(ein, f.pts) < 0 { return nil }
        if let aus = a.aus, abstand(aus, f.pts) >= 0 {
            // Nach OUT nur Saetze, die das Bild leeren: sie enden die Anzeige am Abschnittsende
            guard PGSLeer.istLeer(f.daten) else { return nil }
            d = abstand(u, aus)
        }
        return a.startNs + d * 100_000 / 9
    }
}

enum PGSLeer {
    /// Display Set, dessen PCS keine Objekte zeigt (leert das Bild).
    static func istLeer(_ d: [UInt8]) -> Bool {
        guard d.count >= 3 + 11, d[0] == 0x16 else { return false }
        return d[3 + 10] == 0
    }
}
