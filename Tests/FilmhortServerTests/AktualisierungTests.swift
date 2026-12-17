import FilmhortProtokoll
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSL
import Testing
@testable import filmhort_server

/// Kleiner HTTP-Server fuer die Tests: feste Antworten je Pfad, auf Wunsch Abbruch nach n Bytes.
final class Kleinserver: Sendable {
    struct Antwort: Sendable {
        var status = 200
        var koerper: [UInt8]
        var abbrechenNach: Int? = nil
    }

    let antworten = NIOLockedValueBox<[String: Antwort]>([:])
    let abrufe = NIOLockedValueBox<[String]>([])
    let kanal: Channel
    let mitTLS: Bool
    var url: String { "\(mitTLS ? "https" : "http")://127.0.0.1:\(kanal.localAddress!.port!)" }

    private init(_ k: Channel, tls: Bool) { kanal = k; mitTLS = tls }

    /// Mit `tls` (Server-Sitzung 53, Kanalvertrauen): HTTPS mit diesem Kontext, etwa einem Wegwerf-Zertifikat.
    static func starten(tls: NIOSSLContext? = nil) async throws -> Kleinserver {
        let box = NIOLockedValueBox<Kleinserver?>(nil)
        let k = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    if let tls { try ch.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls)) }
                    try ch.pipeline.syncOperations.addHandler(Handler(box.withLockedValue { $0! }))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let s = Kleinserver(k, tls: tls != nil)
        box.withLockedValue { $0 = s }
        return s
    }

    func stoppen() async { try? await kanal.close() }

    final class Handler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer
        let server: Kleinserver
        var gelesen: [UInt8] = []
        var fertig = false
        init(_ s: Kleinserver) { server = s }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var b = unwrapInboundIn(data)
            gelesen += b.readBytes(length: b.readableBytes) ?? []
            let text = String(decoding: gelesen, as: UTF8.self)
            guard !fertig, text.contains("\r\n\r\n") else { return }
            fertig = true
            let pfad = text.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            server.abrufe.withLockedValue { $0.append(pfad) }
            let a = server.antworten.withLockedValue { $0[pfad] } ?? Antwort(status: 404, koerper: Array("fehlt".utf8))
            var kopf = Array("HTTP/1.1 \(a.status) X\r\nContent-Length: \(a.koerper.count)\r\nConnection: close\r\n\r\n".utf8)
            kopf += a.abbrechenNach.map { Array(a.koerper.prefix($0)) } ?? a.koerper
            context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(bytes: kopf))).whenComplete { _ in context.close(promise: nil) }
        }
    }
}

@Suite("Selbstaktualisierung", .timeLimit(.minutes(3)))
struct AktualisierungTests {
    static let seed = [UInt8](repeating: 42, count: 32)
    static var schluessel: [UInt8] { Ed25519.oeffentlich(seed: seed) }
    static let pl = Freigabeliste.plattform
    static let logger = Logger(label: "test.aktualisierung")

    /// `detail` geht an Clients: ohne Quelltextpfade aus NIO-Fehlern (Server-Sitzung 37, gesehen an einem lokalen Server).
    @Test func detailOhnePfade() {
        let roh = "handshakeFailed(NIOSSL.BoringSSLError.sslError([Error: 268435581 error:1000007d:SSL routines:OPENSSL_internal:CERTIFICATE_VERIFY_FAILED at /Users/x/filmhort/.build/checkouts/swift-nio-ssl/Sources/CNIOBoringSSL/ssl/handshake.cc:320]))"
        let d = Aktualisierer.ohnePfade(roh)
        #expect(d == "handshakeFailed(NIOSSL.BoringSSLError.sslError([Error: 268435581 error:1000007d:SSL routines:OPENSSL_internal:CERTIFICATE_VERIFY_FAILED]))")
        #expect(Aktualisierer.ohnePfade("connectTimeout(NIOCore.TimeAmount(nanoseconds: 10000000000))") == "connectTimeout(NIOCore.TimeAmount(nanoseconds: 10000000000))")
    }

