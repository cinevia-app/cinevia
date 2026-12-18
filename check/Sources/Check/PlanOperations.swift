import CineviaProtocol
import Foundation   // JSONSerialization (not in FoundationEssentials, Linux)

extension Check {
    /// S60 (server session 24): `GET /health` without a token with exactly status, version, runtime and
    /// `catalog_ready` (no catalog data); `GET /metrics` without a token 401, with the check token 403
    /// (without permission `measure`) or 200 in the Prometheus text format. Read-only.
    func s60() async throws {
        let g = try await client.request("GET", "/health")
        if g.status == 404 { throw Skip(reason: "server does not know /health (404)") }
        guard check(g.status == 200, "GET /health without token: status \(g.status) instead of 200") else { return }
        json(g, "GET /health")
        let x = try decode(Health.self, g, "GET /health")
        check(x.status == "ok" || (x.status == "limited" && !(x.reasons ?? []).isEmpty),
               "GET /health: status \(x.status) instead of ok (or limited with reasons)")
        if let gr = x.reasons, !gr.isEmpty { k.hints.append("S60: limited: \(gr.map(\.rawValue).joined(separator: ", "))") }
        check(x.runtimeSeconds >= 0, "GET /health: runtime_seconds negative")
        let fields = Set(((try? JSONSerialization.jsonObject(with: g.data)) as? [String: Any])?.keys.map { $0 } ?? [])
        // plus the fields described in later sessions: update_available (32), backup_checked (44, without paths and numbers)
        let allowed: Set<String> = ["status", "version", "runtime_seconds", "catalog_ready", "setup", "reasons",
                                    "update_available", "backup_checked"]
        check(fields.isSubset(of: allowed), "GET /health without token names more than status, version and runtime: \(fields.subtracting(allowed).sorted().joined(separator: ", "))")
        if let s = try? WireProtocol.decoder.decode(ServerDetails.self, from: try await client.request("GET", "/server").data).software?.version {
            check(s == x.version, "GET /health: version \(x.version), /server names \(s)")
        }

        let without = try await client.request("GET", "/metrics")
        if without.status == 404 {
            k.hints.append("S60: \(x.version), \(x.runtimeSeconds) s, catalog \(x.catalogReady ? "ready" : "not yet scanned"); /metrics missing (404)")
            return
        }
        problem(without, 401, "not_authenticated", "GET /metrics without token")
        let m = try await client.request("GET", "/metrics", token: try token())
        var snapshot = "check token without measure (403)"
        if m.status == 200 {
            check(m.contentType == "text/plain", "GET /metrics: Content-Type \(m.headerLine("content-type") ?? "missing") instead of text/plain")
            var values: [String: String] = [:], wrong: [String] = []
            for line in m.text.split(separator: "\n") where !line.hasPrefix("#") {
                guard let space = line.lastIndex(of: " "), Double(line[line.index(after: space)...]) != nil,
                      line.first.map({ $0.isLetter || $0 == "_" }) == true else { wrong.append(String(line.prefix(80))); continue }
                values[String(line[..<space])] = String(line[line.index(after: space)...])
            }
            check(wrong.isEmpty, "GET /metrics: \(wrong.count) lines not in the text format (\(wrong.prefix(2).joined(separator: " | ")))")
            check(values.keys.contains { $0.hasPrefix("cinevia_info{") }, "GET /metrics: cinevia_info missing")
            snapshot = "\(values.count) values, titles \(values["cinevia_catalog_title"] ?? "-"), streams \(values["cinevia_streams_running"] ?? "-"), RSS \(values["cinevia_memory_rss_bytes"].flatMap { Double($0) }.map { "\(Int($0 / 1_000_000)) MB" } ?? "-")"
        } else {
            problem(m, 403, "permission_missing", "GET /metrics with the check token (without measure)")
        }
        k.hints.append("S60: \(x.version), \(x.runtimeSeconds) s, catalog \(x.catalogReady ? "ready" : "not yet scanned"); /metrics: \(snapshot)")
    }
}
