import Foundation
import CineviaProtocol

extension Check {
    /// Known values of `ingest.step` (open list: another value is a hint, not a deviation).
    static let ingestSteps: Set<String> = ["files", "tech", "completion"]

    /// S77 (server session 48, job 42 item 2): `ingest` in `GET /settings` (permission `manage`), read-only.
    /// Read twice: times are times, counts are not negative, `tech_done` at most `tech_total`, details
    /// on the current run (`step`, `throttle`, `tech_*`) only with `running_since`, details on the last one (`last_*`) only
    /// with `last`, a current run does not start before the end of the last one, and within the same run
    /// `tech_done` does not go back. The counts are not in `GET /server`. Skipped without a token with `manage` or without
    /// the field (older server). Does not trigger an ingest.
    func s77() async throws {
        guard let t = k.token else { throw Skip(reason: "without token (GET /settings needs manage)") }
        let e1 = try await client.request("GET", "/settings", token: t)
        if e1.status == 401 || e1.status == 403 { throw Skip(reason: "GET /settings: status \(e1.status), token without manage") }
        guard check(e1.status == 200, "GET /settings: status \(e1.status) instead of 200") else { return }
        guard let first = try decode(CineviaProtocol.ServerSettings.self, e1, "GET /settings").ingest else {
            throw Skip(reason: "GET /settings without ingest (older server)")
        }
        checkIngest(first, "first read")
        let e2 = try await client.request("GET", "/settings", token: t)
        guard check(e2.status == 200, "GET /settings (second read): status \(e2.status)") else { return }
        let second = try decode(CineviaProtocol.ServerSettings.self, e2, "GET /settings").ingest
        guard check(second != nil, "ingest missing on the second read") , let second else { return }
        checkIngest(second, "second read")
        if let s1 = first.runningSince, s1 == second.runningSince, let f1 = first.techDone, let f2 = second.techDone {
            check(f2 >= f1, "ingest: tech_done went back from \(f1) to \(f2) within the same run (since \(s1))")
        }
        if let z1 = first.last.flatMap(Self.time), let z2 = second.last.flatMap(Self.time) {
            check(z2 >= z1, "ingest: last went back (\(first.last!) -> \(second.last!))")
        }
        let s = try await client.request("GET", "/server")
        check(!s.text.contains("\"tech_total\"") && !s.text.contains("\"last_tech\""), "GET /server (without token) reports the ingest counts")
        let snapshot = second.runningSince.map { "running since \($0)\(second.step.map { ", \($0)" } ?? "")\(second.techTotal.map { ", tech \(second.techDone ?? 0) of \($0)" } ?? "")\(second.throttle.map { ", throttle \($0)" } ?? "")" }
            ?? "idle"
        k.hints.append("S77: \(snapshot); last \(second.last ?? "none yet")\(second.lastSeconds.map { String(format: " (%.1f s", $0) + ", tech \(second.lastTech ?? 0))" } ?? "")")
    }

    func checkIngest(_ e: IngestStatus, _ when: String) {
        for (name, value) in [("running_since", e.runningSince), ("last", e.last)] {
            if let w = value { check(Self.time(w) != nil, "ingest (\(when)): \(name) \(w) is not a time") }
        }
        for (name, value) in [("tech_done", e.techDone), ("tech_total", e.techTotal), ("last_tech", e.lastTech)] {
            if let w = value { check(w >= 0, "ingest (\(when)): \(name) \(w) negative") }
        }
        if let s = e.lastSeconds { check(s >= 0, "ingest (\(when)): last_seconds \(s) negative") }
        if let f = e.techDone, let g = e.techTotal { check(f <= g, "ingest (\(when)): tech_done \(f) above tech_total \(g)") }
        if e.runningSince == nil {
            check(e.step == nil && e.throttle == nil && e.techDone == nil && e.techTotal == nil,
                   "ingest (\(when)): step, throttle or tech_* without running_since")
        }
        if e.last == nil {
            check(e.lastSeconds == nil && e.lastTech == nil, "ingest (\(when)): last_seconds or last_tech without last")
        }
        if let s = e.step, !Self.ingestSteps.contains(s) { k.hints.append("S77: unknown step \(s) (open list)") }
        if let l = e.runningSince.flatMap(Self.time), let z = e.last.flatMap(Self.time) {
            check(l >= z, "ingest (\(when)): current run since \(e.runningSince!) starts before the end of the last one (\(e.last!))")
        }
    }
}
