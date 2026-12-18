import Foundation
import CineviaMCP
import CineviaProtocol

extension LegacyV1 {
    /// MCP resource URIs of servers before 2.0.0, mapped to the current ones.
    static let resources: [String: String] = [
        "mediathek://katalog": "cinevia://catalog",   // wire-compat for app build 18, remove after 2.0.0
        "mediathek://pruefliste": "cinevia://review_list",   // wire-compat for app build 18, remove after 2.0.0
        "mediathek://quellen": "cinevia://sources",   // wire-compat for app build 18, remove after 2.0.0
        "mediathek://auftraege": "cinevia://jobs",   // wire-compat for app build 18, remove after 2.0.0
    ]
    static let titleResourcePrefix = "mediathek://titel/"   // wire-compat for app build 18, remove after 2.0.0
    static let helpPrefix = "cinevia://hilfe/"   // wire-compat for app build 18, remove after 2.0.0
    static let helpTopics: [String: String] = [
        "koppeln": "pairing",   // wire-compat for app build 18, remove after 2.0.0
        "quellen": "sources",   // wire-compat for app build 18, remove after 2.0.0
        "begleitton": "companion_audio",   // wire-compat for app build 18, remove after 2.0.0
        "sicherung": "backup",   // wire-compat for app build 18, remove after 2.0.0
        "aktualisierung": "update",   // wire-compat for app build 18, remove after 2.0.0
        "datenschutz": "privacy",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// The current URI for an old one; nil for a current or unknown URI.
    static func resourceURI(_ uri: String) -> String? {
        if let r = resources[uri] { return r }
        if uri.hasPrefix(titleResourcePrefix) { return "cinevia://titles/" + uri.dropFirst(titleResourcePrefix.count) }
        guard uri.hasPrefix(helpPrefix) else { return nil }
        let rest = uri.dropFirst(helpPrefix.count).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let topic = helpTopics[String(rest[0])] ?? String(rest[0])
        let query = rest.count > 1 ? "?" + rest[1].split(separator: "&", omittingEmptySubsequences: false).map { $0.hasPrefix("sprache=") ? "language=" + $0.dropFirst(8) : String($0) }.joined(separator: "&") : ""   // wire-compat for app build 18, remove after 2.0.0
        return Help.prefix + topic + query
    }

    /// Content read under an old URI: the old URI, JSON in v1 names.
    static func resourceContent(_ c: ResourcesContent, uri: String) -> ResourcesContent {
        var r = c
        r.uri = uri
        if c.mimeType == "application/json", let v = try? JSONValue.readInto(Data(c.text.utf8)) {
            r.text = response(v).jsonText(pretty: true)
        }
        return r
    }
}
