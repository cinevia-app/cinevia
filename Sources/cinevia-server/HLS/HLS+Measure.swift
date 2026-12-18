import ArgumentParser
import CineviaCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// `cinevia-server hls-measure`: build HLS segments of a file the way the server delivers them (index, two passes
/// per segment, data in pieces), and measure time, throughput, CPU and peak memory along the way (server task 69,
/// requirement 6). Only reads; writes nothing, not even a sidecar. Two calls side by side measure two streams.
///
///     cinevia-server hls-measure /mnt/raid2/film-sicherung/archiv/the-odyssey-uhd/the-odyssey-uhd.img --playlist 800 --from 600 --segments 50  // language-check: german-data
///
/// Without `--real-time` as fast as possible (throughput and CPU per Mbit/s), with `--real-time` at playback pace (each
/// segment only when the player needs it, with a buffer of three segments like AVPlayer): then what counts is whether each segment
/// is done in time.
struct HLSMeasure: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "hls-measure",
                                                    abstract: "Build HLS segments of a file and measure time, throughput, CPU and memory (read-only).")

    @Argument(help: "MKV, TS/M2TS or Blu-ray disc image (.iso/.img).") var file: String
    @Option(help: "Playlist in the disc image (800 for 00800.mpls); if omitted, the longest.") var playlist: Int?
    @Option(name: .customLong("from"), help: "Start at this segment.") var fromPoint: Int = 0
    @Option(help: "This many segments (0 = to the end).") var segments: Int = 20
    @Flag(help: "Also build the audio tracks (per segment after the video).") var audio = false
    @Flag(help: "At playback pace instead of as fast as possible.") var realTime = false

    func run() async throws {
        let l = try LocalFile(path: file)
        let start = Timekeeper.now
        let i: HLS.Index
        if file.lowercased().hasSuffix(".iso") || file.lowercased().hasSuffix(".img") {
            let number: Int
            if let playlist { number = playlist } else {
                let disc = try await BlurayDisc.open(try await DiscImageFiles.openFile(try await DiscImage.openFile(l)))
                guard let h = disc.mainPlaylist, let n = Int(h.name.prefix { $0 != "." }) else { throw ValidationError("no main playlist") }
                number = n
            }
            i = try await HLS.discImageIndex(l, playlist: number)
        } else {
            i = try await HLS.index(l)
        }
        let duration = Double(i.ns(i.sections.last!.end - i.sections.first!.start)) / 1e9
        print("Index: \(i.sections.count) segments, \(Self.number(duration)) s, \(Timekeeper.ms(since: start)) ms; video \(i.videoCodecs); audio "
              + (i.audio.isEmpty ? "none that HLS carries" : i.audio.map { "\($0.track.number) \($0.codecs) \($0.track.language)" }.joined(separator: ", ")))
        if let b = HLS.bandwidth(i) { print("BANDWIDTH \(b.peak / 1000) kbit/s (peak), AVERAGE-BANDWIDTH \(b.medium / 1000) kbit/s") }

        let to = segments == 0 ? i.sections.count : min(i.sections.count, fromPoint + segments)
        guard fromPoint < to else { throw ValidationError("--from \(fromPoint) is past the last segment (\(i.sections.count))") }
        let prefixes = ["v"] + (audio ? i.audio.map { "a\($0.track.number)" } : [])
        let cpu0 = Self.cpu(), beginning = Timekeeper.now
        var bytes = 0, longest = 0.0, tooLate = 0, playTime = 0.0
        let t0 = Double(i.ns(i.sections[fromPoint].start)) / 1e9
        for n in fromPoint..<to {
            let a = i.sections[n]
            let segDuration = Double(i.ns(a.end - a.start)) / 1e9
            if realTime {
                // needed when playback is three segments before this one (buffer), measured from the first
                let due = max(0, Double(i.ns(a.start)) / 1e9 - t0 - 3 * 6)
                let now = Double(Timekeeper.now - beginning) / 1e9
                if due > now { try await Task.sleep(nanoseconds: UInt64((due - now) * 1e9)) }
            }
            let s = Timekeeper.now
            var segBytes = 0
            for p in prefixes {
                let stream = try await HLS.segmentStream(i, p, n, l)
                segBytes += stream.header.count
                try await stream.data { segBytes += $0.count }
            }
            let sec = Double(Timekeeper.now - s) / 1e9
            bytes += segBytes
            longest = max(longest, sec)
            playTime += segDuration
            if realTime, sec > segDuration { tooLate += 1 }
            print("  \(n): \(Self.number(segDuration)) s, \(segBytes / 1000) kB, \(Self.number(Double(segBytes) * 8 / segDuration / 1e6)) Mbit/s in the stream, "
                  + "built in \(Int(sec * 1000)) ms (\(Self.number(segDuration / max(sec, 1e-6))) x real time)")
        }
        let wall = Double(Timekeeper.now - beginning) / 1e9
        let cpu = Self.cpu() - cpu0
        print("Total: \(to - fromPoint) segments, \(Self.number(playTime)) s playing time, \(bytes / 1_000_000) MB in \(Self.number(wall)) s"
              + " = \(Self.number(Double(bytes) / 1_048_576 / wall)) MiB/s (\(Self.number(Double(bytes) * 8 / playTime / 1e6)) Mbit/s needed)")
        print("CPU \(Self.number(cpu)) s (\(Int(cpu / wall * 100)) % of one core), longest segment \(Int(longest * 1000)) ms, peak memory \(Self.rssMB()) MB"
              + (realTime ? ", too late \(tooLate)" : ""))
    }

    static func number(_ d: Double) -> String { String(format3: (d * 10).rounded() / 10) }

    /// User and system time of the process in seconds.
    static func cpu() -> Double {
        var r = rusage()
        #if canImport(Glibc)
        getrusage(Int32(RUSAGE_SELF.rawValue), &r)   // Glibc: Enum __rusage_who
        #else
        getrusage(RUSAGE_SELF, &r)
        #endif
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
    }

    /// Peak memory used (RSS) in MB; Linux counts `ru_maxrss` in KiB, macOS in bytes.
    static func rssMB() -> Int {
        var r = rusage()
        #if canImport(Glibc)
        getrusage(Int32(RUSAGE_SELF.rawValue), &r)   // Glibc: Enum __rusage_who
        #else
        getrusage(RUSAGE_SELF, &r)
        #endif
        #if canImport(Darwin)
        return Int(r.ru_maxrss) / 1_048_576
        #else
        return Int(r.ru_maxrss) / 1024
        #endif
    }
}
