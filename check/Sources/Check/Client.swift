import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Security)
import Security
#endif

/// A request as it appears in the report.
public struct Exchange: Codable, Sendable {
    public var method: String
    public var path: String
    public var status: Int?
    public var ms: Int
    public var failure: String?
}

public struct Response: Sendable {
    public var status: Int
    /// Names in lowercase.
    public var header: [String: String]
    public var data: Data

    public func headerLine(_ name: String) -> String? { header[name.lowercased()] }
    public var contentType: String { (headerLine("content-type") ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "" }
    public var text: String { String(decoding: data, as: UTF8.self) }
}

public struct ClientError: Error, CustomStringConvertible {
    public var description: String
}

/// HTTP over URLSession. Records every request and remembers the SPKI fingerprint of the
/// certificate the server presents over TLS.
public final class Client: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public let base: URL
    /// Accept self-signed certificates (for checking; the fingerprint is compared anyway).
    public let insecure: Bool
    /// Expected SPKI fingerprint (Base64). With a pin, only this certificate is accepted.
    public let pin: String?
    private let lock = NSLock()
    private var protocolList: [Exchange] = []
    private var watchedKey: String?
    private var awaited = 0
    /// Fixed instead of the machine's languages (URLSession otherwise sets the system languages): requests without
    /// `language` then get the same text language everywhere, the server's default without the header (GitHub CI en,
    /// developer Mac de: S47/S48 saw English genres). A per-request header takes precedence.
    static let language = "de"
    private lazy var session: URLSession = {
        let k = URLSessionConfiguration.ephemeral
        k.urlCache = nil
        k.requestCachePolicy = .reloadIgnoringLocalCacheData
        k.timeoutIntervalForRequest = 30
        k.httpAdditionalHeaders = ["User-Agent": "proto-check/0.1", "Accept-Language": Self.language]
        return URLSession(configuration: k, delegate: self, delegateQueue: nil)
    }()
    private let streamDelegate = StreamDelegate()
    /// Separate session for event streams (data task with delegate, long timeout).
    private lazy var streamSession: URLSession = {
        let k = URLSessionConfiguration.ephemeral
        k.urlCache = nil
        k.requestCachePolicy = .reloadIgnoringLocalCacheData
        k.timeoutIntervalForRequest = 600
        k.httpAdditionalHeaders = ["User-Agent": "proto-check/0.1", "Accept-Language": Self.language]
        streamDelegate.client = self
        return URLSession(configuration: k, delegate: streamDelegate, delegateQueue: nil)
    }()

    /// `url`: server without prefix (`http://127.0.0.1:8443`) or with `/api/v2`.
    public init(url: URL, insecure: Bool = false, pin: String? = nil) {
        var u = url.absoluteString
        while u.hasSuffix("/") { u.removeLast() }
        if !u.hasSuffix("/api/v2") { u += "/api/v2" }
        self.base = URL(string: u)!
        self.insecure = insecure
        self.pin = pin
        #if canImport(FoundationNetworking)
        // FoundationNetworking (libcurl) does not ask the delegate about the certificate; it accepts
        // self-signed certificates only via this environment variable. The check cannot see the
        // SPKI hash on Linux (S03 skipped), `--pin` works only on macOS.
        if insecure { setenv("URLSessionCertificateAuthorityInfoFile", "INSECURE_SSL_NO_VERIFY", 1) }
        #endif
    }

    /// Whether this platform exposes the server certificate (SPKI for S03 and `--pin`).
    public static var seesCertificate: Bool {
        #if canImport(Security)
        true
        #else
        false
        #endif
    }

    public var recorded: [Exchange] { lock.withLock { protocolList } }
    public var spkiFingerprint: String? { lock.withLock { watchedKey } }
    public var isTLS: Bool { base.scheme == "https" }

    /// Request to `base + path`. `atMost`: read this many bytes of the body, then cancel
    /// (for large files); nil reads everything.
    public func request(_ method: String, _ path: String, header: [String: String] = [:], json: Data? = nil,
                        token: String? = nil, atMost: Int? = nil, retry: Bool = true) async throws -> Response {
        // Rate limit (openapi, conventions): wait out `429 too_many_requests` with `Retry-After` and retry,
        // as a client should; at most three times, up to 10 s each. S55 checks the limit itself and does
        // not retry. Neither does pairing without a token (`/pairing...`): there `429` is part of the flow.
        // With a token, `GET /pairing` is a request like any other (otherwise S64 failed depending on timing with
        // "status 429 instead of 200" when the limit hit exactly this request after S63; server session 57).
        var a = try await requestOnce(method, path, header: header, json: json, token: token, atMost: atMost)
        var attempt = 0
        while retry, a.status == 429, attempt < 3, !(path.hasPrefix("/pairing") && token == nil) {
            let s = min(10, max(1, Int(a.headerLine("retry-after") ?? "") ?? 1))
            lock.withLock { awaited += 1 }
            try? await Task.sleep(for: .seconds(s))
            attempt += 1
            a = try await requestOnce(method, path, header: header, json: json, token: token, atMost: atMost)
        }
        return a
    }

    /// How often the client waited and retried after `429` (report, hint in S55).
    public var awaited429: Int { lock.withLock { awaited } }

