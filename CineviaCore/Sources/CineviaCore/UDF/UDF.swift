/// UDF reader per ECMA-167 and OSTA UDF up to 2.60, built for Blu-ray and UHD (UDF 2.50):
/// anchor, Volume Descriptor Sequence, logical volume with type 1, metadata and sparable partitions,
/// file set, (extended) file entries, directories and files across any number of extents including
/// allocation extent descriptors, embedded data.
///
/// Not supported: virtual partition (VAT, written CD-R/DVD-R without finalization), evaluating
/// the sparing table (irrelevant for pressed and copied discs), streams and extended attributes.
public struct UDF: Filesystem {
    public let reader: any RangeReader
    public let label: String
    public let root: DiscImageItem
    /// Logical block size (2048 for optical media).
    public let blockSize: UInt64
    /// Highest UDF revision per the domain identifier, e.g. 0x0250.
    public let revision: UInt16
    /// Partition maps in the order of the Logical Volume Descriptor.
    let mappings: [Mapping]
    let strict: Bool
    public var kind: FileSystemKind { .udf }

    /// Partition map (ECMA-167 3/10.7, UDF 2.2.8-2.2.10).
    enum Mapping: Sendable {
        /// Logical block n lies in the image at (start + n) * blockSize.
        case physical(start: UInt64, length: UInt64)
        /// Blocks lie in the metadata file; its extents point into the image.
        case metadata(sections: [Segment])
    }

    public var description: String {
        let r = String(revision, radix: 16)
        let parts = mappings.map { a -> String in
            switch a {
            case let .physical(s, l): "physical(\(s)+\(l))"
            case let .metadata(fromPoint): "metadata(\(fromPoint.count) extents)"
            }
        }
        return "UDF \(r.prefix(r.count - 2)).\(r.suffix(2)), block \(blockSize), partitions: \(parts.joined(separator: ", "))"
    }

    // MARK: Opening

