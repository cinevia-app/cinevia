// Portiert aus filmhort-app (FilmhortEngine/Bluray/BlurayStructures.swift, Stand 08.11.2026), ohne
// Foundation. Oeffentliche Namen und Felder wie dort, damit die App diese Typen aus dem Kern nehmen
// kann; deshalb englische Bezeichner. Aenderungen an der Form: `parse` nimmt jede
// Byte-Sammlung (`Data` wie `[UInt8]`), weil der Kern `Data` nicht kennt, und `samplingRate`/
// `channelCount` sind oeffentlich (die App nutzt sie im Demuxer).

/// Lesehilfe fuer die big-endian Binaerstrukturen der Blu-ray (MPLS, CLPI).
struct BEReader {
    let b: [UInt8]
    init<D: Collection>(b: D) where D.Element == UInt8 { self.b = Array(b) }
    func u8(_ i: Int) throws -> Int { guard i < b.count else { throw BlurayError.truncated }; return Int(b[i]) }
    func u16(_ i: Int) throws -> Int { guard i + 2 <= b.count else { throw BlurayError.truncated }; return Int(b[i]) << 8 | Int(b[i + 1]) }
    func u32(_ i: Int) throws -> Int {
        guard i + 4 <= b.count else { throw BlurayError.truncated }
        return Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }
    func ascii(_ i: Int, _ n: Int) throws -> String {
        guard i + n <= b.count else { throw BlurayError.truncated }
        return String(decoding: b[i..<(i + n)], as: UTF8.self)
    }
}

public enum BlurayError: Error, CustomStringConvertible, Sendable {
    case truncated, badMagic(String), noPlaylist, noBDMV
    public var description: String {
        switch self {
        case .truncated: "Blu-ray-Struktur abgeschnitten"
        case let .badMagic(m): "Unerwartete Kennung \(m)"
        case .noPlaylist: "Keine abspielbare Playlist gefunden"
        case .noBDMV: "Kein BDMV-Ordner gefunden"
        }
    }
}

/// Eine Spur laut STN_table (Playlist) bzw. ProgramInfo (Clip).
public struct BlurayStream: Sendable, Equatable {
    public enum Kind: String, Sendable { case video, audio, pg, ig, text }
    public var kind: Kind
    public var pid: UInt16
    public var codingType: UInt8
    public var language: String?
    /// Video: video_format (1 = 480i, 4 = 1080i, 6 = 1080p, 8 = 2160p …) und frame_rate (1 = 23,976 …)
    public var videoFormat: Int?
    public var frameRate: Int?
    /// Nur CLPI (ProgramInfo): aspect_ratio, 2 = 4:3, 3 = 16:9 (Server-Sitzung 17).
    public var aspectRatio: Int?
    /// Nur HEVC (UHD, MPLS 0300): dynamic_range_type (0 SDR, 1 HDR10, 2 Dolby Vision), color_space
    /// (1 BT.709, 2 BT.2020) und hdr_plus_flag, wie libbluray sie liest.
    public var dynamicRange: Int?
    public var colorSpace: Int?
    public var hdrPlus: Bool?
    /// Audio: audio_presentation_type (1 mono, 3 stereo, 6 mehrkanal …), sampling_frequency (1 = 48 kHz …)
    public var audioPresentation: Int?
    public var samplingFrequency: Int?

    /// sampling_frequency laut BD-ROM: 1 = 48 kHz, 4 = 96 kHz, 5 = 192 kHz, 12 = 192/48, 14 = 96/48 (Basis zuerst)
    public static func samplingRate(_ code: Int) -> Double? {
        switch code { case 1: 48_000; case 4, 14: 96_000; case 5, 12: 192_000; default: nil }
    }

    /// audio_presentation_type: 1 = mono, 3 = stereo, 6 = mehrkanal (Anzahl nicht angegeben, 5.1 angenommen),
    /// 12 = stereo + mehrkanal
    public static func channelCount(_ code: Int) -> Int? {
        switch code { case 1: 1; case 3: 2; case 6, 12: 6; default: nil }
    }
}

// MARK: - MPLS

