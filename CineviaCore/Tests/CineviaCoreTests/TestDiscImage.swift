@testable import CineviaCore

/// Image that stores only written sectors and otherwise returns a pattern. This allows testing
/// images with files over 4 GB without disk space.
final class ThinDiscImage: RangeReader, @unchecked Sendable {
    static let sector: UInt64 = 2048
    var sectors: [UInt64: [UInt8]] = [:]
    let size: UInt64
    init(sectors count: UInt64) { size = count * Self.sector }

    static func pattern(_ p: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: (p / 7) &+ (p >> 20)) }

    func writeFile(sector: UInt64, _ d: [UInt8]) {
        precondition(d.count <= Int(Self.sector))
        sectors[sector] = d + [UInt8](repeating: 0, count: Int(Self.sector) - d.count)
    }

    func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        guard range.upperBound <= size else { throw ReadError.outside(range, size: size) }
        var r: [UInt8] = []
        r.reserveCapacity(Int(range.count))
        var p = range.lowerBound
        while p < range.upperBound {
            let s = p / Self.sector, inS = Int(p % Self.sector)
            let n = Int(min(UInt64(Int(Self.sector) - inS), range.upperBound - p))
            if let d = sectors[s] { r += d[inS..<(inS + n)] }
            else { for i in 0..<UInt64(n) { r.append(Self.pattern(p + i)) } }
            p += UInt64(n)
        }
        return r
    }
}

// MARK: Building blocks per ECMA-167

func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
func le32(_ v: UInt32) -> [UInt8] { le16(UInt16(v & 0xFFFF)) + le16(UInt16(v >> 16)) }
func le64(_ v: UInt64) -> [UInt8] { le32(UInt32(v & 0xFFFF_FFFF)) + le32(UInt32(v >> 32)) }

extension Array where Element == UInt8 {
    mutating func set(_ o: Int, _ b: [UInt8]) {
        if count < o + b.count { self += [UInt8](repeating: 0, count: o + b.count - count) }
        replaceSubrange(o..<(o + b.count), with: b)
    }
}

/// Sets the descriptor tag with a CRC over `crcLength` bytes (default: everything after the tag).
func withDay(_ identifier: UInt16, situation: UInt32, _ d: [UInt8], crcLength: Int? = nil) -> [UInt8] {
    var d = d
    if d.count < 16 { d += [UInt8](repeating: 0, count: 16 - d.count) }
    let n = crcLength ?? (d.count - 16)
    d.set(0, le16(identifier) + le16(3) + [0, 0] + le16(1))
    d.set(8, le16(crc16(d, 16, n)) + le16(UInt16(n)) + le32(situation))
    var sum: UInt8 = 0
    for i in 0..<16 where i != 4 { sum &+= d[i] }
    d[4] = sum
    return d
}

func regid(_ identifier: String, suffix: [UInt8] = []) -> [UInt8] {
    var r = [UInt8](repeating: 0, count: 32)
    r.set(1, Array(identifier.utf8))
    r.set(24, suffix)
    return r
}

func cs0Encoded(_ s: String) -> [UInt8] {
    if s.unicodeScalars.allSatisfy({ $0.value < 256 }) { return [8] + s.unicodeScalars.map { UInt8($0.value) } }
    return [16] + s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
}

func shortAD(_ length: UInt32, _ block: UInt32, kind: UInt32 = 0) -> [UInt8] { le32(length | kind << 30) + le32(block) }
func longAD(_ length: UInt32, _ block: UInt32, _ part: UInt16, kind: UInt32 = 0) -> [UInt8] {
    le32(length | kind << 30) + le32(block) + le16(part) + [UInt8](repeating: 0, count: 6)
}

/// Extended File Entry (266) or File Entry (261).
func fileItem(situation: UInt32, type: UInt8, size: UInt64, adKind: UInt16, ads: [UInt8], extended: Bool = true) -> [UInt8] {
    var d = [UInt8](repeating: 0, count: extended ? 216 : 176)
    d.set(16 + 4, le16(4))           // strategy 4
    d.set(16 + 8, le16(1))
    d[16 + 11] = type
    d.set(16 + 18, le16(adKind))
    d.set(48, le16(1))
    d.set(56, le64(size))
    if extended {
        d.set(64, le64(size))
        d.set(208, le32(0)); d.set(212, le32(UInt32(ads.count))); d.set(216, ads)
        return withDay(266, situation: situation, d)
    } else {
        d.set(168, le32(0)); d.set(172, le32(UInt32(ads.count))); d.set(176, ads)
        return withDay(261, situation: situation, d)
    }
}

func fileId(_ name: String?, features: UInt8, block: UInt32, part: UInt16) -> [UInt8] {
    let n = name.map(cs0Encoded) ?? []
    var d = [UInt8](repeating: 0, count: 16)
    d.set(16, le16(1)); d.append(features); d.append(UInt8(n.count))
    d += longAD(2048, block, part) + le16(0) + n
    while d.count % 4 != 0 { d.append(0) }
    return withDay(257, situation: block, d)
}

