import Foundation
import CineviaProtocol

extension Check {
    /// S64 (server session 31, job 25 item 2): first start and setup, as far as they can be checked on a
    /// running server without changing anything. `setup` in `/server` and `/health` equal; if the server is
    /// set up, `POST /setup` no longer gives a token (`409 already_set_up`, from outside `403
    /// only_local_network`). With `manage`: `GET /setup/drives` (sizes consistent, suggestions below the
    /// drive), `GET /pairing` as a list, `POST /sources` with a relative path `400`; without token `401`. A server
    /// that is still open is not set up (that would create a token); scripts/check-first-install.sh checks
    /// the path there.
    func s64() async throws {
        let s = try await client.request("GET", "/server")
        let info = try decode(ServerDetails.self, s, "GET /server")
        guard let snapshot = info.setup else {
            throw Skip(reason: "server does not name setup in /server (older than the protocol with setup)")
        }
        check(snapshot.isKnown, "GET /server: setup \(snapshot.rawValue) is neither open nor done")
        let g = try await client.request("GET", "/health")
        if g.status == 200, let x = try? WireProtocol.decoder.decode(Health.self, from: g.data) {
            check(x.setup == snapshot, "GET /health: setup \(x.setup?.rawValue ?? "missing"), /server names \(snapshot.rawValue)")
        }
        problem(try await client.request("GET", "/setup/drives"), 401, "not_authenticated", "GET /setup/drives without token")

        var hint = "S64: setup \(snapshot.rawValue)"
        if snapshot == .done {
            let e = try await client.request("POST", "/setup", json: Self.encode(SetupRequest(name: "Check")))
            if e.status == 403 {
                problem(e, 403, "only_local_network", "POST /setup from outside")
                hint += ", POST /setup 403 (check not from the local network)"
            } else {
                problem(e, 409, "already_set_up", "POST /setup on the set-up server")
                if e.status == 201 { messages.append("POST /setup created a token on the set-up server; please revoke it on the machine") }
            }
        } else {
            hint += ", POST /setup not sent (would create a token)"
        }

        guard let t = k.token else { k.hints.append(hint + "; without token only the state checked"); return }
        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        guard me.permissions.contains(.manage) else {
            problem(try await client.request("GET", "/setup/drives", token: t), 403, "permission_missing", "GET /setup/drives without manage")
            k.hints.append(hint + "; drives and sources not checked (token without manage)")
            return
        }
        let l = try await client.request("GET", "/setup/drives", token: t)
        guard check(l.status == 200, "GET /setup/drives: status \(l.status) instead of 200") else { return }
        json(l, "GET /setup/drives")
        let drives = try decode(Drives.self, l, "GET /setup/drives")
        for w in drives.items {
            check(w.path.hasPrefix("/"), "drive \(w.path): path not absolute")
            if let gr = w.size, let fr = w.freeSpace { check(fr <= gr, "drive \(w.path): free \(fr) larger than size \(gr)") }
            for v in w.suggestions {
                check(v.path == w.path || v.path.hasPrefix(w.path == "/" ? "/" : w.path + "/"),
                       "drive \(w.path): suggestion \(v.path) is not below it")
                check(v.videos > 0, "drive \(w.path): suggestion \(v.path) without videos")
            }
        }
        let p = try await client.request("GET", "/pairing", token: t)
        if check(p.status == 200, "GET /pairing with manage: status \(p.status) instead of 200") {
            let w = try decode(Listing<PairingWaiting>.self, p, "GET /pairing")
            check(w.items.allSatisfy { $0.status == .waiting && !$0.code.isEmpty }, "GET /pairing: entry not waiting or without code")
        }
        // Only invalid creations: a valid one would create a source and trigger a scan
        problem(try await client.request("POST", "/sources", json: Data(#"{"path":"movies"}"#.utf8), token: t), 400, "invalid_request",
                "POST /sources with a relative path")
        problem(try await client.request("POST", "/sources", json: Data(#"{"path":"/this/folder/does/not/exist-s64"}"#.utf8), token: t), 400,
                "invalid_request", "POST /sources with a missing folder")
        let suggestions = drives.items.reduce(0) { $0 + $1.suggestions.count }
        k.hints.append(hint + "; \(drives.items.count) drives, \(suggestions) suggestions")
    }
}
