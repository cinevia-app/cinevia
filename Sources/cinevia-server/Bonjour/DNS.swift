/// DNS messages for multicast DNS (RFC 1035, RFC 6762): reading with name compression, writing
/// without compression (the responses stay small). Only what the responder needs: PTR, SRV, TXT, A,
/// everything else as raw data.
enum DNS {
    static let a: UInt16 = 1, ptr: UInt16 = 12, txt: UInt16 = 16, aaaa: UInt16 = 28, srv: UInt16 = 33, nsec: UInt16 = 47, any: UInt16 = 255
    static let classIN: UInt16 = 1

    /// Name as a sequence of labels; case-insensitive comparison (ASCII).
    struct Name: Hashable, CustomStringConvertible, Sendable {
        var labels: [String]

        init(_ labels: [String]) { self.labels = labels }
        init(_ text: String) {
            labels = text.split(separator: ".", omittingEmptySubsequences: true).map(String.init)
        }

        var small: [String] { labels.map { $0.lowercased() } }
        static func == (a: Name, b: Name) -> Bool { a.small == b.small }
        func hash(into h: inout Hasher) { h.combine(small) }
        var description: String { labels.joined(separator: ".") + "." }

        func bytes(_ b: inout [UInt8]) {
            for l in labels {
                let u = Array(l.utf8.prefix(63))
                b.append(UInt8(u.count))
                b += u
            }
            b.append(0)
        }
    }

    struct Question: Equatable, Sendable {
        var name: Name
        var type: UInt16
        var dnsClass: UInt16 = classIN
        /// QU bit: response via unicast requested.
        var unicast = false
    }

    enum RecordData: Equatable, Sendable {
        case ptr(Name)
        case srv(priority: UInt16, weight: UInt16, port: UInt16, target: Name)
        case txt([String])
        case a([UInt8])
        /// What the responder itself never writes (AAAA, NSEC, ...): raw, names inside not resolved.
        case raw([UInt8])
    }

    struct Entry: Equatable, Sendable {
        var name: Name
        var type: UInt16
        var dnsClass: UInt16 = classIN
        /// Cache-flush bit (unique records: SRV, TXT, A).
        var flush = false
        var ttl: UInt32
        var data: RecordData
    }

    struct Message: Equatable, Sendable {
        var id: UInt16 = 0
        var flags: UInt16 = 0
        var questions: [Question] = []
        var responses: [Entry] = []
        var authority: [Entry] = []
        var addition: [Entry] = []

        var isResponse: Bool { flags & 0x8000 != 0 }
        static let responseFlags: UInt16 = 0x8400   // QR, AA

        func bytes() -> [UInt8] {
            var b: [UInt8] = []
            b.reserveCapacity(512)
            for w in [id, flags, UInt16(questions.count), UInt16(responses.count), UInt16(authority.count), UInt16(addition.count)] {
                b += [UInt8(w >> 8), UInt8(w & 0xFF)]
            }
            for f in questions {
                f.name.bytes(&b)
                b += DNS.be16(f.type) + DNS.be16(f.dnsClass | (f.unicast ? 0x8000 : 0))
            }
            for e in responses + authority + addition { e.bytes(&b) }
            return b
        }
    }

    enum Problem: Error, Equatable { case short, pointer, label }

