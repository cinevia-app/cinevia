@testable import FilmhortKern

/// Abbild, das nur geschriebene Sektoren speichert und sonst ein Muster liefert. So lassen sich
/// Abbilder mit Dateien ueber 4 GB testen, ohne Plattenplatz.
final class DuennesAbbild: Bereichsleser, @unchecked Sendable {
    static let sektor: UInt64 = 2048
    var sektoren: [UInt64: [UInt8]] = [:]
    let groesse: UInt64
    init(sektoren anzahl: UInt64) { groesse = anzahl * Self.sektor }

    static func muster(_ p: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: (p / 7) &+ (p >> 20)) }

    func schreibe(sektor: UInt64, _ d: [UInt8]) {
        precondition(d.count <= Int(Self.sektor))
        sektoren[sektor] = d + [UInt8](repeating: 0, count: Int(Self.sektor) - d.count)
    }

    func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
        guard bereich.upperBound <= groesse else { throw LeseFehler.ausserhalb(bereich, groesse: groesse) }
        var r: [UInt8] = []
        r.reserveCapacity(Int(bereich.count))
        var p = bereich.lowerBound
        while p < bereich.upperBound {
            let s = p / Self.sektor, inS = Int(p % Self.sektor)
            let n = Int(min(UInt64(Int(Self.sektor) - inS), bereich.upperBound - p))
            if let d = sektoren[s] { r += d[inS..<(inS + n)] }
            else { for i in 0..<UInt64(n) { r.append(Self.muster(p + i)) } }
            p += UInt64(n)
        }
        return r
    }
}

// MARK: Bausteine nach ECMA-167

func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
func le32(_ v: UInt32) -> [UInt8] { le16(UInt16(v & 0xFFFF)) + le16(UInt16(v >> 16)) }
func le64(_ v: UInt64) -> [UInt8] { le32(UInt32(v & 0xFFFF_FFFF)) + le32(UInt32(v >> 32)) }

extension Array where Element == UInt8 {
    mutating func setze(_ o: Int, _ b: [UInt8]) {
        if count < o + b.count { self += [UInt8](repeating: 0, count: o + b.count - count) }
        replaceSubrange(o..<(o + b.count), with: b)
    }
}

/// Setzt den Descriptor Tag mit CRC ueber `crcLaenge` Bytes (Standard: alles nach dem Tag).
func mitTag(_ kennung: UInt16, lage: UInt32, _ d: [UInt8], crcLaenge: Int? = nil) -> [UInt8] {
    var d = d
    if d.count < 16 { d += [UInt8](repeating: 0, count: 16 - d.count) }
    let n = crcLaenge ?? (d.count - 16)
    d.setze(0, le16(kennung) + le16(3) + [0, 0] + le16(1))
    d.setze(8, le16(crc16(d, 16, n)) + le16(UInt16(n)) + le32(lage))
    var summe: UInt8 = 0
    for i in 0..<16 where i != 4 { summe &+= d[i] }
    d[4] = summe
    return d
}

func regid(_ kennung: String, suffix: [UInt8] = []) -> [UInt8] {
    var r = [UInt8](repeating: 0, count: 32)
    r.setze(1, Array(kennung.utf8))
    r.setze(24, suffix)
    return r
}

func cs0Kodiert(_ s: String) -> [UInt8] {
    if s.unicodeScalars.allSatisfy({ $0.value < 256 }) { return [8] + s.unicodeScalars.map { UInt8($0.value) } }
    return [16] + s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
}

func kurzAD(_ laenge: UInt32, _ block: UInt32, art: UInt32 = 0) -> [UInt8] { le32(laenge | art << 30) + le32(block) }
func langAD(_ laenge: UInt32, _ block: UInt32, _ part: UInt16, art: UInt32 = 0) -> [UInt8] {
    le32(laenge | art << 30) + le32(block) + le16(part) + [UInt8](repeating: 0, count: 6)
}

