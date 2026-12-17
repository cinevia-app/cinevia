/// UDF lesend nach ECMA-167 und OSTA UDF bis 2.60, gebaut fuer Blu-ray und UHD (UDF 2.50):
/// Anchor, Volume Descriptor Sequence, Logical Volume mit Typ-1-, Metadata- und Sparable-Partition,
/// File Set, (Extended) File Entries, Verzeichnisse und Dateien ueber beliebig viele Extents samt
/// Allocation Extent Descriptors, eingebettete Daten.
///
/// Nicht unterstuetzt: Virtual Partition (VAT, beschriebene CD-R/DVD-R ohne Abschluss), Auswerten
/// der Sparing-Tabelle (bei gepressten und kopierten Discs ohne Bedeutung), Streams und Extended Attributes.
public struct UDF: Dateisystem {
    public let leser: any Bereichsleser
    public let bezeichnung: String
    public let wurzel: Abbildeintrag
    /// Logische Blockgroesse (bei optischen Medien 2048).
    public let blockgroesse: UInt64
    /// Hoechste UDF-Revision laut Domain Identifier, z. B. 0x0250.
    public let revision: UInt16
    /// Partitionsabbildungen in der Reihenfolge des Logical Volume Descriptors.
    let abbildungen: [Abbildung]
    let strikt: Bool
    public var art: Dateisystemart { .udf }

    /// Partitionsabbildung (Partition Map, ECMA-167 3/10.7, UDF 2.2.8-2.2.10).
    enum Abbildung: Sendable {
        /// Logischer Block n liegt im Abbild bei (start + n) * blockgroesse.
        case physisch(start: UInt64, laenge: UInt64)
        /// Bloecke liegen in der Metadatendatei; deren Abschnitte zeigen ins Abbild.
        case metadaten(abschnitte: [Abschnitt])
    }

    public var beschreibung: String {
        let r = String(revision, radix: 16)
        let teile = abbildungen.map { a -> String in
            switch a {
            case let .physisch(s, l): "physisch(\(s)+\(l))"
            case let .metadaten(ab): "metadaten(\(ab.count) Abschnitte)"
            }
        }
        return "UDF \(r.prefix(r.count - 2)).\(r.suffix(2)), Block \(blockgroesse), Partitionen: \(teile.joined(separator: ", "))"
    }

    // MARK: Oeffnen

