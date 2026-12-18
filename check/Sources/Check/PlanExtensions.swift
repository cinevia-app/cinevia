import CineviaProtocol
import Foundation

extension Check {
    /// For each name in `extensions`, requests the server must then know. Read-only: `GET`, otherwise a method the
    /// route does not have (then `405`, never an effect). Unknown IDs are intentional: `404` with a message other
    /// than `path_unknown` shows that the route exists. `angle` and `match_reason` are fields (S41, S63).
    static let extensionSamples: [String: [(method: String, path: String)]] = [
        "findings": [("GET", "/sources/qu-s69-nonexistent/findings")],
        "update": [("GET", "/update"), ("GET", "/update/check"), ("GET", "/update/install")],
        "sources_runtime": [("PUT", "/sources"), ("PUT", "/sources/qu-s69-nonexistent")],
        "setup": [("GET", "/setup"), ("GET", "/setup/drives")],
        "health": [("GET", "/health")],
        "metrics": [("GET", "/metrics")],
        "pairing_waiting": [("GET", "/pairing")],
        // Events and fields (S74); the route itself belongs to `update`
        "restart_announcement": [("GET", "/update/install")],
    ]

    /// S69 (server session 38): what `extensions` lists exists; an unknown route reports `404` with `detail_code`
    /// `path_unknown` (clients recognize older servers by that, app session engine 23). Read-only.
    func s69() async throws {
        let s = try await client.request("GET", "/server")
        let info = try decode(ServerDetails.self, s, "GET /server")
        let names = info.extensions.map(\.rawValue)
        let t = k.token
        var checked: [String] = []
        for name in names.sorted() {
            guard let samples = Self.extensionSamples[name] else { continue }
            for p in samples {
                let a = try await client.request(p.method, p.path, token: t)
                check(!(a.status == 404 && Self.detailCode(a) == "path_unknown"),
                       "extensions lists \(name), but \(p.method) \(p.path) returns 404 path_unknown")
            }
            checked.append(name)
        }
        let u = try await client.request("GET", "/s69-nonexistent", token: t)
        check(u.status == 404, "unknown route: status \(u.status) instead of 404")
        check(Self.detailCode(u) == "path_unknown", "unknown route: detail_code \(Self.detailCode(u) ?? "missing") instead of path_unknown")
        let without = Extension.since020.map(\.rawValue).filter { !names.contains($0) }
        k.hints.append("S69: extensions \(names.joined(separator: ",")); checked \(checked.joined(separator: ","))"
            + (without.isEmpty ? "" : "; not listed (version rule, 404 possible): \(without.joined(separator: ","))"))
    }

    static func detailCode(_ a: Response) -> String? {
        (try? JSONSerialization.jsonObject(with: a.data) as? [String: Any])?["detail_code"] as? String
    }
}
