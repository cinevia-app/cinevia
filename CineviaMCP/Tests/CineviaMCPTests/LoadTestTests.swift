@testable import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import Testing

/// Load test of the example server (offen.md 56): 10,000 synthetic titles, REST in-process (without
/// network). Only with `CINEVIA_LOAD=1`; values go to `<tmp>/cinevia-loadtest-example.txt`.
@Suite("Load test example server (CINEVIA_LOAD=1)", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["CINEVIA_LOAD"] == "1"))
struct LoadTestTests {
    @Test func tenThousandTitle() async throws {
        var t0 = Date()
        let k = Catalog.synthetic(10_000)
        let r = ExampleRest(catalog: k, token: "secret")
        var report = ["catalog created: \(Int(Date().timeIntervalSince(t0) * 1000)) ms"]
        let series = try JSONValue.readInto(await r.process(HTTPRequest(method: "GET", path: "/api/v2/series", header: ["Authorization": "Bearer secret"])).body ?? Data())
        let sid = series["items"]?.list?.first(where: { $0["title"]?.text == "Series 0" })?["id"]?.text ?? "?"
        let cases = [
            ("titles, first page", "/api/v2/titles?limit=50"),
            ("titles, limit 500", "/api/v2/titles?limit=500"),
            ("search one word", "/api/v2/titles?search=mirror&limit=50"),
            ("search typo", "/api/v2/titles?search=miror&limit=50"),
            ("filter genre", "/api/v2/titles?genre=Q471839&limit=50"),
            ("filter genre+year+fsk", "/api/v2/titles?genre=Thriller&year_from=1980&year_to=1999&fsk=12&limit=50"),
            ("sort year descending", "/api/v2/titles?sort=year&descending=true&limit=50"),
            ("series", "/api/v2/series"),
            ("series episodes", "/api/v2/series/\(sid)/episodes"),
            ("genres", "/api/v2/genres"),
            ("check", "/api/v2/review?limit=50"),
        ]
        for (name, path) in cases {
            var times: [Double] = []
            for _ in 0..<5 {
                t0 = Date()
                let a = await r.process(HTTPRequest(method: "GET", path: path, header: ["Authorization": "Bearer secret"]))
                times.append(Date().timeIntervalSince(t0) * 1000)
                #expect(a.status == 200, "\(path)")
            }
            let s = times.sorted()
            report.append("\(name.padding(toLength: 30, withPad: " ", startingAt: 0)) median \(Int(s[2].rounded())) ms, max \(Int(s[4].rounded())) ms   \(path)")
        }
        try (report.joined(separator: "\n") + "\n").write(toFile: NSTemporaryDirectory() + "cinevia-loadtest-example.txt", atomically: true, encoding: .utf8)
        print("LASTTEST\n" + report.joined(separator: "\n"))
    }
}
