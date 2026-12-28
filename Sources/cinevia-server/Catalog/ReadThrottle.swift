import CineviaCore
import NIOConcurrencyHelpers
import NIOPosix

/// Background read rate while a stream is running (server session 36, job 30 item 3,
/// docs/server.md, section on gentle scanning).
///
/// Tech reading, header checksums and checksums go through this throttle. If no stream is running, the server reads
/// as fast as the disk can. If one is running (`LoadStatus.streamRunning`: media request in the last 20 s),
/// background reading may together use at most `rate` bytes per second; every read costs
/// an additional `searchCost` bytes, because on a spinning disk the head movement is more expensive than the bytes
/// (tech of a disc image: many small reads across the file). The accounting is a bucket with
/// virtual time: every read pushes `freeSpace` back by its cost; if `freeSpace` lies more than `leadIn`
/// seconds in the future, the reader waits for the rest. When the stream ends, the debt expires.
///
/// High load from other programs (`LoadPressure`, server session 43, finer in 44): with a stream,
/// `rateOnLast` (2 MiB/s) applies instead of `rate`; without a stream only the mild level `rateWithoutStream` (16 MiB/s) instead of unthrottled. Reading happens on the threads of
/// `Background` with low priority if the throttle has some (`inBackground`).
///
/// Replaces the pause "as long as the read" per file or chunk (since server session 17): it throttled a
/// large file only after reading, and a checksum only to half the disk rate.
final class ReadThrottle: Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case tech, headerChecksum = "header_checksum", checksum, integrity
    }

    /// Counters since startup (for `GET /metrics`).
    struct Status: Sendable, Equatable {
        var bytes: [Kind: UInt64] = [:]
        var reads: [Kind: UInt64] = [:]
        /// Seconds that background reading waited because of a stream or high load.
        var waited: Double = 0
        /// Of these, under high load (with or without a stream).
        var waitedLast: Double = 0
        /// Reads counted under high load.
        var readsLast: UInt64 = 0
        /// Seconds that background reading rested completely because an HLS stream was starting (part of `waited`).
        var waitedWarmup: Double = 0
    }

    /// 8 MiB/s: two streams at 40 Mbit/s need 10 MB/s, a UHD Blu-ray up to 16 MB/s; a single
    /// disk on the Pi reads around 100 MB/s sequentially, but only about 100 reads per second. With 8 MiB/s and
    /// 512 KiB per read, the stream keeps at least three quarters of the disk (measurement in docs/server.md).
    static let rateOnStream: Double = 8 * 1_048_576
    static let searchCostOnStream: Double = 512 * 1024
    /// 2 MiB/s when a stream is running and the load is high: then the stream already shares the disk with
    /// other readers, and every background read costs it more (2 MiB/s at 512 KiB per read: at most
    /// four head movements per second).
    static let rateOnLastAndStream: Double = 2 * 1_048_576
    /// 16 MiB/s when no stream is running but other programs load the disk (server session 44): nothing of our own
    /// to protect, just consideration. One sixth of a disk on the Pi; a 50 GB disc image is thus fully
    /// checksummed in 53 minutes (with 8 MiB/s as in session 43: 1 h 46 min, and on the owner's Pi that was almost always the case).
    static let rateWithoutStreamOnLast: Double = 16 * 1_048_576

    let rate: Double
    let rateOnLast: Double
    /// Without a stream under high external load (mild level).
    let rateWithoutStream: Double
    /// Low-priority threads for the reading itself; nil (tests): on the calling thread.
    let backdrop: Background?
    let searchCost: Double
    /// This many seconds of lead the reading may have before it waits (do not throttle small reads individually).
    let leadIn: Double
    /// Asks whether a stream is running; without one (before listening, first scan at startup) never.
    private let streamQuestion: NIOLockedValueBox<Callback<@Sendable () -> Bool>?>
    /// Asks whether the machine's load is high (`LoadPressure.high`); without one never.
    private let lastQuestion: NIOLockedValueBox<Callback<@Sendable () -> Bool>?>
    /// Asks whether an HLS stream is currently starting (`Warmup.active`, server session 46); then reading rests completely.
    private let warmupQuestion = NIOLockedValueBox<Callback<@Sendable () -> Bool>?>(nil)
    /// Longest rest per read (a warmup lasts at most `Warmup.seconds`; after that the rate applies again).
    static let warmupAtMost = Warmup.seconds
    /// Asks whether someone is watching (`streamRunning` also counts converters); without one, every stream is playback.
    private let playbackQuestion = NIOLockedValueBox<Callback<@Sendable () -> Bool>?>(nil)
    private let clock: @Sendable () -> Double
    private let sleepFor: @Sendable (Double) async -> Void
    private let state = NIOLockedValueBox((freeSpace: 0.0, snapshot: Status()))

    init(rate: Double = ReadThrottle.rateOnStream, rateOnLast: Double? = nil, rateWithoutStream: Double? = nil, searchCost: Double = ReadThrottle.searchCostOnStream,
         leadIn: Double = 0.25, backdrop: Background? = nil,
         streamRunning: (@Sendable () -> Bool)? = nil, lastHigh: (@Sendable () -> Bool)? = nil,
         clock: @escaping @Sendable () -> Double = { RequestLimit.clock() },
         sleepFor: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(for: .seconds(s)) }) {
        self.rate = rate
        self.rateOnLast = rateOnLast ?? rate * (Self.rateOnLastAndStream / Self.rateOnStream)
        self.rateWithoutStream = rateWithoutStream ?? rate * (Self.rateWithoutStreamOnLast / Self.rateOnStream)
        self.backdrop = backdrop
        self.lastQuestion = NIOLockedValueBox(lastHigh.map(Callback.init))
        self.searchCost = searchCost
        self.leadIn = leadIn
        self.streamQuestion = NIOLockedValueBox(streamRunning.map(Callback.init))
        self.clock = clock
        self.sleepFor = sleepFor
    }

    /// After a read of `bytes` bytes: count and, if a stream is running or the load is high, wait
    /// until the rate fits again (stream: `rate`, stream and load: `rateOnLast`, load only: `rateWithoutStream`).
    /// `follows`: the read continues from the previous one of the same file (no head movement, no search cost).
    /// Returns the time waited (0 without stream and without load).
    @discardableResult
    func read(_ bytes: Int, _ kind: Kind, follows: Bool = false) async -> Double {
        let idle = await warmupAwait()
        var running = streamQuestion.withLockedValue { $0 }?.call() ?? false
        var high = lastQuestion.withLockedValue { $0 }?.call() ?? false
        // Only a converter is fetching: the check for damaged files continues as next to other programs
        if running, kind == .integrity, playbackQuestion.withLockedValue({ $0 })?.call() == false { running = false; high = true }
        let now = clock()
        let r = running ? (high ? rateOnLast : rate) : (high ? rateWithoutStream : 0)
        let waitFor = state.withLockedValue { z -> Double in
            z.snapshot.bytes[kind, default: 0] &+= UInt64(max(0, bytes))
            z.snapshot.reads[kind, default: 0] &+= 1
            if high { z.snapshot.readsLast &+= 1 }
            guard r > 0 else { z.freeSpace = now; return 0 }
            z.freeSpace = max(z.freeSpace, now) + (Double(max(0, bytes)) + (follows ? 0 : searchCost)) / r
            let w = z.freeSpace - now - leadIn
            guard w > 0 else { return 0 }
            z.snapshot.waited += w
            if high { z.snapshot.waitedLast += w }
            return w
        }
        if waitFor > 0 { await sleepFor(waitFor) }
        return waitFor + idle
    }

    /// If an HLS stream is starting, background reading waits until the warmup is over (in steps of 0.25 s,
    /// at most `warmupAtMost`). The warmup counts as a stream anyway, so afterwards the rate with stream applies.
    private func warmupAwait() async -> Double {
        guard let question = warmupQuestion.withLockedValue({ $0 }), question.call() else { return 0 }
        let beginning = clock()
        repeat { await sleepFor(0.25) } while question.call() && clock() - beginning < Self.warmupAtMost
        let w = clock() - beginning
        state.withLockedValue { z in
            z.snapshot.waited += w
            z.snapshot.waitedWarmup += w
            // the debt from before the rest does not expire, but the rest counts as paid
            z.freeSpace = max(z.freeSpace, clock())
        }
        return w
    }

    /// Supply the stream query later (startup: the throttle already counts during the first scan, the services come later).
    func streamRunning(_ question: @escaping @Sendable () -> Bool) { streamQuestion.withLockedValue { $0 = Callback(question) } }

    /// Supply the query whether someone is watching later (services, like `streamRunning`).
    func playbackRunning(_ question: @escaping @Sendable () -> Bool) { playbackQuestion.withLockedValue { $0 = Callback(question) } }

    /// Supply the warmup query later (`Warmup.active`, only after the services have started).
    func warmupActive(_ question: @escaping @Sendable () -> Bool) { warmupQuestion.withLockedValue { $0 = Callback(question) } }

    /// Supply the load query later (`LoadPressure`, only after the services have started).
    func lastHigh(_ question: @escaping @Sendable () -> Bool) { lastQuestion.withLockedValue { $0 = Callback(question) } }

    /// Blocking work (reading, computing) on a thread of `backdrop`; without one, or if the pool has already
    /// stopped, on the calling thread.
    func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        guard let backdrop else { return try work() }
        do { return try await backdrop.run(work) } catch is NIOThreadPoolError.ThreadPoolInactive { return try work() }
    }

    func currentSnapshot() -> Status { state.withLockedValue { $0.snapshot } }

    /// Whether a stream is running and whether the external load is high (for `ingest.throttle` in `GET /settings`).
    func situation() -> (stream: Bool, last: Bool) {
        (streamQuestion.withLockedValue { $0 }?.call() ?? false, lastQuestion.withLockedValue { $0 }?.call() ?? false)
    }
}

