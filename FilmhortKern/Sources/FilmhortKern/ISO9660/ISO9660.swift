/// ISO 9660 lesend (ECMA-119), mit Joliet-Namen und Dateien aus mehreren Extents (> 4 GB).
/// Rock Ridge wird noch nicht ausgewertet; ohne Joliet bleiben die ISO-Namen (ohne ";1").
public struct ISO9660: Dateisystem {
    public static let sektor = 2048
    public let leser: any Bereichsleser
    public let bezeichnung: String
    public let wurzel: Abbildeintrag
    public let blockgroesse: UInt64
    public let joliet: Bool
    public var art: Dateisystemart { .iso9660 }

    public static func oeffnen(_ leser: any Bereichsleser) async throws -> ISO9660 {
        var primaer: [UInt8]?
        var jolietDeskriptor: [UInt8]?
        var sektorNr: UInt64 = 16
        while sektorNr < 16 + 64 {
            let pos = sektorNr * UInt64(sektor)
            guard pos + UInt64(sektor) <= leser.groesse else { break }
            let d = try await leser.lies(pos..<(pos + UInt64(sektor)))
            guard d.teil(1, 5) == Array("CD001".utf8) else { break }
            switch d[0] {
            case 1: primaer = primaer ?? d
            case 2 where istJoliet(d): jolietDeskriptor = jolietDeskriptor ?? d
            case 255: sektorNr = .max - 1
            default: break
            }
            sektorNr += 1
        }
        guard let pvd = primaer else { throw AbbildFehler.keinBekanntesDateisystem }
        let d = jolietDeskriptor ?? pvd
        let bs = UInt64(d.le16(128))
        guard bs == 512 || bs == 1024 || bs == 2048 else {
            throw AbbildFehler.defekt("Blockgroesse \(bs)")
        }
        let joliet = jolietDeskriptor != nil
        let name = joliet ? ucs2(d.teil(40, 32)) : ascii(d.teil(40, 32))
        guard let w = satz(d.teil(156, 34), blockgroesse: bs, joliet: joliet) else {
            throw AbbildFehler.defekt("Wurzelverzeichnis")
        }
        return ISO9660(leser: leser, bezeichnung: name, wurzel: w.eintrag, blockgroesse: bs, joliet: joliet)
    }

    public func inhalt(von verzeichnis: Abbildeintrag) async throws -> [Abbildeintrag] {
        guard verzeichnis.istVerzeichnis else { throw AbbildFehler.keinVerzeichnis(verzeichnis.name) }
        // echte Verzeichnisse sind hoechstens einige MB gross; ein verfaelschtes Laengenfeld nicht einlesen
        guard verzeichnis.groesse <= 16 << 20 else { throw AbbildFehler.defekt("Verzeichnis \(verzeichnis.name) mit \(verzeichnis.groesse) Bytes") }
        let daten = try await datei(verzeichnis).lies(0..<verzeichnis.groesse)
        var ergebnis: [Abbildeintrag] = []
        var o = 0
        var offen: Abbildeintrag?   // Datei aus mehreren Extents, noch nicht abgeschlossen
        while o < daten.count {
            let laenge = Int(daten[o])
            if laenge == 0 {
                // Saetze ueberschreiten keine Sektorgrenze: Rest des Sektors ist Fuellung.
                o = (o / Self.sektor + 1) * Self.sektor
                continue
            }
            guard laenge >= 34, o + laenge <= daten.count else { throw AbbildFehler.defekt("Verzeichnissatz bei \(o)") }
            let s = daten.teil(o, laenge)
            o += laenge
            guard let r = Self.satz(s, blockgroesse: blockgroesse, joliet: joliet) else { continue }
            if r.istSelbstOderEltern { continue }
            if var bisher = offen {
                bisher.abschnitte += r.eintrag.abschnitte
                bisher.extents += 1
                bisher.groesse += r.eintrag.groesse
                offen = r.weitereExtents ? bisher : nil
                if !r.weitereExtents { ergebnis.append(bisher) }
            } else if r.weitereExtents {
                offen = r.eintrag
            } else {
                ergebnis.append(r.eintrag)
            }
        }
        if let rest = offen { ergebnis.append(rest) }
        return ergebnis
    }

    struct Satz { var eintrag: Abbildeintrag; var istSelbstOderEltern: Bool; var weitereExtents: Bool }

    static func satz(_ s: [UInt8], blockgroesse: UInt64, joliet: Bool) -> Satz? {
        guard s.count >= 34 else { return nil }
        let extAttr = UInt64(s[1])
        let lage = UInt64(s.le32(2))
        let laenge = UInt64(s.le32(10))
        let flags = s[25]
        let nameLaenge = Int(s[32])
        let rohname = s.teil(33, nameLaenge)
        let selbst = nameLaenge == 1 && (rohname[0] == 0 || rohname[0] == 1)
        var name: String
        if selbst { name = rohname[0] == 0 ? "." : ".." }
        else if joliet { name = ucs2(rohname) }
        else { name = ascii(rohname) }
        if !selbst {
            if let i = name.lastIndex(of: ";") { name = String(name[..<i]) }
            if name.hasSuffix(".") { name.removeLast() }
        }
        let start = (lage + extAttr) * blockgroesse
        let e = Abbildeintrag(name: name, istVerzeichnis: flags & 0x02 != 0, groesse: laenge,
                              abschnitte: laenge == 0 ? [] : [Abschnitt(position: start, laenge: laenge)],
                              intern: lage)
        return Satz(eintrag: e, istSelbstOderEltern: selbst, weitereExtents: flags & 0x80 != 0)
    }

    static func istJoliet(_ d: [UInt8]) -> Bool {
        let esc = d.teil(88, 3)
        return esc == [0x25, 0x2F, 0x40] || esc == [0x25, 0x2F, 0x43] || esc == [0x25, 0x2F, 0x45]
    }

    static func ascii(_ b: [UInt8]) -> String {
        String(decoding: b, as: UTF8.self).trimmingTrailing { $0 == " " || $0 == "\0" }
    }

    static func ucs2(_ b: [UInt8]) -> String {
        var einheiten: [UInt16] = []
        var i = 0
        while i + 1 < b.count { einheiten.append(UInt16(b[i]) << 8 | UInt16(b[i + 1])); i += 2 }
        return String(decoding: einheiten, as: UTF16.self).trimmingTrailing { $0 == " " || $0 == "\0" }
    }
}

extension String {
    func trimmingTrailing(_ weg: (Character) -> Bool) -> String {
        var s = self
        while let l = s.last, weg(l) { s.removeLast() }
        return s
    }
}
