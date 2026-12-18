import CineviaProtocol
import Foundation
import Logging
import NIOCore
import NIOPosix
import Testing
@testable import cinevia_server

@Suite("Bonjour: DNS and responder", .timeLimit(.minutes(3)))
struct BonjourTests {
    static let ann = Announcement(name: "LivingRoom.Pi", computer: "raspberrypi.fritz.box", port: 48443,
                                  txt: [("key_fingerprint", "6MLeHC097TX50ki1d75YfNOZzPA5iqjov+k2Jml2/Xg="),
                                        ("protocol_version", WireProtocol.version), ("name", "LivingRoom.Pi")])
    static let address: [UInt8] = [192, 168, 1, 20]

    @Test func namesAndItems() {
        let a = Self.ann
        #expect(a.instance == "LivingRoom Pi" && a.host == "raspberrypi-cinevia")
        #expect(a.instanceName.description == "LivingRoom Pi._cinevia._tcp.local." && a.hostName.description == "raspberrypi-cinevia.local.")
        #expect(Announcement.hostlabel("Jürgens MacBook") == "J-rgens-MacBook" && Announcement.hostlabel("--") == "server") // language-check: german-data
        #expect(Announcement.label(String(repeating: "ä", count: 40)).utf8.count <= 63) // language-check: german-data
        #expect(DNS.Name("A.Local") == DNS.Name("a.local."))
        let two = a.renamed(2)
        #expect(two.instance == "LivingRoom Pi (2)" && two.host == "raspberrypi-cinevia-2")
        #expect(two.renamed(3).instance == "LivingRoom Pi (3)" && two.renamed(3).host == "raspberrypi-cinevia-3")
    }

