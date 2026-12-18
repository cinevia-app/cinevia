/// DVD-Video from `VIDEO_TS`: titles, running time, chapters, video, audio and subtitle tracks from the
/// IFO files (DVD-Video Book; field offsets as in libdvdread `ifo_types.h`). Without Foundation.
///
/// - `VIDEO_TS.IFO` (VMGI): title table TT_SRPT with title set, chapter count and angles per title.
/// - `VTS_nn_0.IFO` (VTSI): attributes for video, up to 8 audio tracks and 32 subtitles, plus the
///   chapters (PTT_SRPT) and the program chains (PGCI) with running time, cells and the tracks
///   a chain actually uses.
///
/// If an IFO is unreadable, the reader uses the backup (`.BUP`).
public struct DVDDisc: Sendable {
    public let title: [DVDTitle]
    /// Title set number -> structure (chains, cells, time map, VOBU addresses), for players without
    /// their own IFO reader.
    public var titleRecords: [Int: DVDTitleRecord] = [:]

    public static func open(_ provider: any FileProvider) async throws -> DVDDisc {
        var folder: String?
        for k in ["VIDEO_TS", ""] {
            let p = k.isEmpty ? "VIDEO_TS.IFO" : "\(k)/VIDEO_TS.IFO"
            if try await provider.contents(of: p) != nil { folder = k; break }
        }
        guard let folder else { throw DVDError.noVideoTS }
        func path(_ n: String) -> String { folder.isEmpty ? n : "\(folder)/\(n)" }

        let vmg = try await ifo(provider, path("VIDEO_TS"), identifier: "DVDVIDEO-VMG")
        let table = try TitleTable.parse(vmg)
        var records: [Int: TitleRecord] = [:]
        var structure: [Int: DVDTitleRecord] = [:]
        for n in Set(table.map(\.titleRecord)).sorted() {
            let name = "VTS_" + (n < 10 ? "0\(n)" : "\(n)") + "_0"
            // A broken title set only costs its own titles
            if let b = try? await ifo(provider, path(name), identifier: "DVDVIDEO-VTS"), let s = try? TitleRecord.parse(b) {
                records[n] = s
                structure[n] = DVDTitleRecord(number: n, chains: s.chains.mapValues(\.isPublic), timeMaps: TitleRecord.timeMaps(b),
                                         vobuAddresses: TitleRecord.vobuAddresses(b))
            }
        }
        var title: [DVDTitle] = []
        for (i, e) in table.enumerated() {
            guard let s = records[e.titleRecord], let t = s.title(e, number: i + 1) else { continue }
            title.append(t)
        }
        return DVDDisc(title: title, titleRecords: structure)
    }

    /// Read the IFO and check its identifier; otherwise the `.BUP`.
    static func ifo(_ provider: any FileProvider, _ base: String, identifier: String) async throws -> [UInt8] {
        let k = Array(identifier.utf8)
        for suffix in ["IFO", "BUP"] {
            if let b = try? await provider.contents(of: "\(base).\(suffix)"), b.count >= 0x400, b.part(0, 12) == k { return b }
        }
        throw DVDError.broken("\(base).IFO and .BUP unreadable")
    }

    /// Main feature: longest running time; on a tie (to the second) more chapters, then the
    /// lower number.
    public var mainTitle: DVDTitle? {
        title.filter { $0.duration > 0 }.max { a, b in
            let present = Int(a.duration), db = Int(b.duration)
            if present != db { return present < db }
            if a.chapters != b.chapters { return a.chapters < b.chapters }
            return a.number > b.number
        }
    }
}

public enum DVDError: Error, Equatable, CustomStringConvertible {
    case noVideoTS
    case broken(String)
    public var description: String {
        switch self {
        case .noVideoTS: "no VIDEO_TS/VIDEO_TS.IFO"
        case let .broken(s): "DVD broken: \(s)"
        }
    }
}

