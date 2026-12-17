#if os(macOS)
import AVFoundation
import CoreMedia
import Foundation

/// Eine Eingabe fuer den Umwandler: komprimierte Video-Pakete als CMSampleBuffer in Dateireihenfolge,
/// dazu die Tonspuren, die MP4 traegt. Zwei Leser: Matroska (eigener Leser) und MP4/MOV (AVAssetReader).
enum Paket {
    case video(CMSampleBuffer)
    case audio(Int, CMSampleBuffer)   // Index in `audioSpuren`
}

struct Audiospur {
    var format: CMAudioFormatDescription
    var codecKurz: String
    var sprache: String?
    var kanaele: Int
    /// Konfigurationsbox fuer MP4 (dac3, dec3), die AVAssetWriter nicht selbst schreibt
    var box: (String, Data)?
}

struct Videoinfo {
    var format: CMVideoFormatDescription
    var breite: Int, hoehe: Int
    var bildrate: Double          // nominell, 0 wenn unbekannt
    var bitTiefe: Int             // 8 oder 10
    var hdr: HDRMetadaten
    var codecKurz: String
}

protocol Quelle: AnyObject {
    var video: Videoinfo { get }
    var audioSpuren: [Audiospur] { get }
    /// Tonspuren, die nicht mitkommen (Codec, Grund)
    var uebergangen: [String] { get }
    var dauerSekunden: Double? { get }
    var groesseBytes: Int { get }
    /// Naechstes Paket in Dateireihenfolge, nil am Ende. Blockiert nicht laenger als das Lesen.
    func naechstesPaket() throws -> Paket?
}

enum QuellFehler: Error, CustomStringConvertible {
    case keineVideospur
    case codecNichtUnterstuetzt(String)
    case formatbeschreibung(OSStatus)
    case av(String)
    var description: String {
        switch self {
        case .keineVideospur: return "Keine Videospur"
        case .codecNichtUnterstuetzt(let c): return "Videocodec nicht unterstuetzt: \(c)"
        case .formatbeschreibung(let s): return "Formatbeschreibung fehlgeschlagen (\(s))"
        case .av(let s): return s
        }
    }
}

func oeffneQuelle(_ pfad: String) async throws -> Quelle {
    if let m = try? MatroskaDatei(pfad: pfad) { return try MatroskaQuelle(m, groesse: m.daten.count) }
    return try await AVQuelle(pfad: pfad)
}

// MARK: - Matroska

final class MatroskaQuelle: Quelle {
    let video: Videoinfo
    let audioSpuren: [Audiospur]
    let uebergangen: [String]
    let dauerSekunden: Double?
    let groesseBytes: Int
    private let datei: MatroskaDatei
    private let videoSpur: UInt64
    private let audioIndex: [UInt64: Int]
    private var puffer: [Paket] = []
    private var iterator: IndexingIterator<[MatroskaDatei.Paket]>?