/// UDF 2.50 image like a Blu-ray: type 1 partition plus metadata partition, metadata file in
/// two pieces, directory STREAM across four scattered blocks with an allocation extent
/// descriptor, file over 5 GB with a gap, embedded file, UTF-16 name.
struct UDF250TestDiscImage {
    static let partitionStart: UInt64 = 1024
    static let partitionLength: UInt64 = 3_000_000
    static let countStreams = 120
    /// Metadata blocks 0..<8 lie at physical 20..<28, 8..<256 at 200..<448.
    static let metaSections: [(meta: UInt32, phys: UInt32, count: UInt32)] = [(0, 20, 8), (8, 200, 248)]
    static let largeSize: UInt64 = 5 * (1 << 30) + 777
    static let maxExtent: UInt32 = 0x3FFF_F800
    static let largeStart: UInt32 = 5000

    let discImage: ThinDiscImage
    /// Expected extents of the large file: (file position, length, image position or nil).
    var largeSections: [(UInt64, UInt64, UInt64?)] = []

    init(mirrorBroken: Bool = false, mainBroken: Bool = false) {
        let n = Self.partitionStart + Self.partitionLength + 300
        discImage = ThinDiscImage(sectors: n)
        writeVolume(n)
        writeMetadataFile(broken: mainBroken, mirrorBroken: mirrorBroken)
        writeFiles()
    }

    func phys(_ block: UInt32, _ d: [UInt8]) { discImage.writeFile(sector: Self.partitionStart + UInt64(block), d) }
    func meta(_ block: UInt32, _ d: [UInt8]) {
        let a = Self.metaSections.last { $0.meta <= block }!
        phys(a.phys + block - a.meta, d)
    }

    func writeVolume(_ n: UInt64) {
        // Volume Recognition Sequence (not evaluated, but part of the format).
        for (i, k) in ["BEA01", "NSR03", "TEA01"].enumerated() {
            discImage.writeFile(sector: 16 + UInt64(i), [0] + Array(k.utf8) + [1])
        }
        for (start, episode) in [(UInt64(32), UInt32(1)), (48, 1)] {
            var pd = [UInt8](repeating: 0, count: 512)
            pd.set(16, le32(episode)); pd.set(20, le16(1)); pd.set(22, le16(0))
            pd.set(24, regid("+NSR03")); pd.set(184, le32(1))
            pd.set(188, le32(UInt32(Self.partitionStart))); pd.set(192, le32(UInt32(Self.partitionLength)))
            discImage.writeFile(sector: start, withDay(5, situation: UInt32(start), pd))

            var lvd = [UInt8](repeating: 0, count: 440)
            lvd.set(16, le32(episode))
            var name = [UInt8](repeating: 0, count: 128)
            let nk = cs0Encoded("TESTMOVIE_250")
            name.set(0, nk); name[127] = UInt8(nk.count)
            lvd.set(84, name)
            lvd.set(212, le32(2048))
            lvd.set(216, regid("*OSTA UDF Compliant", suffix: le16(0x0250)))
            lvd.set(248, longAD(2048, 0, 1))
            lvd.set(264, le32(70)); lvd.set(268, le32(2))
            lvd += [1, 6] + le16(1) + le16(0)
            var mp = [UInt8](repeating: 0, count: 64)
            mp[0] = 2; mp[1] = 64
            mp.set(4, regid("*UDF Metadata Partition", suffix: le16(0x0250)))
            mp.set(36, le16(1)); mp.set(38, le16(0))
            mp.set(40, le32(0)); mp.set(44, le32(1)); mp.set(48, le32(0xFFFF_FFFF))
            mp.set(52, le32(32)); mp.set(56, le16(32))
            lvd += mp
            discImage.writeFile(sector: start + 1, withDay(6, situation: UInt32(start + 1), lvd))
            discImage.writeFile(sector: start + 2, withDay(8, situation: UInt32(start + 2), [UInt8](repeating: 0, count: 512)))
        }
        for s in [UInt64(256), n - 1] {
            var a = [UInt8](repeating: 0, count: 512)
            a.set(16, le32(16 * 2048) + le32(32) + le32(16 * 2048) + le32(48))
            discImage.writeFile(sector: s, withDay(2, situation: UInt32(s), a))
        }
    }

    func writeMetadataFile(broken: Bool, mirrorBroken: Bool) {
        let ads = Self.metaSections.flatMap { shortAD($0.count * 2048, $0.phys) }
        let size = UInt64(Self.metaSections.reduce(0) { $0 + $1.count }) * 2048
        var main = fileItem(situation: 0, type: 250, size: size, adKind: 0, ads: ads)
        var mirror = fileItem(situation: 1, type: 251, size: size, adKind: 0, ads: ads)
        if broken { main[100] ^= 0xFF }
        if mirrorBroken { mirror[100] ^= 0xFF }
        phys(0, main)
        phys(1, mirror)
    }

