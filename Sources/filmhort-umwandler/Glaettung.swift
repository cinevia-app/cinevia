#if os(macOS)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

struct Glaettungsauftrag {
    var eingabe: String
    var ausgabe: String
    var bildrate: Double
    var modus: Glaettungsmodus
    var qualitaet: Int?
    var bitrateMbit: Double?
    var hoechstensSekunden: Double?
}

struct Glaettungsergebnis {
    var quellBilder = 0, zielBilder = 0, interpoliert = 0
    var filmSekunden = 0.0
    var wandSekunden = 0.0, cpuSekunden = 0.0
    var groesseVorher = 0, groesseNachher = 0
    var quellBildrate = 0.0, zielBildrate = 0.0
    var hdrEingang = "", hdrAusgang = ""
    var encoderEinstellung = ""
    var hinweise: [String] = []

    var bericht: String {
        var z: [String] = []
        z.append(String(format: "Quelle: %d Bilder bei %.3f fps, %.1f s Film, %@", quellBilder, quellBildrate, filmSekunden, Messung.groesse(groesseVorher)))
        z.append(String(format: "Ziel:   %d Bilder bei %.3f fps (%d berechnet), %@", zielBilder, zielBildrate, interpoliert, Messung.groesse(groesseNachher)))
        z.append(String(format: "Zeit:   %.1f s Wand, %.1f s CPU (%.2f Kerne im Mittel)", wandSekunden, cpuSekunden, wandSekunden > 0 ? cpuSekunden / wandSekunden : 0))
        if wandSekunden > 0 {
            z.append(String(format: "Tempo:  %.1f Quellbilder/s, %.1f Zielbilder/s, %.1f s je Filmminute, Faktor %.2f x Echtzeit",
                            Double(quellBilder) / wandSekunden, Double(zielBilder) / wandSekunden,
                            filmSekunden > 0 ? wandSekunden / filmSekunden * 60 : 0, filmSekunden > 0 ? filmSekunden / wandSekunden : 0))
        }
        if groesseVorher > 0 { z.append(String(format: "Groesse: %.2f x Quelle", Double(groesseNachher) / Double(groesseVorher))) }
        z.append("Encoder: \(encoderEinstellung)")
        z.append("HDR Eingang: \(hdrEingang)")
        z.append("HDR Ausgang: \(hdrAusgang)")
        for h in hinweise { z.append("Hinweis: \(h)") }
        return z.joined(separator: "\n")
    }
}

enum GlaettungsFehler: Error, CustomStringConvertible {
    case vt(String, OSStatus)
    case konfiguration(String)
    case writer(String)
    var description: String {
        switch self {
        case .vt(let was, let st): return "\(was) fehlgeschlagen (OSStatus \(st))"
        case .konfiguration(let s): return s
        case .writer(let s): return "AVAssetWriter: \(s)"
        }
    }
}

/// Begrenzte Warteschlange zwischen Decoder-Rueckruf und Verarbeitung (Gegendruck, damit der Decoder nicht vorauseilt).
final class Bildschlange: @unchecked Sendable {
    private let bedingung = NSCondition()
    private var bilder: [(CVPixelBuffer, CMTime)] = []
    private var ende = false
    private var fehler: Error?
    let kapazitaet: Int
    init(kapazitaet: Int) { self.kapazitaet = kapazitaet }

    func lege(_ b: CVPixelBuffer, _ t: CMTime) {
        bedingung.lock()
        while bilder.count >= kapazitaet && !ende { bedingung.wait() }
        if !ende { bilder.append((b, t)); bilder.sort { $0.1 < $1.1 } }
        bedingung.broadcast()
        bedingung.unlock()
    }
    func schliesse(_ e: Error? = nil) {
        bedingung.lock(); ende = true; if fehler == nil { fehler = e }; bedingung.broadcast(); bedingung.unlock()
    }
    /// Naechstes Bild in Anzeigereihenfolge; wartet, bis `mindestens` Bilder vorliegen oder das Ende erreicht ist.
    func hole(mindestens: Int) throws -> (CVPixelBuffer, CMTime)? {
        bedingung.lock()
        defer { bedingung.unlock() }
        while bilder.count < mindestens && !ende { bedingung.wait() }
        if let f = fehler { throw f }
        if bilder.isEmpty { return nil }
        let b = bilder.removeFirst()
        bedingung.broadcast()
        return b
    }
}

