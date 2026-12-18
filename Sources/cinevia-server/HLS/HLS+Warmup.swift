import NIOConcurrencyHelpers

/// Warmup of an HLS stream (server session 46, task 40 item 2, docs/server.md, section on HLS start under load).
///
/// Run 42 on the Pi: under outside load (GitLab, iowait 62 %) the second audio segment at the start took 11.35 s. The server
/// reads a segment in windows of 1 MiB, one after the other; under outside load each window waits separately in the
/// disk queue. At the start the player has no buffer; the viewer sees each of these waits.
///
/// A warmup starts with the first request of a stream (file, playlist, angle, viewer: `key`) after `pause` seconds without
/// a request, with every jump (seeking) and, if so far only the master or playlists were fetched, with the first
/// request after `seconds` have passed (since server session 48, run 45), and ends as soon as `segments` video and `segments` audio segments are delivered,
/// at the latest after `seconds`. Meanwhile:
/// - the server requests the range of each segment and of the next one in advance (`Speakable`: the disk gets
///   everything at once instead of window by window);
/// - background reading pauses completely (technical data, header sums, checksums; `ReadThrottle.warmupActive`) instead of
///   continuing at 2 or 8 MiB/s;
/// - segments of other streams that are already running wait before reading until the warmup is over, at most
///   `precedenceAtMost` seconds (they have a buffer in the player, the warming-up one does not).
///
/// What is measured is the time from the start to the first delivered video and audio segment (`cinevia_hls_warmup_*`);
/// above `slow` seconds the server writes a log line.
final class Warmup: Sendable {
    static let seconds: Double = 10
    static let segments = 3
    /// This long without a request, then the next one starts a new warmup (like `LoadStatus.streamTail`).
    static let pause: Double = 20
    static let slow: Double = 2
    static let precedenceAtMost: Double = 2
    /// The warmup does not track more streams than this (the oldest one drops out).
    static let atMostStreams = 16

    enum Kind: Sendable, Equatable { case video, audio, otherwise }

    struct Status: Sendable, Equatable {
        var warmups: UInt64 = 0
        /// Warmups that took longer than `slow` to reach the first video and audio segment.
        var slow: UInt64 = 0
        var lastMs: Int?
        var maxMs = 0
        var sumMs: UInt64 = 0
        /// Fully measured warmups (for the average).
        var measured: UInt64 = 0
        /// Seconds that segments of running streams waited because of a warmup.
        var precedenceWaited: Double = 0
        var active = 0
    }

    /// Outcome of a finished warmup, for the log line.
    struct Outcome: Sendable, Equatable {
        var stream: String
        var seconds: Double
        var longest: String
        var longestSeconds: Double
    }

    private struct MediaStream {
        var beginning: Double
        var latest: Double
        var video = 0, audio = 0
        var videoDone = false, audioDone = false
        var measured = false
        var last: [String: Int] = [:]
        var longest = ""
        var longestSeconds = 0.0
    }

    private let state = NIOLockedValueBox((streams: [String: MediaStream](), snapshot: Status()))
    private let clock: @Sendable () -> Double
    private let sleepFor: @Sendable (Double) async -> Void