    mutating func writeFiles() {
        // File Set Descriptor in metadata block 0, root in block 2.
        var fsd = [UInt8](repeating: 0, count: 512)
        fsd.set(400, longAD(2048, 2, 1))
        fsd.set(416, regid("*OSTA UDF Compliant", suffix: le16(0x0250)))
        meta(0, withDay(256, situation: 0, fsd))

        // Root: BDMV, embedded file with a UTF-16 name, large file.
        let rootData = fileId(nil, features: 0x0A, block: 2, part: 1)
            + fileId("BDMV", features: 0x02, block: 4, part: 1)
            + fileId("Grüße – 日本.txt", features: 0, block: 11, part: 1) // language-check: german-data
            + fileId("large.m2ts", features: 0, block: 9, part: 1)
        meta(2, fileItem(situation: 2, type: 4, size: UInt64(rootData.count), adKind: 0,
                             ads: shortAD(UInt32(rootData.count), 3)))
        meta(3, rootData)

        let text = Array("Hello from the file entry".utf8)
        meta(11, fileItem(situation: 11, type: 5, size: UInt64(text.count), adKind: 3, ads: text))

        // BDMV: STREAM and index.bdmv (classic file entry, long_ad into the physical partition).
        let bdmv = fileId(nil, features: 0x0A, block: 2, part: 1)
            + fileId("STREAM", features: 0x02, block: 6, part: 1)
            + fileId("index.bdmv", features: 0, block: 8, part: 1)
        meta(4, fileItem(situation: 4, type: 4, size: UInt64(bdmv.count), adKind: 0, ads: shortAD(UInt32(bdmv.count), 5)))
        meta(5, bdmv)
        let index = Array("INDX0200".utf8) + [UInt8](repeating: 0xAB, count: 100)
        meta(8, fileItem(situation: 8, type: 5, size: UInt64(index.count), adKind: 1,
                             ads: longAD(UInt32(index.count), 900, 0), extended: false))
        phys(900, index)

        // STREAM: 120 files, directory data scattered across metadata blocks 10, 30, 12, 50;
        // the last three references are in an allocation extent descriptor (block 7).
        var stream = fileId(nil, features: 0x0A, block: 4, part: 1)
        for i in 0..<Self.countStreams {
            stream += fileId(Self.streamName(i), features: 0, block: 100 + UInt32(i), part: 1)
            let length = UInt32(100 + i)
            meta(100 + UInt32(i), fileItem(situation: 100 + UInt32(i), type: 5, size: UInt64(length), adKind: 1,
                                               ads: longAD(length, 1000 + UInt32(i), 0)))
        }
        precondition(stream.count > 3 * 2048 && stream.count < 4 * 2048)
        let blocks: [UInt32] = [10, 30, 12, 50]
        for (k, b) in blocks.enumerated() { meta(b, stream.part(k * 2048, 2048)) }
        let rest = UInt32(stream.count - 3 * 2048)
        let aedADs = shortAD(2048, 30) + shortAD(2048, 12) + shortAD(rest, 50)
        var aed = [UInt8](repeating: 0, count: 16)
        aed.set(16, le32(0)); aed.set(20, le32(UInt32(aedADs.count))); aed.set(24, aedADs)
        meta(7, withDay(258, situation: 7, aed))
        meta(6, fileItem(situation: 6, type: 4, size: UInt64(stream.count), adKind: 0,
                             ads: shortAD(2048, 10) + shortAD(2048, 7, kind: 3)))

        // Large file: extents of just under 1 GiB, after the first one a gap (not recorded).
        var ads: [UInt8] = []
        var rest64 = Self.largeSize
        var block = Self.largeStart
        var filePos: UInt64 = 0
        var earliest = true
        while rest64 > 0 {
            let n = UInt32(min(UInt64(Self.maxExtent), rest64))
            ads += longAD(n, block, 0)
            largeSections.append((filePos, UInt64(n), (Self.partitionStart + UInt64(block)) * 2048))
            filePos += UInt64(n); rest64 -= UInt64(n)
            block += (n + 2047) / 2048
            if earliest, rest64 > 0 {
                ads += longAD(8192, 0, 0, kind: 1)
                largeSections.append((filePos, 8192, nil))
                filePos += 8192; rest64 -= 8192
                earliest = false
            }
        }
        meta(9, fileItem(situation: 9, type: 5, size: Self.largeSize, adKind: 1, ads: ads))
    }

    static func streamName(_ i: Int) -> String {
        let z = String(i)
        return String(repeating: "0", count: 5 - z.count) + z + ".m2ts"
    }
}
