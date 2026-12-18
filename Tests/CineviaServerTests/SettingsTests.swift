import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// `GET/PATCH /settings`, limits for `convert_video` and `GET /jobs/overview`
/// (server session 19, brief 13 step 1).
@Suite("Settings and overview", .serialized, .timeLimit(.minutes(3)))
struct SettingsTests {
    typealias H = HTTPTests

    /// Waiting (or otherwise set) `convert_video` with `duration` seconds of movie.
    @discardableResult
    static func video(_ k: Catalog, title: Int64 = 1, status: String = "waiting", duration: Double = 3600, created: Int64 = 1_700_000_000,
                      started: Int64? = nil, finished: Int64? = nil, remainingTime: Int64? = nil) throws -> Int64 {
        let creation = #"{"kind":"convert_video","title_id":"tit-\#(title)","target":{"video":"h264","container":"mkv"},"parameter":{"duration":\#(duration)}}"#
        let s = try k.db.instruction("""
            INSERT INTO job (kind, status, title, variant, creation, created, started, finished, remaining_time, deadline_to)
            VALUES ('convert_video', ?, ?, 0, ?, ?, ?, ?, ?, ?)
            """)
        s.bindTo(1, status); s.bindTo(2, title); s.bindTo(3, creation); s.bindTo(4, created); s.bindTo(5, started); s.bindTo(6, finished)
        s.bindTo(7, remainingTime); s.bindTo(8, status == "running" ? Int64(4_000_000_000) : nil)
        try s.done()
        return k.db.lastLine
    }

    static let supports = JobClaim.Can(video: [.h264])

    static func claim(_ k: Catalog, now: Int64) throws -> Job? {
        try k.jobClaim(supports: supports, deadline: 600, editor: "test", token: 1, now: now)
    }

    @Test func storeAndOrigin() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/catalog.sqlite")
            var conf = Configuration()
            conf.conversionNightWindow = "23:00-06:30"
            let path = v + "/settings.json"
            let a = SettingsStore(configuration: conf, fromFile: ["conversionNightWindow"], path: path, catalog: k)
            var e = a.readFile()
            #expect(e.conversionNightWindow == "23:00-06:30" && e.conversionOrder == "continue_watching" && e.conversionConcurrent == nil)
            #expect(e.origin["conversion_night_window"] == "configuration" && e.origin["conversion_concurrent"] == "standard")
            #expect(e.nightWindowOpen != nil && k.conversionNightWindow == NightWindow("23:00-06:30"))

            // Set: catalog immediately, file in the data folder
            var g = try a.applyChange(SettingsChange(conversionNightWindow: .set("01:00-05:00"), conversionConcurrent: .set(1),
                                                         conversionsPerDay: .set(3)))
            #expect(g == ["conversion_night_window", "conversion_concurrent", "conversion_per_day"])
            #expect(k.conversionNightWindow == NightWindow("01:00-05:00") && k.conversionConcurrent == 1 && k.conversionsPerDay == 3)
            #expect(FileManager.default.fileExists(atPath: path))
            // Same again: nothing changed
            g = try a.applyChange(SettingsChange(conversionConcurrent: .set(1)))
            #expect(g.isEmpty)
            // null switches off, even against the configuration
            g = try a.applyChange(SettingsChange(conversionNightWindow: .delete))
            #expect(g == ["conversion_night_window"] && k.conversionNightWindow == nil)
            e = a.readFile()
            #expect(e.conversionNightWindow == nil && e.origin["conversion_night_window"] == "api" && e.nightWindowOpen == nil)

            // Restart: settings.json takes precedence over configuration.json
            let k2 = try Catalog(path: v + "/catalog2.sqlite")
            let b = SettingsStore(configuration: conf, fromFile: ["conversionNightWindow"], path: path, catalog: k2)
            #expect(b.readFile() == e)
            #expect(k2.conversionNightWindow == nil && k2.conversionConcurrent == 1 && k2.conversionsPerDay == 3)

            // Invalid: nothing applied
            for x in [SettingsChange(conversionNightWindow: .set("evenings")), SettingsChange(conversionOrder: "shuffle"),
                      SettingsChange(conversionConcurrent: .set(0)), SettingsChange(conversionsPerDay: .set(1001))] {
                #expect(throws: SettingsStore.Problem.self) { try b.applyChange(x) }
            }
            #expect(b.readFile() == e)

