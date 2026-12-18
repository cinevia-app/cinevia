import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSL

/// Trust in the certificate of the update channel (server session 53, task 47 item 3).
///
/// The channel is checked against the system's roots. If it sits behind its own certificate (such as a GitLab on the
/// local network with a self-signed certificate), this used to fail as `handshakeFailed(... CERTIFICATE_VERIFY_FAILED)`
/// with no way out. Now the operator can trust the channel specifically:
///
/// - **Fingerprint** (SPKI SHA-256, Base64, like the server's key identifier): exactly this key, without
///   chain and without name check. From the configuration (`updateChannelFingerprint`) or from the web client,
///   after a human has seen and compared it (`PUT /update/channel/trust`, stored in
///   `<data>/update/channel-trust.json`, bound to the channel's address).
/// - **CA file** (`updateChannelCA`, PEM): full check including names, but against these roots instead of the system's.
///
/// Both apply only to the channel's host and port (also after redirects there), never to other addresses (archives
/// elsewhere, lookup) and never to the server's clients. The approval list's signature (Ed25519) remains the actual
/// protection; trust only decides whether the server can read the list at all.
struct ChannelTrustPolicy: Sendable, Equatable {
    enum Source: String, Sendable { case configuration, web, preset = "default" }

    var computer: String
    var port: Int
    var fingerprint: String?
    var caFile: String?
    var source: Source
    var setAt: String?

    /// Applies to this fetch (TLS, same host and port as the channel)?
    func applies(_ z: Fetch.Target) -> Bool {
        z.tls && z.computer.lowercased() == computer.lowercased() && z.port == port
    }

    var snapshot: ChannelTrust {
        ChannelTrust(kind: fingerprint != nil ? .fingerprint : .caFile, fingerprint: fingerprint, caFile: fingerprint == nil ? caFile : nil,
                       source: ChannelTrustSource(rawValue: source.rawValue), setAt: setAt)
    }

    static let systemStatus = ChannelTrust(kind: .system, source: .configuration)

    /// Fingerprint in the form of the key identifier? (32 bytes SHA-256 as Base64)
    static func validFingerprint(_ f: String) -> Bool {
        f.count == 44 && f.hasSuffix("=") && Base64.decode(f)?.count == 32
    }

    /// SPKI SHA-256 (Base64) of a certificate.
    static func identifier(_ z: NIOSSLCertificate) throws -> String {
        Base64.encode(SHA256.hash(try z.extractPublicKey().toSPKIBytes()))
    }

    // MARK: TLS for a fetch

    /// Context for our own check: BoringSSL checks nothing itself (no name check), the callback decides.
    /// Not `.none`: then NIOSSL would not call the callback at all.
    static let ownCheck: NIOSSLContext? = {
        var c = TLSConfiguration.makeClientConfiguration()
        c.certificateVerification = .noHostnameVerification
        return try? NIOSSLContext(configuration: c)
    }()

    private static let caContexts = NIOLockedValueBox<[String: NIOSSLContext]>([:])

    /// TLS handler for a connection to the channel with this trust.
    func handler(sni: String?) throws -> NIOSSLClientHandler {
        if let f = fingerprint {
            guard let k = Self.ownCheck else { throw Fetch.Problem.address("TLS not available") }
            return try NIOSSLClientHandler(context: k, serverHostname: sni) { chain, result in
                let actual = chain.first.flatMap { try? Self.identifier($0) }
                result.succeed(actual == f ? NIOSSLVerificationResult.certificateVerified : NIOSSLVerificationResult.failed)
            }
        }
        guard let path = caFile else { throw Fetch.Problem.address("no trust for the channel") }
        return try NIOSSLClientHandler(context: try Self.caContext(path), serverHostname: sni)
    }

    static func caContext(_ path: String) throws -> NIOSSLContext {
        if let k = caContexts.withLockedValue({ $0[path] }) { return k }
        guard FileManager.default.isReadableFile(atPath: path) else { throw Problem.caFileMissing(path) }
        var c = TLSConfiguration.makeClientConfiguration()
        c.trustRoots = .file(path)
        let k = try NIOSSLContext(configuration: c)
        caContexts.withLockedValue { $0[path] = k }
        return k
    }

    enum Problem: Error, CustomStringConvertible, Equatable {
        case caFileMissing(String)
        var description: String {
            switch self { case let .caFileMissing(p): "channel CA file not readable: \(p)" }
        }
    }

    // MARK: Stored trust (from the web client)

    struct File: Codable, Equatable {
        var channel: String
        var fingerprint: String
        var setAt: String
        var from: String?
        enum CodingKeys: String, CodingKey { case channel, fingerprint, setAt = "set_at", from }
    }

    static func filePath(_ folder: String) -> String { folder + "/channel-trust.json" }

    /// Pinned fingerprints per channel address (server session 59). Empty since server session 77: the default channel
    /// is on GitHub and is trusted via the system's roots; a custom channel gets its fingerprint via configuration.
    static let defaults: [String: String] = [:]

