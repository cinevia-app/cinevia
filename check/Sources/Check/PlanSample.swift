import CineviaProtocol
import Foundation

/// Sample for S15, S17, S45 and S47 (server session 72, job 66 item 4 of list 72).
///
/// Up to run 64 these points took the first 100 titles of `GET /titles` ("old sample"). On the Pi, after archiving,
/// only new disc images were there: no offer for the wide profile, no genres, no Blu-ray with H.264 and AC-3
/// (run 64: S15/S17 deviating, S45/S47 skipped), although the catalog has all of that.
///
/// New: read all pages (pages of 200, at most 10), then first one title of each kind (title with genres, episode
/// of a series, movie without DVD conversion, extra), then the rest spread evenly over the whole catalog (every
/// n-th), at most 100 in total. With up to 100 titles it is all of them, only the kinds come first. The selection
/// depends only on the order of `GET /titles`, not on chance: two runs against the same catalog take the same titles.
extension Check {
    public static let sampleSize = 100
    static let samplePage = 200
    static let samplePagesAtMost = 10

    /// Indices of the titles the sample takes: first `precedence` (in this order, without duplicates), then
    /// spread evenly over `0..<count`, at most `size` in total.
    public static func sampleIndices(count: Int, precedence: [Int], size: Int = sampleSize) -> [Int] {
        guard count > 0, size > 0 else { return [] }
        var selected: [Int] = []
        var seen = Set<Int>()
        for i in precedence where (0..<count).contains(i) && !seen.contains(i) && selected.count < size {
            selected.append(i); seen.insert(i)
        }
        let rest = size - selected.count
        if count <= size {
            for i in 0..<count where !seen.contains(i) { selected.append(i) }
        } else if rest > 0 {
            // every n-th, starting with the first title; duplicates with the precedence are replaced by the next free one
            for j in 0..<rest {
                var i = j * count / rest
                while seen.contains(i), i + 1 < count { i += 1 }
                if !seen.contains(i) { selected.append(i); seen.insert(i) }
            }
        }
        return selected
    }

    /// Indices of the precedence titles: genres, episode, movie without DVD conversion, extra (the first of each in the catalog).
    public static func samplePrecedence(_ title: [TitleSummary]) -> [(kind: String, index: Int)] {
        var v: [(String, Int)] = []
        if let i = title.firstIndex(where: { !($0.genres ?? []).isEmpty }) { v.append(("genres", i)) }
        if let i = title.firstIndex(where: { $0.kind == .episode || $0.series != nil }) { v.append(("episode", i)) }
        if let i = title.firstIndex(where: { $0.kind == .movie && $0.conversion == nil && $0.available }) { v.append(("movie", i)) }
        if let i = title.firstIndex(where: { $0.kind == .extra }) { v.append(("extra", i)) }
        return v
    }

    /// The sample (read once per run).
    func sample() async throws -> [TitleSummary] {
        if let s = k.sample { return s }
        let t = try token()
        var all: [TitleSummary] = []
        var after: String?
        var pages = 0
        for _ in 0..<Self.samplePagesAtMost {
            let path = "/titles?limit=\(Self.samplePage)" + (after.map { "&after=\($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0)" } ?? "")
            let a = try await client.request("GET", path, token: t)
            if a.status == 404 { throw Cancel(reason: "GET /titles missing (404)") }
            guard a.status == 200 else { throw Cancel(reason: "GET /titles (sample, page \(pages + 1)): status \(a.status)") }
            let e = try decode(SearchResult.self, a, "GET /titles (sample)")
            all += e.items
            pages += 1
            guard let w = e.next else { after = nil; break }
            after = w
        }
        let precedence = Self.samplePrecedence(all)
        let s = Self.sampleIndices(count: all.count, precedence: precedence.map(\.index)).map { all[$0] }
        k.sample = s
        let kinds = precedence.map { "\($0.kind) \(all[$0.index].id)" }.joined(separator: ", ")
        k.hints.append("Sample (S15/S17/S45/S47): \(s.count) of \(all.count) titles from \(pages) page(s)"
            + (after != nil ? " (stopped after that)" : "") + "; first \(kinds.isEmpty ? "no kind" : kinds), then every n-th.")
        return s
    }
}
