/// ISO 9660 reader (ECMA-119), with Joliet names and files made of multiple extents (> 4 GB).
/// Rock Ridge is not evaluated yet; without Joliet the ISO names remain (without ";1").
public struct ISO9660: Filesystem {
    public static let sector = 2048
    public let reader: any RangeReader
    public let label: String
    public let root: DiscImageItem
    public let blockSize: UInt64
    public let joliet: Bool
    public var kind: FileSystemKind { .iso9660 }

    public static func openFile(_ reader: any RangeReader) async throws -> ISO9660 {
        var primary: [UInt8]?
        var jolietDescriptor: [UInt8]?
        var sectorNr: UInt64 = 16
        while sectorNr < 16 + 64 {
            let pos = sectorNr * UInt64(sector)
            guard pos + UInt64(sector) <= reader.size else { break }
            let d = try await reader.readInto(pos..<(pos + UInt64(sector)))
            guard d.part(1, 5) == Array("CD001".utf8) else { break }
            switch d[0] {
            case 1: primary = primary ?? d
            case 2 where isJoliet(d): jolietDescriptor = jolietDescriptor ?? d
            case 255: sectorNr = .max - 1
            default: break
            }
            sectorNr += 1
        }
        guard let pvd = primary else { throw DiscImageError.noKnownFilesystem }
        let d = jolietDescriptor ?? pvd
        let bs = UInt64(d.le16(128))
        guard bs == 512 || bs == 1024 || bs == 2048 else {
            throw DiscImageError.broken("block size \(bs)")
        }
        let joliet = jolietDescriptor != nil
        let name = joliet ? ucs2(d.part(40, 32)) : ascii(d.part(40, 32))
        guard let w = record(d.part(156, 34), blockSize: bs, joliet: joliet) else {
            throw DiscImageError.broken("root directory")
        }
        return ISO9660(reader: reader, label: name, root: w.item, blockSize: bs, joliet: joliet)
    }

    public func content(from directory: DiscImageItem) async throws -> [DiscImageItem] {
        guard directory.isDirectory else { throw DiscImageError.noDirectory(directory.name) }
        // real directories are at most a few MB; do not read in a corrupted length field
        guard directory.size <= 16 << 20 else { throw DiscImageError.broken("directory \(directory.name) with \(directory.size) bytes") }
        let data = try await file(directory).readInto(0..<directory.size)
        var result: [DiscImageItem] = []
        var o = 0
        var open: DiscImageItem?   // file made of multiple extents, not yet complete
        while o < data.count {
            let length = Int(data[o])
            if length == 0 {
                // Records do not cross a sector boundary: the rest of the sector is padding.
                o = (o / Self.sector + 1) * Self.sector
                continue
            }
            guard length >= 34, o + length <= data.count else { throw DiscImageError.broken("directory record at \(o)") }
            let s = data.part(o, length)
            o += length
            guard let r = Self.record(s, blockSize: blockSize, joliet: joliet) else { continue }
            if r.isSelfOrParent { continue }
            if var soFar = open {
                soFar.sections += r.item.sections
                soFar.extents += 1
                soFar.size += r.item.size
                open = r.furtherExtents ? soFar : nil
                if !r.furtherExtents { result.append(soFar) }
            } else if r.furtherExtents {
                open = r.item
            } else {
                result.append(r.item)
            }
        }
        if let rest = open { result.append(rest) }
        return result
    }

    struct Record { var item: DiscImageItem; var isSelfOrParent: Bool; var furtherExtents: Bool }

    static func record(_ s: [UInt8], blockSize: UInt64, joliet: Bool) -> Record? {
        guard s.count >= 34 else { return nil }
        let extAttr = UInt64(s[1])
        let situation = UInt64(s.le32(2))
        let length = UInt64(s.le32(10))
        let flags = s[25]
        let nameLength = Int(s[32])
        let rawName = s.part(33, nameLength)
        let itself = nameLength == 1 && (rawName[0] == 0 || rawName[0] == 1)
        var name: String
        if itself { name = rawName[0] == 0 ? "." : ".." }
        else if joliet { name = ucs2(rawName) }
        else { name = ascii(rawName) }
        if !itself {
            if let i = name.lastIndex(of: ";") { name = String(name[..<i]) }
            if name.hasSuffix(".") { name.removeLast() }
        }
        let start = (situation + extAttr) * blockSize
        let e = DiscImageItem(name: name, isDirectory: flags & 0x02 != 0, size: length,
                              sections: length == 0 ? [] : [Segment(position: start, length: length)],
                              internalValue: situation)
        return Record(item: e, isSelfOrParent: itself, furtherExtents: flags & 0x80 != 0)
    }

    static func isJoliet(_ d: [UInt8]) -> Bool {
        let esc = d.part(88, 3)
        return esc == [0x25, 0x2F, 0x40] || esc == [0x25, 0x2F, 0x43] || esc == [0x25, 0x2F, 0x45]
    }

    static func ascii(_ b: [UInt8]) -> String {
        String(decoding: b, as: UTF8.self).trimmingTrailing { $0 == " " || $0 == "\0" }
    }

    static func ucs2(_ b: [UInt8]) -> String {
        var units: [UInt16] = []
        var i = 0
        while i + 1 < b.count { units.append(UInt16(b[i]) << 8 | UInt16(b[i + 1])); i += 2 }
        return String(decoding: units, as: UTF16.self).trimmingTrailing { $0 == " " || $0 == "\0" }
    }
}

extension String {
    func trimmingTrailing(_ method: (Character) -> Bool) -> String {
        var s = self
        while let l = s.last, method(l) { s.removeLast() }
        return s
    }
}
