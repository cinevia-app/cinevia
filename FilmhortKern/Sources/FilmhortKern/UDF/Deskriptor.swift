/// Deskriptor-Kennungen aus ECMA-167 (Teil 3 und 4).
enum Kennung: UInt16 {
    case primaryVolume = 1, anchor = 2, volumePointer = 3, implementationUse = 4
    case partition = 5, logicalVolume = 6, unallocatedSpace = 7, terminating = 8
    case logicalVolumeIntegrity = 9
    case fileSet = 256, fileIdentifier = 257, allocationExtent = 258, indirectEntry = 259
    case terminalEntry = 260, fileEntry = 261, extendedFileEntry = 266
}

/// Descriptor Tag (ECMA-167 3/7.2), 16 Bytes am Anfang jedes Deskriptors.
struct Tag {
    var kennung: UInt16
    var version: UInt16
    var seriennummer: UInt16
    var crcLaenge: Int
    var lage: UInt32

    /// Prueft Pruefsumme und CRC. `lage` vergleicht nur der strikte Modus.
    static func lesen(_ d: [UInt8], erwartet: Kennung? = nil, lage: UInt32? = nil) throws -> Tag {
        guard d.count >= 16 else { throw AbbildFehler.defekt("Deskriptor zu kurz") }
        var summe: UInt8 = 0
        for i in 0..<16 where i != 4 { summe &+= d[i] }
        guard summe == d[4] else { throw AbbildFehler.defekt("Tag-Pruefsumme") }
        let t = Tag(kennung: d.le16(0), version: d.le16(2), seriennummer: d.le16(6),
                    crcLaenge: Int(d.le16(10)), lage: d.le32(12))
        if let e = erwartet, t.kennung != e.rawValue {
            throw AbbildFehler.defekt("Deskriptor \(t.kennung) statt \(e.rawValue)")
        }
        if t.crcLaenge > 0 {
            guard 16 + t.crcLaenge <= d.count else { throw AbbildFehler.defekt("CRC-Laenge \(t.crcLaenge)") }
            guard crc16(d, 16, t.crcLaenge) == d.le16(8) else {
                throw AbbildFehler.defekt("Deskriptor-CRC (Kennung \(t.kennung))")
            }
        }
        if let l = lage, l != t.lage {
            throw AbbildFehler.defekt("Tag-Lage \(t.lage) statt \(l) (Kennung \(t.kennung))")
        }
        return t
    }

    static func istGueltig(_ d: [UInt8], _ k: Kennung) -> Bool {
        (try? lesen(d, erwartet: k)) != nil
    }
}

/// CRC-ITU-T (x^16 + x^12 + x^5 + 1), Startwert 0, wie in ECMA-167 1/7.2.6.
func crc16(_ d: [UInt8], _ start: Int, _ laenge: Int) -> UInt16 {
    var crc: UInt16 = 0
    for i in start..<(start + laenge) {
        crc = (crc << 8) ^ crcTabelle[Int(UInt8(crc >> 8) ^ d[i])]
    }
    return crc
}

let crcTabelle: [UInt16] = (0..<256).map { n in
    var c = UInt16(n) << 8
    for _ in 0..<8 { c = c & 0x8000 != 0 ? (c << 1) ^ 0x1021 : c << 1 }
    return c
}

/// OSTA Compressed Unicode (UDF 2.1.1): erstes Byte 8 = ein Byte je Zeichen, 16 = UTF-16BE.
func cs0(_ b: [UInt8]) -> String {
    guard let art = b.first else { return "" }
    let rest = b.dropFirst()
    switch art {
    case 8, 254:
        return String(String.UnicodeScalarView(rest.map { Unicode.Scalar($0) }))
    case 16, 255:
        var einheiten: [UInt16] = []
        var i = rest.startIndex
        while i + 1 < rest.endIndex { einheiten.append(UInt16(rest[i]) << 8 | UInt16(rest[i + 1])); i += 2 }
        return String(decoding: einheiten, as: UTF16.self)
    default:
        return ""
    }
}

/// dstring (ECMA-167 1/7.2.12): letztes Byte ist die Laenge des genutzten Teils.
func dstring(_ b: [UInt8]) -> String {
    guard let n = b.last, n > 0, Int(n) <= b.count - 1 else { return "" }
    return cs0(Array(b[0..<Int(n)]))
}

/// Logische Adresse: Blocknummer innerhalb einer Partition (lb_addr, ECMA-167 4/7.1).
struct Adresse: Hashable {
    var block: UInt32
    var partition: UInt16

    init(block: UInt32, partition: UInt16) { self.block = block; self.partition = partition }
    init(_ d: [UInt8], _ o: Int) { block = d.le32(o); partition = d.le16(o + 4) }

    var intern: UInt64 { UInt64(block) << 16 | UInt64(partition) }
    init(intern: UInt64) { block = UInt32(intern >> 16); partition = UInt16(intern & 0xFFFF) }
}

/// Allocation Descriptor (short_ad, long_ad, ext_ad) nach dem Auslesen.
struct Zuteilung {
    /// 0 aufgezeichnet, 1 zugeteilt, nicht aufgezeichnet, 2 nicht zugeteilt, 3 Fortsetzung.
    var art: UInt8
    var laenge: UInt64
    var adresse: Adresse
}