    public static func openFile(_ reader: any RangeReader, strict: Bool = false) async throws -> UDF {
        let (sector, anchor) = try await searchAnchor(reader)
        let mainVDS = Segment(position: UInt64(anchor.le32(20)) * sector, length: UInt64(anchor.le32(16)))
        let reserveVDS = Segment(position: UInt64(anchor.le32(28)) * sector, length: UInt64(anchor.le32(24)))
        let vds: VolumeDescriptors
        do {
            vds = try await readVDS(reader, mainVDS, sector: sector, strict: strict)
        } catch {
            vds = try await readVDS(reader, reserveVDS, sector: sector, strict: strict)
        }
        guard let lvd = vds.logicalVolume else { throw DiscImageError.broken("no Logical Volume Descriptor") }
        let bs = UInt64(lvd.le32(212))
        guard bs >= 512, bs.nonzeroBitCount == 1 else { throw DiscImageError.broken("block size \(bs)") }
        let domain = lvd.part(216 + 1, 23)
        guard domain.starts(with: Array("*OSTA UDF Compliant".utf8)) else {
            throw DiscImageError.notSupported("domain \(String(decoding: domain, as: UTF8.self))")
        }
        let revision = lvd.le16(216 + 24)

        // Partition maps: first the physical ones, then the metadata ones (which refer to physical ones).
        let count = Int(lvd.le32(268))
        let tablesLength = Int(lvd.le32(264))
        var o = 440
        var raw: [(type: UInt8, data: [UInt8])] = []
        for _ in 0..<count {
            guard o + 2 <= 440 + tablesLength else { throw DiscImageError.broken("partition table") }
            let type = lvd.u8(o), length = Int(lvd.u8(o + 1))
            guard length >= 6 else { throw DiscImageError.broken("partition map length \(length)") }
            raw.append((type, lvd.part(o, length)))
            o += length
        }
        func physical(_ number: UInt16) throws -> Mapping {
            guard let pd = vds.partitions[number] else { throw DiscImageError.broken("partition \(number) missing") }
            return .physical(start: UInt64(pd.le32(188)), length: UInt64(pd.le32(192)))
        }
        var mappings: [Mapping] = []
        var metadataOpen: [(index: Int, physicalIndex: Int, file: UInt32, mirror: UInt32)] = []
        for (i, m) in raw.enumerated() {
            switch m.type {
            case 1:
                mappings.append(try physical(m.data.le16(4)))
            case 2:
                let identifier = String(decoding: m.data.part(5, 23), as: UTF8.self)
                    .trimmingTrailing { $0 == "\0" || $0 == " " }
                let number = m.data.le16(38)
                if identifier == "*UDF Metadata Partition" {
                    // Placeholder until the physical partition is known.
                    mappings.append(.physical(start: 0, length: 0))
                    let physIndex = raw.firstIndex { $0.type == 1 && $0.data.le16(4) == number }
                    guard let p = physIndex else { throw DiscImageError.broken("metadata without partition \(number)") }
                    metadataOpen.append((i, p, m.data.le32(40), m.data.le32(44)))
                } else if identifier == "*UDF Sparable Partition" {
                    mappings.append(try physical(number))
                } else {
                    throw DiscImageError.notSupported("partition type \(identifier)")
                }
            default:
                throw DiscImageError.notSupported("partition map type \(m.type)")
            }
        }

        var udf = UDF(reader: reader, label: dstring(lvd.part(84, 128)),
                      root: DiscImageItem(name: "", isDirectory: true, size: 0, sections: []),
                      blockSize: bs, revision: revision, mappings: mappings, strict: strict)

        for m in metadataOpen {
            var sections: [Segment]?
            var lastError: Error?
            for block in [m.file, m.mirror] where block != 0xFFFF_FFFF {
                do {
                    let e = try await udf.item(on: Address(block: block, partition: UInt16(m.physicalIndex)), name: "")
                    sections = e.sections
                    break
                } catch { lastError = error }
            }
            guard let a = sections else { throw lastError ?? DiscImageError.broken("metadata file") }
            var new = udf.mappings
            new[m.index] = .metadata(sections: a)
            udf = UDF(reader: reader, label: udf.label, root: udf.root, blockSize: bs,
                      revision: revision, mappings: new, strict: strict)
        }

        // File Set Descriptor -> root directory.
        let fsdPlace = Address(lvd, 248 + 4)
        let fsd = try await udf.readBlock(fsdPlace)
        _ = try Day.readFile(fsd, expected: .fileSet, situation: strict ? fsdPlace.block : nil)
        var root = try await udf.item(on: Address(fsd, 400 + 4), name: "")
        guard root.isDirectory else { throw DiscImageError.broken("root is not a directory") }
        root.name = "/"
        return UDF(reader: reader, label: udf.label, root: root, blockSize: bs,
                   revision: revision, mappings: udf.mappings, strict: strict)
    }

    /// Anchor Volume Descriptor Pointer at sector 256, 512, N-256 or N-1 (ECMA-167 3/8.4.2.1),
    /// for sector sizes 2048, 4096, 512.
    static func searchAnchor(_ reader: any RangeReader) async throws -> (UInt64, [UInt8]) {
        for sector: UInt64 in [2048, 4096, 512] {
            let n = reader.size / sector
            for nr in [256, 512, n &- 256, n &- 1] where nr < n && nr >= 256 {
                let d = try await reader.readInto((nr * sector)..<(nr * sector + 512))
                if let t = try? Day.readFile(d, expected: .anchor), t.situation == UInt32(truncatingIfNeeded: nr) {
                    return (sector, d)
                }
            }
        }
        throw DiscImageError.noKnownFilesystem
    }

    struct VolumeDescriptors {
        var logicalVolume: [UInt8]?
        var lvdEpisode: UInt32 = 0
        var partitions: [UInt16: [UInt8]] = [:]
        var partitionEpisode: [UInt16: UInt32] = [:]
    }

