/// Fragmented MP4 (ISO/IEC 14496-12) for HLS: init segment (`ftyp` + `moov` with `mvex`) and per
/// media segment one `moof` + `mdat`. One track per file (demuxed), as Apple recommends for multiple
/// audio languages.
enum FMP4 {
    struct MediaTrack: Sendable {
        enum Kind: Sendable { case video(width: Int, height: Int), audio(sampleRate: Int, channels: Int) }
        var kind: Kind
        /// Time base of the track (video 90000, audio the sample rate).
        var timeBase: UInt32
        /// Finished sample entry (`avc1`, `hvc1`, `ac-3`, `ec-3`, `mp4a`).
        var item: [UInt8]
        var language: String
    }

    struct Probe: Sendable {
        var data: [UInt8]
        var duration: UInt32
        /// Presentation minus decoding, in the time base.
        var offset: Int32
        var key: Bool
    }

    // MARK: Building blocks

    static func box(_ type: String, _ content: [UInt8]) -> [UInt8] {
        u32(UInt32(8 + content.count)) + Array(type.utf8) + content
    }

    static func fullBox(_ type: String, version: UInt8, flags: UInt32, _ content: [UInt8]) -> [UInt8] {
        box(type, [version, UInt8(flags >> 16 & 0xFF), UInt8(flags >> 8 & 0xFF), UInt8(flags & 0xFF)] + content)
    }

    static func u16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u64(_ v: UInt64) -> [UInt8] { u32(UInt32(v >> 32)) + u32(UInt32(v & 0xFFFF_FFFF)) }
    static let identityMatrix: [UInt8] = [0x00010000, 0, 0, 0, 0x00010000, 0, 0, 0, 0x40000000].flatMap { u32(UInt32($0)) }

    /// ISO 639-2/T in three letters, packed (mdhd).
    static func languageCode(_ s: String) -> [UInt8] {
        let c = Array((s.count == 3 ? s : "und").lowercased().utf8)  // language-check: german-data
        guard c.count == 3, c.allSatisfy({ (0x61...0x7A).contains($0) }) else { return u16(0x55C4) }   // "und"  // language-check: german-data
        let v = (UInt16(c[0] - 0x60) << 10) | (UInt16(c[1] - 0x60) << 5) | UInt16(c[2] - 0x60)
        return u16(v)
    }

    // MARK: Sample-Entries

