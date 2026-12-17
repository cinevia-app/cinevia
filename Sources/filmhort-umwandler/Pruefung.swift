#if os(macOS)
import AVFoundation
import Foundation

/// Liest eine MP4/MOV-Ausgabe mit AVFoundation und zeigt, was ein Abspieler sieht: Spuren, Bildrate, HDR-Metadaten.
enum Pruefung {
    static func hdrKurz(pfad: String) async throws -> String {
        let asset = AVURLAsset(url: URL(fileURLWithPath: pfad))
        guard let v = try await asset.loadTracks(withMediaType: .video).first,
              let fd = try await v.load(.formatDescriptions).first else { return "keine Videospur" }
        let ext = CMFormatDescriptionGetExtensions(fd) as? [CFString: Any] ?? [:]
        return Farbraum.hdr(aus: ext).description
    }

    static func bericht(pfad: String, zaehlen: Bool) async throws -> String {
        var z: [String] = []
        let groesse = (try? FileManager.default.attributesOfItem(atPath: pfad)[.size] as? Int) ?? 0
        let asset = AVURLAsset(url: URL(fileURLWithPath: pfad))
        let dauer = try await asset.load(.duration).seconds
        z.append(String(format: "Datei: %@  %@  Dauer %.3f s  %.2f MBit/s gesamt", pfad, Messung.groesse(groesse), dauer, dauer > 0 ? Double(groesse) * 8 / dauer / 1e6 : 0))
        for v in try await asset.loadTracks(withMediaType: .video) {
            let (fds, rate, bitrate, dim) = try await v.load(.formatDescriptions, .nominalFrameRate, .estimatedDataRate, .naturalSize)
            guard let fd = fds.first else { continue }
            let ext = CMFormatDescriptionGetExtensions(fd) as? [CFString: Any] ?? [:]
            let sub = Farbraum.fourcc(CMFormatDescriptionGetMediaSubType(fd))
            var profil = ""
            if let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Data], let h = atoms["hvcC"], h.count > 17 {
                let tiefe = Int(h[h.startIndex + 17] & 0x07) + 8
                let p = h[h.startIndex + 1] & 0x1F
                profil = ", HEVC Profil \(p) (\(p == 2 ? "Main10" : p == 1 ? "Main" : "?")), \(tiefe) Bit"
            }
            z.append(String(format: "Video: %@ %.0fx%.0f, %.3f fps nominell, %.2f MBit/s%@", sub, dim.width, dim.height, rate, bitrate / 1e6, profil))
            z.append("  " + Farbraum.hdr(aus: ext).description.replacingOccurrences(of: "\n", with: "\n  "))
            let fehlt = [kCMFormatDescriptionExtension_MasteringDisplayColorVolume, kCMFormatDescriptionExtension_ContentLightLevelInfo].filter { ext[$0] == nil }
            if !fehlt.isEmpty, Farbraum.hdr(aus: ext).istHDR { z.append("  FEHLT in der Formatbeschreibung: \(fehlt.map { $0 as String }.joined(separator: ", "))") }
            if zaehlen {
                let leser = try AVAssetReader(asset: asset)
                let aus = AVAssetReaderTrackOutput(track: v, outputSettings: nil)
                aus.alwaysCopiesSampleData = false
                leser.add(aus)
                leser.startReading()
                var n = 0, sync = 0, bytes = 0
                var erste: CMTime?, letzte: CMTime = .zero
                while let sb = aus.copyNextSampleBuffer() {
                    guard CMSampleBufferGetNumSamples(sb) > 0 else { continue }
                    n += 1
                    bytes += CMSampleBufferGetTotalSampleSize(sb)
                    let t = CMSampleBufferGetPresentationTimeStamp(sb)
                    if t.isValid {
                        if erste == nil || t < erste! { erste = t }
                        if t > letzte { letzte = t }
                    }
                    if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]], a.first?[kCMSampleAttachmentKey_NotSync] == nil { sync += 1 }
                }
                let spanne = CMTimeSubtract(letzte, erste ?? .zero).seconds
                z.append(String(format: "  %d Bilder (%d Schluesselbilder), %.3f s bis %.3f s, daraus %.3f fps, %@ Videodaten", n, sync, (erste ?? .zero).seconds, letzte.seconds, spanne > 0 ? Double(n - 1) / spanne : 0, Messung.groesse(bytes)))
            }
        }
        let alle = try await asset.load(.tracks)
        z.append("Spuren laut AVAsset: \(alle.count) (\(alle.map { $0.mediaType.rawValue }.joined(separator: ", ")))")
        for a in alle where a.mediaType == .audio {
            let (fds, sprache, bitrate) = try await a.load(.formatDescriptions, .languageCode, .estimatedDataRate)
            guard let fd = fds.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else { continue }
            z.append(String(format: "Audio: %@ %.0f Hz, %d Kanaele, %@, %.0f kBit/s", Farbraum.fourcc(asbd.mFormatID), asbd.mSampleRate, asbd.mChannelsPerFrame, sprache ?? "ohne Sprache", bitrate / 1000))
        }
        return z.joined(separator: "\n")
    }
}
#endif
