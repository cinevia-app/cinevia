import CineviaProtocol
import NIOCore
import NIOHTTP1

/// Self-update (Update/Updater.swift): `GET /update`, `POST /update/check`,
/// `POST /update/install`, all with `manage`. Install waits for running streams to end
/// (at most ten minutes, then `reason: stream_running`; after that immediately `409 stream_running`), not with `despite_stream`.
extension RequestHandler {
    func updateRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        json(context, k, .ok, JSON.encode(services.updater?.snapshot ?? Self.withoutUpdater))
    }

    func checkForUpdate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        guard let a = services.updater else { return json(context, k, .ok, JSON.encode(Self.withoutUpdater)) }
        let p = context.eventLoop.makePromise(of: Update.self)
        p.completeWithTask { await a.check() }
        p.futureResult.assumeIsolated().whenSuccess { s in self.json(context, k, .ok, JSON.encode(s)) }
    }

    func installUpdate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        var version: String?
        var despiteStream = false
        if !content.isEmpty {
            guard let e = readInto(UpdateInstall.self, context, k, content) else { return }
            version = e.version
            despiteStream = e.despiteStream ?? false
        }
        guard let a = services.updater else {
            return failure(context, k, .conflict, "no_update", Message("update_channel_off"))
        }
        do {
            let (s, _) = try a.install(version: version, from: t.id, despiteStream: despiteStream)
            json(context, k, .accepted, JSON.encode(s))
        } catch .streamRunning {
            // already waited in vain once: not another ten minutes, but say right away what the cause is
            failure(context, k, .conflict, "stream_running", Message("stream_running", ["minutes": .whole(Int(max(1, a.environment.waitAtMost / 60)))]))
        } catch .running {
            failure(context, k, .conflict, "update_running", Message("update_running", ["step": .text(a.snapshot.step ?? "running")]))
        } catch .channelFrom {
            failure(context, k, .conflict, "no_update", Message("update_channel_off"))
        } catch {
            failure(context, k, .conflict, "no_update", Message("no_update", ["version": .text(version ?? "-")]))
        }
    }

    // MARK: Trust in the channel's certificate (server session 53, ChannelTrustPolicy)

    /// `GET /update/channel/certificate`: what the channel presents right now (fingerprint, issuer, whether the system or
    /// the configured trust accepts it). The web client shows it for comparison before a human confirms.
    func updateChannelCertificate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        guard let a = services.updater, !a.environment.channel.isEmpty else {
            return failure(context, k, .conflict, "no_update", Message("update_channel_off"))
        }
        guard Fetch.parse(a.environment.channel)?.tls == true else {
            return failure(context, k, .conflict, "channel_without_tls", Message("channel_without_tls"))
        }
        let p = context.eventLoop.makePromise(of: Result<ChannelCertificate, Error>.self)
        p.completeWithTask { await Self.result { try await ChannelTrustPolicy.readFile(a.environment.channel, trust: a.channelTrust) } }
        p.futureResult.assumeIsolated().whenSuccess { r in
            switch r {
            case let .success(z): self.json(context, k, .ok, JSON.encode(z))
            case let .failure(e):
                self.failure(context, k, .badGateway, "channel_unreachable",
                            Message("channel_unreachable", ["reason": .text(Updater.withoutPaths("\(e)"))]))
            }
        }
    }

    /// `PUT /update/channel/trust` with the fingerprint the human has seen: only if the channel presents exactly
    /// this key right now (otherwise `409 channel_fingerprint_mismatch`), and only if the configuration
    /// specifies nothing (`409 channel_trust_configuration`). Then the server rereads the list immediately.
    func updateChannelTrustSet(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let e = readInto(ChannelTrustSet.self, context, k, content) else { return }
        let f = e.fingerprint.withoutBorder(" ")
        guard ChannelTrustPolicy.validFingerprint(f) else {
            return invalid(context, k, "fingerprint", Message("fingerprint_format"))
        }
        guard let a = services.updater, !a.environment.channel.isEmpty else {
            return failure(context, k, .conflict, "no_update", Message("update_channel_off"))
        }
        guard Fetch.parse(a.environment.channel)?.tls == true else {
            return failure(context, k, .conflict, "channel_without_tls", Message("channel_without_tls"))
        }
        if let v = a.channelTrust, v.source == .configuration {
            return failure(context, k, .conflict, "channel_trust_configuration", Message("channel_trust_configuration"))
        }
        let audit = services.audit
        let p = context.eventLoop.makePromise(of: Result<Update, Error>.self)
        p.completeWithTask {
            await Self.result {
                let z = try await ChannelTrustPolicy.readFile(a.environment.channel, trust: nil)
                guard z.fingerprint == f else { throw Deviation(now: z.fingerprint) }
                try ChannelTrustPolicy.save(.init(channel: a.environment.channel, fingerprint: f, setAt: TimeFormat.iso(Posix.now), from: t.id),
                                             folder: a.environment.folder)
                audit.writeFile("channel_trust", from: t.id, target: "\(z.computer):\(z.port)", "fingerprint \(f) confirmed")
                return await a.check()
            }
        }
        p.futureResult.assumeIsolated().whenSuccess { r in
            switch r {
            case let .success(s): self.json(context, k, .ok, JSON.encode(s))
            case let .failure(x as Deviation):
                self.failure(context, k, .conflict, "channel_fingerprint_mismatch",
                            Message("channel_fingerprint_mismatch", ["fingerprint": .text(f), "now": .text(x.now)]))
            case let .failure(x):
                self.failure(context, k, .badGateway, "channel_unreachable",
                            Message("channel_unreachable", ["reason": .text(Updater.withoutPaths("\(x)"))]))
            }
        }
    }

    /// `DELETE /update/channel/trust`: remove the trust set by the web client (the configuration
    /// stays). Returns the state; the next fetch goes against the system roots again.
    func updateChannelTrustRemove(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        guard let a = services.updater else { return json(context, k, .ok, JSON.encode(Self.withoutUpdater)) }
        if a.channelTrust?.source == .web {
            ChannelTrustPolicy.removeItem(folder: a.environment.folder)
            services.audit.writeFile("channel_trust", from: t.id, "fingerprint removed")
        }
        json(context, k, .ok, JSON.encode(a.snapshot))
    }

    private struct Deviation: Error { var now: String }

    private static func result<T: Sendable>(_ f: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await f()) } catch { return .failure(error) }
    }

    /// Without updater (tests, `--data` without write permission): channel off.
    static var withoutUpdater: Update { Update(version: Product.version, method: .manual) }
}
