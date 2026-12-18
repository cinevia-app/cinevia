import Foundation
import Testing
@testable import CineviaCore

// Synthetic tests ported from the app (its BlurayTests.swift), with `[UInt8]` instead of `Data`.
// Below, additionally, the test against a real Blu-ray image.

/// Builds MPLS and CLPI files field by field following the BD-ROM layout (as libbluray reads it),
/// independent of the parser.
enum BD {
    static func u8(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF)] }
    static func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    struct Stream { var pid: Int; var coding: Int; var attr: [UInt8] }
    static func video(_ pid: Int, _ coding: Int = 0x1B) -> Stream { Stream(pid: pid, coding: coding, attr: [0x61]) } // 1080p, 23.976
    static func audio(_ pid: Int, _ coding: Int, _ lang: String) -> Stream { Stream(pid: pid, coding: coding, attr: [0x61] + ascii(lang)) }
    static func pg(_ pid: Int, _ lang: String) -> Stream { Stream(pid: pid, coding: 0x90, attr: ascii(lang)) }

    static func stn(video: [Stream], audio: [Stream], pg: [Stream]) -> [UInt8] {
        var body: [UInt8] = [0, 0]                               // reserved
        body += u8(video.count) + u8(audio.count) + u8(pg.count) + u8(0) // IG
        body += [0, 0, 0] + [0, 0, 0, 0, 0]                       // sec. audio, sec. video, PiP PG, reserved 5
        for s in video + audio + pg {
            body += u8(9) + u8(1) + u16(s.pid) + [UInt8](repeating: 0, count: 6) // stream_entry type 1
            let attr = u8(s.coding) + s.attr
            body += u8(attr.count + 1) + attr + [0]               // stream_attributes (with padding byte)
        }
        return u16(body.count) + body
    }

    static func playItem(clip: String, inTime: Int, outTime: Int, stn: [UInt8], angles: [String] = [], connection: Int = 1) -> [UInt8] {
        var b = ascii(clip) + ascii("M2TS")
        b += u16((angles.isEmpty ? 0 : 0x10) | connection)        // is_multi_angle, connection_condition
        b += u8(0) + u32(inTime) + u32(outTime)                   // ref_to_STC_id, IN, OUT
        b += [UInt8](repeating: 0, count: 8) + [0, 0] + [0, 0]    // UO_mask, random_access, still_mode, still_time
        if !angles.isEmpty {
            b += u8(angles.count + 1) + [0]
            for a in angles { b += ascii(a) + ascii("M2TS") + [0] }
        }
        b += stn
        return u16(b.count) + b
    }

    static func mpls(items: [[UInt8]], marks: [(type: Int, item: Int, time: Int)]) -> [UInt8] {
        var playList: [UInt8] = [0, 0] + u16(items.count) + u16(0)
        for i in items { playList += i }
        playList = u32(playList.count) + playList
        var markList: [UInt8] = u16(marks.count)
        for m in marks { markList += [0] + u8(m.type) + u16(m.item) + u32(m.time) + u16(0xFFFF) + u32(0) }
        markList = u32(markList.count) + markList
        let appInfo: [UInt8] = u32(14) + [UInt8](repeating: 0, count: 14)
        let playListStart = 40 + appInfo.count
        let markStart = playListStart + playList.count
        let head = ascii("MPLS") + ascii("0200") + u32(playListStart) + u32(markStart) + u32(0) + [UInt8](repeating: 0, count: 20)
        return head + appInfo + playList + markList
    }

    /// An entry point per BD-ROM: PTS 33 bits (90 kHz), SPN 32 bits
    static func clpi(packets: Int, start: Int, end: Int, streams: [(pid: Int, coding: Int, attr: [UInt8])],
                     videoPID: Int, entries: [(pts: Int64, spn: Int64)]) -> [UInt8] {
        let clipInfo: [UInt8] = { var b: [UInt8] = [0, 0, 1, 1] + u32(0) + u32(0) + u32(packets); return u32(b.count) + b }()
        let seq: [UInt8] = {
            var b: [UInt8] = [0, 1] + u32(0) + u8(1) + u8(0)              // 1 ATC: SPN_ATC_start, 1 STC, offset
            b += u16(0x1001) + u32(0) + u32(start) + u32(end)             // PCR_PID, SPN_STC_start, start, end
            return u32(b.count) + b
        }()
        let prog: [UInt8] = {
            var b: [UInt8] = [0, 1] + u32(0) + u16(0x100) + u8(streams.count) + [0]
            for s in streams {
                let info = u8(s.coding) + s.attr
                b += u16(s.pid) + u8(info.count) + info
            }
            return u32(b.count) + b
        }()
        // EP_map: coarse entry whenever the upper PTS bits or SPN bits change
        var coarse: [(fine: Int, pts: Int, spn: Int)] = []
        var fine: [UInt8] = []
        for (k, e) in entries.enumerated() {
            let ptsCoarse = Int(e.pts >> 19) & 0x3FFF
            if coarse.last.map({ $0.pts != ptsCoarse || ($0.spn & ~0x1FFFF) != (Int(e.spn) & ~0x1FFFF) }) ?? true {
                coarse.append((k, ptsCoarse, Int(e.spn)))
            }
            let ptsFine = Int(e.pts >> 9) & 0x7FF
            fine += u32(ptsFine << 17 | Int(e.spn) & 0x1FFFF)
        }
        var one: [UInt8] = u32(4 + coarse.count * 8)                       // EP_fine_table_start_address
        for c in coarse { one += u32(c.fine << 14 | c.pts) + u32(c.spn) }
        one += fine
        let epHead: [UInt8] = [0, 1]                                       // reserved, 1 PID
        let entryLen = 12
        let oneStart = epHead.count + entryLen
        let bits = UInt64(1) << 34 | UInt64(coarse.count) << 18 | UInt64(entries.count) // EP_stream_type 1
        let entry = u16(videoPID) + u16(Int(bits >> 32)) + u32(Int(bits & 0xFFFF_FFFF)) + u32(oneStart)
        let cpiBody: [UInt8] = u16(1) + epHead + entry + one             // CPI_type 1 = EP_map
        let cpi = u32(cpiBody.count) + cpiBody

        let seqStart = 40 + clipInfo.count
        let progStart = seqStart + seq.count
        let cpiStart = progStart + prog.count
        let head = ascii("HDMV") + ascii("0200") + u32(seqStart) + u32(progStart) + u32(cpiStart) + u32(0) + u32(0)
            + [UInt8](repeating: 0, count: 12)
        return head + clipInfo + seq + prog + cpi
    }
}