    init(_ m: MatroskaDatei, groesse: Int) throws {
        datei = m
        groesseBytes = groesse
        dauerSekunden = m.dauerSekunden
        guard let v = m.spuren.first(where: { $0.istVideo }) else { throw QuellFehler.keineVideospur }
        videoSpur = v.nummer
        let hdr = HDRMetadaten(matroska: v.farbe)
        let codec: CMVideoCodecType
        let atom: String
        switch v.codecId {
        case "V_MPEGH/ISO/HEVC": codec = kCMVideoCodecType_HEVC; atom = "hvcC"
        case "V_MPEG4/ISO/AVC": codec = kCMVideoCodecType_H264; atom = "avcC"
        default: throw QuellFehler.codecNichtUnterstuetzt(v.codecId)
        }
        guard let cp = v.codecPrivate else { throw QuellFehler.codecNichtUnterstuetzt("\(v.codecId) ohne CodecPrivate") }
        // Bit-Tiefe aus hvcC (Byte 17: bitDepthLumaMinus8 in den unteren 3 Bit) bzw. aus Matroska Colour
        var bitTiefe = v.farbe?.bitsJeKanal ?? 8
        if atom == "hvcC", cp.count > 17 { bitTiefe = Int(cp[cp.startIndex + 17] & 0x07) + 8 }
        var ext: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [atom: cp] as CFDictionary,
            kCMFormatDescriptionExtension_FullRangeVideo: hdr.vollerBereich,
        ]
        for (k, w) in Farbraum.formatErweiterungen(hdr) { ext[k] = w }
        var fd: CMVideoFormatDescription?
        let st = CMVideoFormatDescriptionCreate(allocator: nil, codecType: codec, width: Int32(v.breite), height: Int32(v.hoehe),
                                                extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        guard st == noErr, let fd else { throw QuellFehler.formatbeschreibung(st) }
        let rate = v.standardDauerNs.map { $0 > 0 ? 1e9 / Double($0) : 0 } ?? 0
        video = Videoinfo(format: fd, breite: v.breite, hoehe: v.hoehe, bildrate: rate, bitTiefe: bitTiefe, hdr: hdr, codecKurz: v.codecKurz)

        // Erste Pakete der Tonspuren fuer die Konfigurationsboxen (dac3, dec3)
        var erste: [UInt64: Data] = [:]
        let gesucht = Set(m.spuren.filter { $0.istAudio }.map(\.nummer))
        try m.pakete { p in
            if gesucht.contains(p.spur), erste[p.spur] == nil { erste[p.spur] = p.daten }
            return erste.count < gesucht.count
        }
        var spuren: [Audiospur] = [], index: [UInt64: Int] = [:], weg: [String] = []
        for s in m.spuren where s.istAudio {
            let kennung = "Spur \(s.nummer) \(s.codecKurz)" + (s.sprache.map { " (\($0))" } ?? "")
            guard let (fd, box) = Self.audioFormat(s, erstesPaket: erste[s.nummer]) else {
                weg.append("\(kennung): traegt MP4 nicht, wird nicht kopiert (Auftrag ton_umwandeln, docs/umwandler.md)")
                continue
            }
            if box == nil, s.codecKurz == "ac3" || s.codecKurz == "eac3" {
                weg.append("\(kennung): keine Konfigurationsbox ableitbar (erstes Paket: \(erste[s.nummer].map { $0.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "fehlt"))")
            }
            index[s.nummer] = spuren.count
            spuren.append(Audiospur(format: fd, codecKurz: s.codecKurz, sprache: s.sprache, kanaele: s.kanaele, box: box))
        }
        audioSpuren = spuren
        audioIndex = index
        uebergangen = weg
    }

