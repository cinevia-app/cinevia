import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

/// Kleiner HTTP(S)-Client fuer den Abgleich (Wikidata, TMDB, Bilder): eine Verbindung je Abruf,
/// `Connection: close`, Weiterleitungen bis fuenf, Zeitlimit und Hoechstgroesse. Keine weitere
/// Bibliothek (nur swift-nio und swift-nio-ssl); Zertifikate gegen die Wurzeln des Systems.
enum Abruf {
    struct Antwort: Sendable {
        var status: Int
        var typ: String?
        var ort: String?
        var koerper: [UInt8]
        /// `Retry-After` in Sekunden (429, 503).
        var wiederNach: Int? = nil
    }

    enum Fehler: Error, CustomStringConvertible, Equatable {
        case adresse(String), zuGross(Int), zeit, abgebrochen, weiterleitungen, unvollstaendig(Int, Int)
        var description: String {
            switch self {
            case let .adresse(a): "Adresse nicht verwendbar: \(a)"
            case let .zuGross(n): "Antwort groesser als \(n) Bytes"
            case let .unvollstaendig(da, soll): "Antwort unvollstaendig: \(da) von \(soll) Bytes"
            case .zeit: "Zeitlimit"
            case .abgebrochen: "Verbindung vorzeitig zu"
            case .weiterleitungen: "zu viele Weiterleitungen"
            }
        }
    }

    /// Kontakt nach der User-Agent-Richtlinie der Wikimedia (https://meta.wikimedia.org/wiki/User-Agent_policy):
    /// `<Programm>/<Version> (<Kontakt>) <Bibliothek>`. Aus `abgleichKontakt`, einmal beim Start gesetzt.
    nonisolated(unsafe) static var kontakt = "https://github.com/cinevia-app/cinevia"
    static var kennung: String { "\(Produkt.name)/\(Produkt.version) (Medienserver; \(kontakt)) swift-nio/2" }

    static let tls: NIOSSLContext? = try? NIOSSLContext(configuration: .makeClientConfiguration())
    /// Ohne Zertifikatspruefung, nur fuer `filmhort-server gesundheit` gegen den eigenen Server (selbst signiert).
    static let tlsOhnePruefung: NIOSSLContext? = {
        var c = TLSConfiguration.makeClientConfiguration()
        c.certificateVerification = .none
        return try? NIOSSLContext(configuration: c)
    }()

    /// `vertrauen`: eigenes Vertrauen fuer den Aktualisierungskanal (Kanalvertrauen); gilt nur fuer dessen Rechner und
    /// Port, auch nach einer Weiterleitung dorthin, sonst die Wurzeln des Systems.
    static func holen(_ url: String, kopf: [(String, String)] = [], hoechstens: Int = 16 << 20,
                      zeitlimit: TimeAmount = .seconds(30), ohnePruefung: Bool = false, senke: Senke? = nil,
                      vertrauen: Kanalvertrauen? = nil, methode: HTTPMethod = .GET, koerper: [UInt8]? = nil) async throws -> Antwort {
        var u = url
        for _ in 0...5 {
            let a = try await einmal(u, kopf: kopf, hoechstens: hoechstens, zeitlimit: zeitlimit, ohnePruefung: ohnePruefung, senke: senke,
                                     vertrauen: vertrauen, methode: methode, koerper: koerper)
            guard [301, 302, 303, 307, 308].contains(a.status), let ort = a.ort else { return a }
            u = ort.hasPrefix("http://") || ort.hasPrefix("https://") ? ort : (zerlegen(u).map { "\($0.tls ? "https" : "http")://\($0.rechner)" } ?? "") + ort
        }
        throw Fehler.weiterleitungen
    }

    /// SNI nur mit Namen (eine IP-Adresse dort lehnt NIOSSL ab).
    static func sni(_ rechner: String) -> String? {
        rechner.contains(":") || rechner.allSatisfy({ $0.isNumber || $0 == "." }) ? nil : rechner
    }

    struct Ziel: Equatable {
        var tls: Bool
        var rechner: String
        var port: Int
        var pfad: String
    }

    static func zerlegen(_ url: String) -> Ziel? {
        let tls: Bool
        let rest: Substring
        if url.hasPrefix("https://") { tls = true; rest = url.dropFirst(8) } else if url.hasPrefix("http://") { tls = false; rest = url.dropFirst(7) } else { return nil }
        let ende = rest.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? rest.endIndex
        let hp = rest[..<ende]
        var pfad = String(rest[ende...])
        if pfad.isEmpty { pfad = "/" } else if pfad.hasPrefix("?") { pfad = "/" + pfad }
        var rechner = String(hp), port = tls ? 443 : 80
        if let d = hp.lastIndex(of: ":"), let p = Int(hp[hp.index(after: d)...]) { rechner = String(hp[..<d]); port = p }
        guard !rechner.isEmpty else { return nil }
        return Ziel(tls: tls, rechner: rechner, port: port, pfad: pfad)
    }

