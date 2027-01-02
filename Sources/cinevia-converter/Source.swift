#if os(macOS)
import AVFoundation
import CoreMedia
import Foundation

/// An input for the converter: compressed video packets as CMSampleBuffer in file order,
/// plus the audio tracks MP4 can carry. Two readers: Matroska (own reader) and MP4/MOV (AVAssetReader).
enum Packet {
    case video(CMSampleBuffer)
    case audio(Int, CMSampleBuffer)   // index into `audioTracks`
}

struct AudioTrack {
    var format: CMAudioFormatDescription
    var codecShort: String
    var language: String?
    var channels: Int
    /// Configuration box for MP4 (dac3, dec3) that AVAssetWriter does not write itself
    var box: (String, Data)?
}

struct Videoinfo {
    var format: CMVideoFormatDescription
    var width: Int, height: Int
    var frameRate: Double          // nominal, 0 if unknown
    var bitDepth: Int             // 8 or 10
    var hdr: HDRMetadata
    var codecShort: String
}

protocol Source: AnyObject {
    var video: Videoinfo { get }
    var audioTracks: [AudioTrack] { get }
    /// Audio tracks that are not carried over (codec, reason)
    var skipped: [String] { get }
    var durationSeconds: Double? { get }
    var sizeBytes: Int { get }
    /// Next packet in file order, nil at the end. Blocks no longer than the read itself.
    func nextPacket() throws -> Packet?
}

enum SourceError: Error, CustomStringConvertible {
    case noVideoTrack
    case codecNotSupported(String)
    case formatDescription(OSStatus)
    case av(String)
    var description: String {
        switch self {
        case .noVideoTrack: return "No video track"
        case .codecNotSupported(let c): return "Video codec not supported: \(c)"
        case .formatDescription(let s): return "Format description failed (\(s))"
        case .av(let s): return s
        }
    }
}

func openSource(_ path: String) async throws -> Source {
    if let m = try? MatroskaFile(path: path) { return try MatroskaSource(m, size: m.data.count) }
    return try await AVSource(path: path)
}

// MARK: - Matroska

final class MatroskaSource: Source {
    let video: Videoinfo
    let audioTracks: [AudioTrack]
    let skipped: [String]
    let durationSeconds: Double?
    let sizeBytes: Int
    private let file: MatroskaFile
    private let videoTrack: UInt64
    private let audioIndex: [UInt64: Int]
    private var buffer: [Packet] = []
    private var iterator: IndexingIterator<[MatroskaFile.Packet]>?

    init(_ m: MatroskaFile, size: Int) throws {
        file = m
        sizeBytes = size
        durationSeconds = m.durationSeconds
        guard let v = m.tracks.first(where: { $0.isVideo }) else { throw SourceError.noVideoTrack }
        videoTrack = v.number
        let hdr = HDRMetadata(matroska: v.color)
        let codec: CMVideoCodecType
        let atom: String
        switch v.codecId {
        case "V_MPEGH/ISO/HEVC": codec = kCMVideoCodecType_HEVC; atom = "hvcC"
        case "V_MPEG4/ISO/AVC": codec = kCMVideoCodecType_H264; atom = "avcC"
        default: throw SourceError.codecNotSupported(v.codecId)
        }
        guard let cp = v.codecPrivate else { throw SourceError.codecNotSupported("\(v.codecId) without CodecPrivate") }
        // Bit depth from hvcC (byte 17: bitDepthLumaMinus8 in the lower 3 bits) or from Matroska Colour
        var bitDepth = v.color?.bitsPerChannel ?? 8
        if atom == "hvcC", cp.count > 17 { bitDepth = Int(cp[cp.startIndex + 17] & 0x07) + 8 }
        var ext: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [atom: cp] as CFDictionary,
            kCMFormatDescriptionExtension_FullRangeVideo: hdr.fullRange,
        ]
        for (k, w) in ColorSpace.formatExtensions(hdr) { ext[k] = w }
        var fd: CMVideoFormatDescription?
        let st = CMVideoFormatDescriptionCreate(allocator: nil, codecType: codec, width: Int32(v.width), height: Int32(v.height),
                                                extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        guard st == noErr, let fd else { throw SourceError.formatDescription(st) }
        let rate = v.standardDurationNs.map { $0 > 0 ? 1e9 / Double($0) : 0 } ?? 0
        video = Videoinfo(format: fd, width: v.width, height: v.height, frameRate: rate, bitDepth: bitDepth, hdr: hdr, codecShort: v.codecShort)

        // First packets of the audio tracks for the configuration boxes (dac3, dec3)
        var first: [UInt64: Data] = [:]
        let searched = Set(m.tracks.filter { $0.isAudio }.map(\.number))
        try m.packets { p in
            if searched.contains(p.track), first[p.track] == nil { first[p.track] = p.data }
            return first.count < searched.count
        }
        var tracks: [AudioTrack] = [], index: [UInt64: Int] = [:], method: [String] = []
        for s in m.tracks where s.isAudio {
            let identifier = "Track \(s.number) \(s.codecShort)" + (s.language.map { " (\($0))" } ?? "")
            guard let (fd, box) = Self.audioFormat(s, firstPacket: first[s.number]) else {
                method.append("\(identifier): not supported in MP4, not copied (job convert_audio, docs/converter.md)")
                continue
            }
            if box == nil, s.codecShort == "ac3" || s.codecShort == "eac3" {
                method.append("\(identifier): no configuration box derivable (first packet: \(first[s.number].map { $0.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "missing"))")
            }
            index[s.number] = tracks.count
            tracks.append(AudioTrack(format: fd, codecShort: s.codecShort, language: s.language, channels: s.channels, box: box))
        }
        audioTracks = tracks
        audioIndex = index
        skipped = method
    }

