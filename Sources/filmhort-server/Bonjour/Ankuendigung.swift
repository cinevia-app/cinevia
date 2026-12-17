import FilmhortProtokoll

/// Was der Server per DNS-SD ankuendigt (RFC 6763) und wie er auf Fragen antwortet. Rein, ohne
/// Netz: der Responder (`MDNSResponder`) reicht Nachrichten herein und schickt die Antworten.
///
///     _services._dns-sd._udp.local  PTR  _cinevia._tcp.local
///     _cinevia._tcp.local           PTR  <Name>._cinevia._tcp.local
///     <Name>._cinevia._tcp.local    SRV  0 0 <Port> <Rechner>-cinevia.local
///     <Name>._cinevia._tcp.local    TXT  server_id=... schluessel_fingerabdruck=... protokoll_version=... name=...
///     <Rechner>-cinevia.local       A    <IPv4 der Schnittstelle>
///
/// Dasselbe (PTR, SRV, TXT, Aufzaehlung) noch einmal unter dem alten Dienst `_filmhort._tcp` (`weitere`), damit
/// Apps von vor der Umbenennung (Server-Sitzung 77) den Server weiter finden. Rechnername und A gibt es nur einmal.
///
/// Der Rechnername bekommt einen eigenen Zusatz, damit der Responder des Systems (mDNSResponder,
/// Avahi), der `<Rechner>.local` schon beantwortet, keinen Konflikt sieht.
struct Ankuendigung: Sendable, Equatable {
    var instanz: String
    var host: String
    var port: UInt16
    var txt: [String]
    var dienst = Produkt.bonjourDienst
    /// Zusaetzlich angekuendigte Dienste (alte Namen), mit derselben Instanz und demselben Rechner.
    var weitere = Produkt.bonjourDiensteAlt
    static let ttlKurz: UInt32 = 120     // SRV, A (an den Rechner gebunden)
    static let ttlLang: UInt32 = 4500    // PTR, TXT

    /// TXT-Eintraege des Dienstes (openapi.yaml, Weitere Schnittstellen; konformitaet.md K1). `tls`
    /// steht immer da, damit ein Client nicht raten muss; mit TLS immer der Schluessel-Fingerabdruck,
    /// als `fingerprint` (den Namen liest die App) und `schluessel_fingerabdruck` (wie in `/server`).
    /// `server_id` wie in `/server`: so erkennt ein Client einen gekoppelten Server mit neuer Adresse
    /// schon in der Suche (Hinweis der App-Sitzung, offen.md 0q).
    static func txt(name: String, tls: Bool, fingerabdruck: String?, serverId: String? = nil) -> [(String, String)] {
        var t = [("version", Protokoll.version), ("protokoll_version", Protokoll.version), ("name", name),
                 ("pfad", "/api/\(Produkt.apiVersion)"), ("tls", tls ? "1" : "0")]
        if let serverId { t.append(("server_id", serverId)) }
        if tls, let f = fingerabdruck { t += [("fingerprint", f), ("schluessel_fingerabdruck", f)] }
        return t
    }

    init(name: String, rechner: String, port: UInt16, txt: [(String, String)]) {
        instanz = Self.label(name)
        host = Self.hostlabel(rechner) + "-" + Produkt.kennung
        self.port = port
        self.txt = txt.map { "\($0.0)=\($0.1)" }
    }

    /// DNS-Label: hoechstens 63 Bytes UTF-8, ohne Punkte am Rand (Punkte innen sind erlaubt, aber
    /// verwirren viele Clients, deshalb als Leerzeichen).
    static func label(_ s: String) -> String {
        var t = s.replacingOccurrences(".", " ")
        if t.isEmpty { t = Produkt.name }
        while t.utf8.count > 63 { t.removeLast() }
        return t
    }