@Suite("Blu-ray structures")
struct BlurayStructureTests {
    @Test func playlistWithSTNAndChapters() throws {
        let stn = BD.stn(video: [BD.video(0x1011)],
                         audio: [BD.audio(0x1100, 0x86, "deu"), BD.audio(0x1101, 0x81, "eng")],
                         pg: [BD.pg(0x1200, "deu")])
        let items = [BD.playItem(clip: "00042", inTime: 27_000_000, outTime: 27_000_000 + 45_000 * 600, stn: stn),
                     BD.playItem(clip: "00043", inTime: 900_000, outTime: 900_000 + 45_000 * 60, stn: stn, angles: ["00044"])]
        let data = BD.mpls(items: items, marks: [(1, 0, 27_000_000), (1, 0, 27_000_000 + 45_000 * 300),
                                                 (2, 0, 27_000_000 + 45_000), (1, 1, 900_000 + 45_000 * 30)])
        let pl = try BlurayPlaylist.parse(data, name: "00800.mpls")
        #expect(pl.version == "0200")
        #expect(pl.items.map(\.clip) == ["00042", "00043"])
        #expect(pl.items.map(\.angles) == [1, 2])
        #expect(pl.items[0].connectionCondition == 1)
        #expect(pl.duration == .from(seconds: 660))
        // Second item with an angle: the STN follows the angle block and must be read the same way
        for item in pl.items {
            #expect(item.streams.map(\.pid) == [0x1011, 0x1100, 0x1101, 0x1200])
            #expect(item.streams.map(\.kind) == [.video, .audio, .audio, .pg])
            #expect(item.streams.map(\.language) == [nil, "deu", "eng", "deu"])
            #expect(item.streams[0].videoFormat == 6 && item.streams[0].frameRate == 1)
            #expect(item.streams[1].audioPresentation == 6 && item.streams[1].samplingFrequency == 1)
        }
        // Chapters only from entry marks (type 1), on the playlist's timeline
        #expect(pl.chapters.map(\.start) == [0, .from(seconds: 300), .from(seconds: 630)])
    }

