#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

public struct ServerInfo: Sendable {
    public var name: String
    public var title: String
    public var version: String
    public init(name: String, title: String, version: String) {
        self.name = name
        self.title = title
        self.version = version
    }
}

/// An MCP session (one `Mcp-Session-Id`). Holds the open SSE streams for messages
/// from the server to the client (GET stream) and the resource subscriptions.
public final class AppSession: @unchecked Sendable {
    public let id: String
    private let lock = LockBox()
    private var _protocolVersion: String?
    private var _clientName: String?
    private var _initialized = false
    private var _subscriptions: Set<String> = []
    private var _streams: [UUID: AsyncStream<Data>.Continuation] = [:]
    private var _eventNumber = 0
    private var _last = Date()

    init(id: String) { self.id = id }

    public var protocolVersion: String? { lock.withLock { _protocolVersion } }
    public var clientName: String? { lock.withLock { _clientName } }
    public var initialized: Bool { lock.withLock { _initialized } }
    public var subscriptions: Set<String> { lock.withLock { _subscriptions } }
    public var openStreams: Int { lock.withLock { _streams.count } }
    var last: Date { lock.withLock { _last } }

    func touched() { lock.withLock { _last = Date() } }
    func setStart(version: String, client: String?) {
        lock.withLock {
            _protocolVersion = version
            _clientName = client
        }
    }
    func setInitialized() { lock.withLock { _initialized = true } }
    func subscribe(_ uri: String) { _ = lock.withLock { _subscriptions.insert(uri) } }
    func announce(_ uri: String) { _ = lock.withLock { _subscriptions.remove(uri) } }

    /// Next event ID for SSE (strictly increasing per session).
    func nextEventID() -> Int {
        lock.withLock {
            _eventNumber += 1
            return _eventNumber
        }
    }

    func openStream() -> (UUID, AsyncStream<Data>) {
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let key = UUID()
        lock.withLock { _streams[key] = continuation }
        return (key, stream)
    }

    func closeStream(_ key: UUID) {
        let f = lock.withLock { _streams.removeValue(forKey: key) }
        f?.finish()
    }

    func closeEverything() {
        let all = lock.withLock {
            let a = Array(_streams.values)
            _streams.removeAll()
            return a
        }
        all.forEach { $0.finish() }
    }

    /// Sends a JSON-RPC message over all open GET streams. Without a stream it is lost
    /// (permitted: notifications have no delivery guarantee).
    @discardableResult
    public func sendMessage(_ message: JSONValue) -> Bool {
        let frame = SSE.frame(id: nextEventID(), data: message)
        let targets = lock.withLock { Array(_streams.values) }
        for z in targets { z.yield(frame) }
        return !targets.isEmpty
    }
}

enum SSE {
    static func frame(id: Int?, data: JSONValue) -> Data {
        var s = ""
        if let id { s += "id: \(id)\n" }
        s += "event: message\n"
        s += "data: \(data.jsonText())\n\n"
        return Data(s.utf8)
    }

    static func comment(_ text: String) -> Data { Data(": \(text)\n\n".utf8) }
}

/// Protocol era of a request (specification 2026-07-28, "Versioning and Compatibility").
public enum Era: Sendable, Equatable {
    /// `initialize` handshake and `Mcp-Session-Id` (2025-03-26 to 2025-11-25).
    case legacy
    /// Stateless: version, capabilities and client per request in `_meta` (from 2026-07-28 on).
    case modern
}

/// What the server knows about the origin of a request.
public struct RequestContext: Sendable {
    public var era: Era
    public var session: AppSession?
    public var clientName: String?

    public init(era: Era, session: AppSession? = nil, clientName: String? = nil) {
        self.era = era
        self.session = session
        self.clientName = clientName
    }

    public static let legacyWithoutSession = RequestContext(era: .legacy)
}

