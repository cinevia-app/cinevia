import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Mutation tests of the image subtitle readers in the server (server session 28, brief 22 item 2): SPU/VobSub,
/// PGS, Inflate, PNG, PS and TS parsers, the on-disk store and subtitles from Matroska with
/// ContentEncoding and Cues. Like `FuzzTests` in the core: fixed seed, `CINEVIA_FUZZ=1` runs long (20000
/// cases per reader), `CINEVIA_FUZZ_SEED=<number>` picks another seed, `CINEVIA_FUZZ_CASE=<n>` replays
/// a single case. Expected: no crash, at most 5 s per case (debug build next to other tests; a
/// largest allowed image takes a good second there), and what the reader produces (pixels,
/// inflated bytes, buffered bytes) stays below the limit the reader promises.
@Suite("Mutation tests of the image subtitle readers", .serialized, .timeLimit(.minutes(30)))
struct FuzzReaderTests {
    static let lang = ProcessInfo.processInfo.environment["CINEVIA_FUZZ"] == "1"
    static let cases = lang ? 20000 : 300
    static let seed = ProcessInfo.processInfo.environment["CINEVIA_FUZZ_SEED"].flatMap(UInt64.init) ?? 0x5EED_F11E
    static let onlyCase = ProcessInfo.processInfo.environment["CINEVIA_FUZZ_CASE"].flatMap(Int.init)

    /// SplitMix64 as in the core.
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

    /// A mutation as in the core: bytes, absurd lengths (0xFF), zeros, boundary values, truncated, mixed.
    static func mutated(_ z: inout Random, _ b: [UInt8]) -> [UInt8] {
        guard !b.isEmpty else { return b }
        var m = b
        func spot() -> Int { Int.random(in: 0..<b.count, using: &z) }
        switch Int.random(in: 0..<6, using: &z) {
        case 0: for _ in 0..<Int.random(in: 1...8, using: &z) { m[spot()] = UInt8.random(in: 0...255, using: &z) }
        case 1: let p = spot(); for i in 0..<Int.random(in: 1...8, using: &z) where p + i < m.count { m[p + i] = 0xFF }
        case 2: let p = spot(); for i in 0..<Int.random(in: 1...8, using: &z) where p + i < m.count { m[p + i] = 0 }
        case 3: m[spot()] = [0x7F, 0x80, 0x01, 0xFE].randomElement(using: &z)!
        case 4: m = Array(m.prefix(spot()))
        default:
            for _ in 0..<Int.random(in: 2...32, using: &z) { m[spot()] = UInt8.random(in: 0...255, using: &z) }
            if Bool.random(using: &z) { m = Array(m.prefix(spot())) }
        }
        return m
    }

    /// Runs through the mutations. `readFile` returns how much the reader produced; more than `limit`
    /// or more than 5 s are findings, errors (throws) are allowed.
    static func check(_ name: String, _ base: [UInt8], cases: Int = cases, limit: Int, seconds: Double = 5,
                       _ readFile: ([UInt8]) async throws -> Int) async throws {
        let clean = try await readFile(base)
        #expect(clean > 0, "\(name): clean run produces nothing")
        var z = Random(s: seed ^ UInt64(truncatingIfNeeded: name.utf8.reduce(0) { $0 &* 31 &+ Int($1) }))
        var discoveries: [String] = []
        var kinds: [String: Int] = [:]
        for caseItem in 0..<cases {
            let m = mutated(&z, base)
            if let n = onlyCase {
                guard caseItem == n else { continue }
                print("Case \(n) \(name): \(m.count) bytes, \(m.map { String(format: "%02X", $0) }.joined())")
            }
            let start = Date()
            do {
                let n = try await readFile(m)
                if n > limit { discoveries.append("\(name) case \(caseItem): \(n) produced (limit \(limit))") }
                kinds["ok", default: 0] += 1
            } catch {
                kinds[String(describing: type(of: error)), default: 0] += 1
            }
            let duration = Date().timeIntervalSince(start)
            if duration > seconds { discoveries.append("\(name) case \(caseItem): \(String(format: "%.1f", duration)) s") }
        }
        print("Fuzz \(name): \(cases) cases, seed \(seed), \(kinds.sorted { $0.key < $1.key })")
        #expect(discoveries.isEmpty, "\(discoveries.count) findings:\n\(discoveries.prefix(20).joined(separator: "\n"))")
    }

