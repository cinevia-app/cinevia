/// Problem Details per RFC 9457 (`application/problem+json`, schema `Problem`).
///
/// Clients decide by `code`. Fields the description does not know end up in `further`
/// and are written again when encoding (`additionalProperties: true`).
public struct Problem: Codable, Sendable, Equatable, Error {
    public struct FieldError: Codable, Sendable, Equatable {
        public var field: String
        public var message: String
        public var messageCode: String?
        public var messageValues: [String: JSONValue]?

        public init(field: String, message: String, messageCode: String? = nil, messageValues: [String: JSONValue]? = nil) {
            self.field = field
            self.message = message
            self.messageCode = messageCode
            self.messageValues = messageValues
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case field, message, messageCode = "message_code", messageValues = "message_values" }
    }

    /// `about:blank` as long as there are no error pages.
    public var type: String
    /// With `about:blank` the HTTP status text (`Not Found`).
    public var title: String
    public var status: Int
    public var code: ErrorCode
    /// Human-readable message.
    public var detail: String?
    /// Message code for `detail` (finer than `code`) and its values (Message.swift). Without a finer
    /// message, `detail_code` equals `code`.
    public var detailCode: String?
    public var detailValues: [String: JSONValue]?
    public var instance: String?
    public var fields: [FieldError]?
    public var jobId: String?
    /// On conflicts, the current valid state.
    public var current: JSONValue?
    public var further: [String: JSONValue]

    public init(status: Int, code: ErrorCode, detail: String? = nil, title: String? = nil, type: String = "about:blank",
                instance: String? = nil, fields: [FieldError]? = nil, jobId: String? = nil, current: JSONValue? = nil,
                further: [String: JSONValue] = [:], detailCode: String? = nil, detailValues: [String: JSONValue]? = nil) {
        self.detailCode = detailCode
        self.detailValues = detailValues
        self.type = type
        self.title = title ?? Self.statustext(status)
        self.status = status
        self.code = code
        self.detail = detail
        self.instance = instance
        self.fields = fields
        self.jobId = jobId
        self.current = current
        self.further = further
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case type = "type", title = "title", status, code, detail, detailCode = "detail_code", detailValues = "detail_values"
        case instance = "instance", fields
        case jobId = "job_id", current
    }

    struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        title = try c.decode(String.self, forKey: .title)
        status = try c.decode(Int.self, forKey: .status)
        code = try c.decode(ErrorCode.self, forKey: .code)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        detailCode = try c.decodeIfPresent(String.self, forKey: .detailCode)
        detailValues = try c.decodeIfPresent([String: JSONValue].self, forKey: .detailValues)
        instance = try c.decodeIfPresent(String.self, forKey: .instance)
        fields = try c.decodeIfPresent([FieldError].self, forKey: .fields)
        jobId = try c.decodeIfPresent(String.self, forKey: .jobId)
        current = try c.decodeIfPresent(JSONValue.self, forKey: .current)
        let known = Set(CodingKeys.allCases.map(\.stringValue))
        let rest = try decoder.container(keyedBy: AnyKey.self)
        var further: [String: JSONValue] = [:]
        for k in rest.allKeys where !known.contains(k.stringValue) {
            further[k.stringValue] = try rest.decode(JSONValue.self, forKey: k)
        }
        self.further = further
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(title, forKey: .title)
        try c.encode(status, forKey: .status)
        try c.encode(code, forKey: .code)
        try c.encodeIfPresent(detail, forKey: .detail)
        try c.encodeIfPresent(detailCode, forKey: .detailCode)
        try c.encodeIfPresent(detailValues, forKey: .detailValues)
        try c.encodeIfPresent(instance, forKey: .instance)
        try c.encodeIfPresent(fields, forKey: .fields)
        try c.encodeIfPresent(jobId, forKey: .jobId)
        try c.encodeIfPresent(current, forKey: .current)
        var rest = encoder.container(keyedBy: AnyKey.self)
        for (k, v) in further { try rest.encode(v, forKey: AnyKey(stringValue: k)) }
    }

    /// HTTP status text per RFC 9110 for the codes the protocol uses.
    public static func statustext(_ status: Int) -> String {
        switch status {
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 409: "Conflict"
        case 410: "Gone"
        case 412: "Precondition Failed"
        case 415: "Unsupported Media Type"
        case 416: "Range Not Satisfiable"
        case 428: "Precondition Required"
        case 429: "Too Many Requests"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }
}
