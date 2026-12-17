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

/// Kleiner mDNS-Responder (RFC 6762) fuer die Ankuendigung des Servers, nur IPv4: ein UDP-Socket
/// auf 0.0.0.0:5353 (SO_REUSEADDR/SO_REUSEPORT, damit mDNSResponder bzw. Avahi daneben laufen),
/// Mitglied in 224.0.0.251 auf jeder Schnittstelle. Antworten an die Gruppe gehen einzeln je
/// Schnittstelle hinaus, jeweils mit deren Adresse im A-Eintrag.
final class MDNSResponder: @unchecked Sendable {
    static let gruppe = "224.0.0.251"
    static let mdnsPort = 5353

    struct Schnittstelle: Equatable, Sendable {
        var name: String
        var adresse: [UInt8]
        var maske: [UInt8]
        var index: Int

        func imNetz(_ a: [UInt8]) -> Bool {
            a.count == 4 && (0..<4).allSatisfy { a[$0] & maske[$0] == adresse[$0] & maske[$0] }
        }
    }

    private let logger: Logger
    private let port: Int
    private let zustand: NIOLockedValueBox<Zustand>
    private var kanal: Channel?
    private var pruefung: RepeatedTask?

    private struct Zustand {
        var ankuendigung: Ankuendigung
        var schnittstellen: [Schnittstelle] = []
        var umbenennungen = 1
        /// Letzte Verteidigung (Ankuendigung nach fremder Antwort), hoechstens einmal je Sekunde.
        var verteidigt: NIODeadline = .distantPast
        /// Waehrend der Probe (RFC 6762 8.1) wird nicht geantwortet.
        var probt = true
    }

    /// `port`: nur fuer Tests anders als 5353.
    init(ankuendigung: Ankuendigung, logger: Logger, port: Int = mdnsPort) {
        zustand = NIOLockedValueBox(Zustand(ankuendigung: ankuendigung))
        self.logger = logger
        self.port = port
    }

    var ankuendigung: Ankuendigung { zustand.withLockedValue { $0.ankuendigung } }

    /// IPv4-Schnittstellen, ueber die angekuendigt wird: mit Multicast, nicht Loopback, nicht
    /// link-lokal, keine Container-Bruecken.
    static func schnittstellen() -> [Schnittstelle] {
        let geraete = (try? System.enumerateDevices()) ?? []
        var r: [Schnittstelle] = []
        for g in geraete where g.multicastSupported {
            guard case let .v4(a)? = g.address, case let .v4(m)? = g.netmask else { continue }
            let b = withUnsafeBytes(of: a.address.sin_addr) { Array($0) }
            let mb = withUnsafeBytes(of: m.address.sin_addr) { Array($0) }
            guard b.count == 4, b[0] != 127, !(b[0] == 169 && b[1] == 254) else { continue }
            if ["docker", "veth", "br-", "virbr", "cni", "flannel", "awdl", "llw"].contains(where: { g.name.hasPrefix($0) }) { continue }
            if r.contains(where: { $0.adresse == b }) { continue }
            r.append(Schnittstelle(name: g.name, adresse: b, maske: mb, index: g.interfaceIndex))
        }
        return r
    }