    // MARK: Base data

    static let palette: [[UInt8]] = [[0, 16, 128, 128, 0], [1, 235, 128, 128, 255], [2, 81, 240, 90, 200]]
    static let o0: [UInt8] = [0x01, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 0x84, 0x01, 0x00, 0x00]
    static let o1: [UInt8] = [0x00, 0x83, 0x02, 0x00, 0x00, 0x00, 0x83, 0x02, 0x00, 0x00, 0x00, 0x83, 0x02, 0x00, 0x00]

    /// Three display sets: two objects (one cropped), clear, object 0 once more without PDS/ODS.
    static let pgsRecords: [[UInt8]] = {
        let record = BitmapSubtitleTests.pgsRecord(objects: [(0, 100, 900, false, nil), (1, 110, 905, true, [1, 1, 2, 1])],
                                               ods: [(0, 4, 2, o0), (1, 3, 3, o1)], palette: palette)
        let empty: [UInt8] = [0x16, 0, 11, 0x07, 0x80, 0x04, 0x38, 0x10, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x80, 0, 0]
        var again = BitmapSubtitleTests.pgsRecord(objects: [(0, 300, 950, false, nil)], ods: [], palette: [])
        again[10] = 0x00
        again.removeSubrange(again.firstIndex(of: 0x14)!..<again.firstIndex(of: 0x14)! + 5)
        return [record, empty, again]
    }()

    /// Entries of a track from a mutated block: split at the old boundaries.
    static func split(_ b: [UInt8], _ lengths: [Int]) -> [[UInt8]] {
        var r: [[UInt8]] = []
        var i = 0
        for l in lengths {
            let e = min(b.count, i + l)
            r.append(i < e ? Array(b[i..<e]) : [])
            i = e
        }
        return r
    }