/// Keys in `_meta` (2026-07-28).
public enum Meta {
    public static let protocolVersion = "io.modelcontextprotocol/protocolVersion"
    public static let clientInfo = "io.modelcontextprotocol/clientInfo"
    public static let clientCapabilities = "io.modelcontextprotocol/clientCapabilities"
    public static let logLevel = "io.modelcontextprotocol/logLevel"
    public static let serverInfo = "io.modelcontextprotocol/serverInfo"
    public static let subscription = "io.modelcontextprotocol/subscriptionId"
}

/// An open `subscriptions/listen` stream (2026-07-28).
final class Listener: @unchecked Sendable {
    let id: JSONValue
    let uris: Set<String>
    let continuation: AsyncStream<Data>.Continuation
    init(id: JSONValue, uris: Set<String>, continuation: AsyncStream<Data>.Continuation) {
        self.id = id
        self.uris = uris
        self.continuation = continuation
    }
}

final class ListenerList: @unchecked Sendable {
    private let lock = LockBox()
    private var items: [UUID: Listener] = [:]

    func addTo(_ z: Listener) -> UUID {
        let s = UUID()
        lock.withLock { items[s] = z }
        return s
    }

    func removeItem(_ s: UUID) {
        let z = lock.withLock { items.removeValue(forKey: s) }
        z?.continuation.finish()
    }

    func all() -> [Listener] { lock.withLock { Array(items.values) } }
    var count: Int { lock.withLock { items.count } }
}

/// Protocol core: processes JSON-RPC messages per MCP, independent of the transport.
/// Dual era: stateless per 2026-07-28 and with a session per 2025-11-25 and earlier.
public final class MCPServer: Sendable {
    /// Modern (stateless) versions.
    public static let modernVersions = ["2026-07-28"]
    /// Versions with the `initialize` handshake, newest first.
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    /// All supported versions, newest first.
    public static let protocolVersions = modernVersions + legacyVersions

    /// Methods of the modern era that this server supports.
    static let modernMethods: Set<String> = [
        "server/discover", "tools/list", "tools/call", "resources/list", "resources/templates/list",
        "resources/read", "subscriptions/listen", "prompts/list", "prompts/get",
    ]

    /// Cache hints per method (2026-07-28 "Caching"): tools and templates are the same for everyone,
    /// resource contents depend on the catalog and change (notification via subscriptions/listen).
    static let cacheHints: [String: (ttlMs: Int, scope: String)] = [
        "server/discover": (3_600_000, "public"),
        "tools/list": (300_000, "public"),
        "resources/templates/list": (300_000, "public"),
        "resources/list": (30_000, "private"),
        "resources/read": (0, "private"),
        "prompts/list": (300_000, "public"),
    ]

    public let info: ServerInfo
    public let instructions: String?
    public let tools: [Tool]
    public let resources: (any ResourcesSource)?
    public let prompts: (any PromptSource)?
    /// Hidden tool names: callable, never listed (old names kept for compatibility).
    public let aliases: [String: ToolAlias]
    let sessions = SessionMemory()
    let listener = ListenerList()
    let proto: @Sendable (String) -> Void

    public init(
        info: ServerInfo, instructions: String? = nil, tools: [Tool],
        resources: (any ResourcesSource)? = nil, prompts: (any PromptSource)? = nil,
        aliases: [String: ToolAlias] = [:],
        proto: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.aliases = aliases
        self.info = info
        self.instructions = instructions
        self.tools = tools
        self.resources = resources
        self.prompts = prompts
        self.proto = proto
    }

    var serverInfoJSON: JSONValue { ["name": .text(info.name), "title": .text(info.title), "version": .text(info.version)] }

