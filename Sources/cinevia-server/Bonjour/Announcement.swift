import CineviaProtocol

/// What the server announces via DNS-SD (RFC 6763) and how it answers queries. Pure, without
/// network: the responder (`MDNSResponder`) passes messages in and sends the responses.
///
///     _services._dns-sd._udp.local  PTR  _cinevia._tcp.local
///     _cinevia._tcp.local           PTR  <Name>._cinevia._tcp.local
///     <Name>._cinevia._tcp.local    SRV  0 0 <Port> <host>-cinevia.local
///     <Name>._cinevia._tcp.local    TXT  server_id=... key_fingerprint=... protocol_version=... name=...
///     <host>-cinevia.local          A    <IPv4 of the interface>
///
/// The same (PTR, SRV, TXT, enumeration) once more under the old service name from `LegacyV1.bonjourServices` (`further`), so that
/// apps from before the rename (server session 77) still find the server. Host name and A exist only once.
///
/// The host name gets its own suffix, so that the system's responder (mDNSResponder,
/// Avahi), which already answers `<host>.local`, sees no conflict.
struct Announcement: Sendable, Equatable {
    var instance: String
    var host: String
    var port: UInt16
    var txt: [String]
    var service = Product.bonjourService
    /// Additionally announced services (old names), with the same instance and the same host.
    var further = LegacyV1.bonjourServices
    static let ttlShort: UInt32 = 120     // SRV, A (bound to the host)
    static let ttlLong: UInt32 = 4500    // PTR, TXT

    /// TXT records of the service (openapi.yaml, other interfaces; conformance.md K1). `tls`
    /// is always present, so a client does not have to guess; with TLS always the key fingerprint,
    /// as `fingerprint` (the name the app reads) and `key_fingerprint` (as in `/server`).
    /// `server_id` as in `/server`: this way a client recognizes a paired server with a new address
    /// already during discovery (note from the app session, docs/offen.md 0q).
    static func txt(name: String, tls: Bool, fingerprint: String?, serverId: String? = nil) -> [(String, String)] {
        // `version` stays the v1 protocol version: app build 18 reads it (LegacyV1.txt adds its other names)
        var t = [("version", LegacyV1.protocolVersion), ("protocol_version", WireProtocol.version), ("name", name),
                 ("path", "/api/\(Product.apiVersion)"), ("tls", tls ? "1" : "0")]
        if let serverId { t.append(("server_id", serverId)) }
        if tls, let f = fingerprint { t += [("fingerprint", f), ("key_fingerprint", f)] }
        return t + LegacyV1.txt(fingerprint: tls ? fingerprint : nil)
    }

    init(name: String, computer: String, port: UInt16, txt: [(String, String)]) {
        instance = Self.label(name)
        host = Self.hostlabel(computer) + "-" + Product.identifier
        self.port = port
        self.txt = txt.map { "\($0.0)=\($0.1)" }
    }

    /// DNS label: at most 63 bytes UTF-8, no dots at the edges (inner dots are allowed, but
    /// confuse many clients, hence replaced by spaces).
    static func label(_ s: String) -> String {
        var t = s.replacingOccurrences(".", " ")
        if t.isEmpty { t = Product.name }
        while t.utf8.count > 63 { t.removeLast() }
        return t
    }