    public static func oeffnen(_ leser: any Bereichsleser, strikt: Bool = false) async throws -> UDF {
        let (sektor, anker) = try await sucheAnker(leser)
        let hauptVDS = Abschnitt(position: UInt64(anker.le32(20)) * sektor, laenge: UInt64(anker.le32(16)))
        let reserveVDS = Abschnitt(position: UInt64(anker.le32(28)) * sektor, laenge: UInt64(anker.le32(24)))
        let vds: Volumendeskriptoren
        do {
            vds = try await lesenVDS(leser, hauptVDS, sektor: sektor, strikt: strikt)
        } catch {
            vds = try await lesenVDS(leser, reserveVDS, sektor: sektor, strikt: strikt)
        }
        guard let lvd = vds.logischesVolumen else { throw AbbildFehler.defekt("kein Logical Volume Descriptor") }
        let bs = UInt64(lvd.le32(212))
        guard bs >= 512, bs.nonzeroBitCount == 1 else { throw AbbildFehler.defekt("Blockgroesse \(bs)") }
        let domaene = lvd.teil(216 + 1, 23)
        guard domaene.starts(with: Array("*OSTA UDF Compliant".utf8)) else {
            throw AbbildFehler.nichtUnterstuetzt("Domaene \(String(decoding: domaene, as: UTF8.self))")
        }
        let revision = lvd.le16(216 + 24)

        // Partitionsabbildungen: erst die physischen, dann die Metadaten (die auf physische verweisen).
        let anzahl = Int(lvd.le32(268))
        let tabellenLaenge = Int(lvd.le32(264))
        var o = 440
        var roh: [(typ: UInt8, daten: [UInt8])] = []
        for _ in 0..<anzahl {
            guard o + 2 <= 440 + tabellenLaenge else { throw AbbildFehler.defekt("Partitionstabelle") }
            let typ = lvd.u8(o), laenge = Int(lvd.u8(o + 1))
            guard laenge >= 6 else { throw AbbildFehler.defekt("Partitionsabbildung Laenge \(laenge)") }
            roh.append((typ, lvd.teil(o, laenge)))
            o += laenge
        }
        func physisch(_ nummer: UInt16) throws -> Abbildung {
            guard let pd = vds.partitionen[nummer] else { throw AbbildFehler.defekt("Partition \(nummer) fehlt") }
            return .physisch(start: UInt64(pd.le32(188)), laenge: UInt64(pd.le32(192)))
        }
        var abbildungen: [Abbildung] = []
        var metadatenOffen: [(index: Int, physischerIndex: Int, datei: UInt32, spiegel: UInt32)] = []
        for (i, m) in roh.enumerated() {
            switch m.typ {
            case 1:
                abbildungen.append(try physisch(m.daten.le16(4)))
            case 2:
                let kennung = String(decoding: m.daten.teil(5, 23), as: UTF8.self)
                    .trimmingTrailing { $0 == "\0" || $0 == " " }
                let nummer = m.daten.le16(38)
                if kennung == "*UDF Metadata Partition" {
                    // Platzhalter, bis die physische Partition bekannt ist.
                    abbildungen.append(.physisch(start: 0, laenge: 0))
                    let physIndex = roh.firstIndex { $0.typ == 1 && $0.daten.le16(4) == nummer }
                    guard let p = physIndex else { throw AbbildFehler.defekt("Metadaten ohne Partition \(nummer)") }
                    metadatenOffen.append((i, p, m.daten.le32(40), m.daten.le32(44)))
                } else if kennung == "*UDF Sparable Partition" {
                    abbildungen.append(try physisch(nummer))
                } else {
                    throw AbbildFehler.nichtUnterstuetzt("Partitionsart \(kennung)")
                }
            default:
                throw AbbildFehler.nichtUnterstuetzt("Partitionsabbildung Typ \(m.typ)")
            }
        }

        var udf = UDF(leser: leser, bezeichnung: dstring(lvd.teil(84, 128)),
                      wurzel: Abbildeintrag(name: "", istVerzeichnis: true, groesse: 0, abschnitte: []),
                      blockgroesse: bs, revision: revision, abbildungen: abbildungen, strikt: strikt)

        for m in metadatenOffen {
            var abschnitte: [Abschnitt]?
            var letzterFehler: Error?
            for block in [m.datei, m.spiegel] where block != 0xFFFF_FFFF {
                do {
                    let e = try await udf.eintrag(an: Adresse(block: block, partition: UInt16(m.physischerIndex)), name: "")
                    abschnitte = e.abschnitte
                    break
                } catch { letzterFehler = error }
            }
            guard let a = abschnitte else { throw letzterFehler ?? AbbildFehler.defekt("Metadatendatei") }
            var neu = udf.abbildungen
            neu[m.index] = .metadaten(abschnitte: a)
            udf = UDF(leser: leser, bezeichnung: udf.bezeichnung, wurzel: udf.wurzel, blockgroesse: bs,
                      revision: revision, abbildungen: neu, strikt: strikt)
        }

        // File Set Descriptor -> Wurzelverzeichnis.
        let fsdOrt = Adresse(lvd, 248 + 4)
        let fsd = try await udf.liesBlock(fsdOrt)
        _ = try Tag.lesen(fsd, erwartet: .fileSet, lage: strikt ? fsdOrt.block : nil)
        var wurzel = try await udf.eintrag(an: Adresse(fsd, 400 + 4), name: "")
        guard wurzel.istVerzeichnis else { throw AbbildFehler.defekt("Wurzel ist kein Verzeichnis") }
        wurzel.name = "/"
        return UDF(leser: leser, bezeichnung: udf.bezeichnung, wurzel: wurzel, blockgroesse: bs,
                   revision: revision, abbildungen: udf.abbildungen, strikt: strikt)
    }

