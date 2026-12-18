#if os(macOS)
import AVFoundation
import Foundation

/// Reads an MP4/MOV output with AVFoundation and shows what a player sees: tracks, frame rate, HDR metadata.
enum Check {
    static func hdrShort(path: String) async throws -> String {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let v = try await asset.loadTracks(withMediaType: .video).first,
              let fd = try await v.load(.formatDescriptions).first else { return "no video track" }
        let ext = CMFormatDescriptionGetExtensions(fd) as? [CFString: Any] ?? [:]
        return ColorSpace.hdr(off: ext).description
    }

    static func report(path: String, count: Bool) async throws -> String {
        var z: [String] = []
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let duration = try await asset.load(.duration).seconds
        z.append(String(format: "File: %@  %@  duration %.3f s  %.2f Mbit/s total", path, MeasurementRun.size(size), duration, duration > 0 ? Double(size) * 8 / duration / 1e6 : 0))
        for v in try await asset.loadTracks(withMediaType: .video) {
            let (fds, rate, bitrate, dim) = try await v.load(.formatDescriptions, .nominalFrameRate, .estimatedDataRate, .naturalSize)
            guard let fd = fds.first else { continue }
            let ext = CMFormatDescriptionGetExtensions(fd) as? [CFString: Any] ?? [:]
            let sub = ColorSpace.fourcc(CMFormatDescriptionGetMediaSubType(fd))
            var profile = ""
            if let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Data], let h = atoms["hvcC"], h.count > 17 {
                let depth = Int(h[h.startIndex + 17] & 0x07) + 8
                let p = h[h.startIndex + 1] & 0x1F
                profile = ", HEVC profile \(p) (\(p == 2 ? "Main10" : p == 1 ? "Main" : "?")), \(depth)-bit"
            }
            z.append(String(format: "Video: %@ %.0fx%.0f, %.3f fps nominal, %.2f Mbit/s%@", sub, dim.width, dim.height, rate, bitrate / 1e6, profile))
            z.append("  " + ColorSpace.hdr(off: ext).description.replacingOccurrences(of: "\n", with: "\n  "))
            let missing = [kCMFormatDescriptionExtension_MasteringDisplayColorVolume, kCMFormatDescriptionExtension_ContentLightLevelInfo].filter { ext[$0] == nil }
            if !missing.isEmpty, ColorSpace.hdr(off: ext).isHDR { z.append("  MISSING from the format description: \(missing.map { $0 as String }.joined(separator: ", "))") }
            if count {
                let reader = try AVAssetReader(asset: asset)
                let off = AVAssetReaderTrackOutput(track: v, outputSettings: nil)
                off.alwaysCopiesSampleData = false
                reader.add(off)
                reader.startReading()
                var n = 0, sync = 0, bytes = 0
                var first: CMTime?, last: CMTime = .zero
                while let sb = off.copyNextSampleBuffer() {
                    guard CMSampleBufferGetNumSamples(sb) > 0 else { continue }
                    n += 1
                    bytes += CMSampleBufferGetTotalSampleSize(sb)
                    let t = CMSampleBufferGetPresentationTimeStamp(sb)
                    if t.isValid {
                        if first == nil || t < first! { first = t }
                        if t > last { last = t }
                    }
                    if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]], a.first?[kCMSampleAttachmentKey_NotSync] == nil { sync += 1 }
                }
                let span = CMTimeSubtract(last, first ?? .zero).seconds
                z.append(String(format: "  %d frames (%d keyframes), %.3f s to %.3f s, giving %.3f fps, %@ video data", n, sync, (first ?? .zero).seconds, last.seconds, span > 0 ? Double(n - 1) / span : 0, MeasurementRun.size(bytes)))
            }
        }
        let all = try await asset.load(.tracks)
        z.append("Tracks per AVAsset: \(all.count) (\(all.map { $0.mediaType.rawValue }.joined(separator: ", ")))")
        for a in all where a.mediaType == .audio {
            let (fds, language, bitrate) = try await a.load(.formatDescriptions, .languageCode, .estimatedDataRate)
            guard let fd = fds.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else { continue }
            z.append(String(format: "Audio: %@ %.0f Hz, %d channels, %@, %.0f kbit/s", ColorSpace.fourcc(asbd.mFormatID), asbd.mSampleRate, asbd.mChannelsPerFrame, language ?? "no language", bitrate / 1000))
        }
        return z.joined(separator: "\n")
    }
}
#endif
