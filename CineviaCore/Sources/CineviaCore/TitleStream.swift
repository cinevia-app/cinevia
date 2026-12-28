/// The stream of a title in a disc image as one continuous file: for Blu-ray the clips of the
/// PlayItems of a playlist in sequence (each from IN to OUT, boundaries from the CLPI's EP map), for
/// DVD the cells of a title's program chain in the VOBs of the title set. The result is a
/// map of sections in the image (like `DiscImageItem.sections`) that a server can serve via Range
/// without repackaging anything.
///
/// Angles (server session 28): always the first. Blu-ray: the PlayItem's own clip (the other
/// angles are separate clips). DVD: only the first cell of an angle block; its bytes are
/// interleaved (ILVU) with those of the other angles, the chain of ILVUs is in the DSI of the
/// NAV packs (SML_PBI: end of this ILVU, start of the next one of the same angle). Likewise interleaved
/// cells without angles (seamless branching).
public struct TitleStream: Sendable, Equatable {
    public enum Kind: String, Sendable { case m2ts, mpegPs = "mpeg_ps" }

    /// A piece of the stream: a PlayItem or a cell.
    public struct Part: Sendable, Equatable {
        /// Position in the assembled stream.
        public var from: UInt64
        public var length: UInt64
        /// Blu-ray: clip, IN and OUT (45 kHz); DVD: empty and 0.
        public var clip: String
        public var inTime: Int
        public var outTime: Int
        /// Position in the clip or title set (byte) where the piece starts.
        public var inClip: UInt64
        /// The ranges in the clip or title set (bytes), in stream order; for interleaved DVD cells
        /// one per ILVU, otherwise `inClip..<inClip+length`.
        public var ranges: [Range<UInt64>]
        /// Seconds: OUT minus IN, or the cell's playback time.
        public var duration: Double

        public init(from: UInt64, length: UInt64, clip: String, inTime: Int, outTime: Int, inClip: UInt64, ranges: [Range<UInt64>]? = nil, duration: Double? = nil) {
            self.duration = duration ?? Double(max(0, outTime - inTime)) / 45_000
            self.from = from; self.length = length; self.clip = clip; self.inTime = inTime; self.outTime = outTime
            self.inClip = inClip
            self.ranges = ranges ?? [inClip..<inClip + length]
        }

        /// Byte `b` of the clip or title set in the assembled stream; nil if it does not belong to the part.
        public func situation(_ b: UInt64) -> UInt64? {
            var p = from
            for r in ranges {
                if r.contains(b) { return p + (b - r.lowerBound) }
                p += UInt64(r.count)
            }
            return nil
        }
    }

