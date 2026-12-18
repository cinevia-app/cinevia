import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1

/// What a connection is delivering right now (file range or HLS segment): continue after
/// `channelWritabilityChanged`, cancel when the client is gone.
protocol DeliverySource: AnyObject {
    func next()
    func cancel()
}

extension Delivery: DeliverySource {}

/// Between building an HLS segment (task, HLS+Piecewise.swift) and the event loop: the build
/// puts pieces in and waits while more than `limit` bytes are not yet in the socket
/// (backpressure from the client); the delivery takes them out and releases them after writing.
final class Conduit: Sendable {
    enum Withdrawal { case piece([UInt8]), empty, end(Result<Void, Error>) }

    private struct State {
        var pieces: [[UInt8]] = []
        var readFile = 0
        /// Put in and not yet released (in the conduit or in the channel).
        var bytes = 0
        var end: Result<Void, Error>?
        var canceled = false
        var waiting: CheckedContinuation<Void, Error>?
        var report: (@Sendable () -> Void)?
    }

    let limit: Int
    private let snapshot: BufferLevel?
    private let state = NIOLockedValueBox(State())

    init(limit: Int, snapshot: BufferLevel?) {
        self.limit = limit
        self.snapshot = snapshot
    }

    /// Called when there is something to take (or the end); from any thread.
    func onNew(_ f: @escaping @Sendable () -> Void) { state.withLockedValue { $0.report = f } }

    var held: Int { state.withLockedValue { $0.bytes } }

    /// Puts a piece in and waits until there is room again. Throws if the client is gone.
    func give(_ s: [UInt8]) async throws {
        guard !s.isEmpty else { return }
        let report: (@Sendable () -> Void)? = try state.withLockedValue { z in
            if z.canceled { throw CancellationError() }
            z.pieces.append(s)
            z.bytes += s.count
            return z.report
        }
        snapshot?.change(s.count)
        report?()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let immediately: Result<Void, Error>? = state.withLockedValue { z in
                if z.canceled { return .failure(CancellationError()) }
                if z.bytes <= limit { return .success(()) }
                z.waiting = c
                return nil
            }
            if let immediately { c.resume(with: immediately) }
        }
    }

    /// The build is done (or failed).
    func closeNow(_ r: Result<Void, Error>) {
        let report = state.withLockedValue { z in z.end = z.end ?? r; return z.report }
        report?()
    }

    func take() -> Withdrawal {
        state.withLockedValue { z in
            if z.readFile < z.pieces.count {
                let s = z.pieces[z.readFile]
                z.readFile += 1
                if z.readFile == z.pieces.count { z.pieces.removeAll(keepingCapacity: true); z.readFile = 0 }
                return .piece(s)
            }
            return z.end.map { .end($0) } ?? .empty
        }
    }

    /// `n` bytes are in the socket.
    func approve(_ n: Int) {
        let w: CheckedContinuation<Void, Error>? = state.withLockedValue { z in
            z.bytes -= n
            guard z.bytes <= limit, let w = z.waiting else { return nil }
            z.waiting = nil
            return w
        }
        snapshot?.change(-n)
        w?.resume()
    }

    /// The client is gone: discard everything, end the build.
    func cancel() {
        let (w, rest): (CheckedContinuation<Void, Error>?, Int) = state.withLockedValue { z in
            guard !z.canceled else { return (nil, 0) }
            z.canceled = true
            let rest = z.bytes
            z.pieces = []
            z.readFile = 0
            z.bytes = 0
            let w = z.waiting
            z.waiting = nil
            z.report = nil
            return (w, rest)
        }
        snapshot?.change(-rest)
        w?.resume(throwing: CancellationError())
    }
}

/// Delivers an HLS segment stream: header (`moof`, `mdat` header), then the samples as the build
/// delivers them. Per connection, at most `Conduit.limit` bytes plus one piece (256 KiB) and the
/// build's read window (1 MiB) are in memory. Runs on the channel's event loop; the build as a task.
final class SegmentDelivery: DeliverySource {
    private let context: ChannelHandlerContext
    private let pipeEnd: Conduit
    private let stream: HLS.SegmentStream
    private let measuredValues: MeasuredValues?
    private let counter: HLSSegmentStatus?
    private let done: (Result<UInt64, Error>) -> Void
    private var build: Task<Void, Never>?
    private var inChannel = 0
    private var finished = false
    private var inNext = false
    private var again = false
    private(set) var written: UInt64 = 0

    init(context: ChannelHandlerContext, stream: HLS.SegmentStream, limit: Int, counter: HLSSegmentStatus?, measuredValues: MeasuredValues?,
         done: @escaping (Result<UInt64, Error>) -> Void) {
        self.context = context
        self.stream = stream
        self.counter = counter
        self.pipeEnd = Conduit(limit: limit, snapshot: counter?.snapshot)
        self.measuredValues = measuredValues
        self.done = done
    }

    func start() {
        let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
        let loop = context.eventLoop
        pipeEnd.onNew { loop.execute { bound.value.next() } }
        let pipeEnd = self.pipeEnd, stream = self.stream
        build = Task {
            do {
                try await pipeEnd.give(stream.header)
                try await stream.data { try await pipeEnd.give($0) }
                pipeEnd.closeNow(.success(()))
            } catch {
                pipeEnd.closeNow(.failure(error))
            }
        }
        counter?.begins()
        next()
    }

    func next() {
        if inNext { again = true; return }
        inNext = true
        defer { inNext = false }
        repeat {
            again = false
            pass()
        } while again && !finished
    }

    private func pass() {
        while !finished, context.channel.isWritable {
            switch pipeEnd.take() {
            case let .piece(s):
                let n = s.count
                written += UInt64(n)
                measuredValues?.sent(n)
                inChannel += 1
                let promise = context.eventLoop.makePromise(of: Void.self)
                promise.futureResult.assumeIsolated().whenComplete { _ in
                    self.inChannel -= 1
                    self.pipeEnd.approve(n)
                    self.next()
                }
                context.writeAndFlush(NIOAny(HTTPServerResponsePart.body(.byteBuffer(context.channel.allocator.buffer(bytes: s)))),
                                      promise: promise)
            case .empty:
                return
            case let .end(r):
                guard inChannel == 0 else { return }
                switch r {
                case .success: stop(written == UInt64(stream.length) ? .success(written)
                                      : .failure(HLS.PieceError.different(expected: stream.length, preserved: Int(written))))
                case let .failure(f): stop(.failure(f))
                }
                return
            }
        }
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        counter?.ends()
        build?.cancel()
        pipeEnd.cancel()
    }

    private func stop(_ r: Result<UInt64, Error>) {
        guard !finished else { return }
        finished = true
        counter?.ends()
        pipeEnd.cancel()
        done(r)
    }
}

/// `cinevia_memory_cache_*{memory="hls_segments"}`: what running segment requests hold
/// (read window, audio, pieces in the conduit and in the channel). Not a cache in the strict sense: nothing
/// remains after the request, emptying after idle does not apply.
final class HLSSegmentStatus: Clipboard {
    let snapshot = BufferLevel()
    private let running = NIOLockedValueBox(0)

    func begins() { running.withLockedValue { $0 += 1 } }
    func ends() { running.withLockedValue { $0 -= 1 } }
    var count: Int { running.withLockedValue { $0 } }

    func savedStates(now: Double) async -> [SavedState] {
        [SavedState(name: "hls_segments", items: count, bytes: max(0, snapshot.current))]
    }

    func empty(afterIdle seconds: Double, now: Double) async -> Int { 0 }
}
