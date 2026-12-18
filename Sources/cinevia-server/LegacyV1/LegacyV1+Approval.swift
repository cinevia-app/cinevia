import CineviaProtocol
import Foundation

/// Approval list of servers before 2.0 (`freigaben.json`): German JSON keys and the signed text
/// `filmhort-freigabe 1`. Servers 1.x read only this list, so a release publishes it next to `approvals.json`
/// (`update list --legacy-v1`); a 2.0 server still reads it and accepts its signatures (same key).
extension LegacyV1 {
    /// File name of the list on the release.
    static let approvalFile = "freigaben.json"   // wire-compat for app build 18, remove after 2.0.0
    /// First line of the signed text.
    static let approvalMessagePrefix = "\(productId)-freigabe 1"   // wire-compat for app build 18, remove after 2.0.0

    /// Keys of the old list -> current keys.
    static let approvalKeys: [String: String] = [
        "freigaben": "approvals",   // wire-compat for app build 18, remove after 2.0.0
        "datum": "date",   // wire-compat for app build 18, remove after 2.0.0
        "hinweis": "hint",   // wire-compat for app build 18, remove after 2.0.0
        "plattform": "platform",   // wire-compat for app build 18, remove after 2.0.0
        "groesse": "size",   // wire-compat for app build 18, remove after 2.0.0
        "signatur": "signature",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// An old list (`freigaben` at the top) with current keys; any other list unchanged.
    static func approvalList(_ data: [UInt8]) -> [UInt8] {
        guard let v = try? JSONValue.readInto(Data(data)), case .object(let o) = v, o["approvals"] == nil, o[approvalKeys.first { $0.value == "approvals" }!.key] != nil,
              let t = try? renameKeys(v, approvalKeys).jsonText(pretty: false) else { return data }
        return Array(t.utf8)
    }

    /// The list as servers before 2.0 read it.
    static func approvalListJSON(_ list: ApprovalList.Listing) throws -> String {
        let back = Dictionary(uniqueKeysWithValues: approvalKeys.map { ($0.value, $0.key) })
        let v = try JSONValue.readInto(JSONEncoder().encode(list))
        let k = JSONEncoder()
        k.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try k.encode(renameKeys(v, back)), as: UTF8.self)
    }

    private static func renameKeys(_ v: JSONValue, _ map: [String: String]) -> JSONValue {
        switch v {
        case .object(let o): return .object(Dictionary(uniqueKeysWithValues: o.map { (map[$0.key] ?? $0.key, renameKeys($0.value, map)) }))
        case .list(let l): return .list(l.map { renameKeys($0, map) })
        default: return v
        }
    }
}