    /// Anchor Volume Descriptor Pointer bei Sektor 256, 512, N-256 oder N-1 (ECMA-167 3/8.4.2.1),
    /// fuer Sektorgroessen 2048, 4096, 512.
    static func sucheAnker(_ leser: any Bereichsleser) async throws -> (UInt64, [UInt8]) {
        for sektor: UInt64 in [2048, 4096, 512] {
            let n = leser.groesse / sektor
            for nr in [256, 512, n &- 256, n &- 1] where nr < n && nr >= 256 {
                let d = try await leser.lies((nr * sektor)..<(nr * sektor + 512))
                if let t = try? Tag.lesen(d, erwartet: .anchor), t.lage == UInt32(truncatingIfNeeded: nr) {
                    return (sektor, d)
                }
            }
        }
        throw AbbildFehler.keinBekanntesDateisystem
    }

    struct Volumendeskriptoren {
        var logischesVolumen: [UInt8]?
        var lvdFolge: UInt32 = 0
        var partitionen: [UInt16: [UInt8]] = [:]
        var partitionFolge: [UInt16: UInt32] = [:]
    }

    /// Volume Descriptor Sequence; je Art gilt der Deskriptor mit der hoechsten Folgenummer.
    static func lesenVDS(_ leser: any Bereichsleser, _ bereich: Abschnitt, sektor: UInt64, strikt: Bool) async throws -> Volumendeskriptoren {
        var v = Volumendeskriptoren()
        var pos = bereich.position!
        var ende = pos + bereich.laenge
        var schritte = 0
        while pos + sektor <= ende, pos + sektor <= leser.groesse, schritte < 4096 {
            schritte += 1
            let d = try await leser.lies(pos..<(pos + sektor))
            let t = try Tag.lesen(d, lage: strikt ? UInt32(pos / sektor) : nil)
            switch Kennung(rawValue: t.kennung) {
            case .terminating?:
                return v
            case .volumePointer?:
                pos = UInt64(d.le32(24)) * sektor
                ende = pos + UInt64(d.le32(20))
                continue
            case .logicalVolume?:
                let folge = d.le32(16)
                if v.logischesVolumen == nil || folge >= v.lvdFolge { v.logischesVolumen = d; v.lvdFolge = folge }
            case .partition?:
                let folge = d.le32(16), nummer = d.le16(22)
                let inhalt = String(decoding: d.teil(25, 6), as: UTF8.self)
                if inhalt == "+NSR02" || inhalt == "+NSR03", folge >= v.partitionFolge[nummer] ?? 0 {
                    v.partitionen[nummer] = d; v.partitionFolge[nummer] = folge
                }
            default:
                break
            }
            pos += sektor
        }
        if v.logischesVolumen == nil { throw AbbildFehler.defekt("Volume Descriptor Sequence ohne Abschluss") }
        return v
    }

    // MARK: Adressen

    /// Bildet `laenge` Bytes ab logischem Block `adresse` auf Abschnitte im Abbild ab.
    func abbilden(_ adresse: Adresse, laenge: UInt64) throws -> [Abschnitt] {
        guard Int(adresse.partition) < abbildungen.count else {
            throw AbbildFehler.defekt("Partitionsverweis \(adresse.partition)")
        }
        switch abbildungen[Int(adresse.partition)] {
        case let .physisch(start, groesse):
            if strikt, groesse > 0, UInt64(adresse.block) + (laenge + blockgroesse - 1) / blockgroesse > groesse {
                throw AbbildFehler.defekt("Block \(adresse.block) ausserhalb der Partition")
            }
            return [Abschnitt(position: (start + UInt64(adresse.block)) * blockgroesse, laenge: laenge)]
        case let .metadaten(abschnitte):
            var ergebnis: [Abschnitt] = []
            var gesucht = UInt64(adresse.block) * blockgroesse
            var rest = laenge
            var dateiPos: UInt64 = 0
            for a in abschnitte where rest > 0 {
                let aEnde = dateiPos + a.laenge
                defer { dateiPos = aEnde }
                guard gesucht < aEnde else { continue }
                let n = min(rest, aEnde - gesucht)
                ergebnis.append(Abschnitt(position: a.position.map { $0 + gesucht - dateiPos }, laenge: n))
                gesucht += n
                rest -= n
            }
            if rest > 0 { throw AbbildFehler.defekt("Block \(adresse.block) ausserhalb der Metadatendatei") }
            return ergebnis
        }
    }

