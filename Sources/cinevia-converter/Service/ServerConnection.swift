import CineviaProtocol
import Foundation

/// REST calls to the server via curl as an external program: TLS with key pinning
/// (`--pinnedpubkey`, the same value as `key_fingerprint` in `GET /server`),
/// large files as streams, without FoundationNetworking. The token goes to curl via stdin
/// (`-K -`), not into the process list.
struct ServerConnection: Sendable {
    /// e.g. `https://pi.local:48443`, without `/api/v1`.
    var base: String
    var token: String
    /// SHA-256 of the key (Base64). Without it: the system's certificate check.
    var key: String?
    var curl: String
    /// For request bodies and responses.
    var workFolder: String
    /// Retry downloads and range loads on temporary errors (server session 47, pipeline 29991:
    /// the server restarted right during a download, and the job ended as `error` although
    /// reporting alongside kept working). The service sets it with its pause and deadline; without it: one attempt as before.
    var retry: Retry?

    struct Retry: Sendable {
        var pause: Double
        var atMost: Double
        /// Seconds from the first attempt; after that the server reassigns the job anyway.
        var deadline: Double
        var proto: @Sendable (String) -> Void
    }

    /// Repeat `work` as long as the error is temporary (no connection, 5xx, 429) and the deadline allows,
    /// with a growing pause. The same for reporting, uploading and downloading.
    static func retried<T: Sendable>(_ w: Retry, _ was: String, _ work: @Sendable () async throws -> T) async throws -> T {
        let beginning = Date()
        var waitFor = w.pause
        while true {
            do { return try await work() } catch where Service.temporary(error) && Date().timeIntervalSince(beginning) + waitFor < w.deadline {
                w.proto("\(was): \(error); retrying in \(Int(waitFor)) s")
                try await Task.sleep(nanoseconds: UInt64(waitFor * 1e9))
                waitFor = min(waitFor * 2, w.atMost)
            }
        }
    }

    /// Retried with `retry`, otherwise once.
    func retried<T: Sendable>(_ was: String, _ work: @Sendable () async throws -> T) async throws -> T {
        guard let w = retry else { return try await work() }
        return try await Self.retried(w, was, work)
    }

    static let api = "/api/v2"

    struct Response: Sendable {
        var status: Int
        var data: Data

        /// `detail` from Problem Details, otherwise the text.
        var detail: String {
            if let f = try? WireProtocol.decoder.decode(Problem.self, from: data), let d = f.detail { return d }
            return String(decoding: data.prefix(500), as: UTF8.self)
        }
    }

    init(base: String, token: String, key: String? = nil, curl: String, workFolder: String) {
        var b = base
        while b.hasSuffix("/") { b.removeLast() }
        if b.hasSuffix(Self.api) { b.removeLast(Self.api.count) }
        self.base = b
        self.token = token
        self.key = key
        self.curl = curl
        self.workFolder = workFolder
    }

    func url(_ path: String) -> String { base + Self.api + path }

    /// Common arguments; the header line with the token comes via `config` on stdin.
    var baseArguments: [String] {
        var a = ["-sS", "--http1.1", "-K", "-", "--connect-timeout", "15"]
        if let s = key { a += ["-k", "--pinnedpubkey", "sha256//" + s] }
        return a
    }

    var config: Data { Data("header = \"Authorization: Bearer \(token)\"\n".utf8) }

    private func tempFile(_ kind: String) -> String {
        workFolder + "/.\(kind)-\(UUID().uuidString)"
    }

    /// Simple request with a JSON body (or without). `maxTime` in seconds.
    func request(_ method: String, _ path: String, json: Data? = nil, maxTime: Int = 60) async throws -> Response {
        let response = tempFile("response")
        defer { try? FileManager.default.removeItem(atPath: response) }
        var a = baseArguments + ["-X", method, "-o", response, "-w", "%{http_code}", "--max-time", String(maxTime)]
        var body: String?
        if let json {
            let k = tempFile("body")
            try json.write(to: URL(fileURLWithPath: k))
            body = k
            a += ["-H", "content-type: application/json", "--data-binary", "@" + k]
        }
        defer { if let body { try? FileManager.default.removeItem(atPath: body) } }
        a.append(url(path))
        return try await run(a, response: response)
    }