public struct BlurayPlayItem: Sendable, Equatable {
    /// Clipname ohne Endung, z. B. "00001"
    public var clip: String
    public var codec: String
    /// 45 kHz
    public var inTime: Int
    public var outTime: Int
    public var connectionCondition: Int
    public var angles: Int
    public var streams: [BlurayStream]
    /// Clips der Winkel 2 bis `angles` (gleiche Zeiten wie `clip`, Server-Sitzung 29)
    public var winkelClips: [String] = []

    public var duration: Nanoseconds { Nanoseconds(outTime - inTime) * 200_000 / 9 }

    /// Clip des Winkels `winkel` (ab 1); ein PlayItem mit weniger Winkeln spielt seinen eigenen Clip.
    public func clip(winkel: Int) -> String {
        winkel >= 2 && winkel - 2 < winkelClips.count ? winkelClips[winkel - 2] : clip
    }
}

public struct BlurayMark: Sendable, Equatable {
    /// 1 = Kapitel (entry mark), 2 = link point
    public var type: Int
    public var playItem: Int
    /// 45 kHz
    public var time: Int
}

public struct BlurayPlaylist: Sendable, Equatable {
    public var name: String
    public var version: String
    public var items: [BlurayPlayItem]
    public var marks: [BlurayMark]

    public var duration: Nanoseconds { items.reduce(0) { $0 + $1.duration } }

    /// Spielzeit ohne Wiederholungen: je Clip die Vereinigung der Bereiche [IN, OUT). Gleich `duration`,
    /// wenn kein Stueck eines Clips zweimal vorkommt; bei Schleifen-Playlists (ein Clip 200-mal) viel kleiner.
    public var uniqueDuration: Nanoseconds {
        var bereiche: [String: [(Int, Int)]] = [:]
        for i in items where i.outTime > i.inTime { bereiche[i.clip, default: []].append((i.inTime, i.outTime)) }
        var ticks = 0
        for (_, liste) in bereiche {
            var ende = Int.min
            for (von, bis) in liste.sorted(by: { $0.0 < $1.0 }) {
                if bis <= ende { continue }
                ticks += bis - max(von, ende)
                ende = bis
            }
        }
        return Nanoseconds(ticks) * 200_000 / 9
    }

    /// Ton- und Untertitelspuren (STN) des PlayItems mit den meisten; ein Logo vorne zaehlt nicht.
    /// Hoechste Zahl der Winkel eines PlayItems (1 ohne Winkel).
    public var winkel: Int { items.map(\.angles).max().map { max($0, 1) } ?? 1 }

    public var trackCount: Int {
        items.map { $0.streams.filter { $0.kind == .audio || $0.kind == .pg || $0.kind == .text }.count }.max() ?? 0
    }

    /// Kapitel auf der Zeitachse der Playlist (Summe der Items davor + Abstand zum IN_time).
    public var chapters: [Chapter] {
        var offsets: [Nanoseconds] = []
        var sum: Nanoseconds = 0
        for i in items { offsets.append(sum); sum += i.duration }
        var out: [Chapter] = []
        for m in marks where m.type == 1 && m.playItem < items.count {
            let item = items[m.playItem]
            let start = offsets[m.playItem] + Nanoseconds(m.time - item.inTime) * 200_000 / 9
            let n = out.count + 1
            out.append(Chapter(uid: UInt64(n), start: max(0, start), title: "Kapitel \(n)"))
        }
        return out
    }

