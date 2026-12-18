import CineviaProtocol
import Foundation

extension Check {
    /// What S68 compares: per query, the fields that a restore from the backup must preserve. Times that change
    /// with every start (`last_connected`, `connected`, heartbeat) are left out.
    static let statusQueries: [(name: String, path: String, fields: [String])] = [
        ("server", "/server", ["server_id", "name", "key_fingerprint", "setup"]),
        ("me", "/me", ["id", "name", "permissions", "device_id", "profile_id"]),
        ("devices", "/devices", ["id", "name", "kind", "status"]),
        ("sources", "/sources", ["id", "path", "removable"]),
        ("title", "/titles?limit=200", ["id", "title", "year"]),
        ("progress", "/progress", ["title_id", "position", "watched"]),
        ("watchlist", "/lists/watchlist", ["title_id", "list"]),
        ("settings", "/settings", CineviaProtocol.ServerSettings.changeable),
    ]

    /// S68 (server session 38): restore from the backup end to end. With `--snapshot FILE` and without the file, the
    /// point records the snapshot (server ID, key, access, devices, sources, titles, progress, watchlist, settings);
    /// if the file exists, it compares with it after `cinevia-server restore`: everything equal, the same token
    /// still valid (pairings stay), `setup` not `open`, and `GET /settings` names `backup_restored` with a
    /// snapshot not after the restore. Read-only.
    func s68() async throws {
        guard let file = settings.snapshot else { throw Skip(reason: "without --snapshot FILE (record the snapshot, compare after the restore)") }
        let t = try token()
        var now: [String: Any] = [:]
        for q in Self.statusQueries {
            let a = try await client.request("GET", q.path, token: t)
            if a.status == 403 { throw Skip(reason: "token without the permission for \(q.path) (403); S68 needs manage") }
            guard check(a.status == 200, "GET \(q.path): status \(a.status)") else { throw Cancel(reason: "snapshot incomplete") }
            guard let raw = try? JSONSerialization.jsonObject(with: a.data) as? [String: Any] else { throw Cancel(reason: "GET \(q.path): not a JSON object") }
            func selection(_ o: [String: Any]) -> [String: Any] { o.filter { q.fields.contains($0.key) } }
            if let e = raw["items"] as? [[String: Any]] { now[q.name] = e.map(selection) } else { now[q.name] = selection(raw) }
            // Values from configuration.json do not come from the backup (`restore --without-configuration`), but
            // from the file of the new installation, such as `backup_folder` on the new root (server session 59)
            if q.name == "settings", let h = raw["origin"] as? [String: String], var e = now[q.name] as? [String: Any] {
                for (field, origin) in h where origin == "configuration" { e.removeValue(forKey: field) }
                now[q.name] = e
            }
            if q.name == "settings" { k.hints.append("S68: backup_restored \(Self.canonical(raw["backup_restored"] ?? "missing"))") }
            if q.name == "settings", FileManager.default.fileExists(atPath: file) {
                let w = try decode(CineviaProtocol.ServerSettings.self, a, "GET /settings").backupRestored
                if check(w != nil, "GET /settings without backup_restored after the restore"), let w {
                    let snapshot = ISO8601DateFormatter().date(from: w.snapshot), at = ISO8601DateFormatter().date(from: w.at)
                    check(snapshot != nil && at != nil && snapshot! <= at!, "backup_restored: snapshot \(w.snapshot) not before at \(w.at)")
                    check(!w.version.isEmpty, "backup_restored without version")
                }
            }
        }
        if let s = now["server"] as? [String: Any] {
            check(s["setup"] as? String != "open", "setup open: the access did not come back")
        }
        guard FileManager.default.fileExists(atPath: file) else {
            let d = try JSONSerialization.data(withJSONObject: now, options: [.sortedKeys, .prettyPrinted])
            try d.write(to: URL(fileURLWithPath: file))
            k.hints.append("S68: snapshot recorded in \(file) (\(Self.summary(now)))")
            return
        }
        guard let before = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as? [String: Any] else {
            throw Cancel(reason: "\(file) is not a recorded snapshot")
        }
        for q in Self.statusQueries {
            let a = Self.canonical(before[q.name] ?? NSNull()), b = Self.canonical(now[q.name] ?? NSNull())
            check(a == b, "\(q.name) differs from before: before \(a.prefix(300)), now \(b.prefix(300))")
        }
        k.hints.append("S68: compared with \(file) (\(Self.summary(now)))")
    }

    static func canonical(_ w: Any) -> String {
        guard JSONSerialization.isValidJSONObject([w]),
              let d = try? JSONSerialization.data(withJSONObject: [w], options: [.sortedKeys, .withoutEscapingSlashes]) else { return String(describing: w) }
        return String(decoding: d.dropFirst().dropLast(), as: UTF8.self)
    }

    static func summary(_ s: [String: Any]) -> String {
        let id = (s["server"] as? [String: Any])?["server_id"] as? String ?? "?"
        let n = { (name: String) in (s[name] as? [Any])?.count ?? 0 }
        return "\(id), \(n("devices")) devices, \(n("sources")) sources, \(n("title")) titles, \(n("progress")) progress entries, \(n("watchlist")) watchlisted"
    }
}
