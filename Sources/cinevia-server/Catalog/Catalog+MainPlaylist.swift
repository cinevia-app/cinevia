/// Choose the main playlist of a Blu-ray anew (docs/spike-2-udf.md, main playlist). Until 9 Nov 2026 the
/// core took the longest playlist; obfuscation playlists (a short clip a hundred times) and bonus collections were
/// then longer than the film. Variants and sidecars carry this choice on as `playlist`.
extension Catalog {
    static let mainPlaylistStatus = "2"

    /// Once: have disc images with exactly one Blu-ray variant read again (without lock, from `init`).
    /// The switch itself is done by `followUp` on the next read.
    func mainPlaylistNewChoose() throws {
        guard try db.texts("SELECT value FROM meta WHERE key = ?", "main_playlist").first != Self.mainPlaylistStatus else { return }
        try db.transaction {
            try db.run("""
                UPDATE file SET tech_status = NULL
                WHERE (lower(path) LIKE '%.iso' OR lower(path) LIKE '%.img')
                  AND id IN (SELECT place FROM variant GROUP BY place HAVING count(*) = 1 AND max(lower(playlist)) LIKE '%.mpls')
                """)
            let n = db.changedLines
            let m = try db.instruction("INSERT OR REPLACE INTO meta VALUES ('main_playlist', ?)")
            m.bindTo(1, Self.mainPlaylistStatus)
            try m.done()
            if n > 0 { logger.info("Main playlist: \(n) Blu-ray disc images will be re-evaluated on the next read") }
        }
    }

    /// The new main playlist if `playlist` was chosen by the old rule (the longest on the
    /// disc, to the second) and the new rule takes another; otherwise nil. A playlist that
    /// someone chose differently (sidecar by hand, series episode) is almost never the longest.
    static func oldMainChoice(_ playlist: String, _ disc: TechnicalReader.DiscHint?) -> String? {
        guard let disc, let main = disc.main, main != playlist,
              let now = disc.pieces.first(where: { $0.name == playlist }) else { return nil }
        let longest = disc.pieces.map { Int(saturating: $0.duration) }.max() ?? 0
        return Int(saturating: now.duration) == longest ? main : nil
    }
}