    public static func parse<D: Collection>(_ data: D, name: String = "") throws -> BlurayPlaylist where D.Element == UInt8 {
        let r = BEReader(b: data)
        let magic = try r.ascii(0, 4)
        guard magic == "MPLS" else { throw BlurayError.badMagic(magic) }
        let version = try r.ascii(4, 4)
        let playListStart = try r.u32(8)
        let markStart = try r.u32(12)

        var items: [BlurayPlayItem] = []
        let count = try r.u16(playListStart + 6)
        var p = playListStart + 10
        for _ in 0..<count {
            let len = try r.u16(p)
            let base = p + 2
            let clip = try r.ascii(base, 5)
            let codec = try r.ascii(base + 5, 4)
            let flags = try r.u16(base + 9)
            let multiAngle = flags & 0x10 != 0
            let connection = flags & 0x0F
            let inTime = try r.u32(base + 12)
            let outTime = try r.u32(base + 16)
            var q = base + 32
            var angles = 1
            var winkelClips: [String] = []
            if multiAngle {
                angles = try r.u8(q)
                // je weiterer Winkel 10 Bytes: Clipname (5), Codec (4), STC-ID (1)
                for w in 0..<max(angles - 1, 0) { winkelClips.append(try r.ascii(q + 2 + w * 10, 5)) }
                q += 2 + max(angles - 1, 0) * 10
            }
            let streams = try parseSTN(r, at: q)
            items.append(BlurayPlayItem(clip: clip, codec: codec, inTime: inTime, outTime: outTime,
                                        connectionCondition: connection, angles: angles, streams: streams, winkelClips: winkelClips))
            p = base + len
        }

        var marks: [BlurayMark] = []
        if markStart > 0, markStart + 6 <= r.b.count {
            let n = try r.u16(markStart + 4)
            for k in 0..<n {
                let m = markStart + 6 + k * 14
                marks.append(BlurayMark(type: try r.u8(m + 1), playItem: try r.u16(m + 2), time: try r.u32(m + 4)))
            }
        }
        return BlurayPlaylist(name: name, version: version, items: items, marks: marks)
    }

    /// STN_table: Video, Audio, PG (+ PiP-PG), IG. Sekundaerstroeme werden nicht gelesen.
    static func parseSTN(_ r: BEReader, at s: Int) throws -> [BlurayStream] {
        let len = try r.u16(s)
        guard len >= 14 else { return [] }
        let nVideo = try r.u8(s + 4), nAudio = try r.u8(s + 5), nPG = try r.u8(s + 6), nIG = try r.u8(s + 7)
        let nPiPPG = try r.u8(s + 10)
        var out: [BlurayStream] = []
        var p = s + 16
        let end = s + 2 + len
        func entry(_ kind: BlurayStream.Kind) throws {
            let elen = try r.u8(p)
            let type = try r.u8(p + 1)
            let pid: Int = switch type {
            case 1: try r.u16(p + 2)
            case 2: try r.u16(p + 4)
            default: try r.u16(p + 3)
            }
            p += 1 + elen
            let alen = try r.u8(p)
            let coding = UInt8(try r.u8(p + 1))
            var st = BlurayStream(kind: kind, pid: UInt16(pid), codingType: coding)
            switch coding {
            case 0x01, 0x02, 0x1B, 0x24, 0xEA:
                let f = try r.u8(p + 2)
                st.videoFormat = f >> 4; st.frameRate = f & 0x0F
                if coding == 0x24, alen >= 4 {
                    let h = try r.u8(p + 3), g = try r.u8(p + 4)
                    st.dynamicRange = h >> 4; st.colorSpace = h & 0x0F; st.hdrPlus = g & 0x40 != 0
                }
            case 0x80...0x86, 0xA1, 0xA2:
                let f = try r.u8(p + 2)
                st.audioPresentation = f >> 4; st.samplingFrequency = f & 0x0F
                st.language = try r.ascii(p + 3, 3)
            case 0x90, 0x91:
                st.language = try r.ascii(p + 2, 3)
            case 0x92:
                st.language = try r.ascii(p + 3, 3)
                st.kind = .text
            default: break
            }
            p += 1 + alen
            out.append(st)
        }
        for _ in 0..<nVideo where p < end { try entry(.video) }
        for _ in 0..<nAudio where p < end { try entry(.audio) }
        for _ in 0..<(nPG + nPiPPG) where p < end { try entry(.pg) }
        for _ in 0..<nIG where p < end { try entry(.ig) }
        return out
    }
}

// MARK: - CLPI

public struct BlurayClipInfo: Sendable, Equatable {
    public struct EntryPoint: Sendable, Equatable {
        /// 90 kHz, 33 Bit
        public var pts: Int64
        /// Source Packet Number: Byte-Offset = SPN × 192
        public var spn: Int64
    }
    public var streams: [BlurayStream]
    public var entryPoints: [UInt16: [EntryPoint]]
    public var sourcePacketCount: Int
    /// 45 kHz, aus der SequenceInfo (erste STC-Sequenz)
    public var presentationStart: Int?
    public var presentationEnd: Int?

