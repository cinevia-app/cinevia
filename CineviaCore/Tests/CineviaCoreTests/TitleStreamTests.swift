import Foundation
import Testing
@testable import CineviaCore

/// Title stream: clips of a playlist or cells of a DVD title as one continuous file.
@Suite("Title stream", .enabled(if: FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")))
struct TitleStreamTests {
    static let testMedia = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../check/test-media").standardized.path // language-check: german-data

    /// Folder as a UDF image (hdiutil makehybrid).
    static func discImage(_ folder: String) throws -> String {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("titlestream-\(UUID().uuidString).iso").path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-o", target, "-default-volume-name", "TEST", folder]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw DiscImageError.broken("hdiutil \(p.terminationStatus)") }
        return target
    }

    static func readInto(_ path: String, _ b: Range<UInt64>) throws -> [UInt8] {
        let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? h.close() }
        try h.seek(toOffset: b.lowerBound)
        return Array(try h.read(upToCount: Int(b.count)) ?? Data())
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: testMedia + "/bdmv-two-clips"))) // language-check: german-data
    func twoClips() async throws {
        let folder = Self.testMedia + "/bdmv-two-clips" // language-check: german-data
        let path = try Self.discImage(folder)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let file = try LocalFile(path: path)
        let files = try await DiscImageFiles.openFile(try await DiscImage.openFile(file))
        let disc = try await BlurayDisc.open(files)
        let p = try #require(disc.mainPlaylist)
        let t = try await TitleStream.bluray(files, disc, playlist: p)
        #expect(t.kind == .m2ts && t.parts.map(\.clip) == ["00000", "00001"])
        // Expected: both clips complete (IN at the first entry point, OUT after the last frame)
        let clips = ["00000", "00001"].map { folder + "/BDMV/STREAM/\($0).m2ts" }
        var expected: [UInt8] = []
        for (c, part) in zip(clips, t.parts) {
            let g = UInt64(try FileManager.default.attributesOfItem(atPath: c)[.size] as! Int)
            #expect(part.inClip == 0 && part.length == g, "\(c): \(part)")
            expected += try Self.readInto(c, 0..<g)
        }
        let actual = try await t.reader(file).readInto(0..<t.size)
        #expect(actual == expected)
    }

    /// IN and OUT in the middle of the clip: from the entry point before IN up to just before the first one at or after OUT.
    @Test func rangeFromTheEPMap() {
        let eps = (0..<10).map { BlurayClipInfo.EntryPoint(pts: Int64(90000 + $0 * 90000), spn: Int64($0 * 1000)) }
        let c = BlurayClipInfo(streams: [BlurayStream(kind: .video, pid: 0x1011, codingType: 0x1B, language: nil)],
                               entryPoints: [0x1011: eps], sourcePacketCount: 10000, presentationStart: nil, presentationEnd: nil)
        var i = BlurayPlayItem(clip: "00000", codec: "M2TS", inTime: 45000 * 3 + 100, outTime: 45000 * 6, connectionCondition: 1, angles: 1, streams: [])
        #expect(TitleStream.range(i, c, clipSize: 1_920_000) == 192_000 * 2..<192_000 * 5)
        i.inTime = 45000
        #expect(TitleStream.range(i, c, clipSize: 1_920_000) == 0..<192_000 * 5)
        i.inTime = 45000 * 3 + 100
        i.outTime = 45000 * 20
        #expect(TitleStream.range(i, c, clipSize: 1_920_000) == 192_000 * 2..<1_920_000)
        #expect(TitleStream.range(i, nil, clipSize: 1234) == 0..<1234)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: testMedia + "/dvd-pal-two-chapters"))) // language-check: german-data
    func dvdFromOneVOB() async throws {
        let folder = Self.testMedia + "/dvd-pal-two-chapters" // language-check: german-data
        let path = try Self.discImage(folder)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let file = try LocalFile(path: path)
        let files = try await DiscImageFiles.openFile(try await DiscImage.openFile(file))
        let dvd = try await DVDDisc.open(files)
        let title = try #require(dvd.mainTitle)
        let t = try await TitleStream.dvd(files, dvd, title: title)
        #expect(t.kind == .mpegPs)
        let vob = folder + "/VIDEO_TS/VTS_01_1.VOB"
        var expected: [UInt8] = []
        for part in t.parts { expected += try Self.readInto(vob, part.inClip..<part.inClip + part.length) }
        #expect(t.size == title.bytes)
        #expect(try await t.reader(file).readInto(0..<t.size) == expected)
    }

    /// Gattaca: one title across VTS_01_1 through _4.VOB; the stream is exactly the four VOBs.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: RealDiscImagesTests.dvd)))
    func gattacaOverFourVOBs() async throws {
        let file = try LocalFile(path: RealDiscImagesTests.dvd)
        let fs = try await DiscImage.openFile(file)
        let files = try await DiscImageFiles.openFile(fs)
        let dvd = try await DVDDisc.open(files)
        let t = try await TitleStream.dvd(files, dvd, title: try #require(dvd.mainTitle))
        #expect(t.size == 3 * 1_073_739_776 + 194_586_624 && t.parts.count == 28)
        let l = t.reader(file)
        for k in 1...4 {
            let e = try #require(files.item("VIDEO_TS/VTS_01_\(k).VOB"))
            let vob = fs.file(e)
            let fromPoint = UInt64(k - 1) * 1_073_739_776
            // start and end of each VOB at its position in the stream
            #expect(try await l.readInto(fromPoint..<fromPoint + 4096) == (try await vob.readInto(0..<4096)))
            #expect(try await l.readInto(fromPoint + e.size - 4096..<fromPoint + e.size) == (try await vob.readInto(e.size - 4096..<e.size)))
        }
    }

    // MARK: Angles (server session 28)

    /// NAV sector as on a DVD: pack header, system header, PCI from 0x26, DSI from 0x400 (substream 1).
    static func nav(vobuEnd: UInt32, category: UInt16, ilvuEnd: UInt32, next: UInt32) -> [UInt8] {
        var d = [UInt8](repeating: 0, count: 2048)
        d.replaceSubrange(0..<14, with: [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 0x01, 0x89, 0xC3, 0xF8])
        d.replaceSubrange(14..<20, with: [0, 0, 1, 0xBB, 0, 18])
        d.replaceSubrange(0x26..<0x2D, with: [0, 0, 1, 0xBF, 0x03, 0xD4, 0x00])
        d.replaceSubrange(0x400..<0x407, with: [0, 0, 1, 0xBF, 0x03, 0xFA, 0x01])
        func be32(_ o: Int, _ v: UInt32) { d.replaceSubrange(o..<o + 4, with: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]) }
        be32(0x407 + 8, vobuEnd)
        d[0x407 + 32] = UInt8(category >> 8); d[0x407 + 33] = UInt8(category & 0xFF)
        be32(0x407 + 34, ilvuEnd)
        be32(0x407 + 38, next)
        return d
    }

    /// Angle block in 12 sectors: angle 1 in 0-1, 4-6, 9-10, angle 2 in between. The first ILVU has two
    /// VOBUs; NXT_ILVU_SA is only in the second (as with some authoring programs).
    @Test func ilvuChainTheFirstAngle() async throws {
        var sectors = (0..<12).map { i in [UInt8](repeating: UInt8(i), count: 2048) }
        sectors[0] = Self.nav(vobuEnd: 0, category: 0x6000, ilvuEnd: 1, next: 0)
        sectors[1] = Self.nav(vobuEnd: 0, category: 0x5000, ilvuEnd: 0, next: 3)
        sectors[4] = Self.nav(vobuEnd: 2, category: 0x7000, ilvuEnd: 2, next: 5)
        sectors[9] = Self.nav(vobuEnd: 1, category: 0x7000, ilvuEnd: 1, next: 0x7FFF_FFFF)
        let l = MemoryReader(sectors.flatMap { $0 })
        let r = try await TitleStream.ilvus(l, from: 0, to: 11 * 2048)
        let k: UInt64 = 2048
        let expected: [Range<UInt64>] = [0..<2 * k, 4 * k..<7 * k, 9 * k..<11 * k]
        #expect(r == expected)
        // Position in the stream: the ILVUs one after another
        let part = TitleStream.Part(from: 100, length: 7 * 2048, clip: "", inTime: 0, outTime: 0, inClip: 0, ranges: r)
        #expect(part.situation(0) == 100)
        #expect(part.situation(4 * k) == 100 + 2 * k)
        #expect(part.situation(10 * k + 5) == 100 + 6 * k + 5)
        #expect(part.situation(2 * k) == nil && part.situation(11 * k) == nil)
        // Without NAV at the start or without the ILVU flag: no title stream (501 as before)
        await #expect(throws: TitleStream.Problem.notPossible(.nested)) { try await TitleStream.ilvus(l, from: 2 * 2048, to: 11 * 2048) }
        sectors[0] = Self.nav(vobuEnd: 0, category: 0x0000, ilvuEnd: 1, next: 4)
        await #expect(throws: TitleStream.Problem.notPossible(.nested)) {
            try await TitleStream.ilvus(MemoryReader(sectors.flatMap { $0 }), from: 0, to: 11 * 2048)
        }
        // Reference backwards or past the cell end: the chain ends there
        sectors[0] = Self.nav(vobuEnd: 1, category: 0x7000, ilvuEnd: 1, next: 1)
        let short = try await TitleStream.ilvus(MemoryReader(sectors.flatMap { $0 }), from: 0, to: 11 * 2048)
        #expect(short == [0..<2 * k])
    }

    /// Cells of one angle: all outside the blocks, the k-th from each block (server session 29).
    @Test func cellsOneAngle() {
        func z(_ id: Int, _ block: DVDCell.Block, _ angle: Bool) -> DVDCell {
            DVDCell(block: block, angleBlock: angle, seamless: false, nested: angle, duration: 1, firstSector: UInt32(id),
                     firstILVUEnd: 0, lastVOBU: 0, lastSector: UInt32(id), vobID: 1, cellID: id)
        }
        let chain = [z(1, .none, false), z(2, .first, true), z(3, .middle, true), z(4, .last, true), z(5, .none, false),
                     z(6, .first, true), z(7, .last, true)]
        #expect(TitleStream.cells(chain, angle: 1).map(\.cellID) == [1, 2, 5, 6])
        #expect(TitleStream.cells(chain, angle: 2).map(\.cellID) == [1, 3, 5, 7])
        // Block with fewer angles: no cell there
        #expect(TitleStream.cells(chain, angle: 3).map(\.cellID) == [1, 4, 5])
    }

    /// Blu-ray PlayItem with angles: clip names of the additional angles (10 bytes each after count and flags).
    @Test func angleClipsThePlaylist() {
        var i = BlurayPlayItem(clip: "00001", codec: "M2TS", inTime: 0, outTime: 1, connectionCondition: 1, angles: 3, streams: [],
                               angleClips: ["00002", "00003"])
        #expect(i.clip(angle: 1) == "00001" && i.clip(angle: 2) == "00002" && i.clip(angle: 3) == "00003")
        #expect(i.clip(angle: 4) == "00001" && i.clip(angle: 0) == "00001")
        i.angleClips = []
        #expect(i.clip(angle: 2) == "00001")
        let p = BlurayPlaylist(name: "x", version: "0200", items: [i, BlurayPlayItem(clip: "00000", codec: "M2TS", inTime: 0, outTime: 1,
                                                                                    connectionCondition: 1, angles: 1, streams: [])], marks: [])
        #expect(p.angle == 3)
    }
}
