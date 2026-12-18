import Foundation
import Testing
import CineviaProtocol
@testable import cinevia_server

/// `GET /health` and `GET /metrics` (server session 24).
@Suite("Health and metrics", .serialized, .timeLimit(.minutes(3)))
struct MetricsTests {
    /// Lines `name{labels} value` of the text format; comments and HELP/TYPE skipped.
    static func values(_ text: String) -> [String: Double] {
        var r: [String: Double] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            guard let empty = line.lastIndex(of: " "), let w = Double(line[line.index(after: empty)...]) else { continue }
            r[String(line[..<empty])] = w
        }
        return r
    }

    @Test func textFormat() {
        var s = MeasuredValues.Status()
        s.requests[.init(route: "/titles/{title_id}", method: "GET", status: 200)] = 3
        s.requests[.init(route: "a\"b\\c\nd", method: "GET", status: 404)] = 1
        s.bytes = 12345; s.streams = 2; s.refused = 7; s.catalogReady = true
        var k = Metrics(title: 10, filesPresent: 8, filesMissing: 2)
        k.notAvailable = ["disc_image_missing": 2, "being_copied": 0, "source_unreachable": 1]
        k.jobs = ["convert_video": ["done": 2], "new_kind": ["waiting": 1]]
        let t = MeasuredValues.text(s, .init(version: "0.2.0", runtime: 60, metrics: k, loadavg: [0.5, 0.25, 1], iowait: 1.5,
                                         catalogMs: 12, rss: 31_000_000))
        let w = Self.values(t)
        #expect(w["cinevia_info{version=\"0.2.0\"}"] == 1)
        #expect(w["cinevia_requests_total{route=\"/titles/{title_id}\",method=\"GET\",status=\"200\"}"] == 3)
        // label escaped: quotation mark, backslash, line break
        #expect(t.contains("route=\"a\\\"b\\\\c\\nd\""))
        #expect(w["cinevia_sent_bytes_total"] == 12345 && w["cinevia_streams_running"] == 2)
        #expect(w["cinevia_request_limit_refused_total"] == 7 && w["cinevia_catalog_ready"] == 1)
        #expect(w["cinevia_catalog_title"] == 10 && w["cinevia_catalog_files{state=\"missing\"}"] == 2)
        #expect(w["cinevia_catalog_title_not_available{reason=\"disc_image_missing\"}"] == 2)
        // every known kind and every status, also with 0; unknown kinds in addition
        #expect(w["cinevia_jobs{kind=\"convert_video\",status=\"done\"}"] == 2)
        #expect(w["cinevia_jobs{kind=\"thumbnail\",status=\"waiting\"}"] == 0)
        #expect(w["cinevia_jobs{kind=\"new_kind\",status=\"waiting\"}"] == 1)
        #expect(w["cinevia_load_loadavg{minutes=\"15\"}"] == 1 && w["cinevia_load_iowait_percent"] == 1.5)
        #expect(w["cinevia_catalog_query_seconds"] == 0.012 && w["cinevia_memory_rss_bytes"] == 31_000_000)
        // per metric exactly one HELP and TYPE, before its values
        let types = t.split(separator: "\n").filter { $0.hasPrefix("# TYPE ") }.map { $0.split(separator: " ")[2] }
        #expect(Set(types).count == types.count)
        #expect(t.hasSuffix("\n"))
    }

    @Test func rssFromStatm() {
        #expect(MeasuredValues.rss(statm: "12345 7000 300 10 0 900 0\n", page: 4096) == 7000 * 4096)
        #expect(MeasuredValues.rss(statm: "broken", page: 4096) == nil)
        #expect(MeasuredValues.rss() ?? 0 > 1_000_000)
    }

    /// The label `route` is the path template of the description: for every implemented row of the permission matrix
    /// its example path leads to a target with exactly this template.
    @Test func routeIsPathTemplate() {
        for z in PermissionMatrix.lines where z.registration != .notImplemented {
            let target = Target(uri: "/api/v2" + z.example())
            #expect(target?.template == z.path, "\(z.method) \(z.path)")
        }
    }

    @Test func healthWithoutTokenMetricsWithMeasure() async throws {
        try await HTTPTests.withServer { u in
            u.services.measuredValues.catalogIsReady()
            let g = try await HTTPTests.curl(u, "/api/v2/health", register: false)
            #expect(g.status == 200 && g.header["cache-control"] == "no-store")
            // every response with nosniff (security review, server session 24), errors too
            #expect(g.header["x-content-type-options"] == "nosniff")
            #expect(try await HTTPTests.curl(u, "/api/v2/unknown", register: false).header["x-content-type-options"] == "nosniff")
            let health = try HTTPTests.decoder.decode(Health.self, from: Data(g.body))
            #expect(health.status == "ok" && health.version == Product.version && health.catalogReady)
            // nothing but the five fields (no catalog or machine data without a token); the web client needs `setup`
            // before it has a token
            let o = try JSONSerialization.jsonObject(with: Data(g.body)) as? [String: Any]
            #expect(Set(o?.keys.map { $0 } ?? []) == ["status", "version", "runtime_seconds", "catalog_ready", "setup"])

            // without token 401, with `read` 403, with `measure` 200
            #expect(try await HTTPTests.curl(u, "/api/v2/metrics", register: false).status == 401)
            let (_, readFile) = try u.services.access.create(name: "read only", permissions: [.read], now: Posix.now)
            #expect(try await HTTPTests.curl(u, "/api/v2/metrics", ["-H", "Authorization: Bearer \(readFile)"], register: false).status == 403)
            let (_, measure) = try u.services.access.create(name: "Prometheus", permissions: [.measure], now: Posix.now)
            #expect(try await HTTPTests.curl(u, "/api/v2/titles", ["-H", "Authorization: Bearer \(measure)"], register: false).status == 403)

            // a stream, so that bytes count
            let file = try #require(u.ids["klein.mkv"])
            let s = try await HTTPTests.curl(u, "/api/v2/files/\(file)/stream")
            #expect(s.status == 200 && s.body.count == 1000)

            let m = try await HTTPTests.curl(u, "/api/v2/metrics", ["-H", "Authorization: Bearer \(measure)"], register: false)
            #expect(m.status == 200 && m.header["content-type"] == MeasuredValues.contentType)
            let w = Self.values(String(decoding: m.body, as: UTF8.self))
            #expect(w["cinevia_requests_total{route=\"/health\",method=\"GET\",status=\"200\"}"] == 1)
            #expect(w["cinevia_requests_total{route=\"/metrics\",method=\"GET\",status=\"401\"}"] == 1)
            #expect(w["cinevia_requests_total{route=\"/metrics\",method=\"GET\",status=\"403\"}"] == 1)
            #expect(w["cinevia_requests_total{route=\"/files/{file_id}/stream\",method=\"GET\",status=\"200\"}"] == 1)
            #expect(w["cinevia_sent_bytes_total"] ?? 0 >= 1000)
            #expect(w["cinevia_streams_running"] == 0)
            #expect(w["cinevia_catalog_title"] ?? 0 >= 1 && w["cinevia_catalog_files{state=\"present\"}"] ?? 0 >= 3)
            #expect(w["cinevia_catalog_ready"] == 1 && w["cinevia_memory_rss_bytes"] ?? 0 > 0)
            #expect(w["cinevia_load_loadavg{minutes=\"1\"}"] != nil)
        }
    }

    @Test func refusedCount() async throws {
        try await HTTPTests.withServer(adjust: { d, _ in d.requestLimit = RequestLimit(perSecond: 1, peak: 2, clock: { 1000 }) }) { u in
            // without a token the connection counts: four requests over one connection, the last one refused
            let p = "/api/v2/health"
            let a = try await HTTPTests.curl(u, p, [u.url(p), u.url(p), u.url(p)], register: false)
            #expect(a.status == 429)
            #expect(u.services.measuredValues.currentSnapshot().refused >= 1)
        }
    }
}