    func liesBlock(_ adresse: Adresse) async throws -> [UInt8] {
        try await liesBytes(abbilden(adresse, laenge: blockgroesse))
    }

    func liesBytes(_ abschnitte: [Abschnitt]) async throws -> [UInt8] {
        var d: [UInt8] = []
        for a in abschnitte {
            guard let p = a.position else { d += [UInt8](repeating: 0, count: Int(a.laenge)); continue }
            let ende = min(p + a.laenge, leser.groesse)
            guard p < ende else { throw AbbildFehler.defekt("Abschnitt hinter dem Abbildende") }
            d += try await leser.lies(p..<ende)
        }
        return d
    }

    // MARK: File Entries

    /// Liest (Extended) File Entry an `adresse` und loest die Zuteilungen in Abschnitte auf.
    func eintrag(an adresse: Adresse, name: String, tiefe: Int = 0) async throws -> Abbildeintrag {
        guard tiefe < 16 else { throw AbbildFehler.defekt("zu viele Indirect Entries") }
        let fe = try await liesBlock(adresse)
        let tag = try Tag.lesen(fe, lage: strikt ? adresse.block : nil)
        let kopf: Int, laengeEA: Int, laengeAD: Int
        switch Kennung(rawValue: tag.kennung) {
        case .fileEntry?:
            kopf = 176; laengeEA = Int(fe.le32(168)); laengeAD = Int(fe.le32(172))
        case .extendedFileEntry?:
            kopf = 216; laengeEA = Int(fe.le32(208)); laengeAD = Int(fe.le32(212))
        case .indirectEntry?:
            return try await eintrag(an: Adresse(fe, 36 + 4), name: name, tiefe: tiefe + 1)
        default:
            throw AbbildFehler.defekt("kein File Entry bei Block \(adresse.block) (Kennung \(tag.kennung))")
        }
        let dateityp = fe.u8(16 + 11)
        let adArt = Int(fe.le16(16 + 18) & 0x7)
        let groesse = fe.le64(56)
        let adStart = kopf + laengeEA
        guard adStart + laengeAD <= fe.count else { throw AbbildFehler.defekt("Allocation Descriptors zu lang") }

        var abschnitte: [Abschnitt]
        var extents = 1
        if adArt == 3 {
            // Daten stehen im File Entry selbst.
            let feOrt = try abbilden(adresse, laenge: blockgroesse)
            guard feOrt.count == 1, let p = feOrt[0].position else { throw AbbildFehler.defekt("eingebettete Daten") }
            abschnitte = [Abschnitt(position: p + UInt64(adStart), laenge: min(groesse, UInt64(laengeAD)))]
        } else {
            let zuteilungen = try await lesenZuteilungen(fe.teil(adStart, laengeAD), art: adArt, partition: adresse.partition)
            extents = zuteilungen.count
            abschnitte = []
            var rest = groesse
            for z in zuteilungen where rest > 0 {
                let n = min(rest, z.laenge)
                if z.art == 0 {
                    abschnitte += try abbilden(z.adresse, laenge: n)
                } else {
                    abschnitte.append(Abschnitt(position: nil, laenge: n))
                }
                rest -= n
            }
            if rest > 0 {
                if strikt { throw AbbildFehler.defekt("Extents kuerzer als die Datei (\(name))") }
                abschnitte.append(Abschnitt(position: nil, laenge: rest))
            }
        }
        return Abbildeintrag(name: name, istVerzeichnis: dateityp == 4, groesse: groesse,
                             abschnitte: zusammenfassen(abschnitte), extents: extents, intern: adresse.intern)
    }

