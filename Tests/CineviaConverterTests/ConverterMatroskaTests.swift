import Foundation
import Testing
@testable import cinevia_converter

/// The converter's own Matroska reader, on files built here from bytes: lacing, clusters without a size, impossible numbers and
/// random damage. A trap would end the test process.
@Suite("Converter: Matroska reader", .timeLimit(.minutes(5)))
struct ConverterMatroskaTests {
    /// Size 2^56-1 is "unknown"; written with eight bytes.
    static let unknownSize: [UInt8] = [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]

    static func bytes(_ v: UInt64, _ n: Int = 8) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64(n - 1 - $0))) } }
    static func size(_ n: Int) -> [UInt8] { [0x08] + bytes(UInt64(n), 4) }
    static func el(_ id: [UInt8], _ content: [UInt8]) -> [UInt8] { id + size(content.count) + content }
    static func open(_ id: [UInt8], _ content: [UInt8]) -> [UInt8] { id + unknownSize + content }
    static func u(_ id: [UInt8], _ v: UInt64) -> [UInt8] { el(id, bytes(v)) }
    static func f(_ id: [UInt8], _ v: Double) -> [UInt8] { el(id, bytes(v.bitPattern)) }

    static let header = el([0x1A, 0x45, 0xDF, 0xA3], el([0x42, 0x82], Array("matroska".utf8)))
    static let clusterId: [UInt8] = [0x1F, 0x43, 0xB6, 0x75]
    static func cluster(_ time: UInt64, _ content: [UInt8]) -> [UInt8] { el(clusterId, u([0xE7], time) + content) }

    /// Track 1 video (40 ms per frame), track 2 audio (32 ms per frame).
    static func tracks(duration: UInt64 = 32_000_000, width: UInt64 = 1920, rate: Double = 48_000, color: [UInt8] = []) -> [UInt8] {
        let video = u([0xD7], 1) + u([0x83], 1) + el([0x86], Array("V_MPEGH/ISO/HEVC".utf8)) + el([0x63, 0xA2], [1, 2, 3]) + u([0x23, 0xE3, 0x83], 40_000_000)
            + el([0xE0], u([0xB0], width) + u([0xBA], 1080) + color)
        let audio = u([0xD7], 2) + u([0x83], 2) + el([0x86], Array("A_AC3".utf8)) + el([0x22, 0xB5, 0x9C], Array("eng".utf8)) + u([0x23, 0xE3, 0x83], duration)
            + el([0xE1], f([0xB5], rate) + u([0x9F], 6))
        return el([0x16, 0x54, 0xAE, 0x6B], el([0xAE], video) + el([0xAE], audio))
    }

    static func info(scale: UInt64 = 1_000_000, duration: Double = 5000) -> [UInt8] {
        el([0x15, 0x49, 0xA9, 0x66], u([0x2A, 0xD7, 0xB1], scale) + f([0x44, 0x89], duration) + el([0x7B, 0xA9], Array("Film".utf8)))
    }

    static func file(info: [UInt8] = info(), tracks: [UInt8] = tracks(), _ clusters: [UInt8]) -> [UInt8] {
        header + el([0x18, 0x53, 0x80, 0x67], info + tracks + clusters)
    }

    /// Mastering display with one value for every field.
    static func color(_ v: Double) -> [UInt8] {
        el([0x55, 0xB0], u([0x55, 0xBA], 16) + u([0x55, 0xBC], 1000) + u([0x55, 0xBD], 400)
            + el([0x55, 0xD0], (UInt8(0xD1)...0xDA).flatMap { f([0x55, $0], v) }))
    }

    enum Lacing: UInt8, CaseIterable { case none = 0, xiph = 1, fixed = 2, ebml = 3 }

    static func block(_ frames: [[UInt8]], _ lacing: Lacing, track: UInt8 = 2, time: Int16 = 0, flags: UInt8 = 0x80) -> [UInt8] {
        var b: [UInt8] = [0x80 | track] + bytes(UInt64(UInt16(bitPattern: time)), 2) + [flags | lacing.rawValue << 1]
        if lacing != .none { b.append(UInt8(frames.count - 1)) }
        switch lacing {
        case .xiph: for r in frames.dropLast() { b += [UInt8](repeating: 255, count: r.count / 255) + [UInt8(r.count % 255)] }
        case .ebml:
            for (i, r) in frames.dropLast().enumerated() {
                // First size as it is, then signed differences; two bytes each
                let v = i == 0 ? r.count : r.count - frames[i - 1].count + (1 << 13) - 1
                b += [0x40 | UInt8(v >> 8), UInt8(v & 0xFF)]
            }
        default: break
        }
        return b + frames.joined()
    }

    struct Read: Equatable { var track: UInt64, ms: Double, key: Bool, data: [UInt8] }

    static func read(_ content: [UInt8], _ atMost: Int = .max) throws -> (MatroskaFile, [Read]) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("converter-\(UUID().uuidString).mkv")
        try Data(content).write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let m = try MatroskaFile(path: path.path)
        var l: [Read] = []
        try m.packets { p in
            l.append(Read(track: p.track, ms: Double(p.timeNs) / 1e6, key: p.key, data: Array(p.data)))
            return l.count < atMost
        }
        return (m, l)
    }

    @Test(arguments: Lacing.allCases, [1, 2, 5])
    func packetsWithAllLacings(_ lacing: Lacing, _ count: Int) throws {
        guard lacing != .none || count == 1 else { return }
        // Different sizes, longer and shorter than the one before; one above 255 for Xiph
        let sizes = lacing == .fixed ? [Int](repeating: 70, count: count) : Array([300, 20, 255, 7, 90].prefix(count))
        let frames = sizes.enumerated().map { i, n in (0..<n).map { UInt8(truncatingIfNeeded: 0x81 + $0 * 7 + i) } }   // starts like a valid size
        let simple = Self.el([0xA3], Self.block(frames, lacing, time: 10))
        let group = Self.el([0xA0], Self.el([0xA1], Self.block(frames, lacing, time: 500, flags: 0)))
        let later = Self.el([0xA0], Self.el([0xA1], Self.block(frames, lacing, time: -5, flags: 0)) + Self.el([0xFB], [0x7F]))
        let (m, l) = try Self.read(Self.file(Self.cluster(1000, simple + group + later)))
        #expect(m.tracks.count == 2 && m.durationSeconds == 5 && m.title == "Film")
        let expected = [(1010.0, true), (1500, true), (995, false)].flatMap { t, key in
            frames.enumerated().map { i, r in Read(track: 2, ms: t + 32 * Double(i), key: key && i == 0, data: r) }
        }
        #expect(l == expected)
    }

    /// Written as a stream: no cluster knows its size, the next one ends it.
    @Test func clustersOfUnknownSize() throws {
        func blocks(_ n: UInt8) -> [UInt8] { (0..<3).flatMap { Self.el([0xA3], Self.block([[n, UInt8($0)]], .none, track: 1, time: Int16($0) * 40)) } }
        let clusters = [0, 1000, 2000].flatMap { t in Self.open(Self.clusterId, Self.u([0xE7], UInt64(t)) + blocks(UInt8(t / 1000))) }
        let expected = [0.0, 40, 80, 1000, 1040, 1080, 2000, 2040, 2080]
        for content in [Self.file(clusters), Self.header + Self.open([0x18, 0x53, 0x80, 0x67], Self.info() + Self.tracks() + clusters)] {
            let l = try Self.read(content).1
            #expect(l.map(\.ms) == expected && l.map { Int($0.data[0]) } == [0, 0, 0, 1, 1, 1, 2, 2, 2])
        }
        // One that knows its size after one that does not
        #expect(try Self.read(Self.file(Self.open(Self.clusterId, Self.u([0xE7], 0) + blocks(0)) + Self.cluster(1000, blocks(1)))).1.count == 6)
    }

    /// Every number from the file at its extremes: an error or a harmless value.
    @Test func impossibleNumbers() throws {
        let one = Self.el([0xA3], Self.block([[1], [2], [3]], .fixed)), big: [UInt64] = [.max, 1 << 63, 1 << 62, (1 << 56) - 1]
        let wild: [Double] = [1e300, -1e300, .nan, .infinity, -1, 5e-324]
        var cases: [(String, [UInt8])] = []
        for v in big {
            cases += [("cluster time \(v)", Self.file(Self.cluster(v, one))), ("scale \(v)", Self.file(info: Self.info(scale: v), Self.cluster(1000, one))),
                      ("frame duration \(v)", Self.file(tracks: Self.tracks(duration: v), Self.cluster(0, one))),
                      ("width \(v)", Self.file(tracks: Self.tracks(width: v), Self.cluster(0, one)))]
        }
        for v in wild {
            cases += [("rate \(v)", Self.file(tracks: Self.tracks(rate: v), Self.cluster(0, one))), ("duration \(v)", Self.file(info: Self.info(duration: v), Self.cluster(0, one))),
                      ("colour \(v)", Self.file(tracks: Self.tracks(color: Self.color(v)), Self.cluster(0, one)))]
        }
        // Lace sizes whose sum does not fit into 64 bits
        let laceSize: [UInt8] = [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFE]
        let laced: [UInt8] = [0x82, 0, 0, 0x86, 200] + [[UInt8]](repeating: laceSize, count: 200).joined()
        cases.append(("lace sizes", Self.file(Self.cluster(0, Self.el([0xA3], laced)))))
        // Unknown size where only a real one makes sense, and children that reach beyond their parent
        cases.append(("header", [0x1A, 0x45, 0xDF, 0xA3] + Self.unknownSize + Self.file(Self.cluster(0, one))))
        cases.append(("block", Self.file(Self.cluster(0, Self.el([0xA0], Self.open([0xA1], Self.block([[1]], .none)))))))
        cases.append(("track", Self.file(tracks: Self.el([0x16, 0x54, 0xAE, 0x6B], Self.open([0xAE], Self.u([0xD7], 1) + Self.open([0x86], [0x41]))), Self.cluster(0, one))))
        for cut in 1...9 {
            cases.append(("child cut by \(cut)", Self.file(tracks: Self.el([0x16, 0x54, 0xAE, 0x6B], Self.el([0xAE], Array((Self.u([0xD7], 1) + Self.u([0x83], 1) + Self.el([0x86], [0x41])).dropLast(cut)))), Self.cluster(0, one))))
        }
        for (name, content) in cases {
            do {
                let (m, l) = try Self.read(content)
                #expect(l.count <= 3, "\(name)")
                Self.harmless(m, name)
            } catch is MatroskaFile.Problem {}
        }
        // A wrong rate or colour does not cost the film
        #expect(try Self.read(Self.file(tracks: Self.tracks(rate: .nan, color: Self.color(1e300)), Self.cluster(0, one))).1.count == 3)
    }

    /// What the converter does with the values next.
    static func harmless(_ m: MatroskaFile, _ name: String) {
        #expect(m.durationSeconds.map { $0.isFinite && $0 >= 0 } ?? true, "\(name)")
        for s in m.tracks {
            #expect(Int32(exactly: s.width) != nil && Int32(exactly: s.height) != nil && UInt32(exactly: s.channels) != nil && s.sampleRate.isFinite, "\(name)")
            #expect(Int64(exactly: s.standardDurationNs ?? 0) != nil && Int(exactly: s.sampleRate.rounded()) != nil, "\(name)")
            _ = HDRMetadata(matroska: s.color).description
        }
    }

    /// SplitMix64, as in the mutation tests of the core readers.
    struct Random: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Fixed seed; `CINEVIA_FUZZ=1` runs long, `CINEVIA_FUZZ_SEED=<number>` picks another one.
    @Test func mutations() throws {
        let environment = ProcessInfo.processInfo.environment
        let cases = environment["CINEVIA_FUZZ"] == "1" ? 100_000 : 4000
        let seed = environment["CINEVIA_FUZZ_SEED"].flatMap(UInt64.init) ?? 0x5EED_F11E
        let frames: [[UInt8]] = [[1, 2, 3], [4, 5], [6, 7, 8, 9]]
        let laced = Lacing.allCases.flatMap { l in Self.el([0xA3], Self.block(l == .none ? [frames[0]] : l == .fixed ? [[1, 2], [3, 4]] : frames, l)) }
        let group = Self.el([0xA0], Self.el([0xA1], Self.block(frames, .ebml)) + Self.el([0xFB], [0x7F]))
        let base = Self.file(tracks: Self.tracks(color: Self.color(0.3)), Self.cluster(0, laced + group) + Self.open(Self.clusterId, Self.u([0xE7], 1000) + laced)
            + Self.open(Self.clusterId, Self.u([0xE7], 2000) + group))
        #expect(try Self.read(base).1.count == 9 + 3 + 9 + 3)
        for n in 0..<cases {
            var z = Random(s: seed &+ UInt64(n) &* 0x1_0000_0001), b = base
            func spot(_ z: inout Random) -> Int { Int.random(in: 0..<b.count, using: &z) }
            switch Int.random(in: 0..<6, using: &z) {
            case 0: for _ in 0..<Int.random(in: 1...8, using: &z) { b[spot(&z)] = UInt8.random(in: 0...255, using: &z) }
            case 1: let p = spot(&z); for i in p..<min(b.count, p + Int.random(in: 1...8, using: &z)) { b[i] = 0xFF }
            case 2: let p = spot(&z); for i in p..<min(b.count, p + Int.random(in: 1...8, using: &z)) { b[i] = 0 }
            case 3: b.removeLast(Int.random(in: 1..<b.count, using: &z))
            case 4: let p = spot(&z); b.removeSubrange(p..<min(b.count, p + Int.random(in: 1...16, using: &z)))
            default: let p = spot(&z), q = spot(&z); b.insert(contentsOf: b[q..<min(b.count, q + Int.random(in: 1...32, using: &z))], at: p)
            }
            do {
                // 256 empty frames per block at the most: more means the reader goes in circles
                let (m, l) = try Self.read(b, 100_000)
                #expect(l.count < b.count * 64 && l.reduce(0) { $0 + $1.data.count } <= b.count, "case \(n)")
                Self.harmless(m, "case \(n)")
            } catch is MatroskaFile.Problem {}
        }
    }
}
