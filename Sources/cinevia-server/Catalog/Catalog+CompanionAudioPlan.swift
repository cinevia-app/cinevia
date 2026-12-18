import CineviaProtocol

/// Automatic queue for companion audio (job server 70, requirements 7 and 8): with `companion_audio_automatic`
/// (default off) the server creates exactly one `convert_audio` job with `parameter.companion_audio` per affected
/// variant, only one at a time, also for discs read in the future.
///
/// - Affected: original variants (Blu-ray playlist in a disc image or MKV) that carry only DTS, DTS-HD
///   or TrueHD in a language (`companionAudioAffected`), without a valid audio file.
/// - Order: last watched or started first (playback position of any profile), then films, then episodes,
///   otherwise by creation.
/// - Idempotent: nothing new while a companion audio job is waiting or running; a variant with two failed
///   attempts is no longer queued on its own (manually it continues).
/// - Space: before each job at least 200 GB free on the variant's source, otherwise the queue pauses (`space`).
/// - Playback: while a stream is running, no new one starts (`playback`); a running one continues with `nice` and
///   `ionice -c 3` (the converter reads only when the disk has nothing else to do).
extension Catalog {
    static let companionAudioSpaceAtLeast: Int64 = 200_000_000_000
    static let companionAudioAttempts = 2

    func companionAudioSet(automatic: Bool) {
        db.withLock { companionAudioAutomatic = automatic }
    }

    struct CompanionAudioCandidate: Sendable, Equatable {
        var variant: Int64
        var title: Int64
        var source: String
        var path: String
    }

    /// Affected variants in queue order, with an indication whether they already have a valid audio file (inside
    /// the lock).
    func companionAudioAffectedVariants() throws -> [(candidate: CompanionAudioCandidate, valid: Bool, invalid: Bool)] {
        let s = try db.instruction("""
            SELECT f.id, f.title, f.tech, d.source, d.path, t.kind,
                   (SELECT max(changed) FROM progress p WHERE p.title = f.title), t.created
            FROM variant f JOIN file d ON d.id = f.place JOIN title t ON t.id = f.title
            WHERE f.role = 'original' AND d.missing IS NULL AND d.double_from IS NULL
              AND (f.tech LIKE '%"dts%' OR f.tech LIKE '%"truehd"%')
            """)
        struct Z { var k: CompanionAudioCandidate; var movie: Bool; var watched: Int64?; var created: Int64 }
        var z: [Z] = []
        while try s.line() {
            guard let t = try? Self.fromJSON(Tech.self, s.text(2)) else { continue }
            let discImage = [.iso, .img].contains(t.container) && t.playlist?.name.lowercased().hasSuffix(".mpls") == true
            guard discImage || t.container == .mkv, !Self.companionAudioAffected(t).isEmpty, (t.duration ?? 0) > 0 else { continue }
            z.append(Z(k: CompanionAudioCandidate(variant: s.number(0), title: s.number(1), source: s.text(3), path: s.text(4)),
                       movie: s.text(5) == TitleKind.movie.rawValue, watched: s.numberOrNil(6), created: s.number(7)))
        }
        z.sort { a, b in
            let ka = (a.watched == nil ? 1 : 0, -(a.watched ?? 0), a.movie ? 0 : 1, a.k.variant)
            let kb = (b.watched == nil ? 1 : 0, -(b.watched ?? 0), b.movie ? 0 : 1, b.k.variant)
            return ka < kb
        }
        let all = try companionAudioLinesPerVariant()
        return try z.map { e in
            let valid = try companionAudioValid(e.k.variant) != nil
            return (e.k, valid, !valid && all.contains(e.k.variant))
        }
    }

    private func companionAudioLinesPerVariant() throws -> Set<Int64> {
        let s = try db.instruction("SELECT DISTINCT variant FROM companion_audio")
        var r = Set<Int64>()
        while try s.line() { r.insert(s.number(0)) }
        return r
    }

    /// Companion audio jobs per status; `errorPer`: failed ones per variant (inside the lock).
    func companionAudioJobs() throws -> (waiting: Int, running: Int, failure: Int, errorPer: [Int64: Int], openPer: Set<Int64>) {
        let s = try db.instruction("SELECT variant, status FROM job WHERE kind = 'convert_audio' AND json_extract(creation, '$.parameter.companion_audio') = 1")
        var w = 0, l = 0, f = 0
        var errorPer: [Int64: Int] = [:], open = Set<Int64>()
        while try s.line() {
            let variant = s.numberOrNil(0) ?? 0
            switch s.text(1) {
            case "waiting": w += 1; open.insert(variant)
            case "running": l += 1; open.insert(variant)
            case "error": f += 1; errorPer[variant, default: 0] += 1
            default: break
            }
        }
        return (w, l, f, errorPer, open)
    }

    /// Status for `GET /jobs/overview` (inside the lock).
    func companionAudioStatus() throws -> JobOverview.CompanionAudioStatus {
        let f = try companionAudioAffectedVariants()
        let a = try companionAudioJobs()
        return .init(with: f.filter(\.valid).count, affected: f.count, invalid: f.filter(\.invalid).count,
                     waiting: a.waiting, running: a.running, failure: a.failure, automatic: companionAudioAutomatic,
                     paused: companionAudioAutomatic ? companionAudioPaused : "off")
    }

    /// One step of the queue (every minute). `playback`: is a stream running right now? `freeSpace`: free space per source.
    /// Returns the new job or nil (and why, for the log).
    func companionAudioPlan(now: Int64, playback: Bool, freeSpace: (String) -> Int64? = Posix.freeSpace) async -> (Job?, String?) {
        let (on, open, next) = db.withLock { () -> (Bool, Bool, CompanionAudioCandidate?) in
            guard companionAudioAutomatic, let a = try? companionAudioJobs(), let f = try? companionAudioAffectedVariants() else {
                return (companionAudioAutomatic, false, nil)
            }
            let n = f.first { e in
                !e.valid && !a.openPer.contains(e.candidate.variant) && !companionAudioImpossible.contains(e.candidate.variant)
                    && a.errorPer[e.candidate.variant, default: 0] < Self.companionAudioAttempts
            }
            return (true, a.waiting + a.running > 0, n?.candidate)
        }
        guard on else { return (nil, nil) }
        guard !open else { setPaused(nil); return (nil, nil) }
        guard let k = next else { setPaused(nil); return (nil, nil) }
        if playback { setPaused("playback"); return (nil, "playback running") }
        if let f = freeSpace(k.source), f < Self.companionAudioSpaceAtLeast {
            setPaused("space")
            return (nil, "\(k.source): \(f / 1_000_000_000) GB free, at least \(Self.companionAudioSpaceAtLeast / 1_000_000_000) GB")
        }
        setPaused(nil)
        do {
            let prepared = try await companionAudioPrepare(JobCreation(kind: .convertAudio, fileId: Self.fileId(k.variant)))
            let (a, new) = try jobCreate(prepared, now: now, automatic: true)
            return (new ? a : nil, nil)
        } catch {
            // counts as an attempt, so the queue does not get stuck on one variant
            db.withLock { companionAudioImpossible.insert(k.variant) }
            return (nil, "\(Self.fileId(k.variant)) \(k.path): \(error)")
        }
    }

    private func setPaused(_ g: String?) { db.withLock { companionAudioPaused = g } }
}