/// Range reader that sends every read through the read throttle (tech reading during a scan). A read
/// that starts where the previous one ended counts as sequential (the readers in the core fetch large chunks in
/// blocks of 64 KiB).
final class ThrottledReader: RangeReader {
    let base: any RangeReader
    let throttle: ReadThrottle
    let kind: ReadThrottle.Kind
    private let end = NIOLockedValueBox<UInt64?>(nil)
    var size: UInt64 { base.size }

    init(_ base: any RangeReader, throttle: ReadThrottle, kind: ReadThrottle.Kind) {
        self.base = base
        self.throttle = throttle
        self.kind = kind
    }

    func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        let d: [UInt8]
        if let file = base as? LocalFile { d = try await throttle.inBackground { try file.readSynchronous(range) } }
        else { d = try await base.readInto(range) }
        let follows = end.withLockedValue { e in
            defer { e = range.upperBound }
            return e == range.lowerBound
        }
        await throttle.read(d.count, kind, follows: follows)
        return d
    }
}

extension Catalog {
    /// Opens a file for reading the tech, with the read throttle if there is one.
    var techOpener: @Sendable (String) throws -> any RangeReader {
        let throttle = readThrottle
        return { path in
            let d = try LocalFile(path: path)
            guard let throttle else { return d }
            return ThrottledReader(d, throttle: throttle, kind: .tech)
        }
    }
}

/// Closure in a class so that it can live in a `NIOLockedValueBox` (server session 37). If the closure itself
/// sits in the box, `withLockedValue { $0 }` reabstracts it on every access (`inout`) and writes it back, wrapped in
/// another thunk: the chain grew with every call. In the soak (checksum scan alongside
/// two streams, `read` per MiB) the stack overflowed after 19 minutes (SIGBUS "Thread stack size exceeded").
/// A reference in the box is not reabstracted.
final class Callback<F: Sendable>: Sendable {
    let call: F
    init(_ call: F) { self.call = call }
}
