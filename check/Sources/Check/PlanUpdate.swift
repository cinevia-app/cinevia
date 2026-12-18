import Foundation
import CineviaProtocol

extension Check {
    /// S65 (server session 32, job 26 item 3): read the self-update without triggering anything. Without
    /// token `401`; with `manage`: `GET /update` with `version` equal to `software.version` from `/server`,
    /// a known `state` and `method`, `channel` empty or an http(s) address; `update_available` in
    /// `/server` and `/health` matches `available`. `POST /update/install` with a version that no channel
    /// offers (`0.0.0-check`) answers `409 no_update`. Never sent:
    /// `POST /update/check` (would query the channel) and an install without `version`.
    func s65() async throws {
        let without = try await client.request("GET", "/update")
        if without.status == 404 { throw Skip(reason: "server does not know GET /update (older than the protocol with self-update)") }
        problem(without, 401, "not_authenticated", "GET /update without token")
        problem(try await client.request("POST", "/update/install", json: Data(#"{"version":"0.0.0-check"}"#.utf8)), 401,
                "not_authenticated", "POST /update/install without token")
        let info = try decode(ServerDetails.self, try await client.request("GET", "/server"), "GET /server")
        guard let t = k.token else { k.hints.append("S65: without token only 401 checked"); return }
        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        guard me.permissions.contains(.manage) else {
            problem(try await client.request("GET", "/update", token: t), 403, "permission_missing", "GET /update without manage")
            k.hints.append("S65: token without manage, only 401/403 checked")
            return
        }
        let r = try await client.request("GET", "/update", token: t)
        guard check(r.status == 200, "GET /update with manage: status \(r.status) instead of 200") else { return }
        json(r, "GET /update")
        let a = try decode(Update.self, r, "GET /update")
        if let sw = info.software {
            check(a.version == sw.version, "GET /update: version \(a.version), /server names \(sw.version)")
        }
        check(a.state.isKnown, "GET /update: state \(a.state.rawValue) unknown")
        check(a.method.isKnown, "GET /update: method \(a.method.rawValue) unknown")
        if let channel = a.channel { check(channel.hasPrefix("https://") || channel.hasPrefix("http://"), "GET /update: channel \(channel) is not an http(s) address") }
        if a.state == .available {
            check(a.available != nil, "GET /update: state available without available")
            check(info.updateAvailable == a.available?.version,
                   "GET /server: update_available \(info.updateAvailable ?? "missing"), /update names \(a.available?.version ?? "-")")
        }
        if let v = info.updateAvailable {
            check(a.available?.version == v, "GET /server: update_available \(v), /update names \(a.available?.version ?? "nothing")")
        }
        let g = try await client.request("GET", "/health")
        if g.status == 200, let x = try? WireProtocol.decoder.decode(Health.self, from: g.data) {
            check(x.updateAvailable == info.updateAvailable,
                   "GET /health: update_available \(x.updateAvailable ?? "missing"), /server names \(info.updateAvailable ?? "missing")")
        }
        let e = try await client.request("POST", "/update/install", json: Data(#"{"version":"0.0.0-check"}"#.utf8), token: t)
        if a.state == .running {
            problem(e, 409, "update_running", "POST /update/install during a run")
        } else {
            problem(e, 409, "no_update", "POST /update/install with a version that is not offered")
        }
        check(e.status != 202, "POST /update/install with 0.0.0-check started a run")
        k.hints.append("S65: \(a.version), state \(a.state.rawValue), method \(a.method.rawValue), channel \(a.channel == nil ? "off" : "on")"
                          + (a.available.map { ", available \($0.version)" } ?? ""))
    }
}
