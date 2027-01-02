import Foundation
import Testing
@testable import CineviaCore

/// Mutation tests for the core readers (server session 13): random byte errors, truncated
/// files, absurd length fields. Expected: no crash (otherwise the test process would not continue),
/// no infinite loop (time per case and number of reads limited) and bounded memory
/// (bytes per read and in total limited). Fixed random seed; `CINEVIA_FUZZ=1` runs long
/// (20000 cases per reader), `CINEVIA_FUZZ_SEED=<number>` picks another seed.
@Suite("Mutation tests of the readers", .serialized, .timeLimit(.minutes(10)))
struct FuzzTests {
    static let long = ProcessInfo.processInfo.environment["CINEVIA_FUZZ"] == "1"
    static let cases = long ? 20000 : 300
    static let seed = ProcessInfo.processInfo.environment["CINEVIA_FUZZ_SEED"].flatMap(UInt64.init) ?? 0x5EED_F11E
    /// Run only this case and print its mutation (to reproduce a finding).
    static let onlyCase = ProcessInfo.processInfo.environment["CINEVIA_FUZZ_CASE"].flatMap(Int.init)

    /// SplitMix64: small, fast, reproducible.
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

    enum Limit: Error { case tooManyReads, tooLarge(UInt64), tooMuchTotal }

    /// Watches over a reader and corrupts it: overwritten bytes, shorter size.
    final class Guard: RangeReader, @unchecked Sendable {
        let base: any RangeReader
        let size: UInt64
        let overwritten: [UInt64: UInt8]
        let lock = NSLock()
        var reads = 0, read: UInt64 = 0, largestRead: UInt64 = 0
        var ranges: [Range<UInt64>] = []
        static let atMostReads = 200_000
        static let atMostPerRead: UInt64 = 64 << 20
        static let atMostTotal: UInt64 = 512 << 20

        init(_ base: any RangeReader, size: UInt64? = nil, overwritten: [UInt64: UInt8] = [:]) {
            self.base = base
            self.size = min(size ?? base.size, base.size)
            self.overwritten = overwritten
        }

