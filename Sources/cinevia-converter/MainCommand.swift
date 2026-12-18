import ArgumentParser
import Foundation

/// The optional converter: runs on a powerful machine, never on the Pi (docs/analyse.md 3, docs/converter.md).
/// Commands, the Matroska reader and HDR metadata are platform-neutral; decoding, smoothing and encoding
/// need VideoToolbox and exist only on macOS.
@main
struct MainCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cinevia-converter",
        abstract: "Converter: motion smoothing, audio conversion and a service for server jobs.",
        version: Version.number,
        subcommands: [Smooth.self, Show.self, CheckCommand.self, Serve.self]
    )

    /// Entry point: old command lines (before 2.0.0) are rewritten by `LegacyV1` first.
    static func main() async {
        do {
            var command = try parseAsRoot(LegacyV1.arguments(Array(CommandLine.arguments.dropFirst())))
            if var c = command as? AsyncParsableCommand { try await c.run() } else { try command.run() }
        } catch {
            exit(withError: error)
        }
    }
}

enum SmoothingMode: String, ExpressibleByArgument, CaseIterable {
    /// VTFrameRateConversion with optical flow (macOS 15.4), arbitrary intermediate phases, 16-bit RGB.
    case highQuality
    /// VTLowLatencyFrameInterpolation (macOS 26), doubling only, 8-bit YCbCr.
    case lowLatency
}

enum TargetCodec: String, ExpressibleByArgument, CaseIterable {
    case hevc
}

struct Smooth: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "smooth",
        abstract: "Compute intermediate frames and write them as a second version (HEVC Main10, MP4)."
    )

    @Argument(help: "Input (Matroska .mkv; MP4/MOV via AVFoundation).") var input: String
    @Argument(help: "Output (.mp4).") var output: String
    @Option(help: "Target frame rate, e.g. 59.94 or 60.") var frameRate: Double = 59.94
    @Option(help: "highQuality (optical flow) or lowLatency (doubling only).") var mode: SmoothingMode = .highQuality
    @Option(help: "Target codec (currently only hevc).") var codec: TargetCodec = .hevc
    @Option(help: "Quality 1-100 (kVTCompressionPropertyKey_Quality), otherwise bitrate.") var quality: Int?
    @Option(help: "Average video bitrate in Mbit/s (default: 1.6 x source).") var bitrateMbit: Double?
    @Option(help: "Process only the first n seconds (for measuring).") var seconds: Double?
    @Flag(help: "Overwrite an existing output.") var overwrite = false

    func run() async throws {
        #if os(macOS)
        guard #available(macOS 15.4, *) else {
            throw ValidationError("Motion smoothing requires macOS 15.4 or later (VTFrameRateConversionConfiguration).")
        }
        if overwrite { try? FileManager.default.removeItem(atPath: output) }
        guard !FileManager.default.fileExists(atPath: output) else {
            throw ValidationError("Output already exists: \(output) (--overwrite)")
        }
        let job = SmoothingJob(input: input, output: output, frameRate: frameRate, mode: mode,
                                        quality: quality, bitrateMbit: bitrateMbit, atMostSeconds: seconds)
        let result = try await Smoothing(job).run { progress, message in
            FileHandle.standardError.write(Data(String(format: "\r%5.1f %%  %@", progress * 100, message).utf8))
        }
        FileHandle.standardError.write(Data("\n".utf8))
        print(result.report)
        #else
        throw ValidationError("Smoothing is only available on macOS (VideoToolbox).")
        #endif
    }
}

struct Show: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Tracks and HDR information of a Matroska file.")
    @Argument var input: String

    func run() throws {
        let m = try MatroskaFile(path: input)
        print("File: \(input)  size: \(MeasurementRun.size(m.data.count))")
        if let d = m.durationSeconds { print(String(format: "Duration: %.3f s", d)) }
        if let t = m.title { print("Title: \(t)") }
        for s in m.tracks {
            var z = "Track \(s.number) \(s.kind) \(s.codecId) [\(s.codecShort)]"
            if let l = s.language { z += " \(l)" }
            if s.isVideo {
                z += " \(s.width)x\(s.height)"
                if let d = s.standardDurationNs, d > 0 { z += String(format: " %.3f fps", 1e9 / Double(d)) }
            }
            if s.isAudio { z += " \(Int(s.sampleRate)) Hz, \(s.channels) channels" }
            if let cp = s.codecPrivate { z += ", CodecPrivate \(cp.count) B" }
            print(z)
            if s.isVideo { print("  " + HDRMetadata(matroska: s.color).description) }
        }
        var count: [UInt64: Int] = [:], bytes: [UInt64: Int] = [:], key = 0
        var first: Int64?, last: Int64 = 0
        try m.packets { p in
            count[p.track, default: 0] += 1
            bytes[p.track, default: 0] += p.data.count
            if first == nil { first = p.timeNs }
            last = max(last, p.timeNs)
            if p.key, m.tracks.first(where: { $0.number == p.track })?.isVideo == true { key += 1 }
            return true
        }
        for s in m.tracks {
            let n = count[s.number] ?? 0
            var z = "Track \(s.number): \(n) packets, \(MeasurementRun.size(bytes[s.number] ?? 0))"
            if s.isVideo { z += ", \(key) keyframes" }
            if let d = m.durationSeconds, d > 0 { z += String(format: ", %.2f MBit/s", Double(bytes[s.number] ?? 0) * 8 / d / 1e6) }
            print(z)
        }
        print(String(format: "Timestamps %.3f s to %.3f s", Double(first ?? 0) / 1e9, Double(last) / 1e9))
    }
}

struct CheckCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "check", abstract: "Read tracks, frame rate and HDR metadata of an MP4/MOV output (AVFoundation).")
    @Argument var file: String
    @Flag(help: "Decode and count all frames.") var count = false

    func run() async throws {
        #if os(macOS)
        print(try await Check.report(path: file, count: count))
        #else
        throw ValidationError("Checking is only available on macOS (AVFoundation).")
        #endif
    }
}
