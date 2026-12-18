import CineviaProtocol
import Foundation
import Logging
import Testing
@testable import cinevia_server

/// Sparing the SD card (server session 42, brief 36 item 3; docs/operations.md "What the Pi writes"): audit log
/// in sections with a retention period and a size limit, playback progress bundled, `last_used` at most hourly,
/// counters `cinevia_write_*`.
@Suite("What the server writes", .timeLimit(.minutes(3)))
struct WriteTests {
    // MARK: Audit

    static func files(_ v: String) -> [String] { Posix.items(v).filter { $0.hasPrefix("audit") }.sorted() }

    @Test func sectionName() {
        let n = Audit.sectionName(to: 1_794_389_400, lines: 412)
        #expect(n == "audit-20261111T093000Z-412.jsonl", "\(n)")
        #expect(Audit.section(n, bytes: 7) == Audit.Segment(name: n, to: 1_794_389_400, lines: 412, bytes: 7))
        for wrong in ["audit.jsonl", "audit-20261111T093000Z.jsonl", "audit-2026-412.jsonl", "audit-20261111T093000Z-x.jsonl", "catalog-20261111T093000Z-1.jsonl"] {
            #expect(Audit.section(wrong, bytes: 0) == nil, "\(wrong)")
        }
        let g = Audit.Limits()
        #expect(g.days == 90 && g.bytes == 50 << 20, "default 90 days or 50 MB")
        #expect(g.sectionBytes == (50 << 20) / 16 && g.sectionSeconds == 90 * 86400 / 12)
    }

    /// Only append, never rewrite; a full section is renamed; above the limit the oldest one is dropped.
    @Test func auditLimitAfterSize() async throws {
        try await withTempDirectory { v in
            let path = v + "/audit.jsonl"
            let g = Audit.Limits(days: 0, bytes: 256 << 10)   // sections of 64 KiB, at most 256 KiB
            let a = Audit(path: path, keep: 50, limits: g)
            let text = String(repeating: "x", count: 900)
            let base: Int64 = 1_794_000_000
            for i in 1...600 { a.writeFile("request_limit", from: "tok-1", target: "n-\(i)", text, now: base + Int64(i)) }
            let d = Self.files(v)
            let b = a.allocation
            #expect(d.count >= 3 && d.first == "audit-" + d.first!.dropFirst(6), "\(d)")
            #expect(b.bytes <= g.bytes && b.bytes > g.bytes / 2, "used \(b.bytes) of \(g.bytes)")
            #expect(b.items < 600 && b.items >= 50, "the oldest sections are gone: \(b.items)")
            let sum = try d.reduce(0) { $0 + (try FileManager.default.attributesOfItem(atPath: v + "/" + $1)[.size] as? Int ?? 0) }
            #expect(Int64(sum) == b.bytes, "counted \(b.bytes), on disk \(sum)")
            // every section names its line count in its name and is at most one entry above the section size
            for n in d where n != "audit.jsonl" {
                let fromPoint = try #require(Audit.section(n, bytes: 0))
                let lines = try String(contentsOfFile: v + "/" + n, encoding: .utf8).split(separator: "\n").count
                #expect(lines == fromPoint.lines && fromPoint.lines > 0 && fromPoint.lines < 80, "\(n): \(lines)")
                #expect(try FileManager.default.attributesOfItem(atPath: v + "/" + n)[.posixPermissions] as? Int == 0o600)
            }
            // Paging: the newest from memory, older ones from the sections, down to the oldest that still exists
            var all: [String] = [], before: Int?
            repeat {
                let s = a.page(limit: 40, before: before)
                all += s.items.compactMap(\.target)
                before = s.next
            } while before != nil
            #expect(all.count == b.items && all.first == "n-600", "\(all.count) of \(b.items)")
            #expect(all == (0..<all.count).map { "n-\(600 - $0)" }, "descending without gaps down to \(all.last ?? "-")")
            // Restart: same inventory, same pages
            let new = Audit(path: path, keep: 50, limits: g)
            #expect(new.allocation.items == b.items && new.allocation.bytes == b.bytes)
            #expect(new.items(limit: 3).map(\.target) == ["n-600", "n-599", "n-598"])
            let deep = new.page(limit: 5, before: new.page(limit: 60, before: nil).next)
            #expect(deep.items.map(\.target) == ["n-540", "n-539", "n-538", "n-537", "n-536"], "\(deep.items.map(\.target))")
        }
    }