    @Test func versionen() {
        #expect(Version.neuer("0.3.1", als: "0.3.0"))
        #expect(Version.neuer("0.10.0", als: "0.9.9"))
        #expect(Version.neuer("0.4.0", als: "0.4.0-rc.1"))
        #expect(!Version.neuer("0.4.0-rc.1", als: "0.4.0"))
        #expect(Version.neuer("0.4.0-rc.10", als: "0.4.0-rc.9"))
        #expect(Version.neuer("0.4.0-rc.1", als: "0.4.0-beta.2"))
        #expect(Version.neuer("1.0.0-rc.1", als: "0.3.0"))
        #expect(!Version.neuer("0.3.0", als: "0.3.0"))
        #expect(!Version.neuer("0.2.9", als: "0.3.0"))
        #expect(!Version.gueltig("0.3") && !Version.gueltig("v0.3.0") && !Version.gueltig("0.3.0-") && Version.gueltig("0.3.0-rc.1"))
    }

    static func archiv(_ v: String, _ url: String, _ inhalt: [UInt8], seed: [UInt8] = seed, plattform: String = pl) -> Freigabeliste.Archiv {
        var a = Freigabeliste.Archiv(plattform: plattform, url: url, sha256: hex(SHA256.hash(inhalt)).lowercased(), groesse: inhalt.count, signatur: "")
        Freigabeliste.signieren(&a, version: v, seed: seed)
        return a
    }

    static func liste(_ e: [Freigabeliste.Eintrag]) -> [UInt8] { Array(try! JSONEncoder().encode(Freigabeliste.Liste(format: 1, freigaben: e))) }

    @Test func listeWaehltDieNeuesteFuerDiePlattform() throws {
        let x = [UInt8](repeating: 1, count: 10)
        let l = Self.liste([
            .init(version: "0.3.1", archive: [Self.archiv("0.3.1", "http://a/1", x)]),
            .init(version: "0.5.0", archive: [Self.archiv("0.5.0", "http://a/5", x, plattform: "andere-plattform")]),
            .init(version: "0.4.0", datum: "2026-12-01", hinweis: "neu", archive: [Self.archiv("0.4.0", "http://a/4", x)]),
            .init(version: "0.2.0", archive: [Self.archiv("0.2.0", "http://a/2", x)]),
        ])
        let n = try #require(try Freigabeliste.neueste(l, aktuell: "0.3.0", plattform: Self.pl))
        #expect(n.0.version == "0.4.0" && n.1.url == "http://a/4")
        #expect(Freigabeliste.signaturGueltig(n.1, version: "0.4.0", schluessel: [Self.schluessel]))
        // als andere Version ausgegeben: Signatur passt nicht
        #expect(!Freigabeliste.signaturGueltig(n.1, version: "0.4.1", schluessel: [Self.schluessel]))
        #expect(!Freigabeliste.signaturGueltig(n.1, version: "0.4.0", schluessel: Freigabeliste.schluessel))
        #expect(try Freigabeliste.neueste(l, aktuell: "0.4.0", plattform: Self.pl) == nil)
        #expect(throws: Freigabeliste.Fehler.self) { try Freigabeliste.neueste(Array("{\"format\":2,\"freigaben\":[]}".utf8), aktuell: "0.3.0", plattform: Self.pl) }
        #expect(throws: Freigabeliste.Fehler.self) { try Freigabeliste.neueste(Array("<html>".utf8), aktuell: "0.3.0", plattform: Self.pl) }
    }

    /// Ein Archiv wie scripts/baue-linux.sh: Ordner `filmhort-<v>-<plattform>` mit Binaries, `.sha256` und `web/`.
    /// Die "Binaries" sind Shell-Skripte, die `meldet` als Version ausgeben.
    /// `kennung`: Archive vor der Umbenennung (Server-Sitzung 77) heissen `filmhort-...`.
    static func baueArchiv(_ v: String, in ordner: String, meldet: String? = nil, falscheSumme: Bool = false,
                           kennung: String = Produkt.kennung) throws -> [UInt8] {
        let oben = ordner + "/bau/\(kennung)-\(v)-\(pl)"
        try FileManager.default.createDirectory(atPath: oben + "/web", withIntermediateDirectories: true)
        for name in ["server", "umwandler"] {
            let datei = oben + "/\(kennung)-\(name)-\(pl)"
            let inhalt = Array("#!/bin/sh\necho \(meldet ?? v)\n".utf8)
            try Posix.schreibeAtomar(datei, inhalt)
            chmod(datei, 0o755)
            let summe = falscheSumme ? String(repeating: "0", count: 64) : hex(SHA256.hash(inhalt)).lowercased()
            try Posix.schreibeAtomar(datei + ".sha256", Array("\(summe)  \(kennung)-\(name)-\(pl)\n".utf8))
        }
        try Posix.schreibeAtomar(oben + "/web/index.html", Array("neu \(v)".utf8))
        let ziel = ordner + "/archiv.tar.gz"
        let t = try Aktualisierer.ausfuehren("/usr/bin/tar", ["-czf", ziel, "-C", ordner + "/bau", "\(kennung)-\(v)-\(pl)"])
        #expect(t.status == 0, "\(t.ausgabe)")
        return try #require(Posix.lesen(ziel, hoechstens: 1 << 24))
    }

