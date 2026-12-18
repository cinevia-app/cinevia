#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

// MARK: - JSON-RPC

/// JSON-RPC 2.0 error. Codes per specification; -32002 is "Resource not found" in MCP.
public struct RPCError: Error, Sendable, Equatable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public static func parse(_ text: String) -> RPCError { .init(code: -32700, message: text) }
    public static func invalidRequest(_ text: String) -> RPCError { .init(code: -32600, message: text) }
    public static func unknownMethod(_ m: String) -> RPCError { .init(code: -32601, message: "Unknown method: \(m)") }
    public static func invalidParameter(_ text: String) -> RPCError { .init(code: -32602, message: text) }
    public static func internalValue(_ text: String) -> RPCError { .init(code: -32603, message: text) }
    /// -32002 up to 2025-11-25; in the modern era the core turns it into -32602.
    public static func resourceMissing(_ uri: String) -> RPCError {
        .init(code: -32002, message: "Resource not found", data: ["uri": .text(uri)])
    }

    // 2026-07-28, range -32020 to -32099 is reserved for the specification.
    public static func headerMismatch(_ text: String) -> RPCError { .init(code: -32020, message: "Header mismatch: \(text)") }
    public static func versionNotSupported(_ requested: String) -> RPCError {
        .init(code: -32022, message: "Unsupported protocol version",
              data: ["supported": .list(MCPServer.protocolVersions.map { .text($0) }), "requested": .text(requested)])
    }

    var json: JSONValue {
        var o: [String: JSONValue] = ["code": .whole(code), "message": .text(message)]
        if let data { o["data"] = data }
        return .object(o)
    }
}

enum RPC {
    static func response(id: JSONValue, result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func failure(id: JSONValue, _ f: RPCError) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": f.json]
    }

    static func notification(_ method: String, _ params: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "method": .text(method), "params": params]
    }
}

// MARK: - Tools

/// Hints to the client (MCP `annotations`). Only hints, no guarantee.
public struct ToolHints: Sendable {
    public var readOnly: Bool
    public var destructive: Bool
    public var idempotent: Bool
    public var openWorld: Bool

    public init(readOnly: Bool = false, destructive: Bool = false, idempotent: Bool = false, openWorld: Bool = false) {
        self.readOnly = readOnly
        self.destructive = destructive
        self.idempotent = idempotent
        self.openWorld = openWorld
    }

    public static let reading = ToolHints(readOnly: true, idempotent: true)
}

/// Image in a tool result (MCP `content` with `type: image`): the bytes, on the wire Base64
/// in `data`, and the media type in `mimeType` (e.g. `image/png`).
public struct ToolImage: Sendable, Equatable {
    public var data: Data
    public var mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }

    /// Image from Base64 (e.g. from an API that returns PNG already encoded); `nil` for invalid Base64.
    public init?(base64: String, mimeType: String) {
        guard let d = Data(base64Encoded: base64) else { return nil }
        self.init(data: d, mimeType: mimeType)
    }

    var json: JSONValue { ["type": "image", "data": .text(data.base64EncodedString()), "mimeType": .text(mimeType)] }
}

/// Result of a tool call.
public struct ToolResult: Sendable {
    /// Structured output (matches `outputSchema`), also delivered as JSON text.
    public var structure: JSONValue?
    /// Short text for humans and models; comes before the images and the JSON. Empty and with images:
    /// no text content, only the images.
    public var text: String
    /// Images after the text (e.g. a screenshot), one `content` item `type: image` each.
    public var images: [ToolImage]
    public var isError: Bool

    public init(structure: JSONValue? = nil, text: String, images: [ToolImage] = [], isError: Bool = false) {
        self.structure = structure
        self.text = text
        self.images = images
        self.isError = isError
    }
}

/// Domain error of a tool. Delivered as a result with `isError: true`, not as a
/// JSON-RPC error, so that the model sees the message and can correct itself.
public struct ToolError: Error, Sendable {
    public var message: String
    public var data: JSONValue?
    public init(_ message: String, data: JSONValue? = nil) {
        self.message = message
        self.data = data
    }
}

/// Report progress: (done, total, message).
public typealias ProgressReporter = @Sendable (Double, Double?, String?) async -> Void

/// What a tool may know about the call.
public struct CallContext: Sendable {
    public var sessionID: String?
    public var clientName: String?
    /// Only set if the client sent a `progressToken` and the transport streams.
    public var progress: ProgressReporter?

    public init(sessionID: String? = nil, clientName: String? = nil, progress: ProgressReporter? = nil) {
        self.sessionID = sessionID
        self.clientName = clientName
        self.progress = progress
    }
}

public struct Tool: Sendable {
    public var name: String
    public var title: String
    public var description: String
    public var inputSchema: JSONValue
    public var outputSchema: JSONValue?
    public var hints: ToolHints
    public var action: @Sendable (JSONValue, CallContext) async throws -> ToolResult