    /// Retention: sections whose last entry is older than `days` are dropped, even without a new entry.
    @Test func auditDeadlineAfterDays() async throws {
        try await withTempDirectory { v in
            let path = v + "/audit.jsonl"
            let g = Audit.Limits(days: 90, bytes: 0)   // a section after 7.5 days
            let day: Int64 = 86400, start: Int64 = 1_794_000_000
            let a = Audit(path: path, limits: g, now: start)
            for t in 0..<120 { a.writeFile("backup", from: "server", "Day \(t)", now: start + Int64(t) * day) }
            let sections = Audit.sections(in: v)
            #expect(sections.count >= 10, "\(sections.map(\.name))")
            // nothing is older than 90 days plus one section, nothing younger is missing
            let texts = a.page(limit: 500, before: nil).items.map(\.text)
            let oldest = try #require(texts.last.flatMap { Int($0.dropFirst(4)) })
            #expect(texts.first == "Day 119" && oldest <= 119 - 90 && oldest >= 119 - 90 - 8, "oldest entry: day \(oldest)")
            #expect(texts.count == 119 - oldest + 1, "without gaps")
            // a year later, without a new entry: cleanup removes all closed sections
            a.cleanup(now: start + 500 * day)
            #expect(Audit.sections(in: v).isEmpty, "\(Self.files(v))")
            // a clock that is not set (1970) deletes nothing
            let b = Audit(path: v + "/two/audit.jsonl", limits: g, now: 100)
            try FileManager.default.createDirectory(atPath: v + "/two", withIntermediateDirectories: true)
            for t in 0..<20 { b.writeFile("x", from: "server", "\(t)", now: 100 + Int64(t) * 10 * day) }
            #expect(b.allocation.items == 20)
        }
    }

    /// A file of the previous version (up to 2000 lines, a ring buffer) continues as the first section.
    @Test func auditOldFile() async throws {
        try await withTempDirectory { v in
            let path = v + "/audit.jsonl"
            // Times relative to the clock: a fixed point in time (formerly 2026-11-06) becomes a section itself after
            // 7.5 days (90 days / 12), and the test failed from 2026-11-14 on (server session 60)
            let base = Posix.now - 3600
            let lines = (1...30).map { String(decoding: JSON.encode(AuditItem(time: TimeFormat.iso(base + Int64($0)), kind: "token_created", from: "tok-1", target: "old-\($0)", text: "x")), as: UTF8.self) }
            try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
            let a = Audit(path: path, keep: 10)
            #expect(a.allocation.items == 30 && a.items(limit: 2).map(\.target) == ["old-30", "old-29"])
            a.writeFile("token_created", from: "tok-1", target: "new-1", "x")
            let s = a.page(limit: 100, before: nil)
            #expect(s.items.count == 31 && s.items.first?.target == "new-1" && s.items.last?.target == "old-1" && s.next == nil)
            #expect(Self.files(v) == ["audit.jsonl"], "small and young: no section")
        }
    }

    // MARK: Counters

