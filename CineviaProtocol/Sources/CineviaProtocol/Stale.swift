// Old names the protocol keeps accepting for one more version (version rule in openapi.yaml,
// section "Versions"; server session 25, protocol 1.0.0-rc.1).

/// Renames since `1.0.0-draft.1`. A server accepts the old name in requests, outputs it in
/// responses in addition to the new one (`deprecated: true` in openapi.yaml) and sets the header
/// `Deprecation` (RFC 9745) when a request uses an old name. They are dropped with `1.0.0`.
public enum Stale {
    /// Since when the old names are deprecated: 2026-11-10 00:00 UTC (Unix seconds).
    public static let since: Int64 = 1_794_268_800
    /// Value of the `Deprecation` header per RFC 9745 (structured field date).
    public static var header: String { "@\(since)" }
    /// Up to which protocol version the old names are valid (exclusive).
    public static let lapsesWith = "1.0.0"
    /// Fields in JSON bodies (REST and MCP): old -> new.
    public static let fields: [String: String] = ["conversions_per_day": "conversion_per_day"]
    /// Inputs of the MCP list tools: old -> new (`from` as a number, `after` as cursor `next`).
    public static let toolInputs: [String: String] = ["from": "after"]

    /// Old field names that occur in a JSON object (sorted).
    public static func oldFields(in key: some Sequence<String>) -> [String] {
        key.filter { fields[$0] != nil }.sorted()
    }
}