    /// Liest short_ad (0), long_ad (1) oder ext_ad (2) und folgt Allocation Extent Descriptors.
    func lesenZuteilungen(_ d: [UInt8], art: Int, partition: UInt16, tiefe: Int = 0) async throws -> [Zuteilung] {
        guard tiefe < 1024 else { throw AbbildFehler.defekt("Kette der Allocation Extents zu lang") }
        let groesse: Int
        switch art {
        case 0: groesse = 8
        case 1: groesse = 16
        case 2: groesse = 20
        default: throw AbbildFehler.nichtUnterstuetzt("Zuteilungsart \(art)")
        }
        var ergebnis: [Zuteilung] = []
        var o = 0
        while o + groesse <= d.count {
            let roh = d.le32(o)
            let laenge = UInt64(roh & 0x3FFF_FFFF), zArt = UInt8(roh >> 30)
            if laenge == 0 { break }
            let adresse: Adresse = switch art {
            case 0: Adresse(block: d.le32(o + 4), partition: partition)
            case 1: Adresse(d, o + 4)
            default: Adresse(d, o + 12)
            }
            o += groesse
            if zArt == 3 {
                let aed = try await liesBytes(abbilden(adresse, laenge: min(laenge, blockgroesse)))
                _ = try Tag.lesen(aed, erwartet: .allocationExtent, lage: strikt ? adresse.block : nil)
                let n = Int(aed.le32(20))
                ergebnis += try await lesenZuteilungen(aed.teil(24, n), art: art, partition: adresse.partition, tiefe: tiefe + 1)
                break  // nach der Fortsetzung folgt in diesem Bereich nichts mehr
            }
            ergebnis.append(Zuteilung(art: zArt, laenge: laenge, adresse: adresse))
        }
        return ergebnis
    }

    // MARK: Verzeichnisse

    public func inhalt(von verzeichnis: Abbildeintrag) async throws -> [Abbildeintrag] {
        guard verzeichnis.istVerzeichnis else { throw AbbildFehler.keinVerzeichnis(verzeichnis.name) }
        // Das Verzeichnis als zusammenhaengender Bytestrom: File Identifier Descriptors duerfen
        // ueber Extent-Grenzen reichen (fragmentierte Verzeichnisse).
        let d = try await datei(verzeichnis).lies(0..<verzeichnis.groesse)
        var ergebnis: [Abbildeintrag] = []
        var o = 0
        while o + 38 <= d.count {
            let laengeIU = Int(d.le16(o + 36)), laengeFI = Int(d.u8(o + 19))
            let gesamt = (38 + laengeIU + laengeFI + 3) & ~3
            guard o + 38 + laengeIU + laengeFI <= d.count else { throw AbbildFehler.defekt("File Identifier abgeschnitten") }
            let fid = d.teil(o, gesamt)  // mit Fuellbytes, die CRC-Laenge schliesst sie oft ein
            _ = try Tag.lesen(fid, erwartet: .fileIdentifier)
            o += gesamt
            let merkmale = fid.u8(18)
            if merkmale & 0x08 != 0 || merkmale & 0x04 != 0 { continue }  // Eltern, geloescht
            let name = cs0(fid.teil(38 + laengeIU, laengeFI))
            var e = try await eintrag(an: Adresse(fid, 20 + 4), name: name)
            if merkmale & 0x02 != 0 { e.istVerzeichnis = true }
            ergebnis.append(e)
        }
        return ergebnis
    }
}

/// Fasst aneinanderliegende Abschnitte zusammen.
func zusammenfassen(_ a: [Abschnitt]) -> [Abschnitt] {
    var r: [Abschnitt] = []
    for x in a where x.laenge > 0 {
        if let l = r.last {
            if let lp = l.position, let xp = x.position, lp + l.laenge == xp {
                r[r.count - 1].laenge += x.laenge; continue
            }
            if l.position == nil, x.position == nil { r[r.count - 1].laenge += x.laenge; continue }
        }
        r.append(x)
    }
    return r
}
