import CineviaProtocol
import Foundation

extension Check {
    /// S73 (server session 41): files in motion. Local only, with `--move FOLDER` (a folder in one of the server's
    /// sources in which the check may create its own subfolder and rename and delete files there), `--test-media`
    /// and `--scan`. Procedure: copy a test medium into it and scan the subfolder; stream and HLS work; set
    /// progress and watchlist. Then rename: immediately `503 file_moving` with `Retry-After` (stream, HLS,
    /// chapters); after the scan the same `dat-` ID at the new path, the same title with progress and watchlist.
    /// Then delete: 503 again, 404 after the scan. At the end the check removes its subfolder and scans once more;
    /// never on the Pi (there is no `--move` there).
    func s73() async throws {
        guard let folder = settings.move else {
            throw Skip(reason: "without --move FOLDER (folder in a source in which the check may create, rename and delete files)")
        }
        guard let media = settings.testMedia else { throw Skip(reason: "without --test-media (medium to copy)") }
        guard settings.scan else { throw Skip(reason: "without --scan (the subfolder must be scanned)") }
        let t = try token()
        let sources = try decode(Listing<Source>.self, try await client.request("GET", "/sources", token: t), "GET /sources").items
        func real(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path }
        let full = real(folder)
        guard let q = sources.first(where: { q in q.root.map { full == real($0) || full.hasPrefix(real($0) + "/") } ?? false }),
              let root = q.root.map(real) else {
            throw Skip(reason: "\(full) is not in any source of the server (\(sources.compactMap(\.root).joined(separator: ", ")))")
        }
        let medium = media + "/h264-1080p23976-sdr.mkv"
        guard FileManager.default.fileExists(atPath: medium) else { throw Skip(reason: "\(medium) missing (check/test-media.sh)") }

        let fm = FileManager.default
        let subfolder = "s73-" + UUID().uuidString.prefix(8).lowercased()
        let dir = full + "/" + subfolder
        let rel = String(dir.dropFirst(root.count + 1))
        let a = dir + "/S73 Motion (2026).mkv", b = dir + "/S73 Motion renamed (2026).mkv"
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: dir) }
        try fm.copyItem(atPath: medium, toPath: a)

        func scan(_ path: String? = nil) async throws {
            let path = path ?? rel
            let json = try JSONSerialization.data(withJSONObject: path.isEmpty ? [:] : ["path": path])
            let s = try await client.request("POST", "/sources/\(q.id)/scan", json: json, token: t)
            guard s.status == 202 else { throw Cancel(reason: "POST /sources/\(q.id)/scan: status \(s.status)") }
            let f = try await waitOnScan(try decode(Job.self, s, "scan").id, t)
            guard f.status == .done else { throw Cancel(reason: "scan: \(f.status.rawValue) \(f.message ?? "")") }
        }
        func fileId(_ name: String) async throws -> String? {
            let a = try await client.request("GET", "/sources/\(q.id)/content?path=\(rel.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? rel)&limit=500", token: t)
            let l = try decode(SourceContent.self, a, "GET /sources/{id}/content")
            return l.items.first { $0.path.hasSuffix("/" + name) }?.fileIds?.first
        }
        /// Expects 503 file_moving with Retry-After; returns Retry-After.
        func moving(_ path: String, _ was: String) async throws -> Int? {
            let r = try await client.request("GET", path, header: ["Range": "bytes=0-1023"], token: t)
            guard check(r.status == 503, "\(was): status \(r.status) instead of 503") else { return nil }
            let f = try decode(Problem.self, r, was)
            check(f.code.rawValue == "file_moving" && f.detailCode == "file_moving", "\(was): code \(f.code.rawValue), detail_code \(f.detailCode ?? "-")")
            let s = Int(r.headerLine("retry-after") ?? "")
            check((s ?? 0) >= 1, "\(was): Retry-After \(r.headerLine("retry-after") ?? "missing")")
            return s
        }

        // 1. Scan, playable, progress and watchlist
        try await scan()
        guard let id = try await fileId("S73 Motion (2026).mkv") else { throw Cancel(reason: "copied file not in the source content after the scan") }
        let file = try decode(File.self, try await client.request("GET", "/files/\(id)", token: t), "GET /files/{id}")
        let titleId = file.titleId
        let r0 = try await client.request("GET", "/files/\(id)/stream", header: ["Range": "bytes=0-1023"], token: t)
        check(r0.status == 206 && r0.data.count == 1024, "stream before the move: status \(r0.status), \(r0.data.count) bytes")
        let hls = "/files/\(id)/hls/master.m3u8"
        let h0 = try await client.request("GET", hls, token: t)
        check(h0.status == 200, "HLS before the move: status \(h0.status)")
        let progressBody = try JSONSerialization.data(withJSONObject: ["position": 42.5, "file_id": id, "changed_at": ISO8601DateFormatter().string(from: Date())] as [String: Any])
        let fp = try await client.request("PUT", "/progress/\(titleId)", json: progressBody, token: t)
        check((200..<300).contains(fp.status), "PUT /progress: status \(fp.status)")
        let ml = try await client.request("PUT", "/lists/watchlist/\(titleId)", token: t)
        check((200..<300).contains(ml.status), "PUT /lists/watchlist: status \(ml.status)")

        // 2. Rename: 503 until scanned, then the same ID
        try fm.moveItem(atPath: a, toPath: b)
        let retry = try await moving("/files/\(id)/stream", "stream after renaming")
        _ = try await moving(hls, "HLS after renaming")
        _ = try await moving("/files/\(id)/chapters", "chapters after renaming")
        try await scan()
        let new = try await fileId("S73 Motion renamed (2026).mkv")
        check(new == id, "after the scan: \(new ?? "no ID") instead of \(id) (move)")
        let r1 = try await client.request("GET", "/files/\(id)/stream", header: ["Range": "bytes=0-1023"], token: t)
        check(r1.status == 206 && r1.data == r0.data, "stream after the move: status \(r1.status)")
        check(try await client.request("GET", hls, token: t).status == 200, "HLS after the move")
        let d1 = try decode(File.self, try await client.request("GET", "/files/\(id)", token: t), "GET /files/{id}")
        check(d1.titleId == titleId, "title after the move \(d1.titleId) instead of \(titleId)")
        let f1 = try await client.request("GET", "/progress/\(titleId)", token: t)
        let pos = (try? JSONSerialization.jsonObject(with: f1.data) as? [String: Any])?["position"] as? Double
        check(f1.status == 200 && pos == 42.5, "progress after the move: status \(f1.status), position \(pos.map { "\($0)" } ?? "-")")
        let titleAfter = try decode(Title.self, try await client.request("GET", "/titles/\(titleId)", token: t), "GET /titles/{id}")
        check(titleAfter.watchlisted == true, "watchlist after the move: watchlisted \(titleAfter.watchlisted.map { "\($0)" } ?? "-")")

        // 3. Delete: 503, 404 after the scan
        try fm.removeItem(atPath: b)
        _ = try await moving("/files/\(id)/stream", "stream after deleting")
        try await scan()
        let r2 = try await client.request("GET", "/files/\(id)/stream", header: ["Range": "bytes=0-1023"], token: t)
        check(r2.status == 404 && r2.headerLine("retry-after") == nil, "stream after deletion and scan: status \(r2.status) instead of 404")

        // Clean up: watchlist, own subfolder (with sidecar), scan
        _ = try await client.request("DELETE", "/lists/watchlist/\(titleId)", token: t)
        _ = try await client.request("DELETE", "/progress/\(titleId)", token: t)
        try? fm.removeItem(atPath: dir)
        // The folder above, so that the scan sees the removed subfolder (a scan of the missing subfolder
        // itself would leave its row as `missing`)
        try? await scan(full == root ? "" : String(full.dropFirst(root.count + 1)))
        k.hints.append("S73: \(q.id)/\(rel), \(id) (\(titleId)): renamed 503 with Retry-After \(retry.map(String.init) ?? "-") s, after the scan the same ID with progress and watchlist; deleted 503, after the scan \(r2.status); subfolder removed")
    }
}