    private static func einmal(_ url: String, kopf: [(String, String)], hoechstens: Int, zeitlimit: TimeAmount,
                               ohnePruefung: Bool = false, senke: Senke? = nil, vertrauen: Kanalvertrauen? = nil,
                               methode: HTTPMethod = .GET, koerper: [UInt8]? = nil) async throws -> Antwort {
        // ohne Abfrage: dort kann der TMDB-Schluessel stehen (`api_key`), der nie in ein Log gehoert
        guard let z = zerlegen(url) else { throw Fehler.adresse(String(url.prefix { $0 != "?" })) }
        var kontext: NIOSSLContext?
        let eigenes = vertrauen.flatMap { $0.gilt(z) ? $0 : nil }
        if z.tls && eigenes == nil {
            guard let t = ohnePruefung ? tlsOhnePruefung : tls else { throw Fehler.adresse("TLS nicht verfuegbar") }
            kontext = t
        }
        if let e = eigenes, let p = e.caDatei, e.fingerabdruck == nil { _ = try Kanalvertrauen.caKontext(p) }   // fehlt sie: eigener Fehler
        let k = kontext
        let gruppe = MultiThreadedEventLoopGroup.singleton
        let schleife = gruppe.next()
        let versprochen = schleife.makePromise(of: Antwort.self)
        let sammler = Sammler(versprochen, hoechstens: hoechstens, senke: senke)
        let sni = sni(z.rechner)
        let bootstrap = ClientBootstrap(group: schleife)
            .connectTimeout(min(.seconds(10), zeitlimit))
            .channelInitializer { ch in
                do {
                    if let e = eigenes { try ch.pipeline.syncOperations.addHandler(try e.handler(sni: sni)) }
                    else if let k { try ch.pipeline.syncOperations.addHandler(try NIOSSLClientHandler(context: k, serverHostname: sni)) }
                    try ch.pipeline.syncOperations.addHTTPClientHandlers()
                    try ch.pipeline.syncOperations.addHandler(sammler)
                    return ch.eventLoop.makeSucceededVoidFuture()
                } catch { return ch.eventLoop.makeFailedFuture(error) }
            }
        let kanal: Channel
        do { kanal = try await bootstrap.connect(host: z.rechner, port: z.port).get() } catch {
            // die Promise sonst offen (NIO meldet das im Debug-Bau als Leck)
            versprochen.fail(error)
            throw error
        }
        var h = HTTPHeaders([("Host", z.port == (z.tls ? 443 : 80) ? z.rechner : "\(z.rechner):\(z.port)"), ("User-Agent", kennung),
                             ("Connection", "close"), ("Accept-Encoding", "identity")])
        for (n, w) in kopf { h.replaceOrAdd(name: n, value: w) }
        if let koerper { h.replaceOrAdd(name: "Content-Length", value: String(koerper.count)) }
        let anfrage = HTTPRequestHead(version: .http1_1, method: methode, uri: z.pfad, headers: h)
        kanal.write(HTTPClientRequestPart.head(anfrage), promise: nil)
        if let koerper, !koerper.isEmpty { kanal.write(HTTPClientRequestPart.body(.byteBuffer(ByteBuffer(bytes: koerper))), promise: nil) }
        kanal.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
        let uhr = kanal.eventLoop.scheduleTask(in: zeitlimit) { versprochen.fail(Fehler.zeit); kanal.close(promise: nil) }
        defer { uhr.cancel(); kanal.close(promise: nil) }
        return try await versprochen.futureResult.get()
    }

    /// Sammelt eine Antwort; laeuft nur auf der Event-Loop des Kanals.
    final class Sammler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = HTTPClientResponsePart
        private let versprochen: EventLoopPromise<Antwort>
        private let hoechstens: Int
        private var antwort = Antwort(status: 0, koerper: [])
        /// `Content-Length` der Antwort; ohne (Ende mit dem Schliessen der Verbindung) prueft der Aufrufer den Inhalt.
        private var laenge: Int?
        private var fertig = false
        /// Mit Senke geht der Koerper einer `200`-Antwort in die Datei statt in den Speicher.
        private let senke: Senke?
        private var inSenke = false
        private var empfangen = 0

