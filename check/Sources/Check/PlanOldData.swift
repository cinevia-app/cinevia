import CineviaProtocol
import Foundation

extension Check {
    /// S70 (server session 39): a data folder as an older version created it (0.2.0, 0.3.0 before setup), with
    /// today's server. With `--old-snapshot FILE` and without the file, the point records on the old server the same
    /// snapshot as S68 (server ID, key, access, devices, sources, titles, progress, watchlist, settings); queries the
    /// old server does not know (404) and fields it does not return are missing from the snapshot.
    /// If the file exists, it compares on today's server: every query answered, every field returned back then equal,
    /// `setup` `done` (the token has `manage`), the same token is valid, devices still `paired`,
    /// `GET /settings` complete (defaults for fields that did not exist back then). Read-only.
    func s70() async throws {
        guard let file = settings.oldStatus else {
            throw Skip(reason: "without --old-snapshot FILE (record the snapshot on the old server, compare with today's)")
        }
        let t = try token()
        let server = try await client.request("GET", "/server")
        let info = try? JSONSerialization.jsonObject(with: server.data) as? [String: Any]
        let version = (info?["software"] as? [String: Any])?["version"] as? String ?? "?"
        var now: [String: Any] = [:]
        var unknown: [String] = []
        var rawSettings: [String: Any]?
        for q in Self.statusQueries {
            let a = try await client.request("GET", q.path, token: t)
            if a.status == 404 { unknown.append(q.name); continue }
            if a.status == 403 { throw Skip(reason: "token without the permission for \(q.path) (403); S70 needs manage") }
            guard check(a.status == 200, "GET \(q.path): status \(a.status) (\(version))") else { throw Cancel(reason: "snapshot incomplete") }
            guard let raw = try? JSONSerialization.jsonObject(with: a.data) as? [String: Any] else { throw Cancel(reason: "GET \(q.path): not a JSON object") }
            func selection(_ o: [String: Any]) -> [String: Any] { o.filter { q.fields.contains($0.key) } }
            if let e = raw["items"] as? [[String: Any]] { now[q.name] = e.map(selection) } else { now[q.name] = selection(raw) }
            if q.name == "settings" { rawSettings = raw }
        }
        guard FileManager.default.fileExists(atPath: file) else {
            var snapshot = now
            snapshot["_version"] = version
            snapshot["_unknown"] = unknown
            let d = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys, .prettyPrinted])
            try d.write(to: URL(fileURLWithPath: file))
            k.hints.append("S70: snapshot of \(version) recorded in \(file) (\(Self.summary(now)))"
                + (unknown.isEmpty ? "" : "; does not know: \(unknown.joined(separator: ","))"))
            return
        }
        guard let before = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as? [String: Any] else {
            throw Cancel(reason: "\(file) is not a recorded snapshot")
        }
        let old = before["_version"] as? String ?? "?"
        check(unknown.isEmpty, "today's server (\(version)) does not know: \(unknown.joined(separator: ","))")
        if let s = now["server"] as? [String: Any] {
            check(s["setup"] as? String == "done", "setup \(s["setup"] ?? "missing") instead of done: the access from \(old) does not count")
        }
        for q in Self.statusQueries {
            guard let v = before[q.name] else { continue }   // the old server did not know it
            let a = Self.canonicalAfter(v, fieldsFrom: v), b = Self.canonicalAfter(now[q.name] ?? NSNull(), fieldsFrom: v)
            check(a == b, "\(q.name) differs from \(old): before \(a.prefix(300)), now \(b.prefix(300))")
        }
        if let g = now["devices"] as? [[String: Any]], let gv = before["devices"] as? [[String: Any]] {
            let wasPaired = Set(gv.filter { $0["status"] as? String == "paired" }.compactMap { $0["id"] as? String })
            let isPaired = Set(g.filter { $0["status"] as? String == "paired" }.compactMap { $0["id"] as? String })
            check(wasPaired.isSubset(of: isPaired), "pairings lost: \(wasPaired.subtracting(isPaired).sorted())")
        }
        if let raw = rawSettings {
            let missing = CineviaProtocol.ServerSettings.changeable.filter { raw[$0] == nil }
            let e = try? JSONSerialization.data(withJSONObject: raw)
            check(e.flatMap { try? JSONDecoder().decode(CineviaProtocol.ServerSettings.self, from: $0) } != nil,
                   "GET /settings cannot be read as settings")
            if !missing.isEmpty { k.hints.append("S70: settings without a value (off): \(missing.joined(separator: ","))") }
        }
        let vu = before["_unknown"] as? [String] ?? []
        k.hints.append("S70: \(old) -> \(version), compared with \(file) (\(Self.summary(now)))"
            + (vu.isEmpty ? "" : "; new since \(old): \(vu.joined(separator: ","))"))
    }

    /// Only the fields the old snapshot knew: objects limited to its keys, lists limited to the keys of its entries
    /// and sorted (the order of a list is not part of the snapshot).
    public static func canonicalAfter(_ w: Any, fieldsFrom v: Any) -> String {
        if let o = w as? [String: Any], let ov = v as? [String: Any] {
            return canonical(o.filter { ov[$0.key] != nil })
        }
        if let l = w as? [[String: Any]], let lv = v as? [[String: Any]] {
            let fields = Set(lv.flatMap(\.keys))
            return l.map { canonical($0.filter { fields.contains($0.key) }) }.sorted().joined(separator: "\n")
        }
        return canonical(w)
    }
}