        func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
            guard range.upperBound <= size else { throw ReadError.outside(range, size: size) }
            try lock.withLock {
                reads += 1
                read += UInt64(range.count)
                largestRead = max(largestRead, UInt64(range.count))
                if ranges.count < 10_000 { ranges.append(range) }
                if reads > Self.atMostReads { throw Limit.tooManyReads }
                if UInt64(range.count) > Self.atMostPerRead { throw Limit.tooLarge(UInt64(range.count)) }
                if read > Self.atMostTotal { throw Limit.tooMuchTotal }
            }
            var b = try await base.readInto(range)
            for (p, w) in overwritten where range.contains(p) { b[Int(p - range.lowerBound)] = w }
            return b
        }
    }

    /// A mutation: positions and new values, plus possibly a shorter size.
    static func mutation(_ z: inout Random, positions: [Range<UInt64>], size: UInt64) -> (over: [UInt64: UInt8], size: UInt64?) {
        func spot() -> UInt64 {
            let r = positions.randomElement(using: &z) ?? 0..<max(size, 1)
            return r.isEmpty ? r.lowerBound : UInt64.random(in: r, using: &z)
        }
        var u: [UInt64: UInt8] = [:]
        var shorter: UInt64?
        switch Int.random(in: 0..<6, using: &z) {
        case 0:   // single bits and bytes
            for _ in 0..<Int.random(in: 1...8, using: &z) { u[spot()] = UInt8.random(in: 0...255, using: &z) }
        case 1:   // absurd length fields: 0xFF
            let p = spot(); for i in 0..<UInt64.random(in: 1...8, using: &z) { u[p + i] = 0xFF }
        case 2:   // zeros (length 0, pointer 0)
            let p = spot(); for i in 0..<UInt64.random(in: 1...8, using: &z) { u[p + i] = 0 }
        case 3:   // boundary values
            let p = spot(); u[p] = [0x7F, 0x80, 0x01, 0xFE].randomElement(using: &z)!
        case 4:   // truncated
            shorter = spot()
        default:  // several errors and truncated
            for _ in 0..<Int.random(in: 2...32, using: &z) { u[spot()] = UInt8.random(in: 0...255, using: &z) }
            if Bool.random(using: &z) { shorter = spot() }
        }
        return (u.filter { $0.key < size }, shorter)
    }

    /// Runs `cases` mutations of a reader; errors (throws) are allowed, limits and
    /// long running times are findings.
    static func check(_ name: String, _ base: any RangeReader, cases: Int = cases,
                       _ readFile: @escaping (any RangeReader) async throws -> Void) async throws {
        // clean run: must succeed, yields the positions the reader looks at at all
        let clean = Guard(base)
        try await readFile(clean)
        // 4 KB blocks spread over every range read (at most 64 per range): readers that
        // fetch the whole file at once (MediaStream.header) are thus not corrupted only at the start
        let positions = clean.ranges.flatMap { b -> [Range<UInt64>] in
            let n = max(1, min(64, Int((b.upperBound - b.lowerBound + 4095) / 4096)))
            let step = (b.upperBound - b.lowerBound) / UInt64(n)
            return (0..<UInt64(n)).map { i in
                let a = b.lowerBound + i * step
                return a..<min(b.upperBound, a + 4096)
            }
        }
        var z = Random(s: seed ^ UInt64(truncatingIfNeeded: name.hashValue & 0) ^ UInt64(truncatingIfNeeded: name.utf8.reduce(0) { $0 &* 31 &+ Int($1) }))
        var discoveries: [String] = []
        var errorKinds: [String: Int] = [:]
        for caseItem in 0..<cases {
            let (u, shorter) = mutation(&z, positions: positions, size: base.size)
            if let n = Self.onlyCase {
                guard caseItem == n else { continue }
                print("Case \(n) \(name): size \(shorter.map(String.init) ?? "unchanged"), \(u.sorted { $0.key < $1.key }.map { String(format: "%llu=%02X", $0.key, $0.value) }.joined(separator: " "))")
            }
            let w = Guard(base, size: shorter, overwritten: u)
            let start = Date()
            do {
                try await readFile(w)
                errorKinds["ok", default: 0] += 1
            } catch let g as Limit {
                discoveries.append("\(name) case \(caseItem): \(g), \(w.reads) reads, \(w.read) bytes")
            } catch {
                errorKinds[String(describing: type(of: error)), default: 0] += 1
            }
            let duration = Date().timeIntervalSince(start)
            if duration > 2 { discoveries.append("\(name) case \(caseItem): \(String(format: "%.1f", duration)) s") }
            if w.largestRead > max(16 << 20, 4 * clean.largestRead) {
                discoveries.append("\(name) case \(caseItem): read of \(w.largestRead) bytes (clean \(clean.largestRead))")
            }
        }
        print("Fuzz \(name): \(cases) cases, seed \(seed), \(errorKinds.sorted { $0.key < $1.key })")
        #expect(discoveries.isEmpty, "\(discoveries.count) findings:\n\(discoveries.prefix(20).joined(separator: "\n"))")
    }

    /// The reader returns no result (MediaStream.header: nil). In the clean run an error in the seed data,
    /// under mutation allowed and counted separately.
    struct NotDetected: Error {}

    // MARK: Seed data

    /// Small real files in `FuzzData/` (server session 14): start of `bdmv-two-clips` 00001.m2ts // language-check: german-data
    /// (192 KB, H.264 and two AC-3) and `dvd-pal-two-chapters` VTS_01_1.VOB (128 KB) from // language-check: german-data
    /// check/test-media.sh, plus generated with ffmpeg from testsrc2 and sine: `small.ts` (MPEG-TS, H.264, // language-check: german-data
    /// AC-3 deu), `small.mp4` and `small.mov` (H.264, AAC deu, two chapters). No third-party rights involved.
    static func file(_ name: String) throws -> [UInt8] {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("FuzzData/" + name)
        return [UInt8](try Data(contentsOf: path))
    }

    static func crc32(_ b: [UInt8]) -> [UInt8] {
        var c: UInt32 = 0xFFFF_FFFF
        for x in b {
            c ^= UInt32(x) << 24
            for _ in 0..<8 { c = c & 0x8000_0000 != 0 ? (c << 1) ^ 0x04C1_1DB7 : c << 1 }
        }
        return [UInt8(c >> 24), UInt8(c >> 16 & 0xFF), UInt8(c >> 8 & 0xFF), UInt8(c & 0xFF)]
    }

    /// Small transport stream: PAT, PMT (H.264 and AC-3), PES with PTS; `m2ts` with a 4-byte timestamp.
    static func transportStream(m2ts: Bool) -> [UInt8] {
        func packet(_ pid: Int, start: Bool, _ use: [UInt8], counter: Int) -> [UInt8] {
            var p: [UInt8] = [0x47, UInt8((start ? 0x40 : 0) | pid >> 8), UInt8(pid & 0xFF)]
            let rest = 184 - use.count
            if rest > 0 {
                p += [UInt8(0x30 | counter & 0xF), UInt8(rest - 1)] + (rest > 1 ? [0x00] + [UInt8](repeating: 0xFF, count: rest - 2) : [])
            } else { p += [UInt8(0x10 | counter & 0xF)] }
            p += use.prefix(184)
            return (m2ts ? [0, 0, 0, 0] : []) + p
        }
        func table(_ id: UInt8, _ ext: Int, _ content: [UInt8]) -> [UInt8] {
            let n = content.count + 5 + 4
            let t = [id, UInt8(0xB0 | n >> 8), UInt8(n & 0xFF), UInt8(ext >> 8), UInt8(ext & 0xFF), 0xC1, 0, 0] + content
            return [0] + t + crc32(t)
        }
        func pes(_ sid: UInt8, pts: Int64, _ data: [UInt8]) -> [UInt8] {
            let p = [UInt8(0x21 | (pts >> 29) & 0x0E), UInt8(pts >> 22 & 0xFF), UInt8(0x01 | (pts >> 14) & 0xFE),
                     UInt8(pts >> 7 & 0xFF), UInt8(0x01 | (pts << 1) & 0xFE)]
            let length = sid == 0xE0 ? 0 : data.count + 8
            return [0, 0, 1, sid, UInt8(length >> 8), UInt8(length & 0xFF), 0x80, 0x80, 5] + p + data
        }
        let pat = table(0x00, 1, [0, 1, 0xF0, 0x00])
        let pmt = table(0x02, 1, [0xF0, 0x11, 0xF0, 0x00, 0x1B, 0xF0, 0x11, 0xF0, 0x00, 0x81, 0xF1, 0x00, 0xF0, 0x00])
        let sps: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0, 0, 0, 0, 1, 0x67, 0x64, 0x00, 0x28, 0xAC, 0xD9, 0x40, 0x78, 0x02, 0x27, 0xE5, 0x84, 0, 0, 3, 0, 4, 0, 0, 3, 0, 0xCA, 0x3C, 0x60, 0xC6, 0x58,
                            0, 0, 0, 1, 0x68, 0xEB, 0xE3, 0xCB, 0x22, 0xC0, 0, 0, 0, 1, 0x65, 0x88, 0x84]
        let ac3: [UInt8] = [0x0B, 0x77, 0x12, 0x34, 0x14, 0x40, 0x43, 0xFF] + [UInt8](repeating: 0x55, count: 60)
        var b = packet(0, start: true, pat, counter: 0) + packet(0x1000, start: true, pmt, counter: 0)
        for i in 0..<40 {
            b += packet(0x1011, start: true, pes(0xE0, pts: 90_000 + Int64(i) * 3754, sps + [UInt8](repeating: UInt8(i), count: 100)), counter: i)
            b += packet(0x1100, start: true, pes(0xBD, pts: 90_000 + Int64(i) * 2880, ac3), counter: i)
        }
        return b
    }

    /// Program stream: pack header, system header, video and AC-3 PES.
    static func programStream() -> [UInt8] {
        let pack: [UInt8] = [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 0x01, 0x89, 0xC3, 0xF8]
        let system: [UInt8] = [0, 0, 1, 0xBB, 0, 12, 0x80, 0xC4, 0xE1, 0x04, 0xE1, 0xFF, 0xE0, 0xE0, 0xE8, 0xBD, 0xE0, 0x3A]
        var b = pack + system
        for i in 0..<60 {
            let v = Array(transportStream(m2ts: false)[(2 * 188 + 4 + 9 + 5)..<(2 * 188 + 4 + 9 + 5 + 60)])
            b += pack + [0, 0, 1, 0xE0, 0, UInt8(v.count + 8), 0x81, 0x80, 5, 0x21, 0, UInt8(1 + i * 2), 0x00, 0x01] + v
            b += [0, 0, 1, 0xBD, 0, 72, 0x81, 0x80, 5, 0x21, 0, UInt8(1 + i * 2), 0x00, 0x01, 0x80, 1, 0, 1, 0x0B, 0x77] + [UInt8](repeating: 0x33, count: 52)
        }
        return b + [0, 0, 1, 0xB9]
    }

    static func mpls() -> [UInt8] {
        let stn = BD.stn(video: [BD.video(0x1011)], audio: [BD.audio(0x1100, 0x81, "deu"), BD.audio(0x1101, 0x83, "eng")], pg: [BD.pg(0x1200, "deu")])
        return BD.mpls(items: [BD.playItem(clip: "00001", inTime: 0, outTime: 45_000 * 600, stn: stn),
                               BD.playItem(clip: "00002", inTime: 0, outTime: 45_000 * 300, stn: stn, angles: ["00003"])],
                       marks: [(1, 0, 0), (1, 0, 45_000 * 300), (1, 1, 0)])
    }

    static func clpi() -> [UInt8] {
        BD.clpi(packets: 500_000, start: 27_000_000, end: 27_000_000 + 45_000 * 600,
                streams: [(0x1011, 0x1B, [0x61]), (0x1100, 0x81, [0x61] + BD.ascii("deu")), (0x1200, 0x90, BD.ascii("eng"))],
                videoPID: 0x1011, entries: (0..<50).map { (pts: Int64(27_000_000 + $0 * 45_000), spn: Int64($0 * 1000)) })
    }

    // MARK: Readers

    @Test func blurayPlaylistAndClipinfo() async throws {
        let m = Self.mpls()
        try await Self.check("MPLS", MemoryReader(m)) { l in _ = try BlurayPlaylist.parse(try await l.readInto(0..<l.size)) }
        try await Self.check("CLPI", MemoryReader(Self.clpi())) { l in _ = try BlurayClipInfo.parse(try await l.readInto(0..<l.size)) }
    }

    @Test func dvdIFO() async throws {
        let vmg = DVDTests.vmg, vts = DVDTests.vts
        // VMG and VTS one after the other; each mutation hits one of the two
        try await Self.check("IFO", MemoryReader(vmg + vts)) { l in
            let b = try await l.readInto(0..<l.size)
            let partA = Array(b.prefix(vmg.count)), partB = Array(b.dropFirst(vmg.count))
            _ = try await DVDDisc.open(MemoryFileProvider(files: ["VIDEO_TS/VIDEO_TS.IFO": partA, "VIDEO_TS/VTS_01_0.IFO": partB]))
        }
    }

    /// The sample rate is a floating-point number in the file; converted to an integer, a damaged one ended the program.
    @Test func matroskaSampleRate() async throws {
        func el(_ id: [UInt8], _ content: [UInt8]) -> [UInt8] { id + [0x40 | UInt8(content.count >> 8), UInt8(content.count & 0xFF)] + content }
        func bits(_ x: Double) -> [UInt8] { (0..<8).map { UInt8(x.bitPattern >> (56 - 8 * UInt64($0)) & 0xFF) } }
        for (rate, read) in [(48_000, 48_000), (192_000, 192_000), (1e300, 8000), (-1, 8000), (0, 8000), (.nan, 8000), (.infinity, 8000), (5e-324, 8000)] as [(Double, Double)] {
            let track = el([0xAE], el([0xD7], [1]) + el([0x83], [2]) + el([0x86], Array("A_AC3".utf8)) + el([0xE1], el([0xB5], bits(rate)) + el([0x9F], [6])))
            let file = el([0x1A, 0x45, 0xDF, 0xA3], el([0x42, 0x82], Array("matroska".utf8))) + el([0x18, 0x53, 0x80, 0x67], el([0x16, 0x54, 0xAE, 0x6B], track))
            #expect(try await Matroska.header(MemoryReader(file)).tracks.first?.audio?.sampleRate == read, "\(rate)")
        }
    }

    @Test func matroska() async throws {
        func el(_ id: [UInt8], _ content: [UInt8]) -> [UInt8] { id + [0x40 | UInt8(content.count >> 8), UInt8(content.count & 0xFF)] + content }
        func u(_ id: [UInt8], _ v: UInt64) -> [UInt8] { el(id, (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xFF) }) }
        let ebml = el([0x1A, 0x45, 0xDF, 0xA3], el([0x42, 0x82], Array("matroska".utf8)))
        let info = el([0x15, 0x49, 0xA9, 0x66], u([0x2A, 0xD7, 0xB1], 1_000_000) + el([0x44, 0x89], [0x40, 0xC3, 0x88, 0, 0, 0, 0, 0]))
        let video = el([0xAE], u([0xD7], 1) + u([0x83], 1) + el([0x86], Array("V_MPEG4/ISO/AVC".utf8))
            + el([0xE0], u([0xB0], 1920) + u([0xBA], 1080) + el([0x55, 0xB0], u([0x55, 0xB1], 1) + u([0x55, 0xBA], 1))))
        let audio = el([0xAE], u([0xD7], 2) + u([0x83], 2) + el([0x86], Array("A_AC3".utf8)) + el([0x22, 0xB5, 0x9C], Array("ger".utf8))
            + el([0xE1], u([0x9F], 6)))
        // subtitle track with ContentEncoding (header stripping, server session 28) like mkvmerge
        let encoding = el([0x6D, 0x80], el([0x62, 0x40], u([0x50, 0x32], 1) + u([0x50, 0x33], 0)
            + el([0x50, 0x34], u([0x42, 0x54], 3) + el([0x42, 0x55], [0x00, 0x2A]))))
        let text = el([0xAE], u([0xD7], 3) + u([0x83], 0x11) + el([0x86], Array("S_VOBSUB".utf8)) + encoding)
        let tracks = el([0x16, 0x54, 0xAE, 0x6B], video + audio + text)
        let chapters = el([0x10, 0x43, 0xA7, 0x70], el([0x45, 0xB9], el([0xB6], u([0x73, 0xC4], 1) + u([0x91], 0)
            + el([0x80], el([0x85], Array("Start".utf8)) + el([0x43, 0x7C], Array("ger".utf8))))))
        func block(_ track: UInt8, _ time: UInt16, _ n: Int) -> [UInt8] { el([0xA3], [0x80 | track, UInt8(time >> 8), UInt8(time & 0xFF), 0x80] + [UInt8](repeating: 0xAB, count: n)) }
        // ffmpeg: CRC-32 before the Timestamp; subtitle blocks with Cue and CueRelativePosition
        let crc = el([0xBF], [1, 2, 3, 4])
        let timestamp = u([0xE7], 0)
        let beforeText = crc + timestamp + block(1, 0, 200) + block(2, 0, 100)
        let textBlocks = [block(3, 10, 40), block(3, 900, 60)]
        let rel1 = UInt64(beforeText.count), rel2 = UInt64(beforeText.count + textBlocks[0].count + block(1, 40, 150).count)
        let clusterContent = beforeText + textBlocks[0] + block(1, 40, 150) + textBlocks[1] + block(2, 32, 100)
        let cluster = el([0x1F, 0x43, 0xB6, 0x75], clusterContent)
        func cue(_ time: UInt64, _ track: UInt64, _ c: UInt64, _ rel: UInt64?) -> [UInt8] {
            el([0xBB], u([0xB3], time) + el([0xB7], u([0xF7], track) + u([0xF1], c) + (rel.map { u([0xF0], $0) } ?? [])))
        }
        // SeekHead points to the Cues after the cluster; positions relative to the segment content
        func seekHead(_ cuesOn: UInt64) -> [UInt8] {
            el([0x11, 0x4D, 0x9B, 0x74], el([0x4D, 0xBB], el([0x53, 0xAB], [0x1C, 0x53, 0xBB, 0x6B]) + u([0x53, 0xAC], cuesOn)))
        }
        let front = seekHead(0).count + info.count + tracks.count + chapters.count
        let clusterOn = UInt64(front)
        let cues = el([0x1C, 0x53, 0xBB, 0x6B], cue(0, 1, clusterOn, nil) + cue(10, 3, clusterOn, rel1) + cue(900, 3, clusterOn, rel2))
        let content = seekHead(UInt64(front + cluster.count)) + info + tracks + chapters + cluster + cues
        let segment = [0x18, 0x53, 0x80, 0x67, 0x01, 0, 0, 0, 0, 0, UInt8(content.count >> 8), UInt8(content.count & 0xFF)] + content
        let file = ebml + segment
        // clean: the subtitles come via the Cues, with header stripping in the track
        let k = try await Matroska.header(MemoryReader(file))
        #expect(k.tracks.first { $0.number == 3 }?.compression == .header([0x00, 0x2A]))
        let places = try await Matroska.cuePlaces(MemoryReader(file), track: 3)
        #expect(try await Matroska.overCues(MemoryReader(file), places, track: 3)?.map(\.time) == [10, 900])
        // inputs found by the long run (server session 28): 64-bit fields from the file overflowed
        func replaced(_ pattern: [UInt8]) -> [UInt8] {
            var d = file
            let i = try! #require((0...(d.count - pattern.count)).first { d[$0..<($0 + pattern.count)].elementsEqual(pattern) })
            for k in (i + pattern.count - 8)..<(i + pattern.count) { d[k] = 0xFF }
            return d
        }
        func u8(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xFF) } }
        let relHuge = replaced([0xF0, 0x40, 0x08] + u8(rel2))
        let placesHuge = try await Matroska.cuePlaces(MemoryReader(relHuge), track: 3)
        #expect(try await Matroska.overCues(MemoryReader(relHuge), placesHuge, track: 3) == nil)
        #expect(try await Matroska.trackBlocks(MemoryReader(relHuge), track: 3).map(\.time) == [10, 900])
        let typeHuge = replaced([0x50, 0x33, 0x40, 0x08] + u8(0))
        #expect(try await Matroska.header(MemoryReader(typeHuge)).tracks.first { $0.number == 3 }?.compression == .other(100 + (1 << 32)))
        try await Self.check("Matroska", MemoryReader(file)) { l in
            let k = try await Matroska.header(l)
            _ = try? await Matroska.trackBlocks(l, track: k.tracks.first?.number ?? 1)
        }
        try await Self.check("Matroska subtitles via Cues", MemoryReader(file)) { l in
            _ = try await Matroska.header(l)
            _ = try await Matroska.trackBlocks(l, track: 3)
        }
    }

    @Test func transportAndProgramStream() async throws {
        // nil counts as NotDetected: this way the line shows how often the reader still detects the stream
        let header: (any RangeReader) async throws -> Void = { l in
            guard let k = try await MediaStream.header(l), !k.tracks.isEmpty else { throw NotDetected() }
        }
        try await Self.check("TS", MemoryReader(Self.transportStream(m2ts: false)), header)
        try await Self.check("M2TS", MemoryReader(Self.transportStream(m2ts: true)), header)
        try await Self.check("PS", MemoryReader(Self.programStream()), header)
        try await Self.check("TS real", MemoryReader(try Self.file("small.ts")), header)
        try await Self.check("M2TS real", MemoryReader(try Self.file("bd-clip.m2ts")), header)
        try await Self.check("PS real", MemoryReader(try Self.file("dvd.vob")), header)
    }

    @Test func realStreamsAreDetected() async throws {
        let ts = try #require(try await MediaStream.header(MemoryReader(try Self.file("small.ts"))))
        #expect(ts.format == .transportStream(packet: 188) && Set(ts.tracks.map(\.format)) == ["h264", "ac3"])
        let m2ts = try #require(try await MediaStream.header(MemoryReader(try Self.file("bd-clip.m2ts"))))
        #expect(m2ts.format == .transportStream(packet: 192) && m2ts.tracks.count == 3)
        #expect(m2ts.tracks.first?.video?.width == 1920 && m2ts.tracks.first?.video?.frameRate == 23.976)
        let ps = try #require(try await MediaStream.header(MemoryReader(try Self.file("dvd.vob"))))
        #expect(ps.format == .programStream && ps.tracks.first?.video?.height == 576 && ps.tracks.count == 3)
    }

    @Test func mp4HeaderAndChapter() async throws {
        for name in ["small.mp4", "small.mov"] {
            let b = try Self.file(name)
            let clean = try await MP4.header(MemoryReader(b))
            #expect(clean.chapters == 2, "\(name)")
            #expect(try await MP4.chapters(MemoryReader(b)).count == 2, "\(name)")
            try await Self.check("MP4 header \(name)", MemoryReader(b)) { l in _ = try await MP4.header(l) }
            try await Self.check("MP4 chapters \(name)", MemoryReader(b)) { l in _ = try await MP4.chapters(l) }
        }
    }

    /// ILVU chain of an interleaved DVD cell (angles, server session 28): NAV packs with DSI.
    @Test func ilvuChain() async throws {
        var sectors = (0..<12).map { i in [UInt8](repeating: UInt8(i), count: 2048) }
        sectors[0] = TitleStreamTests.nav(vobuEnd: 0, category: 0x6000, ilvuEnd: 1, next: 0)
        sectors[1] = TitleStreamTests.nav(vobuEnd: 0, category: 0x5000, ilvuEnd: 0, next: 3)
        sectors[4] = TitleStreamTests.nav(vobuEnd: 2, category: 0x7000, ilvuEnd: 2, next: 5)
        sectors[9] = TitleStreamTests.nav(vobuEnd: 1, category: 0x7000, ilvuEnd: 1, next: 0x7FFF_FFFF)
        try await Self.check("ILVU", MemoryReader(sectors.flatMap { $0 })) { l in
            let r = try await TitleStream.ilvus(l, from: 0, to: min(l.size, 11 * 2048) / 2048 * 2048)
            // never more bytes than the cell has, never backwards
            guard r.reduce(0, { $0 + $1.count }) <= 11 * 2048, zip(r, r.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound }) else {
                throw Limit.tooLarge(UInt64(r.count))
            }
        }
    }

    @Test func udfAndISO() async throws {
        let udf = UDF250TestDiscImage()
        try await Self.check("UDF", udf.discImage, cases: Self.cases / 3) { l in
            let fs = try await UDF.openFile(l)
            _ = try await DiscImageFiles.openFile(fs)
        }
        let (iso, _) = ISO9660Tests.discImage()
        try await Self.check("ISO 9660", iso) { l in
            let fs = try await ISO9660.openFile(l)
            _ = try await DiscImageFiles.openFile(fs)
        }
        try await Self.check("disc image", iso) { l in _ = try await DiscImage.openFile(l) }
    }
}