    static func audioFormat(_ s: MatroskaFile.MediaTrack, firstPacket: Data?) -> (CMAudioFormatDescription, (String, Data)?)? {
        let id: AudioFormatID
        let perPacket: UInt32
        let cookie: Data
        var box: (String, Data)?
        switch s.codecId {
        case "A_AC3": id = kAudioFormatAC3; perPacket = 1536; cookie = Data(); box = firstPacket.flatMap(AudioHeader.dac3).map { ("dac3", $0) }
        case "A_EAC3": id = kAudioFormatEnhancedAC3; perPacket = 1536; cookie = Data(); box = firstPacket.flatMap(AudioHeader.dec3).map { ("dec3", $0) }
        case let c where c.hasPrefix("A_AAC"):
            id = kAudioFormatMPEG4AAC; perPacket = 1024
            cookie = s.codecPrivate.map { AudioHeader.itDescriptor(audioSpecificConfig: $0, channels: s.channels) } ?? Data()
        default: return nil
        }
        var asbd = AudioStreamBasicDescription(mSampleRate: s.sampleRate, mFormatID: id, mFormatFlags: 0, mBytesPerPacket: 0,
                                               mFramesPerPacket: perPacket, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(s.channels),
                                               mBitsPerChannel: 0, mReserved: 0)
        var layout = AudioChannelLayout()
        switch s.channels {
        case 1: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        case 2: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        case 6: layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_A
        case 8: layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_7_1_A
        default: layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(s.channels)
        }
        var fd: CMAudioFormatDescription?
        let st = cookie.withUnsafeBytes { c -> OSStatus in
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
                                           magicCookieSize: cookie.count, magicCookie: cookie.isEmpty ? nil : c.baseAddress,
                                           extensions: nil, formatDescriptionOut: &fd)
        }
        guard st == noErr, let fd else { return nil }
        return (fd, box)
    }

    func nextPacket() throws -> Packet? {
        if buffer.isEmpty { try fillBuffer() }
        return buffer.isEmpty ? nil : buffer.removeFirst()
    }

    private var position: (cluster: Int, done: Bool) = (0, false)
    private var all: [MatroskaFile.Packet]?
    private var next = 0

    /// The Matroska reader works with a callback; for the spike the packet headers are collected once
    /// (the data stays as views into the memory-mapped file, nothing is copied).
    private func fillBuffer() throws {
        if all == nil {
            var list: [MatroskaFile.Packet] = []
            try file.packets { p in
                guard !p.data.isEmpty else { return true }   // CoreMedia takes no empty buffer
                if p.track == self.videoTrack || self.audioIndex[p.track] != nil { list.append(p) }
                return true
            }
            all = list
        }
        guard let all, next < all.count else { return }
        let end = min(all.count, next + 64)
        for p in all[next..<end] {
            if p.track == videoTrack {
                buffer.append(.video(try sampleBuffer(p, format: video.format, durationNs: file.tracks.first { $0.number == videoTrack }?.standardDurationNs)))
            } else if let i = audioIndex[p.track] {
                buffer.append(.audio(i, try audioSampleBuffer(p, track: audioTracks[i])))
            }
        }
        next = end
    }

    private func blockBuffer(_ d: Data) throws -> CMBlockBuffer {
        var bb: CMBlockBuffer?
        var st = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: d.count, blockAllocator: nil,
                                                    customBlockSource: nil, offsetToData: 0, dataLength: d.count, flags: 0, blockBufferOut: &bb)
        guard st == noErr, let bb else { throw SourceError.av("CMBlockBuffer (\(st))") }
        st = d.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: d.count) }
        guard st == noErr else { throw SourceError.av("CMBlockBufferReplaceDataBytes (\(st))") }
        return bb
    }

    private func sampleBuffer(_ p: MatroskaFile.Packet, format: CMFormatDescription, durationNs: UInt64?) throws -> CMSampleBuffer {
        let bb = try blockBuffer(p.data)
        var timing = CMSampleTimingInfo(duration: durationNs.map { CMTime(value: Int64($0), timescale: 1_000_000_000) } ?? .invalid,
                                        presentationTimeStamp: CMTime(value: p.timeNs, timescale: 1_000_000_000), decodeTimeStamp: .invalid)
        var size = p.data.count
        var sb: CMSampleBuffer?
        let st = CMSampleBufferCreateReady(allocator: nil, dataBuffer: bb, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                           sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb)
        guard st == noErr, let sb else { throw SourceError.av("CMSampleBuffer (\(st))") }
        if !p.key, let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(a) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }

    private func audioSampleBuffer(_ p: MatroskaFile.Packet, track: AudioTrack) throws -> CMSampleBuffer {
        let bb = try blockBuffer(p.data)
        var description = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(p.data.count))
        var sb: CMSampleBuffer?
        let st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bb, formatDescription: track.format, sampleCount: 1,
                                                                      presentationTimeStamp: CMTime(value: p.timeNs, timescale: 1_000_000_000),
                                                                      packetDescriptions: &description, sampleBufferOut: &sb)
        guard st == noErr, let sb else { throw SourceError.av("Audio-CMSampleBuffer (\(st))") }
        return sb
    }
}