    static func audioFormat(_ s: MatroskaDatei.Spur, erstesPaket: Data?) -> (CMAudioFormatDescription, (String, Data)?)? {
        let id: AudioFormatID
        let jePaket: UInt32
        let cookie: Data
        var box: (String, Data)?
        switch s.codecId {
        case "A_AC3": id = kAudioFormatAC3; jePaket = 1536; cookie = Data(); box = erstesPaket.flatMap(Tonkopf.dac3).map { ("dac3", $0) }
        case "A_EAC3": id = kAudioFormatEnhancedAC3; jePaket = 1536; cookie = Data(); box = erstesPaket.flatMap(Tonkopf.dec3).map { ("dec3", $0) }
        case let c where c.hasPrefix("A_AAC"):
            id = kAudioFormatMPEG4AAC; jePaket = 1024
            cookie = s.codecPrivate.map { Tonkopf.esDescriptor(audioSpecificConfig: $0, kanaele: s.kanaele) } ?? Data()
        default: return nil
        }
        var asbd = AudioStreamBasicDescription(mSampleRate: s.abtastrate, mFormatID: id, mFormatFlags: 0, mBytesPerPacket: 0,
                                               mFramesPerPacket: jePaket, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(s.kanaele),
                                               mBitsPerChannel: 0, mReserved: 0)
        var layout = AudioChannelLayout()
        switch s.kanaele {
        case 1: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        case 2: layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        case 6: layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_A
        case 8: layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_7_1_A
        default: layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(s.kanaele)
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

    func naechstesPaket() throws -> Paket? {
        if puffer.isEmpty { try fuellePuffer() }
        return puffer.isEmpty ? nil : puffer.removeFirst()
    }

    private var position: (cluster: Int, fertig: Bool) = (0, false)
    private var alle: [MatroskaDatei.Paket]?
    private var naechster = 0

    /// Der Matroska-Leser arbeitet mit Rueckruf; fuer den Spike werden die Paket-Koepfe einmal eingesammelt
    /// (die Daten bleiben Sichten auf die speicherabgebildete Datei, nichts wird kopiert).
    private func fuellePuffer() throws {
        if alle == nil {
            var liste: [MatroskaDatei.Paket] = []
            try datei.pakete { p in
                if p.spur == self.videoSpur || self.audioIndex[p.spur] != nil { liste.append(p) }
                return true
            }
            alle = liste
        }
        guard let alle, naechster < alle.count else { return }
        let ende = min(alle.count, naechster + 64)
        for p in alle[naechster..<ende] {
            if p.spur == videoSpur {
                puffer.append(.video(try sampleBuffer(p, format: video.format, dauerNs: datei.spuren.first { $0.nummer == videoSpur }?.standardDauerNs)))
            } else if let i = audioIndex[p.spur] {
                puffer.append(.audio(i, try audioSampleBuffer(p, spur: audioSpuren[i])))
            }
        }
        naechster = ende
    }

    private func blockBuffer(_ d: Data) throws -> CMBlockBuffer {
        var bb: CMBlockBuffer?
        var st = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: d.count, blockAllocator: nil,
                                                    customBlockSource: nil, offsetToData: 0, dataLength: d.count, flags: 0, blockBufferOut: &bb)
        guard st == noErr, let bb else { throw QuellFehler.av("CMBlockBuffer (\(st))") }
        st = d.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: d.count) }
        guard st == noErr else { throw QuellFehler.av("CMBlockBufferReplaceDataBytes (\(st))") }
        return bb
    }

    private func sampleBuffer(_ p: MatroskaDatei.Paket, format: CMFormatDescription, dauerNs: UInt64?) throws -> CMSampleBuffer {
        let bb = try blockBuffer(p.daten)
        var timing = CMSampleTimingInfo(duration: dauerNs.map { CMTime(value: Int64($0), timescale: 1_000_000_000) } ?? .invalid,
                                        presentationTimeStamp: CMTime(value: p.zeitNs, timescale: 1_000_000_000), decodeTimeStamp: .invalid)
        var groesse = p.daten.count
        var sb: CMSampleBuffer?
        let st = CMSampleBufferCreateReady(allocator: nil, dataBuffer: bb, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                           sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &groesse, sampleBufferOut: &sb)
        guard st == noErr, let sb else { throw QuellFehler.av("CMSampleBuffer (\(st))") }
        if !p.schluessel, let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(a) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }

    private func audioSampleBuffer(_ p: MatroskaDatei.Paket, spur: Audiospur) throws -> CMSampleBuffer {
        let bb = try blockBuffer(p.daten)
        var beschreibung = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(p.daten.count))
        var sb: CMSampleBuffer?
        let st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bb, formatDescription: spur.format, sampleCount: 1,
                                                                      presentationTimeStamp: CMTime(value: p.zeitNs, timescale: 1_000_000_000),
                                                                      packetDescriptions: &beschreibung, sampleBufferOut: &sb)
        guard st == noErr, let sb else { throw QuellFehler.av("Audio-CMSampleBuffer (\(st))") }
        return sb
    }
}

// MARK: - MP4/MOV ueber AVAssetReader