    func starten(gruppe: EventLoopGroup) async throws {
        let handler = Handler(responder: self)
        let k = try await DatagramBootstrap(group: gruppe)
            .channelOption(.socketOption(.so_reuseaddr), value: 1)
            .channelOption(.socketOption(.so_reuseport), value: 1)
            .channelInitializer { $0.pipeline.addHandler(handler) }
            .bind(host: "0.0.0.0", port: port).get()
        kanal = k
        if let o = k as? SocketOptionProvider {
            try await o.setIPMulticastTTL(255).get()
            try await o.setIPMulticastLoop(1).get()
        }
        let liste = Self.schnittstellen()
        zustand.withLockedValue { $0.schnittstellen = liste }
        try await beitreten(liste)
        logger.info("Bonjour: \(ankuendigung.instanzName) auf \(liste.map { "\($0.name) \($0.adresse.map(String.init).joined(separator: "."))" }.joined(separator: ", "))")
        try await proben()
        // Schnittstellen alle 60 s pruefen (DHCP, WLAN gewechselt): neu beitreten und ankuendigen.
        pruefung = k.eventLoop.scheduleRepeatedAsyncTask(initialDelay: .seconds(60), delay: .seconds(60)) { [weak self] _ in
            guard let self else { return k.eventLoop.makeSucceededVoidFuture() }
            let neu = Self.schnittstellen()
            let alt = self.zustand.withLockedValue { z -> [Schnittstelle] in let a = z.schnittstellen; z.schnittstellen = neu; return a }
            guard neu != alt else { return k.eventLoop.makeSucceededVoidFuture() }
            self.logger.info("Bonjour: Schnittstellen jetzt \(neu.map(\.name).joined(separator: ", "))")
            let p = k.eventLoop.makePromise(of: Void.self)
            p.completeWithTask {
                try await self.beitreten(neu.filter { n in !alt.contains { $0.adresse == n.adresse } })
                try await self.ankuendigen()
            }
            return p.futureResult
        }
    }

    private func beitreten(_ liste: [Schnittstelle]) async throws {
        guard let k = kanal as? MulticastChannel else { return }
        let g = try SocketAddress(ipAddress: Self.gruppe, port: Self.mdnsPort)
        let geraete = (try? System.enumerateDevices()) ?? []
        for s in liste {
            guard let d = geraete.first(where: { $0.name == s.name && $0.address.map(Self.bytes) == s.adresse }) else { continue }
            do { try await k.joinGroup(g, device: d).get() } catch {
                logger.warning("Bonjour: Gruppe auf \(s.name) nicht beigetreten: \(error)")
            }
        }
    }

    static func bytes(_ a: SocketAddress) -> [UInt8] {
        guard case let .v4(x) = a else { return [] }
        return withUnsafeBytes(of: x.address.sin_addr) { Array($0) }
    }

    /// Drei Proben im Abstand von 250 ms; antwortet jemand mit anderen Daten fuer unsere Namen,
    /// neuer Name und von vorn (hoechstens zehnmal). Danach zweimal ankuendigen (sofort und nach 1 s).
    private func proben() async throws {
        for _ in 0..<10 {
            zustand.withLockedValue { $0.probt = true }
            let vorher = ankuendigung
            for _ in 0..<3 {
                try await anGruppe { a, s in a.probe(adressen: [s.adresse]) }
                try await Task.sleep(nanoseconds: 250_000_000)
                if ankuendigung != vorher { break }
            }
            if ankuendigung == vorher { break }
        }
        zustand.withLockedValue { $0.probt = false }
        try await ankuendigen()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try await ankuendigen()
    }

    func ankuendigen() async throws {
        try await anGruppe { a, s in a.ankuendigung(adressen: [s.adresse]) }
    }

    /// Abschied (TTL 0), damit Clients den Server sofort vergessen; dann den Socket schliessen.
    func beenden() async {
        pruefung?.cancel()
        try? await anGruppe { a, s in a.ankuendigung(adressen: [s.adresse], ttl: 0) }
        try? await kanal?.close()
    }

    /// Je Schnittstelle eine Nachricht an die Gruppe (IP_MULTICAST_IF davor setzen, auf dem
    /// Event-Loop des Kanals nacheinander).
    private func anGruppe(_ nachricht: @escaping @Sendable (Ankuendigung, Schnittstelle) -> DNS.Nachricht?) async throws {
        guard let k = kanal else { return }
        let (a, liste) = zustand.withLockedValue { ($0.ankuendigung, $0.schnittstellen) }
        let ziel = try SocketAddress(ipAddress: Self.gruppe, port: port == Self.mdnsPort ? Self.mdnsPort : port)
        for s in liste {
            if let o = k as? SocketOptionProvider {
                var adr = in_addr()
                withUnsafeMutableBytes(of: &adr) { $0.copyBytes(from: s.adresse) }
                try? await o.setIPMulticastIF(adr).get()
            }
            if let n = nachricht(a, s) { try? await senden(n, an: ziel) }
        }
    }