        init(_ p: EventLoopPromise<Antwort>, hoechstens: Int, senke: Senke? = nil) {
            versprochen = p
            self.hoechstens = hoechstens
            self.senke = senke
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard !fertig else { return }
            switch unwrapInboundIn(data) {
            case let .head(k):
                antwort.status = Int(k.status.code)
                antwort.typ = k.headers.first(name: "Content-Type")
                antwort.ort = k.headers.first(name: "Location")
                antwort.wiederNach = k.headers.first(name: "Retry-After").flatMap { Int($0.ohneRand(" ")) }
                laenge = k.headers.first(name: "Content-Length").flatMap { Int($0.ohneRand(" ")) }
                if let senke, k.status == .ok {
                    do { try senke.beginnen(); inSenke = true } catch { ende(.failure(error)); context.close(promise: nil) }
                }
            case var .body(b):
                guard empfangen + b.readableBytes <= hoechstens else {
                    ende(.failure(Fehler.zuGross(hoechstens)))
                    context.close(promise: nil)
                    return
                }
                empfangen += b.readableBytes
                if inSenke, let senke {
                    do { try b.withUnsafeReadableBytes { try senke.schreiben($0) } } catch {
                        ende(.failure(error))
                        context.close(promise: nil)
                    }
                } else {
                    antwort.koerper += b.readBytes(length: b.readableBytes) ?? []
                }
            case .end:
                // Pi, Sitzung 10: eine Antwort brach nach 256 KiB ab und kam als 200 an
                if let l = laenge, l != empfangen { ende(.failure(Fehler.unvollstaendig(empfangen, l))) }
                else { ende(.success(antwort)) }
                context.close(promise: nil)
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            ende(.failure(error))
            context.close(promise: nil)
        }

        func channelInactive(context: ChannelHandlerContext) {
            ende(.failure(Fehler.abgebrochen))
        }

        private func ende(_ r: Result<Antwort, Error>) {
            guard !fertig else { return }
            fertig = true
            versprochen.completeWith(r)
        }
    }

    /// Schreibt den Koerper in eine Datei und rechnet SHA-256 mit (Archive der Selbstaktualisierung). Schreibt
    /// auf dem Event-Loop des Abrufs (eine Verbindung, eigener Kanal; nicht die der Anfragen).
    final class Senke: @unchecked Sendable {
        let pfad: String
        private var fd: CInt = -1
        private var summe = SHA256()
        private(set) var groesse = 0
        /// Fortschritt in Bytes, hoechstens etwa jedes MiB.
        var fortschritt: (@Sendable (Int) -> Void)?
        /// Mehr als so viele Bytes: Abbruch (Selbstaktualisierung: die signierte Groesse, nicht erst 512 MiB).
        var hoechstens: Int?
        private var gemeldet = 0

        init(pfad: String) { self.pfad = pfad }
        deinit { if fd >= 0 { close(fd) } }

        func beginnen() throws {
            if fd >= 0 { close(fd) }
            fd = open(pfad, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            guard fd >= 0 else { throw Fehler.adresse("\(pfad): \(String(cString: strerror(errno)))") }
            summe = SHA256()
            groesse = 0
            gemeldet = 0
        }

        func schreiben(_ b: UnsafeRawBufferPointer) throws {
            if let h = hoechstens, groesse + b.count > h { throw Fehler.adresse("\(pfad): mehr als die angekuendigten \(h) Bytes") }
            var rest = b
            while !rest.isEmpty {
                let n = write(fd, rest.baseAddress, rest.count)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw Fehler.adresse("\(pfad): \(String(cString: strerror(errno)))")
                }
                rest = UnsafeRawBufferPointer(rebasing: rest[n...])
            }
            summe.update(UnsafeBufferPointer(start: b.baseAddress?.assumingMemoryBound(to: UInt8.self), count: b.count))
            groesse += b.count
            if groesse - gemeldet >= 1 << 20 { gemeldet = groesse; fortschritt?(groesse) }
        }

        /// Schliesst die Datei; Ergebnis die Pruefsumme.
        func abschliessen() -> [UInt8] {
            if fd >= 0 { fsync(fd); close(fd); fd = -1 }
            return summe.finalize()
        }
    }

    /// Prozent-Kodierung fuer Abfrageteile (RFC 3986, unreservierte Zeichen bleiben).
    static func kodiert(_ s: String) -> String {
        var r = ""
        for b in s.utf8 {
            switch b {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E: r.append(Character(Unicode.Scalar(b)))
            default: r += "%" + hex([b])
            }
        }
        return r
    }
}

/// Mindestabstand je Rechner (Wikidata: eine Abfrage je Sekunde). Nach `429` gilt fuer den Rechner
/// der doppelte Abstand (hoechstens 8 s) und die Pause aus `Retry-After`.
actor Takt {
    private var frei: [String: ContinuousClock.Instant] = [:]
    private var faktor: [String: Int] = [:]

    func bremsen(_ rechner: String, pause: Int) {
        faktor[rechner] = min(8, (faktor[rechner] ?? 1) * 2)
        let bis = ContinuousClock.now + .seconds(min(max(pause, 1), 120))
        frei[rechner] = max(frei[rechner] ?? bis, bis)
    }

    func warten(_ rechner: String, abstand: Duration) async {
        let jetzt = ContinuousClock.now
        let start = max(jetzt, frei[rechner] ?? jetzt)
        frei[rechner] = start + abstand * (faktor[rechner] ?? 1)
        if start > jetzt { try? await Task.sleep(until: start, clock: .continuous) }
    }
}