    /// Schedule and all PNGs of a track; returns the largest image area (at least 1 for the schedule).
    static func allImages(_ s: Subtitle.MediaTrack) -> Int {
        let plan = BitmapSubtitle.schedule(s, track: 1, base: "/b")
        var largest = 1
        for e in plan.items {
            largest = max(largest, e.width * e.height)
            if let png = BitmapSubtitle.png(s, number: e.number) { #expect(png.count > 8) }
        }
        return largest
    }

    /// Program stream as on a DVD: NAV, video, two SPUs (one spanning several packs).
    static let programStream: [UInt8] = {
        let spu = Array(SubtitleTests.spu(1).dropLast())
        var large = (0..<5000).map { UInt8(truncatingIfNeeded: $0 * 7) }
        large[0] = UInt8(5000 >> 8); large[1] = UInt8(5000 & 0xFF)
        let sub = { (start: Int64, d: [UInt8]) in
            (try? Subtitle.vobsub(.init(codecID: "S_VOBSUB", codecPrivate: nil, language: nil, items: [.init(start: start, end: start, data: d)])).sub) ?? []
        }
        let pci: [UInt8] = [0x00] + [UInt8](repeating: 0, count: 12) + [0, 0, 0x8C, 0xA0] + [UInt8](repeating: 0, count: 40)
        let nav = Subtitle.packHeader(scr: 0) + [0, 0, 1, 0xBF, 0, UInt8(pci.count)] + pci
        return nav + Subtitle.packHeader(scr: 0) + StreamSubtitleTests.pes(0xE0, pts: 45_000, [0, 0, 1, 0xB3])
            + sub(2_000_000_000, spu) + Subtitle.packHeader(scr: 0) + StreamSubtitleTests.pes(0xE0, pts: 90_000, [0, 0, 1, 0xB3])
            + sub(3_000_000_000, BitmapSubtitleTests.spu) + sub(5_000_000_000, large)
    }()

    /// M2TS with video and the three display sets, each in its own PES.
    static let transportStream: [UInt8] = {
        var b = StreamSubtitleTests.ts(0x1011, StreamSubtitleTests.pes(0xE0, pts: 900_000, [0, 0, 1, 9]))
        for (i, s) in pgsRecords.enumerated() {
            b += StreamSubtitleTests.ts(0x1200, StreamSubtitleTests.pes(0xBD, pts: 990_000 + Int64(i) * 90_000, s))
        }
        return b
    }()

    static func parsed(_ kind: StreamSubtitle.Kind, _ tracks: Set<Int>, _ b: [UInt8], piece: Int) -> (discoveries: [StreamSubtitle.Discovery], buffered: Int, times: Int) {
        let sections = [StreamSubtitle.Segment(from: 0, to: UInt64(b.count / 2), startNs: 0),
                          StreamSubtitle.Segment(from: UInt64(b.count / 2), to: UInt64(b.count), startNs: 60_000_000_000)]
        var z = StreamSubtitle.Parser(kind: kind, tracks: tracks, sections: sections)
        var r: [StreamSubtitle.Discovery] = []
        var i = 0, buffered = 0
        while i < b.count {
            let n = min(piece, b.count - i)
            r += z.fodder(Array(b[i..<(i + n)]), fromPoint: UInt64(i))
            buffered = max(buffered, z.buffered)
            i += n
        }
        r += z.end()
        let times = r.compactMap { StreamSubtitle.time($0, sections, anchor: z.anchor, fallback: 0) }.count
        return (r, buffered, times)
    }

    // MARK: Readers

    @Test func inflate() async throws {
        let text = Array(String(repeating: "Subtitles from the stream, image by image. ", count: 40).utf8)
        try await Self.check("Inflate fixed", PNG.zlib(text + BitmapSubtitleTests.spu), limit: 1 << 16) { b in
            try Inflate.zlib(b, limit: 1 << 16).count + 1
        }
        #if canImport(Darwin)
        // Dynamic Huffman codes (Compression framework, raw deflate stream without zlib header)
        let dynamic = [UInt8](try (Data(text + (0..<2000).map { UInt8(truncatingIfNeeded: $0 * $0 >> 3) }) as NSData).compressed(using: .zlib) as Data)
        #expect(try Inflate.zlib(dynamic).count == text.count + 2000)
        try await Self.check("Inflate dynamic", dynamic, limit: 1 << 16) { b in try Inflate.zlib(b, limit: 1 << 16).count + 1 }
        #endif
    }

    @Test func spuAndVobSub() async throws {
        let k = BitmapSubtitle.header(BitmapSubtitleTests.idx)
        try await Self.check("SPU", BitmapSubtitleTests.spu, limit: BitmapSubtitle.atMostAreaSPU) { b in
            let e = Subtitle.Entry(start: 0, end: 1_000_000_000, data: b)
            guard let a = BitmapSubtitle.display(e, number: 0, header: k) else { return 1 }
            #expect(BitmapSubtitle.png(a, e).count > 8)
            return a.width * a.height
        }
        let lengths = [BitmapSubtitleTests.spu.count, SubtitleTests.spu(1).count, BitmapSubtitleTests.idx.count]
        try await Self.check("VobSub track", BitmapSubtitleTests.spu + SubtitleTests.spu(1) + BitmapSubtitleTests.idx,
                              limit: BitmapSubtitle.atMostAreaSPU) { b in
            let t = Self.split(b, lengths)
            return Self.allImages(.init(codecID: "S_VOBSUB", codecPrivate: t[2], language: nil, items: [
                .init(start: 0, end: 4_000_000_000, data: t[0]), .init(start: 5_000_000_000, end: 0, data: t[1])]))
        }
    }

    @Test func pgs() async throws {
        let lengths = Self.pgsRecords.map(\.count)
        try await Self.check("PGS", Self.pgsRecords.flatMap { $0 }, limit: BitmapSubtitle.atMostArea) { b in
            let t = Self.split(b, lengths)
            return Self.allImages(.init(codecID: "S_HDMV/PGS", codecPrivate: nil, language: nil, items: t.enumerated().map {
                .init(start: Int64($0.offset) * 2_000_000_000, end: Int64($0.offset) * 2_000_000_000 + 1, data: $0.element)
            }))
        }
    }

    @Test func parserProgramAndTransportStream() async throws {
        let ps = Self.parsed(.ps, [0x20], Self.programStream, piece: 1000)
        #expect(ps.discoveries.count == 3 && ps.times == 3)
        try await Self.check("PS parser", Self.programStream, limit: Self.programStream.count + (1 << 16)) { b in
            let r = Self.parsed(.ps, [0x20], b, piece: 1 + b.count % 997)
            let k = BitmapSubtitle.header(nil)
            for (n, f) in r.discoveries.enumerated() {
                let e = Subtitle.Entry(start: 0, end: 1, data: f.data)
                if let a = BitmapSubtitle.display(e, number: n, header: k) { _ = BitmapSubtitle.png(a, e) }
            }
            return 1 + r.discoveries.reduce(0) { $0 + $1.data.count } + r.buffered
        }
        let ts = Self.parsed(.ts(packet: 192, start: 0), [0x1200], Self.transportStream, piece: 1000)
        #expect(ts.discoveries.map(\.data) == Self.pgsRecords && ts.times == 3)
        try await Self.check("TS parser", Self.transportStream, limit: Self.transportStream.count + (1 << 16)) { b in
            let r = Self.parsed(.ts(packet: 192, start: 0), [0x1200], b, piece: 1 + b.count % 1013)
            _ = Self.allImages(.init(codecID: "S_HDMV/PGS", codecPrivate: nil, language: nil,
                                      items: r.discoveries.map { .init(start: $0.pts, end: $0.pts + 1, data: $0.data) }))
            return 1 + r.discoveries.reduce(0) { $0 + $1.data.count } + r.buffered
        }
    }

    /// Store: a real pass writes index and data; the mutated index must never return more bytes than the file
    /// has, and never crash (overflowing position).
    @Test func storeIndex() async throws {
        try await withTempDirectory { v in
            let a = StreamSubtitle.Job(reader: MemoryReader(Self.programStream), kind: .ps,
                                            sections: [.init(from: 0, to: UInt64(Self.programStream.count), startNs: 0)],
                                            tracks: [.init(identifier: 0x20, codecID: "S_VOBSUB", codecPrivate: nil, language: "ger")])
            try await StreamSubtitle.extract(a, after: v, piece: 4096)
            let index = [UInt8](try Data(contentsOf: URL(fileURLWithPath: v + "/32.index")))
            let data = try Data(contentsOf: URL(fileURLWithPath: v + "/32.daten")).count // language-check: german-data (on-disk name of the store)
            #expect(StreamSubtitle.load(v, identifier: 0x20)?.items.count == 3)
            try await Self.check("Store index", index, cases: max(50, Self.cases / 4), limit: data + 1) { b in
                try Data(b).write(to: URL(fileURLWithPath: v + "/32.index"))
                guard let s = StreamSubtitle.load(v, identifier: 0x20) else { return 1 }
                return 1 + s.items.reduce(0) { $0 + $1.data.count }
            }
        }
    }

    /// Subtitles from Matroska: VobSub with zlib (mkvmerge) or header stripping, Cues with
    /// CueRelativePosition, CRC-32 before the timestamp (ffmpeg).
    @Test func matroskaWithCompressionAndCues() async throws {
        for (name, algo) in [("zlib", 0), ("header", 3)] {
            let mkv = Self.subtitleMKV(algo: UInt64(algo))
            let clean = try await Subtitle.readInto(MemoryReader(mkv), track: 3)
            #expect(clean.items.map(\.data) == [BitmapSubtitleTests.spu, algo == 3 ? BitmapSubtitleTests.spu : SubtitleTests.spu(1)], "\(name)")
            // Finding input of the long run: TimestampScale 2^64-1 (Int64(...) crashed)
            var scale = mkv
            let i = try #require((0..<(mkv.count - 3)).first { mkv[$0..<($0 + 3)].elementsEqual([0x2A, 0xD7, 0xB1]) })
            for k in (i + 5)..<(i + 13) { scale[k] = 0xFF }
            #expect(try await Matroska.header(MemoryReader(scale)).timestampScale == 1_000_000_000_000)
            #expect(try await Subtitle.readInto(MemoryReader(scale), track: 3).items.count == 2)
            try await Self.check("Matroska subtitles \(name)", mkv, limit: Subtitle.atMostTrack) { b in
                let s = try await Subtitle.readInto(MemoryReader(b), track: 3)
                return 1 + s.items.reduce(0) { $0 + $1.data.count } + Self.allImages(s)
            }
        }
    }

    static func subtitleMKV(algo: UInt64) -> [UInt8] {
        func el(_ id: [UInt8], _ content: [UInt8]) -> [UInt8] { id + [0x40 | UInt8(content.count >> 8), UInt8(content.count & 0xFF)] + content }
        func u(_ id: [UInt8], _ v: UInt64) -> [UInt8] { el(id, (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xFF) }) }
        let ebml = el([0x1A, 0x45, 0xDF, 0xA3], el([0x42, 0x82], Array("matroska".utf8)))
        let info = el([0x15, 0x49, 0xA9, 0x66], u([0x2A, 0xD7, 0xB1], 1_000_000))
        let header: [UInt8] = Array(BitmapSubtitleTests.spu.prefix(2))
        let setting = algo == 3 ? el([0x42, 0x55], header) : []
        let encoding = el([0x6D, 0x80], el([0x62, 0x40], u([0x50, 0x32], 1) + u([0x50, 0x33], 0)
            + el([0x50, 0x34], u([0x42, 0x54], algo) + setting)))
        let video = el([0xAE], u([0xD7], 1) + u([0x83], 1) + el([0x86], Array("V_MPEG2".utf8)))
        let text = el([0xAE], u([0xD7], 3) + u([0x83], 0x11) + el([0x86], Array("S_VOBSUB".utf8))
            + el([0x63, 0xA2], BitmapSubtitleTests.idx) + encoding)
        let tracks = el([0x16, 0x54, 0xAE, 0x6B], video + text)
        func pack(_ d: [UInt8]) -> [UInt8] {
            algo == 3 ? (d.prefix(2).elementsEqual(header) ? Array(d.dropFirst(2)) : d) : PNG.zlib(d)
        }
        // Header stripping: every block starts with the same bytes (the size), so the same SPU twice
        let second = algo == 3 ? BitmapSubtitleTests.spu : SubtitleTests.spu(1)
        func block(_ track: UInt8, _ time: UInt16, _ d: [UInt8]) -> [UInt8] {
            el([0xA3], [0x80 | track, UInt8(time >> 8), UInt8(time & 0xFF), 0x80] + d)
        }
        let beforeText = el([0xBF], [1, 2, 3, 4]) + u([0xE7], 0) + block(1, 0, [UInt8](repeating: 0xAB, count: 100))
        let b1 = block(3, 10, pack(BitmapSubtitleTests.spu)), between = block(1, 40, [UInt8](repeating: 0xAB, count: 80))
        let b2 = block(3, 900, pack(second))
        let cluster = el([0x1F, 0x43, 0xB6, 0x75], beforeText + b1 + between + b2)
        func seekHead(_ on: UInt64) -> [UInt8] {
            el([0x11, 0x4D, 0x9B, 0x74], el([0x4D, 0xBB], el([0x53, 0xAB], [0x1C, 0x53, 0xBB, 0x6B]) + u([0x53, 0xAC], on)))
        }
        let clusterOn = UInt64(seekHead(0).count + info.count + tracks.count)
        func cue(_ time: UInt64, _ rel: Int) -> [UInt8] {
            el([0xBB], u([0xB3], time) + el([0xB7], u([0xF7], 3) + u([0xF1], clusterOn) + u([0xF0], UInt64(rel))))
        }
        let cues = el([0x1C, 0x53, 0xBB, 0x6B], cue(10, beforeText.count) + cue(900, beforeText.count + b1.count + between.count))
        let content = seekHead(clusterOn + UInt64(cluster.count)) + info + tracks + cluster + cues
        return ebml + [0x18, 0x53, 0x80, 0x67, 0x01, 0, 0, 0, 0, 0, UInt8(content.count >> 8), UInt8(content.count & 0xFF)] + content
    }