    static func videoItem(_ type: String, width: Int, height: Int, configuration: [UInt8]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 6) + u16(1)                 // reserved, data_reference_index
        b += [UInt8](repeating: 0, count: 16)                             // pre_defined, reserved
        b += u16(UInt16(clamping: width)) + u16(UInt16(clamping: height))
        b += u32(0x00480000) + u32(0x00480000) + u32(0) + u16(1)          // 72 dpi, reserved, frame_count
        b += [UInt8](repeating: 0, count: 32)                             // compressorname
        b += u16(0x0018) + u16(0xFFFF)                                    // depth, pre_defined
        return box(type, b + configuration)
    }

    static func audioItem(_ type: String, channels: Int, sampleRate: Int, configuration: [UInt8]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 6) + u16(1)
        b += [UInt8](repeating: 0, count: 8)
        b += u16(UInt16(clamping: min(channels, 2))) + u16(16) + u16(0) + u16(0)     // ISO: channelcount 2
        b += u32(UInt32(UInt16(clamping: sampleRate)) << 16)
        return box(type, b + configuration)
    }

    /// `esds` for AAC with AudioSpecificConfig.
    static func esds(_ asc: [UInt8], bitrate: UInt32) -> [UInt8] {
        func descriptor(_ day: UInt8, _ content: [UInt8]) -> [UInt8] {
            [day, 0x80, 0x80, 0x80, UInt8(content.count)] + content
        }
        let dsi = descriptor(0x05, asc)
        let dcd = descriptor(0x04, [0x40, 0x15, 0, 0, 0] + u32(bitrate) + u32(bitrate) + dsi)
        let sl = descriptor(0x06, [0x02])
        return fullBox("esds", version: 0, flags: 0, descriptor(0x03, u16(1) + [0] + dcd + sl))
    }

    // MARK: Init segment

    static func initSegment(_ s: MediaTrack, trackId: UInt32 = 1) -> [UInt8] {
        let ftyp = box("ftyp", Array("iso6".utf8) + u32(0) + Array("iso6mp41cmfc".utf8))
        let mvhd = fullBox("mvhd", version: 0, flags: 0, u32(0) + u32(0) + u32(1000) + u32(0) + u32(0x00010000) + u16(0x0100)
                           + [UInt8](repeating: 0, count: 10) + identityMatrix + [UInt8](repeating: 0, count: 24) + u32(trackId + 1))
        let isVideo: Bool
        let width: Int, height: Int
        switch s.kind {
        case let .video(b, h): (isVideo, width, height) = (true, b, h)
        case .audio: (isVideo, width, height) = (false, 0, 0)
        }
        let tkhd = fullBox("tkhd", version: 0, flags: 3, u32(0) + u32(0) + u32(trackId) + u32(0) + u32(0) + [UInt8](repeating: 0, count: 8)
                           + u16(0) + u16(0) + u16(isVideo ? 0 : 0x0100) + u16(0) + identityMatrix
                           + u32(UInt32(UInt16(clamping: width)) << 16) + u32(UInt32(UInt16(clamping: height)) << 16))
        let mdhd = fullBox("mdhd", version: 0, flags: 0, u32(0) + u32(0) + u32(s.timeBase) + u32(0) + languageCode(s.language) + u16(0))
        let hdlr = fullBox("hdlr", version: 0, flags: 0, u32(0) + Array((isVideo ? "vide" : "soun").utf8) + [UInt8](repeating: 0, count: 12)
                           + Array((isVideo ? "Video" : "Audio").utf8) + [0])
        let header = isVideo ? fullBox("vmhd", version: 0, flags: 1, [UInt8](repeating: 0, count: 8))
                            : fullBox("smhd", version: 0, flags: 0, [UInt8](repeating: 0, count: 4))
        let dinf = box("dinf", fullBox("dref", version: 0, flags: 0, u32(1) + fullBox("url ", version: 0, flags: 1, [])))
        let stbl = box("stbl", fullBox("stsd", version: 0, flags: 0, u32(1) + s.item)
                       + fullBox("stts", version: 0, flags: 0, u32(0)) + fullBox("stsc", version: 0, flags: 0, u32(0))
                       + fullBox("stsz", version: 0, flags: 0, u32(0) + u32(0)) + fullBox("stco", version: 0, flags: 0, u32(0)))
        let trak = box("trak", tkhd + box("mdia", mdhd + hdlr + box("minf", header + dinf + stbl)))
        let mvex = box("mvex", fullBox("trex", version: 0, flags: 0, u32(trackId) + u32(1) + u32(0) + u32(0) + u32(0)))
        return ftyp + box("moov", mvhd + trak + mvex)
    }

    // MARK: Media segment

    /// What `trun` needs per sample, without the data (HLS/HLS+Piecewise.swift).
    struct SampleHeader: Sendable, Equatable {
        var duration: UInt32
        var size: Int
        var offset: Int32
        var key: Bool
    }

    /// `moof` + `mdat` with all samples from decode time `beginning`.
    static func segment(number: UInt32, trackId: UInt32 = 1, beginning: UInt64, samples: [Probe]) -> [UInt8] {
        let headers = samples.map { SampleHeader(duration: $0.duration, size: $0.data.count, offset: $0.offset, key: $0.key) }
        var off = segmentHeader(number: number, trackId: trackId, beginning: beginning, samples: headers)
        off.reserveCapacity(off.count + headers.reduce(0) { $0 + $1.size })
        for p in samples { off += p.data }
        return off
    }

    /// `moof` and the header of `mdat`; the sample data follows in the same order.
    static func segmentHeader(number: UInt32, trackId: UInt32 = 1, beginning: UInt64, samples: [SampleHeader]) -> [UInt8] {
        let mfhd = fullBox("mfhd", version: 0, flags: 0, u32(number))
        let tfhd = fullBox("tfhd", version: 0, flags: 0x020000, u32(trackId))     // default-base-is-moof
        let tfdt = fullBox("tfdt", version: 1, flags: 0, u64(beginning))
        // trun v1: data offset, duration, size, flags, offset (signed) per sample
        func trun(_ offset: UInt32) -> [UInt8] {
            var t = u32(UInt32(samples.count)) + u32(offset)
            for p in samples {
                t += u32(p.duration) + u32(UInt32(p.size))
                t += u32(p.key ? 0x0200_0000 : 0x0101_0000)
                t += u32(UInt32(bitPattern: p.offset))
            }
            return fullBox("trun", version: 1, flags: 0x000F01, t)
        }
        let withoutOffset = box("moof", mfhd + box("traf", tfhd + tfdt + trun(0)))
        let moof = box("moof", mfhd + box("traf", tfhd + tfdt + trun(UInt32(withoutOffset.count + 8))))
        let payload = samples.reduce(0) { $0 + $1.size }
        return moof + u32(UInt32(8 + payload)) + Array("mdat".utf8)
    }
}
