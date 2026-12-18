import Logging
import NIOConcurrencyHelpers
import NIOCore

/// Limits for connections (docs/offen.md 12): at most this many per client address and in total,
/// and an idle timeout. The server closes further connections right after accepting them
/// (before TLS, without a response); this hits clients that leave connections lying around, not those
/// that reuse them. A browser holds 6 per computer, an HLS player 2 to 4.
final class Connections: Sendable {
    let perClient: Int
    let total: Int
    /// Open this long without reads or writes, then closed; nil = no limit. The event stream writes
    /// a keepalive every 20 seconds, `claim` waits at most 30 seconds: both stay open.
    let idle: TimeAmount?
    private let snapshot = NIOLockedValueBox(Status())

    struct Status {
        var per: [String: Int] = [:]
        var sum = 0
        /// refused since the last log line
        var refused = 0
        var lastReported: Int64 = 0
        /// since the start, only increasing (tests wait for this instead of a value of `open`)
        var acceptedTotal = 0
        var refusedTotal = 0
    }

    init(perClient: Int = 32, total: Int = 512, idle: TimeAmount? = .seconds(300)) {
        self.perClient = perClient
        self.total = total
        self.idle = idle
    }

    /// Address without port; nil if unknown (then only the total limit counts).
    static func key(_ a: SocketAddress?) -> String { a?.ipAddress ?? "?" }

    /// true if the connection may stay (then `leave` on close).
    func enter(_ client: String) -> (Bool, message: String?) {
        snapshot.withLockedValue { s in
            let n = s.per[client, default: 0]
            guard n < perClient, s.sum < total else {
                s.refused += 1
                s.refusedTotal += 1
                // At most one log line every 60 seconds
                let now = Posix.now
                guard now - s.lastReported >= 60 else { return (false, nil) }
                s.lastReported = now
                let reason = n >= perClient ? "\(n) connections from \(client) (limit \(perClient))" : "\(s.sum) connections (limit \(total))"
                defer { s.refused = 0 }
                return (false, "Connection refused: \(reason), \(s.refused) since the last message")
            }
            s.per[client] = n + 1
            s.sum += 1
            s.acceptedTotal += 1
            return (true, nil)
        }
    }

    func leave(_ client: String) {
        snapshot.withLockedValue { s in
            let n = s.per[client, default: 1] - 1
            s.per[client] = n > 0 ? n : nil
            s.sum = max(0, s.sum - 1)
        }
    }

    var open: Int { snapshot.withLockedValue { $0.sum } }
    /// Accepted and refused connections since the start.
    var counter: (accepted: Int, refused: Int) { snapshot.withLockedValue { ($0.acceptedTotal, $0.refusedTotal) } }
    func open(_ client: String) -> Int { snapshot.withLockedValue { $0.per[client, default: 0] } }
}

/// First handler of the pipeline: counts the connection and refuses it when the limit is reached.
final class ConnectionGuard: ChannelInboundHandler, Sendable {
    typealias InboundIn = NIOAny
    let connections: Connections
    let logger: Logger
    private let counted = NIOLockedValueBox<String?>(nil)

    init(_ v: Connections, logger: Logger) {
        connections = v
        self.logger = logger
    }

    func channelActive(context: ChannelHandlerContext) {
        let client = Connections.key(context.remoteAddress)
        let (yes, message) = connections.enter(client)
        if let message { logger.warning("\(message)") }
        guard yes else {
            context.close(promise: nil)
            return
        }
        counted.withLockedValue { $0 = client }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        if let c = counted.withLockedValue({ w -> String? in defer { w = nil }; return w }) { connections.leave(c) }
        context.fireChannelInactive()
    }
}

/// Closes the connection when `IdleStateHandler` reports idle.
final class IdleClose: ChannelInboundHandler, Sendable {
    typealias InboundIn = NIOAny

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is IdleStateHandler.IdleStateEvent {
            context.close(promise: nil)
            return
        }
        context.fireUserInboundEventTriggered(event)
    }
}