    private func senden(_ n: DNS.Nachricht, an ziel: SocketAddress) async throws {
        guard let k = kanal else { return }
        let b = n.bytes()
        try await k.writeAndFlush(AddressedEnvelope(remoteAddress: ziel, data: k.allocator.buffer(bytes: b))).get()
    }

    // MARK: Eingang

    fileprivate func empfangen(_ daten: [UInt8], von: SocketAddress, kanal k: Channel) {
        guard let n = try? DNS.lies(daten) else { return }
        let (a, liste, probt) = zustand.withLockedValue { ($0.ankuendigung, $0.schnittstellen, $0.probt) }
        let quelle = Self.bytes(von)
        if n.istAntwort {
            // Eigene Pakete kommen ueber die Schleife zurueck; ein Konflikt hat andere Daten.
            // Waehrend der Probe: Name ist vergeben, neuer Name (die Probe laeuft damit weiter).
            // Danach: der Name gehoert uns, Ankuendigung wiederholen (Verteidigung), nicht nachgeben.
            guard a.konflikt(in: n, adressen: liste.map(\.adresse)) else { return }
            let von = quelle.map(String.init).joined(separator: ".")
            if probt {
                let neu = zustand.withLockedValue { z -> Ankuendigung in
                    z.umbenennungen += 1
                    z.ankuendigung = z.ankuendigung.umbenannt(z.umbenennungen)
                    return z.ankuendigung
                }
                logger.notice("Bonjour: Name belegt (Antwort von \(von)), jetzt \(neu.instanzName)")
            } else {
                let jetzt = NIODeadline.now()
                let los = zustand.withLockedValue { z -> Bool in
                    guard jetzt - z.verteidigt > .seconds(1) else { return false }
                    z.verteidigt = jetzt
                    return true
                }
                guard los else { return }
                logger.notice("Bonjour: \(von) kuendigt \(a.instanzName) oder \(a.hostName) mit anderen Daten an; Name wird verteidigt")
                let p = k.eventLoop.makePromise(of: Void.self)
                p.completeWithTask { try await self.ankuendigen() }
            }
            return
        }
        guard !probt else { return }
        let legacy = von.port != Self.mdnsPort
        // Unicast-Antwort: Adresse der Schnittstelle im selben Netz wie der Fragende, sonst alle.
        let passend = liste.filter { $0.imNetz(quelle) }
        let adressen = (passend.isEmpty ? liste : passend).map(\.adresse)
        guard let antwort = a.antwort(auf: n, adressen: adressen, legacy: legacy) else { return }
        let p = k.eventLoop.makePromise(of: Void.self)
        p.completeWithTask {
            if antwort.verzoegern { try await Task.sleep(nanoseconds: UInt64.random(in: 20_000_000...120_000_000)) }
            // Unicast nur an einfache Resolver: Auf Port 5353 teilen sich mehrere Responder eines
            // Rechners den Port (SO_REUSEPORT), ein Unicast-Paket erreicht nur einen davon.
            if legacy {
                try await self.senden(antwort.nachricht, an: von)
            } else {
                // An die Gruppe, je Schnittstelle mit ihrer Adresse
                try await self.anGruppe { a2, s in a2.antwort(auf: n, adressen: [s.adresse])?.nachricht }
            }
        }
        p.futureResult.whenFailure { self.logger.debug("Bonjour: Antwort nicht gesendet: \($0)") }
    }

    private final class Handler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = AddressedEnvelope<ByteBuffer>
        let responder: MDNSResponder
        init(responder: MDNSResponder) { self.responder = responder }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var e = unwrapInboundIn(data)
            guard let b = e.data.readBytes(length: e.data.readableBytes), b.count >= 12 else { return }
            responder.empfangen(b, von: e.remoteAddress, kanal: context.channel)
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            responder.logger.debug("Bonjour: \(error)")
        }
    }
}
