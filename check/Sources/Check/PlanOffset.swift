import CineviaProtocol
import Foundation

/// S46: audio and subtitle offset per variant (`GET`/`PUT /files/{id}/offset`). Sets a value, reads it back,
/// checks the limit and restores the previous value (only `changed_at` and `device_id` stay new).
extension Check {
    func s46() async throws {
        let t = try token(), id = try await file()
        let path = "/files/\(id)/offset"
        let a = try await client.request("GET", path, token: t)
        if a.status == 404, (try? WireProtocol.decoder.decode(Problem.self, from: a.data))?.detailCode == "path_unknown" {
            throw Skip(reason: "server does not know /files/{id}/offset")
        }
        guard check(a.status == 200, "GET \(path): status \(a.status) instead of 200") else { return }
        json(a, "GET \(path)")
        let old = try decode(Offset.self, a, "GET \(path)")
        let g = Offset.limitMs
        check(old.fileId == id, "file_id \(old.fileId) instead of \(id)")
        check((-g...g).contains(old.audioMs) && (-g...g).contains(old.subtitleMs), "offset outside -\(g) to \(g): \(old.audioMs), \(old.subtitleMs)")
        if old.changedAt == nil { check(old.audioMs == 0 && old.subtitleMs == 0, "never set, but \(old.audioMs)/\(old.subtitleMs)") }

        // only audio_ms: subtitle_ms stays
        let new = old.audioMs == -40 ? 40 : -40
        let b = try await client.request("PUT", path, json: Data(#"{"audio_ms": \#(new)}"#.utf8), token: t)
        if b.status == 403 { throw Skip(reason: "token without permission play") }
        guard check(b.status == 200, "PUT \(path): status \(b.status) instead of 200") else { return }
        let stored = try decode(Offset.self, b, "PUT \(path)")
        check(stored.audioMs == new && stored.subtitleMs == old.subtitleMs,
               "PUT audio_ms \(new): response \(stored.audioMs)/\(stored.subtitleMs) instead of \(new)/\(old.subtitleMs) (a missing field keeps its value)")
        check(stored.changedAt != nil, "PUT: changed_at missing")
        let c = try await client.request("GET", path, token: t)
        if let read = try? WireProtocol.decoder.decode(Offset.self, from: c.data) {
            check(read == stored, "GET after PUT: \(read.audioMs)/\(read.subtitleMs) instead of \(stored.audioMs)/\(stored.subtitleMs)")
        } else { check(false, "GET after PUT: status \(c.status), no offset") }
        // limit: 5001 gives 400 field_invalid, the value stays
        let d = try await client.request("PUT", path, json: Data(#"{"subtitle_ms": \#(g + 1)}"#.utf8), token: t)
        let f = try? WireProtocol.decoder.decode(Problem.self, from: d.data)
        check(d.status == 400 && f?.code == .invalidRequest, "PUT subtitle_ms \(g + 1): status \(d.status) instead of 400 invalid_request")
        check(f?.detailCode == "field_invalid" && f?.detailValues?["field"] == .text("subtitle_ms"),
               "PUT subtitle_ms \(g + 1): detail_code \(f?.detailCode ?? "-") instead of field_invalid with field subtitle_ms")
        // restore
        let z = try await client.request("PUT", path, json: Data(#"{"audio_ms": \#(old.audioMs), "subtitle_ms": \#(old.subtitleMs)}"#.utf8), token: t)
        if check(z.status == 200, "PUT to restore: status \(z.status)") {
            k.hints.append("S46: offset of \(id) restored (\(old.audioMs)/\(old.subtitleMs) ms)")
        }
    }
}
