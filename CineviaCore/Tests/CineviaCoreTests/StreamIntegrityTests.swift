import Testing
@testable import CineviaCore

/// Damage from unreadable disc sectors, on synthetic streams (docs/server.md, "Damaged files").
@Suite("Stream integrity")
struct StreamIntegrityTests {
    static let none: StreamIntegrity.Step = { _ in }

    /// One second of a Blu-ray clip: 100 packets, the first with a clock reference. `clock` in seconds.
    static func second(_ clock: Double) -> [UInt8] {
        var r: [UInt8] = []
        for k in 0..<100 {
            var p = [UInt8](repeating: 0x55, count: 192)
            p[4] = 0x47; p[5] = 0x10; p[6] = k % 10 == 0 ? 0x01 : 0x11; p[7] = 0x10
            if k % 10 == 0 {
                let c = Int64((clock + Double(k) / 100) * 90_000)
                p[7] = 0x20; p[8] = 183; p[9] = 0x10
                p[10] = UInt8(c >> 25 & 0xFF); p[11] = UInt8(c >> 17 & 0xFF); p[12] = UInt8(c >> 9 & 0xFF); p[13] = UInt8(c >> 1 & 0xFF)
                p[14] = UInt8(c & 1) << 7
            }
            r += p
        }
        return r
    }

    static func clip(_ seconds: Range<Int>) -> [UInt8] { seconds.flatMap { second(Double($0)) } }

    static func zero(_ b: inout [UInt8], _ range: Range<Int>) { for i in range { b[i] = 0 } }

    /// Two clips one after another, the damage lies in the second one.
    @Test func blurayTimeAcrossParts() async throws {
        let one = Self.clip(600..<660)
        var two = Self.clip(100..<200)
        let second = 100 * 192
        Self.zero(&two, 30 * second..<40 * second)
        Self.zero(&two, 45 * second..<46 * second)
        Self.zero(&two, 80 * second..<80 * second + 192 * 32)
        let all = one + two
        let t = TitleStream(kind: .m2ts, sections: [Segment(position: 0, length: UInt64(all.count))], parts: [
            .init(from: 0, length: UInt64(one.count), clip: "00001", inTime: 600 * 45_000, outTime: 660 * 45_000, inClip: 0),
            .init(from: UInt64(one.count), length: UInt64(two.count), clip: "00002", inTime: 100 * 45_000, outTime: 200 * 45_000, inClip: 0),
        ])
        let r = try await StreamIntegrity.check(t, MemoryReader(all), step: Self.none)
        #expect(r.damage.count == 2 && r.bytes == UInt64(all.count))
        // seconds 30 to 40 and 45 to 46 of the second clip are one stretch, 60 s after the start
        #expect(abs(r.damage[0].from - 90) < 0.2 && abs(r.damage[0].to - 106) < 0.2 && r.damage[0].bytes == UInt64(11 * second))
        #expect(abs(r.damage[1].from - 140) < 0.2 && r.damage[1].bytes == 192 * 32)
    }

    @Test func blurayIntactAndOpenEnd() async throws {
        var b = Self.clip(0..<60)
        #expect(try await StreamIntegrity.m2ts(MemoryReader(b), duration: 60, step: Self.none).damage.isEmpty)
        Self.zero(&b, 50 * 19_200..<b.count)
        let r = try await StreamIntegrity.m2ts(MemoryReader(b), duration: 60, step: Self.none)
        #expect(r.damage.count == 1 && abs(r.damage[0].from - 49.9) < 0.2 && r.damage[0].to == 60)
    }

    @Test func dvdCells() async throws {
        var b = [UInt8](repeating: 0x33, count: 2048 * 200)
        for s in 0..<200 { b.replaceSubrange(s * 2048..<s * 2048 + 4, with: [0, 0, 1, 0xBA]) }
        let t = TitleStream(kind: .mpegPs, sections: [Segment(position: 0, length: UInt64(b.count))], parts: [
            .init(from: 0, length: 2048 * 100, clip: "", inTime: 0, outTime: 0, inClip: 0, duration: 50),
            .init(from: 2048 * 100, length: 2048 * 100, clip: "", inTime: 0, outTime: 0, inClip: 0, duration: 200),
        ])
        #expect(try await StreamIntegrity.check(t, MemoryReader(b), step: Self.none).damage.isEmpty)
        Self.zero(&b, 110 * 2048..<115 * 2048)
        let r = try await StreamIntegrity.check(t, MemoryReader(b), step: Self.none)
        #expect(r.damage == [.init(from: 70, to: 80, bytes: 5 * 2048)])
    }

