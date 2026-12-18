#if os(macOS)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

struct SmoothingJob {
    var input: String
    var output: String
    var frameRate: Double
    var mode: SmoothingMode
    var quality: Int?
    var bitrateMbit: Double?
    var atMostSeconds: Double?
}

struct SmoothingResult {
    var sourceImages = 0, targetImages = 0, interpolated = 0
    var movieSeconds = 0.0
    var wallSeconds = 0.0, cpuSeconds = 0.0
    var sizeBefore = 0, sizeAfter = 0
    var sourceFrameRate = 0.0, targetFrameRate = 0.0
    var hdrIntake = "", hdrOutcome = ""
    var encoderSetting = ""
    var hints: [String] = []

    var report: String {
        var z: [String] = []
        z.append(String(format: "Source: %d frames at %.3f fps, %.1f s of video, %@", sourceImages, sourceFrameRate, movieSeconds, MeasurementRun.size(sizeBefore)))
        z.append(String(format: "Target: %d frames at %.3f fps (%d computed), %@", targetImages, targetFrameRate, interpolated, MeasurementRun.size(sizeAfter)))
        z.append(String(format: "Time:   %.1f s wall, %.1f s CPU (%.2f cores on average)", wallSeconds, cpuSeconds, wallSeconds > 0 ? cpuSeconds / wallSeconds : 0))
        if wallSeconds > 0 {
            z.append(String(format: "Speed:  %.1f source frames/s, %.1f target frames/s, %.1f s per minute of video, factor %.2f x real time",
                            Double(sourceImages) / wallSeconds, Double(targetImages) / wallSeconds,
                            movieSeconds > 0 ? wallSeconds / movieSeconds * 60 : 0, movieSeconds > 0 ? movieSeconds / wallSeconds : 0))
        }
        if sizeBefore > 0 { z.append(String(format: "Size: %.2f x source", Double(sizeAfter) / Double(sizeBefore))) }
        z.append("Encoder: \(encoderSetting)")
        z.append("HDR input: \(hdrIntake)")
        z.append("HDR output: \(hdrOutcome)")
        for h in hints { z.append("Note: \(h)") }
        return z.joined(separator: "\n")
    }
}

enum SmoothingError: Error, CustomStringConvertible {
    case vt(String, OSStatus)
    case configuration(String)
    case writer(String)
    var description: String {
        switch self {
        case .vt(let was, let st): return "\(was) failed (OSStatus \(st))"
        case .configuration(let s): return s
        case .writer(let s): return "AVAssetWriter: \(s)"
        }
    }
}

/// Bounded queue between the decoder callback and processing (back pressure, so the decoder does not run ahead).
final class FrameQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var images: [(CVPixelBuffer, CMTime)] = []
    private var end = false
    private var failure: Error?
    let capacity: Int
    init(capacity: Int) { self.capacity = capacity }

    func create(_ b: CVPixelBuffer, _ t: CMTime) {
        condition.lock()
        while images.count >= capacity && !end { condition.wait() }
        if !end { images.append((b, t)); images.sort { $0.1 < $1.1 } }
        condition.broadcast()
        condition.unlock()
    }
    func closeHandle(_ e: Error? = nil) {
        condition.lock(); end = true; if failure == nil { failure = e }; condition.broadcast(); condition.unlock()
    }
    /// Next frame in display order; waits until `atLeast` frames are available or the end is reached.
    func fetch(atLeast: Int) throws -> (CVPixelBuffer, CMTime)? {
        condition.lock()
        defer { condition.unlock() }
        while images.count < atLeast && !end { condition.wait() }
        if let f = failure { throw f }
        if images.isEmpty { return nil }
        let b = images.removeFirst()
        condition.broadcast()
        return b
    }
}