    // MARK: Finding inputs of the security review (server session 28)

    /// PGS object 65535x65535 with a 1x1 crop: previously `pixel` held 4 GB for it.
    @Test func pgsGiantObjectIsDiscarded() throws {
        let record = BitmapSubtitleTests.pgsRecord(objects: [(0, 10, 10, false, [0, 0, 1, 1])], ods: [(0, 65535, 65535, [0x01, 0x00, 0x00])],
                                               palette: Self.palette)
        let s = Subtitle.MediaTrack(codecID: "S_HDMV/PGS", codecPrivate: nil, language: nil, items: [.init(start: 0, end: 1, data: record)])
        #expect(PGS.show(s).show.isEmpty && BitmapSubtitle.png(s, number: 0) == nil)
        #expect(BitmapSubtitle.matches(3840, 2160) && !BitmapSubtitle.matches(4097, 1) && !BitmapSubtitle.matches(4096, 4096))
    }

    /// Continuations (ODS without "first in sequence") only apply within the same display set; previously an object
    /// grew over many blocks, and every display before it held its own copy.
    @Test func pgsContinuationOnlyInSameRecord() throws {
        let earliest = Self.pgsRecords[0]
        var continuation = BitmapSubtitleTests.pgsRecord(objects: [(0, 300, 950, false, nil)], ods: [], palette: [])
        continuation[10] = 0x00
        let ods: [UInt8] = [0x15, 0, 4 + 50, 0, 0, 0, 0x40] + [UInt8](repeating: 0x01, count: 50)
        continuation.insert(contentsOf: ods, at: continuation.count - 3)
        let s = Subtitle.MediaTrack(codecID: "S_HDMV/PGS", codecPrivate: nil, language: nil, items: (0..<200).map {
            .init(start: Int64($0) * 1_000_000_000, end: 0, data: $0 == 0 ? earliest : continuation)
        })
        let a = PGS.show(s).show
        #expect(a.count == 200 && a.allSatisfy { $0.parts.first?.object.data == Self.o0 })
        // the schedule holds no palettes and objects
        #expect(PGS.show(s, image: -1).show.allSatisfy { $0.palette.isEmpty && $0.parts.isEmpty })
    }

