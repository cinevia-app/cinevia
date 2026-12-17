import FilmhortProtokoll
import Foundation
import Logging
import NIOCore
import NIOPosix
import Testing
@testable import filmhort_server

@Suite("Bonjour: DNS und Responder", .timeLimit(.minutes(3)))
struct BonjourTests {
    static let ank = Ankuendigung(name: "Wohnzimmer.Pi", rechner: "raspberrypi.fritz.box", port: 48443,
                                  txt: [("schluessel_fingerabdruck", "6MLeHC097TX50ki1d75YfNOZzPA5iqjov+k2Jml2/Xg="),
                                        ("protokoll_version", Protokoll.version), ("name", "Wohnzimmer.Pi")])
    static let adresse: [UInt8] = [192, 168, 1, 20]

    @Test func namenUndEintraege() {
        let a = Self.ank
        #expect(a.instanz == "Wohnzimmer Pi" && a.host == "raspberrypi-cinevia")
        #expect(a.instanzName.description == "Wohnzimmer Pi._cinevia._tcp.local." && a.hostName.description == "raspberrypi-cinevia.local.")
        #expect(Ankuendigung.hostlabel("Jürgens MacBook") == "J-rgens-MacBook" && Ankuendigung.hostlabel("--") == "server")
        #expect(Ankuendigung.label(String(repeating: "ä", count: 40)).utf8.count <= 63)
        #expect(DNS.Name("A.Local") == DNS.Name("a.local."))
        let zwei = a.umbenannt(2)
        #expect(zwei.instanz == "Wohnzimmer Pi (2)" && zwei.host == "raspberrypi-cinevia-2")
        #expect(zwei.umbenannt(3).instanz == "Wohnzimmer Pi (3)" && zwei.umbenannt(3).host == "raspberrypi-cinevia-3")
    }