/// Unbounded blocking queue between producer (decoder thread, encoder callback) and the
/// AVAssetWriter, which pulls its data via requestMediaDataWhenReady.
final class WriteQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var buffer: [CMSampleBuffer] = []
    private var end = false
    func create(_ sb: CMSampleBuffer) { condition.lock(); buffer.append(sb); condition.signal(); condition.unlock() }
    func closeHandle() { condition.lock(); end = true; condition.broadcast(); condition.unlock() }
    /// Next element; nil only at the end.
    func fetch() -> CMSampleBuffer? {
        condition.lock(); defer { condition.unlock() }
        while buffer.isEmpty && !end { condition.wait() }
        return buffer.isEmpty ? nil : buffer.removeFirst()
    }
    var count: Int { condition.lock(); defer { condition.unlock() }; return buffer.count }
}

/// First error from callbacks and writer blocks.
final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Error?
    func report(_ e: Error) { lock.lock(); if value == nil { value = e }; lock.unlock() }
    func check() throws { lock.lock(); defer { lock.unlock() }; if let w = value { throw w } }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int]
    init(count: Int) { values = Array(repeating: 0, count: count) }
    func increase(_ i: Int) { lock.lock(); values[i] += 1; lock.unlock() }
    func value(_ i: Int) -> Int { lock.lock(); defer { lock.unlock() }; return values[i] }
}

/// Start time of the source (source time of the first frame) that the audio waits for.
final class StartTime: @unchecked Sendable {
    private let condition = NSCondition()
    private var value: Double?
    func set(_ t: Double) { condition.lock(); if value == nil { value = t }; condition.broadcast(); condition.unlock() }
    func waitFor() -> Double { condition.lock(); defer { condition.unlock() }; while value == nil { condition.wait() }; return value! }
}

/// Frame interpolator: optical flow (VTFrameRateConversion) or low-latency doubling.
@available(macOS 15.4, *)
final class FrameInterpolator {
    let processor = VTFrameProcessor()
    let sourcePool: CVPixelBufferPool
    let targetPool: CVPixelBufferPool
    let pixelFormat: OSType
    let mode: SmoothingMode
    let fixedPhases: Int?

    init(width: Int, height: Int, mode: SmoothingMode, imagesPerInterval: Int) throws {
        self.mode = mode
        let configuration: any VTFrameProcessorConfiguration
        switch mode {
        case .highQuality:
            guard VTFrameRateConversionConfiguration.isSupported,
                  let k = VTFrameRateConversionConfiguration(frameWidth: width, frameHeight: height, usePrecomputedFlow: false,
                                                             qualityPrioritization: .quality, revision: VTFrameRateConversionConfiguration.defaultRevision)
            else { throw SmoothingError.configuration("VTFrameRateConversionConfiguration not available for \(width)x\(height)") }
            configuration = k
            fixedPhases = nil
        case .lowLatency:
            guard #available(macOS 26.0, *) else { throw SmoothingError.configuration("lowLatency requires macOS 26") }
            guard imagesPerInterval >= 2, VTLowLatencyFrameInterpolationConfiguration.isSupported,
                  let k = VTLowLatencyFrameInterpolationConfiguration(frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: imagesPerInterval - 1)
            else { throw SmoothingError.configuration("lowLatency can only multiply by whole numbers (source x2, x3, ...), not \(imagesPerInterval)") }
            configuration = k
            fixedPhases = imagesPerInterval - 1
        }
        guard let sourceAttr = configuration.sourcePixelBufferAttributes as? [CFString: Any],
              let targetAttr = configuration.destinationPixelBufferAttributes as? [CFString: Any]
        else { throw SmoothingError.configuration("Pixel buffer attributes missing") }
        let formats = (sourceAttr[kCVPixelBufferPixelFormatTypeKey] as? [NSNumber])?.map { $0.uint32Value }
            ?? [(sourceAttr[kCVPixelBufferPixelFormatTypeKey] as? NSNumber)?.uint32Value ?? 0]
        pixelFormat = formats.first ?? 0
        var p1: CVPixelBufferPool?, p2: CVPixelBufferPool?
        var q = sourceAttr; q[kCVPixelBufferPixelFormatTypeKey] = pixelFormat
        var z = targetAttr; z[kCVPixelBufferPixelFormatTypeKey] = pixelFormat
        guard CVPixelBufferPoolCreate(nil, nil, q as CFDictionary, &p1) == kCVReturnSuccess, let p1,
              CVPixelBufferPoolCreate(nil, nil, z as CFDictionary, &p2) == kCVReturnSuccess, let p2
        else { throw SmoothingError.configuration("Pixel buffer pool") }
        sourcePool = p1; targetPool = p2
        do { try processor.startSession(configuration: configuration) } catch {
            throw SmoothingError.configuration("VTFrameProcessor.startSession: \(error.localizedDescription)")
        }
    }

