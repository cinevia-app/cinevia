import Testing
@testable import CineviaCore

@Suite("UDF 2.50 (synthetic)")
struct UDF250Tests {
    @Test func opensMetadataPartition() async throws {
        let t = UDF250TestDiscImage()
        let udf = try await UDF.openFile(t.discImage, strict: true)
        #expect(udf.label == "TESTMOVIE_250")
        #expect(udf.revision == 0x0250)
        #expect(udf.blockSize == 2048)
        let names = try await udf.content(from: udf.root).map(\.name)
        #expect(names == ["BDMV", "Grüße – 日本.txt", "large.m2ts"]) // language-check: german-data
    }

    @Test func fragmentedDirectoryWithAED() async throws {
        let t = UDF250TestDiscImage()
        let udf = try await UDF.openFile(t.discImage, strict: true)
        let stream = try await udf.item(path: "/BDMV/STREAM")
        #expect(stream.isDirectory)
        // Directory data lies in four extents (metadata blocks 10, 30, 12, 50).
        #expect(stream.sections.count == 4)
        let children = try await udf.content(from: stream)
        #expect(children.count == UDF250TestDiscImage.countStreams)
        #expect(children.map(\.name) == (0..<UDF250TestDiscImage.countStreams).map(UDF250TestDiscImage.streamName))
        for (i, k) in children.enumerated() {
            #expect(k.size == UInt64(100 + i))
            let expected = (UDF250TestDiscImage.partitionStart + 1000 + UInt64(i)) * 2048
            #expect(k.sections == [Segment(position: expected, length: UInt64(100 + i))])
        }
        let content = try await udf.file(children[7]).readInto(0..<children[7].size)
        let start = children[7].sections[0].position!
        #expect(content == (0..<UInt64(107)).map { ThinDiscImage.pattern(start + $0) })
    }

    @Test func classicFileEntryAndEmbeddedData() async throws {
        let udf = try await UDF.openFile(UDF250TestDiscImage().discImage, strict: true)
        let index = try await udf.item(path: "/BDMV/index.bdmv")
        let d = try await udf.file(index).readInto(0..<8)
        #expect(String(decoding: d, as: UTF8.self) == "INDX0200")
        let text = try await udf.item(path: "/Grüße – 日本.txt") // language-check: german-data
        let t = try await udf.file(text).readInto(0..<text.size)
        #expect(String(decoding: t, as: UTF8.self) == "Hello from the file entry")
    }

    @Test func fileOverFiveGBWithGap() async throws {
        let t = UDF250TestDiscImage()
        let udf = try await UDF.openFile(t.discImage, strict: true)
        let large = try await udf.item(path: "/large.m2ts")
        #expect(large.size == UDF250TestDiscImage.largeSize)
        let sum = large.sections.reduce(0) { $0 + $1.length }
        #expect(sum == large.size)
        let file = udf.file(large)
        // Samples: start, across the gap, across an extent boundary, past 4 GB, end.
        let limit1 = UInt64(UDF250TestDiscImage.maxExtent)
        let samples: [Range<UInt64>] = [
            0..<4096,
            (limit1 - 100)..<(limit1 + 8192 + 100),
            (2 * limit1 + 8192 - 50)..<(2 * limit1 + 8192 + 50),
            (4 << 30) + 12345..<((4 << 30) + 12345 + 70000),
            (large.size - 1000)..<large.size,
        ]
        for p in samples {
            let actual = try await file.readInto(p)
            #expect(actual == expected(p, t.largeSections), "range \(p)")
        }
    }

    func expected(_ b: Range<UInt64>, _ sections: [(UInt64, UInt64, UInt64?)]) -> [UInt8] {
        b.map { x in
            let a = sections.first { x >= $0.0 && x < $0.0 + $0.1 }!
            return a.2.map { ThinDiscImage.pattern($0 + x - a.0) } ?? 0
        }
    }

    @Test func mirrorReplacedBrokenMetadataFile() async throws {
        let udf = try await UDF.openFile(UDF250TestDiscImage(mainBroken: true).discImage, strict: true)
        #expect(try await udf.item(path: "/BDMV/STREAM/00042.m2ts").size == 142)
        await #expect(throws: DiscImageError.self) {
            try await UDF.openFile(UDF250TestDiscImage(mirrorBroken: true, mainBroken: true).discImage)
        }
    }

    @Test func overCache() async throws {
        let t = UDF250TestDiscImage()
        let udf = try await DiscImage.openFile(Cache(t.discImage, blockSize: 16 * 1024))
        #expect(udf.kind == .udf)
        #expect(try await udf.all().count == 3 + 2 + UDF250TestDiscImage.countStreams)
    }

    @Test func noUDF() async throws {
        await #expect(throws: DiscImageError.noKnownFilesystem) {
            try await UDF.openFile(MemoryReader([UInt8](repeating: 0, count: 1 << 20)))
        }
    }
}