    /// Installation im eigenen Ordner: `bin/filmhort-server`, `bin/filmhort-umwandler` (melden 0.3.0), `web/`.
    static func installation(_ v: String) throws -> (programm: String, web: String) {
        let bin = v + "/bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: v + "/web", withIntermediateDirectories: true)
        for name in ["server", "umwandler"] {
            try Posix.schreibeAtomar(bin + "/\(Produkt.kennung)-\(name)", Array("#!/bin/sh\necho 0.3.0\n".utf8))
            chmod(bin + "/\(Produkt.kennung)-\(name)", 0o755)
        }
        try Posix.schreibeAtomar(v + "/web/index.html", Array("alt".utf8))
        return (bin + "/\(Produkt.kennung)-server", v + "/web")
    }

    struct Lauf {
        var server: Kleinserver
        var a: Aktualisierer
        var programm: String
        var web: String
        var ordner: String
        var ereignisse: NIOLockedValueBox<[Aktualisierung]>
        var audit: NIOLockedValueBox<[String]>
    }

    /// Server mit Liste (`/liste.json`) und Archiv (`/archiv.tar.gz`), Aktualisierer im Weg `selbst`.
    static func mitLauf(archiv: (String) throws -> [UInt8], eintrag: ((String, [UInt8]) -> Freigabeliste.Archiv)? = nil,
                        abbrechenNach: Int? = nil, anpassen: (inout Aktualisierer.Umgebung) -> Void = { _ in },
                        _ arbeit: (Lauf) async throws -> Void) async throws {
        try await mitTempVerzeichnis { v in
            let s = try await Kleinserver.starten()
            defer { Task { await s.stoppen() } }
            let inhalt = try archiv(v)
            let url = s.url + "/archiv.tar.gz"
            let ar = eintrag?(url, inhalt) ?? Self.archiv("0.9.0", url, inhalt)
            s.antworten.withLockedValue {
                $0["/liste.json"] = .init(koerper: Self.liste([.init(version: "0.9.0", hinweis: "Test", archive: [ar])]))
                $0["/archiv.tar.gz"] = .init(koerper: inhalt, abbrechenNach: abbrechenNach)
            }
            let (programm, web) = try Self.installation(v + "/inst")
            var u = Aktualisierer.Umgebung(kanal: s.url + "/liste.json", ordner: v + "/daten/aktualisierung", version: "0.3.0",
                                           schluessel: [Self.schluessel], programm: programm, webOrdner: web)
            u.unterSystemd = false
            u.helferUnit = v + "/keine.path"
            u.schlafen = { _ in }   // die Ankuendigung vor dem Neustart nicht wirklich abwarten (AktualisierungStreamTests)
            anpassen(&u)
            let ereignisse = NIOLockedValueBox<[Aktualisierung]>([]), audit = NIOLockedValueBox<[String]>([])
            let a = Aktualisierer(u, logger: Self.logger, melden: { e in ereignisse.withLockedValue { $0.append(e) } },
                                  protokoll: { art, _, _ in audit.withLockedValue { $0.append(art) } })
            try await arbeit(Lauf(server: s, a: a, programm: programm, web: web, ordner: u.ordner, ereignisse: ereignisse, audit: audit))
        }
    }

    static func text(_ p: String) -> String { String(decoding: Posix.lesen(p, hoechstens: 1 << 20) ?? [], as: UTF8.self) }

