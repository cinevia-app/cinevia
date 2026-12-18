import CineviaProtocol
import Foundation

/// S50: permission matrix (protocol/permissions.md). Sends only requests that must be rejected:
/// without a token to every protected operation (401) and with `--token` to every operation whose permission
/// the token lacks (403). The check does not send what would go through, so that it changes nothing. Operations
/// the reference server does not implement, and paths whose permission depends on the object (own device),
/// are left out.
extension Check {
    func s50() async throws {
        let t = try token()
        let me = try await client.request("GET", "/me", token: t)
        guard check(me.status == 200, "GET /me: status \(me.status)") else { return }
        let o = (try? JSONSerialization.jsonObject(with: me.data)) as? [String: Any]
        let permissions = Set(((o?["permissions"] as? [String]) ?? []).map(Permission.init(rawValue:)))
        var without = 0, withoutPermission = 0
        var notImplemented: [String] = []
        /// 404 `path_unknown`: the server does not implement the operation (does not count as a deviation).
        func unknown(_ a: Response) -> Bool {
            a.status == 404 && (try? WireProtocol.decoder.decode(Problem.self, from: a.data))?.detailCode == "path_unknown"
        }
        for z in PermissionMatrix.lines {
            if case .notImplemented = z.registration { continue }
            let path = z.example()
            let body = ["PUT", "POST", "PATCH"].contains(z.method) ? Data("{}".utf8) : nil
            if z.expected(nil) == .status(401) {
                let a = try await client.request(z.method, path, json: body, atMost: 4096)
                if unknown(a) { notImplemented.append("\(z.method) \(z.path)"); continue }
                check(a.status == 401, "\(z.method) \(path) without token: \(a.status) instead of 401")
                without += 1
            }
            let missing: Permission? = switch z.registration {
            case let .permission(r): permissions.contains(r) ? nil : r
            case let .ownOrManage(r?): permissions.contains(r) ? nil : r
            default: nil
            }
            if let missing {
                let a = try await client.request(z.method, path, json: body, token: t, atMost: 4096)
                if unknown(a) { notImplemented.append("\(z.method) \(z.path)"); continue }
                check(a.status == 403, "\(z.method) \(path) without permission \(missing.rawValue): \(a.status) instead of 403")
                withoutPermission += 1
            }
        }
        k.hints.append("S50: \(without) operations without token, \(withoutPermission) without the required permission (token with \(permissions.map(\.rawValue).sorted().joined(separator: ",")))"
                          + (notImplemented.isEmpty ? "" : "; not implemented (404 path_unknown): \(notImplemented.joined(separator: ", "))"))
    }
}
