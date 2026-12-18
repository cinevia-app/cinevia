import CineviaProtocol
import Foundation
import Logging
import NIOSSL
import Testing
@testable import cinevia_server

/// Release list behind a custom certificate (server session 53, brief 47 item 3): trust only for the channel, via
/// fingerprint (configuration or web client) or CA file; errors with code, fingerprint and next step.
/// Everything with throwaway certificates against a small server on 127.0.0.1.
@Suite("Channel trust: release list behind a custom certificate", .timeLimit(.minutes(3)))
struct ChannelTrustTests {
    typealias A = UpdateTests
    static let logger = Logger(label: "test.channel-trust")

    /// Throwaway certificate (self-signed, names `name`, `name.local`, `localhost`, 127.0.0.1) and a small server with it.
    static func channel(_ v: String, _ name: String = "channel", ca: Bool = false) async throws -> (Certificate.Material, SmallServer, String) {
        let folder = v + "/tls-" + name
        var m = try Certificate.load(directory: folder, certificate: nil, key: nil, hostname: name)
        if ca {   // like `openssl req -x509`: self-signed with CA:TRUE (usable as a root in a CA file)
            let d = try #require(Certificate.fromSEC1(try Certificate.readText(folder + "/key.pem")))
            let certificateDER = try Certificate.generate(key: P256.LookupKey(privateValue: d), hostname: name, ca: true)
            try Certificate.writeFile(Certificate.pem("CERTIFICATE", certificateDER), after: folder + "/certificate.pem", permissions: 0o644)
            m = try Certificate.material(certificatePath: folder + "/certificate.pem", keyPath: folder + "/key.pem", new: false)
        }
        let s = try await SmallServer.start(tls: try Server.tlsContext(m))
        s.responses.withLockedValue { $0["/list.json"] = .init(body: A.list([])) }
        return (m, s, folder + "/certificate.pem")
    }

    static func updater(_ s: SmallServer, _ v: String, _ adjust: (inout Updater.Environment) -> Void = { _ in }) -> Updater {
        var u = Updater.Environment(channel: s.url + "/list.json", folder: v + "/update", version: "0.3.0",
                                       key: [A.key], program: "", webFolder: nil)
        u.helperUnit = v + "/none.path"
        adjust(&u)
        return Updater(u, logger: logger)
    }

    /// Without trust: `channel_unreachable` as before, but with code, fingerprint and way forward instead of just handshakeFailed.
    @Test func withoutTrustCodeWithFingerprintAndWayForward() async throws {
        try await withTempDirectory { v in
            let (m, s, _) = try await Self.channel(v)
            defer { Task { await s.stop() } }
            let a = Self.updater(s, v)
            let st = await a.check()
            #expect(st.reason == .channelUnreachable)
            #expect(st.detailCode == "channel_certificate_unknown")
            #expect(st.detailValues?["fingerprint"] == .text(m.keyId))
            #expect(st.detailValues?["computer"] == .text("127.0.0.1:\(s.channel.localAddress!.port!)"))
            #expect(st.detail?.contains("web client") == true && st.detail?.contains("updateChannelFingerprint") == true)
            #expect(st.channelTrust == ChannelTrustPolicy.systemStatus)
            #expect(s.fetches.withLockedValue { $0 }.isEmpty, "without trust not a single fetch")
            // view the certificate: exactly what the server shows otherwise (key ID and certificate fingerprint)
            let z = try await ChannelTrustPolicy.readFile(a.environment.channel, trust: nil)
            #expect(z.fingerprint == m.keyId)
            #expect(z.certificateSha256 == m.fingerprint)
            #expect(z.selfSigned && !z.systemTrusted && !z.trusted)
            #expect(z.subject?.contains("channel") == true)
        }
    }

