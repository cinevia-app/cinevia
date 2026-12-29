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
    /// IPv6 counts per /64 instead of per address (away port): one line has practically unlimited addresses.
    let byNetwork: Bool
    /// Connections that have not shown a valid token yet: at most this many at once, each for this long in total, whatever it
    /// sends (away port). When there are more, the oldest one goes, so that nobody can hold the places. nil = no difference.
    let strangers: (atMost: Int, time: TimeAmount)?
    private let snapshot = NIOLockedValueBox(Status())
    private let unknown = NIOLockedValueBox<[any Channel]>([])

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

    init(perClient: Int = 32, total: Int = 512, idle: TimeAmount? = .seconds(300), byNetwork: Bool = false,
         strangers: (atMost: Int, time: TimeAmount)? = nil) {
        self.perClient = perClient
        self.total = total
        self.idle = idle
        self.byNetwork = byNetwork
        self.strangers = strangers
    }

    /// Address without port; nil if unknown (then only the total limit counts).
    static func key(_ a: SocketAddress?) -> String { a?.ipAddress ?? "?" }

    /// Key this connection counts under (`byNetwork`: IPv6 without the lower 64 bits; IPv4, also mapped, per address).
    func client(_ a: SocketAddress?) -> String {
        byNetwork ? Self.network(a) : Self.key(a)
    }

    static func network(_ a: SocketAddress?) -> String {
        guard case let .v6(v6)? = a else { return key(a) }
        let b = withUnsafeBytes(of: v6.address.sin6_addr) { Array($0) }
        if b.prefix(10).allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff {
            return b.suffix(4).map(String.init).joined(separator: ".")
        }
        return hex(b.prefix(8).map { $0 }) + "::/64"
    }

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

    /// New connection: a stranger until `known`.
    func stranger(_ channel: any Channel) {
        guard let strangers else { return }
        let oldest = unknown.withLockedValue { u -> (any Channel)? in
            u.append(channel)
            return u.count > strangers.atMost ? u.removeFirst() : nil
        }
        oldest?.close(promise: nil)
        channel.eventLoop.scheduleTask(in: strangers.time) { if self.known(channel) { channel.close(promise: nil) } }
    }

    /// It showed a valid token, or it is gone. true if it was still a stranger.
    @discardableResult
    func known(_ channel: any Channel) -> Bool {
        guard strangers != nil else { return false }
        return unknown.withLockedValue { u in
            guard let i = u.firstIndex(where: { $0 === channel }) else { return false }
            u.remove(at: i)
            return true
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
        let client = connections.client(context.remoteAddress)
        let (yes, message) = connections.enter(client)
        if let message { logger.warning("\(message)") }
        guard yes else {
            context.close(promise: nil)
            return
        }
        counted.withLockedValue { $0 = client }
        connections.stranger(context.channel)
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        connections.known(context.channel)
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