    func requestOnce(_ method: String, _ path: String, header: [String: String], json: Data?,
                       token: String?, atMost: Int?) async throws -> Response {
        guard let url = URL(string: base.absoluteString + path) else { throw ClientError(description: "unreadable URL: \(path)") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        for (n, w) in header { r.setValue(w, forHTTPHeaderField: n) }
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            r.httpBody = json
            // a different type in the header wins (S76: text/vtt to /jobs/{id}/result)
            if !header.keys.contains(where: { $0.lowercased() == "content-type" }) { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        }
        let start = Date()
        func remember(_ status: Int?, _ failure: String?) {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            lock.withLock { protocolList.append(Exchange(method: method, path: path, status: status, ms: ms, failure: failure)) }
        }
        do {
            let (data, response): (Data, URLResponse)
            if let atMost {
                (data, response) = try await limited(r, atMost)
            } else {
                (data, response) = try await session.data(for: r)
            }
            guard let h = response as? HTTPURLResponse else { throw ClientError(description: "no HTTP response") }
            var k: [String: String] = [:]
            for (n, w) in h.allHeaderFields { k["\(n)".lowercased()] = "\(w)" }
            remember(h.statusCode, nil)
            return Response(status: h.statusCode, header: k, data: data)
        } catch {
            remember(nil, "\(error.localizedDescription)")
            throw ClientError(description: "\(method) \(path): \(error.localizedDescription)")
        }
    }

    /// Reads the body only up to `atMost` bytes and then cancels (error responses from status 300
    /// up to 64 KiB, for problem details). Via the data task with delegate as for the event stream, not
    /// `URLSession.bytes`: that is missing in FoundationNetworking, and a `200` with the whole file
    /// (S22) would otherwise end up entirely in memory.
    func limited(_ r: URLRequest, _ atMost: Int) async throws -> (Data, URLResponse) {
        let s = EventStream(raw: true)
        let t = streamSession.dataTask(with: r)
        s.task = t
        streamDelegate.register(s, for: t)
        t.resume()
        defer { t.cancel() }
        await s.waitOnHeader(30)
        guard let a = t.response else {
            throw s.failure ?? ClientError(description: "no response within 30 s")
        }
        let status = (a as? HTTPURLResponse)?.statusCode ?? 0
        let limit = status >= 300 ? 65_536 : atMost
        let end = Date().addingTimeInterval(30)
        while limit > 0, s.rawLength < limit, !s.isFinished, Date() < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return (s.rawData.prefix(limit), a)
    }

    /// Opens an event stream; returns as soon as the headers have arrived (at most 10 s).
    /// `header`: e.g. `Last-Event-ID`. The stream stays open until `closeHandle()`.
    public func openFile(_ path: String, token: String?, header: [String: String] = [:]) async throws -> EventStream {
        guard let url = URL(string: base.absoluteString + path) else { throw ClientError(description: "unreadable URL: \(path)") }
        var r = URLRequest(url: url)
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (n, w) in header { r.setValue(w, forHTTPHeaderField: n) }
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let start = Date()
        let s = EventStream()
        let t = streamSession.dataTask(with: r)
        s.task = t
        streamDelegate.register(s, for: t)
        t.resume()
        await s.waitOnHeader(10)
        let status = s.status
        lock.withLock {
            protocolList.append(Exchange(method: "GET", path: path + (header["Last-Event-ID"].map { " (Last-Event-ID \($0))" } ?? ""),
                                            status: status == 0 ? nil : status, ms: Int(Date().timeIntervalSince(start) * 1000),
                                            failure: status == 0 ? "no response within 10 s" : nil))
        }
        return s
    }

    /// Opens an event stream and reads lines until `to` returns true or the time is up.
    /// Result: status, Content-Type and the lines read.
    public func events(_ path: String, token: String?, seconds: Double,
                           to: @escaping @Sendable ([String]) -> Bool) async throws -> (Int, String, [String]) {
        let s = try await openFile(path, token: token)
        defer { s.closeHandle() }
        guard s.status == 200 else { return (s.status, s.contentType, []) }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !to(s.lines), !s.isFinished {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return (s.status, s.contentType, s.lines)
    }

    // MARK: TLS

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        #if canImport(Security)
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let spki = Self.spki(trust)
        lock.withLock { watchedKey = spki }
        if let pin {
            return pin == spki ? completionHandler(.useCredential, URLCredential(trust: trust)) : completionHandler(.cancelAuthenticationChallenge, nil)
        }
        if insecure { return completionHandler(.useCredential, URLCredential(trust: trust)) }
        completionHandler(.performDefaultHandling, nil)
        #else
        completionHandler(.performDefaultHandling, nil)
        #endif
    }

    #if canImport(Security) && canImport(CryptoKit)
    /// SHA-256 of the SubjectPublicKeyInfo of the leaf certificate, Base64 (like `curl --pinnedpubkey`).
    /// Determined for P-256 and P-384 (the server generates P-256); otherwise nil.
    static func spki(_ trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let sheet = chain.first,
              let key = SecCertificateCopyKey(sheet),
              let attribute = SecKeyCopyAttributes(key) as? [String: Any],
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        let type = attribute[kSecAttrKeyType as String] as? String
        let bits = attribute[kSecAttrKeySizeInBits as String] as? Int
        guard type == (kSecAttrKeyTypeECSECPrimeRandom as String) else { return nil }
        let header: [UInt8]
        switch bits {
        case 256: header = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01,
                          0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]
        case 384: header = [0x30, 0x76, 0x30, 0x10, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01,
                          0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x22, 0x03, 0x62, 0x00]
        default: return nil
        }
        return Data(SHA256.hash(data: Data(header) + raw)).base64EncodedString()
    }
    #elseif canImport(Security)
    static func spki(_ trust: SecTrust) -> String? { nil }
    #endif
}

final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func extra(_ z: String, _ to: ([String]) -> Bool) -> Bool {
        lock.withLock {
            lines.append(z)
            return to(lines)
        }
    }
    var all: [String] { lock.withLock { lines } }
}