    @Test func clipInfoWithEPMap() throws {
        // Entry points every 2 s from PTS 54000000 (600 s), SPN growing past the 17-bit boundary
        let entries: [(pts: Int64, spn: Int64)] = (0..<300).map { k in (54_000_000 + Int64(k) * 180_000, 4 + Int64(k) * 1_500) }
        let data = BD.clpi(packets: 500_000, start: 27_000_000, end: 27_000_000 + 45_000 * 600,
                           streams: [(0x1011, 0x1B, [0x61]), (0x1100, 0x81, [0x61] + BD.ascii("deu")), (0x1200, 0x90, BD.ascii("eng"))],
                           videoPID: 0x1011, entries: entries)
        let ci = try BlurayClipInfo.parse(data)
        #expect(ci.sourcePacketCount == 500_000)
        #expect(ci.presentationStart == 27_000_000 && ci.presentationEnd == 27_000_000 + 45_000 * 600)
        #expect(ci.streams.map(\.pid) == [0x1011, 0x1100, 0x1200])
        #expect(ci.streams.map(\.language) == [nil, "deu", "eng"])
        let eps = try #require(ci.entryPoints[0x1011])
        #expect(eps.count == 300)
        for (e, want) in zip(eps, entries) {
            // fine resolution of the PTS: 512 ticks
            #expect(abs(e.pts - want.pts) < 512)
            #expect(e.spn == want.spn)
        }
    }

    @Test func wrongId() {
        #expect(throws: BlurayError.self) { try BlurayPlaylist.parse(Array("HDMV0200".utf8) + [UInt8](repeating: 0, count: 40)) }
        #expect(throws: BlurayError.self) { try BlurayClipInfo.parse([UInt8]([0x4D, 0x50])) }
    }
}

/// In-memory FileProvider: disc layout without real files.
struct MemoryFileProvider: FileProvider {
    var files: [String: [UInt8]]
    var description: String { "memory" }
    func source(_ path: String) throws -> any RangeReader {
        guard let d = files[path] else { throw FileProviderError.notFound(path) }
        return MemoryReader(d)
    }
    func list(_ directory: String) async throws -> [String] {
        files.keys.filter { $0.hasPrefix(directory + "/") }.map { String($0.dropFirst(directory.count + 1)) }.sorted()
    }
    func contents(of path: String) async throws -> [UInt8]? { files[path] }
}

@Suite("Blu-ray folder")
struct BlurayDiscTests {
    func playlist(seconds: [Int], chapters: Int = 1) -> [UInt8] {
        let stn = BD.stn(video: [BD.video(0x1011)], audio: [], pg: [])
        let items = seconds.enumerated().map { k, s in
            BD.playItem(clip: String(format: "%05d", k), inTime: 0, outTime: s * 45_000, stn: stn)
        }
        return BD.mpls(items: items, marks: (0..<chapters).map { (1, 0, $0 * 45_000) })
    }

