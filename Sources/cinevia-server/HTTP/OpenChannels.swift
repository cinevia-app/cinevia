import NIOConcurrencyHelpers
import NIOCore
import NIOSSL

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif

/// Which connections a token is using right now: a revocation ends them, also in the middle of a movie.
final class OpenChannels: Sendable {
    private struct Entry { var channel: any Channel; var token: Int64; var device: Int64? }
    private let snapshot = NIOLockedValueBox<[ObjectIdentifier: Entry]>([:])

    /// The connection now runs with this token (the last one counts).
    func note(_ channel: any Channel, _ t: AccessGrant.Token) {
        // Already closed: `forget` has been called and would not come again
        guard channel.isActive else { return }
        snapshot.withLockedValue { $0[ObjectIdentifier(channel)] = Entry(channel: channel, token: t.number, device: t.device) }
    }

    func forget(_ channel: any Channel) { snapshot.withLockedValue { $0[ObjectIdentifier(channel)] = nil } }

    /// Closes the connections of a token or a device, except the one that is asking (it still gets its answer).
    func closeNow(token: Int64? = nil, device: Int64? = nil, except own: any Channel) {
        let hit = snapshot.withLockedValue { s in
            s.values.filter { e in (token != nil && e.token == token) || (device != nil && e.device == device) }.map(\.channel)
        }
        for c in hit where ObjectIdentifier(c) != ObjectIdentifier(own) { Self.cut(c) }
    }

    /// Closes the connections whose token no longer exists. Catches what `closeNow` cannot see: a revocation on the command
    /// line (another process) and one between the token check and `note`. An expired token still exists: a movie that
    /// runs with it since before a renewal goes on.
    func closeRevoked(_ existing: (Set<Int64>) throws -> Set<Int64>) rethrows {
        let used = snapshot.withLockedValue { Set($0.values.map(\.token)) }
        guard !used.isEmpty else { return }
        let gone = used.subtracting(try existing(used))
        guard !gone.isEmpty else { return }
        for c in snapshot.withLockedValue({ s in s.values.filter { gone.contains($0.token) }.map(\.channel) }) { Self.cut(c) }
    }

    /// Ends a connection without a goodbye: a normal close waits for the other side in TLS and still delivers what lies in the
    /// socket's buffer (measured: 3 to 7 MB of a movie, with a slow client for 20 seconds). Linger 0 discards it.
    static func cut(_ c: any Channel) {
        c.eventLoop.execute {
            guard c.isActive else { return }
            _ = (c as? any SocketOptionProvider)?.setSoLinger(linger(l_onoff: 1, l_linger: 0))
            // From below TLS, so that its handler does not wait for the answer to its goodbye
            if let below = try? c.pipeline.syncOperations.context(handlerType: NIOSSLServerHandler.self) { below.close(promise: nil) } else { c.close(promise: nil) }
        }
    }

    var count: Int { snapshot.withLockedValue { $0.count } }
}
