#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaCore
import CineviaProtocol

/// Result of `recognize_subtitles` (server session 46, docs/converter.md): the converter delivers WebVTT
/// (`PUT /jobs/{id}/result`, `Content-Type: text/vtt`), the server checks it and stores it as a subtitle file next to
/// the variant's file (`Film (2001).de.ocr.vtt`). There `SubtitleFiles` finds it like any other file: as a track from
/// 10001 in `/subtitles`, in negotiation and in the HLS remux, with "(recognized)" in the name. The original stays unchanged.
extension Catalog {
    /// Largest accepted text (a feature film with 1500 lines is about 100 KB).
    static let detectedAtMost = 4 << 20

    /// Checks WebVTT: UTF-8, header `WEBVTT`, timestamps per cue (start not before the previous one, end after the start,
    /// within the running time plus one minute if it is known), at least one cue. Returns the text without BOM.
    static func webvttCheck(_ b: [UInt8], duration: Double?) throws -> String { try webvttChecked(b, duration: duration).text }

    /// Like `webvttCheck`, plus the number of items (cues).
    static func webvttChecked(_ b: [UInt8], duration: Double?) throws -> (text: String, items: Int) {
        func wrong(_ reason: String) -> JobError { .invalid(field: "result", message: Message("subtitle_invalid", ["reason": .text(reason)])) }
        guard b.count <= detectedAtMost else { throw wrong("larger than \(detectedAtMost) bytes") }
        var text = String(decoding: b, as: UTF8.self)
        // `decoding` replaces invalid sequences with U+FFFD: then the bytes no longer match
        guard text.utf8.elementsEqual(b) else { throw wrong("not UTF-8") }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map {
            $0.hasSuffix("\r") ? String($0.dropLast()) : String($0)
        }
        guard let header = lines.first, header == "WEBVTT" || header.hasPrefix("WEBVTT ") || header.hasPrefix("WEBVTT\t") else { throw wrong("WEBVTT header missing") }
        var before = -1.0, cues = 0
        for (i, z) in lines.enumerated() where z.contains("-->") {
            let parts = z.split(separator: "-->", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, let from = time(parts[0]), let to = time(parts[1].split(separator: " ").first.map(String.init) ?? "") else {
                throw wrong("timestamp in line \(i + 1)")
            }
            guard to > from else { throw wrong("end before start in line \(i + 1)") }
            guard from >= before else { throw wrong("times not ascending in line \(i + 1)") }
            if let duration, to > duration + 60 { throw wrong("past the end of the film in line \(i + 1)") }
            before = from
            cues += 1
        }
        guard cues > 0 else { throw wrong("no line") }
        return (text, cues)
    }

    /// Forced subtitles (server session 71, owner 26.11.2026): fewer than this many items per two minutes
    /// of running time means "overlays only". On the Pi (259 tracks) the gap lay between 1.43 and 9.14.
    static let forcedThreshold = 4.0

    /// Are `items` in `duration` seconds only overlays? Never without a known running time (better an
    /// overlay track as "German" than a full track as forced).
    static func onlyOverlays(items: Int, duration: Double?) -> Bool {
        guard let duration, duration.isFinite, duration > 0 else { return false }
        return Double(items) / (duration / 120) < forcedThreshold
    }

    /// For the log: "forced: 7 items in 97 min".
    static func forcedText(items: Int, duration: Double) -> String {
        "forced: \(items) \(items == 1 ? "item" : "items") in \(Int(saturating: (duration / 60).rounded())) min"
    }

    /// `hh:mm:ss.mmm` or `mm:ss.mmm` in seconds.
    static func time(_ t: String) -> Double? {
        let s = t.split(separator: " ").first.map(String.init) ?? ""
        let parts = s.split(separator: ":")
        guard (2...3).contains(parts.count), let sec = Double(parts.last!), sec >= 0, sec < 60 else { return nil }
        var r = sec, factor = 60.0
        for t in parts.dropLast().reversed() {
            guard let n = Int(t), n >= 0, t.allSatisfy(\.isNumber) else { return nil }
            r += Double(n) * factor
            factor *= 60
        }
        return r
    }

    /// Name of the subtitle file next to `video`: language as two letters if there are any, with `forced` then
    /// `forced`, then `ocr`; if the name already exists, `ocr-2` to `ocr-9` (never over an existing file).
    static func detectedPath(video: String, language: String, forced: Bool = false) -> String? {
        let folder = Posix.parentFolder(video), name = Posix.filename(video)
        let base = name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
        let s = (language == "und" ? "" : "." + (LanguageCode.twoLetters(language) ?? language)) + (forced ? ".forced" : "") // language-check: german-data
        for n in 1...9 {
            let p = "\(folder)/\(base)\(s).\(n == 1 ? "ocr" : "ocr-\(n)").vtt"
            if Posix.info(p, episodeLinks: false) == nil { return p }
        }
        return nil
    }

    /// `PUT /jobs/{id}/result` with `text/vtt`: check, store, finish the job. `addition` for the log
    /// ("forced: 7 items in 97 min" or empty).
    func subtitleAccept(_ n: Int64, text b: [UInt8], token: Int64, now: Int64) throws -> (Job, path: String, addition: String) {
        let (path, addition) = try db.withLock { () throws -> (String, String) in
            try db.transaction {
                let s = try db.instruction("SELECT kind, status, editor_token, creation FROM job WHERE id = ?")
                s.bindTo(1, n)
                guard try s.line() else { throw JobError.notFound }
                let id = Self.jobId(n)
                guard s.text(1) == JobStatus.running.rawValue, s.numberOrNil(2) == token else {
                    throw notAssigned(n, id: id, status: s.text(1), token: token)
                }
                guard s.text(0) == JobKind.recognizeSubtitles.rawValue else {
                    throw JobError.invalid(field: "result", message: Message("subtitles_recognize_only", ["job_id": .text(id)]))
                }
                let creation = try Self.fromJSON(JobCreation.self, s.text(3))
                let (variant, _, tech) = try variantFor(creation)
                let (text, items) = try Self.webvttChecked(b, duration: tech.duration)
                let forced = Self.onlyOverlays(items: items, duration: tech.duration)
                guard let place = try places("SELECT d.id, d.source, d.path, d.size, d.changed FROM file d JOIN variant f ON f.place = d.id WHERE f.id = ?", variant).first,
                      Posix.info(place.fullPath) != nil else {
                    throw JobError.invalid(field: "result", message: Message("subtitle_store", ["reason": .text("variant file missing")]))
                }
                let language = creation.parameter?["language"]?.text ?? "und" // language-check: german-data
                guard let target = Self.detectedPath(video: place.fullPath, language: language, forced: forced) else {
                    throw JobError.invalid(field: "result", message: Message("subtitle_store", ["reason": .text("already nine recognized files")]))
                }
                do { try Posix.writeNew(target, Array(text.utf8), like: place.fullPath) } catch {
                    throw JobError.invalid(field: "result", message: Message("subtitle_store", ["reason": .text("\(error)")]))
                }
                let u = try db.instruction("""
                    UPDATE job SET status = 'done', progress = 1, message = ?, finished = ?, deadline_to = NULL, remaining_time = NULL,
                        message_code = ?, message_values = ?, result_info = ? WHERE id = ?
                    """)
                // with code (server session 47): clients find the file in `message_values.file` instead of in the text
                let m = Message("subtitles_recognized", ["file": .text(Posix.filename(target))])
                u.bindTo(1, m.text); u.bindTo(2, now); u.bindTo(3, m.code); u.bindTo(4, try Self.json(m.values))
                u.bindTo(5, try Self.json(Job.Outcome(forced: forced, items: items))); u.bindTo(6, n)
                do { try u.done() } catch { Posix.delete(target); throw error }
                return (target, forced ? Self.forcedText(items: items, duration: tech.duration ?? 0) : "")
            }
        }
        guard let a = try job(n, now: now) else { throw JobError.notFound }
        events?.sendMessage(.jobChanged, ["job_id": .text(a.id), "status": .text(a.status.rawValue), "progress": .number(1)])
        return (a, path, addition)
    }
}