    /// Reports a change to all subscribers of `uri`: sessions (GET stream) and `subscriptions/listen`.
    public func resourceChanged(_ uri: String) {
        for s in sessions.all() where s.subscriptions.contains(uri) {
            s.sendMessage(RPC.notification("notifications/resources/updated", ["uri": .text(uri)]))
        }
        for z in listener.all() where z.uris.contains(uri) {
            let n = RPC.notification("notifications/resources/updated", ["_meta": .object([Meta.subscription: z.id]), "uri": .text(uri)])
            z.continuation.yield(SSE.frame(id: nil, data: n))
        }
    }

    /// Ends all `subscriptions/listen` streams in order (e.g. on shutdown): first the
    /// response to the listen request, then the end of the stream (2026-07-28 "Graceful Closure").
    public func stopListener() {
        for z in listener.all() {
            let end = RPC.response(id: z.id, result: [
                "resultType": "complete",
                "_meta": .object([Meta.subscription: z.id, Meta.serverInfo: serverInfoJSON]),
            ])
            z.continuation.yield(SSE.frame(id: nil, data: end))
            z.continuation.finish()
        }
    }

    /// Sends a log message to all sessions (notifications/message, legacy only:
    /// in 2026-07-28 log messages exist only per request with `logLevel`).
    public func report(_ text: String, level: String = "info") {
        for s in sessions.all() {
            s.sendMessage(RPC.notification("notifications/message", ["level": .text(level), "logger": "library", "data": .text(text)]))
        }
    }

    /// Processes a single request (`method` + `id`). Returns the finished JSON-RPC response.
    public func processRequest(_ n: JSONValue, session: AppSession?, sendMessage: (@Sendable (JSONValue) async -> Void)? = nil) async -> JSONValue {
        await processRequest(n, context: RequestContext(era: .legacy, session: session, clientName: session?.clientName), sendMessage: sendMessage)
    }

    public func processRequest(_ n: JSONValue, context: RequestContext, sendMessage: (@Sendable (JSONValue) async -> Void)? = nil) async -> JSONValue {
        let id = n["id"] ?? .null
        guard let method = n["method"]?.text else {
            return RPC.failure(id: id, .invalidRequest("method missing"))
        }
        let params = n["params"] ?? .object([:])
        context.session?.touched()
        do {
            var result = try await call(method, params, context: context, sendMessage: sendMessage)
            if context.era == .modern { result = modernize(result, method: method) }
            return RPC.response(id: id, result: result)
        } catch let f as RPCError {
            return RPC.failure(id: id, f)
        } catch {
            return RPC.failure(id: id, .internalValue(String(describing: error)))
        }
    }

    /// 2026-07-28: `resultType`, server identification in `_meta`, cache hints.
    func modernize(_ e: JSONValue, method: String) -> JSONValue {
        guard case .object(var o) = e else { return e }
        o["resultType"] = "complete"
        var meta = o["_meta"]?.object ?? [:]
        meta[Meta.serverInfo] = serverInfoJSON
        o["_meta"] = .object(meta)
        if let c = Self.cacheHints[method] {
            o["ttlMs"] = .whole(c.ttlMs)
            o["cacheScope"] = .text(c.scope)
        }
        return .object(o)
    }

    /// Processes a notification (without `id`).
    public func processNotification(_ n: JSONValue, session: AppSession?) {
        let method = n["method"]?.text ?? ""
        switch method {
        case "notifications/initialized": session?.setInitialized()
        case "notifications/cancelled": proto("cancelled: \(n["params"]?["requestId"]?.jsonText() ?? "?")")
        default: break
        }
    }

    /// Capabilities for `initialize` (legacy) and `server/discover` (modern).
    func capabilities(_ era: Era) -> JSONValue {
        var f: [String: JSONValue] = ["tools": ["listChanged": false]]
        if era == .legacy { f["logging"] = .object([:]) }
        if resources != nil { f["resources"] = ["subscribe": true, "listChanged": false] }
        if prompts != nil { f["prompts"] = ["listChanged": false] }
        return .object(f)
    }

    // MARK: Methods