    /// Rechnername als Host-Label: Buchstaben, Ziffern, Bindestrich.
    static func hostlabel(_ s: String) -> String {
        let erste = s.split(separator: ".").first.map(String.init) ?? s
        var t = String(erste.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        while t.hasPrefix("-") { t.removeFirst() }
        while t.hasSuffix("-") { t.removeLast() }
        if t.isEmpty { t = "server" }
        return String(t.prefix(40))
    }

    var dienstName: DNS.Name { DNS.Name(dienst + ".local") }
    var instanzName: DNS.Name { instanzName(dienstName) }
    func instanzName(_ d: DNS.Name) -> DNS.Name { DNS.Name([instanz] + d.labels) }
    var hostName: DNS.Name { DNS.Name([host, "local"]) }
    /// Alle angekuendigten Dienste, der eigene zuerst.
    var dienstNamen: [DNS.Name] { ([dienst] + weitere.filter { $0 != dienst }).map { DNS.Name($0 + ".local") } }
    static let aufzaehlung = DNS.Name("_services._dns-sd._udp.local")

    /// Eintraege des eigenen Dienstes (`dienst`; `fuer`: eines anderen aus `dienstNamen`).
    func eintraege(adressen: [[UInt8]], ttl: UInt32? = nil, fuer d: DNS.Name? = nil) -> (ptr: DNS.Eintrag, srv: DNS.Eintrag, txt: DNS.Eintrag, a: [DNS.Eintrag], typen: DNS.Eintrag) {
        let d = d ?? dienstName
        let name = instanzName(d)
        let ptr = DNS.Eintrag(name: d, typ: DNS.ptr, ttl: ttl ?? Self.ttlLang, daten: .ptr(name))
        let srv = DNS.Eintrag(name: name, typ: DNS.srv, flush: true, ttl: ttl ?? Self.ttlKurz,
                              daten: .srv(prioritaet: 0, gewicht: 0, port: port, ziel: hostName))
        let txt = DNS.Eintrag(name: name, typ: DNS.txt, flush: true, ttl: ttl ?? Self.ttlLang, daten: .txt(txt))
        let a = adressen.map { DNS.Eintrag(name: hostName, typ: DNS.a, flush: true, ttl: ttl ?? Self.ttlKurz, daten: .a($0)) }
        let typen = DNS.Eintrag(name: Self.aufzaehlung, typ: DNS.ptr, ttl: ttl ?? Self.ttlLang, daten: .ptr(d))
        return (ptr, srv, txt, a, typen)
    }

    /// Unaufgeforderte Antwort (Ankuendigung) oder, mit `ttl: 0`, Abschied: je Dienst PTR, SRV, TXT, dann A,
    /// dann die Aufzaehlung je Dienst.
    func ankuendigung(adressen: [[UInt8]], ttl: UInt32? = nil) -> DNS.Nachricht {
        let alle = dienstNamen.map { eintraege(adressen: adressen, ttl: ttl, fuer: $0) }
        return DNS.Nachricht(flags: DNS.Nachricht.antwortFlags,
                             antworten: alle.flatMap { [$0.ptr, $0.srv, $0.txt] } + alle[0].a + alle.map(\.typen))
    }

    /// Probe (RFC 6762, 8.1): Frage ANY nach Instanz (je Dienst) und Rechner, die eigenen Eintraege als Autoritaet.
    func probe(adressen: [[UInt8]]) -> DNS.Nachricht {
        let alle = dienstNamen.map { eintraege(adressen: adressen, fuer: $0) }
        return DNS.Nachricht(fragen: dienstNamen.map { DNS.Frage(name: instanzName($0), typ: DNS.any, unicast: true) }
                                 + [DNS.Frage(name: hostName, typ: DNS.any, unicast: true)],
                             autoritaet: alle.flatMap { [$0.srv, $0.txt] } + alle[0].a)
    }

    struct Antwort: Equatable, Sendable {
        var nachricht: DNS.Nachricht
        /// Nur gemeinsame Eintraege (PTR): RFC 6762 6 verlangt 20-120 ms Verzoegerung.
        var verzoegern: Bool
        var unicast: Bool
    }

    /// Antwort auf eine Frage oder nil. `legacy`: Frage kam nicht von Port 5353 (einfacher
    /// Resolver), dann Unicast mit gleicher ID, Fragen wiederholt, TTL hoechstens 10 s.
    func antwort(auf n: DNS.Nachricht, adressen: [[UInt8]], legacy: Bool = false) -> Antwort? {
        guard !n.istAntwort, !n.fragen.isEmpty else { return nil }
        let ttl: UInt32? = legacy ? 10 : nil
        let e = eintraege(adressen: adressen, ttl: ttl)
        let je = dienstNamen.map { eintraege(adressen: adressen, ttl: ttl, fuer: $0) }
        var antworten: [DNS.Eintrag] = [], zusatz: [DNS.Eintrag] = []
        var nurEindeutig = true, unicast = legacy
        func dazu(_ x: DNS.Eintrag, _ liste: inout [DNS.Eintrag]) { if !liste.contains(x) { liste.append(x) } }
        for f in n.fragen where f.klasse == DNS.klasseIN || f.klasse == 255 {
            let alle = f.typ == DNS.any
            if let d = je.first(where: { $0.ptr.name == f.name }), f.typ == DNS.ptr || alle {
                // Known-Answer-Suppression: steht unser PTR mit mehr als halber TTL schon in der Frage, schweigen.
                if n.antworten.contains(where: { $0.typ == DNS.ptr && $0.daten == d.ptr.daten && $0.ttl > d.ptr.ttl / 2 }) { continue }
                dazu(d.ptr, &antworten); nurEindeutig = false
                dazu(d.srv, &zusatz); dazu(d.txt, &zusatz); for a in e.a { dazu(a, &zusatz) }
            } else if f.name == Self.aufzaehlung && (f.typ == DNS.ptr || alle) {
                for d in je { dazu(d.typen, &antworten) }
                nurEindeutig = false
            } else if let d = je.first(where: { $0.srv.name == f.name }) {
                if f.typ == DNS.srv || alle { dazu(d.srv, &antworten); for a in e.a { dazu(a, &zusatz) } }
                if f.typ == DNS.txt || alle { dazu(d.txt, &antworten) }
            } else if f.name == hostName && (f.typ == DNS.a || alle) {
                for a in e.a { dazu(a, &antworten) }
            } else if f.name == hostName && f.typ == DNS.aaaa {
                // Kein IPv6: NSEC sagt "gibt es nicht" statt Schweigen (RFC 6762 6.1), A als Zusatz.
                dazu(nsec(hostName, typen: [DNS.a], ttl: e.srv.ttl), &antworten)
                for a in e.a { dazu(a, &zusatz) }
            } else { continue }
            if f.unicast { unicast = true }
        }
        guard !antworten.isEmpty else { return nil }
        zusatz.removeAll { antworten.contains($0) }
        var m = DNS.Nachricht(flags: DNS.Nachricht.antwortFlags, antworten: antworten, zusatz: zusatz)
        if legacy {
            m.id = n.id
            m.fragen = n.fragen.map { var f = $0; f.unicast = false; return f }
            // Kein Cache-Flush-Bit an einfache Resolver
            for i in m.antworten.indices { m.antworten[i].flush = false }
            for i in m.zusatz.indices { m.zusatz[i].flush = false }
        }
        return Antwort(nachricht: m, verzoegern: !nurEindeutig && !legacy, unicast: unicast)
    }

    /// NSEC mit Bitmap fuer `typen` (Typen unter 256).
    func nsec(_ name: DNS.Name, typen: [UInt16], ttl: UInt32) -> DNS.Eintrag {
        var d: [UInt8] = []
        name.bytes(&d)
        let hoechster = Int(typen.max() ?? 0)
        var bitmap = [UInt8](repeating: 0, count: hoechster / 8 + 1)
        for t in typen { bitmap[Int(t) / 8] |= 0x80 >> (UInt8(t) % 8) }
        d += [0, UInt8(bitmap.count)] + bitmap
        return DNS.Eintrag(name: name, typ: DNS.nsec, flush: true, ttl: ttl, daten: .roh(d))
    }

    /// Konflikt: eine fremde Antwort nennt unsere Instanz oder unseren Rechner mit anderen Daten.
    func konflikt(in n: DNS.Nachricht, adressen: [[UInt8]]) -> Bool {
        let je = dienstNamen.map { eintraege(adressen: adressen, fuer: $0) }
        let unsere = je.flatMap { [$0.srv, $0.txt] } + je[0].a
        let namen = je.map(\.srv.name) + [hostName]
        for x in n.antworten + n.zusatz where namen.contains(x.name) {
            guard [DNS.srv, DNS.txt, DNS.a].contains(x.typ), x.ttl > 0 else { continue }
            if !unsere.contains(where: { $0.typ == x.typ && $0.name == x.name && $0.daten == x.daten }) { return true }
        }
        return false
    }

    /// Nach einem Konflikt: `Name (2)`, `Name (3)`, ... bzw. `rechner-cinevia-2`.
    func umbenannt(_ n: Int) -> Ankuendigung {
        var x = self
        let basis = instanz.hasSuffix(")") && instanz.contains(" (") ? String(instanz[..<instanz.range(of: " (", options: .backwards)!.lowerBound]) : instanz
        x.instanz = Self.label(basis + " (\(n))")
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
