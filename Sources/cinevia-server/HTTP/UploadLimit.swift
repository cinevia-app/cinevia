import NIOConcurrencyHelpers
import NIOCore

/// Shared limit for everything the away port sends, so that a movie for a guest does not fill the whole upload of the
/// house (configuration `awayMbits`). Hands out time slots one after the other, all connections share them.
final class UploadLimit: Sendable {
    let bytesPerSecond: Double
    /// This much may go out at once after a pause (seconds of the rate).
    static let burst = 0.25
    private let free = NIOLockedValueBox(-1_000_000.0)

    init(mbits: Int) { bytesPerSecond = Double(mbits) * 1_000_000 / 8 }

    /// Seconds until `bytes` may be sent.
    func reserve(_ bytes: Int, now: Double) -> Double {
        free.withLockedValue { f in
            let at = max(f, now - Self.burst)
            f = at + Double(bytes) / bytesPerSecond
            return max(0, at - now)
        }
    }
}

/// Holds back what is written until its time slot. The promises are only fulfilled after sending, so `Delivery` and the HLS
/// segments read no more than their usual read-ahead.
final class UploadThrottle: ChannelOutboundHandler, ChannelInboundHandler {
    typealias OutboundIn = ByteBuffer
    typealias InboundIn = NIOAny
    private let limit: UploadLimit
    private var queue = CircularBuffer<(data: NIOAny, bytes: Int, promise: EventLoopPromise<Void>?)>()
    private var timer: Scheduled<Void>?
    private var closing: (mode: CloseMode, promise: EventLoopPromise<Void>?)?

    init(_ l: UploadLimit) { limit = l }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        queue.append((data, unwrapOutboundIn(data).readableBytes, promise))
        send(context)
    }

    func flush(context: ChannelHandlerContext) { context.flush() }

    private func send(_ context: ChannelHandlerContext) {
        guard timer == nil else { return }
        while let n = queue.first?.bytes {
            let wait = limit.reserve(n, now: RequestLimit.clock())
            if wait > 0.001 {
                timer = context.eventLoop.assumeIsolated().scheduleTask(in: .microseconds(Int64(wait * 1_000_000))) {
                    self.timer = nil
                    self.one(context)
                    self.send(context)
                }
                return
            }
            one(context)
        }
        if let c = closing { closing = nil; context.close(mode: c.mode, promise: c.promise) }
    }

    private func one(_ context: ChannelHandlerContext) {
        guard let e = queue.popFirst() else { return }
        context.writeAndFlush(e.data, promise: e.promise)
    }

    /// An orderly close waits for what is still in the queue.
    func close(context: ChannelHandlerContext, mode: CloseMode, promise: EventLoopPromise<Void>?) {
        guard !queue.isEmpty, closing == nil, mode == .output else { drop(); return context.close(mode: mode, promise: promise) }
        closing = (mode, promise)
    }

    func channelInactive(context: ChannelHandlerContext) { drop(); context.fireChannelInactive() }
    func handlerRemoved(context: ChannelHandlerContext) { drop() }

    private func drop() {
        timer?.cancel(); timer = nil
        let rest = queue
        queue.removeAll()
        for e in rest { e.promise?.fail(ChannelError.ioOnClosedChannel) }
        closing?.promise?.fail(ChannelError.ioOnClosedChannel); closing = nil
    }
}