// MARK: - MP4/MOV via AVAssetReader

final class AVSource: Source {
    let video: Videoinfo
    let audioTracks: [AudioTrack]
    let skipped: [String]
    let durationSeconds: Double?
    let sizeBytes: Int
    private let reader: AVAssetReader
    private let videoOutput: AVAssetReaderTrackOutput
    private let audioOutputs: [AVAssetReaderTrackOutput]
    private var nextAudio: [CMSampleBuffer?]
    private var videoDone = false

    init(path: String) async throws {
        let url = URL(fileURLWithPath: path)
        sizeBytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let asset = AVURLAsset(url: url)
        // AVAsset rejects MKV with -11828; hence the Matroska reader first.
        let vTracks = try await asset.loadTracks(withMediaType: .video)
        let aTracks = try await asset.loadTracks(withMediaType: .audio)
        let duration = try await asset.load(.duration)
        guard let vt = vTracks.first else { throw SourceError.noVideoTrack }
        durationSeconds = duration.seconds.isFinite ? duration.seconds : nil
        guard let fd = (vt.formatDescriptions.first as! CMFormatDescription?) else { throw SourceError.noVideoTrack }
        let dim = CMVideoFormatDescriptionGetDimensions(fd)
        let ext = CMFormatDescriptionGetExtensions(fd) as? [CFString: Any] ?? [:]
        let hdr = ColorSpace.hdr(off: ext)
        var bitDepth = 8
        if let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Data], let h = atoms["hvcC"], h.count > 17 {
            bitDepth = Int(h[h.startIndex + 17] & 0x07) + 8
        }
        let sub = CMFormatDescriptionGetMediaSubType(fd)
        let codec = sub == kCMVideoCodecType_HEVC ? "hevc" : sub == kCMVideoCodecType_H264 ? "h264" : ColorSpace.fourcc(sub)
        video = Videoinfo(format: fd, width: Int(dim.width), height: Int(dim.height), frameRate: Double(vt.nominalFrameRate),
                          bitDepth: bitDepth, hdr: hdr, codecShort: codec)
        reader = try AVAssetReader(asset: asset)
        videoOutput = AVAssetReaderTrackOutput(track: vt, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)
        var tracks: [AudioTrack] = [], outputs: [AVAssetReaderTrackOutput] = [], method: [String] = []
        for t in aTracks {
            guard let afd = (t.formatDescriptions.first as! CMFormatDescription?), let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(afd)?.pointee else { continue }
            let short: String
            switch asbd.mFormatID {
            case kAudioFormatAC3: short = "ac3"
            case kAudioFormatEnhancedAC3: short = "eac3"
            case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: short = "aac"
            default: method.append("Track \(t.trackID) \(ColorSpace.fourcc(asbd.mFormatID)): not copied"); continue
            }
            let a = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
            a.alwaysCopiesSampleData = false
            reader.add(a)
            outputs.append(a)
            tracks.append(AudioTrack(format: afd, codecShort: short, language: t.languageCode, channels: Int(asbd.mChannelsPerFrame)))
        }
        audioTracks = tracks
        audioOutputs = outputs
        skipped = method
        nextAudio = Array(repeating: nil, count: outputs.count)
        guard reader.startReading() else { throw SourceError.av("AVAssetReader: \(reader.error?.localizedDescription ?? "startReading")") }
    }

    /// Interleaves video and audio by time (AVAssetReader delivers each track separately).
    func nextPacket() throws -> Packet? {
        // AVAssetReader also delivers buffers without samples (edit markers); skip them
        while nextVideo == nil, !videoDone {
            nextVideo = videoOutput.copyNextSampleBuffer()
            if nextVideo == nil { videoDone = true } else if CMSampleBufferGetNumSamples(nextVideo!) == 0 { nextVideo = nil }
        }
        for i in audioOutputs.indices where nextAudio[i] == nil {
            while let a = audioOutputs[i].copyNextSampleBuffer() {
                if CMSampleBufferGetNumSamples(a) > 0 { nextAudio[i] = a; break }
            }
        }
        var earliest: (Int, CMTime)?
        for i in audioOutputs.indices {
            if let a = nextAudio[i] {
                let t = CMSampleBufferGetPresentationTimeStamp(a)
                if earliest == nil || t < earliest!.1 { earliest = (i, t) }
            }
        }
        // Audio first, as long as it is not clearly later than the next frame
        if let (i, t) = earliest {
            let videoTime = nextVideo.map { CMSampleBufferGetPresentationTimeStamp($0) }
            if videoTime == nil || t <= videoTime! + CMTime(seconds: 0.5, preferredTimescale: 1000) {
                let a = nextAudio[i]!
                nextAudio[i] = nil
                return .audio(i, a)
            }
        }
        if let v = nextVideo { nextVideo = nil; return .video(v) }
        if let e = reader.error { throw SourceError.av("AVAssetReader: \(e.localizedDescription)") }
        return nil
    }
    private var nextVideo: CMSampleBuffer?
}