/// Extended File Entry (266) oder File Entry (261).
func dateieintrag(lage: UInt32, typ: UInt8, groesse: UInt64, adArt: UInt16, ads: [UInt8], erweitert: Bool = true) -> [UInt8] {
    var d = [UInt8](repeating: 0, count: erweitert ? 216 : 176)
    d.setze(16 + 4, le16(4))           // Strategie 4
    d.setze(16 + 8, le16(1))
    d[16 + 11] = typ
    d.setze(16 + 18, le16(adArt))
    d.setze(48, le16(1))
    d.setze(56, le64(groesse))
    if erweitert {
        d.setze(64, le64(groesse))
        d.setze(208, le32(0)); d.setze(212, le32(UInt32(ads.count))); d.setze(216, ads)
        return mitTag(266, lage: lage, d)
    } else {
        d.setze(168, le32(0)); d.setze(172, le32(UInt32(ads.count))); d.setze(176, ads)
        return mitTag(261, lage: lage, d)
    }
}

func dateikennung(_ name: String?, merkmale: UInt8, block: UInt32, part: UInt16) -> [UInt8] {
    let n = name.map(cs0Kodiert) ?? []
    var d = [UInt8](repeating: 0, count: 16)
    d.setze(16, le16(1)); d.append(merkmale); d.append(UInt8(n.count))
    d += langAD(2048, block, part) + le16(0) + n
    while d.count % 4 != 0 { d.append(0) }
    return mitTag(257, lage: block, d)
}

/// UDF-2.50-Abbild wie eine Blu-ray: Typ-1-Partition plus Metadata Partition, Metadatendatei in
/// zwei Stuecken, Verzeichnis STREAM ueber vier verstreute Bloecke mit Allocation Extent
/// Descriptor, Datei ueber 5 GB mit Luecke, eingebettete Datei, UTF-16-Name.
struct UDF250Testabbild {
    static let partitionStart: UInt64 = 1024
    static let partitionLaenge: UInt64 = 3_000_000
    static let anzahlStreams = 120
    /// Metadaten-Bloecke 0..<8 liegen bei physisch 20..<28, 8..<256 bei 200..<448.
    static let metaAbschnitte: [(meta: UInt32, phys: UInt32, anzahl: UInt32)] = [(0, 20, 8), (8, 200, 248)]
    static let grossGroesse: UInt64 = 5 * (1 << 30) + 777
    static let maxExtent: UInt32 = 0x3FFF_F800
    static let grossStart: UInt32 = 5000

    let abbild: DuennesAbbild
    /// Erwartete Abschnitte der grossen Datei: (Dateiposition, Laenge, Bild-Position oder nil).
    var grossAbschnitte: [(UInt64, UInt64, UInt64?)] = []

    init(spiegelKaputt: Bool = false, hauptKaputt: Bool = false) {
        let n = Self.partitionStart + Self.partitionLaenge + 300
        abbild = DuennesAbbild(sektoren: n)
        schreibeVolumen(n)
        schreibeMetadatendatei(kaputt: hauptKaputt, spiegelKaputt: spiegelKaputt)
        schreibeDateien()
    }

    func phys(_ block: UInt32, _ d: [UInt8]) { abbild.schreibe(sektor: Self.partitionStart + UInt64(block), d) }
    func meta(_ block: UInt32, _ d: [UInt8]) {
        let a = Self.metaAbschnitte.last { $0.meta <= block }!
        phys(a.phys + block - a.meta, d)
    }