    public init(
        name: String, title: String, description: String,
        input: JSONValue, output: JSONValue? = nil, hints: ToolHints = .init(),
        action: @escaping @Sendable (JSONValue, CallContext) async throws -> ToolResult
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = input
        self.outputSchema = output
        self.hints = hints
        self.action = action
    }

    /// From a shared description (`ToolData.genresList` etc.).
    public init(_ b: ToolData.Description,
                action: @escaping @Sendable (JSONValue, CallContext) async throws -> ToolResult) {
        self.init(name: b.name, title: b.title, description: b.text, input: b.input, output: b.output,
                  hints: ToolHints(readOnly: b.readOnly, idempotent: b.idempotent), action: action)
    }

    var descriptionJSON: JSONValue {
        var o: [String: JSONValue] = [
            "name": .text(name),
            "title": .text(title),
            "description": .text(description),
            "inputSchema": inputSchema,
            "annotations": [
                "title": .text(title),
                "readOnlyHint": .bool(hints.readOnly),
                "destructiveHint": .bool(hints.destructive),
                "idempotentHint": .bool(hints.idempotent),
                "openWorldHint": .bool(hints.openWorld),
            ],
        ]
        if let outputSchema { o["outputSchema"] = outputSchema }
        return .object(o)
    }
}

// MARK: - Resources

public struct Resource: Sendable {
    public var uri: String
    public var name: String
    public var title: String
    public var description: String
    public var mimeType: String

    public init(uri: String, name: String, title: String, description: String, mimeType: String = "application/json") {
        self.uri = uri
        self.name = name
        self.title = title
        self.description = description
        self.mimeType = mimeType
    }

    var json: JSONValue {
        ["uri": .text(uri), "name": .text(name), "title": .text(title), "description": .text(description), "mimeType": .text(mimeType)]
    }
}

public struct ResourcesTemplate: Sendable {
    public var uriTemplate: String
    public var name: String
    public var title: String
    public var description: String
    public var mimeType: String

    public init(uriTemplate: String, name: String, title: String, description: String, mimeType: String = "application/json") {
        self.uriTemplate = uriTemplate
        self.name = name
        self.title = title
        self.description = description
        self.mimeType = mimeType
    }

    var json: JSONValue {
        ["uriTemplate": .text(uriTemplate), "name": .text(name), "title": .text(title), "description": .text(description), "mimeType": .text(mimeType)]
    }
}

public struct ResourcesContent: Sendable {
    public var uri: String
    public var mimeType: String
    public var text: String

    public init(uri: String, mimeType: String = "application/json", text: String) {
        self.uri = uri
        self.mimeType = mimeType
        self.text = text
    }

    var json: JSONValue { ["uri": .text(uri), "mimeType": .text(mimeType), "text": .text(text)] }
}

/// Provides resources. `readInto(uri:)` throws `RPCError.resourceMissing` if the URI does not exist.
public protocol ResourcesSource: Sendable {
    func resources() async -> [Resource]
    func templates() async -> [ResourcesTemplate]
    func readInto(uri: String) async throws -> [ResourcesContent]
}

// MARK: - Prompts

/// Argument of a prompt (MCP `prompts/list`, `arguments[]`).
public struct PromptArgument: Sendable {
    public var name: String
    public var description: String
    public var required: Bool

    public init(name: String, description: String, required: Bool = false) {
        self.name = name
        self.description = description
        self.required = required
    }

    var json: JSONValue { ["name": .text(name), "description": .text(description), "required": .bool(required)] }
}

/// A prompt (template for a conversation that the user picks in the client, e.g. as a slash command).
public struct Prompt: Sendable {
    public var name: String
    public var title: String
    public var description: String
    public var arguments: [PromptArgument]

    public init(name: String, title: String, description: String, arguments: [PromptArgument] = []) {
        self.name = name
        self.title = title
        self.description = description
        self.arguments = arguments
    }

    var json: JSONValue {
        ["name": .text(name), "title": .text(title), "description": .text(description), "arguments": .list(arguments.map(\.json))]
    }
}

/// A message of a prompt; text only (role `user` or `assistant`).
public struct PromptMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var text: String

    public init(_ role: Role, _ text: String) {
        self.role = role
        self.text = text
    }

    var json: JSONValue { ["role": .text(role.rawValue), "content": ["type": "text", "text": .text(text)]] }
}

/// Result of `prompts/get`.
public struct PromptResult: Sendable {
    public var description: String?
    public var messages: [PromptMessage]

    public init(description: String? = nil, messages: [PromptMessage]) {
        self.description = description
        self.messages = messages
    }

    var json: JSONValue {
        var o: [String: JSONValue] = ["messages": .list(messages.map(\.json))]
        if let description { o["description"] = .text(description) }
        return .object(o)
    }
}

/// Provides prompts. `fetch` throws `RPCError.invalidParameter` if the prompt does not exist or a required argument
/// is missing (specification: -32602).
public protocol PromptSource: Sendable {
    func prompts() async -> [Prompt]
    func fetch(name: String, arguments: [String: String]) async throws -> PromptResult
}
