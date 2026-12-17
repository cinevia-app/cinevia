/// DNS-Nachrichten fuer Multicast DNS (RFC 1035, RFC 6762): lesen mit Namenskompression, schreiben
/// ohne Kompression (die Antworten bleiben klein). Nur, was der Responder braucht: PTR, SRV, TXT, A,
/// alles andere als rohe Daten.
enum DNS {
    static let a: UInt16 = 1, ptr: UInt16 = 12, txt: UInt16 = 16, aaaa: UInt16 = 28, srv: UInt16 = 33, nsec: UInt16 = 47, any: UInt16 = 255
    static let klasseIN: UInt16 = 1

    /// Name als Folge von Labels; Vergleich ohne Gross-/Kleinschreibung (ASCII).
    struct Name: Hashable, CustomStringConvertible, Sendable {
        var labels: [String]

        init(_ labels: [String]) { self.labels = labels }
        init(_ text: String) {
            labels = text.split(separator: ".", omittingEmptySubsequences: true).map(String.init)
        }

        var klein: [String] { labels.map { $0.lowercased() } }
        static func == (a: Name, b: Name) -> Bool { a.klein == b.klein }
        func hash(into h: inout Hasher) { h.combine(klein) }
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

    struct Frage: Equatable, Sendable {
        var name: Name
        var typ: UInt16
        var klasse: UInt16 = klasseIN
        /// QU-Bit: Antwort per Unicast erwuenscht.
        var unicast = false
    }

    enum Daten: Equatable, Sendable {
        case ptr(Name)
        case srv(prioritaet: UInt16, gewicht: UInt16, port: UInt16, ziel: Name)
        case txt([String])
        case a([UInt8])
        /// Was der Responder selbst nie schreibt (AAAA, NSEC, ...): roh, Namen darin nicht aufgeloest.
        case roh([UInt8])
    }

    struct Eintrag: Equatable, Sendable {
        var name: Name
        var typ: UInt16
        var klasse: UInt16 = klasseIN
        /// Cache-Flush-Bit (eindeutige Eintraege: SRV, TXT, A).
        var flush = false
        var ttl: UInt32
        var daten: Daten
    }

    struct Nachricht: Equatable, Sendable {
        var id: UInt16 = 0
        var flags: UInt16 = 0
        var fragen: [Frage] = []
        var antworten: [Eintrag] = []
        var autoritaet: [Eintrag] = []
        var zusatz: [Eintrag] = []

        var istAntwort: Bool { flags & 0x8000 != 0 }
        static let antwortFlags: UInt16 = 0x8400   // QR, AA

        func bytes() -> [UInt8] {
            var b: [UInt8] = []
            b.reserveCapacity(512)
            for w in [id, flags, UInt16(fragen.count), UInt16(antworten.count), UInt16(autoritaet.count), UInt16(zusatz.count)] {
                b += [UInt8(w >> 8), UInt8(w & 0xFF)]
            }
            for f in fragen {
                f.name.bytes(&b)
                b += DNS.be16(f.typ) + DNS.be16(f.klasse | (f.unicast ? 0x8000 : 0))
            }
            for e in antworten + autoritaet + zusatz { e.bytes(&b) }
            return b
        }
    }

    enum Fehler: Error, Equatable { case kurz, zeiger, label }

    static func be16(_ w: UInt16) -> [UInt8] { [UInt8(w >> 8), UInt8(w & 0xFF)] }
    static func be32(_ w: UInt32) -> [UInt8] { [UInt8(w >> 24), UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF)] }

    // MARK: Lesen

    struct Leser {
        let b: [UInt8]
        var p = 0

        mutating func u8() throws -> UInt8 {
            guard p < b.count else { throw Fehler.kurz }
            defer { p += 1 }
            return b[p]
        }
        mutating func u16() throws -> UInt16 { UInt16(try u8()) << 8 | UInt16(try u8()) }
        mutating func u32() throws -> UInt32 { UInt32(try u16()) << 16 | UInt32(try u16()) }
        mutating func bytes(_ n: Int) throws -> [UInt8] {
            guard n >= 0, p + n <= b.count else { throw Fehler.kurz }
            defer { p += n }
            return Array(b[p..<(p + n)])
        }

