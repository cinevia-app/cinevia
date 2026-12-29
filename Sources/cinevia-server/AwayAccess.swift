#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol
import Logging
import NIOConcurrencyHelpers
import NIOCore

/// Switches the access from the internet on and off while the server runs (`PATCH /away`).
///
/// What was switched here lives in `away.json` in the data directory and takes precedence over `awayPort` and `awayAddresses` in
/// configuration.json. The file is deliberately not part of a backup: restoring one must never open a port by itself.
final class AwayAccess: Sendable {
    struct Setting: Codable, Equatable, Sendable {
        var enabled = false
        var port: Int?
        /// As entered; without a port the one of the server applies, also after it changes.
        var addresses: [String] = []
        /// Devices that redeem an invitation wait for approval; optional, because files from before do not have it.
        var approval: Bool?
    }

    /// Everything that came in through one listener, so that switching off ends it, also a connection accepted just now.
    final class Door: Sendable {
        private struct Inside { var shut = false; var channels: [ObjectIdentifier: any Channel] = [:] }
        private let inside = NIOLockedValueBox(Inside())

        /// false: already shut, the connection must not go on.
        func enter(_ c: any Channel) -> Bool {
            let id = ObjectIdentifier(c)
            guard inside.withLockedValue({ s in if !s.shut { s.channels[id] = c }; return !s.shut }) else { return false }
            c.closeFuture.whenComplete { _ in self.inside.withLockedValue { $0.channels[id] = nil } }
            return true
        }

        func shut() {
            for c in inside.withLockedValue({ s in s.shut = true; return Array(s.channels.values) }) { OpenChannels.cut(c) }
        }
    }

    enum Problem: Error {
        case invalid(String, Message)
        case conflict(Message)
        case notSaved(String)
    }

    typealias Open = @Sendable (_ port: Int, _ door: Door) async throws -> any Channel

    private struct State {
        var setting = Setting()
        /// Set while the port is open (or by a test).
        var place: AwayPlace?
        var checker = AwayChecker()
        var page = InvitationLink.appPage
        var homePort = 0
        var path: String?
        var open: Open?
        var listener: (channel: any Channel, door: Door)?
        var last: Task<Bool, any Error>?
    }
    private let state = NIOLockedValueBox(State())

    var place: AwayPlace? {
        get { state.withLockedValue { $0.place } }
        set { state.withLockedValue { $0.place = newValue } }
    }
    var checker: AwayChecker {
        get { state.withLockedValue { $0.checker } }
        set { state.withLockedValue { $0.checker = newValue } }
    }
    /// As set, also while switched off.
    var setting: Setting { state.withLockedValue { $0.setting } }
    /// Only for tests, which open their away port themselves.
    var approvalForTests: Bool? {
        get { setting.approval }
        set { state.withLockedValue { $0.setting.approval = newValue } }
    }

    /// Port for switching on without naming one; nil: cannot be switched (no TLS). All of these fit into a code.
    var suggestedPort: Int? { state.withLockedValue { $0.open == nil ? nil : Self.port($0.setting, home: $0.homePort) } }

    private static func port(_ s: Setting, home: Int) -> Int {
        s.port ?? InvitationCode.ports.first { $0 >= 1024 && $0 != home } ?? 48444
    }

    /// At startup: the saved setting, otherwise configuration.json. A failure does not stop the server at home.
    func start(configuration k: Configuration, path: String?, logger: Logger, open: Open?) async {
        var s = Setting(enabled: k.awayPort != nil, port: k.awayPort, addresses: k.awayAddresses)
        if let path, Posix.info(path) != nil {
            // Unreadable: stay closed instead of falling back to a configuration that may say "open"
            s = Setting()
            if let b = Posix.readFile(path, atMost: 1 << 16), let saved = try? JSONDecoder().decode(Setting.self, from: Data(b)) { s = saved }
            else { logger.error("\(path) is not readable; access from the internet stays off") }
        }
        let read = s
        state.withLockedValue {
            $0.setting = read
            $0.page = k.awayPage.isEmpty ? InvitationLink.appPage : k.awayPage
            $0.checker.url = k.awayCheck.isEmpty ? nil : k.awayCheck
            $0.homePort = k.port
            $0.path = path
            $0.open = open
        }
        guard read.enabled else { return }
        guard let open else { return logger.error("Access from the internet needs TLS; it stays off") }
        let port = Self.port(read, home: k.port)
        guard port != k.port else { return logger.error("Away port \(port) is the normal port; access from the internet stays off") }
        do {
            let door = Door()
            take(read, port: port, listener: (try await open(port, door), door))
            logger.notice("Away port \(port) open: catalog and playback only, only for access released for it. Forward this port in the router, never \(k.port)")
        } catch { logger.error("Away port \(port) not opened: \(error)") }
    }

