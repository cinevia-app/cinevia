#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaCore
import CineviaProtocol

/// `cinevia-server subtitles follow-up` (server session 71, owner 26 Nov 2026): apply the forced subtitle rule
/// (Catalog+SubtitleDetection.swift, fewer than 4 entries per two minutes) to already recognized files.
/// Without `run` only the list; with `run` one rename per forced file to `….forced.ocr.vtt` (never
/// over an existing file; permissions and owner stay, it is the same file) and on the job `result` and the
/// new name in the message. Jobs whose `result` is already set stay untouched.
extension Catalog {
    struct SubtitleFollowUp: Sendable, Equatable {
        enum Kind: String, Sendable { case renameItem = "rename", unchanged, missing, invalid }
        var job: String
        var kind: Kind
        var path: String
        var items: Int?
        var duration: Double?
        var new: String?
        var reason: String?

        /// One line for the command's output.
        var line: String {
            let number: String
            if let items {
                let runtime = duration.map { "\(Int(saturating: ($0 / 60).rounded())) min" } ?? "runtime unknown"
                let per = duration.flatMap { $0 > 0 ? Double(items) / ($0 / 120) : nil }.map { ", \(Self.twoDigits($0)) per 2 min" } ?? ""
                number = "\(items) \(items == 1 ? "entry" : "entries") in \(runtime)\(per)"
            } else {
                number = reason ?? ""
            }
            let target = new.map { " -> \(Posix.filename($0))" } ?? ""
            let name = kind.rawValue + String(repeating: " ", count: max(0, 12 - kind.rawValue.count))
            return "\(name) \(job)  \(number)  \(path)\(target)"
        }

        /// `0.70` (two decimal places, without Foundation: `String(format:)` is missing on Linux).
        static func twoDigits(_ x: Double) -> String {
            let h = Int(saturating: (x * 100).rounded())
            let rest = h % 100
            return "\(h / 100).\(rest < 10 ? "0" : "")\(rest)"
        }
    }

    /// Without `run` it only reads (catalog and files); with it, it renames and writes the jobs.
    func subtitleFollowUp(run: Bool) throws -> [SubtitleFollowUp] {
        struct Candidate { var n: Int64; var creation: JobCreation; var file: String; var video: String; var duration: Double? }
        let candidates = try db.withLock { () throws -> [Candidate] in
            let s = try db.instruction("""
                SELECT a.id, a.creation, json_extract(a.message_values, '$.file'), d.source, d.path, f.tech
                FROM job a JOIN variant f ON f.id = a.variant JOIN file d ON d.id = f.place
                WHERE a.kind = 'recognize_subtitles' AND a.status = 'done' AND a.result_info IS NULL ORDER BY a.id
                """)
            var r: [Candidate] = []
            while try s.line() {
                guard let file = s.textOrNil(2), let creation = try? Self.fromJSON(JobCreation.self, s.text(1)) else { continue }
                let tech = try? Self.fromJSON(Tech.self, s.text(5))
                r.append(Candidate(n: s.number(0), creation: creation, file: file, video: s.text(3) + "/" + s.text(4), duration: tech?.duration))
            }
            return r
        }
        var r: [SubtitleFollowUp] = []
        for k in candidates {
            let id = Self.jobId(k.n)
            let path = Posix.parentFolder(k.video) + "/" + k.file
            guard Posix.info(path, episodeLinks: false) != nil else {
                r.append(.init(job: id, kind: .missing, path: path, reason: "file missing"))
                continue
            }
            let items: Int
            do {
                items = try Self.webvttChecked(Array(try Certificate.readText(path).utf8), duration: nil).items
            } catch {
                r.append(.init(job: id, kind: .invalid, path: path, reason: "\(error)"))
                continue
            }
            let base = Posix.filename(k.video).split(separator: ".", omittingEmptySubsequences: false).dropLast().joined(separator: ".")
            let alreadyForced = SubtitleFiles.match(k.file, base: base)?.forced == true
            let forced = Self.onlyOverlays(items: items, duration: k.duration)
            var line = SubtitleFollowUp(job: id, kind: .unchanged, path: path, items: items, duration: k.duration)
            if forced && !alreadyForced {
                let language = k.creation.parameter?["language"]?.text ?? "und"   // ISO 639-2 "undetermined", not German; language-check: german-data
                guard let target = Self.detectedPath(video: k.video, language: language, forced: true) else {
                    r.append(.init(job: id, kind: .invalid, path: path, items: items, duration: k.duration, reason: "no free name"))
                    continue
                }
                line.kind = .renameItem
                line.new = target
            }
            if run {
                if let target = line.new { try Self.renameWithoutOverwrite(path, target) }
                do {
                    try writeFollowUp(k.n, result: Job.Outcome(forced: forced, items: items), file: line.new.map(Posix.filename))
                } catch {
                    // the job stayed as it was: the file back to its name
                    if let target = line.new { try? Self.renameWithoutOverwrite(target, path) }
                    throw error
                }
            }
            r.append(line)
        }
        return r
    }

    private func writeFollowUp(_ n: Int64, result: Job.Outcome, file: String?) throws {
        try db.withLock {
            if let file {
                let m = Message("subtitles_recognized", ["file": .text(file)])
                let u = try db.instruction("UPDATE job SET result_info = ?, message = ?, message_code = ?, message_values = ? WHERE id = ?")
                u.bindTo(1, try Self.json(result)); u.bindTo(2, m.text); u.bindTo(3, m.code); u.bindTo(4, try Self.json(m.values)); u.bindTo(5, n)
                try u.done()
            } else {
                let u = try db.instruction("UPDATE job SET result_info = ? WHERE id = ?")
                u.bindTo(1, try Self.json(result)); u.bindTo(2, n)
                try u.done()
            }
        }
    }

    /// `rename` without ever replacing an existing file: via `link` (fails if the target exists) and `unlink`;
    /// if the file system cannot do hard links, with a check beforehand and `rename`. Owner and permissions stay.
    static func renameWithoutOverwrite(_ from: String, _ after: String) throws {
        if link(from, after) == 0 {
            guard unlink(from) == 0 else { let e = errno; unlink(after); throw PosixError.file(from, e) }
            return
        }
        let e = errno
        guard e != EEXIST, Posix.info(after, episodeLinks: false) == nil else { throw PosixError.file(after, EEXIST) }
        guard [EPERM, ENOTSUP, EOPNOTSUPP, EXDEV, EMLINK].contains(e) else { throw PosixError.file(after, e) }
        try Posix.renameItem(from, after)
    }
}
