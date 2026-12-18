import Foundation
import CineviaProtocol

extension Check {
    /// S75 (server session 44, job 38 item 3): check the backup without manual work, read-only. Once the server has run a
    /// restore dry run, `GET /server` and `GET /health` (without a token) report the same `backup_checked` finding:
    /// `result` known, `snapshot` not after `at`, no paths in the finding; on `error` a `finding_code`, and `/health`
    /// `limited` with `backup_not_restorable`; on `ok` without that reason.
    /// With a token allowed to `GET /settings`, the same finding is there. Does not trigger a backup; skipped when there is
    /// no finding (no dry run yet, older server).
    func s75() async throws {
        let info = try decode(ServerDetails.self, try await client.request("GET", "/server"), "GET /server")
        let gr = try await client.request("GET", "/health")
        guard gr.status == 200 else { throw Skip(reason: "GET /health: status \(gr.status)") }
        let health = try decode(Health.self, gr, "GET /health")
        let notRestorable = health.reasons?.contains(.backupNotRestorable) ?? false
        guard let g = info.backupChecked ?? health.backupChecked else {
            check(!notRestorable, "/health reports backup_not_restorable without backup_checked")
            throw Skip(reason: "no backup dry run yet (backup_checked missing; daily backup off or older server)")
        }
        check(info.backupChecked == health.backupChecked,
               "backup_checked: /server and /health differ (\(info.backupChecked?.result ?? "missing") / \(health.backupChecked?.result ?? "missing"))")
        check([BackupChecked.ok, BackupChecked.failure].contains(g.result), "backup_checked: result \(g.result) unknown")
        let snapshot = ISO8601DateFormatter().date(from: g.snapshot), at = ISO8601DateFormatter().date(from: g.at)
        check(snapshot != nil && at != nil, "backup_checked: snapshot \(g.snapshot) or at \(g.at) is not a time")
        if let snapshot, let at { check(snapshot <= at, "backup_checked: snapshot \(g.snapshot) after at \(g.at)") }
        if let b = g.finding { check(!b.hasPrefix("/") && !b.contains(" /"), "backup_checked: path in the finding (readable without a token): \(b)") }
        if g.result == BackupChecked.failure {
            check(g.findingCode != nil, "backup_checked: error without finding_code")
            check(notRestorable && health.status == "limited",
                   "backup_checked error, /health \(health.status) without backup_not_restorable")
        } else {
            check(!notRestorable, "backup_checked ok, but /health still reports backup_not_restorable")
        }
        var also = ""
        if let t = k.token {
            let e = try await client.request("GET", "/settings", token: t)
            if e.status == 200 {
                let w = try decode(CineviaProtocol.ServerSettings.self, e, "GET /settings").backupChecked
                check(w == g, "GET /settings: backup_checked \(w?.result ?? "missing"), /server reports \(g.result)")
                also = ", same in /settings"
            }
        }
        k.hints.append("S75: \(g.result), snapshot \(g.snapshot), checked \(g.at)\(g.findingCode.map { ", \($0)" } ?? "")\(also)")
    }
}