    /// Volume Descriptor Sequence; per kind, the descriptor with the highest sequence number wins.
    static func readVDS(_ reader: any RangeReader, _ range: Segment, sector: UInt64, strict: Bool) async throws -> VolumeDescriptors {
        var v = VolumeDescriptors()
        var pos = range.position!
        var end = pos + range.length
        var steps = 0
        while pos + sector <= end, pos + sector <= reader.size, steps < 4096 {
            steps += 1
            let d = try await reader.readInto(pos..<(pos + sector))
            let t = try Day.readFile(d, situation: strict ? UInt32(pos / sector) : nil)
            switch Identifier(rawValue: t.identifier) {
            case .terminating?:
                return v
            case .volumePointer?:
                pos = UInt64(d.le32(24)) * sector
                end = pos + UInt64(d.le32(20))
                continue
            case .logicalVolume?:
                let episode = d.le32(16)
                if v.logicalVolume == nil || episode >= v.lvdEpisode { v.logicalVolume = d; v.lvdEpisode = episode }
            case .partition?:
                let episode = d.le32(16), number = d.le16(22)
                let content = String(decoding: d.part(25, 6), as: UTF8.self)
                if content == "+NSR02" || content == "+NSR03", episode >= v.partitionEpisode[number] ?? 0 {
                    v.partitions[number] = d; v.partitionEpisode[number] = episode
                }
            default:
                break
            }
            pos += sector
        }
        if v.logicalVolume == nil { throw DiscImageError.broken("Volume Descriptor Sequence without terminator") }
        return v
    }

    // MARK: Addresses

    /// Maps `length` bytes from logical block `address` onto extents in the image.
    func map(_ address: Address, length: UInt64) throws -> [Segment] {
        guard Int(address.partition) < mappings.count else {
            throw DiscImageError.broken("partition reference \(address.partition)")
        }
        switch mappings[Int(address.partition)] {
        case let .physical(start, size):
            if strict, size > 0, UInt64(address.block) + (length + blockSize - 1) / blockSize > size {
                throw DiscImageError.broken("block \(address.block) outside the partition")
            }
            return [Segment(position: (start + UInt64(address.block)) * blockSize, length: length)]
        case let .metadata(sections):
            var result: [Segment] = []
            var searched = UInt64(address.block) * blockSize
            var rest = length
            var filePos: UInt64 = 0
            for a in sections where rest > 0 {
                let aEnd = filePos + a.length
                defer { filePos = aEnd }
                guard searched < aEnd else { continue }
                let n = min(rest, aEnd - searched)
                result.append(Segment(position: a.position.map { $0 + searched - filePos }, length: n))
                searched += n
                rest -= n
            }
            if rest > 0 { throw DiscImageError.broken("block \(address.block) outside the metadata file") }
            return result
        }
    }

    func readBlock(_ address: Address) async throws -> [UInt8] {
        try await readBytes(map(address, length: blockSize))
    }

    func readBytes(_ sections: [Segment]) async throws -> [UInt8] {
        var d: [UInt8] = []
        for a in sections {
            guard let p = a.position else { d += [UInt8](repeating: 0, count: Int(a.length)); continue }
            let end = min(p + a.length, reader.size)
            guard p < end else { throw DiscImageError.broken("extent past the end of the image") }
            d += try await reader.readInto(p..<end)
        }
        return d
    }

    // MARK: File Entries

    /// Reads the (extended) file entry at `address` and resolves its allocations into extents.
    func item(on address: Address, name: String, depth: Int = 0) async throws -> DiscImageItem {
        guard depth < 16 else { throw DiscImageError.broken("too many indirect entries") }
        let fe = try await readBlock(address)
        let day = try Day.readFile(fe, situation: strict ? address.block : nil)
        let header: Int, lengthEA: Int, lengthAD: Int
        switch Identifier(rawValue: day.identifier) {
        case .fileEntry?:
            header = 176; lengthEA = Int(fe.le32(168)); lengthAD = Int(fe.le32(172))
        case .extendedFileEntry?:
            header = 216; lengthEA = Int(fe.le32(208)); lengthAD = Int(fe.le32(212))
        case .indirectEntry?:
            return try await item(on: Address(fe, 36 + 4), name: name, depth: depth + 1)
        default:
            throw DiscImageError.broken("no file entry at block \(address.block) (tag identifier \(day.identifier))")
        }
        let fileType = fe.u8(16 + 11)
        let adKind = Int(fe.le16(16 + 18) & 0x7)
        let size = fe.le64(56)
        let adStart = header + lengthEA
        guard adStart + lengthAD <= fe.count else { throw DiscImageError.broken("allocation descriptors too long") }

        var sections: [Segment]
        var extents = 1
        if adKind == 3 {
            // The data is stored in the file entry itself.
            let fePlace = try map(address, length: blockSize)
            guard fePlace.count == 1, let p = fePlace[0].position else { throw DiscImageError.broken("embedded data") }
            sections = [Segment(position: p + UInt64(adStart), length: min(size, UInt64(lengthAD)))]
        } else {
            let allocations = try await readAllocations(fe.part(adStart, lengthAD), kind: adKind, partition: address.partition)
            extents = allocations.count
            sections = []
            var rest = size
            for z in allocations where rest > 0 {
                let n = min(rest, z.length)
                if z.kind == 0 {
                    sections += try map(z.address, length: n)
                } else {
                    sections.append(Segment(position: nil, length: n))
                }
                rest -= n
            }
            if rest > 0 {
                if strict { throw DiscImageError.broken("extents shorter than the file (\(name))") }
                sections.append(Segment(position: nil, length: rest))
            }
        }
        return DiscImageItem(name: name, isDirectory: fileType == 4, size: size,
                             sections: summarize(sections), extents: extents, internalValue: address.internalValue)
    }