    /// Ein Archiv unter dem alten Namen (filmhort-0.9.0-..., vor Server-Sitzung 77) spielt der Server weiter ein.
    @Test func archivMitAltemNamen() async throws {
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0, kennung: Produkt.alteKennung) }) { l in
            _ = await l.a.pruefen()
            let (_, t) = try l.a.einspielen(version: "0.9.0", von: "tok-1")
            await t.value
            #expect(l.a.stand.zustand == .fertig && l.a.stand.grund == nil, "\(l.a.stand)")
            #expect(Self.text(l.programm).contains("echo 0.9.0"))
        }
    }

    @Test func selbstTauschtMitRueckfallDatei() async throws {
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0) }) { l in
            #expect(l.a.weg == .selbst)
            #expect(l.a.stand.zustand == .keine && l.a.verfuegbar == nil)
            let s = await l.a.pruefen()
            #expect(s.zustand == .verfuegbar && s.verfuegbar?.version == "0.9.0" && s.verfuegbar?.hinweis == "Test" && s.zuletztGeprueft != nil)
            #expect(l.a.verfuegbar == "0.9.0")
            #expect(throws: Aktualisierer.Ablehnung.keine) { try l.a.einspielen(version: "0.8.0", von: "tok-1") }
            let (laeuft, t) = try l.a.einspielen(version: "0.9.0", von: "tok-1")
            #expect(laeuft.zustand == .laeuft && laeuft.schritt == "laden")
            #expect(throws: Aktualisierer.Ablehnung.laeuft) { try l.a.einspielen(version: nil, von: "tok-1") }
            await t.value
            let e = l.a.stand
            #expect(e.zustand == .fertig && e.neustartNoetig == true && e.grund == nil, "\(e)")
            #expect(e.hinweis?.contains("0.9.0") == true)
            #expect(Self.text(l.programm).contains("echo 0.9.0") && Self.text(l.programm + ".alt").contains("echo 0.3.0"))
            let umwandler = (l.programm as NSString).deletingLastPathComponent + "/\(Produkt.kennung)-umwandler"
            #expect(Self.text(umwandler).contains("echo 0.9.0") && Self.text(umwandler + ".alt").contains("echo 0.3.0"))
            #expect(Self.text(l.web + "/index.html") == "neu 0.9.0" && Self.text(l.web + ".alt/index.html") == "alt")
            #expect(FileManager.default.isExecutableFile(atPath: l.programm))
            // aufgeraeumt: kein Archiv, nichts Entpacktes
            #expect(Posix.eintraege(l.ordner).sorted() == ["stand.json"], "\(Posix.eintraege(l.ordner))")
            #expect(l.audit.withLockedValue { $0 } == ["aktualisierung", "aktualisierung_fertig"])
            let schritte = l.ereignisse.withLockedValue { $0.map { "\($0.zustand.rawValue)/\($0.schritt ?? "-")" } }
            #expect(schritte.first == "verfuegbar/-" && schritte.contains("laeuft/pruefen") && schritte.contains("laeuft/einspielen") && schritte.last == "fertig/-", "\(schritte)")
            // Start mit der alten Fassung (noch nicht neu gestartet): Neustart weiter noetig
            let alt = Aktualisierer(l.a.umgebung, logger: Self.logger)
            #expect(alt.stand.zustand == .fertig && alt.stand.neustartNoetig == true)
            // neuer Start mit der neuen Fassung: fertig, kein Neustart mehr noetig
            var u = l.a.umgebung
            u.version = "0.9.0"
            let neu = Aktualisierer(u, logger: Self.logger)
            #expect(neu.stand.zustand == .fertig && neu.stand.neustartNoetig == nil && neu.stand.hinweis == nil && neu.verfuegbar == nil, "\(neu.stand)")
        }
    }

    @Test func unterSystemdNeustart() async throws {
        let neustart = NIOLockedValueBox(0)
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0) }, anpassen: { u in
            u.unterSystemd = true
            u.neustarten = { neustart.withLockedValue { $0 += 1 } }
        }) { l in
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(neustart.withLockedValue { $0 } == 1)
            #expect(l.a.stand.zustand == .laeuft && l.a.stand.schritt == "neustart")
            var u = l.a.umgebung
            u.version = "0.9.0"
            #expect(Aktualisierer(u, logger: Self.logger).stand.zustand == .fertig)
        }
    }

    @Test func falschePruefsumme() async throws {
        // Signatur gueltig, aber ueber eine andere Pruefsumme: das geladene Archiv passt nicht
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0) },
                               eintrag: { url, inhalt in Self.archiv("0.9.0", url, inhalt + [0]) }) { l in
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            let s = l.a.stand
            #expect(s.zustand == .fehlgeschlagen && s.grund == .pruefsummeFalsch, "\(s)")
            #expect(Self.text(l.programm).contains("echo 0.3.0") && !FileManager.default.fileExists(atPath: l.programm + ".alt"))
            #expect(Posix.eintraege(l.ordner) == ["stand.json"])
            #expect(l.a.verfuegbar == "0.9.0")
            #expect(l.audit.withLockedValue { $0 } == ["aktualisierung", "aktualisierung_fehlgeschlagen"])
        }
    }

    @Test func falscheSummeEinesBinarysImArchiv() async throws {
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0, falscheSumme: true) }) { l in
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(l.a.stand.grund == .pruefsummeFalsch && Self.text(l.programm).contains("echo 0.3.0"))
        }
    }

    @Test func falscheSignaturLaedtNicht() async throws {
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0) },
                               eintrag: { url, inhalt in Self.archiv("0.9.0", url, inhalt, seed: [UInt8](repeating: 9, count: 32)) }) { l in
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(l.a.stand.zustand == .fehlgeschlagen && l.a.stand.grund == .signaturFalsch)
            #expect(!l.server.abrufe.withLockedValue { $0 }.contains("/archiv.tar.gz"))
            #expect(Self.text(l.programm).contains("echo 0.3.0"))
        }
    }

    @Test func abbruchBeimLaden() async throws {
        try await Self.mitLauf(archiv: { _ in (0..<(3 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 7) } }, abbrechenNach: 1 << 20) { l in
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            let s = l.a.stand
            #expect(s.zustand == .fehlgeschlagen && s.grund == .ladenAbgebrochen, "\(s)")
            #expect(Posix.eintraege(l.ordner) == ["stand.json"])
            // erneut versuchen geht (nichts haengt)
            l.server.antworten.withLockedValue { $0["/archiv.tar.gz"]?.abbrechenNach = nil }
            await (try l.a.einspielen(version: "0.9.0", von: "tok-1")).1.value
            #expect(l.a.stand.grund == .freigabeUngueltig, "kein tar.gz: \(l.a.stand)")
        }
    }

    @Test func neueFassungStartetNicht() async throws {
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0, meldet: "kaputt") }) { l in
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(l.a.stand.grund == .neueFassungStartetNicht && Self.text(l.programm).contains("echo 0.3.0"))
            #expect(Self.text(l.web + "/index.html") == "alt")
        }
    }

    /// Als root ist `/usr/bin/true` beschreibbar, der Weg ist dann `selbst` (Abschlussprobe im Container, Server-Sitzung 83).
    @Test(.enabled(if: !Posix.istRoot)) func vonHandNenntDenBefehl() async throws {
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0) }, anpassen: { u in u.programm = "/usr/bin/true" }) { l in
            #expect(l.a.weg == .vonHand)
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            let s = l.a.stand
            #expect(s.zustand == .fehlgeschlagen && s.grund == .einspielenNichtMoeglich)
            #expect(s.hinweis?.contains("aktualisieren.sh --von") == true && s.hinweis?.contains(l.ordner) == true, "\(s.hinweis ?? "-")")
            #expect(Posix.eintraege(l.ordner).contains("\(Produkt.kennung)-0.9.0-\(Self.pl).tar.gz"))
        }
    }

    @Test func automatischUeberDenHelfer() async throws {
        try await Self.mitLauf(archiv: { try Self.baueArchiv("0.9.0", in: $0) }, anpassen: { u in
            u.unterSystemd = true
            u.helferUnit = u.ordner + "/../helfer.path"
            try? FileManager.default.createDirectory(atPath: u.ordner, withIntermediateDirectories: true)
            try? Posix.schreibeAtomar(u.helferUnit, Array("[Path]\nPathExists=\(u.ordner)/auftrag.json\n".utf8))
        }) { l in
            #expect(l.a.weg == .automatisch)
            await l.a.pruefen()
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            #expect(l.a.stand.zustand == .laeuft && l.a.stand.schritt == "einspielen")
            let auftrag = try JSONDecoder().decode(Aktualisierer.Auftrag.self, from: Data(try #require(Posix.lesen(l.ordner + "/auftrag.json", hoechstens: 4096))))
            #expect(auftrag.version == "0.9.0" && auftrag.plattform == Self.pl && Posix.info(auftrag.archiv) != nil)
            #expect(Self.text(l.programm).contains("echo 0.3.0"))
            // Helfer meldet einen Fehler (Rueckfall): fehlgeschlagen mit seinem Grund
            try Posix.schreibeAtomar(l.ordner + "/ergebnis.json", Array(#"{"version":"0.9.0","ok":false,"grund":"neue_fassung_startet_nicht","detail":"gesundheit 503"}"#.utf8))
            await l.a.takt(stunde: 12)
            #expect(l.a.stand.zustand == .fehlgeschlagen && l.a.stand.grund == .neueFassungStartetNicht && l.a.stand.detail == "gesundheit 503")
            #expect(Posix.info(l.ordner + "/ergebnis.json") == nil && Posix.info(auftrag.archiv) == nil)
            // ohne Ergebnis nach der Wartezeit: fehlgeschlagen
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            l.a.helferErgebnisPruefen(jetzt: Posix.jetzt + l.a.umgebung.helferWarten + 1)
            #expect(l.a.stand.zustand == .fehlgeschlagen && l.a.stand.grund == .einspielenFehlgeschlagen)
            #expect(Posix.info(l.ordner + "/auftrag.json") == nil)
            // dritter Lauf; der Helfer startet die neue Fassung, die meldet fertig
            await (try l.a.einspielen(version: nil, von: "tok-1")).1.value
            var u = l.a.umgebung
            u.version = "0.9.0"
            let neu = Aktualisierer(u, logger: Self.logger)
            #expect(neu.stand.zustand == .fertig && neu.stand.version == "0.9.0")
        }
    }

    @Test func kanalNichtErreichbarUndTakt() async throws {
        try await mitTempVerzeichnis { v in
            let zaehler = NIOLockedValueBox(0)
            var u = Aktualisierer.Umgebung(kanal: "http://127.0.0.1:9/liste.json", ordner: v + "/a", version: "0.3.0", programm: "")
            u.holen = { _, _ in zaehler.withLockedValue { $0 += 1 }; throw Abruf.Fehler.abgebrochen }
            let a = Aktualisierer(u, logger: Self.logger)
            await a.takt(stunde: 12)
            #expect(zaehler.withLockedValue { $0 } == 0)
            await a.takt(stunde: 3)
            #expect(zaehler.withLockedValue { $0 } == 1)
            #expect(a.stand.zustand == .keine && a.stand.grund == .kanalNichtErreichbar && a.stand.zuletztGeprueft == nil)
            await a.takt(stunde: 4)
            #expect(zaehler.withLockedValue { $0 } == 1, "hoechstens einmal am Tag")
            await a.takt(jetzt: Posix.jetzt + 21 * 3600, stunde: 3)
            #expect(zaehler.withLockedValue { $0 } == 2)
            // Kanal aus: nichts
            var aus = u
            aus.kanal = ""
            let b = Aktualisierer(aus, logger: Self.logger)
            await b.takt(stunde: 3)
            #expect(b.stand.kanal == nil && zaehler.withLockedValue { $0 } == 2)
            #expect(throws: Aktualisierer.Ablehnung.kanalAus) { try b.einspielen(version: nil, von: "t") }
        }
    }

    /// Auftrag 64 Punkt 1: solange es noch nie eine Freigabeliste gab, ist ein 404 des Kanals kein Stoerfall (am Pi
    /// die einzige Warnung der Woche, jede Nacht dieselbe): einmal je Start als `notice`, danach still. Alles andere
    /// und ein 404 nach einer schon gelesenen Liste bleiben `warning`; der Stand nennt den Grund in jedem Fall.
    @Test func nochKeineFreigabeNurEinmalUndLeise() async throws {
        try await mitTempVerzeichnis { v in
            let s = try await Kleinserver.starten()
            defer { Task { await s.stoppen() } }
            let mitschrift = Mitschrift()
            let logger = Logger(label: "test.aktualisierung.404") { _ in MitschriftHandler(mitschrift: mitschrift) }
            let u = Aktualisierer.Umgebung(kanal: s.url + "/liste.json", ordner: v + "/a", version: "0.3.0", schluessel: [Self.schluessel], programm: "")
            func zeilen(_ stufe: String) -> [String] { mitschrift.alle.filter { $0.hasPrefix(stufe + ":") && $0.contains("Aktualisierung:") } }

            // 1. nie eine Liste gelesen, 404 (echter Abruf ueber `standardHolen`): ein Hinweis, keine Warnung
            let a = Aktualisierer(u, logger: logger)
            for _ in 0..<3 { await a.pruefen() }
            #expect(zeilen("notice").count == 1 && zeilen("notice").first?.contains("noch keine Freigabe veroeffentlicht") == true, "\(mitschrift.alle)")
            #expect(zeilen("warning").isEmpty, "\(mitschrift.alle)")
            // der Stand sagt es weiter (GET /aktualisierung, /einstellungen)
            #expect(a.stand.zustand == .keine && a.stand.grund == .kanalNichtErreichbar && a.stand.zuletztGeprueft == nil)
            #expect(a.stand.detail?.hasSuffix("/liste.json: HTTP 404") == true, "\(a.stand.detail ?? "-")")

            // 2. nach einem Neustart wieder genau einmal
            let b = Aktualisierer(u, logger: logger)
            await b.pruefen(); await b.pruefen()
            #expect(zeilen("notice").count == 2 && zeilen("warning").isEmpty, "\(mitschrift.alle)")

            // 3. andere Antworten bleiben Warnungen, auch ohne je gelesene Liste: 503, kaputter Inhalt
            s.antworten.withLockedValue { $0["/liste.json"] = .init(status: 503, koerper: Array("spaeter".utf8)) }
            await b.pruefen()
            #expect(zeilen("warning").count == 1 && zeilen("warning").last?.contains("HTTP 503") == true, "\(mitschrift.alle)")
            s.antworten.withLockedValue { $0["/liste.json"] = .init(koerper: Array("<html>".utf8)) }
            await b.pruefen()
            #expect(zeilen("warning").count == 2 && b.stand.grund == .freigabeUngueltig, "\(mitschrift.alle)")

            // 4. eine Liste gelesen (leer: nichts Neues), danach 404: Warnung, jedes Mal, auch nach einem Neustart
            s.antworten.withLockedValue { $0["/liste.json"] = .init(koerper: Self.liste([])) }
            await b.pruefen()
            #expect(b.stand.zuletztGeprueft != nil && b.stand.grund == nil && zeilen("warning").count == 2)
            s.antworten.withLockedValue { $0["/liste.json"] = nil }
            await b.pruefen(); await b.pruefen()
            #expect(zeilen("warning").count == 4 && zeilen("warning").last?.contains("HTTP 404") == true, "\(mitschrift.alle)")
            let c = Aktualisierer(u, logger: logger)
            await c.pruefen()
            #expect(zeilen("warning").count == 5 && zeilen("notice").count == 2, "\(mitschrift.alle)")
        }
    }

    @Test func http() async throws {
        try await HTTPTests.mitServer { u in
            #expect(try await HTTPTests.curl(u, "/api/v1/aktualisierung", anmelden: false).status == 401)
            let g = try await HTTPTests.curl(u, "/api/v1/aktualisierung")
            #expect(g.status == 200)
            let s = try JSON.dekodieren(Aktualisierung.self, g.koerper)
            #expect(s.version == Produkt.version && s.kanal == nil)
            let e = try await HTTPTests.curl(u, "/api/v1/aktualisierung/einspielen", ["-X", "POST", "-d", #"{"version":"0.0.0-pruefung"}"#])
            #expect(e.status == 409 && String(decoding: e.koerper, as: UTF8.self).contains("keine_aktualisierung"))
            #expect(try await HTTPTests.curl(u, "/api/v1/aktualisierung/pruefen", ["-X", "POST"]).status == 200)
            #expect(try await HTTPTests.curl(u, "/api/v1/aktualisierung", ["-X", "DELETE"]).status == 405)
        }
    }
}