    func schreibeVolumen(_ n: UInt64) {
        // Volume Recognition Sequence (wird nicht ausgewertet, gehoert aber dazu).
        for (i, k) in ["BEA01", "NSR03", "TEA01"].enumerated() {
            abbild.schreibe(sektor: 16 + UInt64(i), [0] + Array(k.utf8) + [1])
        }
        for (start, folge) in [(UInt64(32), UInt32(1)), (48, 1)] {
            var pd = [UInt8](repeating: 0, count: 512)
            pd.setze(16, le32(folge)); pd.setze(20, le16(1)); pd.setze(22, le16(0))
            pd.setze(24, regid("+NSR03")); pd.setze(184, le32(1))
            pd.setze(188, le32(UInt32(Self.partitionStart))); pd.setze(192, le32(UInt32(Self.partitionLaenge)))
            abbild.schreibe(sektor: start, mitTag(5, lage: UInt32(start), pd))

            var lvd = [UInt8](repeating: 0, count: 440)
            lvd.setze(16, le32(folge))
            var name = [UInt8](repeating: 0, count: 128)
            let nk = cs0Kodiert("TESTFILM_250")
            name.setze(0, nk); name[127] = UInt8(nk.count)
            lvd.setze(84, name)
            lvd.setze(212, le32(2048))
            lvd.setze(216, regid("*OSTA UDF Compliant", suffix: le16(0x0250)))
            lvd.setze(248, langAD(2048, 0, 1))
            lvd.setze(264, le32(70)); lvd.setze(268, le32(2))
            lvd += [1, 6] + le16(1) + le16(0)
            var mp = [UInt8](repeating: 0, count: 64)
            mp[0] = 2; mp[1] = 64
            mp.setze(4, regid("*UDF Metadata Partition", suffix: le16(0x0250)))
            mp.setze(36, le16(1)); mp.setze(38, le16(0))
            mp.setze(40, le32(0)); mp.setze(44, le32(1)); mp.setze(48, le32(0xFFFF_FFFF))
            mp.setze(52, le32(32)); mp.setze(56, le16(32))
            lvd += mp
            abbild.schreibe(sektor: start + 1, mitTag(6, lage: UInt32(start + 1), lvd))
            abbild.schreibe(sektor: start + 2, mitTag(8, lage: UInt32(start + 2), [UInt8](repeating: 0, count: 512)))
        }
        for s in [UInt64(256), n - 1] {
            var a = [UInt8](repeating: 0, count: 512)
            a.setze(16, le32(16 * 2048) + le32(32) + le32(16 * 2048) + le32(48))
            abbild.schreibe(sektor: s, mitTag(2, lage: UInt32(s), a))
        }
    }

    func schreibeMetadatendatei(kaputt: Bool, spiegelKaputt: Bool) {
        let ads = Self.metaAbschnitte.flatMap { kurzAD($0.anzahl * 2048, $0.phys) }
        let groesse = UInt64(Self.metaAbschnitte.reduce(0) { $0 + $1.anzahl }) * 2048
        var haupt = dateieintrag(lage: 0, typ: 250, groesse: groesse, adArt: 0, ads: ads)
        var spiegel = dateieintrag(lage: 1, typ: 251, groesse: groesse, adArt: 0, ads: ads)
        if kaputt { haupt[100] ^= 0xFF }
        if spiegelKaputt { spiegel[100] ^= 0xFF }
        phys(0, haupt)
        phys(1, spiegel)
    }

