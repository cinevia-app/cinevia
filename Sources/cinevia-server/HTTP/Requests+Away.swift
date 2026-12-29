import CineviaProtocol
import NIOCore
import NIOHTTP1

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif

/// Asks a service outside the home whether the router lets the away port through (services/reach-check). Only on request.
/// The service gets a port number and returns which key answers there; whether it is ours is decided here.
struct AwayChecker: Sendable {
    /// `awayPort`; nil = off.
    var port: Int?
    /// `https://.../v1/check` (configuration `awayCheck`); nil = no check.
    var url: String?
    var fetch: @Sendable (_ url: String, _ body: [UInt8]) async throws -> Fetch.Response = { url, body in
        // Own User-Agent: the usual one names version and contact, which are none of the service's business
        try await Fetch.fetch(url, header: [("Content-Type", "application/json"), ("User-Agent", Product.name)], atMost: 4096,
                              timeout: .seconds(25), method: .POST, body: body)
    }

    private struct Answer: Decodable { var address: String; var port: Int; var result: String; var key: String? }

    /// Port as the router shows it: the first configured address may name a different one than `awayPort`.
    func outside(_ addresses: [String]) -> Int? {
        addresses.lazy.compactMap { AwayPlace.parse($0, standard: port ?? 0)?.port }.first ?? port
    }

    /// `report`: why the service did not help, for the log.
    func run(url: String, port: Int, addresses: [String], ownKey: String, report: @Sendable (String) -> Void = { _ in }) async -> AwayCheck {
        let r: Fetch.Response
        do { r = try await fetch(url, Array(#"{"port":\#(port)}"#.utf8)) } catch {
            report(String("\(error)".prefix(300)))
            return AwayCheck(status: .unavailable, port: port)
        }
        if r.status == 429 { return AwayCheck(status: .tooMany, port: port) }
        guard r.status == 200, let a = try? JSON.decode(Answer.self, r.body), a.port == port,
              let seen = try? SocketAddress(ipAddress: a.address, port: 0), let address = seen.ipAddress else {
            report("unusable answer (HTTP \(r.status))")
            return AwayCheck(status: .unavailable, port: port)
        }
        func result(_ s: AwayCheckStatus) -> AwayCheck { AwayCheck(status: s, address: address, port: port) }
        switch a.result {
        case "refused", "timeout", "unreachable": return result(.closed)
        case "no_tls": return result(.otherDevice)
        case "answer":
            guard let key = a.key else { return AwayCheck(status: .unavailable, port: port) }
            guard key == ownKey else { return result(.otherDevice) }
            // Resolving names blocks
            let leads = try? await Updater.inBackground {
                addresses.contains { x in
                    guard let p = AwayPlace.parse(x, standard: port), p.port == port else { return false }
                    return AwayPlace.resolve(p.host, seen.protocol == .inet6 ? AF_INET6 : AF_INET).contains(address)
                }
            }
            return result(leads == true ? .reachable : .otherAddress)
        default: return AwayCheck(status: .unavailable, port: port)
        }
    }
}

extension AwayPlace {
    /// Addresses of one family for a name or an address, as text; blocks. Asking for the family on purpose: a router's name often
    /// has both, and the system may return IPv6 first.
    static func resolve(_ host: String, _ family: CInt) -> [String] {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = family
        guard getaddrinfo(host, nil, &hints, &list) == 0, let list else { return [] }
        defer { freeaddrinfo(list) }
        var r: [String] = []
        for i in sequence(first: list, next: { $0.pointee.ai_next }) where i.pointee.ai_family == family {
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard let a = i.pointee.ai_addr, getnameinfo(a, i.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let t = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            // macOS turns an IPv4 address into ::ffff:a.b.c.d when asked for IPv6
            if !t.hasPrefix("::ffff:"), !r.contains(t) { r.append(t) }
        }
        return r
    }
}

/// Access from the internet: what is set up, switching it, check from outside (permission `manage`, only at home).
extension RequestHandler {
    func awayInfo(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        json(context, k, .ok, JSON.encode(awayInfo(context.channel.localAddress)))
    }

    private func awayInfo(_ used: SocketAddress?) -> AwayInfo {
        let c = services.awayCheck, suggested = services.away.suggestedPort
        return AwayInfo(port: c.port, addresses: services.awayPlace?.addresses ?? services.away.setting.addresses,
                        checkService: c.port == nil ? nil : c.url.flatMap { Fetch.parse($0)?.computer }, suggestedPort: suggested,
                        localAddress: suggested == nil ? nil : AwayAccess.localAddress(used),
                        container: suggested != nil && AwayAccess.inContainer ? true : nil,
                        approval: services.away.setting.approval == true)
    }

    /// `PATCH /away`: takes effect at once, without a restart; missing fields stay.
    func awayChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let c = readInto(AwayChange.self, context, k, content) else { return }
        let known = AwayChange.CodingKeys.allCases.map(\.rawValue)
        // A typo would otherwise give 200 without effect
        if let foreign = (try? JSON.decode([String: JSONValue].self, content))?.keys.sorted().first(where: { !known.contains($0) }) {
            return invalid(context, k, foreign, Message("value_unknown_known", ["value": .text(foreign), "known": .text(known.joined(separator: ", "))]))
        }
        let away = services.away, used = context.channel.localAddress
        let p = context.eventLoop.makePromise(of: Bool.self)
        p.completeWithTask { try await away.change(c) }
        p.futureResult.assumeIsolated().whenComplete { r in
            switch r {
            case let .success(changed):
                let info = self.awayInfo(used)
                if changed {
                    let text = info.port.map { "on, port \($0), addresses: \(info.addresses.isEmpty ? "none" : info.addresses.joined(separator: ", "))" } ?? "off"
                    let approval = info.approval == true ? ", new devices need approval" : ""
                    self.services.logger.notice("Access from the internet: \(text)\(approval)")
                    self.services.audit.writeFile("away", from: t.id, text + approval)
                }
                self.json(context, k, .ok, JSON.encode(info))
            case let .failure(AwayAccess.Problem.invalid(field, m)): self.invalid(context, k, field, m)
            case let .failure(AwayAccess.Problem.conflict(m)): self.failure(context, k, .conflict, "invalid_request", m)
            case let .failure(f):
                self.services.logger.error("Access from the internet not changed: \(f)")
                self.failure(context, k, .internalServerError, "internal", Message("internal"))
            }
        }
    }

    func awayCheck(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let c = services.awayCheck, addresses = services.awayPlace?.addresses ?? []
        guard let port = c.outside(addresses), c.port != nil, let key = services.keyFingerprint else {
            return failure(context, k, .conflict, "invalid_request", Message("away_off"))
        }
        guard let url = c.url else { return failure(context, k, .conflict, "invalid_request", Message("away_check_off")) }
        services.audit.writeFile("away_check", from: t.id, "port \(port)")
        let p = context.eventLoop.makePromise(of: AwayCheck.self)
        let logger = services.logger
        p.completeWithTask {
            await c.run(url: url, port: port, addresses: addresses, ownKey: key) { logger.warning("Check from outside: \($0)") }
        }
        p.futureResult.assumeIsolated().whenSuccess { r in self.json(context, k, .ok, JSON.encode(r)) }
    }
}