    /// Fingerprint from the web client: applies to exactly this channel address, reads the list, the signature stays mandatory;
    /// another host/port (such as archives elsewhere) does not get it.
    @Test func fingerprintAppliesOnlyToTheChannel() async throws {
        try await withTempDirectory { v in
            let (m, s, _) = try await Self.channel(v)
            let (_, foreign, _) = try await Self.channel(v, "foreign")
            defer { Task { await s.stop(); await foreign.stop() } }
            let a = Self.updater(s, v)
            try ChannelTrustPolicy.save(.init(channel: a.environment.channel, fingerprint: m.keyId, setAt: "2026-11-12T06:00:00Z", from: "tok-1"),
                                         folder: a.environment.folder)
            let vt = try #require(a.channelTrust)
            #expect(vt.source == .web && vt.fingerprint == m.keyId)
            let st = await a.check()
            #expect(st.reason == nil && st.detailCode == nil && st.lastChecked != nil)
            #expect(st.channelTrust?.kind == "fingerprint" && st.channelTrust?.source == "web")
            #expect(s.fetches.withLockedValue { $0 } == ["/list.json"])
            // other port, same host: trust does not apply
            await #expect(throws: (any Error).self) { _ = try await Fetch.fetch(foreign.url + "/list.json", trust: vt) }
            #expect(foreign.fetches.withLockedValue { $0 }.isEmpty)
            // other channel address (the person saw a different channel): stored trust does not apply
            #expect(ChannelTrustPolicy.forValue(channel: s.url + "/other.json", fingerprint: "", caFile: "", folder: a.environment.folder) == nil)
            let z = try await ChannelTrustPolicy.readFile(a.environment.channel, trust: vt)
            #expect(z.trusted && !z.systemTrusted)
        }
    }

