import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Load test with a synthetic catalog (offen.md 56): 10,000 titles (9,000 movies, 50 series with 20
/// episodes each) as empty files, metadata with genres and FSK written directly into the table. Measures ingest,
/// /titles (page, search, filter, sort), /series, /series/{id}/episodes, /genres over HTTP (curl
/// with one connection, `time_total` per request) and writes the values to
/// `<tmp>/cinevia-loadtest.txt`. Only with `CINEVIA_LOAD=1` (takes about a minute).
@Suite("Load test (CINEVIA_LOAD=1)", .serialized, .timeLimit(.minutes(15)),
       .enabled(if: ProcessInfo.processInfo.environment["CINEVIA_LOAD"] == "1"))
struct LoadTestTests {
    static let movies = Int(ProcessInfo.processInfo.environment["CINEVIA_LOAD_FILMS"] ?? "") ?? 9000
    static let series = 50, episodes = 20
    // German genre names (de) and German title words: the search folds umlauts and splits compounds
    static let genres = [("Q130232", "Filmdrama", "drama film"), ("Q471839", "Science-Fiction-Film", "science fiction film"),  // language-check: german-data
                         ("Q157443", "Filmkomoedie", "comedy film"), ("Q2484376", "Thriller", "thriller film"),  // language-check: german-data
                         ("Q200092", "Horrorfilm", "horror film"), ("Q188473", "Actionfilm", "action film"),
                         ("Q959790", "Kriminalfilm", "crime film"), ("Q93204", "Dokumentarfilm", "documentary film")]  // language-check: german-data
    static let words = ["Schatten", "Nacht", "Stadt", "Reise", "Meer", "Licht", "Winter", "Feuer", "Spiegel", "Garten",  // language-check: german-data
                          "Zeit", "Traum", "Wolf", "Stern", "Brücke", "Insel"]  // language-check: german-data

    /// Create the files (empty; the content does not matter for the catalog and lists).
    static func source(_ q: String) throws {
        let fm = FileManager.default
        for i in 0..<movies {
            let name = "\(words[i % words.count]) \(words[(i / 7) % words.count]) \(i) (\(1950 + i % 75)).mkv"
            let folder = q + "/movies/\(i / 500)"
            if i % 500 == 0 { try fm.createDirectory(atPath: folder, withIntermediateDirectories: true) }
            fm.createFile(atPath: folder + "/" + name, contents: nil)
            // a size of its own per file (sparse): move detection looks for candidates per size
            _ = truncate(folder + "/" + name, off_t(1000 + i))
        }
        // One file with content for the media lock (range requests)
        fm.createFile(atPath: q + "/movies/Measurement (2001).mkv", contents: Data(repeating: 7, count: 1 << 20))
        for s in 0..<series {
            let folder = q + "/series/Serie \(s)"  // language-check: german-data (title words the search test uses)
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
            for f in 0..<episodes {
                let path = folder + "/Serie \(s) - S\(f / 10 + 1 < 10 ? "0" : "")\(f / 10 + 1)E\(f % 10 + 1 < 10 ? "0" : "")\(f % 10 + 1) - Folge \(f + 1).mkv"  // language-check: german-data (file-name word the parser recognizes)
                fm.createFile(atPath: path, contents: nil)
                _ = truncate(path, off_t(100_000 + s * 100 + f))
            }
        }
    }

    /// Metadata for every title: two genres, FSK, runtime, description, cast.
    static func metadata(_ k: Catalog) throws -> Int {
        let ids = try k.db.withLock { () throws -> [Int64] in
            let s = try k.db.instruction("SELECT id FROM title ORDER BY id")
            var r: [Int64] = []
            while try s.line() { r.append(s.number(0)) }
            return r
        }
        let fsk = [0, 6, 12, 16, 18]
        try k.db.withLock {
            try k.db.transaction {
                let s = try k.db.instruction("INSERT OR REPLACE INTO metadata (title, snapshot, data, fetched) VALUES (?, ?, ?, ?)")
                for (n, id) in ids.enumerated() {
                    var m = MetadataRecord()
                    for g in [genres[n % genres.count], genres[(n / 3) % genres.count]] where !m.genres.contains(where: { $0.id == g.0 }) {
                        m.genres.append(.init(id: g.0, name: ["de": g.1, "en": g.2]))
                    }
                    m.fsk = fsk[n % fsk.count]
                    m.runtime = Double(4800 + (n * 37) % 4000)
                    // Texts and cast of realistic length (search, server session 30): a good 30 words per
                    // language, ten names, many different words in the catalog
                    let record = (0..<12).map { i in words[(n + i * 5) % words.count] + "\((n * 31 + i * 17) % 997)" }.joined(separator: " ")
                    m.description = ["de": "Ein Film ueber \(words[n % words.count]) und \(words[(n + 3) % words.count]): \(record).",  // language-check: german-data (German description)
                                      "en": "A film about things and \(record)."]
                    m.content = ["de": "Handlung mit \(record) und Wendung \(n % 211)."]  // language-check: german-data (German plot, searched as "wendung")
                    m.cast = ["Darsteller \(n % 300)", "Darstellerin \((n * 7) % 300)"]  // language-check: german-data (names the search test uses)
                        + (0..<8).map { i in "Vorname\((n + i) % 50) Nachname\((n * 13 + i * 101) % 4999)" }  // language-check: german-data
                    m.director = ["Director \(n % 120)"]
                    s.reset()
                    s.bindTo(1, id); s.bindTo(2, "load"); s.bindTo(3, try Catalog.json(m)); s.bindTo(4, Posix.now)
                    try s.done()
                }
            }
        }
        k.forget()
        return ids.count
    }

    struct MeasurementRun { var name: String; var path: String; var times: [Double] }

    /// Several requests over one connection; `time_total` per request in ms.
    static func miss(_ u: HTTPTests.Environment, _ path: String, times: Int = 15, token: String? = nil, extra: [String] = [],
                     status: String = "200") async throws -> [Double] {
        let token = token ?? u.token
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        let output = Pipe()
        p.standardOutput = output
        var arg = ["-s", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "-H", "Authorization: Bearer \(token)"]
        for i in 0..<times {
            if i > 0 { arg.append("--next") ; arg += ["-s", "--http1.1", "-k", "-H", "Authorization: Bearer \(token)"] }
            arg += extra + ["-o", "/dev/null", "-w", "%{http_code} %{time_total}\\n", u.url(path)]
        }
        p.arguments = arg
        try p.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == times, "\(path)")
        return lines.compactMap { z in
            let t = z.split(separator: " ")
            #expect(t.first.map(String.init) == status, "\(path): \(z)")
            return t.count == 2 ? Double(t[1]).map { $0 * 1000 } : nil
        }
    }

    static func line(_ m: MeasurementRun) -> String {
        let s = m.times.sorted()
        func q(_ p: Double) -> Double { s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count - 1) * p))] }
        let round = { (x: Double) in String(Int(x.rounded())) }
        return "\(m.name.padding(toLength: 34, withPad: " ", startingAt: 0)) first \(round(m.times.first ?? 0)) ms, median \(round(q(0.5))) ms, p90 \(round(q(0.9))) ms, max \(round(s.last ?? 0)) ms   \(m.path)"
    }

    /// Where the time goes when building the title list cold (in process, without HTTP).
    static func structure(_ k: Catalog) throws -> [String] {
        func ms(_ t0: Date) -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
        var r: [String] = ["Cold build of the title list in process:"]
        var t0 = Date()
        k.forget()
        _ = try k.db.withLock { try k.lines() }
        r.append("  lines() total: \(ms(t0)) ms")
        t0 = Date()
        let n = try k.db.withLock { () throws -> Int in
            let s = try k.db.instruction("SELECT identity FROM title")
            var n = 0
            while try s.line() { _ = try Catalog.fromJSON(Identity.self, s.text(0)); n += 1 }
            return n
        }
        r.append("  of which reading identities (\(n) JSON): \(ms(t0)) ms")
        t0 = Date()
        let m = try k.db.withLock { try k.allMetadata() }
        r.append("  of which reading metadata (\(m.count) JSON): \(ms(t0)) ms")
        t0 = Date()
        var w = 0
        for x in m.values { w += Set(x.searchTexts.flatMap(Search.words)).count }
        r.append("  of which search words from metadata (\(w)): \(ms(t0)) ms")
        t0 = Date()
        let forms = m.values.map { x in
            TitleSearch.SearchForm(title: "A title", episodeTitle: x.episodeTitle.values.first, cast: x.cast, director: x.director,
                                content: Array(x.description.values) + Array(x.content.values))
        }
        r.append("  of which search normal form (\(forms.count)): \(ms(t0)) ms")
        t0 = Date()
        _ = try k.db.withLock { try k.movieRows() }
        r.append("movieRows() from the table (ingest): \(ms(t0)) ms")
        t0 = Date()
        _ = try k.db.withLock { try k.movieRows(fromMemory: true) }
        r.append("movieRows() from the title list (/review): \(ms(t0)) ms")
        t0 = Date()
        _ = try k.duplicatesList()
        r.append("duplicatesList(): \(ms(t0)) ms")
        return r
    }

    /// Search in process without HTTP (server session 30): 15 runs per case over the warm title cache,
    /// median under 50 ms with 10,000 titles. Also cases without a match (every title is compared in full)
    /// and with typos (most expensive comparison).
    static func searchTimes(_ k: Catalog) throws -> [String] {
        let cases: [(String, String)] = [
            ("one word", "spiegel"), ("prefix while typing", "spi"), ("umlaut", "brücke"), ("umlaut as ue", "bruecke"),  // language-check: german-data
            ("typo", "spigel"), ("two words + year", "winter stern 1980"), ("cast", "darstellerin 42"),  // language-check: german-data
            ("cast with typo", "nachnme4711"), ("content", "wendung"), ("no match", "qqqqxyz"),  // language-check: german-data
            ("four words without a match", "nacht stadt reise zzzz"), ("episode", "serie 7 s02e03"),  // language-check: german-data
            ("compound", "nachtschatten"), ("compound with typo", "nachtschaten"),  // language-check: german-data
        ]
        _ = try k.titleSearch(search: "warm", status: [], kind: nil, series: nil, limit: 50, fromPoint: 0, reachable: [:])
        var r = ["Search in process (warm, 15 runs per case, limit 50):"]
        for (name, request) in cases {
            var times: [Double] = []
            var total = 0, reason = "-"
            for _ in 0..<15 {
                let t0 = Date()
                let e = try k.titleSearch(search: request, status: [], kind: nil, series: nil, limit: 50, fromPoint: 0, reachable: [:])
                times.append(Date().timeIntervalSince(t0) * 1000)
                total = e.total ?? 0
                reason = e.items.first?.matchReason?.rawValue ?? "-"
            }
            let median = times.sorted()[times.count / 2]
            r.append("  \(name.padding(toLength: 28, withPad: " ", startingAt: 0)) median \(String(format: "%.1f", median)) ms, max \(String(format: "%.1f", times.max() ?? 0)) ms, \(total) matches, first \(reason)   \(request)")
            // The 50 ms target applies to the release build (as on the Pi); in the debug build 500 ms like the other paths
            #if DEBUG
            #expect(median < 500, "search \(name): \(median) ms")
            #else
            #expect(median < 50, "search \(name): \(median) ms")
            #endif
        }
        return r
    }

    /// Cost of the media lock (list 15 item 3): per media request, read the token's profile and, with an
    /// age rating, check whether the file is visible. HLS segments take the same path.
    /// Range 0-1023 of a 1 MiB file, 200 requests each over one connection; plus the check alone
    /// in process (without HTTP).
    static func mediaLock(_ u: HTTPTests.Environment) async throws -> [String] {
        let k = u.services.catalog, z = u.services.access
        let file = try #require(try k.db.withLock { () throws -> Int64? in
            let s = try k.db.instruction("SELECT id FROM file WHERE path LIKE '%Measurement%'")
            return try s.line() ? s.number(0) : nil
        })
        let tv = try z.deviceCreate(name: "Load TV", kind: "tv", platform: "tvos", client: "", now: Posix.now)
        let (tvToken, tvSecret, _) = try z.createAfterPairing(name: "Load TV", device: tv.number, now: Posix.now)
        guard case let .ok(fsk) = try k.profileCreate(ProfileCreation(name: "Load FSK 18", fsk: 18, showWithoutFsk: true), now: Posix.now) else {
            Issue.record("profile"); return []
        }
        let path = "/api/v2/files/\(Catalog.fileId(file))/stream"
        var r: [String] = ["Media lock (range 0-1023, 200 requests per case, one connection):"]
        let without = try await Self.miss(u, path, times: 200, token: tvSecret, extra: ["-r", "0-1023"], status: "206")
        r.append(Self.line(MeasurementRun(name: "  default profile without FSK", path: path, times: without)))
        try z.profileChoose(tvToken, fsk.number)
        let with = try await Self.miss(u, path, times: 200, token: tvSecret, extra: ["-r", "0-1023"], status: "206")
        r.append(Self.line(MeasurementRun(name: "  profile with FSK 18", path: path, times: with)))
        // In process: the same check as `RequestHandler.approved`
        func check(_ n: Int) throws -> Double {
            let t0 = Date()
            for _ in 0..<n {
                let p = try k.effectiveProfile(try z.profileNumber(tvToken))
                if !p.seesEverything { _ = try k.sees(p, variant: file) }
            }
            return Date().timeIntervalSince(t0) * 1_000_000 / Double(n)
        }
        let withUs = try check(2000)
        try z.profileChoose(tvToken, nil)
        let withoutUs = try check(2000)
        r.append("  check in process per request: without FSK \(Int(withoutUs.rounded())) us, with FSK \(Int(withUs.rounded())) us (\(try k.db.withLock { try k.lines().count }) titles)")
        _ = try k.profileDelete(fsk.number)
        return r
    }

    /// Paths since 0.1.0 (server session 24, brief 18 item 3): every tenth title as a DVD original
    /// (ISO, MPEG-2), every 25th file missing (sidecar only); title list by conversion and availability,
    /// preview of `enqueue`, overview, metrics, export v4, then ingest with 500 moved files.
    static func newWays(_ u: HTTPTests.Environment, source q: String) async throws -> [String] {
        let k = u.services.catalog
        let (dvd, missing) = try k.db.withLock { () throws -> (Int, Int) in
            try k.db.run("""
                UPDATE variant SET kind = 'iso', tech = json_set(coalesce(tech, '{}'), '$.video', json('{"codec":"mpeg2","width":720,"height":576,"hdr":[]}'), '$.duration', 2700)
                WHERE role = 'original' AND title % 10 = 0
                """)
            let d = k.db.changedLines
            try k.db.run("UPDATE file SET missing = \(Posix.now) WHERE id % 25 = 0")
            return (d, k.db.changedLines)
        }
        k.forget()
        var r = ["New paths (\(dvd) DVD originals, \(missing) missing files):"]
        let cases: [(String, String, [String])] = [
            ("titles conversion=possible (cold)", "/api/v2/titles?conversion=possible&limit=50", []),
            ("titles conversion=possible", "/api/v2/titles?conversion=possible&limit=50", []),
            ("titles available=false", "/api/v2/titles?available=false&limit=50", []),
            ("titles available=true, page 50", "/api/v2/titles?available=true&limit=50&after=s2500", []),
            ("enqueue?probe=1", "/api/v2/jobs/enqueue?probe=1", ["-X", "POST"]),
            ("jobs/overview", "/api/v2/jobs/overview", []),
            ("metrics", "/api/v2/metrics", []),
            ("health", "/api/v2/health", []),
            ("export (v4)", "/api/v2/export", []),
        ]
        for (i, f) in cases.enumerated() {
            let times = i == 0 ? 1 : f.1.contains("export") || f.1.contains("enqueue") ? 5 : 15
            r.append(Self.line(MeasurementRun(name: "  " + f.0, path: f.1, times: try await Self.miss(u, f.1, times: times, extra: f.2))))
        }
        let enq = try await HTTPTests.curl(u, "/api/v2/jobs/enqueue?probe=1", ["-X", "POST"])
        let e = try HTTPTests.decoder.decode(EnqueueResult.self, from: Data(enq.body))
        r.append("  enqueue?probe=1: \(e.message)")
        #expect(e.probe && e.possible > 0 && e.new > 0)
        // Preview creates nothing
        #expect(try k.db.withLock { () throws -> Int64 in
            let s = try k.db.instruction("SELECT count(*) FROM job")
            return try s.line() ? s.number(0) : -1
        } == 0)
        do { _ = try k.export(access: nil, source: nil, now: Posix.now).text() } catch {
            Issue.record("Export: \(error)")
        }
        let ex = try await HTTPTests.curl(u, "/api/v2/export")
        let exo = try JSONSerialization.jsonObject(with: Data(ex.body)) as? [String: Any]
        r.append("  export: \(ex.body.count / 1024) KiB, version \(exo?["version"] ?? "?")")
        let m = try await HTTPTests.curl(u, "/api/v2/metrics")
        r.append("  metrics: \(m.body.count) bytes, \(String(decoding: m.body, as: UTF8.self).split(separator: "\n").filter { !$0.hasPrefix("#") }.count) values")

        // Ingest: without changes, then 500 files moved to a new folder (header checksum per size)
        var t0 = Date()
        let quiet = try await k.ingest(Catalog.sources(off: [q]))
        r.append("  ingest without changes (\(quiet.total) files, \(quiet.againPresent) back again): \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        try FileManager.default.moveItem(atPath: q + "/movies/3", toPath: q + "/movies/3-moved")
        t0 = Date()
        let move = try await k.ingest(Catalog.sources(off: [q]))
        r.append("  ingest with 500 moved files: \(Int(Date().timeIntervalSince(t0) * 1000)) ms, \(move.moved) moved, \(move.titleNew) new titles, \(move.titleRemoved) removed")
        #expect(move.moved == 500 && move.titleNew == 0 && move.titleRemoved == 0)
        return r
    }

    @Test func tenThousandTitle() async throws {
        var report: [String] = []
        let start = Date()
        var sourceFolder = ""
        try await HTTPTests.withServer(source: { q in
            sourceFolder = q
            try Self.source(q)
            report.append("files created: \(Self.movies + Self.series * Self.episodes) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        }, adjust: { d, _ in
            let t0 = Date()
            let n = try Self.metadata(d.catalog)
            report.append("metadata for \(n) titles written in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        }) { u in
            report.insert("ingest until server start (everything): \(Int(Date().timeIntervalSince(start) * 1000)) ms", at: 0)
            let k = u.services.catalog
            let total = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).total ?? 0
            #expect(total >= Self.movies + Self.series * Self.episodes)
            let series = try #require(try k.series(limit: 1, fromPoint: 0, reachable: [:]).items.first?.id)
            // Measure the cold list (empty cache) separately
            k.forget()
            var cases: [(String, String)] = [
                ("titles, first page (cold)", "/api/v2/titles?limit=50"),
                ("titles, first page", "/api/v2/titles?limit=50"),
                ("titles, page 100", "/api/v2/titles?limit=50&after=s5000"),
                ("titles, limit 500", "/api/v2/titles?limit=500"),
                ("search one word", "/api/v2/titles?search=spiegel&limit=50"),  // language-check: german-data
                ("search two words + year", "/api/v2/titles?search=winter%20stern%201980&limit=50"),  // language-check: german-data
                ("search typo", "/api/v2/titles?search=spigel&limit=50"),
                ("search cast", "/api/v2/titles?search=darstellerin%2042&limit=50"),  // language-check: german-data
                ("filter genre", "/api/v2/titles?genre=Q471839&limit=50"),
                ("filter genre+year+fsk", "/api/v2/titles?genre=Thriller&year_from=1980&year_to=1999&fsk=12&limit=50"),
                ("sort year descending", "/api/v2/titles?sort=year&descending=true&limit=50"),
                ("sort runtime", "/api/v2/titles?sort=runtime&limit=50"),
                ("search + genre + sort", "/api/v2/titles?search=nacht&genre=Q130232&sort=year&limit=50"),  // language-check: german-data
                ("kind episode", "/api/v2/titles?kind=episode&limit=50"),
                ("series", "/api/v2/series?limit=50"),
                ("series episodes", "/api/v2/series/\(series)/episodes"),
                ("genres", "/api/v2/genres"),
                ("review", "/api/v2/review?limit=50"),
            ]
            var measurements: [MeasurementRun] = []
            let first = try await Self.miss(u, cases[0].1, times: 1)
            measurements.append(MeasurementRun(name: cases[0].0, path: cases[0].1, times: first))
            cases.removeFirst()
            for (name, path) in cases {
                measurements.append(MeasurementRun(name: name, path: path, times: try await Self.miss(u, path)))
            }
            // After a change (cache discarded): first request cold again
            k.forget()
            measurements.append(MeasurementRun(name: "titles after a change (cold)", path: "/api/v2/titles?limit=50", times: try await Self.miss(u, "/api/v2/titles?limit=50", times: 1)))
            // Since server session 12: an identity change or a metadata batch replaces only the
            // affected lines (linesRenew), the next list stays warm.
            let lines = try k.db.withLock { try k.lines() }
            let one = lines[lines.count / 2].id
            var t0 = Date()
            _ = try k.identityChange(one, IdentityChange(title: "Load test renamed"), ifEqual: nil, from: "load", now: 1)
            report.append("identity change with line renewal: \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            measurements.append(MeasurementRun(name: "titles after identity change", path: "/api/v2/titles?limit=50", times: try await Self.miss(u, "/api/v2/titles?limit=50", times: 1)))
            t0 = Date()
            k.forget(title: lines.prefix(50).map(\.id))
            report.append("renew 50 lines (metadata batch): \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            measurements.append(MeasurementRun(name: "titles after metadata batch", path: "/api/v2/titles?limit=50", times: try await Self.miss(u, "/api/v2/titles?limit=50", times: 1)))
            #expect(try k.titleSearch(search: "load test renamed", status: [], kind: nil, series: nil, limit: 1, fromPoint: 0, reachable: [:]).items.first?.id == Catalog.titleId(one))
            report += try await Self.mediaLock(u)
            report += try await Self.newWays(u, source: sourceFolder)
            report += measurements.map(Self.line)
            report += try Self.structure(k)
            report += try Self.searchTimes(k)
            let file = NSTemporaryDirectory() + "cinevia-loadtest.txt"
            try (report.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8)
            print("LOADTEST\n" + report.joined(separator: "\n"))
            // Limits for the debug build on the Mac: every warm request under 500 ms median
            for m in measurements.dropFirst() where m.times.count > 1 {
                #expect(m.times.sorted()[m.times.count / 2] < 500, "\(m.name)")
            }
        }
    }
}
