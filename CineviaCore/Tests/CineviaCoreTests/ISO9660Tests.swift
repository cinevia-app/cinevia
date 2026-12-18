import Testing
@testable import CineviaCore

/// Small hand-built ISO: a file made of three extents (like ISO level 3 for files > 4 GB),
/// directory records across a sector boundary.
@Suite("ISO 9660 (synthetic)")
struct ISO9660Tests {
    static func both32(_ v: UInt32) -> [UInt8] { le32(v) + [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func both16(_ v: UInt16) -> [UInt8] { le16(v) + [UInt8(v >> 8), UInt8(v & 0xFF)] }

    static func record(_ name: [UInt8], situation: UInt32, length: UInt32, flags: UInt8) -> [UInt8] {
        var s: [UInt8] = [0, 0] + both32(situation) + both32(length) + [UInt8](repeating: 0, count: 7)
        s += [flags, 0, 0] + both16(1) + [UInt8(name.count)] + name
        if s.count % 2 == 1 { s.append(0) }
        s[0] = UInt8(s.count)
        return s
    }

    static func discImage() -> (MemoryReader, [UInt8]) {
        var d = [UInt8](repeating: 0, count: 2048 * 64)
        let part = 2048 * 3
        let content = (0..<(3 * part)).map { UInt8(($0 * 7) % 256) }
        // Root at sector 20 (2 sectors), data of the parts at 30, 40, 50.
        var root = record([0], situation: 20, length: 4096, flags: 2) + record([1], situation: 20, length: 4096, flags: 2)
        for i in 0..<20 { root += record(Array("FILE\(i < 10 ? "0" : "")\(i).TXT;1".utf8), situation: 60, length: 5, flags: 0) }
        // Sector boundary: pad, the rest goes into sector 21.
        let firstSector = root.count
        root += [UInt8](repeating: 0, count: 2048 - firstSector)
        for (k, situation) in [UInt32(30), 40, 50].enumerated() {
            root += record(Array("LARGE.M2TS;1".utf8), situation: situation, length: UInt32(part), flags: k < 2 ? 0x80 : 0)
        }
        d.set(20 * 2048, root)
        for (k, situation) in [30, 40, 50].enumerated() { d.set(situation * 2048, Array(content[(k * part)..<((k + 1) * part)])) }
        d.set(60 * 2048, Array("hello".utf8))
        var pvd: [UInt8] = [1] + Array("CD001".utf8) + [1]
        pvd += [UInt8](repeating: 0, count: 2048 - pvd.count)
        pvd.set(40, Array("SYNTH".utf8) + [UInt8](repeating: 0x20, count: 27))
        pvd.set(80, both32(64)); pvd.set(128, both16(2048))
        pvd.set(156, record([0], situation: 20, length: 4096, flags: 2))
        d.set(16 * 2048, pvd)
        d.set(17 * 2048, [255] + Array("CD001".utf8) + [1])
        return (MemoryReader(d), content)
    }

    @Test func multipleExtentAndSectorBoundary() async throws {
        let (reader, content) = Self.discImage()
        let iso = try await ISO9660.openFile(reader)
        #expect(iso.label == "SYNTH")
        let children = try await iso.content(from: iso.root)
        #expect(children.count == 21)
        #expect(children[0].name == "FILE00.TXT")
        let large = try #require(children.first { $0.name == "LARGE.M2TS" })
        #expect(large.size == UInt64(content.count))
        #expect(large.sections.count == 3)
        #expect(try await iso.file(large).readInto(0..<large.size) == content)
        let small = try await iso.item(path: "/file05.txt")
        #expect(try await iso.file(small).readInto(0..<5) == Array("hello".utf8))
    }
}