    @Test func mainPlaylist() async throws {
        var files: [String: [UInt8]] = ["BDMV/index.bdmv": Array("INDX0200".utf8)]
        files["BDMV/PLAYLIST/00000.mpls"] = playlist(seconds: [30])            // warning notice
        files["BDMV/PLAYLIST/00001.mpls"] = playlist(seconds: [5400], chapters: 12)
        files["BDMV/PLAYLIST/00002.mpls"] = playlist(seconds: [5400], chapters: 24) // same length, more chapters
        files["BDMV/PLAYLIST/00003.mpls"] = playlist(seconds: [2700, 2700], chapters: 24) // fragmented
        files["BDMV/PLAYLIST/00004.mpls"] = Array("broken".utf8)
        let disc = try await BlurayDisc.open(MemoryFileProvider(files: files))
        #expect(disc.playlists.map(\.name) == ["00000.mpls", "00001.mpls", "00002.mpls", "00003.mpls"])
        #expect(disc.mainPlaylist?.name == "00002.mpls")
    }

    /// Playlist made of pieces (clip, from, to in seconds, connection_condition) with `audio` audio tracks.
    func playlist(_ pieces: [(String, Int, Int, Int)], audio: Int = 2, chapters: Int = 1) -> [UInt8] {
        let stn = BD.stn(video: [BD.video(0x1011)], audio: (0..<audio).map { BD.audio(0x1100 + $0, 0x81, "eng") }, pg: [])
        let items = pieces.map { BD.playItem(clip: $0.0, inTime: $0.1 * 45_000, outTime: $0.2 * 45_000, stn: stn, connection: $0.3) }
        return BD.mpls(items: items, marks: (0..<chapters).map { (1, 0, $0 * 45_000) })
    }

    func mainMovie(_ playlists: [String: [UInt8]]) async throws -> String? {
        var files: [String: [UInt8]] = ["BDMV/index.bdmv": Array("INDX0200".utf8)]
        for (n, d) in playlists { files["BDMV/PLAYLIST/\(n).mpls"] = d }
        return try await BlurayDisc.open(MemoryFileProvider(files: files)).mainPlaylist?.name
    }