    @Test func targetsAndProcess() {
        let z = WriteCounter()
        #expect(z.target(forValue: "/var/lib/cinevia/catalog.sqlite") == .source, "without a data directory everything is source")
        z.dataDirectory("/var/lib/cinevia")
        #expect(z.target(forValue: "/var/lib/cinevia/update/snapshot.json") == .snapshot)
        #expect(z.target(forValue: "/var/lib/cinevia/settings.json") == .snapshot)
        #expect(z.target(forValue: "/var/lib/cinevia/images/tit-1-poster.jpg") == .store)
        #expect(z.target(forValue: "/var/lib/cinevia/subtitles/from/x.index") == .store)
        #expect(z.target(forValue: "/var/lib/cinevia/backups/2026-11-11/snapshot.json") == .backup)
        #expect(z.target(forValue: "/var/lib/cinevia/audit.jsonl") == .audit)
        #expect(z.target(forValue: "/srv/cinevia/Movies/Heat (1995).cinevia.json") == .source)
        #expect(z.target(forValue: "/var/lib/cinevia-other/x") == .source)
        z.count(.snapshot, bytes: 100)
        z.file("/var/lib/cinevia/update/snapshot.json", bytes: 50)
        #expect(z.currentSnapshot()[.snapshot] == .init(bytes: 150, flows: 2))
        let io = "rchar: 323934931\nwchar: 323929600\nsyscr: 632687\nsyscw: 632675\nread_bytes: 0\nwrite_bytes: 323932160\ncancelled_write_bytes: 4096\n"
        #expect(WriteCounter.processBytes(io: io) == 323_928_064)
        #expect(WriteCounter.processBytes(io: "write_bytes: 5\ncancelled_write_bytes: 9\n") == 0)
        #expect(WriteCounter.processBytes(io: "not Linux") == nil)
    }

    @Test func metricsText() {
        var a = MeasuredValues.Fetch(version: "0.3.0", runtime: 10)
        a.writeFile = [.catalog: .init(bytes: 8192, flows: 2), .audit: .init(bytes: 300, flows: 2), .log: .init(bytes: 1000, flows: 12)]
        a.writeProcess = 123_456
        a.audit = (items: 42, bytes: 6000, sections: 2, limitBytes: 50 << 20, limitDays: 90)
        a.progress = (pending: 1, reported: 360, runs: 60)
        let t = MeasuredValues.text(MeasuredValues.Status(), a)
        for line in ["cinevia_write_bytes_total{target=\"catalog\"} 8192", "cinevia_write_bytes_total{target=\"audit\"} 300",
                      "cinevia_write_bytes_total{target=\"source\"} 0", "cinevia_write_flows_total{target=\"log\"} 12",
                      "cinevia_write_process_bytes_total 123456", "cinevia_write_progress_reported_total 360",
                      "cinevia_write_progress_runs_total 60", "cinevia_write_progress_pending 1",
                      "cinevia_audit_items 42", "cinevia_audit_bytes 6000", "cinevia_audit_sections 2",
                      "cinevia_audit_limit_bytes 52428800", "cinevia_audit_limit_days 90"] {
            #expect(t.contains(line + "\n"), "\(line) missing")
        }
        #expect(WriteCounter.Target.allCases.allSatisfy { t.contains("cinevia_write_bytes_total{target=\"\($0.rawValue)\"}") })
    }

    @Test func logCounts() {
        let before = WriteCounter.shared.currentSnapshot()[.log] ?? .init()
        var h = StreamLogHandler.standardError(label: "x")
        h.logLevel = .critical
        var z = CountingLogHandler(h, label: "test.write")
        #expect(z.logLevel == .critical)
        z.logLevel = .info
        #expect(z.logLevel == .info && z.inner.logLevel == .info)
        let after = WriteCounter.shared.currentSnapshot()[.log] ?? .init()
        #expect(after.bytes >= before.bytes)
        let text = JournalLogHandler.lines(.info, "Hello", [:])
        #expect(text == "<6>Hello\n")
    }

    // MARK: Playback progress bundled

    /// Title numbers of the test server.
    static func title(_ u: HTTPTests.Environment) async throws -> [Int64] {
        let l = try JSON.decode(Listing<TitleSummary>.self, try await HTTPTests.curl(u, "/api/v2/titles?limit=10").body)
        return l.items.compactMap { AccessGrant.number($0.id, prefix: "tit-") }
    }

