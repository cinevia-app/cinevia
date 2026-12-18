import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Check {
    /// S55 (server session 17): request limit and load. Fast requests `GET /titles?limit=1` with
    /// the same token until `429` comes (at most 200): then `too_many_requests` with `Retry-After`
    /// in seconds, a stream still runs, and after waiting requests work again. Without a limit only a
    /// hint (a limit is allowed, not required). `GET /server` with `load`, if present.
    func s55() async throws {
        let t = try token()
        // Load
        let s = try await client.request("GET", "/server", retry: false)
        if s.status == 200, let a = try? WireProtocol.decoder.decode(ServerDetails.self, from: s.data) {
            if let l = a.last {
                if let la = l.loadavg { check(la.count == 3 && la.allSatisfy { $0 >= 0 }, "GET /server: load.loadavg \(la) (three values from 0)") }
                if let w = l.iowaitPercent { check((0...100).contains(w), "GET /server: load.iowait_percent \(w) outside 0 to 100") }
                if let m = l.catalogMs { check(m >= 0, "GET /server: load.catalog_ms \(m) negative") }
                k.hints.append("S55: load loadavg \(l.loadavg.map { "\($0)" } ?? "-"), cores \(l.cores.map(String.init) ?? "-"), iowait \(l.iowaitPercent.map { "\($0) %" } ?? "-"), catalog \(l.catalogMs.map { "\($0) ms" } ?? "-"), stream \(l.streamRunning.map { $0 ? "running" : "none" } ?? "-")")
            } else {
                k.hints.append("S55: GET /server without load")
            }
        }

        // Limit: 20 in parallel per round, until 429 or 200 requests
        let start = Date()
        var sent = 0
        var refused: Response?
        while sent < 200, refused == nil {
            let round = await withTaskGroup(of: Response?.self) { g -> [Response] in
                for _ in 0..<20 { g.addTask { try? await self.client.request("GET", "/titles?limit=1", token: t, retry: false) } }
                var r: [Response] = []
                for await a in g { if let a { r.append(a) } }
                return r
            }
            sent += 20
            let foreign = round.filter { $0.status != 200 && $0.status != 429 }
            guard check(foreign.isEmpty, "GET /titles?limit=1 under load: status \(Set(foreign.map(\.status)).sorted())") else { return }
            refused = round.first { $0.status == 429 }
        }
        let duration = Date().timeIntervalSince(start)
        guard let a = refused else {
            k.hints.append("S55: no request limit (\(sent) requests in \(String(format: "%.1f", duration)) s without 429)")
            return
        }
        problem(a, 429, "too_many_requests", "GET /titles?limit=1 after \(sent) fast requests")
        let waitFor = Int(a.headerLine("retry-after") ?? "")
        check((waitFor ?? 0) >= 1, "429 without Retry-After in whole seconds (\(a.headerLine("retry-after") ?? "missing"))")
        if let f = try? WireProtocol.decoder.decode(Problem.self, from: a.data), f.detailCode != "request_limit" {
            k.hints.append("S55: 429 with detail_code \(f.detailCode ?? "none") (reference server: request_limit)")
        }
        // Media do not count: a stream in the middle of the block
        if let d = try? await file() {
            let st = try await client.request("GET", "/files/\(d)/stream", header: ["Range": "bytes=0-0"], token: t, atMost: 1, retry: false)
            if st.status == 403 {
                k.hints.append("S55: stream cannot be checked without play permission")
            } else {
                check(st.status == 206 || st.status == 200, "GET /files/\(d)/stream during the request limit: status \(st.status) (media should not count)")
            }
        }
        // With manage: an audit line
        if let me = try? WireProtocol.decoder.decode(Me.self, from: try await client.request("GET", "/me", token: t).data), me.permissions.contains(.manage) {
            let au = try await client.request("GET", "/audit?limit=50", token: t)
            if au.status == 200 {
                let text = String(decoding: au.data, as: UTF8.self)
                check(text.contains("\"request_limit\""), "GET /audit: no request_limit line after exceeding the limit")
            }
        }
        // Free again after Retry-After
        try? await Task.sleep(for: .seconds(Double(min(10, waitFor ?? 1)) + 0.3))
        let afterwards = try await client.request("GET", "/titles?limit=1", token: t, retry: false)
        check(afterwards.status == 200, "GET /titles?limit=1 after Retry-After \(waitFor ?? 0) s: status \(afterwards.status) instead of 200")
        k.hints.append("S55: 429 after \(sent) requests in \(String(format: "%.1f", duration)) s, Retry-After \(waitFor.map(String.init) ?? "-")")
    }
}