    /// Lionsgate (Arbitrage): 00071 appends 00072 200 times and, at 3:37, is longer than the movie.
    @Test func loopLosesAgainstMovie() async throws {
        let loop = [("00071", 0, 67, 1)] + Array(repeating: ("00072", 0, 65, 1), count: 200)
        let p = try BlurayPlaylist.parse(playlist(loop), name: "00071.mpls")
        #expect(p.duration.seconds > 13_000)
        #expect(Int(p.uniqueDuration.seconds) == 132)
        #expect(try await mainMovie(["00071": playlist(loop, chapters: 201), "00021": playlist([("00021", 0, 6404, 1)], chapters: 11),
                                     "00600": playlist([("00071", 0, 67, 1)])]) == "00021.mpls")
        // Overlapping ranges count once
        let q = try BlurayPlaylist.parse(playlist([("00001", 0, 600, 1), ("00001", 300, 900, 1), ("00002", 0, 100, 1)]))
        #expect(Int(q.uniqueDuration.seconds) == 1000 && Int(q.duration.seconds) == 1300)
    }

    /// HBO (Game of Thrones): every piece three times, plus many different clips; the unique part is still
    /// longer than the episode, but more than 10 % is repetition.
    @Test func triplePiecesAreLoop() async throws {
        let garbled = (0..<40).flatMap { k in Array(repeating: (String(format: "%05d", 400 + k), 0, 300, 1), count: 3) }
        #expect(try await mainMovie(["00955": playlist(garbled, audio: 1), "00809": playlist([("00002", 0, 3807, 1)], audio: 5)]) == "00809.mpls")
    }

    /// Gravity: "play all" across nine documentaries (1:46) is longer than the movie (1:30).
    @Test func collectionLosesAgainstMovie() async throws {
        var p: [String: [UInt8]] = ["00100": playlist([("00098", 0, 5458, 1)], audio: 6)]
        let parts = (0..<9).map { (String(format: "%05d", 121 + $0), 0, 700, 1) }
        p["00201"] = playlist(parts, audio: 6)
        for (k, t) in parts.enumerated() { p[String(format: "%05d", 202 + k)] = playlist([t], audio: 6) }
        #expect(try await mainMovie(p) == "00100.mpls")
    }

    /// Disney (Rogue One): the movie made of 20 seamlessly connected reels, each reel also as its own
    /// playlist; that is not a collection.
    @Test func seamlessRolesAreNoCollection() async throws {
        let roles = (0..<20).map { (String(format: "%05d", 800 + $0), 0, 400, $0 == 0 ? 1 : 5) }
        var p: [String: [UInt8]] = ["00800": playlist(roles, chapters: 50)]
        for (k, r) in roles.enumerated() { p[String(format: "%05d", 810 + k)] = playlist([(r.0, r.1, r.2, 1)]) }
        p["00830"] = playlist([("00820", 0, 3012, 1)])
        #expect(try await mainMovie(p) == "00800.mpls")
    }

    /// The Dark Knight Rises: movie plus 13 minutes of appended short clips; Monsieur Claude: movie plus
    /// one black frame (does not count as an appendix, the playlist with the chapters stays).
    @Test func appendedBonus() async throws {
        let movie = ("00004", 0, 9872, 1)
        let attachment = (0..<26).map { (String(format: "%05d", 108 + $0), 0, 30, 1) }
        #expect(try await mainMovie(["00091": playlist([movie] + attachment, chapters: 45), "00100": playlist([movie], chapters: 18)]) == "00100.mpls")
        let claude = ("00003", 0, 5806, 1)
        #expect(try await mainMovie(["01003": playlist([claude, ("00010", 0, 1, 1)], chapters: 11), "00003": playlist([claude])]) == "01003.mpls")
    }

    /// Inception: the Extraction Mode (movie with inserted bonus clips, 3:10, one audio track) versus the
    /// movie (2:28, four audio tracks).
    @Test func moreTracksBeforeLongerBonusVariant() async throws {
        let movie = (0..<10).map { (String(format: "%05d", 1 + $0), 0, 888, 5) }
        let extraction = zip(movie, (0..<10).map { (String(format: "%05d", 38 + $0), 0, 250, 1) }).flatMap { [$1, $0] }
        #expect(try await mainMovie(["00100": playlist(movie, audio: 4), "00101": playlist(extraction, audio: 1)]) == "00100.mpls")
    }

    /// Rebuilt from the images on the Pi (server session 56, `cinevia-server disc-image`, read only): five discs whose
    /// main playlist used to be an obfuscation playlist (running time 3:38 to 5:12 with identical values across several
    /// discs of a series). Seconds rounded, clips and order as on the disc.
    @Test func obfuscatedDiscsFromPi() async throws {
        func loop(_ earliest: (String, Int)?, _ clip: String, _ s: Int, times: Int) -> [UInt8] {
            let start = earliest.map { [($0.0, 0, $0.1, 1)] } ?? []
            return playlist(start + Array(repeating: (clip, 0, s, 1), count: times), audio: 1, chapters: times + 1)
        }
        // Return of the Jedi: 00020 (5:12:30, one clip 301 times), 00720 (2:14:48 from 451 identical pieces),
        // the movie 00800 = 00850 = 00300 (intro with three angles) + 00301, 00301 also on its own
        var jedi: [String: [UInt8]] = ["00020": loop(("00020", 70), "00021", 62, times: 301), "00720": loop(nil, "00720", 18, times: 451)]
        let movie = [("00300", 0, 143, 1), ("00301", 0, 7944, 5)]
        jedi["00800"] = playlist(movie, audio: 7, chapters: 51)
        jedi["00850"] = playlist(movie, audio: 7, chapters: 51)
        jedi["00301"] = playlist([movie[1]], audio: 7)
        jedi["00300"] = playlist([movie[0]], audio: 7)
        jedi["00011"] = playlist([("00011", 0, 23, 1)], audio: 1)
        #expect(try await mainMovie(jedi) == "00800.mpls")

        // Bourne Identity: 00133 (3:58:12 from the same clip 242 times), 00586 (1:27 from 84 pieces, three clips),
        // the movie three times as 00000, 00001 (2 chapters), 00504
        var bourne: [String: [UInt8]] = ["00133": loop(nil, "00002", 59, times: 242), "00099": loop(nil, "00002", 59, times: 76),
                                         "00002": loop(("00007", 60), "00008", 60, times: 81)]
        bourne["00586"] = playlist([("00347", 0, 300, 1), ("00372", 0, 300, 1)] + Array(repeating: ("00348", 0, 62, 1), count: 82), audio: 1)
        bourne["00000"] = playlist([("00009", 0, 7117, 1)], audio: 4, chapters: 21)
        bourne["00001"] = playlist([("00009", 0, 7117, 1)], audio: 4, chapters: 2)
        bourne["00504"] = playlist([("00009", 0, 7117, 1)], audio: 4, chapters: 21)
        #expect(try await mainMovie(bourne) == "00000.mpls")

        // Mission: Impossible 5: 00020 (4:14:51), 01000 and 01001 (3:45:58 each, a 45 s clip 301 times)
        let mi5: [String: [UInt8]] = ["00020": loop(("00020", 50), "00021", 50, times: 301), "01000": loop(nil, "01010", 45, times: 301),
                                      "01001": loop(nil, "01011", 45, times: 301), "00800": playlist([("00800", 0, 7894, 1)], audio: 5, chapters: 16)]
        #expect(try await mainMovie(mi5) == "00800.mpls")

        // The Force Awakens: 00000 (2:27 from 304 identical pieces), three versions of equal length with their own intro
        // (00151, 00154, 00155) before the same reels, and the main reel 00153 on its own (2:06:48)
        var force: [String: [UInt8]] = ["00000": loop(nil, "00002", 29, times: 304), "00020": loop(("00029", 60), "00030", 48, times: 301)]
        for (n, v) in [("00800", "00151"), ("00801", "00154"), ("00802", "00155")] {
            force[n] = playlist([(v, 0, 60, 1), ("00152", 0, 617, 5), ("00153", 0, 7609, 5)], audio: 6, chapters: 51)
        }
        force["00803"] = playlist([("00153", 0, 7609, 1)], audio: 6)
        #expect(try await mainMovie(force) == "00800.mpls")

        // Valerian (Lionsgate, like Arbitrage): 00071 (3:37:59, one clip 200 times) versus the movie 00021
        let valerian = ["00071": loop(("00071", 67), "00072", 65, times: 200), "00021": playlist([("00021", 0, 8224, 1)], chapters: 13)]
        #expect(try await mainMovie(valerian) == "00021.mpls")
    }

    /// Obfuscation without repetition: 300 different clips of 50 s (4:10 unique, longer than the movie), not
    /// seamless. Loses against the movie; the movie made of seamless reels of a few minutes stays the movie.
    @Test func choppedWithoutRetryLoses() async throws {
        let chopped = (0..<300).map { (String(format: "%05d", 1000 + $0), 0, 50, 1) }
        #expect(try await mainMovie(["00020": playlist(chopped, audio: 1, chapters: 300), "00800": playlist([("00800", 0, 7894, 1)], chapters: 16)])
                == "00800.mpls")
        // without another playlist it is still the choice (better than nothing)
        #expect(try await mainMovie(["00020": playlist(chopped, audio: 1)]) == "00020.mpls")
        // 120 seamless reels of 70 s are a movie, not obfuscation
        let roles = (0..<120).map { (String(format: "%05d", 2000 + $0), 0, 70, $0 == 0 ? 1 : 5) }
        #expect(try await mainMovie(["00800": playlist(roles, chapters: 30), "00900": playlist([("00900", 0, 5000, 1)])]) == "00800.mpls")
    }

    @Test func withoutBDMV() async {
        await #expect(throws: BlurayError.self) { try await BlurayDisc.open(MemoryFileProvider(files: [:])) }
    }
}