    private func call(_ method: String, _ p: JSONValue, context: RequestContext, sendMessage: (@Sendable (JSONValue) async -> Void)?) async throws -> JSONValue {
        let modern = context.era == .modern
        if modern && !Self.modernMethods.contains(method) { throw RPCError.unknownMethod(method) }
        switch method {
        case "initialize" where !modern: return initialize(p, session: context.session)
        case "server/discover":
            var e: [String: JSONValue] = [
                "supportedVersions": .list(Self.protocolVersions.map { .text($0) }),
                "capabilities": capabilities(.modern),
            ]
            if let instructions { e["instructions"] = .text(instructions) }
            return .object(e)
        case "ping": return .object([:])
        case "tools/list": return ["tools": .list(tools.map(\.descriptionJSON))]
        case "tools/call": return try await callTool(p, context: context, sendMessage: sendMessage)
        case "resources/list":
            let list = await resources?.resources() ?? []
            return ["resources": .list(list.map(\.json))]
        case "resources/templates/list":
            let list = await resources?.templates() ?? []
            return ["resourceTemplates": .list(list.map(\.json))]
        case "resources/read":
            guard let uri = p["uri"]?.text else { throw RPCError.invalidParameter("uri missing") }
            do {
                guard let resources else { throw RPCError.resourceMissing(uri) }
                let contents = try await resources.readInto(uri: uri)
                return ["contents": .list(contents.map(\.json))]
            } catch var f as RPCError where f.code == -32002 && modern {
                // 2026-07-28: unknown resource is -32602 (previously -32002).
                f.code = -32602
                throw f
            }
        case "resources/subscribe" where !modern, "resources/unsubscribe" where !modern:
            guard let uri = p["uri"]?.text else { throw RPCError.invalidParameter("uri missing") }
            guard let session = context.session else { throw RPCError.invalidRequest("Subscriptions need a session") }
            if method == "resources/subscribe" { session.subscribe(uri) } else { session.announce(uri) }
            return .object([:])
        case "prompts/list":
            let list = await prompts?.prompts() ?? []
            return ["prompts": .list(list.map(\.json))]
        case "prompts/get":
            guard let name = p["name"]?.text else { throw RPCError.invalidParameter("name missing") }
            guard let prompts else { throw RPCError.invalidParameter("Unknown prompt: \(name)") }
            var arguments: [String: String] = [:]
            for (k, v) in p["arguments"]?.object ?? [:] {
                guard let t = v.text else { throw RPCError.invalidParameter("Argument \(k) must be text") }
                arguments[k] = t
            }
            if let template = await prompts.prompts().first(where: { $0.name == name }) {
                let missing = template.arguments.filter { $0.required && (arguments[$0.name] ?? "").isEmpty }.map(\.name)
                if !missing.isEmpty { throw RPCError.invalidParameter("Required argument missing: \(missing.joined(separator: ", "))") }
            } else {
                throw RPCError.invalidParameter("Unknown prompt: \(name)")
            }
            proto("prompts/get \(name)")
            return try await prompts.fetch(name: name, arguments: arguments).json
        case "logging/setLevel" where !modern:
            return .object([:])
        default:
            throw RPCError.unknownMethod(method)
        }
    }

    private func initialize(_ p: JSONValue, session: AppSession?) -> JSONValue {
        let requested = p["protocolVersion"]?.text ?? ""
        // If the server supports the requested version, it answers with it, otherwise with its newest legacy version.
        let version = Self.legacyVersions.contains(requested) ? requested : Self.legacyVersions[0]
        let client = p["clientInfo"]?["name"]?.text
        session?.setStart(version: version, client: client)
        proto("initialize: client \(client ?? "?") wants \(requested), gets \(version)")
        var e: [String: JSONValue] = [
            "protocolVersion": .text(version),
            "capabilities": capabilities(.legacy),
            "serverInfo": serverInfoJSON,
        ]
        if let instructions { e["instructions"] = .text(instructions) }
        return .object(e)
    }