    @Test func schreibenUndLesen() throws {
        let n = Self.ank.ankuendigung(adressen: [Self.adresse])
        let b = n.bytes()
        let zurueck = try DNS.lies(b)
        #expect(zurueck == n)
        // je Dienst (_cinevia, dann _filmhort) PTR, SRV, TXT; einmal A; je Dienst die Aufzaehlung
        #expect(zurueck.antworten.map(\.typ) == [DNS.ptr, DNS.srv, DNS.txt, DNS.ptr, DNS.srv, DNS.txt, DNS.a, DNS.ptr, DNS.ptr])
        #expect(zurueck.antworten[2].daten == .txt(Self.ank.txt) && zurueck.antworten[1].flush && !zurueck.antworten[0].flush)
        #expect(try DNS.lies(Self.ank.ankuendigung(adressen: [Self.adresse], ttl: 0).bytes()).antworten.allSatisfy { $0.ttl == 0 })
        // Abgeschnitten und kaputte Zeiger: Fehler, kein Absturz
        for n in [12, 20, b.count - 3] { #expect(throws: DNS.Fehler.self) { try DNS.lies(Array(b.prefix(n))) } }
        let schleife: [UInt8] = [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 12, 0, 1, 0, 1]
        #expect(throws: DNS.Fehler.zeiger) { try DNS.lies(schleife) }
    }

    /// Frage, wie sie mDNSResponder stellt: Namenskompression, QU-Bit, bekannte Antwort.
    @Test func kompressionUndBekannteAntwort() throws {
        // Frage PTR _cinevia._tcp.local, zweite Frage SRV <Instanz> mit Zeiger auf den Dienstnamen
        var b: [UInt8] = [0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0]
        let dienstAb = b.count
        DNS.Name("_cinevia._tcp.local").bytes(&b)
        b += [0, 12, 0x80, 1]
        b += [13] + Array("Wohnzimmer Pi".utf8) + [0xC0, UInt8(dienstAb)]
        b += [0, 33, 0, 1]
        let n = try DNS.lies(b)
        #expect(n.fragen.count == 2 && n.fragen[0].unicast && n.fragen[1].name == Self.ank.instanzName)
        let r = try #require(Self.ank.antwort(auf: n, adressen: [Self.adresse]))
        #expect(r.nachricht.antworten.map(\.typ) == [DNS.ptr, DNS.srv])
        #expect(r.nachricht.zusatz.map(\.typ) == [DNS.txt, DNS.a] && r.verzoegern && r.unicast)

        // Bekannte Antwort mit voller TTL: kein PTR
        var m = DNS.Nachricht(fragen: [DNS.Frage(name: Self.ank.dienstName, typ: DNS.ptr)])
        m.antworten = [Self.ank.eintraege(adressen: []).ptr]
        #expect(Self.ank.antwort(auf: m, adressen: [Self.adresse]) == nil)
        m.antworten[0].ttl = 100
        #expect(Self.ank.antwort(auf: m, adressen: [Self.adresse])?.nachricht.antworten.first?.typ == DNS.ptr)
    }

    @Test func antwortenJeFrage() throws {
        let a = Self.ank
        func frage(_ name: DNS.Name, _ typ: UInt16, legacy: Bool = false) -> Ankuendigung.Antwort? {
            var n = DNS.Nachricht(fragen: [DNS.Frage(name: name, typ: typ)]); n.id = 4711
            return a.antwort(auf: n, adressen: [Self.adresse], legacy: legacy)
        }
        #expect(frage(a.hostName, DNS.a)?.nachricht.antworten == [DNS.Eintrag(name: a.hostName, typ: DNS.a, flush: true, ttl: 120, daten: .a(Self.adresse))])
        #expect(frage(a.hostName, DNS.a)?.verzoegern == false)
        let aaaa = try #require(frage(a.hostName, DNS.aaaa))   // NSEC: kein IPv6
        #expect(aaaa.nachricht.antworten.map(\.typ) == [DNS.nsec] && aaaa.nachricht.zusatz.map(\.typ) == [DNS.a] && !aaaa.verzoegern)
        // NSEC-Bitmap: Fenster 0, ein Byte, Bit fuer A (Typ 1)
        guard case let .roh(d) = aaaa.nachricht.antworten[0].daten else { Issue.record("NSEC ohne Daten"); return }
        #expect(Array(d.suffix(3)) == [0, 1, 0x40])
        #expect(frage(a.instanzName, DNS.txt)?.nachricht.antworten.map(\.daten) == [.txt(a.txt)])
        #expect(frage(Ankuendigung.aufzaehlung, DNS.ptr)?.nachricht.antworten.map(\.daten) == a.dienstNamen.map { .ptr($0) })
        #expect(frage(DNS.Name("_andere._tcp.local"), DNS.ptr) == nil)
        #expect(frage(a.instanzName, DNS.any)?.nachricht.antworten.map(\.typ) == [DNS.srv, DNS.txt])
        // Einfacher Resolver: gleiche ID, Frage wiederholt, TTL 10, kein Cache-Flush
        let l = try #require(frage(a.instanzName, DNS.srv, legacy: true))
        #expect(l.unicast && l.nachricht.id == 4711 && l.nachricht.fragen.count == 1)
        #expect((l.nachricht.antworten + l.nachricht.zusatz).allSatisfy { $0.ttl == 10 && !$0.flush })
        // Antworten werden nicht beantwortet
        var antwort = a.ankuendigung(adressen: [Self.adresse]); antwort.fragen = [DNS.Frage(name: a.dienstName, typ: DNS.ptr)]
        #expect(a.antwort(auf: antwort, adressen: [Self.adresse]) == nil)
    }

    /// Umbenennung (Server-Sitzung 77): eine App von vorher sucht `_filmhort._tcp` und findet denselben Server
    /// (gleiche Instanz, gleicher Rechner, gleiche TXT), eine neue `_cinevia._tcp`.
    @Test func alterDienstnameWirdBeantwortet() throws {
        let a = Self.ank
        #expect(a.dienstNamen.map(\.description) == ["_cinevia._tcp.local.", "_filmhort._tcp.local."])
        let alt = DNS.Name("_filmhort._tcp.local")
        let r = try #require(a.antwort(auf: DNS.Nachricht(fragen: [DNS.Frage(name: alt, typ: DNS.ptr)]), adressen: [Self.adresse]))
        #expect(r.nachricht.antworten.map(\.daten) == [.ptr(a.instanzName(alt))])
        #expect(a.instanzName(alt).description == "Wohnzimmer Pi._filmhort._tcp.local.")
        #expect(r.nachricht.zusatz.map(\.typ) == [DNS.srv, DNS.txt, DNS.a])
        #expect(r.nachricht.zusatz[0].daten == .srv(prioritaet: 0, gewicht: 0, port: 48443, ziel: a.hostName))
        let srv = try #require(a.antwort(auf: DNS.Nachricht(fragen: [DNS.Frage(name: a.instanzName(alt), typ: DNS.any)]), adressen: [Self.adresse]))
        #expect(srv.nachricht.antworten.map(\.typ) == [DNS.srv, DNS.txt] && srv.nachricht.antworten[1].daten == .txt(a.txt))
        // Probe fragt nach beiden Instanzen und dem Rechner
        #expect(a.probe(adressen: [Self.adresse]).fragen.map(\.name) == [a.instanzName, a.instanzName(alt), a.hostName])
        // Fremder Server unter dem alten Namen mit unserer Instanz: Konflikt
        var fremd = Ankuendigung(name: "Wohnzimmer Pi", rechner: "anderer", port: 8443, txt: [])
        fremd.dienst = "_filmhort._tcp"; fremd.weitere = []
        #expect(a.konflikt(in: fremd.ankuendigung(adressen: [[192, 168, 1, 30]]), adressen: [Self.adresse]))
        // Ohne weitere Dienste nur der eigene
        var nur = a; nur.weitere = []
        #expect(nur.ankuendigung(adressen: [Self.adresse]).antworten.map(\.typ) == [DNS.ptr, DNS.srv, DNS.txt, DNS.a, DNS.ptr])
    }

    @Test func konflikt() {
        let a = Self.ank
        let eigene = a.ankuendigung(adressen: [Self.adresse])
        #expect(!a.konflikt(in: eigene, adressen: [Self.adresse]))           // eigenes Echo
        var fremd = Ankuendigung(name: "Wohnzimmer Pi", rechner: "raspberrypi", port: 8443, txt: []).ankuendigung(adressen: [[192, 168, 1, 30]])
        #expect(a.konflikt(in: fremd, adressen: [Self.adresse]))
        for i in fremd.antworten.indices { fremd.antworten[i].ttl = 0 }      // Abschied ist kein Konflikt
        #expect(!a.konflikt(in: fremd, adressen: [Self.adresse]))
        #expect(!a.konflikt(in: Ankuendigung(name: "Anderer", rechner: "x", port: 1, txt: []).ankuendigung(adressen: [[10, 0, 0, 1]]), adressen: [Self.adresse]))
    }

    /// Responder auf einem Testport: einfacher Resolver fragt per Unicast, bekommt SRV, TXT und A.
    ///
    /// Wartet auf das Ereignis (die Antwort), nicht auf eine Uhr (Server-Sitzung 52, wie `ueberDieAPI`): mit fest 3 s
    /// fiel der Test in Pipeline 30115, als er unter Last 91 s lief; die Antwort kam, nur spaeter. Die Frage geht alle
    /// 2 s erneut raus, wie ein Resolver es tut (UDP, ein verlorenes Paket waere sonst nie beantwortet); die 60 s sind nur
    /// die Notbremse unter dem Zeitlimit der Suite, damit ein Fehler "keine Antwort" sagt statt "Time limit exceeded".
    @Test func responderAntwortetPerUnicast() async throws {
        guard !MDNSResponder.schnittstellen().isEmpty else { return }   // ohne Netz nichts zu pruefen
        let port = Int.random(in: 40_000...49_000)
        let r = MDNSResponder(ankuendigung: Self.ank, logger: Logger(label: "test"), port: port)
        let gruppe = MultiThreadedEventLoopGroup.singleton
        try await r.starten(gruppe: gruppe)
        let empfangen = gruppe.next().makePromise(of: [UInt8].self)
        let empfaenger = Empfaenger(promise: empfangen)
        let client = try await DatagramBootstrap(group: gruppe)
            .channelInitializer { $0.pipeline.addHandler(empfaenger) }
            .bind(host: "127.0.0.1", port: 0).get()
        var frage = DNS.Nachricht(fragen: [DNS.Frage(name: Self.ank.instanzName, typ: DNS.any)]); frage.id = 99
        let ziel = try SocketAddress(ipAddress: "127.0.0.1", port: port)
        let bytes = frage.bytes()
        let fragen = client.eventLoop.scheduleRepeatedTask(initialDelay: .zero, delay: .seconds(2)) { _ in
            client.writeAndFlush(AddressedEnvelope(remoteAddress: ziel, data: client.allocator.buffer(bytes: bytes)), promise: nil)
        }
        // auf der Event-Loop des Kanals, wie `channelRead`: so wird das Versprechen nie zweimal erfuellt
        let notbremse = client.eventLoop.scheduleTask(in: .seconds(60)) {
            guard !empfaenger.fertig else { return }
            empfaenger.fertig = true
            empfangen.fail(ChannelError.ioOnClosedChannel)
        }
        let roh = try await empfangen.futureResult.get()
        fragen.cancel()
        notbremse.cancel()
        let antwort = try DNS.lies(roh)
        #expect(antwort.id == 99 && antwort.istAntwort)
        #expect(antwort.antworten.map(\.typ) == [DNS.srv, DNS.txt])
        #expect(antwort.antworten.first?.daten == .srv(prioritaet: 0, gewicht: 0, port: 48443, ziel: Self.ank.hostName))
        #expect(antwort.zusatz.contains { $0.typ == DNS.a })
        try await client.close()
        await r.beenden()
    }

    final class Empfaenger: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = AddressedEnvelope<ByteBuffer>
        let promise: EventLoopPromise<[UInt8]>
        /// Die Frage geht wiederholt raus: nur die erste Antwort zaehlt (nur auf der Event-Loop des Kanals gelesen).
        var fertig = false
        init(promise: EventLoopPromise<[UInt8]>) { self.promise = promise }
        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var e = unwrapInboundIn(data)
            guard !fertig else { return }
            fertig = true
            promise.succeed(e.data.readBytes(length: e.data.readableBytes) ?? [])
        }
    }

    @Test func txtNenntImmerTLS() {
        let mit = Dictionary(uniqueKeysWithValues: Ankuendigung.txt(name: "Pi", tls: true, fingerabdruck: "abc=", serverId: "srv-0123456789ab"))
        #expect(mit["tls"] == "1" && mit["fingerprint"] == "abc=" && mit["schluessel_fingerabdruck"] == "abc=")
        #expect(mit["server_id"] == "srv-0123456789ab")
        // Ein TXT-Eintrag hat hoechstens 255 Bytes (RFC 6763 6.1)
        #expect(Ankuendigung(name: "Pi", rechner: "pi", port: 1, txt: Ankuendigung.txt(name: "Pi", tls: true, fingerabdruck: String(repeating: "a", count: 44), serverId: "srv-0123456789ab")).txt.allSatisfy { $0.utf8.count <= 255 })
        #expect(mit["version"] == Protokoll.version && mit["pfad"] == "/api/v1" && mit["name"] == "Pi")
        let ohne = Dictionary(uniqueKeysWithValues: Ankuendigung.txt(name: "Mac", tls: false, fingerabdruck: nil))
        #expect(ohne["tls"] == "0" && ohne["fingerprint"] == nil && ohne["schluessel_fingerabdruck"] == nil && ohne["server_id"] == nil)
    }
}
