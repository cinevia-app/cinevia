/// Descriptor tag identifiers from ECMA-167 (parts 3 and 4).
enum Identifier: UInt16 {
    case primaryVolume = 1, anchor = 2, volumePointer = 3, implementationUse = 4
    case partition = 5, logicalVolume = 6, unallocatedSpace = 7, terminating = 8
    case logicalVolumeIntegrity = 9
    case fileSet = 256, fileIdentifier = 257, allocationExtent = 258, indirectEntry = 259
    case terminalEntry = 260, fileEntry = 261, extendedFileEntry = 266
}

/// Descriptor Tag (ECMA-167 3/7.2), 16 bytes at the start of each descriptor.
struct Day {
    var identifier: UInt16
    var version: UInt16
    var serialNumber: UInt16
    var crcLength: Int
    var situation: UInt32

    /// Checks checksum and CRC. `situation` (tag location) is compared only in strict mode.
    static func readFile(_ d: [UInt8], expected: Identifier? = nil, situation: UInt32? = nil) throws -> Day {
        guard d.count >= 16 else { throw DiscImageError.broken("descriptor too short") }
        var sum: UInt8 = 0
        for i in 0..<16 where i != 4 { sum &+= d[i] }
        guard sum == d[4] else { throw DiscImageError.broken("tag checksum") }
        let t = Day(identifier: d.le16(0), version: d.le16(2), serialNumber: d.le16(6),
                    crcLength: Int(d.le16(10)), situation: d.le32(12))
        if let e = expected, t.identifier != e.rawValue {
            throw DiscImageError.broken("descriptor \(t.identifier) instead of \(e.rawValue)")
        }
        if t.crcLength > 0 {
            guard 16 + t.crcLength <= d.count else { throw DiscImageError.broken("CRC length \(t.crcLength)") }
            guard crc16(d, 16, t.crcLength) == d.le16(8) else {
                throw DiscImageError.broken("descriptor CRC (tag identifier \(t.identifier))")
            }
        }
        if let l = situation, l != t.situation {
            throw DiscImageError.broken("tag location \(t.situation) instead of \(l) (tag identifier \(t.identifier))")
        }
        return t
    }

    static func isValid(_ d: [UInt8], _ k: Identifier) -> Bool {
        (try? readFile(d, expected: k)) != nil
    }
}

/// CRC-ITU-T (x^16 + x^12 + x^5 + 1), initial value 0, as in ECMA-167 1/7.2.6.
func crc16(_ d: [UInt8], _ start: Int, _ length: Int) -> UInt16 {
    var crc: UInt16 = 0
    for i in start..<(start + length) {
        crc = (crc << 8) ^ crcTable[Int(UInt8(crc >> 8) ^ d[i])]
    }
    return crc
}

let crcTable: [UInt16] = (0..<256).map { n in
    var c = UInt16(n) << 8
    for _ in 0..<8 { c = c & 0x8000 != 0 ? (c << 1) ^ 0x1021 : c << 1 }
    return c
}

/// OSTA Compressed Unicode (UDF 2.1.1): first byte 8 = one byte per character, 16 = UTF-16BE.
func cs0(_ b: [UInt8]) -> String {
    guard let kind = b.first else { return "" }
    let rest = b.dropFirst()
    switch kind {
    case 8, 254:
        return String(String.UnicodeScalarView(rest.map { Unicode.Scalar($0) }))
    case 16, 255:
        var units: [UInt16] = []
        var i = rest.startIndex
        while i + 1 < rest.endIndex { units.append(UInt16(rest[i]) << 8 | UInt16(rest[i + 1])); i += 2 }
        return String(decoding: units, as: UTF16.self)
    default:
        return ""
    }
}

/// dstring (ECMA-167 1/7.2.12): the last byte is the length of the used part.
func dstring(_ b: [UInt8]) -> String {
    guard let n = b.last, n > 0, Int(n) <= b.count - 1 else { return "" }
    return cs0(Array(b[0..<Int(n)]))
}

/// Logical address: block number within a partition (lb_addr, ECMA-167 4/7.1).
struct Address: Hashable {
    var block: UInt32
    var partition: UInt16

    init(block: UInt32, partition: UInt16) { self.block = block; self.partition = partition }
    init(_ d: [UInt8], _ o: Int) { block = d.le32(o); partition = d.le16(o + 4) }

    var internalValue: UInt64 { UInt64(block) << 16 | UInt64(partition) }
    init(internalValue: UInt64) { block = UInt32(internalValue >> 16); partition = UInt16(internalValue & 0xFFFF) }
}

/// Allocation descriptor (short_ad, long_ad, ext_ad) after decoding.
struct Allocation {
    /// 0 recorded, 1 allocated but not recorded, 2 not allocated, 3 continuation.
    var kind: UInt8
    var length: UInt64
    var address: Address
}