/// Blockierende Warteschlange ohne Grenze zwischen Erzeuger (Decoder-Thread, Encoder-Rueckruf) und dem
/// AVAssetWriter, der sich seine Daten ueber requestMediaDataWhenReady abholt.
final class Schreibschlange: @unchecked Sendable {
    private let bedingung = NSCondition()
    private var puffer: [CMSampleBuffer] = []
    private var ende = false
    func lege(_ sb: CMSampleBuffer) { bedingung.lock(); puffer.append(sb); bedingung.signal(); bedingung.unlock() }
    func schliesse() { bedingung.lock(); ende = true; bedingung.broadcast(); bedingung.unlock() }
    /// Naechstes Element; nil erst am Ende.
    func hole() -> CMSampleBuffer? {
        bedingung.lock(); defer { bedingung.unlock() }
        while puffer.isEmpty && !ende { bedingung.wait() }
        return puffer.isEmpty ? nil : puffer.removeFirst()
    }
    var anzahl: Int { bedingung.lock(); defer { bedingung.unlock() }; return puffer.count }
}

/// Erster Fehler aus Rueckrufen und Writer-Bloecken.
final class Fehlerkasten: @unchecked Sendable {
    private let schloss = NSLock()
    private var wert: Error?
    func melde(_ e: Error) { schloss.lock(); if wert == nil { wert = e }; schloss.unlock() }
    func pruefe() throws { schloss.lock(); defer { schloss.unlock() }; if let w = wert { throw w } }
}

final class Zaehler: @unchecked Sendable {
    private let schloss = NSLock()
    private var werte: [Int]
    init(anzahl: Int) { werte = Array(repeating: 0, count: anzahl) }
    func erhoehe(_ i: Int) { schloss.lock(); werte[i] += 1; schloss.unlock() }
    func wert(_ i: Int) -> Int { schloss.lock(); defer { schloss.unlock() }; return werte[i] }
}

/// Startzeit der Quelle (Quellzeit des ersten Bildes), auf die der Ton wartet.
final class Startzeit: @unchecked Sendable {
    private let bedingung = NSCondition()
    private var wert: Double?
    func setze(_ t: Double) { bedingung.lock(); if wert == nil { wert = t }; bedingung.broadcast(); bedingung.unlock() }
    func warte() -> Double { bedingung.lock(); defer { bedingung.unlock() }; while wert == nil { bedingung.wait() }; return wert! }
}

/// Zwischenbildrechner: optischer Fluss (VTFrameRateConversion) oder Verdopplung mit niedriger Latenz.
@available(macOS 15.4, *)
final class Zwischenbildrechner {
    let prozessor = VTFrameProcessor()
    let quellPool: CVPixelBufferPool
    let zielPool: CVPixelBufferPool
    let pixelformat: OSType
    let modus: Glaettungsmodus
    let festePhasen: Int?

    init(breite: Int, hoehe: Int, modus: Glaettungsmodus, bilderJeIntervall: Int) throws {
        self.modus = modus
        let konfiguration: any VTFrameProcessorConfiguration
        switch modus {
        case .hoheQualitaet:
            guard VTFrameRateConversionConfiguration.isSupported,
                  let k = VTFrameRateConversionConfiguration(frameWidth: breite, frameHeight: hoehe, usePrecomputedFlow: false,
                                                             qualityPrioritization: .quality, revision: VTFrameRateConversionConfiguration.defaultRevision)
            else { throw GlaettungsFehler.konfiguration("VTFrameRateConversionConfiguration fuer \(breite)x\(hoehe) nicht verfuegbar") }
            konfiguration = k
            festePhasen = nil
        case .niedrigeLatenz:
            guard #available(macOS 26.0, *) else { throw GlaettungsFehler.konfiguration("niedrigeLatenz braucht macOS 26") }
            guard bilderJeIntervall >= 2, VTLowLatencyFrameInterpolationConfiguration.isSupported,
                  let k = VTLowLatencyFrameInterpolationConfiguration(frameWidth: breite, frameHeight: hoehe, numberOfInterpolatedFrames: bilderJeIntervall - 1)
            else { throw GlaettungsFehler.konfiguration("niedrigeLatenz kann nur ganzzahlig vervielfachen (Quelle x2, x3, ...), nicht \(bilderJeIntervall)") }
            konfiguration = k
            festePhasen = bilderJeIntervall - 1
        }
        guard let quellAttr = konfiguration.sourcePixelBufferAttributes as? [CFString: Any],
              let zielAttr = konfiguration.destinationPixelBufferAttributes as? [CFString: Any]
        else { throw GlaettungsFehler.konfiguration("Pixelpuffer-Attribute fehlen") }
        let formate = (quellAttr[kCVPixelBufferPixelFormatTypeKey] as? [NSNumber])?.map { $0.uint32Value }
            ?? [(quellAttr[kCVPixelBufferPixelFormatTypeKey] as? NSNumber)?.uint32Value ?? 0]
        pixelformat = formate.first ?? 0
        var p1: CVPixelBufferPool?, p2: CVPixelBufferPool?
        var q = quellAttr; q[kCVPixelBufferPixelFormatTypeKey] = pixelformat
        var z = zielAttr; z[kCVPixelBufferPixelFormatTypeKey] = pixelformat
        guard CVPixelBufferPoolCreate(nil, nil, q as CFDictionary, &p1) == kCVReturnSuccess, let p1,
              CVPixelBufferPoolCreate(nil, nil, z as CFDictionary, &p2) == kCVReturnSuccess, let p2
        else { throw GlaettungsFehler.konfiguration("Pixelpuffer-Pool") }
        quellPool = p1; zielPool = p2
        do { try prozessor.startSession(configuration: konfiguration) } catch {
            throw GlaettungsFehler.konfiguration("VTFrameProcessor.startSession: \(error.localizedDescription)")
        }
    }