    static func be16(_ w: UInt16) -> [UInt8] { [UInt8(w >> 8), UInt8(w & 0xFF)] }
    static func be32(_ w: UInt32) -> [UInt8] { [UInt8(w >> 24), UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF)] }

    // MARK: Reading

    struct Reader {
        let b: [UInt8]
        var p = 0

        mutating func u8() throws -> UInt8 {
            guard p < b.count else { throw Problem.short }
            defer { p += 1 }
            return b[p]
        }
        mutating func u16() throws -> UInt16 { UInt16(try u8()) << 8 | UInt16(try u8()) }
        mutating func u32() throws -> UInt32 { UInt32(try u16()) << 16 | UInt32(try u16()) }
        mutating func bytes(_ n: Int) throws -> [UInt8] {
            guard n >= 0, p + n <= b.count else { throw Problem.short }
            defer { p += n }
            return Array(b[p..<(p + n)])
        }

        /// Name starting at `p`, following pointers (0xC0); at most 128 jumps, total length 255.
        mutating func name() throws -> Name {
            var labels: [String] = []
            var q = p, jump = false, jumps = 0, length = 0
            while true {
                guard q < b.count else { throw Problem.short }
                let l = Int(b[q])
                if l == 0 { q += 1; break }
                if l & 0xC0 == 0xC0 {
                    guard q + 1 < b.count else { throw Problem.short }
                    let target = (l & 0x3F) << 8 | Int(b[q + 1])
                    if !jump { p = q + 2; jump = true }
                    jumps += 1
                    guard jumps < 128, target < b.count else { throw Problem.pointer }
                    q = target
                    continue
                }
                guard l & 0xC0 == 0, q + 1 + l <= b.count else { throw Problem.label }
                labels.append(String(decoding: b[(q + 1)...(q + l)], as: UTF8.self))
                length += l + 1
                guard length <= 255 else { throw Problem.label }
                q += 1 + l
            }
            if !jump { p = q }
            return Name(labels)
        }

        mutating func item() throws -> Entry {
            let name = try name()
            let type = try u16(), k = try u16(), ttl = try u32()
            let length = Int(try u16())
            guard p + length <= b.count else { throw Problem.short }
            let end = p + length
            let data: RecordData
            switch type {
            case DNS.ptr: data = .ptr(try self.name())
            case DNS.srv: data = .srv(priority: try u16(), weight: try u16(), port: try u16(), target: try self.name())
            case DNS.a where length == 4: data = .a(try bytes(4))
            case DNS.txt:
                var t: [String] = []
                while p < end {
                    let n = Int(try u8())
                    guard p + n <= end else { throw Problem.short }
                    t.append(String(decoding: try bytes(n), as: UTF8.self))
                }
                data = .txt(t)
            default: data = .raw(try bytes(length))
            }
            guard p <= end else { throw Problem.short }
            p = end
            return Entry(name: name, type: type, dnsClass: k & 0x7FFF, flush: k & 0x8000 != 0, ttl: ttl, data: data)
        }
    }

    static func readInto(_ b: [UInt8]) throws -> Message {
        var r = Reader(b: b)
        var n = Message()
        n.id = try r.u16(); n.flags = try r.u16()
        let qd = try r.u16(), on = try r.u16(), ns = try r.u16(), ar = try r.u16()
        for _ in 0..<qd {
            let name = try r.name()
            let type = try r.u16(), k = try r.u16()
            n.questions.append(Question(name: name, type: type, dnsClass: k & 0x7FFF, unicast: k & 0x8000 != 0))
        }
        for _ in 0..<on { n.responses.append(try r.item()) }
        for _ in 0..<ns { n.authority.append(try r.item()) }
        for _ in 0..<ar { n.addition.append(try r.item()) }
        return n
    }
}

extension DNS.Entry {
    func bytes(_ b: inout [UInt8]) {
        name.bytes(&b)
        b += DNS.be16(type) + DNS.be16(dnsClass | (flush ? 0x8000 : 0)) + DNS.be32(ttl)
        var d: [UInt8] = []
        switch data {
        case let .ptr(n): n.bytes(&d)
        case let .srv(p, g, port, target): d = DNS.be16(p) + DNS.be16(g) + DNS.be16(port); target.bytes(&d)
        case let .txt(t):
            for s in t.isEmpty ? [""] : t {
                let u = Array(s.utf8.prefix(255))
                d.append(UInt8(u.count)); d += u
            }
        case let .a(x): d = x
        case let .raw(x): d = x
        }
        b += DNS.be16(UInt16(d.count)) + d
    }
}
