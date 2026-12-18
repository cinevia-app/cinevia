import CineviaProtocol
import Foundation

extension Check {
    /// S61 (server session 26): `GET /sources/{id}/content` returns the files sorted by `path`, without gaps across
    /// pages with `after`, with a valid `sidecar` and `available_reason`; `?sidecar=orphaned` names exactly the
    /// sidecars from `orphaned_sidecars`. `POST /sources/{id}/scan` rejects an unknown source (404) and a `path`
    /// with `..` (400) without creating anything. A real scan (202, job `kind: scan` until `done`, Location,
    /// second scan 409 or already done) only with `--scan`; nothing is scanned on the Pi.
    func s61() async throws {
        let t = try token()
        let sources = try decode(Listing<Source>.self, try await client.request("GET", "/sources", token: t), "GET /sources").items
        guard let first = sources.first(where: \.reachable) else { throw Skip(reason: "no reachable source") }
        let probe = try await client.request("GET", "/sources/\(first.id)/content?limit=1", token: t)
        if probe.status == 405 || (probe.status == 404 && !String(decoding: probe.data, as: UTF8.self).contains("source_unknown")) {
            throw Skip(reason: "server does not know GET /sources/{id}/content (\(probe.status))")
        }
        if probe.status == 403 { throw Skip(reason: "token without manage (content 403)") }
        var hints: [String] = []
        for q in sources where q.reachable {
            // All pages of 200 each
            var all: [SourceItem] = []
            var after: String?
            var pages = 0
            repeat {
                let a = try await client.request("GET", "/sources/\(q.id)/content?limit=200" + (after.map { "&after=\($0)" } ?? ""), token: t)
                guard check(a.status == 200, "GET /sources/\(q.id)/content: status \(a.status)") else { break }
                if pages == 0 { json(a, "GET /sources/\(q.id)/content") }
                let l = try decode(SourceContent.self, a, "GET /sources/\(q.id)/content")
                all += l.items
                after = l.next
                pages += 1
            } while after != nil && pages < 100
            let paths = all.map(\.path)
            check(paths == paths.sorted() && Set(paths).count == paths.count, "\(q.id): content not sorted by path or duplicate (across \(pages) pages)")
            check(all.allSatisfy { MediaKind.known.contains($0.mediaKind) }, "\(q.id): unknown media_kind")
            check(all.allSatisfy { $0.sidecar == nil || SourceItem.sidecarValues.contains($0.sidecar!) }, "\(q.id): unknown sidecar value")
            check(all.allSatisfy { $0.availableReason == nil || ["disc_image_missing", "source_unreachable", "being_copied"].contains($0.availableReason!) },
                   "\(q.id): unknown available_reason")
            check(all.allSatisfy { $0.sidecar != "orphaned" || $0.path.hasSuffix(WireProtocol.sidecarSuffix) }, "\(q.id): orphaned on a file that is not a sidecar")
            check(all.allSatisfy { !$0.path.hasPrefix("/") && !$0.path.split(separator: "/").contains { $0.hasPrefix(".") && $0 != ".conversions" } },
                   "\(q.id): absolute or hidden path in the content")
            let matched = all.filter { $0.fileIds != nil }.count
            check((q.files ?? 0) == 0 || matched > 0, "\(q.id): \(q.files ?? 0) files in the catalog, but no file_ids in the content")
            // orphaned = orphaned_sidecars of the source
            let v = try await client.request("GET", "/sources/\(q.id)/content?sidecar=orphaned&limit=500", token: t)
            let orphaned = try decode(SourceContent.self, v, "content?sidecar=orphaned").items
            check(orphaned.allSatisfy { $0.sidecar == "orphaned" }, "\(q.id): filter sidecar=orphaned returns others")
            let single = try decode(Source.self, try await client.request("GET", "/sources/\(q.id)", token: t), "GET /sources/\(q.id)")
            if let vs = single.orphanedSidecars {
                let expected = Set(vs.map { $0.path + WireProtocol.sidecarSuffix })
                // With the paths (run 41: the owner had just removed a file; content reads the disk live,
                // orphaned_sidecars comes from the last scan after 60 s of quiet)
                let actual = Set(orphaned.map(\.path))
                let onlyContent = actual.subtracting(expected).sorted().prefix(3), onlySource = expected.subtracting(actual).sorted().prefix(3)
                check(actual == expected, "\(q.id): sidecar=orphaned names \(orphaned.count), orphaned_sidecars \(expected.count)"
                       + (onlyContent.isEmpty ? "" : "; only in the content: \(onlyContent.joined(separator: ", "))")
                       + (onlySource.isEmpty ? "" : "; only in orphaned_sidecars: \(onlySource.joined(separator: ", "))")
                       + " (just removed or moved? scanning only after 60 s of quiet)")
            }
            let video = all.filter { $0.mediaKind == .video || $0.mediaKind == .discImage }
            hints.append("\(q.id) \(all.count) files in \(pages) page(s), \(video.count) video/image (\(video.filter { $0.sidecar == "missing" }.count) without sidecar), \(matched) with file_ids, \(orphaned.count) orphaned sidecars")
        }
        problem(try await client.request("GET", "/sources/\(first.id)/content?path=..", token: t), 400, "invalid_request", "content?path=..")
        problem(try await client.request("GET", "/sources/\(first.id)/content?sidecar=maybe", token: t), 400, "invalid_request", "content?sidecar=maybe")
        problem(try await client.request("GET", "/sources/qu-does-not-exist/content", token: t), 404, "not_found", "GET /sources/qu-does-not-exist/content")
        // Scan: error cases create nothing
        let pathWrong = try JSONEncoder().encode(ScanRequest(path: "../outside"))
        let f1 = try await client.request("POST", "/sources/qu-does-not-exist/scan", json: Data("{}".utf8), token: t)
        if f1.status == 405 { throw Skip(reason: "server does not know POST /sources/{id}/scan (405)") }
        problem(f1, 404, "not_found", "POST /sources/qu-does-not-exist/scan")
        problem(try await client.request("POST", "/sources/\(first.id)/scan", json: pathWrong, token: t), 400, "invalid_request", "scan with path ..")
        guard settings.scan else {
            k.hints.append("S61: " + hints.joined(separator: "; ") + "; scan only error cases (404, 400), no scanning without --scan")
            return
        }
        let s = try await client.request("POST", "/sources/\(first.id)/scan", token: t)
        guard check(s.status == 202, "POST /sources/\(first.id)/scan: status \(s.status)") else { return }
        let a = try decode(Job.self, s, "scan")
        check(a.kind == .scan && a.sourceId == first.id, "scan: kind \(a.kind.rawValue), source_id \(a.sourceId ?? "-")")
        check(s.header["location"]?.hasSuffix("/jobs/\(a.id)") == true, "scan: Location \(s.header["location"] ?? "missing")")
        // Right afterwards once more: 409 with job_id if the first one is still open
        let second = try await client.request("POST", "/sources/\(first.id)/scan", token: t)
        var duplicate = "second scan \(second.status)"
        if second.status == 409 {
            let f = try decode(Problem.self, second, "scan 409")
            check(f.code == .scanRunning && f.jobId == a.id, "409: code \(f.code.rawValue), job_id \(f.jobId ?? "-") instead of \(a.id)")
        } else if check(second.status == 202, "second scan: status \(second.status)") {
            duplicate += " (first one already done)"
            _ = try await waitOnScan(try decode(Job.self, second, "second scan").id, t)
        }
        let done = try await waitOnScan(a.id, t)
        check(done.status == .done, "scan \(a.id): \(done.status.rawValue) \(done.message ?? "")")
        check(done.progress == 1 && done.endedAt != nil, "scan \(a.id): progress \(done.progress ?? -1), ended_at \(done.endedAt ?? "-")")
        k.hints.append("S61: " + hints.joined(separator: "; ") + "; scan \(a.id) \(done.status.rawValue): \(done.message ?? "-"); \(duplicate)")
    }

    /// Reads the job until it is `done` or `error` (at most 120 s).
    func waitOnScan(_ id: String, _ t: String) async throws -> Job {
        for _ in 0..<240 {
            let a = try decode(Job.self, try await client.request("GET", "/jobs/\(id)", token: t), "GET /jobs/\(id)")
            if a.status == .done || a.status == .failure { return a }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw Cancel(reason: "scan \(id) not done after 120 s")
    }
}