    func neuesQuellbild() throws -> CVPixelBuffer {
        var b: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, quellPool, &b) == kCVReturnSuccess, let b else { throw GlaettungsFehler.konfiguration("Pool leer") }
        return b
    }

    /// Berechnet Zwischenbilder zwischen `vorher` und `nachher` an den Phasen (0 < phase < 1).
    func berechne(vorher: (CVPixelBuffer, CMTime), nachher: (CVPixelBuffer, CMTime), phasen: [Float], erstes: Bool) async throws -> [CVPixelBuffer] {
        var ziele: [VTFrameProcessorFrame] = []
        for (i, _) in phasen.enumerated() {
            var b: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, zielPool, &b) == kCVReturnSuccess, let b else { throw GlaettungsFehler.konfiguration("Zielpool leer") }
            // Zeitstempel sind fuer den Prozessor nur Kennungen
            let t = CMTimeAdd(vorher.1, CMTimeMultiplyByFloat64(CMTimeSubtract(nachher.1, vorher.1), multiplier: Float64(phasen[i])))
            guard let f = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: t) else { throw GlaettungsFehler.konfiguration("Zielbild") }
            ziele.append(f)
        }
        guard let q = VTFrameProcessorFrame(buffer: vorher.0, presentationTimeStamp: vorher.1),
              let n = VTFrameProcessorFrame(buffer: nachher.0, presentationTimeStamp: nachher.1)
        else { throw GlaettungsFehler.konfiguration("Quellbild") }
        let parameter: any VTFrameProcessorParameters
        switch modus {
        case .hoheQualitaet:
            guard let p = VTFrameRateConversionParameters(sourceFrame: q, nextFrame: n, opticalFlow: nil, interpolationPhase: phasen,
                                                          submissionMode: erstes ? .random : .sequential, destinationFrames: ziele)
            else { throw GlaettungsFehler.konfiguration("VTFrameRateConversionParameters") }
            parameter = p
        case .niedrigeLatenz:
            guard #available(macOS 26.0, *),
                  let p = VTLowLatencyFrameInterpolationParameters(sourceFrame: n, previousFrame: q, interpolationPhase: phasen, destinationFrames: ziele)
            else { throw GlaettungsFehler.konfiguration("VTLowLatencyFrameInterpolationParameters") }
            parameter = p
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            prozessor.process(parameters: parameter) { _, fehler in
                if let fehler { c.resume(throwing: fehler) } else { c.resume() }
            }
        }
        return ziele.map(\.buffer)
    }

    func beenden() { prozessor.endSession() }
}

/// VTPixelTransferSession: wandelt zwischen dem Decoder-/Encoder-Format (YCbCr) und dem Format des Zwischenbildrechners.
final class Pixeluebertragung {
    let sitzung: VTPixelTransferSession
    init(ziel: HDRMetadaten?) throws {
        var s: VTPixelTransferSession?
        let st = VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &s)
        guard st == noErr, let s else { throw GlaettungsFehler.vt("VTPixelTransferSessionCreate", st) }
        sitzung = s
        if let z = ziel {
            VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: Farbraum.primaries(z.primaries))
            VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: Farbraum.transfer(z.transfer))
            VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: Farbraum.matrix(z.matrix))
        }
    }
    func uebertrage(_ von: CVPixelBuffer, nach: CVPixelBuffer) throws {
        let st = VTPixelTransferSessionTransferImage(sitzung, from: von, to: nach)
        guard st == noErr else { throw GlaettungsFehler.vt("VTPixelTransferSessionTransferImage", st) }
    }
    deinit { VTPixelTransferSessionInvalidate(sitzung) }
}