    public static func parse<D: Collection>(_ data: D) throws -> BlurayClipInfo where D.Element == UInt8 {
        let r = BEReader(b: data)
        let magic = try r.ascii(0, 4)
        guard magic == "HDMV" else { throw BlurayError.badMagic(magic) }
        let seqStart = try r.u32(8), progStart = try r.u32(12), cpiStart = try r.u32(16)
        let packets = try r.u32(40 + 4 + 2 + 2 + 4 + 4) // ClipInfo: length, reserved, type, app, reserved/flag, rate, count

        var presentationStart: Int?, presentationEnd: Int?
        if seqStart > 0, try r.u8(seqStart + 5) > 0 {
            // erste ATC-Sequenz: SPN_ATC_start(4), number_of_STC_sequences(1), offset_STC_id(1), dann STC-Eintraege
            let atc = seqStart + 6
            if try r.u8(atc + 4) > 0 {
                let stc = atc + 6
                presentationStart = try r.u32(stc + 6)
                presentationEnd = try r.u32(stc + 10)
            }
        }

        var streams: [BlurayStream] = []
        if progStart > 0 {
            let programs = try r.u8(progStart + 5)
            var p = progStart + 6
            for _ in 0..<programs {
                let n = try r.u8(p + 6)
                p += 8
                for _ in 0..<n {
                    let pid = UInt16(try r.u16(p))
                    let len = try r.u8(p + 2)
                    let coding = UInt8(try r.u8(p + 3))
                    var kind: BlurayStream.Kind = .video
                    var lang: String?
                    switch coding {
                    case 0x80...0x86, 0xA1, 0xA2: kind = .audio; lang = try? r.ascii(p + 5, 3)
                    case 0x90: kind = .pg; lang = try? r.ascii(p + 4, 3)
                    case 0x91: kind = .ig; lang = try? r.ascii(p + 4, 3)
                    case 0x92: kind = .text; lang = try? r.ascii(p + 5, 3)
                    default: break
                    }
                    var st = BlurayStream(kind: kind, pid: pid, codingType: coding, language: lang)
                    if [0x01, 0x02, 0x1B, 0x24, 0xEA].contains(coding), len >= 3 {
                        let f = try r.u8(p + 4)
                        st.videoFormat = f >> 4; st.frameRate = f & 0x0F
                        st.aspectRatio = try r.u8(p + 5) >> 4
                    }
                    streams.append(st)
                    p += 3 + len
                }
            }
        }

        var eps: [UInt16: [EntryPoint]] = [:]
        if cpiStart > 0, try r.u32(cpiStart) > 0, try r.u16(cpiStart + 4) & 0x0F == 1 {
            let map = cpiStart + 6
            let n = try r.u8(map + 1)
            for k in 0..<n {
                let e = map + 2 + k * 12
                let pid = UInt16(try r.u16(e))
                let bits = UInt64(try r.u16(e + 2)) << 32 | UInt64(try r.u32(e + 4))  // 48 Bit
                let coarseCount = Int((bits >> 18) & 0xFFFF)
                let fineCount = Int(bits & 0x3FFFF)
                let one = map + (try r.u32(e + 8))
                let fineStart = one + (try r.u32(one))
                var coarse: [(fineID: Int, pts: Int64, spn: Int64)] = []
                for c in 0..<coarseCount {
                    let o = one + 4 + c * 8
                    let w = try r.u32(o)
                    coarse.append((w >> 14, Int64(w & 0x3FFF), Int64(try r.u32(o + 4))))
                }
                var list: [EntryPoint] = []
                list.reserveCapacity(fineCount)
                var ci = 0
                for f in 0..<fineCount {
                    while ci + 1 < coarse.count, coarse[ci + 1].fineID <= f { ci += 1 }
                    guard !coarse.isEmpty else { break }
                    let w = try r.u32(fineStart + f * 4)
                    let ptsFine = Int64((w >> 17) & 0x7FF)
                    let spnFine = Int64(w & 0x1FFFF)
                    let pts = ((coarse[ci].pts & ~1) << 19) + (ptsFine << 9)
                    let spn = (coarse[ci].spn & ~0x1FFFF) + spnFine
                    list.append(EntryPoint(pts: pts, spn: spn))
                }
                eps[pid] = list
            }
        }
        return BlurayClipInfo(streams: streams, entryPoints: eps, sourcePacketCount: packets,
                              presentationStart: presentationStart, presentationEnd: presentationEnd)
    }
}
