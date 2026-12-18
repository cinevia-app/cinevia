import Foundation
import Testing
@testable import CineviaCore

/// IFO files built by hand (field offsets as in libdvdread), plus a real image in ~/Testdaten.
@Suite("DVD (IFO)")
struct DVDTests {
    static func set(_ b: inout [UInt8], _ o: Int, _ values: [UInt8]) { for (i, w) in values.enumerated() { b[o + i] = w } }
    static func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    static var vmg: [UInt8] {
        var b = [UInt8](repeating: 0, count: 2 * 2048)
        set(&b, 0, Array("DVDVIDEO-VMG".utf8))
        set(&b, 0xC4, u32(1))
        // TT_SRPT: two titles in title set 1
        set(&b, 2048, u16(2) + u16(0) + u32(8 + 24 - 1))
        set(&b, 2048 + 8, [0, 1] + u16(3) + u16(0) + [1, 1] + u32(0))
        set(&b, 2048 + 20, [0, 1] + u16(1) + u16(0) + [1, 2] + u32(0))
        return b
    }

    static func pgc(time: [UInt8], audio: [Int], subtitles: [Int], cells: [(Int, Int)]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 0xEC + 24 * cells.count)
        b[3] = UInt8(cells.count)
        set(&b, 4, time)
        for (i, a) in audio.enumerated() { set(&b, 0x0C + 2 * i, u16(a)) }
        for (i, u) in subtitles.enumerated() { set(&b, 0x1C + 4 * i, u32(u)) }
        set(&b, 0xE8, u16(0xEC))
        for (i, (from, to)) in cells.enumerated() { set(&b, 0xEC + 24 * i + 8, u32(from)); set(&b, 0xEC + 24 * i + 20, u32(to)) }
        return b
    }

    static var vts: [UInt8] {
        var b = [UInt8](repeating: 0, count: 3 * 2048)
        set(&b, 0, Array("DVDVIDEO-VTS".utf8))
        set(&b, 0xC8, u32(1))
        set(&b, 0xCC, u32(2))
        set(&b, 0x200, [0x5C, 0x00])                                  // MPEG-2, PAL, 16:9, 720
        set(&b, 0x202, u16(2))
        set(&b, 0x204, [0x04, 0x05] + Array("de".utf8) + [0, 1, 0, 0])     // AC-3 6 channels de
        set(&b, 0x20C, [0xC4, 0x05] + Array("EN".utf8) + [0, 3, 0, 0])     // DTS 6 channels en, commentary
        set(&b, 0x254, u16(2))
        set(&b, 0x256, [0x01, 0] + Array("de".utf8) + [0, 1])
        set(&b, 0x25C, [0x01, 0] + Array("en".utf8) + [0, 9])              // forced
        // PTT_SRPT: title 1 with three chapters in PGC 1, title 2 with one in PGC 2
        let ptt = 2048
        set(&b, ptt, u16(2) + u16(0) + u32(31))
        set(&b, ptt + 8, u32(16) + u32(28))
        set(&b, ptt + 16, u16(1) + u16(1) + u16(1) + u16(2) + u16(1) + u16(3))
        set(&b, ptt + 28, u16(2) + u16(1))
        // PGCI with two chains
        let p1 = pgc(time: [0x01, 0x30, 0x00, 0x40 | 0x12], audio: [0x8000, 0x8100], subtitles: [0x8000_0000],
                     cells: [(100, 199), (200, 299)])
        let p2 = pgc(time: [0x00, 0x05, 0x00, 0x40], audio: [0x8000], subtitles: [0, Int(0x8000_0000) | 0 << 24 | 1 << 16],
                     cells: [(0, 9)])
        let pgci = 2 * 2048
        set(&b, pgci, u16(2) + u16(0) + u32(0))
        set(&b, pgci + 8, [0x81, 0, 0, 0] + u32(24))
        set(&b, pgci + 16, [0x82, 0, 0, 0] + u32(24 + p1.count))
        set(&b, pgci + 24, p1)
        set(&b, pgci + 24 + p1.count, p2)
        return b
    }

    @Test func titleTracksAndChapter() async throws {
        var broken = Self.vts
        broken[0] = 0   // IFO broken, the BUP applies
        let files = ["VIDEO_TS/VIDEO_TS.IFO": Self.vmg, "VIDEO_TS/VTS_01_0.IFO": broken, "VIDEO_TS/VTS_01_0.BUP": Self.vts]
        let d = try await DVDDisc.open(MemoryFileProvider(files: files))
        #expect(d.title.count == 2)
        let t = d.title[0]
        #expect(t.name == "title-1" && t.titleRecord == 1 && t.numberInTitleRecord == 1 && t.chapters == 3 && t.angle == 1)
        #expect(abs(t.duration - (5400 + 12.0 / 25)) < 0.001 && t.bytes == 200 * 2048)
        #expect(t.video == DVDVideo(mpeg: 2, norm: .pal, width: 720, height: 576, aspectRatio: "16:9") && t.video.frameRate == 25)
        #expect(t.audio.map(\.identifier) == [0x80, 0x89] && t.audio.map(\.format) == [.ac3, .dts])
        #expect(t.audio.map(\.language) == ["de", "en"] && t.audio.map(\.channels) == [6, 6] && t.audio[1].addition == 3)
        #expect(t.subtitles.map(\.identifier) == [0x20] && t.subtitles[0].language == "de")
        let z = d.title[1]
        #expect(z.duration == 300 && z.chapters == 1 && z.audio.map(\.identifier) == [0x80])
        #expect(z.subtitles.map(\.identifier) == [0x21] && z.subtitles[0].addition == 9)   // widescreen number
        #expect(d.mainTitle?.number == 1)

        await #expect(throws: DVDError.noVideoTS) { try await DVDDisc.open(MemoryFileProvider(files: [:])) }
        await #expect(throws: DVDError.self) {
            try await DVDDisc.open(MemoryFileProvider(files: ["VIDEO_TS/VIDEO_TS.IFO": [UInt8](repeating: 0, count: 4096)]))
        }
    }

    @Test func playTime() {
        #expect(ProgramChain.time([0x01, 0x42, 0x10, 0x40]) == 6130)
        #expect(abs(ProgramChain.time([0x00, 0x00, 0x01, 0xC0 | 0x15]) - (1 + 15 / 29.97)) < 1e-9)
        #expect(ProgramChain.time([0, 0]) == 0)
    }

    static let gattaca = RealDiscImagesTests.dvd

    /// Cross-check with ffprobe on the mounted disc (2026-11-08): VTS_01_1.VOB has MPEG-2
    /// 720x576 16:9 25 fps, AC-3 0x80 (2 channels), 0x81 and 0x82 (6), subtitles 0x21 through 0x2d.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func gattacaFromTheDiscImage() async throws {
        let fs = try await DiscImage.openFile(LocalFile(path: Self.gattaca))
        let d = try await DVDDisc.open(try await DiscImageFiles.openFile(fs))
        let t = try #require(d.mainTitle)
        #expect(d.title.count == 1 && t.number == 1 && t.chapters == 28)
        #expect(Int(t.duration) == 1 * 3600 + 42 * 60 + 10)       // 106 min with PAL speedup
        #expect(t.bytes == 3 * 1_073_739_776 + 194_586_624)   // VTS_01_1 through _4.VOB
        #expect(t.video == DVDVideo(mpeg: 2, norm: .pal, width: 720, height: 576, aspectRatio: "16:9"))
        #expect(t.audio.map(\.identifier) == [0x80, 0x81, 0x82] && t.audio.map(\.channels) == [2, 6, 6])
        #expect(t.audio.map(\.language) == ["en", "en", "de"] && t.audio.allSatisfy { $0.format == .ac3 })
        #expect(t.subtitles.map(\.identifier) == Array(0x20...0x2D))
        #expect(t.subtitles.prefix(2).map(\.language) == ["en", "de"])
        // Chapter times: cross-check with a separate Python reader of the IFO (PTT_SRPT, program map,
        // cell times) on the mounted disc, 2026-11-09
        let expected = [0, 236.64, 484.52, 634.32, 962.88, 1122.6, 1263.8, 1385.24, 1823.76, 1978.68, 2132.08, 2477.88, 2563.08, 2802.44,
                    2924.52, 3423.28, 3752.4, 3969.64, 4126.92, 4251.16, 4434.48, 4735.08, 5002.0, 5098.6, 5227.08, 5521.12, 5621.88, 5761.64]
        #expect(t.chapterStarts.count == 28)
        for (a, b) in zip(t.chapterStarts, expected) { #expect(abs(a - b) < 0.001, "\(a) instead of \(b)") }
    }

    /// Structure for players: cross-check with a separate Python reader of VTS_01_0.IFO (C_PBKT,
    /// C_POSIT, color table, VTS_TMAPTI, VTS_VOBU_ADMAP) on the mounted disc, 2026-11-09.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func gattacaStructure() async throws {
        let fs = try await DiscImage.openFile(LocalFile(path: Self.gattaca))
        let d = try await DVDDisc.open(try await DiscImageFiles.openFile(fs))
        let t = try #require(d.mainTitle)
        #expect(t.chains == [1])
        let s = try #require(d.titleRecords[t.titleRecord])
        let k = try #require(s.chains[1])
        #expect(k.cells.count == 28 && k.programMap == Array(1...28))
        #expect(k.cells[0] == DVDCell(block: .none, angleBlock: false, seamless: false, nested: false, duration: k.cells[0].duration,
                                       firstSector: 0, firstILVUEnd: 0, lastVOBU: 63859, lastSector: 64004, vobID: 1, cellID: 1))
        #expect(k.cells[1].firstSector == 64005 && k.cells[1].lastSector == 132_929 && k.cells[1].cellID == 2)
        #expect(k.cells[27].firstSector == 1_577_419 && k.cells[27].lastVOBU == 1_667_832 && k.cells[27].lastSector == 1_667_873)
        #expect(k.cells.allSatisfy { !$0.angleBlock && $0.vobID == 1 })
        #expect(abs(k.cells.map(\.duration).reduce(0, +) - k.duration) < 1)
        #expect(Array(k.colorTable.prefix(4)) == [0xB48080, 0x248080, 0x7D8080, 0xD78080] && k.colorTable.count == 16)
        let z = try #require(s.timeMaps[1])
        #expect(z.unit == 3 && z.items.count == 2043)
        #expect(z.items.prefix(3).map(\.sector) == [0x1C5, 0x332, 0x6EA])
        #expect(z.items.last == .init(sector: 0x19_72D2, discontinuous: true) && z.items.filter(\.discontinuous).count == 28)
        #expect(s.vobuAddresses.count == 12730 && Array(s.vobuAddresses.prefix(4)) == [0, 136, 176, 212] && s.vobuAddresses.last == 1_667_832)
        #expect(zip(s.vobuAddresses, s.vobuAddresses.dropFirst()).allSatisfy { $0 < $1 })
    }
}
