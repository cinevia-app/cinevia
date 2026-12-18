#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Logging
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix

/// Small mDNS responder (RFC 6762) for announcing the server, IPv4 only: one UDP socket
/// on 0.0.0.0:5353 (SO_REUSEADDR/SO_REUSEPORT, so that mDNSResponder or Avahi can run alongside),
/// member of 224.0.0.251 on every interface. Responses to the group go out separately per
/// interface, each with that interface's address in the A record.
final class MDNSResponder: @unchecked Sendable {
    static let group = "224.0.0.251"
    static let mdnsPort = 5353

    struct Interface: Equatable, Sendable {
        var name: String
        var address: [UInt8]
        var mask: [UInt8]
        var index: Int

        func inNetwork(_ a: [UInt8]) -> Bool {
            a.count == 4 && (0..<4).allSatisfy { a[$0] & mask[$0] == address[$0] & mask[$0] }
        }
    }

    private let logger: Logger
    private let port: Int
    private let state: NIOLockedValueBox<State>
    private var channel: Channel?
    private var check: RepeatedTask?

    private struct State {
        var announcement: Announcement
        var interfaces: [Interface] = []
        var renames = 1
        /// Last defense (announcement after a foreign response), at most once per second.
        var defended: NIODeadline = .distantPast
        /// No responses are sent during probing (RFC 6762 8.1).
        var probes = true
    }

    /// `port`: differs from 5353 only in tests.
    init(announcement: Announcement, logger: Logger, port: Int = mdnsPort) {
        state = NIOLockedValueBox(State(announcement: announcement))
        self.logger = logger
        self.port = port
    }

    var announcement: Announcement { state.withLockedValue { $0.announcement } }

    /// IPv4 interfaces used for announcing: with multicast, not loopback, not
    /// link-local, no container bridges.
    static func interfaces() -> [Interface] {
        let devices = (try? System.enumerateDevices()) ?? []
        var r: [Interface] = []
        for g in devices where g.multicastSupported {
            guard case let .v4(a)? = g.address, case let .v4(m)? = g.netmask else { continue }
            let b = withUnsafeBytes(of: a.address.sin_addr) { Array($0) }
            let mb = withUnsafeBytes(of: m.address.sin_addr) { Array($0) }
            guard b.count == 4, b[0] != 127, !(b[0] == 169 && b[1] == 254) else { continue }
            if ["docker", "veth", "br-", "virbr", "cni", "flannel", "awdl", "llw"].contains(where: { g.name.hasPrefix($0) }) { continue }
            if r.contains(where: { $0.address == b }) { continue }
            r.append(Interface(name: g.name, address: b, mask: mb, index: g.interfaceIndex))
        }
        return r
    }

    func start(group: EventLoopGroup) async throws {
        let handler = Handler(responder: self)
        let k = try await DatagramBootstrap(group: group)
            .channelOption(.socketOption(.so_reuseaddr), value: 1)
            .channelOption(.socketOption(.so_reuseport), value: 1)
            .channelInitializer { $0.pipeline.addHandler(handler) }
            .bind(host: "0.0.0.0", port: port).get()
        channel = k
        if let o = k as? SocketOptionProvider {
            try await o.setIPMulticastTTL(255).get()
            try await o.setIPMulticastLoop(1).get()
        }
        let list = Self.interfaces()
        state.withLockedValue { $0.interfaces = list }
        try await join(list)
        logger.info("Bonjour: \(announcement.instanceName) on \(list.map { "\($0.name) \($0.address.map(String.init).joined(separator: "."))" }.joined(separator: ", "))")
        try await samples()
        // Check interfaces every 60 s (DHCP, Wi-Fi changed): rejoin and announce.
        check = k.eventLoop.scheduleRepeatedAsyncTask(initialDelay: .seconds(60), delay: .seconds(60)) { [weak self] _ in
            guard let self else { return k.eventLoop.makeSucceededVoidFuture() }
            let new = Self.interfaces()
            let old = self.state.withLockedValue { z -> [Interface] in let a = z.interfaces; z.interfaces = new; return a }
            guard new != old else { return k.eventLoop.makeSucceededVoidFuture() }
            self.logger.info("Bonjour: interfaces now \(new.map(\.name).joined(separator: ", "))")
            let p = k.eventLoop.makePromise(of: Void.self)
            p.completeWithTask {
                try await self.join(new.filter { n in !old.contains { $0.address == n.address } })
                try await self.announce()
            }
            return p.futureResult
        }
    }

    private func join(_ list: [Interface]) async throws {
        guard let k = channel as? MulticastChannel else { return }
        let g = try SocketAddress(ipAddress: Self.group, port: Self.mdnsPort)
        let devices = (try? System.enumerateDevices()) ?? []
        for s in list {
            guard let d = devices.first(where: { $0.name == s.name && $0.address.map(Self.bytes) == s.address }) else { continue }
            do { try await k.joinGroup(g, device: d).get() } catch {
                logger.warning("Bonjour: could not join group on \(s.name): \(error)")
            }
        }
    }