    /// Copy protection: a decoy cell of a second with unreadable sectors is no reason to read the disc again
    @Test func dvdDecoyCell() async throws {
        var b = [UInt8](repeating: 0x33, count: 2048 * 200)
        for s in 0..<200 { b.replaceSubrange(s * 2048..<s * 2048 + 4, with: [0, 0, 1, 0xBA]) }
        Self.zero(&b, 20 * 2048..<60 * 2048)
        Self.zero(&b, 150 * 2048..<151 * 2048)
        let t = TitleStream(kind: .mpegPs, sections: [Segment(position: 0, length: UInt64(b.count))], parts: [
            .init(from: 0, length: 2048 * 100, clip: "", inTime: 0, outTime: 0, inClip: 0, duration: 1),
            .init(from: 2048 * 100, length: 2048 * 100, clip: "", inTime: 0, outTime: 0, inClip: 0, duration: 100),
        ])
        #expect(try await StreamIntegrity.check(t, MemoryReader(b), step: Self.none).damage == [.init(from: 51, to: 52, bytes: 2048)])
    }

    // MARK: Matroska

    static func e(_ id: [UInt8], _ c: [UInt8]) -> [UInt8] {
        let n = c.count
        return id + [0x10 | UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + c
    }

    /// One cluster per second with ten H.264 frames of two NAL units each; `without`: seconds that are missing.
    static func mkv(_ seconds: Int, without: Range<Int> = 0..<0) -> (file: [UInt8], clusters: [Int]) {
        let avcC: [UInt8] = [1, 100, 0, 40, 0xFF, 0xE1, 0, 0]
        let track = e([0xAE], e([0xD7], [1]) + e([0x73, 0xC5], [1]) + e([0x83], [1]) + e([0x86], Array("V_MPEG4/ISO/AVC".utf8)) + e([0x63, 0xA2], avcC))
        var s = e([0x15, 0x49, 0xA9, 0x66], e([0x44, 0x89], withUnsafeBytes(of: Double(seconds * 1000).bitPattern.bigEndian, Array.init)))
        s += e([0x16, 0x54, 0xAE, 0x6B], track)
        let ebml = e([0x1A, 0x45, 0xDF, 0xA3], e([0x42, 0x82], Array("matroska".utf8)))
        var starts: [Int] = []
        for k in 0..<seconds where !without.contains(k) {
            starts.append(ebml.count + 8 + s.count)
            var c = e([0xE7], [UInt8((k * 1000) >> 16 & 0xFF), UInt8((k * 1000) >> 8 & 0xFF), UInt8((k * 1000) & 0xFF)])
            for f in 0..<10 {
                let t = f * 100
                c += e([0xA3], [0x81, UInt8(t >> 8), UInt8(t & 0xFF), 0] + [0, 0, 0, 2, 9, 0xF0] + [0, 0, 0, 200] + [UInt8](repeating: 0x65, count: 200))
            }
            s += e([0x1F, 0x43, 0xB6, 0x75], c)
        }
        return (ebml + e([0x18, 0x53, 0x80, 0x67], s), starts)
    }

    @Test func matroskaIntact() async throws {
        let r = try await StreamIntegrity.matroska(MemoryReader(Self.mkv(60).file), step: Self.none)
        #expect(r.damage.isEmpty, "\(r)")
    }

    @Test func matroskaHole() async throws {
        let r = try await StreamIntegrity.matroska(MemoryReader(Self.mkv(60, without: 20..<25).file), step: Self.none)
        #expect(r.damage.count == 1 && abs(r.damage[0].from - 19.9) < 0.01 && r.damage[0].to == 25, "\(r)")
    }

    @Test func matroskaZeros() async throws {
        var (b, c) = Self.mkv(60)
        // Inside one frame: only the NAL units show it
        Self.zero(&b, c[30] + 60..<c[30] + 100)
        var r = try await StreamIntegrity.matroska(MemoryReader(b), step: Self.none)
        #expect(r.damage.isEmpty, "zeros inside a NAL unit are not visible: \(r)")
        // Across frames and cluster headers
        Self.zero(&b, c[30] + 100..<c[32] + 50)
        r = try await StreamIntegrity.matroska(MemoryReader(b), step: Self.none)
        #expect(r.damage.count == 1 && r.damage[0].from >= 29 && r.damage[0].from <= 30.2 && r.damage[0].to >= 32 && r.damage[0].to <= 33.1, "\(r)")
    }

    @Test func matroskaTruncated() async throws {
        let (b, c) = Self.mkv(60)
        let r = try await StreamIntegrity.matroska(MemoryReader(Array(b[..<(c[40] + 500)])), step: Self.none)
        #expect(r.damage.count == 1 && r.damage[0].from >= 39.9 && r.damage[0].to == 60, "\(r)")
    }

    @Test func manyStretchesStayFew() {
        var c = StreamIntegrity.Collector()
        for k in 0..<500 { c.add(Double(k) * 20, Double(k) * 20 + 1, 10) }
        #expect(c.result.count == StreamIntegrity.atMost && c.result.reduce(0) { $0 + $1.bytes } == 5000)
        #expect(zip(c.result, c.result.dropFirst()).allSatisfy { $0.to < $1.from })
    }

    @Test func cancel() async {
        struct Stop: Error {}
        await #expect(throws: Stop.self) { try await StreamIntegrity.m2ts(MemoryReader(Self.clip(0..<10)), duration: 10) { _ in throw Stop() } }
    }
}