            // Reset: file gone, configuration.json again
            g = try b.applyChange(SettingsChange(reset: true))
            #expect(Set(g) == ["conversion_night_window", "conversion_concurrent", "conversion_per_day"])
            #expect(!FileManager.default.fileExists(atPath: path) && k2.conversionNightWindow == NightWindow("23:00-06:30"))
            #expect(b.readFile().origin.values.allSatisfy { $0 != "api" })
        }
    }

    @Test func concurrentAndDayLimit() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/catalog.sqlite")
            let now: Int64 = 1_800_000_000
            for t in 1...4 { try Self.video(k, title: Int64(t), created: now - 100 + Int64(t)) }
            k.conversionSet(nightWindow: nil, order: "created", concurrent: 1, perDay: 2)
            let a1 = try #require(try Self.claim(k, now: now))
            #expect(try Self.claim(k, now: now + 1) == nil)
            let w = try k.jobs(status: [.waiting], kind: nil, limit: 10, fromPoint: 0, now: now + 1).items
            #expect(w.count == 3 && w.allSatisfy { $0.messageCode == "waiting_on_concurrent" } && w.contains { $0.space == 1 })
            // Two concurrent: the second may, the third hits the day limit (2 per day)
            k.conversionSet(nightWindow: nil, order: "created", concurrent: 2, perDay: 2)
            #expect(try Self.claim(k, now: now + 2) != nil)
            try k.db.run("UPDATE job SET status = 'done', finished = \(now + 3) WHERE id = \(AccessGrant.number(a1.id, prefix: "job-")!)")
            #expect(try Self.claim(k, now: now + 4) == nil)
            let w2 = try #require(try k.jobs(status: [.waiting], kind: nil, limit: 10, fromPoint: 0, now: now + 4).items.first)
            #expect(w2.messageCode == "waiting_on_day_limit" && w2.messageValues?["per_day"] == .whole(2))
            // An interrupted (already started) job does not count again
            try k.db.run("UPDATE job SET started = \(now - 200_000) WHERE id = 4")
            k.conversionSet(nightWindow: nil, order: "created", concurrent: 3, perDay: 2)
            #expect(try Self.claim(k, now: now + 5)?.id == "job-4")
            // Next day: free again (the running ones missed their deadline and wait again; job 2 was already started)
            #expect(try Self.claim(k, now: now + 86_400)?.id == "job-2")
            #expect(try Self.claim(k, now: now + 86_401)?.id == "job-3")
            // Without limits as before
            try Self.video(k, title: 9, created: now)
            k.conversionSet(nightWindow: nil, order: "created", concurrent: nil, perDay: nil)
            #expect(try Self.claim(k, now: now + 86_402) != nil)
        }
    }

    @Test func startOfDayAndWindow() {
        let now: Int64 = 1_800_000_000
        let m = NightWindow.minute(now)
        func window(_ fromPoint: Int, _ length: Int) -> NightWindow {
            NightWindow(Catalog.time((m + fromPoint + 1440) % 1440) + "-" + Catalog.time((m + fromPoint + length + 1440) % 1440))!
        }
        let minute0 = now - now % 60
        // Window begins in 60 min: day (night) began 23 h ago, open in 60 min
        let f = window(60, 120)
        #expect(NightWindow.startOfDay(now, f) == minute0 + 60 * 60 - 86_400)
        #expect(f.nextOpen(now) == minute0 + 3600)
        // Window open for 30 min
        let g = window(-30, 120)
        #expect(g.nextOpen(now) == now && NightWindow.startOfDay(now, g) == minute0 - 1800)
        #expect(NightWindow.startOfDay(now, nil) == minute0 - Int64(m) * 60)
    }

    @Test func overview() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/catalog.sqlite")
            let now: Int64 = 1_800_000_000
            // Measured: 5400 s of movie in 2000 s and 3600 s in 1500 s (2.7 and 2.4), median 2.55
            try Self.video(k, title: 1, status: "done", duration: 5400, started: now - 10_000, finished: now - 8000)
            try Self.video(k, title: 2, status: "done", duration: 3600, started: now - 7000, finished: now - 5500)
            try Self.video(k, title: 3, status: "running", duration: 3000, started: now - 100, remainingTime: 900)
            for t in 4...6 { try Self.video(k, title: Int64(t), duration: 2550, created: now - 50 + Int64(t)) }
            k.conversionSet(nightWindow: nil, order: "created", concurrent: 1, perDay: nil)
            var u = try k.jobOverview(now: now, freeSpace: { _ in 5_000_000_000 })
            #expect(u.count == ["done": 2, "running": 1, "waiting": 3] && u.video == u.count)
            #expect(u.speed == 2.55 && u.measured == 2)
            #expect(u.movieSeconds == 3000 + 3 * 2550)   // running one without progress counts in full
            #expect(u.remainingTime.map { Int($0) } == 3900)
            // One slot: the next begins when the running one is done (in 900 s)
            #expect(u.nextStart == TimeFormat.iso(now + 900) && u.waitingOn == "concurrent")
            #expect(u.eta == TimeFormat.iso(now + 900 + 3000))
            #expect(u.runningSince == TimeFormat.iso(now - 100) && u.nextDone == TimeFormat.iso(now + 900))
            #expect(u.startedToday >= 1)
            #expect(u.messageCode == "jobs_overview_time" && u.message.contains("3 waiting") && u.message.contains("at 2.6x real time"))

            // Other kinds (server session 48): a waiting recognize_subtitles and a finished thumbnail append only the
            // open one, the video part stays word for word the same
            for (kind, status) in [("recognize_subtitles", "waiting"), ("thumbnail", "done")] {
                let s = try k.db.instruction("INSERT INTO job (kind, status, title, variant, creation, created) VALUES (?, ?, 1, 0, '{}', ?)")
                s.bindTo(1, kind); s.bindTo(2, status); s.bindTo(3, now - 10)
                try s.done()
            }
            let withOther = try k.jobOverview(now: now, freeSpace: { _ in 5_000_000_000 })
            #expect(withOther.messageCode == "jobs_overview_time_other")
            #expect(withOther.message == u.message + "; other kinds: 1 waiting, 0 running (recognize_subtitles)", "\(withOther.message)")
            #expect(withOther.messageValues?["kinds"] == .list([.text("recognize_subtitles")]) && withOther.messageValues?["other_waiting"] == .whole(1))
            #expect(withOther.video == u.video && withOther.count["waiting"] == 4)
            try k.db.run("DELETE FROM job WHERE kind IN ('recognize_subtitles', 'thumbnail')")

            // Night window in 60 min for 2 h, one conversion per night: starts on three evenings
            let m = NightWindow.minute(now), minute0 = now - now % 60
            let f = Catalog.time((m + 60) % 1440) + "-" + Catalog.time((m + 180) % 1440)
            k.conversionSet(nightWindow: NightWindow(f), order: "created", concurrent: 2, perDay: 1)
            u = try k.jobOverview(now: now, freeSpace: { _ in nil })
            #expect(u.nightWindow == f && u.nightWindowOpen == false && u.waitingOn == "night_window")
            #expect(u.nextStart == TimeFormat.iso(minute0 + 3600))
            #expect(u.eta == TimeFormat.iso(minute0 + 3600 + 2 * 86_400 + 1000))
            #expect(u.perDay == 1 && u.concurrent == 2 && u.freeSpace.isEmpty)
        }
    }

    /// A settings.json saved before 1.0.0-rc.1 with the old name still applies.
    @Test func oldNameInFile() async throws {
        try await withTempDirectory { v in
            let path = v + "/settings.json"
            try Data(#"{"conversions_per_day": 7}"#.utf8).write(to: URL(fileURLWithPath: path))
            let k = try Catalog(path: v + "/catalog.sqlite")
            let a = SettingsStore(configuration: Configuration(), fromFile: [], path: path, catalog: k)
            #expect(k.conversionsPerDay == 7 && a.readFile().origin["conversion_per_day"] == "api")
            let b = SettingsStore(configuration: Configuration(), fromFile: ["conversionPerDay"], path: nil, catalog: k)
            #expect(b.readFile().origin["conversion_per_day"] == "configuration")
        }
    }

    @Test func overHTTP() async throws {
        try await H.withServer { u in
            let a = try await H.curl(u, "/api/v2/settings")
            #expect(a.status == 200)
            let e = try WireProtocol.decoder.decode(ServerSettings.self, from: Data(a.body))
            #expect(e.conversionOrder == "continue_watching" && e.origin["conversion_order"] == "standard")
            let p = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                  "-d", #"{"conversion_night_window": "23:00-06:30", "conversion_concurrent": 1}"#])
            #expect(p.status == 200)
            let n = try WireProtocol.decoder.decode(ServerSettings.self, from: Data(p.body))
            #expect(n.conversionNightWindow == "23:00-06:30" && n.conversionConcurrent == 1 && n.origin["conversion_concurrent"] == "api")
            #expect(u.services.catalog.conversionConcurrent == 1)
            let wrong = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                       "-d", #"{"conversion_order": null}"#])
            #expect(wrong.status == 400)
            let wrong2 = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                        "-d", #"{"conversion_per_day": 0}"#])
            #expect(wrong2.status == 400 && String(decoding: wrong2.body, as: UTF8.self).contains("conversion_per_day"))
            // Unknown field (typo) is 400 instead of silently ignored; fields from GET (origin) may be included
            let tip = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                     "-d", #"{"conversion_concurent": 2}"#])
            #expect(tip.status == 400 && String(decoding: tip.body, as: UTF8.self).contains("conversion_concurent"))
            #expect(u.services.catalog.conversionConcurrent == 1)
            let back = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                        "-d", String(decoding: p.body, as: UTF8.self)])
            #expect(back.status == 200)
            // New name conversion_per_day (1.0.0-rc.1); the old one applies until 1.0.0 with a Deprecation header
            let new = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                    "-d", #"{"conversion_per_day": 4}"#])
            let newText = String(decoding: new.body, as: UTF8.self)
            #expect(new.status == 200 && new.header["deprecation"] == nil)
            #expect(newText.contains(#""conversion_per_day":4"#) && newText.contains(#""conversions_per_day":4"#))
            let old = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                    "-d", #"{"conversions_per_day": 5}"#])
            #expect(old.status == 200 && old.header["deprecation"] == "@1794268800" && u.services.catalog.conversionsPerDay == 5)
            let a2 = try WireProtocol.decoder.decode(ServerSettings.self, from: Data(old.body))
            #expect(a2.conversionsPerDay == 5 && a2.origin["conversion_per_day"] == "api" && a2.origin["conversions_per_day"] == nil)
            let both = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                      "-d", #"{"conversion_per_day": 3, "conversions_per_day": 4}"#])
            #expect(both.status == 400 && u.services.catalog.conversionsPerDay == 5)
            let equal = try await H.curl(u, "/api/v2/settings", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                       "-d", #"{"conversion_per_day": null, "conversions_per_day": null}"#])
            #expect(equal.status == 200 && u.services.catalog.conversionsPerDay == nil)
            let audit = try await H.curl(u, "/api/v2/audit")
            #expect(String(decoding: audit.body, as: UTF8.self).contains("conversion_concurrent=1"))
            // Permissions: read may see the overview, not the settings
            let (_, readFile) = try u.services.access.create(name: "read only", permissions: [.read], now: Posix.now)
            #expect(try await H.curl(u, "/api/v2/settings", ["-H", "Authorization: Bearer \(readFile)"], register: false).status == 403)
            let ue = try await H.curl(u, "/api/v2/jobs/overview", ["-H", "Authorization: Bearer \(readFile)"], register: false)
            #expect(ue.status == 200)
            let x = try WireProtocol.decoder.decode(JobOverview.self, from: Data(ue.body))
            #expect(x.nightWindow == "23:00-06:30" && x.concurrent == 1 && x.nextStart == nil && x.messageCode == "jobs_overview")
        }
    }
}

