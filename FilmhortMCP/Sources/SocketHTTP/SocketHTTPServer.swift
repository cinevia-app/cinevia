import FilmhortMCP
import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif
import Dispatch

/// Kleiner HTTP/1.1-Server auf POSIX-Sockets: ein Thread je Verbindung, Keep-Alive,
/// Content-Length- und chunked-Koerper, Stroeme als chunked. Fuer das Beispiel und Tests gedacht;
/// der eigentliche Server nutzt SwiftNIO und ruft `StreamableHTTPTransport.bearbeite` direkt.
public final class SocketHTTPServer: @unchecked Sendable {
    public typealias Behandler = @Sendable (HTTPAnfrage) async -> HTTPAntwort

    public let host: String
    public private(set) var port: UInt16
    let behandler: Behandler
    let protokoll: @Sendable (String) -> Void
    private var lauscher: Int32 = -1
    static let maxKopf = 64 * 1024
    static let maxKoerper = 16 * 1024 * 1024

    public init(host: String = "127.0.0.1", port: UInt16, protokoll: @escaping @Sendable (String) -> Void = { _ in },
                behandler: @escaping Behandler) {
        self.host = host
        self.port = port
        self.behandler = behandler
        self.protokoll = protokoll
    }

    public enum Fehler: Error, CustomStringConvertible {
        case socket(String, Int32)
        public var description: String {
            switch self {
            case .socket(let wo, let e): return "\(wo): \(String(cString: strerror(e)))"
            }
        }
    }

    /// Bindet und lauscht. Port 0 waehlt einen freien Port (danach in `port`).
    public func starte() throws {
        signal(SIGPIPE, SIG_IGN)
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)   // Glibc: Enum __socket_type
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)                   // Darwin, Musl: Int32
        #endif
        guard fd >= 0 else { throw Fehler.socket("socket", errno) }
        var ja: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &ja, socklen_t(MemoryLayout<Int32>.size))

        var adresse = sockaddr_in()
        #if canImport(Darwin)
        adresse.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        adresse.sin_family = sa_family_t(AF_INET)
        adresse.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &adresse.sin_addr) == 1 else {
            close(fd)
            throw Fehler.socket("Adresse \(host)", EINVAL)
        }
        let ok = withUnsafePointer(to: &adresse) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else {
            let e = errno
            close(fd)
            throw Fehler.socket("bind \(host):\(port)", e)
        }
        guard listen(fd, 64) == 0 else {
            let e = errno
            close(fd)
            throw Fehler.socket("listen", e)
        }
        var gebunden = sockaddr_in()
        var laenge = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &gebunden) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &laenge) }
        }
        port = UInt16(bigEndian: gebunden.sin_port)
        lauscher = fd

        starteFaden { [self] in annehmen() }
    }

    public func stoppe() {
        if lauscher >= 0 {
            shutdown(lauscher, Int32(SHUT_RDWR))
            close(lauscher)
            lauscher = -1
        }
    }

    private func annehmen() {
        while lauscher >= 0 {
            let fd = accept(lauscher, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                return
            }
            #if canImport(Darwin)
            var ja: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &ja, socklen_t(MemoryLayout<Int32>.size))
            #endif
            starteFaden { [self] in verbindung(fd) }
        }
    }

    // MARK: Verbindung

    private func verbindung(_ fd: Int32) {
        let v = Verbindung(fd: fd)
        defer { v.schliesse() }
        while true {
            let anfrage: HTTPAnfrage
            switch v.leseAnfrage() {
            case .ende: return
            case .fehler(let status, let text):
                v.schreibeEinfach(status: status, text: text)
                return
            case .anfrage(let a): anfrage = a
            }
            let schliessen = anfrage.kopf["connection"]?.lowercased() == "close"
            let antwort = Self.warte { await self.behandler(anfrage) }
            let jsonMethode = Self.rpcMethode(anfrage)
            // HEAD: Kopf wie bei GET, ohne Koerper. Eine Content-Length der Antwort gilt dann unveraendert.
            let ohneKoerper = anfrage.methode == "HEAD"
            let festeLaenge = antwort.kopfzeile("Content-Length").flatMap(Int64.init)
            switch antwort.inhalt {
            case .daten(let d):
                protokoll("\(anfrage.methode) \(anfrage.pfad)\(jsonMethode) -> \(antwort.status) \(antwort.kopfzeile("Content-Type") ?? "")")
                var kopf = antwort.kopf
                if festeLaenge == nil { kopf.append(("Content-Length", String(d.count))) }
                kopf.append(("Connection", schliessen ? "close" : "keep-alive"))
                guard v.schreibeKopf(status: antwort.status, kopf: kopf), ohneKoerper || v.schreibe(d) else { return }
            case .strom(let erzeuger) where festeLaenge != nil:
                // Strom mit bekannter Laenge (Datei-Bytes): roh statt chunked. Bricht der Erzeuger
                // vor der Laenge ab, wird die Verbindung geschlossen.
                protokoll("\(anfrage.methode) \(anfrage.pfad) -> \(antwort.status) \(festeLaenge!) Bytes")
                var kopf = antwort.kopf
                kopf.append(("Connection", schliessen ? "close" : "keep-alive"))
                guard v.schreibeKopf(status: antwort.status, kopf: kopf) else { return }
                if ohneKoerper { break }
                let schreiber = RohSchreiber(v: v)
                Self.warte { await erzeuger(schreiber) }
                guard schreiber.geschrieben == festeLaenge! else { return }
            case .strom(let erzeuger):
                protokoll("\(anfrage.methode) \(anfrage.pfad)\(jsonMethode) -> \(antwort.status) text/event-stream (Strom offen)")
                var kopf = antwort.kopf
                kopf.append(("Transfer-Encoding", "chunked"))
                kopf.append(("Connection", schliessen ? "close" : "keep-alive"))
                guard v.schreibeKopf(status: antwort.status, kopf: kopf) else { return }
                let schreiber = ChunkSchreiber(v: v)
                Self.warte { await erzeuger(schreiber) }
                protokoll("\(anfrage.methode) \(anfrage.pfad)\(jsonMethode) Strom geschlossen")
                guard schreiber.beende() else { return }
            }
            if schliessen { return }
        }
    }

    /// Fuehrt async-Code von einem gewoehnlichen Thread aus und wartet auf das Ergebnis.
    static func warte<T: Sendable>(_ arbeit: @escaping @Sendable () async -> T) -> T {
        let kasten = Kasten<T>()
        let signal = DispatchSemaphore(value: 0)
        Task {
            kasten.wert = await arbeit()
            signal.signal()
        }
        signal.wait()
        return kasten.wert!
    }

    static func rpcMethode(_ a: HTTPAnfrage) -> String {
        guard a.methode == "POST", let w = try? JSONWert.lies(a.koerper) else { return "" }
        let liste = w.liste ?? [w]
        let teile = liste.compactMap { n -> String? in
            guard let m = n["method"]?.text else { return n["result"] != nil ? "(Antwort)" : nil }
            if m == "tools/call", let name = n["params"]?["name"]?.text { return "tools/call \(name)" }
            if m.hasPrefix("resources/"), let uri = n["params"]?["uri"]?.text { return "\(m) \(uri)" }
            return m
        }
        let version = a.kopf["mcp-protocol-version"].map { " v\($0)" } ?? ""
        let sitzung = a.kopf["mcp-session-id"] != nil ? " +Sitzung" : ""
        return teile.isEmpty ? "" : " [\(teile.joined(separator: ", "))]\(version)\(sitzung)"
    }
}