    /// SPU with 40 chained command sequences: 16 are read (previously all, up to 16000 per packet, each
    /// up to the end of the packet). The position is only in the last sequence, so the packet shows nothing.
    @Test func spuWithManyEpisodes() throws {
        let pixel: [UInt8] = [0x44, 0x40, 0x44, 0x40]
        var episodes: [UInt8] = []
        let start = 4 + pixel.count
        for i in 0..<40 {
            let on = start + episodes.count, next = i == 39 ? on : on + 5
            episodes += [0, 0, UInt8(next >> 8), UInt8(next & 0xFF)] + (i == 39 ? [] : [0xFF])
        }
        // last sequence: colors, opacity, position, image, start
        episodes += [0x03, 0x01, 0x23, 0x04, 0xFF, 0xF0, 0x05, 0, 0, 1, 0, 0, 1, 0x06, 0, 4, 0, 6, 0x01, 0xFF]
        let total = start + episodes.count
        let spu = [UInt8(total >> 8), UInt8(total & 0xFF), UInt8(start >> 8), UInt8(start & 0xFF)] + pixel + episodes
        let e = Subtitle.Entry(start: 0, end: 1, data: spu)
        #expect(BitmapSubtitle.display(e, number: 0, header: .init()) == nil)
        // with 16 sequences (15 empty ones before) the same pattern shows an image
        var short: [UInt8] = []
        for i in 0..<16 {
            let on = start + short.count, next = i == 15 ? on : on + 5
            short += [0, 0, UInt8(next >> 8), UInt8(next & 0xFF)] + (i == 15 ? [] : [0xFF])
        }
        short += [0x03, 0x01, 0x23, 0x04, 0xFF, 0xF0, 0x05, 0, 0, 1, 0, 0, 1, 0x06, 0, 4, 0, 6, 0x01, 0xFF]
        let g2 = start + short.count
        let good = [UInt8(g2 >> 8), UInt8(g2 & 0xFF), UInt8(start >> 8), UInt8(start & 0xFF)] + pixel + short
        #expect(BitmapSubtitle.display(.init(start: 0, end: 1, data: good), number: 0, header: .init())?.width == 2)
    }