public struct DVDTitle: Sendable, Equatable {
    /// Number on the disc (1 ...), as in the menu and in `lsdvd`.
    public var number: Int
    public var titleRecord: Int
    public var numberInTitleRecord: Int
    public var chapters: Int
    public var angle: Int
    /// Seconds, sum of the title's program chains.
    public var duration: Double
    /// Bytes of the cells (with angles only one), for the bit rate.
    public var bytes: UInt64
    public var video: DVDVideo
    public var audio: [DVDAudio]
    public var subtitles: [DVDSubtitle]
    /// Start of each chapter in seconds from the start of the title (PTT_SRPT -> program -> entry cell, sum
    /// of the cell times before it). Empty if the IFO has no program map.
    public var chapterStarts: [Double] = []
    /// Numbers of the program chains (from 1) in playback order, keys in `DVDTitleRecord.chains`.
    public var chains: [Int] = []

    /// Name like Blu-ray playlists, for the sidecar and `tech.playlist`.
    public var name: String { "title-\(number)" }
}

public struct DVDVideo: Sendable, Equatable {
    public enum Norm: String, Sendable { case ntsc, pal }
    /// 1 or 2
    public var mpeg: Int
    public var norm: Norm
    public var width: Int
    public var height: Int
    /// `4:3` or `16:9`
    public var aspectRatio: String
    public var frameRate: Double { norm == .pal ? 25 : 29.97 }
}

public struct DVDAudio: Sendable, Equatable {
    public enum Format: String, Sendable { case ac3, mpeg1, mpeg2, lpcm, dts, sdds, unknown }
    /// Stream number 0 ... 7 of the attributes.
    public var stream: Int
    /// Identifier in the program stream (private stream 1 or MPEG audio): AC-3 0x80+n, DTS 0x88+n,
    /// LPCM 0xA0+n, MPEG 0xC0+n.
    public var identifier: Int
    public var format: Format
    public var channels: Int
    public var sampleRate: Int
    /// ISO 639-1, lowercase; nil if not specified.
    public var language: String?
    /// 1 normal, 2 for the visually impaired, 3 and 4 commentary.
    public var addition: Int
}

public struct DVDSubtitle: Sendable, Equatable {
    /// Stream number 0 ... 31 of the attributes.
    public var stream: Int
    /// 0x20+n in the program stream.
    public var identifier: Int
    public var language: String?
    /// 1 normal, 2 large, 3 children, 5-7 subtitles for the hearing impaired, 9 forced, 13-15 commentary.
    public var addition: Int
}

// MARK: - Structure for players

/// A title set (`VTS_nn`). Sectors count from the start of `VTS_nn_1.VOB`, with the parts `_1` through `_9`
/// laid end to end (1 GiB minus one sector each is common, but not required).
public struct DVDTitleRecord: Sendable, Equatable {
    public var number: Int
    /// PGC number (from 1) -> chain.
    public var chains: [Int: DVDProgramChain]
    /// PGC number (from 1) -> time map (VTS_TMAPTI); missing on discs without a time map.
    public var timeMaps: [Int: DVDTimeMap]
    /// First sector of each VOBU of the title set, ascending (VTS_VOBU_ADMAP).
    public var vobuAddresses: [UInt32]
}

/// Program chain (PGC) as in the IFO.
public struct DVDProgramChain: Sendable, Equatable {
    /// Seconds according to the PGC header.
    public var duration: Double
    public var cells: [DVDCell]
    /// Entry cell per program (from 1); chapters point to programs via PTT_SRPT.
    public var programMap: [Int]
    /// 16 colors of the subtitle palette as 0x00YYCrCb.
    public var colorTable: [UInt32]
}