    /// Half an hour of playback, one progress report every ten seconds: with bundling 26 write runs instead of 180,
    /// and far fewer pages in the database. Reads still always see the newest.
    @Test func progressBundled() async throws {
        try await HTTPTests.withServer { u in
            let k = u.services.catalog
            let t = try #require(try await Self.title(u).first)
            let profile = try k.effectiveProfile(nil).number
            func run(seconds: Double, fromPoint: Int64) throws -> (runs: UInt64, pages: UInt64) {
                k.progressSaveSeconds = seconds
                try k.progressSave()
                let (l0, s0) = (k.progressStatus.runs, k.db.written().pages)
                for i in 0..<180 {
                    let time = fromPoint + Int64(i) * 10
                    let e = try k.progressSet(title: t, profile: profile, ProgressMessage(position: Double(i) * 10, duration: 7200, changedAt: TimeFormat.iso(time)),
                                                    changed: time, variant: nil, device: nil, clock: Double(time))
                    guard case let .saved(f) = e else { Issue.record("\(e)"); break }
                    #expect(f.position == Double(i) * 10)
                    // the newest progress applies immediately, even if it is not in the database yet
                    if i % 37 == 0 { #expect(try k.progress(title: t, profile: profile)?.position == Double(i) * 10) }
                }
                try k.progressSave()
                return (k.progressStatus.runs - l0, k.db.written().pages - s0)
            }
            let immediately = try run(seconds: 0, fromPoint: 1_794_000_000)
            let bundled = try run(seconds: 60, fromPoint: 1_794_010_000)
            #expect(immediately.runs == 180, "\(immediately)")
            // the run happens on the report with which the oldest has waited 60 s: one per seven reports
            #expect(bundled.runs >= 25 && bundled.runs <= 27, "about one every 70 s plus the last: \(bundled)")
            #expect(bundled.pages * 4 <= immediately.pages, "pages immediately \(immediately.pages), bundled \(bundled.pages)")
            #expect(k.progressStatus.pending == 0)
            #expect(try k.progress(title: t, profile: profile)?.position == 1790)
        }
    }

    @Test func progressRules() async throws {
        try await HTTPTests.withServer { u in
            let k = u.services.catalog
            k.progressSaveSeconds = 60
            let title = try await Self.title(u)
            let a = try #require(title.first), b = try #require(title.dropFirst().first)
            let p = try k.effectiveProfile(nil).number
            func set(_ t: Int64, _ position: Double, _ time: Int64, watched: Bool? = nil, clock: Double) throws -> Catalog.ProgressSet {
                try k.progressSet(title: t, profile: p, ProgressMessage(position: position, duration: 1000, watched: watched, changedAt: TimeFormat.iso(time)),
                                        changed: time, variant: nil, device: nil, clock: clock)
            }
            let l0 = k.progressStatus.runs
            _ = try set(a, 10, 100, clock: 0)
            _ = try set(b, 20, 100, clock: 5)
            _ = try set(a, 30, 110, clock: 10)
            #expect(k.progressStatus.pending == 2 && k.progressStatus.runs == l0, "two titles pending, nothing written")
            // an older progress loses against the pending one
            guard case let .stale(x) = try set(a, 5, 105, clock: 11) else { Issue.record("older progress accepted"); return }
            #expect(x.position == 30)
            // the timer only writes once the oldest has waited 60 s
            #expect(try k.progressSave(ifDue: true, clock: 59) == 0)
            #expect(try k.progressSave(ifDue: true, clock: 60) == 2)
            #expect(k.progressStatus.pending == 0 && k.progressStatus.runs == l0 + 1)
            // watched changes: straight into the database
            _ = try set(a, 40, 120, clock: 70)
            #expect(k.progressStatus.pending == 1)
            _ = try set(a, 990, 130, watched: true, clock: 75)
            #expect(k.progressStatus.pending == 0 && k.progressStatus.runs == l0 + 2)
            // the list reads the table: anything pending is written there first (database groundwork)
            _ = try set(b, 500, 140, clock: 80)
            #expect(k.progressStatus.pending == 1)
            let list = try k.progressUpdates(watched: nil, profile: p, limit: 10, fromPoint: 0)
            #expect(list.items.first { $0.titleId == "tit-\(b)" }?.position == 500 && k.progressStatus.pending == 0)
            _ = try set(b, 510, 150, clock: 90)
            #expect(k.progressStatus.pending == 1)
            // deleting also removes the pending one
            #expect(try k.progressDelete(title: b, profile: p))
            #expect(try k.progress(title: b, profile: p) == nil && k.progressStatus.pending == 0)
            // before shutdown (SIGTERM) and before a backup: everything pending into the database
            _ = try set(a, 995, 160, watched: true, clock: 100)
            #expect(k.progressStatus.pending == 1)
            #expect(try k.progressSave() == 1 && k.progressStatus.pending == 0)
        }
    }

    /// Over HTTP: reported progress is readable immediately; the metrics show reports, runs and write targets.
    @Test func progressAndMetricsOverHTTP() async throws {
        try await HTTPTests.withServer(adjust: { d, v in
            d.catalog.progressSaveSeconds = 60
            d.audit = Audit(path: v + "/audit.jsonl")
        }) { u in
            let title = try #require(try JSON.decode(Listing<TitleSummary>.self, try await HTTPTests.curl(u, "/api/v2/titles?limit=1").body).items.first)
            for i in 1...5 {
                let body = #"{"position":\#(i * 10),"duration":3000,"changed_at":"\#(TimeFormat.iso(Posix.now + Int64(i)))"}"#
                let r = try await HTTPTests.curl(u, "/api/v2/progress/\(title.id)", ["-X", "PUT", "-H", "content-type: application/json", "-d", body])
                #expect(r.status == 200, "\(String(decoding: r.body, as: UTF8.self))")
            }
            let f = try JSON.decode(PlaybackProgress.self, try await HTTPTests.curl(u, "/api/v2/progress/\(title.id)").body)
            #expect(f.position == 50)
            u.services.audit.writeFile("token_created", from: "test", "for the metrics")
            let m = String(decoding: try await HTTPTests.curl(u, "/api/v2/metrics").body, as: UTF8.self)
            func value(_ name: String) -> Int? { m.split(separator: "\n").first { $0.hasPrefix(name + " ") }.flatMap { Int($0.dropFirst(name.count + 1)) } }
            #expect(value("cinevia_write_progress_reported_total") == 5 && value("cinevia_write_progress_runs_total") == 0
                && value("cinevia_write_progress_pending") == 1, "\(m.split(separator: "\n").filter { $0.contains("progress") })")
            #expect((value("cinevia_write_bytes_total{target=\"catalog\"}") ?? 0) > 0 && (value("cinevia_write_bytes_total{target=\"access\"}") ?? 0) > 0)
            #expect(value("cinevia_audit_items") == 1 && (value("cinevia_audit_bytes") ?? 0) > 50 && value("cinevia_audit_limit_days") == 90)
            // the "continue watching" list shows the progress and writes it along the way
            let l = try JSON.decode(Listing<PlaybackProgress>.self, try await HTTPTests.curl(u, "/api/v2/progress").body)
            #expect(l.items.first?.position == 50 && u.services.catalog.progressStatus.pending == 0)
        }
    }

