// Ported from the Cinevia app (engine module, Bluray/BlurayDisc.swift, as of 2026-11-08), without
// Foundation and without the demuxer (that stays in the app). Same public shape; `FileProvider`
// returns `[UInt8]` instead of `Data` here and a `RangeReader` instead of `ByteSource`.

/// Access to a directory structure (BDMV), such as the files of a disc image.
/// Paths are relative to the root and use "/" ("BDMV/PLAYLIST/00800.mpls").
public protocol FileProvider: Sendable {
    func source(_ path: String) throws -> any RangeReader
    /// File names in a folder
    func list(_ directory: String) async throws -> [String]
    /// Whole (small) file; nil if it does not exist. Other errors (read, network) are thrown.
    func contents(of path: String) async throws -> [UInt8]?
    var description: String { get }
}

public enum FileProviderError: Error, CustomStringConvertible, Sendable {
    case notFound(String)
    case tooLarge(String, Int)
    public var description: String {
        switch self {
        case let .notFound(p): "File missing: \(p)"
        case let .tooLarge(p, n): "File too large to read in full: \(p) (\(n) bytes)"
        }
    }
}

public extension FileProvider {
    /// Upper limit for contents(of:): MPLS/CLPI/index.bdmv are small, a CLPI is rarely over 1 MB.
    static var contentsLimit: Int { 32 << 20 }

    func readAll(_ path: String) async throws -> [UInt8] {
        guard let d = try await contents(of: path) else { throw FileProviderError.notFound(path) }
        return d
    }
}

/// BDMV structure: read playlists, determine the main playlist, open clips.
public struct BlurayDisc: Sendable {
    public let provider: any FileProvider
    /// Path to the BDMV folder relative to the provider root ("BDMV" or "")
    public let bdmv: String
    public let playlists: [BlurayPlaylist]

    public static func open(_ provider: any FileProvider) async throws -> BlurayDisc {
        var bdmv: String?
        for candidate in ["BDMV", ""] {
            let path = candidate.isEmpty ? "index.bdmv" : "\(candidate)/index.bdmv"
            if try await provider.contents(of: path) != nil { bdmv = candidate; break }
        }
        guard let bdmv else { throw BlurayError.noBDMV }
        let dir = bdmv.isEmpty ? "PLAYLIST" : "\(bdmv)/PLAYLIST"
        let names = try await provider.list(dir).filter { $0.lowercased().hasSuffix(".mpls") }
        // Load concurrently: discs have up to several hundred playlists, each one a round trip over HTTP
        let lists = try await withThrowingTaskGroup(of: BlurayPlaylist?.self) { group in
            var running = 0
            var out: [BlurayPlaylist] = []
            for name in names {
                if running >= 8, let r = try await group.next() { running -= 1; if let r { out.append(r) } }
                group.addTask {
                    // A broken or missing playlist is no reason to reject the disc
                    guard let data = try await provider.contents(of: "\(dir)/\(name)") else { return nil }
                    return try? BlurayPlaylist.parse(data, name: name)
                }
                running += 1
            }
            for try await r in group { if let r { out.append(r) } }
            return out.sorted { $0.name < $1.name }
        }
        return BlurayDisc(provider: provider, bdmv: bdmv, playlists: lists)
    }

    func path(_ sub: String) -> String { bdmv.isEmpty ? sub : "\(bdmv)/\(sub)" }

    /// Main feature, in levels (docs/spike-2-udf.md, main playlist):
    /// 1. Loops last: playlists whose running time is more than 10 % repetition
    ///    (obfuscation playlists from Lionsgate, Fox, HBO chain a short clip hundreds of times).
    /// 2. Next, collections ("play all": 3 or more PlayItems, each also its own playlist, not
    ///    seamlessly connected), playlists that fully start with another one and append more than one
    ///    minute but less than a quarter at the end (feature with appended bonus), and chopped-up
    ///    playlists: 100 or more PlayItems, not seamless, on average under one minute per PlayItem. That is
    ///    obfuscation without repetition (many different short clips, together longer than the
    ///    feature); a feature made of reels connects seamlessly and has reels lasting minutes (server session 56).
    /// 3. Among the rest that have at least 60 % of the longest unique running time, the ones with the
    ///    most audio and subtitle tracks (bonus versions such as an Extraction Mode have fewer).
    /// 4. Then longest unique running time (in seconds), more chapters, fewer PlayItems, name.
    public var mainPlaylist: BlurayPlaylist? { Self.mainPlaylist(playlists) }

    public static func mainPlaylist(_ playlists: [BlurayPlaylist]) -> BlurayPlaylist? {
        let all = playlists.filter { !$0.items.isEmpty && $0.uniqueDuration > 0 }
        guard !all.isEmpty else { return playlists.first { !$0.items.isEmpty } }
        let single = Set(all.filter { $0.items.count == 1 }.map { Segment($0.items[0]) })
        func level(_ p: BlurayPlaylist) -> Int {
            if (p.duration - p.uniqueDuration) * 10 > p.duration { return 2 }
            // Film reels connect seamlessly (connection_condition 5 or 6), bonus pieces do not
            let seamless = p.items.dropFirst().contains { [5, 6].contains($0.connectionCondition) }
            if p.items.count >= 3 && !seamless && p.items.allSatisfy({ single.contains(Segment($0)) }) { return 1 }
            if p.items.count >= 100 && !seamless && p.uniqueDuration < Nanoseconds(p.items.count) * 60_000_000_000 { return 1 }
            let parts = p.items.map(Segment.init)
            for q in all where q.items.count < p.items.count && q.name != p.name {
                let start = q.items.map(Segment.init)
                let more = p.duration - q.duration
                if Array(parts.prefix(start.count)) == start && more > 60_000_000_000 && more * 4 < p.duration { return 1 }
            }
            return 0
        }
        let levels = all.map { ($0, level($0)) }
        let best = levels.map(\.1).min()!
        let candidates = levels.filter { $0.1 == best }.map(\.0)
        let longest = candidates.map(\.uniqueDuration).max()!
        let lang = candidates.filter { $0.uniqueDuration * 10 >= longest * 6 }
        let tracks = lang.map(\.trackCount).max()!
        return lang.filter { $0.trackCount == tracks }.max { a, b in
            let ua = a.uniqueDuration / 1_000_000_000, ub = b.uniqueDuration / 1_000_000_000
            if ua != ub { return ua < ub }
            if a.chapters.count != b.chapters.count { return a.chapters.count < b.chapters.count }
            if a.items.count != b.items.count { return a.items.count > b.items.count }
            return a.name > b.name
        }
    }

    /// A PlayItem as a piece of a clip, for comparing across playlists.
    private struct Segment: Hashable {
        let clip: String, from: Int, to: Int
        init(_ i: BlurayPlayItem) { clip = i.clip; from = i.inTime; to = i.outTime }
    }

    public func clipInfo(_ clip: String) async throws -> BlurayClipInfo? {
        guard let data = try await provider.contents(of: path("CLIPINF/\(clip).clpi")) else { return nil }
        return try BlurayClipInfo.parse(data)
    }

    public func streamSource(_ clip: String) throws -> any RangeReader {
        try provider.source(path("STREAM/\(clip).m2ts"))
    }
}