/// Cell of the program chain: playback entry (C_PBKT, 24 bytes) and position (C_POSIT, 4 bytes).
public struct DVDCell: Sendable, Equatable {
    public enum Block: Int, Sendable { case none = 0, first = 1, middle = 2, last = 3 }
    public var block: Block
    /// Part of an angle block (block type 1): one cell per angle, in sequence.
    public var angleBlock: Bool
    /// Seamless with the previous cell (category bit 3).
    public var seamless: Bool
    /// Interleaved (ILVU, category bit 2), for angles and seamless branching.
    public var nested: Bool
    public var duration: Double
    public var firstSector: UInt32
    /// End of the first ILVU (only for interleaved cells, otherwise 0).
    public var firstILVUEnd: UInt32
    /// Start of the last VOBU.
    public var lastVOBU: UInt32
    public var lastSector: UInt32
    public var vobID: Int
    public var cellID: Int
}

/// Time map of a chain: every `unit` seconds, the sector of the VOBU that contains that time.
public struct DVDTimeMap: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var sector: UInt32
        /// Bit 31: between this and the previous entry there is a cell change with a time jump.
        public var discontinuous: Bool
    }
    /// Seconds per entry.
    public var unit: Int
    public var items: [Entry]
}

// MARK: - Structures

/// Entry of the TT_SRPT in VIDEO_TS.IFO (12 bytes).
struct TitleItem: Equatable {
    var angle: Int
    var chapters: Int
    var titleRecord: Int
    var numberInTitleRecord: Int
}

enum TitleTable {
    static let sector = 2048

    static func parse(_ b: [UInt8]) throws -> [TitleItem] {
        let start = Int(b.be32(0xC4)) * sector
        guard start > 0, start + 8 <= b.count else { throw DVDError.broken("TT_SRPT outside VIDEO_TS.IFO") }
        let n = Int(b.be16(start))
        guard n > 0, n <= 99, start + 8 + 12 * n <= b.count else { throw DVDError.broken("TT_SRPT with \(n) titles") }
        return (0..<n).map { i in
            let o = start + 8 + 12 * i
            return TitleItem(angle: Int(b.u8(o + 1)), chapters: Int(b.be16(o + 2)), titleRecord: Int(b.u8(o + 6)),
                                numberInTitleRecord: Int(b.u8(o + 7)))
        }
    }
}

/// A program chain (PGC) with what the reader needs.
struct ProgramChain: Equatable {
    var duration: Double
    var bytes: UInt64
    /// Logical stream number -> physical (identifier in the program stream), for the streams the chain uses.
    var audio: [Int: Int]
    /// Subtitles: physical for 4:3 and for widescreen.
    var subtitles: [Int: (narrow: Int, wide: Int)]
    /// Running time per cell (seconds); angle cells other than the first count as 0.
    var cells: [Double] = []
    /// Entry cell per program (from 1).
    var programs: [Int] = []
    /// For `DVDTitleRecord`.
    var isPublic = DVDProgramChain(duration: 0, cells: [], programMap: [], colorTable: [])

    static func == (a: Self, b: Self) -> Bool {
        a.duration == b.duration && a.bytes == b.bytes && a.audio == b.audio && a.cells == b.cells && a.programs == b.programs
            && a.subtitles.mapValues { [$0.narrow, $0.wide] } == b.subtitles.mapValues { [$0.narrow, $0.wide] }
    }