    static func bytes(_ a: SocketAddress) -> [UInt8] {
        guard case let .v4(x) = a else { return [] }
        return withUnsafeBytes(of: x.address.sin_addr) { Array($0) }
    }

    /// Three probes 250 ms apart; if someone answers with different data for our names,
    /// new name and start over (at most ten times). Then announce twice (immediately and after 1 s).
    private func samples() async throws {
        for _ in 0..<10 {
            state.withLockedValue { $0.probes = true }
            let before = announcement
            for _ in 0..<3 {
                try await onGroup { a, s in a.probe(addresses: [s.address]) }
                try await Task.sleep(nanoseconds: 250_000_000)
                if announcement != before { break }
            }
            if announcement == before { break }
        }
        state.withLockedValue { $0.probes = false }
        try await announce()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try await announce()
    }

    func announce() async throws {
        try await onGroup { a, s in a.announcement(addresses: [s.address]) }
    }

    /// Goodbye (TTL 0), so that clients forget the server immediately; then close the socket.
    func stop() async {
        check?.cancel()
        try? await onGroup { a, s in a.announcement(addresses: [s.address], ttl: 0) }
        try? await channel?.close()
    }

    /// One message to the group per interface (set IP_MULTICAST_IF beforehand, one after another on the
    /// channel's event loop).
    private func onGroup(_ message: @escaping @Sendable (Announcement, Interface) -> DNS.Message?) async throws {
        guard let k = channel else { return }
        let (a, list) = state.withLockedValue { ($0.announcement, $0.interfaces) }
        let target = try SocketAddress(ipAddress: Self.group, port: port == Self.mdnsPort ? Self.mdnsPort : port)
        for s in list {
            if let o = k as? SocketOptionProvider {
                var adr = in_addr()
                withUnsafeMutableBytes(of: &adr) { $0.copyBytes(from: s.address) }
                try? await o.setIPMulticastIF(adr).get()
            }
            if let n = message(a, s) { try? await sendMessage(n, on: target) }
        }
    }

    private func sendMessage(_ n: DNS.Message, on target: SocketAddress) async throws {
        guard let k = channel else { return }
        let b = n.bytes()
        try await k.writeAndFlush(AddressedEnvelope(remoteAddress: target, data: k.allocator.buffer(bytes: b))).get()
    }

    // MARK: Incoming

    fileprivate func receive(_ data: [UInt8], from: SocketAddress, channel k: Channel) {
        guard let n = try? DNS.readInto(data) else { return }
        let (a, list, probes) = state.withLockedValue { ($0.announcement, $0.interfaces, $0.probes) }
        let source = Self.bytes(from)
        if n.isResponse {
            // Our own packets come back via the loopback; a conflict has different data.
            // During probing: the name is taken, new name (probing continues with it).
            // Afterwards: the name is ours, repeat the announcement (defense), do not yield.
            guard a.conflict(in: n, addresses: list.map(\.address)) else { return }
            let from = source.map(String.init).joined(separator: ".")
            if probes {
                let new = state.withLockedValue { z -> Announcement in
                    z.renames += 1
                    z.announcement = z.announcement.renamed(z.renames)
                    return z.announcement
                }
                logger.notice("Bonjour: name taken (response from \(from)), now \(new.instanceName)")
            } else {
                let now = NIODeadline.now()
                let go = state.withLockedValue { z -> Bool in
                    guard now - z.defended > .seconds(1) else { return false }
                    z.defended = now
                    return true
                }
                guard go else { return }
                logger.notice("Bonjour: \(from) announces \(a.instanceName) or \(a.hostName) with different data; defending the name")
                let p = k.eventLoop.makePromise(of: Void.self)
                p.completeWithTask { try await self.announce() }
            }
            return
        }
        guard !probes else { return }
        let legacy = from.port != Self.mdnsPort
        // Unicast response: address of the interface in the same network as the querier, otherwise all.
        let matching = list.filter { $0.inNetwork(source) }
        let addresses = (matching.isEmpty ? list : matching).map(\.address)
        guard let response = a.response(on: n, addresses: addresses, legacy: legacy) else { return }
        let p = k.eventLoop.makePromise(of: Void.self)
        p.completeWithTask {
            if response.delay { try await Task.sleep(nanoseconds: UInt64.random(in: 20_000_000...120_000_000)) }
            // Unicast only to simple resolvers: on port 5353 several responders on one
            // host share the port (SO_REUSEPORT), a unicast packet reaches only one of them.
            if legacy {
                try await self.sendMessage(response.message, on: from)
            } else {
                // To the group, per interface with its address
                try await self.onGroup { a2, s in a2.response(on: n, addresses: [s.address])?.message }
            }
        }
        p.futureResult.whenFailure { self.logger.debug("Bonjour: response not sent: \($0)") }
    }

    private final class Handler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = AddressedEnvelope<ByteBuffer>
        let responder: MDNSResponder
        init(responder: MDNSResponder) { self.responder = responder }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var e = unwrapInboundIn(data)
            guard let b = e.data.readBytes(length: e.data.readableBytes), b.count >= 12 else { return }
            responder.receive(b, from: e.remoteAddress, channel: context.channel)
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            responder.logger.debug("Bonjour: \(error)")
        }
    }
}