    func newSourceImage() throws -> CVPixelBuffer {
        var b: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, sourcePool, &b) == kCVReturnSuccess, let b else { throw SmoothingError.configuration("Pool empty") }
        return b
    }

    /// Computes intermediate frames between `before` and `after` at the given phases (0 < phase < 1).
    func compute(before: (CVPixelBuffer, CMTime), after: (CVPixelBuffer, CMTime), phases: [Float], first: Bool) async throws -> [CVPixelBuffer] {
        var targets: [VTFrameProcessorFrame] = []
        for (i, _) in phases.enumerated() {
            var b: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, targetPool, &b) == kCVReturnSuccess, let b else { throw SmoothingError.configuration("Target pool empty") }
            // Timestamps are only identifiers for the processor
            let t = CMTimeAdd(before.1, CMTimeMultiplyByFloat64(CMTimeSubtract(after.1, before.1), multiplier: Float64(phases[i])))
            guard let f = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: t) else { throw SmoothingError.configuration("Target frame") }
            targets.append(f)
        }
        guard let q = VTFrameProcessorFrame(buffer: before.0, presentationTimeStamp: before.1),
              let n = VTFrameProcessorFrame(buffer: after.0, presentationTimeStamp: after.1)
        else { throw SmoothingError.configuration("Source frame") }
        let parameter: any VTFrameProcessorParameters
        switch mode {
        case .highQuality:
            guard let p = VTFrameRateConversionParameters(sourceFrame: q, nextFrame: n, opticalFlow: nil, interpolationPhase: phases,
                                                          submissionMode: first ? .random : .sequential, destinationFrames: targets)
            else { throw SmoothingError.configuration("VTFrameRateConversionParameters") }
            parameter = p
        case .lowLatency:
            guard #available(macOS 26.0, *),
                  let p = VTLowLatencyFrameInterpolationParameters(sourceFrame: n, previousFrame: q, interpolationPhase: phases, destinationFrames: targets)
            else { throw SmoothingError.configuration("VTLowLatencyFrameInterpolationParameters") }
            parameter = p
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            processor.process(parameters: parameter) { _, failure in
                if let failure { c.resume(throwing: failure) } else { c.resume() }
            }
        }
        return targets.map(\.buffer)
    }

    func stop() { processor.endSession() }
}

/// VTPixelTransferSession: converts between the decoder/encoder format (YCbCr) and the format of the frame interpolator.
final class PixelTransfer {
    let session: VTPixelTransferSession
    init(target: HDRMetadata?) throws {
        var s: VTPixelTransferSession?
        let st = VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &s)
        guard st == noErr, let s else { throw SmoothingError.vt("VTPixelTransferSessionCreate", st) }
        session = s
        if let z = target {
            VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: ColorSpace.primaries(z.primaries))
            VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: ColorSpace.transfer(z.transfer))
            VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: ColorSpace.matrix(z.matrix))
        }
    }
    func transfer(_ from: CVPixelBuffer, after: CVPixelBuffer) throws {
        let st = VTPixelTransferSessionTransferImage(session, from: from, to: after)
        guard st == noErr else { throw SmoothingError.vt("VTPixelTransferSessionTransferImage", st) }
    }
    deinit { VTPixelTransferSessionInvalidate(session) }
}