    static func parse(_ b: [UInt8], _ o: Int) -> ProgramChain? {
        guard o > 0, o + 0xEC <= b.count else { return nil }
        let cells = Int(b.u8(o + 3))
        var bytes: UInt64 = 0
        var times: [Double] = []
        var list: [DVDCell] = []
        let zo = Int(b.be16(o + 0xE8)), lo = Int(b.be16(o + 0xEA))
        if zo > 0 {
            for i in 0..<cells {
                let c = o + zo + 24 * i
                guard c + 24 <= b.count else { break }
                let mode = b.u8(c) >> 6, type = (b.u8(c) >> 4) & 3
                let l = o + lo + 4 * i
                let situation = lo > 0 && l + 4 <= b.count
                list.append(DVDCell(block: DVDCell.Block(rawValue: Int(mode)) ?? .none, angleBlock: type == 1,
                                      seamless: b.u8(c) & 0x08 != 0, nested: b.u8(c) & 0x04 != 0,
                                      duration: time(b.part(c + 4, 4)), firstSector: b.be32(c + 8), firstILVUEnd: b.be32(c + 12),
                                      lastVOBU: b.be32(c + 16), lastSector: b.be32(c + 20),
                                      vobID: situation ? Int(b.be16(l)) : 0, cellID: situation ? Int(b.u8(l + 3)) : 0))
                // Angle blocks (type 1): only the first cell of the block counts
                if type == 1, mode >= 2 { times.append(0); continue }
                times.append(time(b.part(c + 4, 4)))
                let first = UInt64(b.be32(c + 8)), last = UInt64(b.be32(c + 20))
                if last >= first { bytes += (last - first + 1) * 2048 }
            }
        }
        var programs: [Int] = []
        let po = Int(b.be16(o + 0xE6))
        if po > 0 {
            for i in 0..<Int(b.u8(o + 2)) where o + po + i < b.count { programs.append(Int(b.u8(o + po + i))) }
        }
        var audio: [Int: Int] = [:], subtitles: [Int: (narrow: Int, wide: Int)] = [:]
        for i in 0..<8 {
            let x = b.be16(o + 0x0C + 2 * i)
            if x & 0x8000 != 0 { audio[i] = Int((x >> 8) & 7) }
        }
        for i in 0..<32 {
            let x = b.be32(o + 0x1C + 4 * i)
            if x & 0x8000_0000 != 0 { subtitles[i] = (Int((x >> 24) & 0x1F), Int((x >> 16) & 0x1F)) }
        }
        let colors = (0..<16).map { b.be32(o + 0xA4 + 4 * $0) & 0x00FF_FFFF }
        let duration = time(b.part(o + 4, 4))
        return ProgramChain(duration: duration, bytes: bytes, audio: audio, subtitles: subtitles, cells: times, programs: programs,
                             isPublic: DVDProgramChain(duration: duration, cells: list, programMap: programs, colorTable: colors))
    }

    /// Running time: BCD hours, minutes, seconds, then frame rate (bits 7-6: 1 = 25, 3 = 29.97) and frames.
    static func time(_ z: [UInt8]) -> Double {
        guard z.count == 4 else { return 0 }
        func bcd(_ x: UInt8) -> Double { Double((x >> 4) * 10 + (x & 0x0F)) }
        let rate: Double = (z[3] >> 6) == 1 ? 25 : (z[3] >> 6) == 3 ? 29.97 : 0
        let images = bcd(z[3] & 0x3F)
        return bcd(z[0]) * 3600 + bcd(z[1]) * 60 + bcd(z[2]) + (rate > 0 ? images / rate : 0)
    }
}

struct TitleRecord {
    var video: DVDVideo
    var audio: [DVDAudio]
    var subtitles: [DVDSubtitle]
    /// Per title in the set: the numbers of the program chains of its chapters, in order.
    var chapterChains: [[Int]] { chapters.map { $0.map(\.chain) } }
    /// Per title in the set: chapters as (program chain, program), both from 1.
    var chapters: [[(chain: Int, program: Int)]]
    /// PGC number (from 1) -> chain.
    var chains: [Int: ProgramChain]

    static let sector = 2048

