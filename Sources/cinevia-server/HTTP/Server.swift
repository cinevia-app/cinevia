import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import Logging
import NIOConcurrencyHelpers

/// TLS context the server can swap while running (certificate renewed).
final class TLSContext: Sendable {
    private let box: NIOLockedValueBox<NIOSSLContext>
    init(_ k: NIOSSLContext) { box = NIOLockedValueBox(k) }
    var context: NIOSSLContext { box.withLockedValue { $0 } }
    func swap(_ k: NIOSSLContext) { box.withLockedValue { $0 = k } }
}

/// HTTP/1.1 server on SwiftNIO, optionally with TLS.
enum Server {
    static func start(address: String, port: Int, services: Services, tls: NIOSSLContext?,
                        group: EventLoopGroup, tlsCurrent: TLSContext? = nil, entrance: Entrance = .home,
                        door: AwayAccess.Door? = nil) async throws -> Channel {
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.writeBufferWaterMark, value: .init(low: 512 * 1024, high: 2 * 1024 * 1024))
            .childChannelOption(.maxMessagesPerRead, value: 16)
            .childChannelInitializer { channel in
                // switched off in this very moment
                if let door, !door.enter(channel) { return channel.eventLoop.makeFailedFuture(ChannelError.ioOnClosedChannel) }
                return channel.eventLoop.makeCompletedFuture {
                    let ops = channel.pipeline.syncOperations
                    try ops.addHandler(ConnectionGuard(services.connections, logger: services.logger))
                    if let l = services.connections.idle {
                        try ops.addHandler(IdleStateHandler(allTimeout: l))
                        try ops.addHandler(IdleClose())
                    }
                    // after a renewal, new connections get the new certificate
                    if let t = tlsCurrent?.context ?? tls { try ops.addHandler(NIOSSLServerHandler(context: t)) }
                    if let u = services.uploadLimit { try ops.addHandler(UploadThrottle(u)) }
                    try ops.configureHTTPServerPipeline(withPipeliningAssistance: true, withErrorHandling: true)
                    try ops.addHandler(RequestHandler(services: services, entrance: entrance))
                }
            }
        return try await bootstrap.bind(host: address, port: port).get()
    }

    static func tlsContext(_ m: Certificate.Material) throws -> NIOSSLContext {
        var c = TLSConfiguration.makeServerConfiguration(certificateChain: m.chain.map { .certificate($0) },
                                                         privateKey: .privateKey(m.key))
        c.minimumTLSVersion = .tlsv12
        c.applicationProtocols = ["http/1.1"]
        return try NIOSSLContext(configuration: c)
    }
}
