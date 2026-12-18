/// Entry in the audit log (`GET /audit`, permission `manage`): who changed access or matches, and
/// when. The server keeps the latest entries in `<data>/audit.jsonl` (ring buffer).
public struct AuditItem: Codable, Sendable, Equatable {
    public var time: Timestamp
    /// e.g. `pairing`, `pairing_code_wrong`, `pairing_locked`, `token_created`, `token_renewed`,
    /// `token_revoked`, `device_removed`, `identity`, `duplicates`, `export`, `cleanup`,
    /// `job_retried`, `file_moved` (from `server`)
    public var kind: String
    /// Token ID of the caller, or `address:<ip>` without a token
    public var from: String
    /// Affected object (token, device, title ID), if there is one
    public var target: String?
    public var text: String

    public init(time: Timestamp, kind: String, from: String, target: String? = nil, text: String) {
        self.time = time
        self.kind = kind
        self.from = from
        self.target = target
        self.text = text
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case time, kind, from, target, text }
}
