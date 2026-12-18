import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Server session 59 (owner 2026-11-13): recognize subtitles on its own at night. In the night window the server creates
/// `recognize_subtitles` for image tracks (watch history, watchlist, then everything; limited per night; can be switched off) and
/// assigns the self-created ones only within the window.
@Suite("Subtitles at night on their own", .timeLimit(.minutes(3)))
struct SubtitlePlanTests {
    static let withoutWindow = NightWindow(Catalog.subtitleWindowStandard)!

    /// 02:00 and 12:00 local time of today's (or the last) window start at 01:00.
    static var atNight: Int64 { NightWindow.startOfDay(Posix.now, withoutWindow) + 3600 }
    static var noon: Int64 { atNight + 10 * 3600 }

    static func tech(_ subtitles: String, container: String = "mkv", duration: Double? = 100) -> String {
        let d = duration.map { #","duration":\#($0)"# } ?? ""
        return #"{"container":"\#(container)","video":{"codec":"h264","width":720,"height":576,"frame_rate":25,"hdr":["sdr"]},"audio":[],"subtitles":[\#(subtitles)]\#(d)}"#
    }

    /// WebVTT with `n` items, one every 10 seconds.
    static func vtt(_ n: Int) -> [UInt8] {
        func z(_ s: Int) -> String { String(format: "%02d:%02d:%02d.000", s / 3600, s / 60 % 60, s % 60) }
        return Array(("WEBVTT\n" + (0..<n).map { "\n\(z($0 * 10 + 1)) --> \(z($0 * 10 + 3))\nLine \($0)\n" }.joined()).utf8)
    }

    /// Creates a job for `track` (by hand), assigns it and delivers `n` items as the result.
    static func detect(_ k: Catalog, _ variant: Int64, track: Int, items n: Int) throws -> (Job, path: String, addition: String) {
        let (a, _) = try k.jobCreate(JobCreation(kind: .recognizeSubtitles, fileId: Catalog.fileId(variant), parameter: ["track": .whole(track)]), now: noon)
        let fetched = try k.jobClaim(supports: .init(kinds: [.recognizeSubtitles]), deadline: 600, editor: "u", token: 7, now: noon)
        #expect(fetched?.id == a.id)
        return try k.subtitleAccept(try #require(AccessGrant.number(a.id, prefix: "job-")), text: vtt(n), token: 7, now: noon + 60)
    }

    /// Catalog with `small.mkv` and `large.mkv` (two titles), image tracks as needed.
    static func withCatalog(_ work: (Catalog, _ source: String, _ files: [String: Int64]) async throws -> Void) async throws {
        try await withTempDirectory { v in
            let q = v + "/source"
            try writeFile(q + "/small.mkv", Array(repeating: 1, count: 100))
            try writeFile(q + "/large.mkv", Array(repeating: 2, count: 200))
            let k = try Catalog(path: v + "/catalog.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            var files: [String: Int64] = [:]
            for (path, id) in try k.variantIds() { files[path] = AccessGrant.number(id, prefix: "dat-") }
            try await work(k, q, files)
        }
    }

    static func setTech(_ k: Catalog, _ variant: Int64, _ t: String) throws {
        try k.db.run("UPDATE variant SET tech = '\(t)' WHERE id = \(variant)")
        k.forget()
    }

    static func title(_ k: Catalog, _ variant: Int64) throws -> Int64 {
        try k.db.withLock {
            let s = try k.db.instruction("SELECT title FROM variant WHERE id = ?")
            s.bindTo(1, variant)
            _ = try s.line()
            return s.number(0)
        }
    }

    static func converterReport(_ k: Catalog, now: Int64, kinds: [JobKind] = [.recognizeSubtitles]) {
        k.converterMessages.report(token: 7, name: "Pi", converter: nil, kinds: kinds, missing: [], now: now)
    }

    @Test func tracksTheInQuestionCome() throws {
        let t = try JSONDecoder().decode(Tech.self, from: Data(Self.tech("""
            {"track":3,"format":"pgs","language":"ger","forced":true},{"track":4,"format":"pgs","language":"ger"},
            {"track":5,"format":"pgs","language":"ger"},{"track":6,"format":"srt","language":"eng"},{"track":7,"format":"pgs","language":"eng"},
            {"track":8,"format":"vobsub","language":"fre"},{"track":9,"format":"pgs","language":"spa","sdh":true}
            """).utf8))
        // ger: the first non-forced one; eng has a text track; fre only if wanted; SDH never
        #expect(Catalog.detectableTracks(t, languages: ["ger", "eng"], assign: []).map(\.track) == [4])
        #expect(Catalog.detectableTracks(t, languages: ["ger", "fre", "spa"], assign: []).map(\.track) == [4, 8])
        // already assigned (whatever the outcome): no further track of this language
        #expect(Catalog.detectableTracks(t, languages: ["ger", "fre"], assign: [4]).map(\.track) == [8])
        // disc images never (the file next to it applies to only one file)
        let iso = try JSONDecoder().decode(Tech.self, from: Data(Self.tech(#"{"track":4,"format":"pgs","language":"ger"}"#, container: "iso").utf8))
        #expect(Catalog.detectableTracks(iso, languages: ["ger"], assign: []).isEmpty)
    }

    /// Forced subtitles (server session 71, owner 2026-11-26): threshold of 4 items per two minutes of running time.
    @Test func thresholdTheForcedSubtitles() {
        // 20 min = 10 times two minutes: 39 items are 3.9 (forced), 40 are 4.0 (not)
        #expect(Catalog.onlyOverlays(items: 39, duration: 1200))
        #expect(!Catalog.onlyOverlays(items: 40, duration: 1200))
        // never without a known running time
        #expect(!Catalog.onlyOverlays(items: 1, duration: nil))
        #expect(!Catalog.onlyOverlays(items: 1, duration: 0))
        #expect(!Catalog.onlyOverlays(items: 1, duration: .nan))
        #expect(Catalog.forcedText(items: 7, duration: 97 * 60 + 10) == "forced: 7 items in 97 min")
        #expect(Catalog.forcedText(items: 1, duration: 84 * 60) == "forced: 1 item in 84 min")
    }

    @Test func forcedSubtitlesStore() async throws {
        try await Self.withCatalog { k, q, d in
            let small = try #require(d["small.mkv"]), large = try #require(d["large.mkv"])
            try Self.setTech(k, small, Self.tech(#"{"track":3,"format":"pgs","language":"ger"}"#, duration: 1200))
            try Self.setTech(k, large, Self.tech(#"{"track":3,"format":"pgs","language":"ger"}"#, duration: 1200))
            // 3.9 per two minutes: stored as forced, noted on the job
            let (a, path, addition) = try Self.detect(k, small, track: 3, items: 39)
            #expect(path == q + "/small.de.forced.ocr.vtt" && addition == "forced: 39 items in 20 min")
            #expect(a.status == .done && a.result == Job.Outcome(forced: true, items: 39))
            #expect(a.messageValues?["file"]?.text == "small.de.forced.ocr.vtt")
            let file = try #require(SubtitleFiles.find(video: q + "/small.mkv").first)
            #expect(file.forced && file.detected && file.language == "ger")
            // the same when read from the table (list of jobs)
            #expect(try k.job(try #require(AccessGrant.number(a.id, prefix: "job-")), now: Self.noon)?.result?.forced == true)
            // 4.0: full track
            let (b, pathB, additionB) = try Self.detect(k, large, track: 3, items: 40)
            #expect(pathB == q + "/large.de.ocr.vtt" && additionB.isEmpty)
            #expect(b.result == Job.Outcome(forced: false, items: 40))
            // never forced without a known running time
            try Self.setTech(k, small, Self.tech(#"{"track":3,"format":"pgs","language":"ger"},{"track":4,"format":"pgs","language":"eng"}"#, duration: nil))
            let (c, pathC, _) = try Self.detect(k, small, track: 4, items: 1)
            #expect(pathC == q + "/small.en.ocr.vtt" && c.result?.forced == false)
        }
    }

    @Test func forcedSuppliesTheLanguageNot() throws {
        let t = try JSONDecoder().decode(Tech.self, from: Data(Self.tech("""
            {"track":3,"format":"pgs","language":"ger"},{"track":4,"format":"pgs","language":"ger"},{"track":5,"format":"pgs","language":"ger"},
            {"track":6,"format":"srt","language":"eng","forced":true},{"track":7,"format":"pgs","language":"eng"}
            """).utf8))
        // an embedded forced text track does not cover English
        #expect(Catalog.detectableTracks(t, languages: ["ger", "eng"], assign: []).map(\.track) == [3, 7])
        // the first ger was forced: the second one comes
        #expect(Catalog.detectableTracks(t, languages: ["ger"], assign: [3], forced: [3]).map(\.track) == [4])
        // the second one forced as well: no third
        #expect(Catalog.detectableTracks(t, languages: ["ger"], assign: [3, 4], forced: [3, 4]).isEmpty)
        // the first one full (or failed): no further one
        #expect(Catalog.detectableTracks(t, languages: ["ger"], assign: [3]).isEmpty)
    }

    @Test func secondTrackAfterForcedThirdNot() async throws {
        try await Self.withCatalog { k, q, d in
            let small = try #require(d["small.mkv"])
            try Self.setTech(k, small, Self.tech("""
                {"track":3,"format":"pgs","language":"ger"},{"track":4,"format":"pgs","language":"ger"},{"track":5,"format":"pgs","language":"ger"}
                """, duration: 1200))
            k.subtitleLanguages = ["ger"]
            #expect(try k.subtitleSuggestions(atMost: 5).map(\.track) == [3])
            // the first yields only overlays: the forced file next to it does not cover, the second one comes
            _ = try Self.detect(k, small, track: 3, items: 2)
            #expect(FileManager.default.fileExists(atPath: q + "/small.de.forced.ocr.vtt"))
            #expect(try k.subtitleSuggestions(atMost: 5).map(\.track) == [4])
            // a forced file placed by hand does not cover either (track 4 stays up next)
            try writeFile(q + "/small.de.forced.srt", Array("1\n00:00:01,000 --> 00:00:02,000\nx\n".utf8))
            #expect(try k.subtitleSuggestions(atMost: 5).map(\.track) == [4])
            // the second one forced as well: no third
            let (_, path, _) = try Self.detect(k, small, track: 4, items: 3)
            #expect(path == q + "/small.de.forced.ocr-2.vtt")
            #expect(try k.subtitleSuggestions(atMost: 5).isEmpty)
        }
    }

    @Test func secondTrackAfterFullNot() async throws {
        try await Self.withCatalog { k, q, d in
            let small = try #require(d["small.mkv"])
            try Self.setTech(k, small, Self.tech(#"{"track":3,"format":"pgs","language":"ger"},{"track":4,"format":"pgs","language":"ger"}"#, duration: 1200))
            k.subtitleLanguages = ["ger"]
            let (_, path, _) = try Self.detect(k, small, track: 3, items: 100)
            #expect(path == q + "/small.de.ocr.vtt")
            #expect(try k.subtitleSuggestions(atMost: 5).isEmpty)
        }
    }

    /// `subtitles follow-up` (part 3): files from before the rule, dry run and run on a throwaway folder.
    @Test func followUpProbeAndRun() async throws {
        try await Self.withCatalog { k, q, d in
            let small = try #require(d["small.mkv"]), large = try #require(d["large.mkv"])
            try Self.setTech(k, small, Self.tech(#"{"track":3,"format":"pgs","language":"ger"},{"track":4,"format":"pgs","language":"ger"}"#, duration: 1200))
            try Self.setTech(k, large, Self.tech(#"{"track":3,"format":"pgs","language":"ger"}"#, duration: 1200))
            k.subtitleLanguages = ["ger"]
            // as before the rule: both as .de.ocr.vtt, without result
            let (a, _, _) = try Self.detect(k, small, track: 3, items: 7)
            _ = try Self.detect(k, large, track: 3, items: 40)
            try Posix.renameItem(q + "/small.de.forced.ocr.vtt", q + "/small.de.ocr.vtt")
            chmod(q + "/small.de.ocr.vtt", 0o644)
            try k.db.run(#"UPDATE job SET result_info = NULL, message = 'Subtitles recognized: small.de.ocr.vtt', message_values = '{"file":"small.de.ocr.vtt"}' WHERE variant = \#(small)"#)
            try k.db.run("UPDATE job SET result_info = NULL WHERE variant = \(large)")
            // by the old state, German is covered for small
            #expect(try k.subtitleSuggestions(atMost: 5).isEmpty)
            // a foreign file at the nearest name is never overwritten
            try writeFile(q + "/small.de.forced.ocr.vtt", Array("foreign".utf8))

            // Dry run: only the list, nothing changed
            let probe = try k.subtitleFollowUp(run: false)
            #expect(probe.map(\.kind) == [.renameItem, .unchanged])
            #expect(probe[0].items == 7 && probe[0].duration == 1200 && probe[0].new == q + "/small.de.forced.ocr-2.vtt")
            #expect(probe[0].line.contains("7 entries in 20 min, 0.70 per 2 min") && probe[0].line.hasSuffix("-> small.de.forced.ocr-2.vtt"))
            #expect(probe[1].items == 40 && probe[1].new == nil)
            #expect(FileManager.default.fileExists(atPath: q + "/small.de.ocr.vtt"))
            #expect(try k.job(try #require(AccessGrant.number(a.id, prefix: "job-")), now: Self.noon)?.result == nil)

            // Run: renamed (permissions stay), result and message on the job, the foreign file untouched
            let r = try k.subtitleFollowUp(run: true)
            #expect(r.map(\.kind) == [.renameItem, .unchanged])
            #expect(!FileManager.default.fileExists(atPath: q + "/small.de.ocr.vtt"))
            var st = stat()
            #expect(stat(q + "/small.de.forced.ocr-2.vtt", &st) == 0 && st.st_mode & 0o777 == 0o644)
            #expect(String(decoding: try Data(contentsOf: URL(fileURLWithPath: q + "/small.de.forced.ocr.vtt")), as: UTF8.self) == "foreign")
            let nr = try #require(AccessGrant.number(a.id, prefix: "job-"))
            let new = try #require(try k.job(nr, now: Self.noon))
            #expect(new.result == Job.Outcome(forced: true, items: 7) && new.messageValues?["file"]?.text == "small.de.forced.ocr-2.vtt")
            // afterwards the second German track is up next; a second run finds nothing more
            #expect(try k.subtitleSuggestions(atMost: 5).map(\.track) == [4])
            #expect(try k.subtitleFollowUp(run: true).isEmpty)
        }
    }

    @Test func followUpMissingFileAndRenameWithoutOverwrite() async throws {
        try await Self.withCatalog { k, q, d in
            let small = try #require(d["small.mkv"])
            try Self.setTech(k, small, Self.tech(#"{"track":3,"format":"pgs","language":"ger"}"#, duration: 1200))
            _ = try Self.detect(k, small, track: 3, items: 7)
            try k.db.run("UPDATE job SET result_info = NULL")
            Posix.delete(q + "/small.de.forced.ocr.vtt")
            #expect(try k.subtitleFollowUp(run: true).map(\.kind) == [.missing])
            try writeFile(q + "/a", [1]); try writeFile(q + "/b", [2])
            #expect(throws: (any Error).self) { try Catalog.renameWithoutOverwrite(q + "/a", q + "/b") }
            #expect(try Data(contentsOf: URL(fileURLWithPath: q + "/b")) == Data([2]))
            try Catalog.renameWithoutOverwrite(q + "/a", q + "/c")
            #expect(!FileManager.default.fileExists(atPath: q + "/a") && FileManager.default.fileExists(atPath: q + "/c"))
        }
    }

    @Test func atNightWithConverterToToLimit() async throws {
        try await Self.withCatalog { k, _, d in
            let small = try #require(d["small.mkv"])
            try Self.setTech(k, small, Self.tech(#"{"track":3,"format":"pgs","language":"ger"},{"track":5,"format":"vobsub","language":"fre"}"#))
            k.subtitleLanguages = ["ger", "fre"]
            // at night without a converter nothing, at noon nothing even with a converter, a report from two hours ago does not count
            #expect(try k.subtitlePlan(now: Self.atNight).new.isEmpty)
            Self.converterReport(k, now: Self.noon)
            #expect(try k.subtitlePlan(now: Self.noon).new.isEmpty)
            Self.converterReport(k, now: Self.atNight - 7200)
            #expect(try k.subtitlePlan(now: Self.atNight).new.isEmpty)
            // a converter without tesseract does not count
            Self.converterReport(k, now: Self.atNight, kinds: [.convertAudio])
            #expect(try k.subtitlePlan(now: Self.atNight).new.isEmpty)
            Self.converterReport(k, now: Self.atNight)
            // limit 1 per night: first ger, then nothing more this night
            k.subtitleSet(automatic: true, perDay: 1)
            let first = try k.subtitlePlan(now: Self.atNight)
            #expect(first.new.count == 1 && first.failure.isEmpty)
            let a = try #require(first.new.first)
            #expect(a.kind == .recognizeSubtitles && a.fileId == Catalog.fileId(small))
            #expect(a.parameter?["track"] == .whole(3) && a.parameter?["language"] == .text("ger") && a.parameter?["automatic"] == .bool(true))
            #expect(a.parameter?["tesseract_language"] == .text("deu"))
            #expect(try k.subtitlePlan(now: Self.atNight + 300).new.isEmpty)
            // next night: fre
            Self.converterReport(k, now: Self.atNight + 86400)
            let second = try k.subtitlePlan(now: Self.atNight + 86400)
            #expect(second.new.map { $0.parameter?["track"] } == [.whole(5)])
            // afterwards everything is assigned; even without a limit nothing comes twice
            k.subtitleSet(automatic: true, perDay: nil)
            #expect(try k.subtitlePlan(now: Self.atNight + 86400 + 300).new.isEmpty)
        }
    }

    @Test func disabledCreatesNothingOn() async throws {
        try await Self.withCatalog { k, _, d in
            try Self.setTech(k, try #require(d["small.mkv"]), Self.tech(#"{"track":3,"format":"pgs","language":"ger"}"#))
            Self.converterReport(k, now: Self.atNight)
            k.subtitleSet(automatic: false, perDay: 10)
            #expect(try k.subtitlePlan(now: Self.atNight).new.isEmpty)
            k.subtitleSet(automatic: true, perDay: 10)
            #expect(try k.subtitlePlan(now: Self.atNight).new.count == 1)
        }
    }

    @Test func textFileBesideSuffices() async throws {
        try await Self.withCatalog { k, q, d in
            try Self.setTech(k, try #require(d["small.mkv"]), Self.tech(#"{"track":3,"format":"pgs","language":"ger"},{"track":4,"format":"pgs","language":"eng"}"#))
            // a German text file (even a recognized one) next to the movie: only English remains
            try writeFile(q + "/small.de.ocr.vtt", Array("WEBVTT\n\n00:00.000 --> 00:01.000\nHello\n".utf8))
            Self.converterReport(k, now: Self.atNight)
            #expect(try k.subtitlePlan(now: Self.atNight).new.map { $0.parameter?["language"] } == [.text("eng")])
        }
    }

    @Test func orderWatchHistoryWatchlistRest() async throws {
        try await Self.withCatalog { k, _, d in
            let small = try #require(d["small.mkv"]), large = try #require(d["large.mkv"])
            let track = Self.tech(#"{"track":3,"format":"pgs","language":"ger"}"#)
            try Self.setTech(k, small, track)
            try Self.setTech(k, large, track)
            let tk = try Self.title(k, small), tg = try Self.title(k, large)
            // without history: by year or creation; with the watchlist, large goes first
            try k.db.run("INSERT INTO list_item (list, account, title, added) VALUES ('watchlist', 'standard', \(tg), 100)")
            k.forget()
            #expect(try k.subtitleSuggestions(atMost: 5).map(\.title) == [tg, tk])
            // watch history beats the watchlist
            try k.db.run("INSERT INTO progress (profile, title, position, duration, watched, changed) VALUES (1, \(tk), 10, 100, 0, 50)")
            k.forget()
            #expect(try k.subtitleSuggestions(atMost: 5).map(\.title) == [tk, tg])
            #expect(try k.subtitleSuggestions(atMost: 1).map(\.title) == [tk])
        }
    }

    @Test func selfCreatedOnlyInWindow() async throws {
        try await Self.withCatalog { k, _, d in
            let small = try #require(d["small.mkv"]), large = try #require(d["large.mkv"])
            try Self.setTech(k, small, Self.tech(#"{"track":3,"format":"pgs","language":"ger"}"#))
            try Self.setTech(k, large, Self.tech(#"{"track":3,"format":"pgs","language":"ger"}"#))
            Self.converterReport(k, now: Self.atNight)
            k.subtitleSet(automatic: true, perDay: 1)
            let auto = try #require(try k.subtitlePlan(now: Self.atNight).new.first)
            let n = try #require(AccessGrant.number(auto.id, prefix: "job-"))
            // at noon: waits for the night window and is not assigned
            #expect(try k.job(n, now: Self.noon)?.messageCode == "waiting_on_night_window")
            #expect(try k.jobClaim(supports: .init(kinds: [.recognizeSubtitles]), deadline: 600, editor: "u", token: 7, now: Self.noon) == nil)
            // one created by hand for the other file goes out at noon too
            let hand = JobCreation(kind: .recognizeSubtitles, fileId: auto.fileId == Catalog.fileId(small) ? Catalog.fileId(large) : Catalog.fileId(small),
                                     parameter: ["track": .whole(3)])
            let (h, _) = try k.jobCreate(hand, now: Self.noon)
            #expect(h.parameter?["automatic"] == nil)
            #expect(try k.jobClaim(supports: .init(kinds: [.recognizeSubtitles]), deadline: 600, editor: "u", token: 7, now: Self.noon)?.id == h.id)
            // at night the self-created one
            #expect(try k.jobClaim(supports: .init(kinds: [.recognizeSubtitles]), deadline: 600, editor: "u", token: 7, now: Self.atNight + 600)?.id == auto.id)
        }
    }

    @Test func settingsWithSubtitles() throws {
        // Change: null for subtitle_automatic is invalid, subtitle_per_day null means no limit
        let a = try JSONDecoder().decode(SettingsChange.self, from: Data(#"{"subtitle_automatic": false, "subtitle_per_day": null}"#.utf8))
        #expect(a.subtitleAutomatic == false && a.subtitlePerDay == .delete && !a.empty)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(SettingsChange.self, from: Data(#"{"subtitle_automatic": null}"#.utf8)) }
        let wrong = SettingsChange(subtitlePerDay: .set(0))
        #expect(ServerSettings.failure(wrong)?.field == "subtitle_per_day")
        #expect(ServerSettings.changeable.contains("subtitle_automatic") && ServerSettings.changeable.contains("subtitle_per_day"))
    }

    @Test func settingsStoreSwitchesDenCatalog() async throws {
        try await withTempDirectory { v in
            let k = try Catalog(path: v + "/catalog.sqlite")
            let e = SettingsStore(configuration: Configuration(), fromFile: [], path: v + "/settings.json", catalog: k)
            var read = e.readFile()
            #expect(read.subtitleAutomatic == true && read.subtitlePerDay == 30 && read.origin["subtitle_automatic"] == "standard")
            let changed = try e.applyChange(SettingsChange(subtitleAutomatic: false, subtitlePerDay: .delete))
            #expect(Set(changed) == ["subtitle_automatic", "subtitle_per_day"])
            read = e.readFile()
            #expect(read.subtitleAutomatic == false && read.subtitlePerDay == nil && read.origin["subtitle_per_day"] == "api")
            #expect(k.db.withLock { (k.subtitleAutomatic, k.subtitlePerDay) } == (false, nil))
            // across a restart (settings.json)
            let k2 = try Catalog(path: v + "/catalog2.sqlite")
            _ = SettingsStore(configuration: Configuration(), fromFile: [], path: v + "/settings.json", catalog: k2)
            #expect(k2.db.withLock { k2.subtitleAutomatic } == false)
            // configuration.json

            var conf = Configuration()
            conf.subtitleAutomatic = false
            conf.subtitlePerDay = 3
            let k3 = try Catalog(path: v + "/catalog3.sqlite")
            let e3 = SettingsStore(configuration: conf, fromFile: ["subtitleAutomatic", "subtitlePerDay"], path: nil, catalog: k3)
            #expect(e3.readFile().subtitlePerDay == 3 && e3.readFile().origin["subtitle_per_day"] == "configuration")
            #expect(k3.db.withLock { k3.subtitleAutomatic } == false)
        }
    }

}