    /// Program stream: an SPU with a size below 4 never completed and collected every following packet
    /// of the substream until the end of the title.
    @Test func parserSmallSPUCollectsNot() {
        var b = Subtitle.packHeader(scr: 0) + StreamSubtitleTests.pes(0xBD, pts: 9000, [0x20, 0x00, 0x02, 0xAA])
        for _ in 0..<500 { b += Subtitle.packHeader(scr: 0) + StreamSubtitleTests.pes(0xBD, pts: nil, [0x20] + [UInt8](repeating: 0x55, count: 2000)) }
        let r = Self.parsed(.ps, [0x20], b, piece: 1 << 16)
        #expect(r.discoveries.isEmpty && r.buffered < 1 << 17)
    }

    /// Transport stream: a PES without a length grew over all following packets of the PID; a display set
    /// without END over all following PES. Both now have a limit (1 MB and 8 MB respectively).
    @Test func parserPESAndDisplaySetLimited() {
        let pid = 0x1200
        var withoutLength = StreamSubtitleTests.pes(0xBD, pts: 9000, [0x16, 0, 0])
        withoutLength[4] = 0; withoutLength[5] = 0
        var b = StreamSubtitleTests.ts(pid, withoutLength)
        let next: [UInt8] = [0, 0, 0, 0, 0x47, UInt8(pid >> 8), UInt8(pid & 0xFF), 0x10] + [UInt8](repeating: 0x15, count: 184)
        for _ in 0..<8000 { b += next }
        let r = Self.parsed(.ts(packet: 192, start: 0), [pid], b, piece: 1 << 20)
        #expect(r.buffered <= StreamSubtitle.atMostPES + (2 << 20))
        // PCS, then 600 PES with one 16 KB ODS segment each, never END
        let seg: [UInt8] = [0x15, 0x40, 0x00] + [UInt8](repeating: 0x01, count: 0x4000)
        var c = StreamSubtitleTests.ts(pid, StreamSubtitleTests.pes(0xBD, pts: 9000, [0x16, 0, 11] + [UInt8](repeating: 0, count: 11)))
        for _ in 0..<600 { c += StreamSubtitleTests.ts(pid, StreamSubtitleTests.pes(0xBD, pts: nil, seg)) }
        let s = Self.parsed(.ts(packet: 192, start: 0), [pid], c, piece: 1 << 20)
        #expect(s.discoveries.isEmpty && s.buffered <= StreamSubtitle.atMostRecord + (2 << 20))
    }