    static func parse(_ b: [UInt8]) throws -> TitleRecord {
        let v0 = b.u8(0x200), v1 = b.u8(0x201)
        let norm: DVDVideo.Norm = (v0 >> 4) & 3 == 1 ? .pal : .ntsc
        let width = [720, 704, 352, 352][Int((v1 >> 2) & 3)]
        let height = (norm == .pal ? 576 : 480) / ((v1 >> 2) & 3 == 3 ? 2 : 1)
        let video = DVDVideo(mpeg: (v0 >> 6) == 0 ? 1 : 2, norm: norm, width: width, height: height,
                             aspectRatio: (v0 >> 2) & 3 == 3 ? "16:9" : "4:3")

        let na = min(Int(b.be16(0x202)), 8)
        let audio = (0..<na).map { i -> DVDAudio in
            let o = 0x204 + 8 * i
            let f: DVDAudio.Format = switch b.u8(o) >> 5 {
            case 0: .ac3
            case 2: .mpeg1
            case 3: .mpeg2
            case 4: .lpcm
            case 6: .dts
            case 7: .sdds
            default: .unknown
            }
            // Identifier provisionally from the logical number; the chain gives the physical one (title(_:number:))
            let k = Self.base(f) + i
            let rate = (b.u8(o + 1) >> 4) & 3 == 1 ? 96000 : 48000
            return DVDAudio(stream: i, identifier: k, format: f, channels: Int(b.u8(o + 1) & 7) + 1, sampleRate: rate,
                            language: (b.u8(o) >> 2) & 3 == 1 ? language(b.u8(o + 2), b.u8(o + 3)) : nil, addition: Int(b.u8(o + 5)))
        }
        let nu = min(Int(b.be16(0x254)), 32)
        let subtitles = (0..<nu).map { i -> DVDSubtitle in
            let o = 0x256 + 6 * i
            return DVDSubtitle(stream: i, identifier: 0x20 + i, language: b.u8(o) & 3 == 1 ? language(b.u8(o + 2), b.u8(o + 3)) : nil,
                                 addition: Int(b.u8(o + 5)))
        }

        // PGCI: chains of the titles
        let pgci = Int(b.be32(0xCC)) * sector
        guard pgci > 0, pgci + 8 <= b.count else { throw DVDError.broken("VTS_PGCI outside the IFO") }
        var chains: [Int: ProgramChain] = [:]
        let nk = Int(b.be16(pgci))
        for i in 0..<nk {
            let e = pgci + 8 + 8 * i
            guard e + 8 <= b.count else { break }
            if let k = ProgramChain.parse(b, pgci + Int(b.be32(e + 4))) { chains[i + 1] = k }
        }

        // PTT_SRPT: chapters per title (PGC number, program)
        let ptt = Int(b.be32(0xC8)) * sector
        guard ptt > 0, ptt + 8 <= b.count else { throw DVDError.broken("VTS_PTT_SRPT outside the IFO") }
        let nt = Int(b.be16(ptt))
        let end = Int(b.be32(ptt + 4)) + 1
        let offset = (0..<nt).map { Int(b.be32(ptt + 8 + 4 * $0)) }
        let chapters = (0..<nt).map { i -> [(chain: Int, program: Int)] in
            // End at most at the end of the IFO: a corrupted end (up to 2^32) would otherwise run
            // billions of iterations without an entry (FuzzTests, server session 14)
            let from = offset[i], to = min(i + 1 < nt ? offset[i + 1] : end, b.count - ptt)
            guard from >= 8, to >= from else { return [] }
            return stride(from: from, to: to, by: 4).compactMap { p in
                ptt + p + 4 <= b.count ? (Int(b.be16(ptt + p)), Int(b.be16(ptt + p + 2))) : nil
            }
        }
        return TitleRecord(video: video, audio: audio, subtitles: subtitles, chapters: chapters, chains: chains)
    }

    /// VTS_TMAPTI (pointer at 0xD4): count, reserved, last byte, then one offset per chain; each
    /// map: unit (s), reserved, count, 4 bytes per entry.
    static func timeMaps(_ b: [UInt8]) -> [Int: DVDTimeMap] {
        let t = Int(b.be32(0xD4)) * sector
        guard t > 0, t + 8 <= b.count else { return [:] }
        var r: [Int: DVDTimeMap] = [:]
        for i in 0..<Int(b.be16(t)) {
            let p = t + 8 + 4 * i
            guard p + 4 <= b.count else { break }
            let m = t + Int(b.be32(p))
            guard m + 4 <= b.count else { continue }
            let n = min(Int(b.be16(m + 2)), (b.count - m - 4) / 4)
            let e = (0..<n).map { k -> DVDTimeMap.Entry in
                let x = b.be32(m + 4 + 4 * k)
                return .init(sector: x & 0x7FFF_FFFF, discontinuous: x & 0x8000_0000 != 0)
            }
            r[i + 1] = DVDTimeMap(unit: Int(b.u8(m)), items: e)
        }
        return r
    }