    public var kind: Kind
    public var sections: [Segment]
    public var parts: [Part]
    public var size: UInt64 { sections.reduce(0) { $0 + $1.length } }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case unknown(String), notPossible(Reason)
        public var description: String {
            switch self {
            case let .unknown(w): "\(w) does not exist"
            case let .notPossible(g): "no title stream: \(g.text)"
            }
        }
    }

    /// Why there is no title stream; `rawValue` is stable (message code `title_stream_<rawValue>`).
    public enum Reason: String, Sendable, CaseIterable {
        case playlistEmpty = "playlist_empty", angle, nested, withoutCells = "without_cells"
        public var text: String {
            switch self {
            case .playlistEmpty: "playlist without PlayItems"
            case .angle: "playlist with angles"
            case .nested: "interleaved cells (angles or seamless branching)"
            case .withoutCells: "title without cells"
            }
        }
    }

    // MARK: Blu-ray

    /// Byte range of a PlayItem in the clip: from the last entry point (EP) of the video track up to IN, until
    /// just before the first entry point from OUT; without an EP map the whole clip. If it is the first entry point, from byte 0
    /// (PAT and PMT come before it).
    public static func range(_ i: BlurayPlayItem, _ c: BlurayClipInfo?, clipSize: UInt64) -> Range<UInt64> {
        guard let c, let video = c.streams.first(where: { $0.kind == .video })?.pid ?? c.entryPoints.keys.min(),
              let eps = c.entryPoints[video], !eps.isEmpty else { return 0..<clipSize }
        let one = Int64(i.inTime) * 2, off = Int64(i.outTime) * 2
        let earliest = eps.lastIndex { $0.pts <= one } ?? 0
        let start = earliest == 0 ? 0 : eps[earliest].spn
        let end = eps.first { $0.pts >= off }.map { $0.spn * 192 }.map(UInt64.init) ?? clipSize
        let from = min(UInt64(start) * 192, clipSize)
        return from..<max(from, min(end, clipSize))
    }

    /// `angle` from 1: `clip` is angle 1, the other angles are separate clips with the same times;
    /// PlayItems with fewer angles play their own clip.
    public static func bluray(_ files: DiscImageFiles, _ disc: BlurayDisc, playlist: BlurayPlaylist, angle: Int = 1) async throws -> TitleStream {
        guard !playlist.items.isEmpty else { throw Problem.notPossible(.playlistEmpty) }
        var sections: [Segment] = [], parts: [Part] = []
        var pos: UInt64 = 0
        for i in playlist.items {
            let clip = i.clip(angle: angle)
            let path = disc.path("STREAM/\(clip).m2ts")
            guard let e = files.item(path) else { throw Problem.unknown(path) }
            let c = try await disc.clipInfo(clip)
            let b = range(i, c, clipSize: e.size)
            sections += Self.part(e.sections, b)
            parts.append(Part(from: pos, length: UInt64(b.count), clip: clip, inTime: i.inTime, outTime: i.outTime, inClip: b.lowerBound))
            pos += UInt64(b.count)
        }
        return TitleStream(kind: .m2ts, sections: summarize(sections), parts: parts)
    }

    // MARK: DVD

    /// The cells of the title's first program chain in `VTS_nn_1.VOB` through `_9`; from an angle block the
    /// cell of angle `angle` (from 1; the k-th cell of the block).
    public static func dvd(_ files: DiscImageFiles, _ disc: DVDDisc, title: DVDTitle, angle: Int = 1) async throws -> TitleStream {
        guard let record = disc.titleRecords[title.titleRecord], let chain = title.chains.first.flatMap({ record.chains[$0] }) else {
            throw Problem.unknown("program chain of \(title.name)")
        }
        // The VOBs of the title set in sequence; sector 0 is the start of VTS_nn_1.VOB
        let nn = title.titleRecord < 10 ? "0\(title.titleRecord)" : "\(title.titleRecord)"
        var vobs: [Segment] = []
        for k in 1...9 {
            guard let e = ["VIDEO_TS/", ""].lazy.compactMap({ files.item("\($0)VTS_\(nn)_\(k).VOB") }).first else { break }
            vobs += e.sections
        }
        guard !vobs.isEmpty else { throw Problem.unknown("VTS_\(nn)_1.VOB") }
        let total = vobs.reduce(0) { $0 + $1.length }
        let titleRecord = files.filesystem.file(DiscImageItem(name: "VTS_\(nn)", isDirectory: false, size: total, sections: vobs))
        var sections: [Segment] = [], parts: [Part] = []
        var pos: UInt64 = 0
        for z in Self.cells(chain.cells, angle: angle) {
            let from = UInt64(z.firstSector) * 2048, to = min(total, (UInt64(z.lastSector) + 1) * 2048)
            guard to > from else { continue }
            let ranges = z.nested ? try await ilvus(titleRecord, from: from, to: to) : [from..<to]
            let length = ranges.reduce(UInt64(0)) { $0 + UInt64($1.count) }
            for b in ranges { sections += Self.part(vobs, b) }
            parts.append(Part(from: pos, length: length, clip: "", inTime: 0, outTime: 0, inClip: from, ranges: ranges, duration: z.duration))
            pos += length
        }
        guard !parts.isEmpty else { throw Problem.notPossible(.withoutCells) }
        return TitleStream(kind: .mpegPs, sections: summarize(sections), parts: parts)
    }

    /// The cells of an angle (from 1): all outside angle blocks, the k-th from a block.
    public static func cells(_ cells: [DVDCell], angle: Int) -> [DVDCell] {
        var inBlock = 0
        return cells.filter { z in
            guard z.angleBlock else { return true }
            inBlock = z.block == .first ? 1 : inBlock + 1
            return inBlock == angle
        }
    }

    /// The ILVUs of an angle in `from..<to` (bytes of the title set), in playback order. For each ILVU
    /// the core reads the NAV pack at its start: DSI (PES 0xBF, substream 1), containing SML_PBI from byte 32
    /// with category (bit 14: ILVU, bit 12: end of unit), ILVU_EA (last sector of the ILVU) and
    /// NXT_ILVU_SA (next ILVU of the same angle, 0x7FFFFFFF at the end), both relative to the NAV pack.
    /// If NXT_ILVU_SA is only in the last VOBU of the ILVU, it gets there via VOBU_EA.
    static func ilvus(_ l: any RangeReader, from: UInt64, to: UInt64) async throws -> [Range<UInt64>] {
        struct DSI { var vobuEnd: UInt64; var category: Int; var ilvuEnd: UInt64; var next: UInt32 }
        func dsi(_ sector: UInt64) async throws -> DSI {
            let a = sector * 2048
            guard a + 2048 <= to else { throw Problem.notPossible(.nested) }
            let d = try await l.readInto(a..<a + 2048)
            // Pack header, then PES packets up to the DSI (0xBF with substream 1)
            guard d.count == 2048, d[0] == 0, d[1] == 0, d[2] == 1, d[3] == 0xBA else { throw Problem.notPossible(.nested) }
            var i = 14 + Int(d[13] & 7)
            while i + 7 <= d.count, d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 {
                let n = Int(d[i + 4]) << 8 | Int(d[i + 5])
                if d[i + 3] == 0xBF, d[i + 6] == 1, i + 7 + 46 <= d.count {
                    let o = i + 7
                    func be32(_ k: Int) -> UInt32 { UInt32(d[o + k]) << 24 | UInt32(d[o + k + 1]) << 16 | UInt32(d[o + k + 2]) << 8 | UInt32(d[o + k + 3]) }
                    return DSI(vobuEnd: UInt64(be32(8)), category: Int(d[o + 32]) << 8 | Int(d[o + 33]),
                               ilvuEnd: UInt64(be32(34)), next: be32(38))
                }
                i += 6 + n
            }
            throw Problem.notPossible(.nested)
        }
        // truncated VOB: only whole sectors (to / 2048 - 1 would otherwise go below zero, fuzz finding)
        guard to / 2048 > from / 2048 else { throw Problem.notPossible(.nested) }
        let earliest = from / 2048, last = to / 2048 - 1
        var r: [Range<UInt64>] = []
        var s = earliest
        var readings = 0
        while s <= last {
            let d = try await dsi(s)
            readings += 1
            guard d.category & 0x4000 != 0, d.ilvuEnd > 0, s + d.ilvuEnd <= last else { throw Problem.notPossible(.nested) }
            let end = s + d.ilvuEnd
            r.append(s * 2048..<(end + 1) * 2048)
            // NXT_ILVU_SA from this VOBU or, if empty, from the last one of the ILVU
            var next = d.next, v = s, k = d
            while next == 0, k.category & 0x1000 == 0, v + k.vobuEnd < end, readings < 1_000_000 {
                v += k.vobuEnd + 1
                k = try await dsi(v)
                readings += 1
                next = k.next
            }
            guard next != 0, next != 0x7FFF_FFFF else { break }
            let n = v + UInt64(next & 0x3FFF_FFFF)
            guard n > end, n <= last else { break }
            s = n
        }
        guard !r.isEmpty else { throw Problem.notPossible(.nested) }
        return r
    }

    // MARK: Maps

    /// The part `range` of a file whose bytes are in `map`.
    public static func part(_ map: [Segment], _ range: Range<UInt64>) -> [Segment] {
        var r: [Segment] = []
        var p: UInt64 = 0
        for a in map {
            let end = p + a.length
            if end > range.lowerBound, p < range.upperBound {
                let from = max(p, range.lowerBound), to = min(end, range.upperBound)
                r.append(Segment(position: a.position.map { $0 + (from - p) }, length: to - from))
            }
            p = end
            if p >= range.upperBound { break }
        }
        return r
    }

    /// Merge adjacent sections.
    static func summarize(_ a: [Segment]) -> [Segment] {
        var r: [Segment] = []
        for x in a where x.length > 0 {
            if let l = r.last, let lp = l.position, let xp = x.position, lp + l.length == xp {
                r[r.count - 1].length += x.length
            } else if let l = r.last, l.position == nil, x.position == nil {
                r[r.count - 1].length += x.length
            } else {
                r.append(x)
            }
        }
        return r
    }

    /// Reader over the assembled stream (for remux and tests).
    public func reader(_ discImage: any RangeReader) -> any RangeReader {
        FileInDiscImage(reader: discImage, item: DiscImageItem(name: "title", isDirectory: false, size: size, sections: sections))
    }
}

extension DiscImageFiles {
    /// Entry of a file (case-insensitive), nil if it does not exist.
    public func item(_ path: String) -> DiscImageItem? { files[Self.key(path)] }
}