final class AVQuelle: Quelle {
    let video: Videoinfo
    let audioSpuren: [Audiospur]
    let uebergangen: [String]
    let dauerSekunden: Double?
    let groesseBytes: Int
    private let leser: AVAssetReader
    private let videoAusgabe: AVAssetReaderTrackOutput
    private let audioAusgaben: [AVAssetReaderTrackOutput]
    private var naechstesAudio: [CMSampleBuffer?]
    private var videoFertig = false

    init(pfad: String) async throws {
        let url = URL(fileURLWithPath: pfad)
        groesseBytes = (try? FileManager.default.attributesOfItem(atPath: pfad)[.size] as? Int) ?? 0
        let asset = AVURLAsset(url: url)
        // AVAsset lehnt MKV mit -11828 ab; deshalb vorher der Matroska-Leser.
        let vTracks = try await asset.loadTracks(withMediaType: .video)
        let aTracks = try await asset.loadTracks(withMediaType: .audio)
        let dauer = try await asset.load(.duration)
        guard let vt = vTracks.first else { throw QuellFehler.keineVideospur }
        dauerSekunden = dauer.seconds.isFinite ? dauer.seconds : nil
        guard let fd = (vt.formatDescriptions.first as! CMFormatDescription?) else { throw QuellFehler.keineVideospur }
        let dim = CMVideoFormatDescriptionGetDimensions(fd)
        let ext = CMFormatDescriptionGetExtensions(fd) as? [CFString: Any] ?? [:]
        let hdr = Farbraum.hdr(aus: ext)
        var bitTiefe = 8
        if let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Data], let h = atoms["hvcC"], h.count > 17 {
            bitTiefe = Int(h[h.startIndex + 17] & 0x07) + 8
        }
        let sub = CMFormatDescriptionGetMediaSubType(fd)
        let codec = sub == kCMVideoCodecType_HEVC ? "hevc" : sub == kCMVideoCodecType_H264 ? "h264" : Farbraum.fourcc(sub)
        video = Videoinfo(format: fd, breite: Int(dim.width), hoehe: Int(dim.height), bildrate: Double(vt.nominalFrameRate),
                          bitTiefe: bitTiefe, hdr: hdr, codecKurz: codec)
        leser = try AVAssetReader(asset: asset)
        videoAusgabe = AVAssetReaderTrackOutput(track: vt, outputSettings: nil)
        videoAusgabe.alwaysCopiesSampleData = false
        leser.add(videoAusgabe)
        var spuren: [Audiospur] = [], ausgaben: [AVAssetReaderTrackOutput] = [], weg: [String] = []
        for t in aTracks {
            guard let afd = (t.formatDescriptions.first as! CMFormatDescription?), let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(afd)?.pointee else { continue }
            let kurz: String
            switch asbd.mFormatID {
            case kAudioFormatAC3: kurz = "ac3"
            case kAudioFormatEnhancedAC3: kurz = "eac3"
            case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: kurz = "aac"
            default: weg.append("Spur \(t.trackID) \(Farbraum.fourcc(asbd.mFormatID)): wird nicht kopiert"); continue
            }
            let a = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
            a.alwaysCopiesSampleData = false
            leser.add(a)
            ausgaben.append(a)
            spuren.append(Audiospur(format: afd, codecKurz: kurz, sprache: t.languageCode, kanaele: Int(asbd.mChannelsPerFrame)))
        }
        audioSpuren = spuren
        audioAusgaben = ausgaben
        uebergangen = weg
        naechstesAudio = Array(repeating: nil, count: ausgaben.count)
        guard leser.startReading() else { throw QuellFehler.av("AVAssetReader: \(leser.error?.localizedDescription ?? "startReading")") }
    }

    /// Verschraenkt Video und Ton nach Zeit (AVAssetReader liefert je Spur getrennt).
    func naechstesPaket() throws -> Paket? {
        // AVAssetReader liefert auch Puffer ohne Sample (Schnittmarken); die ueberspringen
        while naechstesVideo == nil, !videoFertig {
            naechstesVideo = videoAusgabe.copyNextSampleBuffer()
            if naechstesVideo == nil { videoFertig = true } else if CMSampleBufferGetNumSamples(naechstesVideo!) == 0 { naechstesVideo = nil }
        }
        for i in audioAusgaben.indices where naechstesAudio[i] == nil {
            while let a = audioAusgaben[i].copyNextSampleBuffer() {
                if CMSampleBufferGetNumSamples(a) > 0 { naechstesAudio[i] = a; break }
            }
        }
        var fruehester: (Int, CMTime)?
        for i in audioAusgaben.indices {
            if let a = naechstesAudio[i] {
                let t = CMSampleBufferGetPresentationTimeStamp(a)
                if fruehester == nil || t < fruehester!.1 { fruehester = (i, t) }
            }
        }
        // Ton zuerst, solange er nicht deutlich spaeter liegt als das naechste Bild
        if let (i, t) = fruehester {
            let videoZeit = naechstesVideo.map { CMSampleBufferGetPresentationTimeStamp($0) }
            if videoZeit == nil || t <= videoZeit! + CMTime(seconds: 0.5, preferredTimescale: 1000) {
                let a = naechstesAudio[i]!
                naechstesAudio[i] = nil
                return .audio(i, a)
            }
        }
        if let v = naechstesVideo { naechstesVideo = nil; return .video(v) }
        if let e = leser.error { throw QuellFehler.av("AVAssetReader: \(e.localizedDescription)") }
        return nil
    }
    private var naechstesVideo: CMSampleBuffer?
}