    /// VTS_VOBU_ADMAP (pointer at 0xE4): last byte of the table, then the first sector per VOBU.
    static func vobuAddresses(_ b: [UInt8]) -> [UInt32] {
        let a = Int(b.be32(0xE4)) * sector
        guard a > 0, a + 4 <= b.count else { return [] }
        let n = min((Int(b.be32(a)) + 1 - 4) / 4, (b.count - a - 4) / 4)
        return n > 0 ? (0..<n).map { b.be32(a + 4 + 4 * $0) } : []
    }

    static func base(_ f: DVDAudio.Format) -> Int {
        switch f { case .dts: 0x88; case .lpcm: 0xA0; case .mpeg1, .mpeg2: 0xC0; default: 0x80 }
    }

    static func language(_ a: UInt8, _ b: UInt8) -> String? {
        func small(_ z: UInt8) -> UInt8? {
            switch z {
            case 0x41...0x5A: z + 0x20
            case 0x61...0x7A: z
            default: nil
            }
        }
        guard let x = small(a), let y = small(b) else { return nil }
        return String(decoding: [x, y], as: UTF8.self)
    }

    /// Title from the TT_SRPT entry; nil if the set does not know it.
    func title(_ e: TitleItem, number: Int) -> DVDTitle? {
        guard e.numberInTitleRecord >= 1, e.numberInTitleRecord <= chapterChains.count else { return nil }
        var episode: [Int] = []
        for k in chapterChains[e.numberInTitleRecord - 1] where !episode.contains(k) { episode.append(k) }
        let k = episode.compactMap { chains[$0] }
        guard !k.isEmpty else { return nil }
        // Physical numbers from the first chain that uses the stream
        var a: [Int: Int] = [:], u: [Int: Int] = [:]
        for x in k {
            for (l, p) in x.audio where a[l] == nil { a[l] = p }
            for (l, p) in x.subtitles where u[l] == nil { u[l] = video.aspectRatio == "16:9" ? p.wide : p.narrow }
        }
        let audio = audio.compactMap { s -> DVDAudio? in
            guard let p = a[s.stream] else { return nil }
            var s = s
            s.identifier = Self.base(s.format) + p
            return s
        }
        let subtitles = subtitles.compactMap { s -> DVDSubtitle? in
            guard let p = u[s.stream] else { return nil }
            var s = s
            s.identifier = 0x20 + p
            return s
        }
        // Chapter start: offset of the chain in the title plus the cells before the program's entry cell
        var offset: [Int: Double] = [:]
        var sum = 0.0
        for nr in episode { offset[nr] = sum; sum += chains[nr]?.duration ?? 0 }
        let starts = chapters[e.numberInTitleRecord - 1].compactMap { c -> Double? in
            guard let x = chains[c.chain], let v = offset[c.chain], c.program >= 1, c.program <= x.programs.count else { return nil }
            return v + x.cells.prefix(max(0, x.programs[c.program - 1] - 1)).reduce(0, +)
        }
        return DVDTitle(number: number, titleRecord: e.titleRecord, numberInTitleRecord: e.numberInTitleRecord,
                        chapters: e.chapters > 0 ? e.chapters : chapterChains[e.numberInTitleRecord - 1].count,
                        angle: max(1, e.angle), duration: k.reduce(0) { $0 + $1.duration }, bytes: k.reduce(0) { $0 + $1.bytes },
                        video: video, audio: audio, subtitles: subtitles,
                        chapterStarts: starts.count == chapters[e.numberInTitleRecord - 1].count ? starts : [], chains: episode)
    }
}
