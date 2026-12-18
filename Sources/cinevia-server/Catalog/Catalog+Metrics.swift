import CineviaProtocol

/// Numbers for `GET /metrics` (server session 24): titles, files, unavailable titles and
/// jobs per kind and status. Titles come from the title memory, the rest from two queries with an index
/// or over small tables; query plan in `QueryPlanTests`.
struct Metrics: Sendable, Equatable {
    var title = 0
    /// Files in the catalog whose file is present or is only known as a sidecar (`missing`).
    var filesPresent = 0
    var filesMissing = 0
    /// Unavailable titles per reason (`available_reason` of the title list).
    var notAvailable: [String: Int] = [:]
    /// Jobs per kind and status.
    var jobs: [String: [String: Int]] = [:]

    static let reasons = ["disc_image_missing", "being_copied", "source_unreachable"]
}

extension Catalog {
    func metrics(reachable: [String: Bool]) throws -> Metrics {
        try db.withLock {
            var k = Metrics()
            for g in Metrics.reasons { k.notAvailable[g] = 0 }
            let all = try lines()
            k.title = all.count
            for z in all where !z.sources.contains(where: { reachable[$0] == true }) {
                // like `available_reason` in the title list (Catalog+Title.swift)
                k.notAvailable[z.discImageMissing ? "disc_image_missing" : z.beingCopied ? "being_copied" : "source_unreachable", default: 0] += 1
            }
            let d = try db.instruction("SELECT missing IS NOT NULL, count(*) FROM file GROUP BY 1")
            while try d.line() {
                if d.number(0) == 0 { k.filesPresent = Int(d.number(1)) } else { k.filesMissing = Int(d.number(1)) }
            }
            let a = try db.instruction("SELECT kind, status, count(*) FROM job GROUP BY kind, status")
            while try a.line() { k.jobs[a.text(0), default: [:]][a.text(1)] = Int(a.number(2)) }
            return k
        }
    }
}
