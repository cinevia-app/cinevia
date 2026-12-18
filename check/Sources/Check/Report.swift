import CineviaProtocol
import Foundation

public struct Report: Codable, Sendable {
    public var url: String
    public var level: Tier
    public var beginning: String
    public var durationMs: Int
    public var server: ServerDetails?
    /// Where the token came from (`--token`, pairing or empty).
    public var token: String
    public var findings: [Finding]
    public var hints: [String]

    public var count: [Outcome: Int] {
        Dictionary(grouping: findings, by: \.result).mapValues(\.count)
    }

    /// Passed if no MUST point deviates.
    public var passed: Bool {
        !findings.contains { $0.result == .deviation && $0.point.required == .must }
    }

    public func json() -> Data {
        let e = WireProtocol.encoder
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data()
    }

    static func cell(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    public func markdown() -> String {
        let z = count
        var m = "# Conformance check level \(level.rawValue)\n\n"
        m += "| | |\n|---|---|\n"
        m += "| Server | `\(url)` |\n"
        if let s = server {
            m += "| Name | \(Self.cell(s.name)) (`\(s.serverId)`) |\n"
            m += "| Software | \(Self.cell([s.software?.name, s.software?.version].compactMap { $0 }.joined(separator: " "))) |\n"
            m += "| Protocol | \(s.protocolVersion) (\(s.protocolVersions.joined(separator: ", "))) |\n"
        }
        m += "| Token | \(token.isEmpty ? "none" : token) |\n"
        m += "| Start | \(beginning), \(durationMs) ms |\n"
        m += "| Result | **\(passed ? "passed" : "not passed")**: \(z[.passed] ?? 0) passed, \(z[.deviation] ?? 0) deviations, \(z[.skipped] ?? 0) skipped |\n\n"
        m += "| No. | Point | | Result | Finding |\n|---|---|---|---|---|\n"
        for b in findings {
            let characters = switch b.result { case .passed: "passed"; case .deviation: "**deviation**"; case .skipped: "skipped" }
            m += "| \(b.point.id) | \(Self.cell(b.point.title)) | \(b.point.required.rawValue) | \(characters) | \(Self.cell(b.messages.joined(separator: "; "))) |\n"
        }
        let abw = findings.filter { $0.result != .passed }
        if !abw.isEmpty {
            m += "\n## Details\n"
            for b in abw {
                m += "\n### \(b.point.id) \(b.point.title)\n\nReference: \(b.point.reference)\n\n"
                for x in b.messages { m += "- \(x)\n" }
                if !b.requests.isEmpty {
                    m += "\n```\n"
                    for a in b.requests { m += "\(a.method) \(a.path) -> \(a.status.map(String.init) ?? "no response")\(a.failure.map { " (\($0))" } ?? "") \(a.ms) ms\n" }
                    m += "```\n"
                }
            }
        }
        if !hints.isEmpty {
            m += "\n## Hints\n\n"
            for h in hints { m += "- \(h)\n" }
        }
        return m
    }
}