/// Real image: main movie, duration, chapters and clips, read directly from the .img. Expected values from
/// an independent Python reader of the MPLS fields and from ffprobe (duration of the M2TS 5045.888 s)
/// on the image mounted with hdiutil (docs/spike-2-udf.md).
@Suite("Blu-ray from the image")
struct BlurayDiscImageTests {
    static let bluray = RealDiscImagesTests.bluray

    static func disc() async throws -> BlurayDisc {
        let fs = try await DiscImage.openFile(LocalFile(path: bluray))
        return try await BlurayDisc.open(try await DiscImageFiles.openFile(fs))
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: bluray)))
    func mainMovie() async throws {
        let disc = try await Self.disc()
        #expect(disc.bdmv == "BDMV")
        #expect(disc.playlists.map(\.name) == (0...10).map { "000\($0 < 10 ? "0" : "")\($0).mpls" })
        let h = try #require(disc.mainPlaylist)
        #expect(h.name == "00002.mpls")
        #expect(h.items.map(\.clip) == ["00006"])
        let item = h.items[0]
        #expect(item.inTime == 27_000_000 && item.outTime == 254_064_337 && item.angles == 1)
        #expect(h.duration == Nanoseconds(254_064_337 - 27_000_000) * 200_000 / 9)   // 1:24:05.874
        #expect(abs(h.duration.seconds - 5045.874) < 0.001)
        #expect(item.streams.map(\.kind) == [.video, .audio, .audio, .audio, .pg, .pg, .ig])
        #expect(item.streams.map(\.language) == [nil, "deu", "eng", "eng", "deu", "deu", "deu"])

        // Chapters (entry marks), in seconds to 1 ms
        let expected = [0.0, 448.281, 658.741, 1075.616, 1334.291, 1656.738, 2134.507, 2461.459, 2629.544,
                    2871.702, 3146.185, 3337.125, 3811.766, 4320.191, 4463.751, 4723.802, 5045.123]
        #expect(h.chapters.count == expected.count)
        for (c, s) in zip(h.chapters, expected) { #expect(abs(c.start.seconds - s) < 0.001, "\(c.start.seconds) instead of \(s)") }

        // Longest of the rest: the bonus material made of 20 PlayItems of the same clip
        let bonus = try #require(disc.playlists.first { $0.name == "00005.mpls" })
        #expect(bonus.items.count == 20 && Set(bonus.items.map(\.clip)) == ["00007"])
    }

    /// Clip info and stream match: every entry point of the EP_map points, in the M2TS (19 extents),
    /// to a packet with sync byte 0x47 after the 4-byte header.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: bluray)))
    func clipsAndEntryPoints() async throws {
        let disc = try await Self.disc()
        let h = try #require(disc.mainPlaylist)
        let ci = try #require(try await disc.clipInfo("00006"))
        #expect(ci.presentationStart == h.items[0].inTime && ci.presentationEnd == h.items[0].outTime)
        let stream = try disc.streamSource("00006")
        #expect(stream.size == 20_211_873_792)
        #expect(UInt64(ci.sourcePacketCount) * 192 == stream.size)
        let video = try #require(h.items[0].streams.first { $0.kind == .video })
        let eps = try #require(ci.entryPoints[video.pid])
        #expect(eps.count > 1000)
        #expect(zip(eps, eps.dropFirst()).allSatisfy { $0.spn < $1.spn && $0.pts < $1.pts })
        let selection = stride(from: 0, to: eps.count, by: max(1, eps.count / 200)).map { eps[$0] } + [eps.last!]
        for e in selection {
            let b = try await stream.readInto(UInt64(e.spn) * 192..<UInt64(e.spn) * 192 + 5)
            #expect(b[4] == 0x47, "SPN \(e.spn)")
        }
        #expect(try await disc.clipInfo("99999") == nil)
        #expect(throws: FileProviderError.self) { try disc.streamSource("99999") }
    }
}