    // MARK: Ingest without change

    /// An ingest that finds nothing to change writes nothing to the database (formerly: every row of the table
    /// `file` on every run, every ten minutes). Every change works as always.
    @Test func ingestWithoutChangeWritesNothing() async throws {
        try await HTTPTests.withServer { u in
            let k = u.services.catalog
            let source = u.base + "/source"
            let sources = Catalog.sources(off: [source])
            func title() async throws -> Title {
                let earliest = try #require(try JSON.decode(Listing<TitleSummary>.self, try await HTTPTests.curl(u, "/api/v2/titles?limit=1").body).items.first)
                return try JSON.decode(Title.self, try await HTTPTests.curl(u, "/api/v2/titles/\(earliest.id)").body)
            }
            _ = try await k.ingest(sources)   // whatever the first run after startup still catches up on
            let before = try await title()
            let pages = k.db.written().pages, without = k.db.withLock { k.ingestWithoutWrite }
            try await Task.sleep(for: .milliseconds(1100))
            var e = try await k.ingest(sources)
            #expect(e.total == 3 && e.new == 0 && e.changed == 0 && e.removed == 0, "\(e)")
            e = try await k.ingest(sources)
            #expect(k.db.written().pages == pages, "two runs without change: \(k.db.written().pages - pages) pages written")
            #expect(k.db.withLock { k.ingestWithoutWrite } == without + 2)
            // `last_seen` still names the last run
            let after = try await title()
            let old = try #require(before.variants.first?.locations.first?.lastSeen.flatMap(TimeFormat.fromISO))
            let new = try #require(after.variants.first?.locations.first?.lastSeen.flatMap(TimeFormat.fromISO))
            #expect(new > old, "last_seen \(old) -> \(new)")
            #expect(after.id == before.id && after.variants.map(\.id) == before.variants.map(\.id))
            // changed: as always
            try writeFile(source + "/klein.mkv", (0..<1200).map { UInt8($0 % 251) })
            e = try await k.ingest(sources)
            #expect(e.changed == 1 && k.db.written().pages > pages, "\(e)")
            // new and removed: as always
            try writeFile(source + "/added.mkv", [1, 2, 3])
            e = try await k.ingest(sources)
            #expect(e.new == 1 && e.total == 4, "\(e)")
            try FileManager.default.removeItem(atPath: source + "/added.mkv")
            e = try await k.ingest(sources)
            #expect(e.removed == 1 && e.total == 3, "\(e)")
            // and afterwards again without writing
            let s2 = k.db.written().pages
            _ = try await k.ingest(sources)
            e = try await k.ingest(sources)
            #expect(e.total == 3 && k.db.written().pages == s2, "after the changes: \(k.db.written().pages - s2) pages")
            // only a subfolder with nothing in it: nothing changed, nothing written
            try FileManager.default.createDirectory(atPath: source + "/empty", withIntermediateDirectories: true)
            let s3 = k.db.written().pages
            _ = try await k.ingest(sources, only: try #require(sources.first), subfolder: "empty")
            #expect(k.db.written().pages == s3)
        }
    }

    // MARK: Token last used

    /// In memory accurate to the minute, in the database at most once per hour.
    @Test func tokenLastUsedHourly() async throws {
        try await withTempDirectory { v in
            let z = try AccessGrant(path: v + "/access.sqlite")
            let (t, secret) = try z.create(name: "Converter", permissions: [.read], now: 1000)
            func onDisk() throws -> Int64? { try AccessGrant(path: v + "/access.sqlite").tokens().first { $0.number == t.number }?.lastUsed }
            #expect(try z.check(secret, now: 2000)?.lastUsed == 2000)
            #expect(try onDisk() == 2000, "the first use is there right away")
            let pages = z.db.written().pages
            // one request per minute for an hour (a converter asks constantly)
            for m in 1..<60 { #expect(try z.check(secret, now: 2000 + Int64(m) * 61)?.lastUsed == 2000 + Int64(m) * 61) }
            #expect(z.db.written().pages == pages, "no page written during the hour")
            #expect(try onDisk() == 2000)
            #expect(try z.tokens().first { $0.number == t.number }?.lastUsed == 2000 + 59 * 61, "the list shows the exact value")
            // after an hour, once again

            #expect(try z.check(secret, now: 2000 + 3600 + 61)?.lastUsed == 5661)
            #expect(try onDisk() == 5661 && z.db.written().pages > pages)
        }
    }
}
