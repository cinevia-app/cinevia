#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// `GET /jobs/overview` (server session 19): state of the queue for a display in the
/// app, without loading all jobs.
extension Catalog {
    /// This many finished `convert_video` jobs (the most recent) go into the measured speed.
    static let measurementAtMost = 10

    /// Movie duration of a `convert_video` job in seconds from its parameters (`only_seconds` shortens it).
    /// `t` plus a duration from a report or a job, at most 100 years: a converter may name any number, and the schedule adds many of them.
    static func later(_ t: Int64, _ seconds: Double) -> Int64 { t + Int64(saturating: min(max(seconds, 0), 3_200_000_000)) }

    static func movieSeconds(_ creation: JobCreation) -> Double? {
        let duration = creation.parameter?["duration"]?.number, only = creation.parameter?["only_seconds"]?.number
        switch (duration, only) {
        case let (d?, n?): return min(d, n)
        case let (d?, nil): return d
        case let (nil, n?): return n
        default: return nil
        }
    }

    /// `freeSpace`: free space for a source path (statvfs), replaceable for tests.
    func jobOverview(now: Int64, freeSpace: (String) -> Int64? = Posix.freeSpace) throws -> JobOverview {
        try db.withLock {
            var u = JobOverview()
            let z = try db.instruction("SELECT kind, status, count(*) FROM job WHERE kind <> 'scan' GROUP BY kind, status")
            var perKind: [String: [String: Int]] = [:]
            while try z.line() {
                u.count[z.text(1), default: 0] += Int(z.number(2))
                perKind[z.text(0), default: [:]][z.text(1), default: 0] += Int(z.number(2))
                if z.text(0) == JobKind.convertVideo.rawValue { u.video[z.text(1), default: 0] += Int(z.number(2)) }
            }
            let window = conversionNightWindow
            if let f = window {
                u.nightWindow = f.text
                u.nightWindowOpen = f.contains(NightWindow.minute(now))
            }
            u.concurrent = conversionConcurrent
            u.perDay = conversionsPerDay
            let day = NightWindow.startOfDay(now, window)
            u.startedToday = try videoStarted(since: day)
            // Companion audio (server task 70): "n of m variants have companion audio", queue
            u.companionAudio = try companionAudioStatus()
            u.integrity = try integrityStatus()

            // Measured speed: movie time per compute time (started to finished, including self-check and
            // pauses; the median absorbs individual interrupted runs)
            var tempi: [Double] = []
            let m = try db.instruction("""
                SELECT creation, started, finished FROM job WHERE kind = 'convert_video' AND status = 'done'
                AND started IS NOT NULL AND finished > started ORDER BY finished DESC LIMIT \(Self.measurementAtMost)
                """)
            while try m.line() {
                guard let a = try? Self.fromJSON(JobCreation.self, m.text(0)), let movie = Self.movieSeconds(a), movie > 0 else { continue }
                tempi.append(movie / Double(m.number(2) - m.number(1)))
            }
            tempi.sort()
            let tempo: Double? = tempi.isEmpty ? nil : tempi.count % 2 == 1 ? tempi[tempi.count / 2]
                : (tempi[tempi.count / 2 - 1] + tempi[tempi.count / 2]) / 2
            u.speed = tempo.map { ($0 * 100).rounded() / 100 }
            u.measured = tempi.count

            // Open convert_video jobs: running ones with their remainder, waiting ones in dispatch order
            var running: [(rest: Double?, movie: Double, since: Int64?)] = []
            var waiting: [Int64: (movie: Double?, started: Bool)] = [:]
            let o = try db.instruction("""
                SELECT id, status, creation, remaining_time, progress, started FROM job
                WHERE kind = 'convert_video' AND status IN ('waiting', 'running')
                """)
            while try o.line() {
                let movie = (try? Self.fromJSON(JobCreation.self, o.text(2))).flatMap(Self.movieSeconds)
                if o.text(1) == JobStatus.running.rawValue {
                    let fraction = 1 - min(1, max(0, o.decimalOrNil(4) ?? 0))
                    let rest = o.numberOrNil(3).map(Double.init) ?? tempo.flatMap { t in movie.map { $0 * fraction / t } }
                    running.append((rest, (movie ?? 0) * fraction, o.numberOrNil(5)))
                } else {
                    waiting[o.number(0)] = (movie, o.numberOrNil(5) != nil)
                }
            }
            let queue = try waitQueue().filter { waiting[$0] != nil }
            u.runningSince = running.compactMap(\.since).min().map(TimeFormat.iso)
            u.nextDone = running.compactMap(\.rest).min().map { Self.later(now, $0.rounded()) }.map(TimeFormat.iso)
            u.movieSeconds = running.reduce(0) { $0 + $1.movie } + waiting.values.reduce(0) { $0 + ($1.movie ?? 0) }
            if let tempo {
                u.remainingTime = (running.reduce(0) { $0 + ($1.rest ?? $1.movie / tempo) } + waiting.values.reduce(0) { $0 + ($1.movie ?? 0) / tempo }).rounded()
            }

            // Simulate the schedule: slots (concurrent, otherwise as many as are running now, at least one),
            // night window and daily limit; running jobs compute to completion beyond the window
            let spacesCount = conversionConcurrent ?? max(1, running.count)
            var spaces: [Int64?] = running.map { $0.rest.map { Self.later(now, $0) } }.sorted { ($0 ?? .max) < ($1 ?? .max) }
            if spaces.count < spacesCount { spaces += Array(repeating: now, count: spacesCount - spaces.count) }
            var perDayCounted: [Int64: Int] = [day: u.startedToday]
            var end: Int64? = spaces.compactMap { $0 }.max() ?? now
            for (k, n) in queue.enumerated() {
                spaces.sort { ($0 ?? .max) < ($1 ?? .max) }
                // Free slot unknown (a running job without remaining time and without a measurement): no estimate from here on
                guard let freeSpace = spaces[0] else { end = nil; break }
                var t = freeSpace, reason: String? = freeSpace > now ? "concurrent" : nil
                for _ in 0..<4000 {
                    if let f = window {
                        let open = f.nextOpen(t)
                        if open > t { t = open; reason = reason ?? "night_window" }
                    }
                    guard let limit = conversionsPerDay, waiting[n]?.started != true else { break }
                    let b = NightWindow.startOfDay(t, window)
                    if perDayCounted[b, default: 0] < limit { break }
                    t = b + 86_400
                    reason = reason ?? "daily_limit"
                }
                if k == 0 {
                    u.nextStart = TimeFormat.iso(t)
                    u.waitingOn = t > now ? reason : nil
                }
                if waiting[n]?.started != true { perDayCounted[NightWindow.startOfDay(t, window), default: 0] += 1 }
                guard let tempo, let movie = waiting[n]?.movie else { end = nil; spaces[0] = nil; continue }
                spaces[0] = Self.later(t, (movie / tempo).rounded())
                end = end.map { max($0, spaces[0]!) }
            }
            if tempo != nil, let end, !(queue.isEmpty && running.isEmpty) { u.eta = TimeFormat.iso(end) }

            // Space: all results, of these convert_video (label "converted") with bytes per second of movie
            let p = try db.instruction("""
                SELECT f.label, d.size, json_extract(f.tech, '$.duration') FROM variant f JOIN file d ON d.id = f.place
                WHERE f.role = 'conversion'
                """)
            var videoDuration = 0.0
            while try p.line() {
                u.used += p.number(1)
                if p.textOrNil(0) == "converted" {
                    u.usedVideo += p.number(1)
                    videoDuration += p.decimalOrNil(2) ?? 0
                }
            }
            if videoDuration > 0, u.movieSeconds > 0 { u.spaceEstimated = Int64(saturating: Double(u.usedVideo) / videoDuration * u.movieSeconds) }

            // Free space on the sources of the open originals (the result lands there next to the disc image)
            let q = try db.instruction("""
                SELECT DISTINCT d.source FROM job a JOIN variant f ON f.id = a.variant JOIN file d ON d.id = f.place
                WHERE a.kind = 'convert_video' AND a.status IN ('waiting', 'running') ORDER BY d.source
                """)
            let names = Dictionary(sources.map { ($0.path, $0.id) }, uniquingKeysWith: { a, _ in a })
            while try q.line() {
                if let f = freeSpace(q.text(0)) { u.freeSpace.append(.init(sourceId: names[q.text(0)] ?? "qu-?", freeSpace: f)) }
            }
            let m2 = JobOverview.summary(waiting: u.video["waiting"] ?? 0, running: u.video["running"] ?? 0, done: u.video["done"] ?? 0,
                                                        movieSeconds: u.movieSeconds, speed: u.speed, remainingTime: u.remainingTime,
                                                        other: perKind)
            u.message = m2.text; u.messageCode = m2.code; u.messageValues = m2.values
            u.converter = converterMessages.statuses(now: now)
            return u
        }
    }
}