    init(clock: @escaping @Sendable () -> Double = { RequestLimit.clock() },
         sleepFor: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(for: .seconds(s)) }) {
        self.clock = clock
        self.sleepFor = sleepFor
    }

    static func kind(_ prefix: String) -> Kind { prefix == "v" ? .video : prefix.hasPrefix("a") ? .audio : .otherwise }

    /// Key of a stream: file, playlist, angle and the viewer (token and peer). Without the viewer,
    /// two devices playing the same file at different positions counted as *one* stream that jumped on every
    /// request (local soak, server session 49: v-26, v-28, v-6, v-9 within 21 s): every request started a
    /// new warmup with read-ahead, made other streams wait for precedence and reported "slow".
    static func key(file: String, playlist: String?, angle: String, token: Int64?, address: String) -> String {
        "\(file)|\(playlist ?? "")|\(angle)|\(token.map(String.init) ?? "-")|\(address)"
    }

    private static func inWarmup(_ s: MediaStream, _ now: Double) -> Bool {
        now - s.beginning < seconds && (s.video < segments || s.audio < segments)
    }

    /// A request of the stream arrives (`number` for segments). Returns whether it belongs to the warmup.
    @discardableResult
    func request(_ stream: String, prefix: String = "", number: Int? = nil) -> Bool {
        let now = clock()
        return state.withLockedValue { z in
            var s = z.streams[stream] ?? MediaStream(beginning: now, latest: -.infinity)
            var new = now - s.latest > Self.pause
            if let n = number, let l = s.last[prefix], n < l || n > l + 2 { new = true }
            // Only the master or playlists were fetched (detail page, check tool) and the window is over: the player
            // only starts now (run 45: 18.4 s "slow" measured and no precedence, because S71 read master.m3u8 beforehand)
            if s.last.isEmpty, now - s.beginning >= Self.seconds { new = true }
            if new {
                s = MediaStream(beginning: now, latest: now)
                z.snapshot.warmups &+= 1
            }
            s.latest = now
            if let n = number { s.last[prefix] = n }
            z.streams[stream] = s
            if z.streams.count > Self.atMostStreams, let old = z.streams.min(by: { $0.value.latest < $1.value.latest })?.key {
                z.streams[old] = nil
            }
            return Self.inWarmup(s, now)
        }
    }

    /// A part of the stream has been delivered (`since`: start of the request). Returns the outcome when this means the first
    /// video and audio segment of the warmup are there (once per warmup).
    func delivered(_ stream: String, prefix: String, name: String, since: Double) -> Outcome? {
        let now = clock()
        return state.withLockedValue { z -> Outcome? in
            guard var s = z.streams[stream], since >= s.beginning else { return nil }
            defer { z.streams[stream] = s }
            if Self.inWarmup(s, now) || !s.measured, now - since > s.longestSeconds {
                s.longest = name
                s.longestSeconds = now - since
            }
            switch Self.kind(prefix) {
            case .video: s.video += 1; s.videoDone = true
            case .audio: s.audio += 1; s.audioDone = true
            case .otherwise: break
            }
            guard !s.measured, s.videoDone, s.audioDone else { return nil }
            s.measured = true
            let d = now - s.beginning, ms = Int((d * 1000).rounded())
            z.snapshot.lastMs = ms
            z.snapshot.maxMs = max(z.snapshot.maxMs, ms)
            z.snapshot.sumMs &+= UInt64(ms)
            z.snapshot.measured &+= 1
            if d > Self.slow { z.snapshot.slow &+= 1 }
            return Outcome(stream: stream, seconds: d, longest: s.longest, longestSeconds: s.longestSeconds)
        }
    }

    /// Is a warmup running right now (other than that of `except`)?
    func active(except: String? = nil) -> Bool {
        let now = clock()
        return state.withLockedValue { z in z.streams.contains { $0.key != except && Self.inWarmup($0.value, now) } }
    }

    /// Before reading a segment that does not belong to the warmup: wait while another stream is warming up,
    /// at most `precedenceAtMost`. Returns the time waited.
    @discardableResult
    func precedence(_ stream: String) async -> Double {
        let beginning = clock()
        while active(except: stream), clock() - beginning < Self.precedenceAtMost {
            await sleepFor(0.05)
        }
        let w = clock() - beginning
        if w > 0 { state.withLockedValue { $0.snapshot.precedenceWaited += w } }
        return w
    }

    func currentSnapshot() -> Status {
        let now = clock()
        return state.withLockedValue { z in
            var s = z.snapshot
            s.active = z.streams.values.filter { Self.inWarmup($0, now) }.count
            return s
        }
    }
}