    /// Store: a pass writes at most `atMost` bytes (previously until the disk was full), and an
    /// index with an overflowing position (from + n > 2^64) caused a crash.
    @Test func storeLimitAndOverflow() async throws {
        try await withTempDirectory { v in
            let a = StreamSubtitle.Job(reader: MemoryReader(Self.programStream), kind: .ps,
                                            sections: [.init(from: 0, to: UInt64(Self.programStream.count), startNs: 0)],
                                            tracks: [.init(identifier: 0x20, codecID: "S_VOBSUB", codecPrivate: nil, language: nil)])
            await #expect(throws: StreamSubtitle.Problem.failed("image subtitles larger than 0 MB")) {
                try await StreamSubtitle.extract(a, after: v, atMost: 100)
            }
            try await StreamSubtitle.extract(a, after: v)
            var index = [UInt8](try Data(contentsOf: URL(fileURLWithPath: v + "/32.index")))
            // first entry: after the header and three texts; position (8 bytes) after start and end
            var i = 4
            for _ in 0..<3 { let n = Int(index[i]) << 24 | Int(index[i + 1]) << 16 | Int(index[i + 2]) << 8 | Int(index[i + 3]); i += 4 + n }
            i += 4 + 16
            for k in 0..<8 { index[i + k] = 0xFF }
            try Data(index).write(to: URL(fileURLWithPath: v + "/32.index"))
            #expect(StreamSubtitle.load(v, identifier: 0x20) == nil)
        }
    }

    /// Deflate with a ring: repeats beyond the window and long images stay correct.
    @Test func deflateRingAndInflateLimit() throws {
        var z = Random(s: 7)
        let block = (0..<40_000).map { _ in UInt8.random(in: 0...3, using: &z) }
        let d = block + [UInt8](repeating: 0, count: 100_000) + block + Array(block.prefix(20_000))
        #expect(try Inflate.zlib(PNG.zlib(d), limit: d.count) == d)
        #expect(throws: Inflate.Problem.tooLarge) { try Inflate.zlib(PNG.zlib(d), limit: 1000) }
        // zlib bomb in an MKV block: inflates at most 1 MB, otherwise empty
        #expect(try Subtitle.unpacked(PNG.zlib([UInt8](repeating: 0, count: 2 << 20)), .zlib) == [])
    }

    /// WebVTT: escaping ran in quadratic time (for every character the whole rest was lowercased). The thread's
    /// CPU time is measured, not the wall clock: CI 31783 (server session 67) took 7.7 s wall time under foreign load.

    @Test(.timeLimit(.minutes(1))) func webvttLinear() {
        let text = [UInt8](repeating: UInt8(ascii: "<"), count: 400_000)
        let start = FuzzRequestsTests.threadTime()
        let s = Subtitle.MediaTrack(codecID: "S_TEXT/UTF8", codecPrivate: nil, language: nil, items: [.init(start: 0, end: 1_000_000_000, data: text)])
        #expect(Subtitle.webvtt(s).utf8.count > 1_600_000)
        #expect(FuzzRequestsTests.threadTime() - start < 5)
    }
}