    /// Trust for `channel`: configuration (fingerprint before CA file) before the one stored from the web client, then the
    /// pinned key of the default channel (only for exactly its address; the browser takes precedence so that a human
    /// can confirm again after a key change). A stored one for a different channel address does not apply (the
    /// human saw a different channel).
    static func forValue(channel: String, fingerprint: String?, caFile: String?, folder: String,
                     defaults: [String: String] = ChannelTrustPolicy.defaults) -> ChannelTrustPolicy? {
        guard let z = Fetch.parse(channel), z.tls else { return nil }
        if let f = fingerprint?.nilIfEmpty { return ChannelTrustPolicy(computer: z.computer, port: z.port, fingerprint: f, source: .configuration) }
        if let c = caFile?.nilIfEmpty { return ChannelTrustPolicy(computer: z.computer, port: z.port, caFile: c, source: .configuration) }
        if let data = FileManager.default.contents(atPath: LegacyV1.readPath(filePath(folder))),
           let d = try? JSONDecoder().decode(File.self, from: LegacyV1.camelData(data)), d.channel == channel, validFingerprint(d.fingerprint) {
            return ChannelTrustPolicy(computer: z.computer, port: z.port, fingerprint: d.fingerprint, source: .web, setAt: d.setAt)
        }
        if let f = defaults[channel], validFingerprint(f) {
            return ChannelTrustPolicy(computer: z.computer, port: z.port, fingerprint: f, source: .preset)
        }
        return nil
    }

    static func save(_ d: File, folder: String) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(d).write(to: URL(fileURLWithPath: filePath(folder)), options: .atomic)
    }

    static func removeItem(folder: String) { try? FileManager.default.removeItem(atPath: filePath(folder)) }

    // MARK: Reading the channel certificate

    /// Connects to the channel, reads its certificate (without sending anything) and checks whether it passes against the
    /// system or against `trust`. For `GET /update/channel/certificate` and for the message after a
    /// failed fetch.
    static func readFile(_ channel: String, trust: ChannelTrustPolicy?, timeout: TimeAmount = .seconds(15)) async throws -> ChannelCertificate {
        guard let z = Fetch.parse(channel), z.tls else { throw Fetch.Problem.address(channel) }
        guard let k = ownCheck else { throw Fetch.Problem.address("TLS not available") }
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let read = loop.makePromise(of: NIOSSLCertificate.self)
        let sni = Fetch.sni(z.computer)
        let bootstrap = ClientBootstrap(group: loop)
            .connectTimeout(min(.seconds(10), timeout))
            .channelInitializer { ch in
                do {
                    try ch.pipeline.syncOperations.addHandler(try NIOSSLClientHandler(context: k, serverHostname: sni) { chain, result in
                        if let b = chain.first { read.succeed(b) } else { read.fail(Fetch.Problem.canceled) }
                        result.succeed(NIOSSLVerificationResult.failed)   // read only: the connection ends here
                    })
                    return ch.eventLoop.makeSucceededVoidFuture()
                } catch { return ch.eventLoop.makeFailedFuture(error) }
            }
        let connection: Channel
        do { connection = try await bootstrap.connect(host: z.computer, port: z.port).get() } catch {
            read.fail(error)
            throw error
        }
        let clock = loop.scheduleTask(in: timeout) { read.fail(Fetch.Problem.time) }
        connection.closeFuture.whenComplete { _ in read.fail(Fetch.Problem.canceled) }
        defer { clock.cancel(); connection.close(promise: nil) }
        let sheet = try await read.futureResult.get()
        let subject = name(sheet.subjectName), issuer = name(sheet.issuerName)
        let system = await passes(channel, trust: nil)
        let with = trust.map { v in Task { await passes(channel, trust: v) } }
        return ChannelCertificate(computer: z.computer, port: z.port, fingerprint: try identifier(sheet),
                               certificateSha256: hex(SHA256.hash(try sheet.toDERBytes()), separator: ":"),
                               subject: subject, issuer: issuer, validUntil: TimeFormat.iso(Int64(sheet.notValidAfter)),
                               selfSigned: sheet.subjectName == sheet.issuerName,
                               systemTrusted: system, trusted: await with?.value ?? system)
    }

    /// Does the handshake pass with this trust (nil: system)? An error after it (HTTP, size) counts as passed.
    static func passes(_ channel: String, trust: ChannelTrustPolicy?) async -> Bool {
        do { _ = try await Fetch.fetch(channel, atMost: 1, timeout: .seconds(15), trust: trust) } catch {
            return !isTLSError(error)
        }
        return true
    }

    static func isTLSError(_ e: Error) -> Bool {
        if e is NIOSSLError || e is BoringSSLError || e is Problem { return true }
        let t = "\(e)"
        return t.contains("handshakeFailed") || t.contains("CERTIFICATE_VERIFY_FAILED") || t.contains("unableToValidateCertificate")
    }

    private static func name(_ n: [SSLCertificateName]) -> String? {
        let cn = n.first(where: { $0.type == .commonName })?.value
        let o = n.first(where: { $0.type == .organization })?.value
        let t = [cn, o].compactMap { $0 }.joined(separator: ", ")
        return t.isEmpty ? nil : t
    }

    // MARK: Message after a failed fetch

    /// Code, values and next step for a TLS error at the channel (`detail_code` in `GET /update`).
    static func message(forValue failure: Error, certificate: ChannelCertificate?, trust: ChannelTrustPolicy?) -> Message? {
        if case let .caFileMissing(p)? = failure as? Problem { return Message("channel_ca_file_missing", ["path": .text(p)]) }
        guard isTLSError(failure) else { return nil }
        guard let z = certificate else { return Message("channel_tls_failed", ["error": .text(Updater.withoutPaths("\(failure)"))]) }
        let values: [String: JSONValue] = ["computer": .text("\(z.computer):\(z.port)"), "fingerprint": .text(z.fingerprint)]
        switch (trust?.fingerprint, trust?.caFile) {
        case let (f?, _) where f != z.fingerprint:
            return Message("channel_certificate_switched", values.merging(["expected": .text(f)]) { a, _ in a })
        case (nil, let c?):
            return Message("channel_ca_mismatch", values.merging(["path": .text(c)]) { a, _ in a })
        default:
            return Message("channel_certificate_unknown", values)
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