    /// Host name as a host label: letters, digits, hyphen.
    static func hostlabel(_ s: String) -> String {
        let first = s.split(separator: ".").first.map(String.init) ?? s
        var t = String(first.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        while t.hasPrefix("-") { t.removeFirst() }
        while t.hasSuffix("-") { t.removeLast() }
        if t.isEmpty { t = "server" }
        return String(t.prefix(40))
    }

    var serviceName: DNS.Name { DNS.Name(service + ".local") }
    var instanceName: DNS.Name { instanceName(serviceName) }
    func instanceName(_ d: DNS.Name) -> DNS.Name { DNS.Name([instance] + d.labels) }
    var hostName: DNS.Name { DNS.Name([host, "local"]) }
    /// All announced services, our own first.
    var serviceNames: [DNS.Name] { ([service] + further.filter { $0 != service }).map { DNS.Name($0 + ".local") } }
    static let enumeration = DNS.Name("_services._dns-sd._udp.local")

    /// Records of our own service (`service`; `forValue`: of another one from `serviceNames`).
    func items(addresses: [[UInt8]], ttl: UInt32? = nil, forValue d: DNS.Name? = nil) -> (ptr: DNS.Entry, srv: DNS.Entry, txt: DNS.Entry, a: [DNS.Entry], types: DNS.Entry) {
        let d = d ?? serviceName
        let name = instanceName(d)
        let ptr = DNS.Entry(name: d, type: DNS.ptr, ttl: ttl ?? Self.ttlLong, data: .ptr(name))
        let srv = DNS.Entry(name: name, type: DNS.srv, flush: true, ttl: ttl ?? Self.ttlShort,
                              data: .srv(priority: 0, weight: 0, port: port, target: hostName))
        let txt = DNS.Entry(name: name, type: DNS.txt, flush: true, ttl: ttl ?? Self.ttlLong, data: .txt(txt))
        let a = addresses.map { DNS.Entry(name: hostName, type: DNS.a, flush: true, ttl: ttl ?? Self.ttlShort, data: .a($0)) }
        let types = DNS.Entry(name: Self.enumeration, type: DNS.ptr, ttl: ttl ?? Self.ttlLong, data: .ptr(d))
        return (ptr, srv, txt, a, types)
    }

    /// Unsolicited response (announcement) or, with `ttl: 0`, goodbye: per service PTR, SRV, TXT, then A,
    /// then the enumeration per service.
    func announcement(addresses: [[UInt8]], ttl: UInt32? = nil) -> DNS.Message {
        let all = serviceNames.map { items(addresses: addresses, ttl: ttl, forValue: $0) }
        return DNS.Message(flags: DNS.Message.responseFlags,
                             responses: all.flatMap { [$0.ptr, $0.srv, $0.txt] } + all[0].a + all.map(\.types))
    }

    /// Probe (RFC 6762, 8.1): query ANY for instance (per service) and host, our own records as authority.
    func probe(addresses: [[UInt8]]) -> DNS.Message {
        let all = serviceNames.map { items(addresses: addresses, forValue: $0) }
        return DNS.Message(questions: serviceNames.map { DNS.Question(name: instanceName($0), type: DNS.any, unicast: true) }
                                 + [DNS.Question(name: hostName, type: DNS.any, unicast: true)],
                             authority: all.flatMap { [$0.srv, $0.txt] } + all[0].a)
    }

    struct Response: Equatable, Sendable {
        var message: DNS.Message
        /// Only shared records (PTR): RFC 6762 6 requires a 20-120 ms delay.
        var delay: Bool
        var unicast: Bool
    }

    /// Response to a query, or nil. `legacy`: the query did not come from port 5353 (simple
    /// resolver), then unicast with the same ID, questions repeated, TTL at most 10 s.
    func response(on n: DNS.Message, addresses: [[UInt8]], legacy: Bool = false) -> Response? {
        guard !n.isResponse, !n.questions.isEmpty else { return nil }
        let ttl: UInt32? = legacy ? 10 : nil
        let e = items(addresses: addresses, ttl: ttl)
        let per = serviceNames.map { items(addresses: addresses, ttl: ttl, forValue: $0) }
        var responses: [DNS.Entry] = [], addition: [DNS.Entry] = []
        var onlyUnique = true, unicast = legacy
        func extra(_ x: DNS.Entry, _ list: inout [DNS.Entry]) { if !list.contains(x) { list.append(x) } }
        for f in n.questions where f.dnsClass == DNS.classIN || f.dnsClass == 255 {
            let all = f.type == DNS.any
            if let d = per.first(where: { $0.ptr.name == f.name }), f.type == DNS.ptr || all {
                // Known-answer suppression: if our PTR with more than half its TTL is already in the query, stay silent.
                if n.responses.contains(where: { $0.type == DNS.ptr && $0.data == d.ptr.data && $0.ttl > d.ptr.ttl / 2 }) { continue }
                extra(d.ptr, &responses); onlyUnique = false
                extra(d.srv, &addition); extra(d.txt, &addition); for a in e.a { extra(a, &addition) }
            } else if f.name == Self.enumeration && (f.type == DNS.ptr || all) {
                for d in per { extra(d.types, &responses) }
                onlyUnique = false
            } else if let d = per.first(where: { $0.srv.name == f.name }) {
                if f.type == DNS.srv || all { extra(d.srv, &responses); for a in e.a { extra(a, &addition) } }
                if f.type == DNS.txt || all { extra(d.txt, &responses) }
            } else if f.name == hostName && (f.type == DNS.a || all) {
                for a in e.a { extra(a, &responses) }
            } else if f.name == hostName && f.type == DNS.aaaa {
                // No IPv6: NSEC says "does not exist" instead of silence (RFC 6762 6.1), A as additional record.
                extra(nsec(hostName, types: [DNS.a], ttl: e.srv.ttl), &responses)
                for a in e.a { extra(a, &addition) }
            } else { continue }
            if f.unicast { unicast = true }
        }
        guard !responses.isEmpty else { return nil }
        addition.removeAll { responses.contains($0) }
        var m = DNS.Message(flags: DNS.Message.responseFlags, responses: responses, addition: addition)
        if legacy {
            m.id = n.id
            m.questions = n.questions.map { var f = $0; f.unicast = false; return f }
            // No cache-flush bit to simple resolvers
            for i in m.responses.indices { m.responses[i].flush = false }
            for i in m.addition.indices { m.addition[i].flush = false }
        }
        return Response(message: m, delay: !onlyUnique && !legacy, unicast: unicast)
    }

    /// NSEC with a bitmap for `types` (types below 256).
    func nsec(_ name: DNS.Name, types: [UInt16], ttl: UInt32) -> DNS.Entry {
        var d: [UInt8] = []
        name.bytes(&d)
        let highest = Int(types.max() ?? 0)
        var bitmap = [UInt8](repeating: 0, count: highest / 8 + 1)
        for t in types { bitmap[Int(t) / 8] |= 0x80 >> (UInt8(t) % 8) }
        d += [0, UInt8(bitmap.count)] + bitmap
        return DNS.Entry(name: name, type: DNS.nsec, flush: true, ttl: ttl, data: .raw(d))
    }

    /// Conflict: a foreign response names our instance or our host with different data.
    func conflict(in n: DNS.Message, addresses: [[UInt8]]) -> Bool {
        let per = serviceNames.map { items(addresses: addresses, forValue: $0) }
        let our = per.flatMap { [$0.srv, $0.txt] } + per[0].a
        let names = per.map(\.srv.name) + [hostName]
        for x in n.responses + n.addition where names.contains(x.name) {
            guard [DNS.srv, DNS.txt, DNS.a].contains(x.type), x.ttl > 0 else { continue }
            if !our.contains(where: { $0.type == x.type && $0.name == x.name && $0.data == x.data }) { return true }
        }
        return false
    }

    /// After a conflict: `Name (2)`, `Name (3)`, ... or `host-cinevia-2`.
    func renamed(_ n: Int) -> Announcement {
        var x = self
        let base = instance.hasSuffix(")") && instance.contains(" (") ? String(instance[..<instance.range(of: " (", options: .backwards)!.lowerBound]) : instance
        x.instance = Self.label(base + " (\(n))")
        let h = host.split(separator: "-").last.map { Int($0) != nil } == true ? String(host[..<host.lastIndex(of: "-")!]) : host
        x.host = h + "-\(n)"
        return x
    }
}

private extension String {
    func replacingOccurrences(_ a: Character, _ b: String) -> String {
        var r = ""
        for c in self { if c == a { r += b } else { r.append(c) } }
        return r.trimmingCharactersSpaces()
    }

    func trimmingCharactersSpaces() -> String {
        var s = Substring(self)
        while s.first == " " { s.removeFirst() }
        while s.last == " " { s.removeLast() }
        return String(s)
    }

    func range(of s: String, options: BackwardsOption) -> Range<String.Index>? {
        var i = endIndex
        while i > startIndex {
            i = index(before: i)
            if self[i...].hasPrefix(s) { return i..<index(i, offsetBy: s.count) }
        }
        return nil
    }
}

private enum BackwardsOption { case backwards }