        /// Name ab `p`, Zeiger (0xC0) folgen; hoechstens 128 Spruenge, Gesamtlaenge 255.
        mutating func name() throws -> Name {
            var labels: [String] = []
            var q = p, sprung = false, spruenge = 0, laenge = 0
            while true {
                guard q < b.count else { throw Fehler.kurz }
                let l = Int(b[q])
                if l == 0 { q += 1; break }
                if l & 0xC0 == 0xC0 {
                    guard q + 1 < b.count else { throw Fehler.kurz }
                    let ziel = (l & 0x3F) << 8 | Int(b[q + 1])
                    if !sprung { p = q + 2; sprung = true }
                    spruenge += 1
                    guard spruenge < 128, ziel < b.count else { throw Fehler.zeiger }
                    q = ziel
                    continue
                }
                guard l & 0xC0 == 0, q + 1 + l <= b.count else { throw Fehler.label }
                labels.append(String(decoding: b[(q + 1)...(q + l)], as: UTF8.self))
                laenge += l + 1
                guard laenge <= 255 else { throw Fehler.label }
                q += 1 + l
            }
            if !sprung { p = q }
            return Name(labels)
        }

        mutating func eintrag() throws -> Eintrag {
            let name = try name()
            let typ = try u16(), k = try u16(), ttl = try u32()
            let laenge = Int(try u16())
            guard p + laenge <= b.count else { throw Fehler.kurz }
            let ende = p + laenge
            let daten: Daten
            switch typ {
            case DNS.ptr: daten = .ptr(try self.name())
            case DNS.srv: daten = .srv(prioritaet: try u16(), gewicht: try u16(), port: try u16(), ziel: try self.name())
            case DNS.a where laenge == 4: daten = .a(try bytes(4))
            case DNS.txt:
                var t: [String] = []
                while p < ende {
                    let n = Int(try u8())
                    guard p + n <= ende else { throw Fehler.kurz }
                    t.append(String(decoding: try bytes(n), as: UTF8.self))
                }
                daten = .txt(t)
            default: daten = .roh(try bytes(laenge))
            }
            guard p <= ende else { throw Fehler.kurz }
            p = ende
            return Eintrag(name: name, typ: typ, klasse: k & 0x7FFF, flush: k & 0x8000 != 0, ttl: ttl, daten: daten)
        }
    }

    static func lies(_ b: [UInt8]) throws -> Nachricht {
        var r = Leser(b: b)
        var n = Nachricht()
        n.id = try r.u16(); n.flags = try r.u16()
        let qd = try r.u16(), an = try r.u16(), ns = try r.u16(), ar = try r.u16()
        for _ in 0..<qd {
            let name = try r.name()
            let typ = try r.u16(), k = try r.u16()
            n.fragen.append(Frage(name: name, typ: typ, klasse: k & 0x7FFF, unicast: k & 0x8000 != 0))
        }
        for _ in 0..<an { n.antworten.append(try r.eintrag()) }
        for _ in 0..<ns { n.autoritaet.append(try r.eintrag()) }
        for _ in 0..<ar { n.zusatz.append(try r.eintrag()) }
        return n
    }
}

extension DNS.Eintrag {
    func bytes(_ b: inout [UInt8]) {
        name.bytes(&b)
        b += DNS.be16(typ) + DNS.be16(klasse | (flush ? 0x8000 : 0)) + DNS.be32(ttl)
        var d: [UInt8] = []
        switch daten {
        case let .ptr(n): n.bytes(&d)
        case let .srv(p, g, port, ziel): d = DNS.be16(p) + DNS.be16(g) + DNS.be16(port); ziel.bytes(&d)
        case let .txt(t):
            for s in t.isEmpty ? [""] : t {
                let u = Array(s.utf8.prefix(255))
                d.append(UInt8(u.count)); d += u
            }
        case let .a(x): d = x
        case let .roh(x): d = x
        }
        b += DNS.be16(UInt16(d.count)) + d
    }
}