@available(macOS 15.4, *)
final class Glaettung {
    let auftrag: Glaettungsauftrag
    init(_ a: Glaettungsauftrag) { auftrag = a }

    /// Ziel-Bilddauer als Bruch (59.94 -> 1001/60000).
    static func bilddauer(_ fps: Double) -> CMTime {
        for (v, ts): (Int64, Int32) in [(1001, 24000), (1001, 30000), (1001, 48000), (1001, 60000), (1001, 120000)] where abs(Double(ts) / Double(v) - fps) < 0.002 {
            return CMTime(value: v, timescale: ts)
        }
        if fps == fps.rounded() { return CMTime(value: 1, timescale: Int32(fps)) }
        return CMTime(value: 1000, timescale: Int32((fps * 1000).rounded()))
    }

    func ausfuehren(fortschritt melde: @escaping (Double, String) -> Void) async throws -> Glaettungsergebnis {
        let messung = Messung()
        var ergebnis = Glaettungsergebnis()
        let quelle = try await oeffneQuelle(auftrag.eingabe)
        let video = quelle.video
        ergebnis.groesseVorher = quelle.groesseBytes
        ergebnis.quellBildrate = video.bildrate
        ergebnis.zielBildrate = auftrag.bildrate
        ergebnis.hdrEingang = video.hdr.description
        ergebnis.hinweise += quelle.uebergangen
        if video.hdr.istHDR && video.hdr.mastering == nil {
            ergebnis.hinweise.append("Quelle traegt keine Mastering-Display-Angaben im Container; werden aus dem Bitstrom uebernommen, wenn der Decoder sie liefert")
        }
        let zielDauer = Self.bilddauer(auftrag.bildrate)
        let quellDauer = video.bildrate > 0 ? 1.0 / video.bildrate : 0
        let verhaeltnis = video.bildrate > 0 ? auftrag.bildrate / video.bildrate : 2
        let bilderJeIntervall = Int(verhaeltnis.rounded())
        if abs(verhaeltnis - Double(bilderJeIntervall)) > 0.01 && auftrag.modus == .niedrigeLatenz {
            throw GlaettungsFehler.konfiguration(String(format: "niedrigeLatenz braucht ein ganzzahliges Verhaeltnis, %.3f -> %.3f ist %.2f", video.bildrate, auftrag.bildrate, verhaeltnis))
        }
        guard verhaeltnis > 1.01 else { throw GlaettungsFehler.konfiguration(String(format: "Ziel-Bildrate %.3f ist nicht hoeher als die Quelle %.3f", auftrag.bildrate, video.bildrate)) }

        let zehnBit = video.bitTiefe > 8
        let ycbcrFormat: OSType = zehnBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

        // Zwischenbildrechner und Pixel-Uebertragung
        let rechner = try Zwischenbildrechner(breite: video.breite, hoehe: video.hoehe, modus: auftrag.modus, bilderJeIntervall: bilderJeIntervall)
        if rechner.pixelformat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, zehnBit {
            ergebnis.hinweise.append("Modus niedrigeLatenz rechnet in 8 Bit YCbCr; berechnete Zwischenbilder verlieren bei HDR 2 Bit (Banding moeglich)")
        }
        let hinRechner = try Pixeluebertragung(ziel: nil)
        let zurueck = try Pixeluebertragung(ziel: video.hdr)
        var encoderPool: CVPixelBufferPool?
        let encoderAttr: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: ycbcrFormat, kCVPixelBufferWidthKey: video.breite,
                                            kCVPixelBufferHeightKey: video.hoehe, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        guard CVPixelBufferPoolCreate(nil, nil, encoderAttr as CFDictionary, &encoderPool) == kCVReturnSuccess, let encoderPool else {
            throw GlaettungsFehler.konfiguration("Encoder-Pool")
        }

        // Decoder
        var decoder: VTDecompressionSession?
        let decoderAttr: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: ycbcrFormat, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        var st = VTDecompressionSessionCreate(allocator: nil, formatDescription: video.format, decoderSpecification: nil,
                                              imageBufferAttributes: decoderAttr as CFDictionary, outputCallback: nil, decompressionSessionOut: &decoder)
        guard st == noErr, let decoder else { throw GlaettungsFehler.vt("VTDecompressionSessionCreate", st) }
        defer { VTDecompressionSessionInvalidate(decoder) }

        // Encoder
        let quellBitrate = (quelle.dauerSekunden ?? 0) > 0 ? Double(quelle.groesseBytes) * 8 / quelle.dauerSekunden! : 20e6
        let encoder = try Self.encoder(video: video, auftrag: auftrag, zielDauer: zielDauer, zehnBit: zehnBit, quellBitrate: quellBitrate, ergebnis: &ergebnis)
        defer { VTCompressionSessionInvalidate(encoder) }

        // Writer
        let url = URL(fileURLWithPath: auftrag.ausgabe)
        let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mov" ? .mov : .mp4)
        // moov ans Ende: so lassen sich dac3/dec3 hinterher ohne Umschreiben der Datei nachtragen (MP4Nachbesserung).
        writer.shouldOptimizeForNetworkUse = false
        // Durchreichen braucht einen Format-Hinweis; die echten Formatbeschreibungen kommen mit den Bildern vom Encoder.
        var hinweis: CMVideoFormatDescription?
        st = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: Int32(video.breite), height: Int32(video.hoehe),
                                            extensions: Farbraum.formatErweiterungen(video.hdr) as CFDictionary, formatDescriptionOut: &hinweis)
        guard st == noErr, let hinweis else { throw GlaettungsFehler.vt("Format-Hinweis", st) }
        let videoEingang = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hinweis)
        videoEingang.expectsMediaDataInRealTime = false
        videoEingang.mediaTimeScale = zielDauer.timescale
        guard writer.canAdd(videoEingang) else { throw GlaettungsFehler.writer("Videospur nicht moeglich") }
        writer.add(videoEingang)
        var tonEingaenge: [AVAssetWriterInput] = []
        for s in quelle.audioSpuren {
            let e = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: s.format)
            e.expectsMediaDataInRealTime = false
            if let l = s.sprache { e.languageCode = l.count == 2 ? Locale(identifier: l).language.languageCode?.identifier(.alpha3) ?? l : l }
            guard writer.canAdd(e) else {
                ergebnis.hinweise.append("Tonspur \(s.codecKurz) nimmt der Writer nicht an")
                continue
            }
            writer.add(e)
            tonEingaenge.append(e)
        }
        guard writer.startWriting() else { throw GlaettungsFehler.writer(writer.error?.localizedDescription ?? "startWriting") }
        writer.startSession(atSourceTime: .zero)

        let fehler = Fehlerkasten()
        let startzeit = Startzeit()
        let grenze = auftrag.hoechstensSekunden

        // Writer holt sich Video und Ton selbst ab (requestMediaDataWhenReady); die Bloecke warten auf Nachschub.
        let fertige = Schreibschlange()
        let videoSchlange = DispatchQueue(label: "writer.video")
        videoEingang.requestMediaDataWhenReady(on: videoSchlange) {
            while videoEingang.isReadyForMoreMediaData {
                guard let sb = fertige.hole() else { videoEingang.markAsFinished(); return }
                if !videoEingang.append(sb) { fehler.melde(GlaettungsFehler.writer("Video: \(writer.error.map { String(describing: $0 as NSError) } ?? "append")")); videoEingang.markAsFinished(); return }
            }
        }
        let tonSchlangen = quelle.audioSpuren.map { _ in Schreibschlange() }
        let tonZaehler = Zaehler(anzahl: tonEingaenge.count)
        for (i, eingang) in tonEingaenge.enumerated() {
            let schlange = tonSchlangen[i]
            eingang.requestMediaDataWhenReady(on: DispatchQueue(label: "writer.ton.\(i)")) {
                let start = startzeit.warte()
                while eingang.isReadyForMoreMediaData {
                    guard let sb = schlange.hole() else { eingang.markAsFinished(); return }
                    // Zeit auf die Ausgabe verschieben (Ausgabe 0 = Quellzeit des ersten Bildes)
                    var timing = CMSampleTimingInfo()
                    CMSampleBufferGetSampleTimingInfo(sb, at: 0, timingInfoOut: &timing)
                    let relativ = timing.presentationTimeStamp.seconds - start
                    if relativ < 0 { continue }
                    if let grenze, relativ > grenze { continue }
                    timing.presentationTimeStamp = CMTime(seconds: relativ, preferredTimescale: timing.presentationTimeStamp.timescale)
                    var kopie: CMSampleBuffer?
                    guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &kopie) == noErr, let kopie else { continue }
                    if !eingang.append(kopie) { fehler.melde(GlaettungsFehler.writer("Ton Spur \(i): \(writer.error.map { String(describing: $0 as NSError) } ?? "append")")); eingang.markAsFinished(); return }
                    tonZaehler.erhoehe(i)
                }
            }
        }

        // Decoder-Schleife im Hintergrund: demuxen, dekodieren, in Anzeigereihenfolge in die Schlange
        let schlange = Bildschlange(kapazitaet: 12)
        let dekodierer = Thread {
            var ersteZeit: CMTime?
            do {
                lesen: while let p = try quelle.naechstesPaket() {
                    switch p {
                    case .audio(let i, let sb):
                        if i < tonSchlangen.count { tonSchlangen[i].lege(sb) }
                    case .video(let sb):
                        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
                        if ersteZeit == nil { ersteZeit = pts }
                        if let grenze, CMTimeSubtract(pts, ersteZeit!).seconds > grenze + 0.5 { break lesen }
                        let st = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sb,
                                                                   flags: [._EnableAsynchronousDecompression, ._EnableTemporalProcessing],
                                                                   infoFlagsOut: nil) { status, _, bild, zeit, _ in
                            guard status == noErr, let bild else {
                                if status != noErr { schlange.schliesse(GlaettungsFehler.vt("Dekodieren", status)) }
                                return
                            }
                            schlange.lege(bild, zeit)
                        }
                        if st != noErr { throw GlaettungsFehler.vt("VTDecompressionSessionDecodeFrame", st) }
                    }
                }
                VTDecompressionSessionFinishDelayedFrames(decoder)
                VTDecompressionSessionWaitForAsynchronousFrames(decoder)
                schlange.schliesse()
            } catch {
                schlange.schliesse(error)
            }
            for t in tonSchlangen { t.schliesse() }
        }
        dekodierer.name = "dekodierer"
        dekodierer.stackSize = 4 << 20
        dekodierer.start()

        // Verarbeitung: Paare bilden, Zielbilder berechnen, kodieren
        var zielIndex: Int64 = 0
        var vorher: (bild: CVPixelBuffer, rgb: CVPixelBuffer, zeit: Double)?
        var start: Double?
        var letzteQuellzeit: Double?
        var hdrAusBitstrom: HDRMetadaten?
        var zuletztGemeldet = Date.distantPast
        let gesamt = grenze.map { min($0, quelle.dauerSekunden ?? $0) } ?? quelle.dauerSekunden

        func kodiere(_ bild: CVPixelBuffer, index: Int64) throws {
            let pts = CMTimeMultiply(zielDauer, multiplier: Int32(index))
            let st = VTCompressionSessionEncodeFrame(encoder, imageBuffer: bild, presentationTimeStamp: pts, duration: zielDauer,
                                                     frameProperties: nil, infoFlagsOut: nil) { status, _, sb in
                if status != noErr { fehler.melde(GlaettungsFehler.vt("Kodieren", status)) } else if let sb { fertige.lege(sb) }
            }
            guard st == noErr else { throw GlaettungsFehler.vt("VTCompressionSessionEncodeFrame", st) }
            try fehler.pruefe()
        }

        var erstesPaar = true
        while let (bild, zeitRoh) = try schlange.hole(mindestens: 1) {
            ergebnis.quellBilder += 1
            var zeit = zeitRoh.seconds
            if start == nil { start = zeit; startzeit.setze(zeit) }
            // Matroska-Zeitstempel sind auf 1 ms gerundet: auf das Bildraster ziehen, wenn sie nah dran liegen
            if let l = letzteQuellzeit, quellDauer > 0, abs(zeit - (l + quellDauer)) < quellDauer / 4 { zeit = l + quellDauer }
            letzteQuellzeit = zeit
            if hdrAusBitstrom == nil, let md = CVBufferCopyAttachment(bild, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data {
                var h = video.hdr
                h.mastering = HDRMetadaten.MasteringDisplay(seiNutzlast: md)
                if let cl = CVBufferCopyAttachment(bild, kCVImageBufferContentLightLevelInfoKey, nil) as? Data { h.lichtpegel = HDRMetadaten.Lichtpegel(seiNutzlast: cl) }
                hdrAusBitstrom = h
                if video.hdr.mastering == nil, let m = h.mastering {
                    VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_MasteringDisplayColorVolume, value: m.seiNutzlast as CFData)
                    if let l = h.lichtpegel { VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_ContentLightLevelInfo, value: l.seiNutzlast as CFData) }
                }
            }
            // Fuer den Rechner ins RGB-Format (bzw. 8-Bit) bringen
            let rgb = try rechner.neuesQuellbild()
            try hinRechner.uebertrage(bild, nach: rgb)

            if let v = vorher {
                // Alle Zielbilder mit v.zeit <= t < zeit
                var phasen: [Float] = []
                var indizes: [Int64] = []
                while true {
                    let t = start! + Double(zielIndex) * zielDauer.seconds
                    if t >= zeit - 1e-6 { break }
                    let phase = (t - v.zeit) / (zeit - v.zeit)
                    if phase < 0.02 {
                        try kodiere(v.bild, index: zielIndex)   // Quellbild unveraendert
                    } else {
                        phasen.append(Float(phase)); indizes.append(zielIndex)
                    }
                    zielIndex += 1
                    ergebnis.zielBilder += 1
                }
                if !phasen.isEmpty {
                    if let n = rechner.festePhasen, phasen.count != n {
                        throw GlaettungsFehler.konfiguration("niedrigeLatenz: \(phasen.count) Zwischenbilder statt \(n) in einem Intervall (ungleichmaessige Quelle)")
                    }
                    let zwischen = try await rechner.berechne(vorher: (v.rgb, CMTime(seconds: v.zeit, preferredTimescale: 1_000_000_000)),
                                                              nachher: (rgb, CMTime(seconds: zeit, preferredTimescale: 1_000_000_000)),
                                                              phasen: phasen, erstes: erstesPaar)
                    erstesPaar = false
                    for (z, i) in zip(zwischen, indizes) {
                        var y: CVPixelBuffer?
                        guard CVPixelBufferPoolCreatePixelBuffer(nil, encoderPool, &y) == kCVReturnSuccess, let y else { throw GlaettungsFehler.konfiguration("Encoder-Pool leer") }
                        try zurueck.uebertrage(z, nach: y)
                        try kodiere(y, index: i)
                        ergebnis.interpoliert += 1
                    }
                }
            }
            vorher = (bild, rgb, zeit)
            if Date().timeIntervalSince(zuletztGemeldet) > 0.5 {
                zuletztGemeldet = Date()
                let anteil = gesamt.map { min(1, (zeit - start!) / $0) } ?? 0
                melde(anteil, String(format: "Bild %d -> %d, %.1f Quellbilder/s, %.1f Zielbilder/s, %d kodierte warten", ergebnis.quellBilder, ergebnis.zielBilder,
                                     Double(ergebnis.quellBilder) / messung.wandSekunden, Double(ergebnis.zielBilder) / messung.wandSekunden, fertige.anzahl))
            }
        }
        // Letztes Quellbild ausgeben
        if let v = vorher {
            try kodiere(v.bild, index: zielIndex)
            zielIndex += 1
            ergebnis.zielBilder += 1
            ergebnis.filmSekunden = v.zeit - (start ?? v.zeit) + (quellDauer > 0 ? quellDauer : zielDauer.seconds)
        } else {
            startzeit.setze(0)
        }
        rechner.beenden()
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        try fehler.pruefe()
        fertige.schliesse()
        for t in tonSchlangen { t.schliesse() }
        await writer.finishWriting()
        try fehler.pruefe()
        if writer.status == .failed { throw GlaettungsFehler.writer(writer.error?.localizedDescription ?? "finishWriting") }

        if quelle.audioSpuren.contains(where: { $0.box != nil }) {
            do {
                let n = try MP4Nachbesserung.tonboxenNachtragen(pfad: auftrag.ausgabe, boxen: quelle.audioSpuren.prefix(tonEingaenge.count).map(\.box))
                if n > 0 { ergebnis.hinweise.append("\(n) Konfigurationsboxen (dac3/dec3) nachgetragen") }
            } catch {
                ergebnis.hinweise.append("\(error)")
            }
        }
        for (i, s) in quelle.audioSpuren.enumerated() where i < tonEingaenge.count {
            ergebnis.hinweise.append("Ton \(s.codecKurz) \(s.kanaele) Kanaele\(s.sprache.map { " (\($0))" } ?? ""): \(tonZaehler.wert(i)) Pakete kopiert")
        }
        ergebnis.wandSekunden = messung.wandSekunden
        ergebnis.cpuSekunden = messung.cpuSekunden
        ergebnis.groesseNachher = (try? FileManager.default.attributesOfItem(atPath: auftrag.ausgabe)[.size] as? Int) ?? 0
        if let h = hdrAusBitstrom, video.hdr.mastering == nil { ergebnis.hdrEingang += "\n  (aus dem Bitstrom) " + h.description.replacingOccurrences(of: "\n", with: "\n  ") }
        ergebnis.hdrAusgang = (try? await Pruefung.hdrKurz(pfad: auftrag.ausgabe)) ?? "nicht lesbar"
        melde(1, "fertig")
        return ergebnis
    }

    static func encoder(video: Videoinfo, auftrag: Glaettungsauftrag, zielDauer: CMTime, zehnBit: Bool, quellBitrate: Double, ergebnis: inout Glaettungsergebnis) throws -> VTCompressionSession {
        var s: VTCompressionSession?
        let spez: [CFString: Any] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(video.breite), height: Int32(video.hoehe), codecType: kCMVideoCodecType_HEVC,
                                            encoderSpecification: spez as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == noErr, let s else { throw GlaettungsFehler.vt("VTCompressionSessionCreate", st) }
        var eigenschaften: [CFString: Any] = [
            kVTCompressionPropertyKey_ProfileLevel: zehnBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_RealTime: false,
            kVTCompressionPropertyKey_AllowFrameReordering: true,
            kVTCompressionPropertyKey_AllowTemporalCompression: true,
            kVTCompressionPropertyKey_MaximizePowerEfficiency: false,
            kVTCompressionPropertyKey_ExpectedFrameRate: auftrag.bildrate,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: Int(auftrag.bildrate.rounded()) * 2,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2.0,
            kVTCompressionPropertyKey_HDRMetadataInsertionMode: kVTHDRMetadataInsertionMode_Auto,
            kVTCompressionPropertyKey_ColorPrimaries: Farbraum.primaries(video.hdr.primaries),
            kVTCompressionPropertyKey_TransferFunction: Farbraum.transfer(video.hdr.transfer),
            kVTCompressionPropertyKey_YCbCrMatrix: Farbraum.matrix(video.hdr.matrix),
        ]
        if let m = video.hdr.mastering { eigenschaften[kVTCompressionPropertyKey_MasteringDisplayColorVolume] = m.seiNutzlast as CFData }
        if let l = video.hdr.lichtpegel { eigenschaften[kVTCompressionPropertyKey_ContentLightLevelInfo] = l.seiNutzlast as CFData }
        var unterstuetzt: CFDictionary?
        VTSessionCopySupportedPropertyDictionary(s, supportedPropertyDictionaryOut: &unterstuetzt)
        let kannQualitaet = (unterstuetzt as? [CFString: Any])?[kVTCompressionPropertyKey_Quality] != nil
        if let q = auftrag.qualitaet, kannQualitaet {
            eigenschaften[kVTCompressionPropertyKey_Quality] = Float(max(1, min(100, q))) / 100
            ergebnis.encoderEinstellung = "HEVC \(zehnBit ? "Main10" : "Main"), Quality \(q)/100"
        } else {
            if auftrag.qualitaet != nil, !kannQualitaet { ergebnis.hinweise.append("Encoder kennt kVTCompressionPropertyKey_Quality nicht, Bitrate statt Qualitaet") }
            // Vorgabe: 1,6 x Gesamtbitrate der Quelle (Zwischenbilder sind als B-Bilder billig), mindestens 4 MBit/s,
            // gedeckelt nach Aufloesung (2160p 40, 1080p 16, darunter 8 MBit/s), siehe docs/umwandler.md 3
            let deckel = video.breite * video.hoehe > 1920 * 1088 ? 40e6 : video.breite * video.hoehe > 1280 * 720 ? 16e6 : 8e6
            let bitrate = auftrag.bitrateMbit.map { $0 * 1e6 } ?? min(deckel, max(4e6, quellBitrate * 1.6))
            eigenschaften[kVTCompressionPropertyKey_AverageBitRate] = Int(bitrate)
            eigenschaften[kVTCompressionPropertyKey_DataRateLimits] = [Int(bitrate * 2 / 8), 1] as CFArray
            ergebnis.encoderEinstellung = String(format: "HEVC %@, %.1f MBit/s mittel", zehnBit ? "Main10" : "Main", bitrate / 1e6)
        }
        let pst = VTSessionSetProperties(s, propertyDictionary: eigenschaften as CFDictionary)
        guard pst == noErr else { throw GlaettungsFehler.vt("VTSessionSetProperties", pst) }
        VTCompressionSessionPrepareToEncodeFrames(s)
        return s
    }
}
#endif