@available(macOS 15.4, *)
final class Smoothing {
    let job: SmoothingJob
    init(_ a: SmoothingJob) { job = a }

    /// Target frame duration as a fraction (59.94 -> 1001/60000).
    static func frameDuration(_ fps: Double) -> CMTime {
        for (v, ts): (Int64, Int32) in [(1001, 24000), (1001, 30000), (1001, 48000), (1001, 60000), (1001, 120000)] where abs(Double(ts) / Double(v) - fps) < 0.002 {
            return CMTime(value: v, timescale: ts)
        }
        if fps == fps.rounded() { return CMTime(value: 1, timescale: Int32(fps)) }
        return CMTime(value: 1000, timescale: Int32((fps * 1000).rounded()))
    }

    func run(progress report: @escaping (Double, String) -> Void) async throws -> SmoothingResult {
        let measurement = MeasurementRun()
        var result = SmoothingResult()
        let source = try await openSource(job.input)
        let video = source.video
        result.sizeBefore = source.sizeBytes
        result.sourceFrameRate = video.frameRate
        result.targetFrameRate = job.frameRate
        result.hdrIntake = video.hdr.description
        result.hints += source.skipped
        if video.hdr.isHDR && video.hdr.mastering == nil {
            result.hints.append("Source carries no mastering display information in the container; taken from the bitstream if the decoder provides it")
        }
        let targetDuration = Self.frameDuration(job.frameRate)
        let sourceDuration = video.frameRate > 0 ? 1.0 / video.frameRate : 0
        let ratio = video.frameRate > 0 ? job.frameRate / video.frameRate : 2
        let imagesPerInterval = Int(ratio.rounded())
        if abs(ratio - Double(imagesPerInterval)) > 0.01 && job.mode == .lowLatency {
            throw SmoothingError.configuration(String(format: "lowLatency requires a whole-number ratio, %.3f -> %.3f is %.2f", video.frameRate, job.frameRate, ratio))
        }
        guard ratio > 1.01 else { throw SmoothingError.configuration(String(format: "Target frame rate %.3f is not higher than the source %.3f", job.frameRate, video.frameRate)) }

        let tenBit = video.bitDepth > 8
        let ycbcrFormat: OSType = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

        // Frame interpolator and pixel transfer
        let computer = try FrameInterpolator(width: video.width, height: video.height, mode: job.mode, imagesPerInterval: imagesPerInterval)
        if computer.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, tenBit {
            result.hints.append("Mode lowLatency computes in 8-bit YCbCr; computed intermediate frames lose 2 bits with HDR (banding possible)")
        }
        let forthMachine = try PixelTransfer(target: nil)
        let back = try PixelTransfer(target: video.hdr)
        var encoderPool: CVPixelBufferPool?
        let encoderAttr: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: ycbcrFormat, kCVPixelBufferWidthKey: video.width,
                                            kCVPixelBufferHeightKey: video.height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        guard CVPixelBufferPoolCreate(nil, nil, encoderAttr as CFDictionary, &encoderPool) == kCVReturnSuccess, let encoderPool else {
            throw SmoothingError.configuration("Encoder pool")
        }

        // Decoder
        var decoder: VTDecompressionSession?
        let decoderAttr: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: ycbcrFormat, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        var st = VTDecompressionSessionCreate(allocator: nil, formatDescription: video.format, decoderSpecification: nil,
                                              imageBufferAttributes: decoderAttr as CFDictionary, outputCallback: nil, decompressionSessionOut: &decoder)
        guard st == noErr, let decoder else { throw SmoothingError.vt("VTDecompressionSessionCreate", st) }
        defer { VTDecompressionSessionInvalidate(decoder) }

        // Encoder
        let sourceBitrate = (source.durationSeconds ?? 0) > 0 ? Double(source.sizeBytes) * 8 / source.durationSeconds! : 20e6
        let encoder = try Self.encoder(video: video, job: job, targetDuration: targetDuration, tenBit: tenBit, sourceBitrate: sourceBitrate, result: &result)
        defer { VTCompressionSessionInvalidate(encoder) }

        // Writer
        let url = URL(fileURLWithPath: job.output)
        let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mov" ? .mov : .mp4)
        // moov at the end: this lets dac3/dec3 be added afterwards without rewriting the file (MP4Fixup).
        writer.shouldOptimizeForNetworkUse = false
        // Passthrough needs a format hint; the real format descriptions come with the frames from the encoder.
        var hint: CMVideoFormatDescription?
        st = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: Int32(video.width), height: Int32(video.height),
                                            extensions: ColorSpace.formatExtensions(video.hdr) as CFDictionary, formatDescriptionOut: &hint)
        guard st == noErr, let hint else { throw SmoothingError.vt("Format hint", st) }
        let videoIntake = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)
        videoIntake.expectsMediaDataInRealTime = false
        videoIntake.mediaTimeScale = targetDuration.timescale
        guard writer.canAdd(videoIntake) else { throw SmoothingError.writer("Video track not possible") }
        writer.add(videoIntake)
        var audioIntakes: [AVAssetWriterInput] = []
        for s in source.audioTracks {
            let e = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: s.format)
            e.expectsMediaDataInRealTime = false
            if let l = s.language { e.languageCode = l.count == 2 ? Locale(identifier: l).language.languageCode?.identifier(.alpha3) ?? l : l }
            guard writer.canAdd(e) else {
                result.hints.append("Writer does not accept audio track \(s.codecShort)")
                continue
            }
            writer.add(e)
            audioIntakes.append(e)
        }
        guard writer.startWriting() else { throw SmoothingError.writer(writer.error?.localizedDescription ?? "startWriting") }
        writer.startSession(atSourceTime: .zero)

        let failure = ErrorBox()
        let startTime = StartTime()
        let limit = job.atMostSeconds

        // The writer pulls video and audio itself (requestMediaDataWhenReady); the blocks wait for more data.
        let finished = WriteQueue()
        let videoQueue = DispatchQueue(label: "writer.video")
        videoIntake.requestMediaDataWhenReady(on: videoQueue) {
            while videoIntake.isReadyForMoreMediaData {
                guard let sb = finished.fetch() else { videoIntake.markAsFinished(); return }
                if !videoIntake.append(sb) { failure.report(SmoothingError.writer("Video: \(writer.error.map { String(describing: $0 as NSError) } ?? "append")")); videoIntake.markAsFinished(); return }
            }
        }
        let audioQueues = source.audioTracks.map { _ in WriteQueue() }
        let audioCounter = Counter(count: audioIntakes.count)
        for (i, intake) in audioIntakes.enumerated() {
            let queue = audioQueues[i]
            intake.requestMediaDataWhenReady(on: DispatchQueue(label: "writer.audio.\(i)")) {
                let start = startTime.waitFor()
                while intake.isReadyForMoreMediaData {
                    guard let sb = queue.fetch() else { intake.markAsFinished(); return }
                    // Shift time to the output (output 0 = source time of the first frame)
                    var timing = CMSampleTimingInfo()
                    CMSampleBufferGetSampleTimingInfo(sb, at: 0, timingInfoOut: &timing)
                    let relative = timing.presentationTimeStamp.seconds - start
                    if relative < 0 { continue }
                    if let limit, relative > limit { continue }
                    timing.presentationTimeStamp = CMTime(seconds: relative, preferredTimescale: timing.presentationTimeStamp.timescale)
                    var copy: CMSampleBuffer?
                    guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr, let copy else { continue }
                    if !intake.append(copy) { failure.report(SmoothingError.writer("Audio track \(i): \(writer.error.map { String(describing: $0 as NSError) } ?? "append")")); intake.markAsFinished(); return }
                    audioCounter.increase(i)
                }
            }
        }

        // Decoder loop in the background: demux, decode, enqueue in display order
        let queue = FrameQueue(capacity: 12)
        let decoderThread = Thread {
            var firstTime: CMTime?
            do {
                readFile: while let p = try source.nextPacket() {
                    switch p {
                    case .audio(let i, let sb):
                        if i < audioQueues.count { audioQueues[i].create(sb) }
                    case .video(let sb):
                        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
                        if firstTime == nil { firstTime = pts }
                        if let limit, CMTimeSubtract(pts, firstTime!).seconds > limit + 0.5 { break readFile }
                        let st = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sb,
                                                                   flags: [._EnableAsynchronousDecompression, ._EnableTemporalProcessing],
                                                                   infoFlagsOut: nil) { status, _, image, time, _ in
                            guard status == noErr, let image else {
                                if status != noErr { queue.closeHandle(SmoothingError.vt("Decoding", status)) }
                                return
                            }
                            queue.create(image, time)
                        }
                        if st != noErr { throw SmoothingError.vt("VTDecompressionSessionDecodeFrame", st) }
                    }
                }
                VTDecompressionSessionFinishDelayedFrames(decoder)
                VTDecompressionSessionWaitForAsynchronousFrames(decoder)
                queue.closeHandle()
            } catch {
                queue.closeHandle(error)
            }
            for t in audioQueues { t.closeHandle() }
        }
        decoderThread.name = "decoder"
        decoderThread.stackSize = 4 << 20
        decoderThread.start()

        // Processing: form pairs, compute target frames, encode
        var targetIndex: Int64 = 0
        var before: (image: CVPixelBuffer, rgb: CVPixelBuffer, time: Double)?
        var start: Double?
        var lastSourceTime: Double?
        var hdrFromBitstream: HDRMetadata?
        var lastReported = Date.distantPast
        let total = limit.map { min($0, source.durationSeconds ?? $0) } ?? source.durationSeconds

        func encode(_ image: CVPixelBuffer, index: Int64) throws {
            let pts = CMTimeMultiply(targetDuration, multiplier: Int32(index))
            let st = VTCompressionSessionEncodeFrame(encoder, imageBuffer: image, presentationTimeStamp: pts, duration: targetDuration,
                                                     frameProperties: nil, infoFlagsOut: nil) { status, _, sb in
                if status != noErr { failure.report(SmoothingError.vt("Encoding", status)) } else if let sb { finished.create(sb) }
            }
            guard st == noErr else { throw SmoothingError.vt("VTCompressionSessionEncodeFrame", st) }
            try failure.check()
        }

        var firstPair = true
        while let (image, timeRaw) = try queue.fetch(atLeast: 1) {
            result.sourceImages += 1
            var time = timeRaw.seconds
            if start == nil { start = time; startTime.set(time) }
            // Matroska timestamps are rounded to 1 ms: snap them to the frame grid if they are close
            if let l = lastSourceTime, sourceDuration > 0, abs(time - (l + sourceDuration)) < sourceDuration / 4 { time = l + sourceDuration }
            lastSourceTime = time
            if hdrFromBitstream == nil, let md = CVBufferCopyAttachment(image, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data {
                var h = video.hdr
                h.mastering = HDRMetadata.MasteringDisplay(seiPayload: md)
                if let cl = CVBufferCopyAttachment(image, kCVImageBufferContentLightLevelInfoKey, nil) as? Data { h.lightLevel = HDRMetadata.LightLevel(seiPayload: cl) }
                hdrFromBitstream = h
                if video.hdr.mastering == nil, let m = h.mastering {
                    VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_MasteringDisplayColorVolume, value: m.seiPayload as CFData)
                    if let l = h.lightLevel { VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_ContentLightLevelInfo, value: l.seiPayload as CFData) }
                }
            }
            // Convert to RGB (or 8-bit) for the interpolator
            let rgb = try computer.newSourceImage()
            try forthMachine.transfer(image, after: rgb)

            if let v = before {
                // All target frames with v.time <= t < time
                var phases: [Float] = []
                var indices: [Int64] = []
                while true {
                    let t = start! + Double(targetIndex) * targetDuration.seconds
                    if t >= time - 1e-6 { break }
                    let phase = (t - v.time) / (time - v.time)
                    if phase < 0.02 {
                        try encode(v.image, index: targetIndex)   // source frame unchanged
                    } else {
                        phases.append(Float(phase)); indices.append(targetIndex)
                    }
                    targetIndex += 1
                    result.targetImages += 1
                }
                if !phases.isEmpty {
                    if let n = computer.fixedPhases, phases.count != n {
                        throw SmoothingError.configuration("lowLatency: \(phases.count) intermediate frames instead of \(n) in one interval (irregular source)")
                    }
                    let between = try await computer.compute(before: (v.rgb, CMTime(seconds: v.time, preferredTimescale: 1_000_000_000)),
                                                              after: (rgb, CMTime(seconds: time, preferredTimescale: 1_000_000_000)),
                                                              phases: phases, first: firstPair)
                    firstPair = false
                    for (z, i) in zip(between, indices) {
                        var y: CVPixelBuffer?
                        guard CVPixelBufferPoolCreatePixelBuffer(nil, encoderPool, &y) == kCVReturnSuccess, let y else { throw SmoothingError.configuration("Encoder pool empty") }
                        try back.transfer(z, after: y)
                        try encode(y, index: i)
                        result.interpolated += 1
                    }
                }
            }
            before = (image, rgb, time)
            if Date().timeIntervalSince(lastReported) > 0.5 {
                lastReported = Date()
                let fraction = total.map { min(1, (time - start!) / $0) } ?? 0
                report(fraction, String(format: "Frame %d -> %d, %.1f source frames/s, %.1f target frames/s, %d encoded waiting", result.sourceImages, result.targetImages,
                                     Double(result.sourceImages) / measurement.wallSeconds, Double(result.targetImages) / measurement.wallSeconds, finished.count))
            }
        }
        // Output the last source frame
        if let v = before {
            try encode(v.image, index: targetIndex)
            targetIndex += 1
            result.targetImages += 1
            result.movieSeconds = v.time - (start ?? v.time) + (sourceDuration > 0 ? sourceDuration : targetDuration.seconds)
        } else {
            startTime.set(0)
        }
        computer.stop()
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        try failure.check()
        finished.closeHandle()
        for t in audioQueues { t.closeHandle() }
        await writer.finishWriting()
        try failure.check()
        if writer.status == .failed { throw SmoothingError.writer(writer.error?.localizedDescription ?? "finishWriting") }

        if source.audioTracks.contains(where: { $0.box != nil }) {
            do {
                let n = try MP4Fixup.audioBoxesBackfill(path: job.output, boxes: source.audioTracks.prefix(audioIntakes.count).map(\.box))
                if n > 0 { result.hints.append("\(n) configuration boxes (dac3/dec3) added") }
            } catch {
                result.hints.append("\(error)")
            }
        }
        for (i, s) in source.audioTracks.enumerated() where i < audioIntakes.count {
            result.hints.append("Audio \(s.codecShort) \(s.channels) channels\(s.language.map { " (\($0))" } ?? ""): \(audioCounter.value(i)) packets copied")
        }
        result.wallSeconds = measurement.wallSeconds
        result.cpuSeconds = measurement.cpuSeconds
        result.sizeAfter = (try? FileManager.default.attributesOfItem(atPath: job.output)[.size] as? Int) ?? 0
        if let h = hdrFromBitstream, video.hdr.mastering == nil { result.hdrIntake += "\n  (from the bitstream) " + h.description.replacingOccurrences(of: "\n", with: "\n  ") }
        result.hdrOutcome = (try? await Check.hdrShort(path: job.output)) ?? "not readable"
        report(1, "done")
        return result
    }

    static func encoder(video: Videoinfo, job: SmoothingJob, targetDuration: CMTime, tenBit: Bool, sourceBitrate: Double, result: inout SmoothingResult) throws -> VTCompressionSession {
        var s: VTCompressionSession?
        let spec: [CFString: Any] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(video.width), height: Int32(video.height), codecType: kCMVideoCodecType_HEVC,
                                            encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == noErr, let s else { throw SmoothingError.vt("VTCompressionSessionCreate", st) }
        var properties: [CFString: Any] = [
            kVTCompressionPropertyKey_ProfileLevel: tenBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_RealTime: false,
            kVTCompressionPropertyKey_AllowFrameReordering: true,
            kVTCompressionPropertyKey_AllowTemporalCompression: true,
            kVTCompressionPropertyKey_MaximizePowerEfficiency: false,
            kVTCompressionPropertyKey_ExpectedFrameRate: job.frameRate,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: Int(job.frameRate.rounded()) * 2,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2.0,
            kVTCompressionPropertyKey_HDRMetadataInsertionMode: kVTHDRMetadataInsertionMode_Auto,
            kVTCompressionPropertyKey_ColorPrimaries: ColorSpace.primaries(video.hdr.primaries),
            kVTCompressionPropertyKey_TransferFunction: ColorSpace.transfer(video.hdr.transfer),
            kVTCompressionPropertyKey_YCbCrMatrix: ColorSpace.matrix(video.hdr.matrix),
        ]
        if let m = video.hdr.mastering { properties[kVTCompressionPropertyKey_MasteringDisplayColorVolume] = m.seiPayload as CFData }
        if let l = video.hdr.lightLevel { properties[kVTCompressionPropertyKey_ContentLightLevelInfo] = l.seiPayload as CFData }
        var supported: CFDictionary?
        VTSessionCopySupportedPropertyDictionary(s, supportedPropertyDictionaryOut: &supported)
        let canQuality = (supported as? [CFString: Any])?[kVTCompressionPropertyKey_Quality] != nil
        if let q = job.quality, canQuality {
            properties[kVTCompressionPropertyKey_Quality] = Float(max(1, min(100, q))) / 100
            result.encoderSetting = "HEVC \(tenBit ? "Main10" : "Main"), Quality \(q)/100"
        } else {
            if job.quality != nil, !canQuality { result.hints.append("Encoder does not support kVTCompressionPropertyKey_Quality, using bitrate instead of quality") }
            // Default: 1.6 x the source's total bitrate (intermediate frames are cheap as B-frames), at least 4 Mbit/s,
            // capped by resolution (2160p 40, 1080p 16, below that 8 Mbit/s), see docs/converter.md 3
            let cap = video.width * video.height > 1920 * 1088 ? 40e6 : video.width * video.height > 1280 * 720 ? 16e6 : 8e6
            let bitrate = job.bitrateMbit.map { $0 * 1e6 } ?? min(cap, max(4e6, sourceBitrate * 1.6))
            properties[kVTCompressionPropertyKey_AverageBitRate] = Int(bitrate)
            properties[kVTCompressionPropertyKey_DataRateLimits] = [Int(bitrate * 2 / 8), 1] as CFArray
            result.encoderSetting = String(format: "HEVC %@, %.1f Mbit/s average", tenBit ? "Main10" : "Main", bitrate / 1e6)
        }
        let pst = VTSessionSetProperties(s, propertyDictionary: properties as CFDictionary)
        guard pst == noErr else { throw SmoothingError.vt("VTSessionSetProperties", pst) }
        VTCompressionSessionPrepareToEncodeFrames(s)
        return s
    }
}
#endif