    /// Default channel (owner 13.11.2026, server session 59): pinned key for exactly the default address, without
    /// configuration; browser and configuration take precedence, PUT stays allowed, after DELETE the default applies again.
    @Test func defaultChannelWithPinnedKey() async throws {
        // since server session 77: default channel on GitHub, without built-in fingerprint (system roots)
        #expect(Configuration().updateChannel == Product.updateChannel)
        #expect(Product.updateChannel.hasPrefix("https://github.com/cinevia-app/") && ChannelTrustPolicy.defaults.isEmpty)
        #expect(ChannelTrustPolicy.forValue(channel: Product.updateChannel, fingerprint: "", caFile: "", folder: "/does/not/exist") == nil)
        // a pinned default applies only to exactly its address
        let f = Base64.encode([UInt8](repeating: 3, count: 32))
        let builtIn = try #require(ChannelTrustPolicy.forValue(channel: "https://gitlab.example:43001/a/releases.json", fingerprint: "", caFile: "",
                                                        folder: "/does/not/exist", defaults: ["https://gitlab.example:43001/a/releases.json": f]))
        #expect(builtIn.source == .preset && builtIn.fingerprint == f && builtIn.computer == "gitlab.example" && builtIn.port == 43001)
        #expect(ChannelTrustPolicy.forValue(channel: "https://gitlab.example:43001/other/releases.json", fingerprint: "", caFile: "", folder: "/does/not/exist",
                                    defaults: ["https://gitlab.example:43001/a/releases.json": f]) == nil)
        try await withTempDirectory { v in
            let (m, s, _) = try await Self.channel(v)
            defer { Task { await s.stop() } }
            let a = Self.updater(s, v) { $0.channelDefaults = [$0.channel: m.keyId] }
            #expect(a.channelTrust?.source == .preset)
            let st = await a.check()
            #expect(st.reason == nil && st.detailCode == nil && st.channelTrust?.source == "default")
            #expect(s.fetches.withLockedValue { $0 } == ["/list.json"])
            // configuration takes precedence
            let k = Self.updater(s, v) { $0.channelDefaults = [$0.channel: m.keyId]; $0.channelFingerprint = m.keyId }
            #expect(k.channelTrust?.source == .configuration)
            // key switched against the default: the same code as otherwise, with the expected value
            let other = Base64.encode([UInt8](repeating: 9, count: 32))
            let w = Self.updater(s, v) { $0.channelDefaults = [$0.channel: other] }
            let sw = await w.check()
            #expect(sw.detailCode == "channel_certificate_switched" && sw.detailValues?["expected"] == .text(other))
            // the browser takes precedence (a person confirms again after the switch), then DELETE: the default again
            try ChannelTrustPolicy.save(.init(channel: w.environment.channel, fingerprint: m.keyId, setAt: "2026-11-13T06:00:00Z", from: "tok-1"),
                                         folder: w.environment.folder)
            #expect(w.channelTrust?.source == .web)
            ChannelTrustPolicy.removeItem(folder: w.environment.folder)
            #expect(w.channelTrust?.source == .preset)
        }
    }

    /// Confirmed key, channel shows a different one: dedicated code with both fingerprints, no fetch.
    @Test func switchedKey() async throws {
        try await withTempDirectory { v in
            let (m, s, _) = try await Self.channel(v)
            defer { Task { await s.stop() } }
            let other = Base64.encode([UInt8](repeating: 7, count: 32))
            let a = Self.updater(s, v) { $0.channelFingerprint = other }
            #expect(a.channelTrust?.source == .configuration)
            let st = await a.check()
            #expect(st.detailCode == "channel_certificate_switched")
            #expect(st.detailValues?["expected"] == .text(other) && st.detailValues?["fingerprint"] == .text(m.keyId))
            #expect(st.detail?.contains("otherwise do nothing") == true)
            #expect(s.fetches.withLockedValue { $0 }.isEmpty)
        }
    }

    /// CA file only for the channel (here a self-signed CA certificate as from `openssl req -x509`): full verification
    /// with names (127.0.0.1 is in the certificate); a leaf without CA:TRUE is not usable as a root; if the file is missing, dedicated code.
    @Test func caFile() async throws {
        try await withTempDirectory { v in
            let (_, s, pem) = try await Self.channel(v, ca: true)
            defer { Task { await s.stop() } }
            let a = Self.updater(s, v) { $0.channelCA = pem }
            let st = await a.check()
            #expect(st.reason == nil && st.channelTrust?.kind == "ca_file" && st.channelTrust?.caFile == pem, "\(st.detail ?? "")")
            let b = Self.updater(s, v + "/b") { $0.channelCA = v + "/missing.pem" }
            let sb = await b.check()
            #expect(sb.detailCode == "channel_ca_file_missing" && sb.reason == .channelUnreachable)
        }
    }

    @Test func configurationChecksFingerprintAndPath() throws {
        var k = Configuration()
        k.updateChannelFingerprint = "too-short"
        #expect(throws: ConfigurationError.self) { try k.check() }
        k.updateChannelFingerprint = Base64.encode([UInt8](repeating: 1, count: 32))
        #expect(throws: Never.self) { try k.check() }
        k.updateChannelCA = "relative.pem"
        #expect(throws: ConfigurationError.self) { try k.check() }
        #expect(ChannelTrustPolicy.validFingerprint("rWURXs4UPBVHOpmDbgeq2XjhJ5cVZSgahO/5OhTSBfQ="))
        #expect(!ChannelTrustPolicy.validFingerprint("43:BE:AF:58"))
    }

    /// Via the API like the web client: view the certificate, confirm the fingerprint (only the one seen), status with
    /// `channel_trust`, remove; only with `manage`.
    @Test func overTheAPI() async throws {
        try await withTempDirectory { tv in
            let (m, s, _) = try await Self.channel(tv)
            defer { Task { await s.stop() } }
            try await HTTPTests.withServer(adjust: { d, v in d.updater = Self.updater(s, v) }) { u in
                let z = try JSON.decode(ChannelCertificate.self, try await HTTPTests.curl(u, "/api/v2/update/channel/certificate").body)
                #expect(z.fingerprint == m.keyId && !z.trusted)
                func put(_ f: String) async throws -> HTTPTests.Response {
                    try await HTTPTests.curl(u, "/api/v2/update/channel/trust", ["-X", "PUT", "-H", "content-type: application/json", "-d", "{\"fingerprint\": \"\(f)\"}"])
                }
                let wrong = try await put(Base64.encode([UInt8](repeating: 9, count: 32)))
                #expect(wrong.status == 409 && String(decoding: wrong.body, as: UTF8.self).contains("channel_fingerprint_mismatch"))
                #expect(try await put("no-fingerprint").status == 400)
                let good = try await put(m.keyId)
                #expect(good.status == 200)
                let st = try JSON.decode(Update.self, good.body)
                #expect(st.reason == nil && st.channelTrust?.kind == "fingerprint" && st.channelTrust?.source == "web")
                let method = try await HTTPTests.curl(u, "/api/v2/update/channel/trust", ["-X", "DELETE"])
                let after = try JSON.decode(Update.self, method.body)
                #expect(method.status == 200 && after.channelTrust?.kind == "system")
            }
        }
    }
}
