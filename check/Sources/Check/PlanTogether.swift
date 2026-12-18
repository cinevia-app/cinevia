import CineviaProtocol
import Foundation

extension Check {
    /// S66 (server session 33, job 27 item 3), read-only:
    /// - Search written together: a movie from `GET /titles` with at least two words; all words without
    ///   spaces match it as `title`, the first two joined together with the rest as a prefix (`title` or
    ///   `title_start`, with two words `title`). Skipped without a suitable movie.
    /// - Converter without a tool: `GET /jobs/overview` names in `converter` per entry `name`,
    ///   a readable `last` (not older than 15 minutes) and `kinds`; if one has `missing` and empty `kinds` (can do
    ///   nothing at all), `GET /health` is `limited` with `converter_without_tool`, otherwise the reason is absent.
    ///   `missing` with `kinds` (only an optional tool such as tesseract is missing, server session 34) is not a reason.
    ///   Older servers without the field: only the hint.
    func s66() async throws {
        let t = try token()
        // Search without spaces
        let a = try await client.request("GET", "/titles?limit=200", token: t)
        guard check(a.status == 200, "GET /titles: \(a.status)") else { return }
        let all = try decode(SearchResult.self, a, "GET /titles").items
        func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        func ascii(_ w: String) -> Bool { w.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)) } }
        var note: [String] = []
        if let movie = all.first(where: { e in e.kind == .movie && words(e.title).count >= 2 && words(e.title).allSatisfy(ascii) }) {
            let w = words(movie.title).map { $0.lowercased() }
            func search(_ text: String) async throws -> MatchReason? {
                let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
                let r = try await client.request("GET", "/titles?search=\(q)&limit=200", token: t)
                guard check(r.status == 200, "search=\(text): \(r.status)") else { return nil }
                return try decode(SearchResult.self, r, "GET /titles?search").items.first { $0.id == movie.id }?.matchReason
            }
            let whole = w.joined()
            let g1 = try await search(whole)
            check(g1 == .title, "search=\(whole): \(g1?.rawValue ?? "missing") instead of title for \(movie.id) \"\(movie.title)\"")
            let half = w.prefix(2).joined() + (w.count > 2 ? " " + w.dropFirst(2).joined(separator: " ") : "")
            let g2 = try await search(half)
            check(g2 == .title || g2 == .titleStart, "search=\(half): \(g2?.rawValue ?? "missing") instead of title or title_start")
            note.append("\(movie.id) \"\(movie.title)\": \(whole) \(g1?.rawValue ?? "-"), \(half) \(g2?.rawValue ?? "-")")
        } else {
            note.append("no movie with two words of letters and digits among \(all.count) titles")
        }
        // Converters in the overview and in /health
        let u = try await client.request("GET", "/jobs/overview", token: t)
        guard check(u.status == 200, "GET /jobs/overview: \(u.status)") else { return }
        let ue = try decode(JobOverview.self, u, "GET /jobs/overview")
        let g = try decode(Health.self, try await client.request("GET", "/health"), "GET /health")
        let withoutTool = g.reasons?.contains(.converterWithoutTool) == true
        if let list = ue.converter {
            for w in list {
                check(!w.name.isEmpty, "converter: entry without name")
                if let z = try? Date(w.last, strategy: .iso8601) {
                    check(Date().timeIntervalSince(z) < 15 * 60 + 120, "converter \(w.name): last \(w.last) older than 15 minutes")
                } else {
                    check(false, "converter \(w.name): last \(w.last) unreadable")
                }
            }
            let missing = list.contains { !($0.missing ?? []).isEmpty && $0.kinds.isEmpty }
            check(missing == withoutTool, "overview: converter without tool \(missing), /health names converter_without_tool \(withoutTool)")
            note.append("converters: " + list.map { "\($0.name) " + $0.kinds.map(\.rawValue).joined(separator: ",") + (($0.missing ?? []).isEmpty ? "" : " missing " + ($0.missing ?? []).joined(separator: ",")) }.joined(separator: "; "))
        } else {
            check(!withoutTool, "/health names converter_without_tool, the overview no converter")
            note.append("overview without converter (none reported or server older than session 33)")
        }
        note.append("health \(g.status)\(g.reasons.map { " " + $0.map(\.rawValue).joined(separator: ",") } ?? "")")
        k.hints.append("S66: " + note.joined(separator: "; "))
    }
}