    /// Checks and applies a change; true if something is different. One after the other: two at once would open two ports.
    func change(_ c: AwayChange) async throws -> Bool {
        let t = state.withLockedValue { s in
            let before = s.last
            let t = Task { _ = await before?.result; return try await self.apply(c) }
            s.last = t
            return t
        }
        return try await t.value
    }

    private func apply(_ c: AwayChange) async throws -> Bool {
        let s = state.withLockedValue { $0 }
        guard let open = s.open else { throw Problem.conflict(Message("away_no_tls")) }
        var new = s.setting
        if let e = c.enabled { new.enabled = e }
        if let a = c.approval { new.approval = a ? true : nil }
        if let p = c.port {
            guard (1024...65535).contains(p), p != s.homePort else { throw Problem.invalid("port", Message("away_port_range", ["port": .whole(s.homePort)])) }
            new.port = p
        }
        let port = Self.port(new, home: s.homePort)
        new.port = port
        if let a = c.addresses { new.addresses = try Self.addresses(a, port: port) }
        let isOpen = s.listener != nil
        guard new != s.setting || new.enabled != isOpen else { return false }

        // First open, then save, then let go of the old one: whatever fails leaves everything as it was
        var listener = s.listener
        let fresh = new.enabled && (!isOpen || s.place == nil || s.checker.port != port)
        if fresh {
            let door = Door()
            do { listener = (try await open(port, door), door) } catch {
                throw Problem.conflict(Message("away_port_busy", ["port": .whole(port)]))
            }
        }
        do { try save(new, s.path) } catch {
            if fresh, let l = listener { await Self.shut(l) }
            throw Problem.notSaved("\(error)")
        }
        take(new, port: port, listener: new.enabled ? listener : nil)
        if let old = s.listener, fresh || !new.enabled { await Self.shut(old) }
        return true
    }

    private func take(_ s: Setting, port: Int, listener: (channel: any Channel, door: Door)?) {
        state.withLockedValue {
            $0.setting = s
            $0.listener = listener
            $0.checker.port = listener == nil ? nil : port
            $0.place = listener == nil ? nil
                : AwayPlace(addresses: s.addresses.compactMap { AwayPlace.parse($0, standard: port) }.map(AwayPlace.text), page: $0.page)
        }
    }

    private static func shut(_ l: (channel: any Channel, door: Door)) async {
        try? await l.channel.close()
        l.door.shut()
    }

    private func save(_ s: Setting, _ path: String?) throws {
        guard let path else { return }
        try Certificate.writeFile(String(decoding: JSONEncoder().encode(s), as: UTF8.self) + "\n", after: path, permissions: 0o600)
    }

    /// Checked addresses; the server's own port is left out, so that they follow when it changes.
    static func addresses(_ list: [String], port: Int) throws -> [String] {
        guard list.count <= 4 else { throw Problem.invalid("addresses", Message("away_address")) }
        return try list.map { a in
            guard let p = AwayPlace.parse(a, standard: port) else { throw Problem.invalid("addresses", Message("away_address")) }
            let name = p.host.lowercased()
            if LocalNetwork.contains(p.host) || !name.contains(where: { $0 == "." || $0 == ":" }) || name.hasSuffix(".local") || name == "fritz.box" || name.hasSuffix(".fritz.box") {
                throw Problem.invalid("addresses", Message("away_address_local"))
            }
            return p.port != port ? AwayPlace.text(p) : p.host.contains(":") ? "[\(p.host)]" : p.host
        }
    }

    /// This computer in the home network, for the forward in the router: the address the browser came in with, or the only one.
    static func localAddress(_ used: SocketAddress?) -> String? {
        guard !inContainer else { return nil }
        let all = MDNSResponder.interfaces().map { $0.address.map(String.init).joined(separator: ".") }
        if let u = used.map(Connections.network), all.contains(u) { return u }
        return all.count == 1 ? all[0] : nil
    }

    /// Docker or Podman: the port must also be published there.
    static let inContainer = Posix.info("/.dockerenv") != nil || Posix.info("/run/.containerenv") != nil
}