    @Test func writeAndRead() throws {
        let n = Self.ann.announcement(addresses: [Self.address])
        let b = n.bytes()
        let back = try DNS.readInto(b)
        #expect(back == n)
        // per service (_cinevia, then the legacy one) PTR, SRV, TXT; A once; per service the enumeration
        #expect(back.responses.map(\.type) == [DNS.ptr, DNS.srv, DNS.txt, DNS.ptr, DNS.srv, DNS.txt, DNS.a, DNS.ptr, DNS.ptr])
        #expect(back.responses[2].data == .txt(Self.ann.txt) && back.responses[1].flush && !back.responses[0].flush)
        #expect(try DNS.readInto(Self.ann.announcement(addresses: [Self.address], ttl: 0).bytes()).responses.allSatisfy { $0.ttl == 0 })
        // Truncated and broken pointers: error, no crash
        for n in [12, 20, b.count - 3] { #expect(throws: DNS.Problem.self) { try DNS.readInto(Array(b.prefix(n))) } }
        let loop: [UInt8] = [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 12, 0, 1, 0, 1]
        #expect(throws: DNS.Problem.pointer) { try DNS.readInto(loop) }
    }

    /// A question as mDNSResponder asks it: name compression, QU bit, known answer.
    @Test func compressionAndKnownResponse() throws {
        // Question PTR _cinevia._tcp.local, second question SRV <instance> with a pointer to the service name
        var b: [UInt8] = [0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0]
        let serviceFrom = b.count
        DNS.Name("_cinevia._tcp.local").bytes(&b)
        b += [0, 12, 0x80, 1]
        b += [13] + Array("LivingRoom Pi".utf8) + [0xC0, UInt8(serviceFrom)]
        b += [0, 33, 0, 1]
        let n = try DNS.readInto(b)
        #expect(n.questions.count == 2 && n.questions[0].unicast && n.questions[1].name == Self.ann.instanceName)
        let r = try #require(Self.ann.response(on: n, addresses: [Self.address]))
        #expect(r.message.responses.map(\.type) == [DNS.ptr, DNS.srv])
        #expect(r.message.addition.map(\.type) == [DNS.txt, DNS.a] && r.delay && r.unicast)

        // Known answer with full TTL: no PTR
        var m = DNS.Message(questions: [DNS.Question(name: Self.ann.serviceName, type: DNS.ptr)])
        m.responses = [Self.ann.items(addresses: []).ptr]
        #expect(Self.ann.response(on: m, addresses: [Self.address]) == nil)
        m.responses[0].ttl = 100
        #expect(Self.ann.response(on: m, addresses: [Self.address])?.message.responses.first?.type == DNS.ptr)
    }

    @Test func responsesPerQuestion() throws {
        let a = Self.ann
        func question(_ name: DNS.Name, _ type: UInt16, legacy: Bool = false) -> Announcement.Response? {
            var n = DNS.Message(questions: [DNS.Question(name: name, type: type)]); n.id = 4711
            return a.response(on: n, addresses: [Self.address], legacy: legacy)
        }
        #expect(question(a.hostName, DNS.a)?.message.responses == [DNS.Entry(name: a.hostName, type: DNS.a, flush: true, ttl: 120, data: .a(Self.address))])
        #expect(question(a.hostName, DNS.a)?.delay == false)
        let aaaa = try #require(question(a.hostName, DNS.aaaa))   // NSEC: no IPv6
        #expect(aaaa.message.responses.map(\.type) == [DNS.nsec] && aaaa.message.addition.map(\.type) == [DNS.a] && !aaaa.delay)
        // NSEC bitmap: window 0, one byte, bit for A (type 1)
        guard case let .raw(d) = aaaa.message.responses[0].data else { Issue.record("NSEC without data"); return }
        #expect(Array(d.suffix(3)) == [0, 1, 0x40])
        #expect(question(a.instanceName, DNS.txt)?.message.responses.map(\.data) == [.txt(a.txt)])
        #expect(question(Announcement.enumeration, DNS.ptr)?.message.responses.map(\.data) == a.serviceNames.map { .ptr($0) })
        #expect(question(DNS.Name("_other._tcp.local"), DNS.ptr) == nil)
        #expect(question(a.instanceName, DNS.any)?.message.responses.map(\.type) == [DNS.srv, DNS.txt])
        // Legacy resolver: same ID, question repeated, TTL 10, no cache flush
        let l = try #require(question(a.instanceName, DNS.srv, legacy: true))
        #expect(l.unicast && l.message.id == 4711 && l.message.questions.count == 1)
        #expect((l.message.responses + l.message.addition).allSatisfy { $0.ttl == 10 && !$0.flush })
        // Responses are not answered
        var response = a.announcement(addresses: [Self.address]); response.questions = [DNS.Question(name: a.serviceName, type: DNS.ptr)]
        #expect(a.response(on: response, addresses: [Self.address]) == nil)
    }

    /// Rename (server session 77): an app from before looks for the old service name and finds the same server
    /// (same instance, same host, same TXT), a new one looks for `_cinevia._tcp`.
    @Test func alterServiceNameIsAnswered() throws {
        let a = Self.ann
        #expect(a.serviceNames.map(\.description) == ["_cinevia._tcp.local.", "_filmhort._tcp.local."]) // language-check: german-data (legacy service name)
        let old = DNS.Name("_filmhort._tcp.local") // language-check: german-data (legacy service name)
        let r = try #require(a.response(on: DNS.Message(questions: [DNS.Question(name: old, type: DNS.ptr)]), addresses: [Self.address]))
        #expect(r.message.responses.map(\.data) == [.ptr(a.instanceName(old))])
        #expect(a.instanceName(old).description == "LivingRoom Pi._filmhort._tcp.local.") // language-check: german-data (legacy service name)
        #expect(r.message.addition.map(\.type) == [DNS.srv, DNS.txt, DNS.a])
        #expect(r.message.addition[0].data == .srv(priority: 0, weight: 0, port: 48443, target: a.hostName))
        let srv = try #require(a.response(on: DNS.Message(questions: [DNS.Question(name: a.instanceName(old), type: DNS.any)]), addresses: [Self.address]))
        #expect(srv.message.responses.map(\.type) == [DNS.srv, DNS.txt] && srv.message.responses[1].data == .txt(a.txt))
        // The probe asks for both instances and the host
        #expect(a.probe(addresses: [Self.address]).questions.map(\.name) == [a.instanceName, a.instanceName(old), a.hostName])
        // Foreign server under the old name with our instance: conflict
        var foreign = Announcement(name: "LivingRoom Pi", computer: "other", port: 8443, txt: [])
        foreign.service = "_filmhort._tcp"; foreign.further = [] // language-check: german-data (legacy service name)
        #expect(a.conflict(in: foreign.announcement(addresses: [[192, 168, 1, 30]]), addresses: [Self.address]))
        // Without further services only our own
        var only = a; only.further = []
        #expect(only.announcement(addresses: [Self.address]).responses.map(\.type) == [DNS.ptr, DNS.srv, DNS.txt, DNS.a, DNS.ptr])
    }

    @Test func conflict() {
        let a = Self.ann
        let own = a.announcement(addresses: [Self.address])
        #expect(!a.conflict(in: own, addresses: [Self.address]))           // own echo
        var foreign = Announcement(name: "LivingRoom Pi", computer: "raspberrypi", port: 8443, txt: []).announcement(addresses: [[192, 168, 1, 30]])
        #expect(a.conflict(in: foreign, addresses: [Self.address]))
        for i in foreign.responses.indices { foreign.responses[i].ttl = 0 }      // a goodbye is not a conflict
        #expect(!a.conflict(in: foreign, addresses: [Self.address]))
        #expect(!a.conflict(in: Announcement(name: "Other", computer: "x", port: 1, txt: []).announcement(addresses: [[10, 0, 0, 1]]), addresses: [Self.address]))
    }

    /// Responder on a test port: a legacy resolver asks via unicast and gets SRV, TXT and A.
    ///
    /// Waits for the event (the response), not for a clock (server session 52, like `overTheAPI`): with a fixed 3 s
    /// the test failed in pipeline 30115 when it ran for 91 s under load; the response came, only later. The question goes
    /// out again every 2 s, as a resolver does (UDP, a lost packet would otherwise never be answered); the 60 s are only
    /// the emergency brake below the suite's time limit, so that a failure says "no response" instead of "Time limit exceeded".
    @Test func responderRespondsPerUnicast() async throws {
        guard !MDNSResponder.interfaces().isEmpty else { return }   // without a network there is nothing to test
        let port = Int.random(in: 40_000...49_000)
        let r = MDNSResponder(announcement: Self.ann, logger: Logger(label: "test"), port: port)
        let group = MultiThreadedEventLoopGroup.singleton
        try await r.start(group: group)
        let receive = group.next().makePromise(of: [UInt8].self)
        let recipient = Recipient(promise: receive)
        let client = try await DatagramBootstrap(group: group)
            .channelInitializer { $0.pipeline.addHandler(recipient) }
            .bind(host: "127.0.0.1", port: 0).get()
        var question = DNS.Message(questions: [DNS.Question(name: Self.ann.instanceName, type: DNS.any)]); question.id = 99
        let target = try SocketAddress(ipAddress: "127.0.0.1", port: port)
        let bytes = question.bytes()
        let questions = client.eventLoop.scheduleRepeatedTask(initialDelay: .zero, delay: .seconds(2)) { _ in
            client.writeAndFlush(AddressedEnvelope(remoteAddress: target, data: client.allocator.buffer(bytes: bytes)), promise: nil)
        }
        // on the channel's event loop, like `channelRead`: this way the promise is never fulfilled twice
        let emergencyBrake = client.eventLoop.scheduleTask(in: .seconds(60)) {
            guard !recipient.done else { return }
            recipient.done = true
            receive.fail(ChannelError.ioOnClosedChannel)
        }
        let raw = try await receive.futureResult.get()
        questions.cancel()
        emergencyBrake.cancel()
        let response = try DNS.readInto(raw)
        #expect(response.id == 99 && response.isResponse)
        #expect(response.responses.map(\.type) == [DNS.srv, DNS.txt])
        #expect(response.responses.first?.data == .srv(priority: 0, weight: 0, port: 48443, target: Self.ann.hostName))
        #expect(response.addition.contains { $0.type == DNS.a })
        try await client.close()
        await r.stop()
    }

    final class Recipient: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = AddressedEnvelope<ByteBuffer>
        let promise: EventLoopPromise<[UInt8]>
        /// The question goes out repeatedly: only the first response counts (read only on the channel's event loop).
        var done = false
        init(promise: EventLoopPromise<[UInt8]>) { self.promise = promise }
        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var e = unwrapInboundIn(data)
            guard !done else { return }
            done = true
            promise.succeed(e.data.readBytes(length: e.data.readableBytes) ?? [])
        }
    }

    @Test func txtNamesAlwaysTLS() {
        let with = Dictionary(uniqueKeysWithValues: Announcement.txt(name: "Pi", tls: true, fingerprint: "abc=", serverId: "srv-0123456789ab"))
        #expect(with["tls"] == "1" && with["fingerprint"] == "abc=" && with["key_fingerprint"] == "abc=")
        #expect(with["server_id"] == "srv-0123456789ab")
        // A TXT entry has at most 255 bytes (RFC 6763 6.1)

        #expect(Announcement(name: "Pi", computer: "pi", port: 1, txt: Announcement.txt(name: "Pi", tls: true, fingerprint: String(repeating: "a", count: 44), serverId: "srv-0123456789ab")).txt.allSatisfy { $0.utf8.count <= 255 })
        #expect(with["protocol_version"] == WireProtocol.version && with["path"] == "/api/v2" && with["name"] == "Pi")
        // wire-compat for app build 18: the v1 names next to the v2 ones
        #expect(with["version"] == LegacyV1.protocolVersion && with["pfad"] == "/api/v1" && with["schluessel_fingerabdruck"] == "abc=")  // language-check: german-data (v1 TXT names)
        let without = Dictionary(uniqueKeysWithValues: Announcement.txt(name: "Mac", tls: false, fingerprint: nil))
        #expect(without["tls"] == "0" && without["fingerprint"] == nil && without["key_fingerprint"] == nil && without["server_id"] == nil)
    }
}