// MARK: - Farbraum-Konstanten

enum Farbraum {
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
    static func primariesKennziffer(_ s: CFString) -> Int { s == kCMFormatDescriptionColorPrimaries_ITU_R_2020 ? 9 : s == kCMFormatDescriptionColorPrimaries_P3_D65 ? 12 : 1 }
    static func transferKennziffer(_ s: CFString) -> Int { s == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ ? 16 : s == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG ? 18 : 1 }
    static func matrixKennziffer(_ s: CFString) -> Int { s == kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 ? 9 : s == kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4 ? 6 : 1 }

    /// Erweiterungen einer Formatbeschreibung (gleiche Schluessel wie bei CVImageBuffer-Anhaengen).
    static func formatErweiterungen(_ h: HDRMetadaten) -> [CFString: Any] {
        var e: [CFString: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries: primaries(h.primaries),
            kCMFormatDescriptionExtension_TransferFunction: transfer(h.transfer),
            kCMFormatDescriptionExtension_YCbCrMatrix: matrix(h.matrix),
        ]
        if let m = h.mastering { e[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = m.seiNutzlast as CFData }
        if let l = h.lichtpegel { e[kCMFormatDescriptionExtension_ContentLightLevelInfo] = l.seiNutzlast as CFData }
        return e
    }

    static func hdr(aus ext: [CFString: Any]) -> HDRMetadaten {
        var h = HDRMetadaten(primaries: 1, transfer: 1, matrix: 1)
        if let p = ext[kCMFormatDescriptionExtension_ColorPrimaries] { h.primaries = primariesKennziffer(p as! CFString) }
        if let t = ext[kCMFormatDescriptionExtension_TransferFunction] { h.transfer = transferKennziffer(t as! CFString) }
        if let m = ext[kCMFormatDescriptionExtension_YCbCrMatrix] { h.matrix = matrixKennziffer(m as! CFString) }
        if let r = ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool { h.vollerBereich = r }
        if let d = ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] as? Data { h.mastering = HDRMetadaten.MasteringDisplay(seiNutzlast: d) }
        if let d = ext[kCMFormatDescriptionExtension_ContentLightLevelInfo] as? Data { h.lichtpegel = HDRMetadaten.Lichtpegel(seiNutzlast: d) }
        return h
    }
}
#endif