    private func callTool(_ p: JSONValue, context: RequestContext, sendMessage: (@Sendable (JSONValue) async -> Void)?) async throws -> JSONValue {
        guard let name = p["name"]?.text else { throw RPCError.invalidParameter("name missing") }
        let alias = aliases[name]
        guard let w = tools.first(where: { $0.name == (alias?.tool ?? name) }) else {
            throw RPCError.invalidParameter("Unknown tool: \(name)")
        }
        let arguments = alias.map { $0.arguments(p["arguments"] ?? .object([:])) } ?? p["arguments"] ?? .object([:])
        let violations = SchemaChecker.check(arguments, against: w.inputSchema)
        if !violations.isEmpty {
            proto("tools/call \(name): invalid input: \(violations.joined(separator: "; "))")
            return resultJSON(.init(text: "Invalid input: " + violations.joined(separator: "; "), isError: true))
        }

        var context = CallContext(sessionID: context.session?.id, clientName: context.clientName)
        if let token = p["_meta"]?["progressToken"], let sendMessage {
            context.progress = { handled, total, message in
                var q: [String: JSONValue] = ["progressToken": token, "progress": .number(handled)]
                if let total { q["total"] = .number(total) }
                if let message { q["message"] = .text(message) }
                await sendMessage(RPC.notification("notifications/progress", .object(q)))
            }
        }
        do {
            var e = try await w.action(arguments, context)
            if let alias, let st = e.structure { e.structure = alias.result(st) }
            proto("tools/call \(name)\(e.isError ? " -> error: " + e.text : " -> ok")")
            return resultJSON(e)
        } catch let f as ToolError {
            proto("tools/call \(name) -> error: \(f.message)")
            return resultJSON(.init(structure: nil, text: f.message, isError: true))
        }
    }

    private func resultJSON(_ e: ToolResult) -> JSONValue {
        var content: [JSONValue] = e.text.isEmpty && !e.images.isEmpty ? [] : [["type": "text", "text": .text(e.text)]]
        content += e.images.map(\.json)
        var o: [String: JSONValue] = ["isError": .bool(e.isError)]
        if let s = e.structure {
            // Backward compatible: structured output also as JSON text.
            content.append(["type": "text", "text": .text(s.jsonText(pretty: true))])
            o["structuredContent"] = s
        }
        o["content"] = .list(content)
        return .object(o)
    }
}

/// Sessions by ID.
final class SessionMemory: @unchecked Sendable {
    private let lock = LockBox()
    private var sessions: [String: AppSession] = [:]

    func new() -> AppSession {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        let id = hex(bytes)
        let s = AppSession(id: id)
        lock.withLock { sessions[id] = s }
        return s
    }

    func find(_ id: String) -> AppSession? { lock.withLock { sessions[id] } }

    func removeItem(_ id: String) -> AppSession? { lock.withLock { sessions.removeValue(forKey: id) } }

    func all() -> [AppSession] { lock.withLock { Array(sessions.values) } }

    /// Removes sessions without activity and without an open stream.
    func cleanOn(olderAs seconds: TimeInterval) {
        let limit = Date().addingTimeInterval(-seconds)
        let old = lock.withLock { sessions.values.filter { $0.last < limit && $0.openStreams == 0 } }
        for s in old { _ = removeItem(s.id) }
    }
}

/// A hidden second name of a tool, with its own argument and result names.
public struct ToolAlias: Sendable {
    public var tool: String
    public var arguments: @Sendable (JSONValue) -> JSONValue
    public var result: @Sendable (JSONValue) -> JSONValue
    public init(tool: String, arguments: @escaping @Sendable (JSONValue) -> JSONValue,
                result: @escaping @Sendable (JSONValue) -> JSONValue) {
        self.tool = tool; self.arguments = arguments; self.result = result
    }
}
