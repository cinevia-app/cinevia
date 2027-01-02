import Foundation
import Testing
@testable import cinevia_server

/// Every SQL query of the catalog with `WHERE` run through `EXPLAIN QUERY PLAN` against an empty catalog:
/// queries that look for only one or a few rows must not read a whole table (load test,
/// offen.md 56). The queries come from the source code (`instruction("...")`, `texts("...")`).
@Suite("Query plans: indexes", .timeLimit(.minutes(2)))
struct QueryPlanTests {
    static var sourceCode: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/cinevia-server")
    }

    /// SQL texts without interpolation, with WHERE.
    static func queries() throws -> [(file: String, sql: String)] {
        let base = sourceCode.path
        let files = try #require(FileManager.default.enumerator(atPath: base)).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        var r: [(String, String)] = []
        // single-line texts and """ blocks that start with SELECT, UPDATE or DELETE
        let pattern = try NSRegularExpression(pattern: #"\"\"\"\s*\n((?:.|\n)*?)\"\"\"|\"((?:SELECT|UPDATE|DELETE)(?:[^"\\\n]|\\.)*)\""#)
        for d in files.sorted() {
            let text = try String(contentsOfFile: base + "/" + d, encoding: .utf8)
            for m in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let range = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                guard let b = Range(range, in: text) else { continue }
                let sql = text[b].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                let large = sql.uppercased()
                guard large.hasPrefix("SELECT") || large.hasPrefix("UPDATE") || large.hasPrefix("DELETE"),
                      large.contains(" WHERE "), !sql.contains("\\(") else { continue }
                r.append((d, sql))
            }
        }
        return r
    }

    /// Reading the whole table is intended here (the query covers all rows or the table is small).
    static let allowed: [String] = [
        "SELECT id, identity FROM title WHERE kind = 'movie'",
        "FROM job WHERE",
        // Start: finish open scans (once, there are only a few hundred jobs)
        "UPDATE job SET status = 'error'",
        // Overview: sources of the open jobs (there are only a few hundred jobs)
        "FROM job a JOIN variant f ON f.id = a.variant",
        "FROM lookup WHERE poster IS NOT NULL",
        "NOT IN (SELECT",
        "pragma_table_info",
        "FROM meta WHERE",
        "FROM device WHERE",
        "FROM token WHERE hash",
        // Profiles: a handful of rows
        "FROM profile WHERE",
        "sqlite_master",
        // all originals or all metadata/posters: reads (almost) everything anyway
        "FROM variant WHERE role = 'original' ORDER BY id",
        // Export: all derivatives (reads all variants anyway)
        "FROM variant WHERE role <> ? ORDER BY id",
        // Follow-up of vanished IDs (one-off, command line): all original variants
        "FROM variant f JOIN file d ON d.id = f.place WHERE f.role = ? ORDER BY f.id",
        // Follow-up of the duplicate repair (once per catalog, at start): variants on missing files of the repair
        "FROM variant f JOIN file d ON d.id = f.place WHERE d.missing IS NOT NULL AND d.changed = ?",
        "FROM metadata WHERE data <> '{}'",
        "FROM series_lookup WHERE poster IS NOT NULL",
        "FROM series_lookup WHERE backdrop IS NOT NULL",
        // Ingest without changes (server session 42): compares the whole inventory with the findings once per run,
        // so that a run that changes nothing writes nothing (previously one UPDATE per file)
        "double_from IS NULL AND EXISTS (SELECT 1 FROM variant f WHERE f.place = file.id) FROM file",
        // Ingest: all files with an outdated state, or all locations
        "WHERE coalesce(tech_status, '')",
        "lower(path) LIKE",
        "lower(playlist) LIKE",
        "DELETE FROM file WHERE watched <> ?",
        // Duplicates once per ingest (OR over two partial indexes; the inner query uses file_node)
        "WHERE d.node IN (SELECT node FROM file",
        // Follow up the matching: all titles with exactly one variant
        "WHERE (SELECT count(*) FROM variant x WHERE x.title = t.id) = 1",
        // Subtitles at night (server session 59): image tracks are only in the tech JSON, so look through all variants
        // once; only in the night window, with a converter, at most every 5 minutes (about 1,500 variants on the Pi)
        "(f.tech LIKE '%\"pgs\"%' OR f.tech LIKE '%\"vobsub\"%')",
        // Stills and logos (server session 73): the title list and the planner read all backdrops or logos once,
        // the planner all variants (only in the night window, at most every 5 minutes, like the subtitles)
        "FROM lookup WHERE backdrop IS NOT NULL",
        "FROM logo WHERE address IS NOT NULL",
        // Approval of stills (brief 68): the title list and /stills read the small stills table in full
        "FROM backdrop_image WHERE approval =",
        "FROM variant f JOIN file d ON d.id = f.place WHERE d.missing IS NULL AND d.double_from IS NULL",
        // Performance check: what the library's films need, read once at the start of a check
        "SELECT tech FROM variant WHERE role <> 'companion_audio'",
        "FROM file WHERE missing IS NULL AND double_from IS NULL",
        // At most 1000 rows
        "FROM performance_report WHERE",
    ]

    @Test func noFullTableScans() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/k.sqlite")
            let queries = try Self.queries()
            #expect(queries.count > 30, "only \(queries.count) queries found")
            var discoveries: [String] = []
            for (file, sql) in queries where !Self.allowed.contains(where: { sql.contains($0) }) {
                let plan: [String]
                do {
                    plan = try k.db.withLock { () throws -> [String] in
                        let s = try k.db.instruction("EXPLAIN QUERY PLAN " + sql)
                        var z: [String] = []
                        while try s.line() { z.append(s.text(3)) }
                        return z
                    }
                } catch { continue }   // table from another database (access, lookup)
                for z in plan where z.hasPrefix("SCAN ") && !z.contains("USING") {
                    discoveries.append("\(file): \(z) <- \(sql)")
                }
            }
            #expect(discoveries.isEmpty, "Full table scans:\n\(discoveries.joined(separator: "\n"))")
        }
    }
}