final class Kasten<T>: @unchecked Sendable {
    var wert: T?
}

/// Rohe Verbindung mit Lesepuffer. Schreiben ist gesperrt, damit Stroeme und Antworten sich nicht mischen.
final class Verbindung: @unchecked Sendable {
    let fd: Int32
    private var puffer = [UInt8]()
    private let schreibSperre = Sperre()
    private var kaputt = false

    init(fd: Int32) {
        self.fd = fd
        var zeit = timeval(tv_sec: 300, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &zeit, socklen_t(MemoryLayout<timeval>.size))
    }

    func schliesse() {
        shutdown(fd, Int32(SHUT_RDWR))
        close(fd)
    }

    /// Gegenstelle hat geschlossen (recv mit MSG_PEEK liefert 0), ohne zu blockieren.
    var gegenstelleWeg: Bool {
        if schreibSperre.withLock({ kaputt }) { return true }
        var b: UInt8 = 0
        let n = recv(fd, &b, 1, Int32(MSG_PEEK | MSG_DONTWAIT))
        return n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
    }

    enum Ergebnis {
        case anfrage(HTTPAnfrage)
        case ende
        case fehler(Int, String)
    }

    private func fuelle() -> Bool {
        var stueck = [UInt8](repeating: 0, count: 16 * 1024)
        let n = stueck.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        if n <= 0 { return false }
        puffer.append(contentsOf: stueck[0..<n])
        return true
    }

    private func zeile() -> String? {
        while true {
            if let i = puffer.firstIndex(of: 0x0A) {
                var z = Array(puffer[..<i])
                puffer.removeFirst(i + 1)
                if z.last == 0x0D { z.removeLast() }
                return String(decoding: z, as: UTF8.self)
            }
            if puffer.count > SocketHTTPServer.maxKopf || !fuelle() { return nil }
        }
    }

    private func bytes(_ n: Int) -> [UInt8]? {
        while puffer.count < n { if !fuelle() { return nil } }
        let teil = Array(puffer[..<n])
        puffer.removeFirst(n)
        return teil
    }