/// Why DVD titles are missing when enqueueing (brief 13 step 2, difference 174/178/199 on the Pi).
@Suite("Enqueue: skipped", .serialized, .timeLimit(.minutes(2)))
struct SkippedTests {
    @Test func reasons() async throws {
        try await withTempDirectory { v in
            let q = v + "/library"
            try writeFile(q + "/Open (2001).iso", [1, 2, 3])
            try writeFile(q + "/Done (2002).iso", [4, 5, 6])
            try writeFile(q + "/Possible (2003).iso", [7, 8, 9])
            try writeFile(q + "/Recording (2004).mkv", [10, 11])
            try writeFile(q + "/Broken (2005).img", [12])
            #expect(link(q + "/Possible (2003).iso", q + "/copy.img") == 0)
            // Disc image moved: only the sidecar is there (an episode DVD with three titles)
            let identity = Identity(title: "Gone", status: .open, evidence: [], origin: .filename)
            let sc = SidecarPerFile(file: .init(kind: .iso, size: 8_000_000_000, paths: ["Gone S01E01-E03.iso"]),
                                    title: (1...3).map { .init(titleId: "tit-\(90 + $0)", kind: .episode, playlist: "title-\($0)", duration: 2500, identity: identity) },
                                    writtenAt: TimeFormat.iso(1_800_000_000))
            try sc.writeFile(for: q + "/Gone S01E01-E03.iso")
            // Blu-ray disc image moved: does not count
            var bd = sc
            bd.file.tech = Tech(container: "img", video: .init(codec: .h264, width: 1920, height: 1080))
            bd.title = Array(bd.title.prefix(1))
            try bd.writeFile(for: q + "/Blu (2010).img")

            let k = try Catalog(path: v + "/catalog.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            // Tech as with real DVDs (the dummies have no readable IFO)
            let mpeg2 = #"{"container":"iso","video":{"codec":"mpeg2"},"duration":5400}"#
            try k.db.run("UPDATE variant SET kind = 'iso', tech = '\(mpeg2)' WHERE place IN (SELECT id FROM file WHERE path LIKE '%.iso')")
            try k.db.run("UPDATE variant SET tech = '{\"container\":\"mkv\",\"video\":{\"codec\":\"mpeg2\"}}' WHERE place IN (SELECT id FROM file WHERE path LIKE '%.mkv')")
            try k.db.run("UPDATE variant SET kind = 'img', tech = '{\"container\":\"img\"}' WHERE place IN (SELECT id FROM file WHERE path LIKE 'Broken%')")
            func title(_ part: String) throws -> Int64 { try ExportTests.number(k, part) }
            let done = try title("done"), open = try title("open")
            // Result of convert_video on the title "Done"
            try writeFile(q + "/Done (2002).title-1.h264.mkv", [1])
            try k.db.run("INSERT INTO file (source, path, size, changed, watched) VALUES ('\(q)', 'Done (2002).title-1.h264.mkv', 1, 0, 0)")
            try k.db.run("""
                INSERT INTO variant (title, place, playlist, role, derived_from, label, kind, tech)
                VALUES (\(done), \(k.db.lastLine), '', 'conversion', NULL, 'converted', 'mkv', '{"video":{"codec":"h264"}}')
                """)
            try SettingsTests.video(k, title: open)
            k.forget()

            let e = try await k.enqueue(Enqueue(probe: true), now: 1_800_000_000)
            let u = e.skipped ?? []
            func reason(_ code: String) -> [EnqueueResult.Skipped] { u.filter { $0.reasonCode == code } }
            #expect(e.possible == 1 && e.title.map(\.title) == ["Possible"], "\(e.title)")
            #expect(reason("already_converted").map(\.titleId) == [Catalog.titleId(done)])
            #expect(reason("skipped_job_open").first?.reasonValues?["status"] == .text("waiting"))
            #expect(reason("convert_video_only_dvd").count == 1)
            #expect(reason("skipped_tech_missing").count == 1)
            let equal = reason("skipped_same_file")
            #expect(equal.map(\.path) == ["copy.img"] && equal.first?.reasonValues?["path"] == .text("Possible (2003).iso"), "\(u)")
            let gone = reason("skipped_disc_image_missing")
            #expect(gone.map(\.path) == ["Gone S01E01-E03.iso"] && gone.first?.episodes == 3 && gone.first?.sourceId == "qu-library", "\(u)")
            let text = ToolTexts.enqueueing(e)
            #expect(text.contains("Not included: 3 skipped_disc_image_missing, 1 already_converted,"), "\(text)")
            #expect(u.count == 6, "\(u.map { "\($0.reasonCode ?? "") \($0.titleId ?? $0.path ?? "")" })")
        }
    }
}