    func json<T: Decodable, K: Encodable>(_ type: T.Type, _ method: String, _ path: String, _ body: K,
                                          maxTime: Int = 60) async throws -> T {
        try await json(type, method, path, data: try WireProtocol.encoder.encode(body), maxTime: maxTime)
    }

    func json<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, data: Data? = nil, maxTime: Int = 60) async throws -> T {
        let a = try await request(method, path, json: data, maxTime: maxTime)
        guard (200..<300).contains(a.status) else { throw ServiceError.server(status: a.status, a.detail) }
        do { return try WireProtocol.decoder.decode(type, from: a.data) } catch {
            throw ServiceError.server(status: a.status, "response unreadable: \(error)")
        }
    }

    /// Upload a file (`PUT`, streamed from disk).
    func upload(_ path: String, file: String, type: String? = nil) async throws -> Response {
        let response = tempFile("response")
        defer { try? FileManager.default.removeItem(atPath: response) }
        let a = baseArguments + ["-T", file, "-H", "Expect:"] + (type.map { ["-H", "Content-Type: " + $0] } ?? [])
            + ["-o", response, "-w", "%{http_code}", url(path)]
        return try await run(a, response: response)
    }

    /// Download a file; a partially downloaded file is resumed (`-C -`).
    func download(_ path: String, after target: String, size: Int64?) async throws {
        try await retried("downloading \(path)") { try await downloadOnce(path, after: target, size: size) }
    }

    /// Without curl's `--retry`: with it the curl of macOS (8.14.1) ends with status 0 even after a 404 or without a
    /// connection, and the job went on without the original. `retried` repeats instead.
    private func downloadOnce(_ path: String, after target: String, size: Int64?) async throws {
        if let g = size, let actual = (try? FileManager.default.attributesOfItem(atPath: target))?[.size] as? Int64, actual == g { return }
        let a = baseArguments + ["-f", "-C", "-", "-o", target, url(path)]
        let e = try await Subprocess(curl, a).run(input: .data(config))
        try Task.checkCancellation()
        guard e.status == 0 else { throw ServiceError.onLoad("downloading \(path)", file: Self.fileFrom(path), e) }
    }

    /// Byte range `from..<to` to `target` (first `.part`, then renamed); if it is already complete, nothing.
    func rangeLoad(_ path: String, from: Int, to: Int, after target: String) async throws {
        try await retried("loading \(path) \(from)-\(to - 1)") { try await rangeLoadOnce(path, from: from, to: to, after: target) }
    }

    private func rangeLoadOnce(_ path: String, from: Int, to: Int, after target: String) async throws {
        if let actual = (try? FileManager.default.attributesOfItem(atPath: target))?[.size] as? Int, actual == to - from { return }
        let part = target + ".part"
        let a = baseArguments + ["-f", "-r", "\(from)-\(to - 1)", "-o", part, url(path)]
        let e = try await Subprocess(curl, a).run(input: .data(config))
        try Task.checkCancellation()
        guard e.status == 0 else { throw ServiceError.onLoad("loading \(path) \(from)-\(to - 1)", file: Self.fileFrom(path), e) }
        let actual = (try? FileManager.default.attributesOfItem(atPath: part))?[.size] as? Int ?? 0
        guard actual == to - from else { throw ServiceError.connection("loading \(path): \(actual) instead of \(to - from) bytes") }
        try? FileManager.default.removeItem(atPath: target)
        try FileManager.default.moveItem(atPath: part, toPath: target)
    }

    /// `dat-<n>` from `/files/dat-<n>/...`.
    static func fileFrom(_ path: String) -> String {
        path.split(separator: "/").first { $0.hasPrefix("dat-") }.map(String.init) ?? path
    }

    /// curl writing `path` to stdout (for ffmpeg `-i pipe:0`); the caller starts it.
    func stream(_ path: String) -> Subprocess {
        Subprocess(curl, baseArguments + ["-f", url(path)])
    }

    private func run(_ arguments: [String], response: String) async throws -> Response {
        let e = try await Subprocess(curl, arguments).run(input: .data(config))
        try Task.checkCancellation()
        guard e.status == 0, let status = Int(String(decoding: e.stdout, as: UTF8.self)), status > 0 else {
            throw ServiceError.connection("curl \(e.status): \(e.errorText)")
        }
        let data = (try? Data(contentsOf: URL(fileURLWithPath: response))) ?? Data()
        return Response(status: status, data: data)
    }
}