    func leseAnfrage() -> Ergebnis {
        guard let start = zeile() else { return .ende }
        if start.isEmpty { return leseAnfrage() }
        let teile = start.split(separator: " ")
        guard teile.count == 3, teile[2].hasPrefix("HTTP/1.") else { return .fehler(400, "Startzeile unlesbar") }
        var kopf: [String: String] = [:]
        while true {
            guard let z = zeile() else { return .ende }
            if z.isEmpty { break }
            guard let doppelpunkt = z.firstIndex(of: ":") else { return .fehler(400, "Kopfzeile unlesbar") }
            let name = z[..<doppelpunkt].lowercased()
            let wert = z[z.index(after: doppelpunkt)...].getrimmt
            kopf[name] = kopf[name].map { "\($0), \(wert)" } ?? wert
        }
        var koerper = [UInt8]()
        if kopf["transfer-encoding"]?.lowercased().contains("chunked") == true {
            while true {
                guard let z = zeile(), let laenge = Int(z.split(separator: ";")[0].getrimmt, radix: 16) else {
                    return .fehler(400, "chunked-Koerper unlesbar")
                }
                if laenge == 0 {
                    while let z = zeile(), !z.isEmpty {}
                    break
                }
                guard koerper.count + laenge <= SocketHTTPServer.maxKoerper, let teil = bytes(laenge) else { return .fehler(413, "Koerper zu gross") }
                koerper += teil
                _ = zeile()
            }
        } else if let cl = kopf["content-length"] {
            guard let n = Int(cl), n >= 0 else { return .fehler(400, "Content-Length unlesbar") }
            guard n <= SocketHTTPServer.maxKoerper else { return .fehler(413, "Koerper zu gross") }
            guard let teil = bytes(n) else { return .ende }
            koerper = teil
        }
        return .anfrage(HTTPAnfrage(methode: String(teile[0]), pfad: String(teile[1]), kopf: kopf, koerper: Data(koerper)))
    }

    func schreibe(_ d: Data) -> Bool {
        schreibSperre.withLock {
            if kaputt { return false }
            var rest = d[...]
            while !rest.isEmpty {
                let n = rest.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 {
                    kaputt = true
                    return false
                }
                rest = rest.dropFirst(n)
            }
            return true
        }
    }

    func schreibeKopf(status: Int, kopf: [(String, String)]) -> Bool {
        var s = "HTTP/1.1 \(status) \(Self.statusText(status))\r\n"
        for (n, w) in kopf { s += "\(n): \(w)\r\n" }
        s += "\r\n"
        return schreibe(Data(s.utf8))
    }

    func schreibeEinfach(status: Int, text: String) {
        let d = Data(text.utf8)
        _ = schreibeKopf(status: status, kopf: [("Content-Type", "text/plain; charset=utf-8"), ("Content-Length", String(d.count)), ("Connection", "close")])
        _ = schreibe(d)
    }

    static func statusText(_ s: Int) -> String {
        switch s {
        case 200: return "OK"
        case 201: return "Created"
        case 202: return "Accepted"
        case 206: return "Partial Content"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 410: return "Gone"
        case 416: return "Range Not Satisfiable"
        case 429: return "Too Many Requests"
        case 503: return "Service Unavailable"
        case 406: return "Not Acceptable"
        case 413: return "Content Too Large"
        case 415: return "Unsupported Media Type"
        case 500: return "Internal Server Error"
        default: return "Status"
        }
    }
}

/// Schreibt die Stuecke unveraendert (Koerper mit Content-Length) und zaehlt mit.
final class RohSchreiber: StromSchreiber, @unchecked Sendable {
    let v: Verbindung
    private let sperre = Sperre()
    private var anzahl: Int64 = 0
    init(v: Verbindung) { self.v = v }

    var geschrieben: Int64 { sperre.withLock { anzahl } }

    func schreibe(_ daten: Data) -> Bool {
        guard v.schreibe(daten) else { return false }
        sperre.withLock { anzahl += Int64(daten.count) }
        return true
    }
}

/// Schreibt jedes Stueck als HTTP-chunk.
final class ChunkSchreiber: StromSchreiber, @unchecked Sendable {
    let v: Verbindung
    init(v: Verbindung) { self.v = v }

    func schreibe(_ daten: Data) -> Bool {
        guard !daten.isEmpty else { return true }
        var d = Data(String(daten.count, radix: 16).utf8)
        d.append(contentsOf: [0x0D, 0x0A])
        d.append(daten)
        d.append(contentsOf: [0x0D, 0x0A])
        return v.schreibe(d)
    }

    func beende() -> Bool { v.schreibe(Data("0\r\n\r\n".utf8)) }

    var gegenstelleWeg: Bool { v.gegenstelleWeg }
}