    /// Reads short_ad (0), long_ad (1) or ext_ad (2) and follows allocation extent descriptors.
    func readAllocations(_ d: [UInt8], kind: Int, partition: UInt16, depth: Int = 0) async throws -> [Allocation] {
        guard depth < 1024 else { throw DiscImageError.broken("chain of allocation extents too long") }
        let size: Int
        switch kind {
        case 0: size = 8
        case 1: size = 16
        case 2: size = 20
        default: throw DiscImageError.notSupported("allocation type \(kind)")
        }
        var result: [Allocation] = []
        var o = 0
        while o + size <= d.count {
            let raw = d.le32(o)
            let length = UInt64(raw & 0x3FFF_FFFF), zKind = UInt8(raw >> 30)
            if length == 0 { break }
            let address: Address = switch kind {
            case 0: Address(block: d.le32(o + 4), partition: partition)
            case 1: Address(d, o + 4)
            default: Address(d, o + 12)
            }
            o += size
            if zKind == 3 {
                let aed = try await readBytes(map(address, length: min(length, blockSize)))
                _ = try Day.readFile(aed, expected: .allocationExtent, situation: strict ? address.block : nil)
                let n = Int(aed.le32(20))
                result += try await readAllocations(aed.part(24, n), kind: kind, partition: address.partition, depth: depth + 1)
                break  // nothing else follows in this area after the continuation
            }
            result.append(Allocation(kind: zKind, length: length, address: address))
        }
        return result
    }

    // MARK: Directories

    public func content(from directory: DiscImageItem) async throws -> [DiscImageItem] {
        guard directory.isDirectory else { throw DiscImageError.noDirectory(directory.name) }
        // The directory as one contiguous byte stream: file identifier descriptors may
        // span extent boundaries (fragmented directories).
        let d = try await file(directory).readInto(0..<directory.size)
        var result: [DiscImageItem] = []
        var o = 0
        while o + 38 <= d.count {
            let lengthIU = Int(d.le16(o + 36)), lengthFI = Int(d.u8(o + 19))
            let total = (38 + lengthIU + lengthFI + 3) & ~3
            guard o + 38 + lengthIU + lengthFI <= d.count else { throw DiscImageError.broken("file identifier truncated") }
            let fid = d.part(o, total)  // with padding bytes; the CRC length often includes them
            _ = try Day.readFile(fid, expected: .fileIdentifier)
            o += total
            let features = fid.u8(18)
            if features & 0x08 != 0 || features & 0x04 != 0 { continue }  // parent, deleted
            let name = cs0(fid.part(38 + lengthIU, lengthFI))
            var e = try await item(on: Address(fid, 20 + 4), name: name)
            if features & 0x02 != 0 { e.isDirectory = true }
            result.append(e)
        }
        return result
    }
}

/// Merges adjacent extents.
func summarize(_ a: [Segment]) -> [Segment] {
    var r: [Segment] = []
    for x in a where x.length > 0 {
        if let l = r.last {
            if let lp = l.position, let xp = x.position, lp + l.length == xp {
                r[r.count - 1].length += x.length; continue
            }
            if l.position == nil, x.position == nil { r[r.count - 1].length += x.length; continue }
        }
        r.append(x)
    }
    return r
}
