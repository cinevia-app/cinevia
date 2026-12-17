import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import Logging
import NIOConcurrencyHelpers

/// TLS-Kontext, den der Server im Betrieb tauschen kann (Zertifikat erneuert).
final class TLSKontext: Sendable {
    private let box: NIOLockedValueBox<NIOSSLContext>
    init(_ k: NIOSSLContext) { box = NIOLockedValueBox(k) }
    var kontext: NIOSSLContext { box.withLockedValue { $0 } }
    func tauschen(_ k: NIOSSLContext) { box.withLockedValue { $0 = k } }
}

/// HTTP/1.1-Server ueber SwiftNIO, optional mit TLS.
enum Server {
    static func starten(adresse: String, port: Int, dienste: Dienste, tls: NIOSSLContext?,
                        gruppe: EventLoopGroup, tlsAktuell: TLSKontext? = nil) async throws -> Channel {
        let bootstrap = ServerBootstrap(group: gruppe)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.writeBufferWaterMark, value: .init(low: 512 * 1024, high: 2 * 1024 * 1024))
            .childChannelOption(.maxMessagesPerRead, value: 16)
            .childChannelInitializer { kanal in
                kanal.eventLoop.makeCompletedFuture {
                    let ops = kanal.pipeline.syncOperations
                    try ops.addHandler(Verbindungswaechter(dienste.verbindungen, logger: dienste.logger))
                    if let l = dienste.verbindungen.leerlauf {
                        try ops.addHandler(IdleStateHandler(allTimeout: l))
                        try ops.addHandler(Leerlaufschluss())
                    }
                    // nach einer Erneuerung bekommen neue Verbindungen das neue Zertifikat
                    if let t = tlsAktuell?.kontext ?? tls { try ops.addHandler(NIOSSLServerHandler(context: t)) }
                    try ops.configureHTTPServerPipeline(withPipeliningAssistance: true, withErrorHandling: true)
                    try ops.addHandler(AnfrageHandler(dienste: dienste))
                }
            }
        return try await bootstrap.bind(host: adresse, port: port).get()
    }

    static func tlsKontext(_ m: Zertifikat.Material) throws -> NIOSSLContext {
        var c = TLSConfiguration.makeServerConfiguration(certificateChain: m.kette.map { .certificate($0) },
                                                         privateKey: .privateKey(m.schluessel))
        c.minimumTLSVersion = .tlsv12
        c.applicationProtocols = ["http/1.1"]
        return try NIOSSLContext(configuration: c)
    }
}