    mutating func schreibeDateien() {
        // File Set Descriptor in Metadaten-Block 0, Wurzel in Block 2.
        var fsd = [UInt8](repeating: 0, count: 512)
        fsd.setze(400, langAD(2048, 2, 1))
        fsd.setze(416, regid("*OSTA UDF Compliant", suffix: le16(0x0250)))
        meta(0, mitTag(256, lage: 0, fsd))

        // Wurzel: BDMV, eingebettete Datei mit UTF-16-Namen, grosse Datei.
        let wurzelDaten = dateikennung(nil, merkmale: 0x0A, block: 2, part: 1)
            + dateikennung("BDMV", merkmale: 0x02, block: 4, part: 1)
            + dateikennung("Grüße – 日本.txt", merkmale: 0, block: 11, part: 1)
            + dateikennung("gross.m2ts", merkmale: 0, block: 9, part: 1)
        meta(2, dateieintrag(lage: 2, typ: 4, groesse: UInt64(wurzelDaten.count), adArt: 0,
                             ads: kurzAD(UInt32(wurzelDaten.count), 3)))
        meta(3, wurzelDaten)

        let text = Array("Hallo aus dem File Entry".utf8)
        meta(11, dateieintrag(lage: 11, typ: 5, groesse: UInt64(text.count), adArt: 3, ads: text))

        // BDMV: STREAM und index.bdmv (klassischer File Entry, long_ad in die physische Partition).
        let bdmv = dateikennung(nil, merkmale: 0x0A, block: 2, part: 1)
            + dateikennung("STREAM", merkmale: 0x02, block: 6, part: 1)
            + dateikennung("index.bdmv", merkmale: 0, block: 8, part: 1)
        meta(4, dateieintrag(lage: 4, typ: 4, groesse: UInt64(bdmv.count), adArt: 0, ads: kurzAD(UInt32(bdmv.count), 5)))
        meta(5, bdmv)
        let index = Array("INDX0200".utf8) + [UInt8](repeating: 0xAB, count: 100)
        meta(8, dateieintrag(lage: 8, typ: 5, groesse: UInt64(index.count), adArt: 1,
                             ads: langAD(UInt32(index.count), 900, 0), erweitert: false))
        phys(900, index)

        // STREAM: 120 Dateien, Verzeichnisdaten verstreut ueber Metadaten-Bloecke 10, 30, 12, 50;
        // die letzten drei Verweise stehen in einem Allocation Extent Descriptor (Block 7).
        var stream = dateikennung(nil, merkmale: 0x0A, block: 4, part: 1)
        for i in 0..<Self.anzahlStreams {
            stream += dateikennung(Self.streamName(i), merkmale: 0, block: 100 + UInt32(i), part: 1)
            let laenge = UInt32(100 + i)
            meta(100 + UInt32(i), dateieintrag(lage: 100 + UInt32(i), typ: 5, groesse: UInt64(laenge), adArt: 1,
                                               ads: langAD(laenge, 1000 + UInt32(i), 0)))
        }
        precondition(stream.count > 3 * 2048 && stream.count < 4 * 2048)
        let bloecke: [UInt32] = [10, 30, 12, 50]
        for (k, b) in bloecke.enumerated() { meta(b, stream.teil(k * 2048, 2048)) }
        let rest = UInt32(stream.count - 3 * 2048)
        let aedADs = kurzAD(2048, 30) + kurzAD(2048, 12) + kurzAD(rest, 50)
        var aed = [UInt8](repeating: 0, count: 16)
        aed.setze(16, le32(0)); aed.setze(20, le32(UInt32(aedADs.count))); aed.setze(24, aedADs)
        meta(7, mitTag(258, lage: 7, aed))
        meta(6, dateieintrag(lage: 6, typ: 4, groesse: UInt64(stream.count), adArt: 0,
                             ads: kurzAD(2048, 10) + kurzAD(2048, 7, art: 3)))

        // Grosse Datei: Extents zu knapp 1 GiB, nach dem ersten eine Luecke (nicht aufgezeichnet).
        var ads: [UInt8] = []
        var rest64 = Self.grossGroesse
        var block = Self.grossStart
        var dateiPos: UInt64 = 0
        var erster = true
        while rest64 > 0 {
            let n = UInt32(min(UInt64(Self.maxExtent), rest64))
            ads += langAD(n, block, 0)
            grossAbschnitte.append((dateiPos, UInt64(n), (Self.partitionStart + UInt64(block)) * 2048))
            dateiPos += UInt64(n); rest64 -= UInt64(n)
            block += (n + 2047) / 2048
            if erster, rest64 > 0 {
                ads += langAD(8192, 0, 0, art: 1)
                grossAbschnitte.append((dateiPos, 8192, nil))
                dateiPos += 8192; rest64 -= 8192
                erster = false
            }
        }
        meta(9, dateieintrag(lage: 9, typ: 5, groesse: Self.grossGroesse, adArt: 1, ads: ads))
    }

    static func streamName(_ i: Int) -> String {
        let z = String(i)
        return String(repeating: "0", count: 5 - z.count) + z + ".m2ts"
    }
}