// MARK: - Color space constants

enum ColorSpace {
    static func fourcc(_ v: UInt32) -> String {
        String([24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((v >> UInt32($0)) & 0xff))) })
    }

    static func primaries(_ p: Int) -> CFString {
        switch p { case 9: return kCMFormatDescriptionColorPrimaries_ITU_R_2020; case 12: return kCMFormatDescriptionColorPrimaries_P3_D65; default: return kCMFormatDescriptionColorPrimaries_ITU_R_709_2 }
    }
    static func transfer(_ t: Int) -> CFString {
        switch t { case 16: return kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ; case 18: return kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG; default: return kCMFormatDescriptionTransferFunction_ITU_R_709_2 }
    }
    static func matrix(_ m: Int) -> CFString {
        switch m { case 9, 10: return kCMFormatDescriptionYCbCrMatrix_ITU_R_2020; case 6, 5: return kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4; default: return kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 }
    }
    static func primariesCode(_ s: CFString) -> Int { s == kCMFormatDescriptionColorPrimaries_ITU_R_2020 ? 9 : s == kCMFormatDescriptionColorPrimaries_P3_D65 ? 12 : 1 }
    static func transferCode(_ s: CFString) -> Int { s == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ ? 16 : s == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG ? 18 : 1 }
    static func matrixCode(_ s: CFString) -> Int { s == kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 ? 9 : s == kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4 ? 6 : 1 }

    /// Extensions of a format description (same keys as for CVImageBuffer attachments).
    static func formatExtensions(_ h: HDRMetadata) -> [CFString: Any] {
        var e: [CFString: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries: primaries(h.primaries),
            kCMFormatDescriptionExtension_TransferFunction: transfer(h.transfer),
            kCMFormatDescriptionExtension_YCbCrMatrix: matrix(h.matrix),
        ]
        if let m = h.mastering { e[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = m.seiPayload as CFData }
        if let l = h.lightLevel { e[kCMFormatDescriptionExtension_ContentLightLevelInfo] = l.seiPayload as CFData }
        return e
    }

    static func hdr(off ext: [CFString: Any]) -> HDRMetadata {
        var h = HDRMetadata(primaries: 1, transfer: 1, matrix: 1)
        if let p = ext[kCMFormatDescriptionExtension_ColorPrimaries] { h.primaries = primariesCode(p as! CFString) }
        if let t = ext[kCMFormatDescriptionExtension_TransferFunction] { h.transfer = transferCode(t as! CFString) }
        if let m = ext[kCMFormatDescriptionExtension_YCbCrMatrix] { h.matrix = matrixCode(m as! CFString) }
        if let r = ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool { h.fullRange = r }
        if let d = ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] as? Data { h.mastering = HDRMetadata.MasteringDisplay(seiPayload: d) }
        if let d = ext[kCMFormatDescriptionExtension_ContentLightLevelInfo] as? Data { h.lightLevel = HDRMetadata.LightLevel(seiPayload: d) }
        return h
    }
}
#endif
