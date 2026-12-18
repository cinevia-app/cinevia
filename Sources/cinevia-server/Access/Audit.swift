import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers

/// Audit log: pairing, token, revocation, match changes, export. One JSON line per item.
///
/// On disk (server session 42, docs/operations.md "What the Pi writes"): the server only appends to
/// `<data>/audit.jsonl` and never rewrites. Once the segment is large (one sixteenth of the limit) or old
/// (one twelfth of the retention period) enough, it renames it to `audit-<time of last item>-<lines>.jsonl` and
/// starts a new one. What gets dropped is always one whole segment, the oldest: when its last item is older
/// than `days`, or as long as everything together takes more than `bytes`. This way the limit costs the SD card
/// not a single extra write (previously: the whole file rewritten every 1000 items), and a thousand
/// failed attempts no longer push out the history.
///
/// Memory holds the newest `keep` items; older pages of `GET /audit` are read from the
/// segments. Without a path, memory only (tests).
final class Audit: Sendable {
    struct Limits: Sendable, Equatable {
        /// Segments whose last item is older are dropped; 0 = no retention period.
        var days = 90
        /// At most this many bytes on disk; 0 = no limit.
        var bytes: Int64 = 50 << 20

        /// A segment is closed when it is this large ...
        var sectionBytes: Int64 { bytes > 0 ? max(64 << 10, bytes / 16) : 4 << 20 }
        /// ... or its first item this old.
        var sectionSeconds: Int64 { days > 0 ? max(86400, Int64(days) * 86400 / 12) : 30 * 86400 }
    }

    /// Closed segment; the time of the last item and the line count are in the name.
    struct Segment: Sendable, Equatable {
        var name: String
        var to: Int64
        var lines: Int
        var bytes: Int64
    }

    let path: String?
    let keep: Int
    let limits: Limits
    /// `written`: sequence number after the newest item (all on disk at startup, plus those since),
    /// for a cursor that does not shift while writing. `down`: number of the oldest one that still exists.
    private struct Status {
        var items: [AuditItem] = []
        var written = 0
        var down = 0
        var sections: [Segment] = []
        var activeLines = 0
        var activeBytes: Int64 = 0
        /// Time of the first item in the active segment.
        var activeSince: Int64?
        var activeTo: Int64 = 0
    }
    private let snapshot = NIOLockedValueBox(Status())

    private var folder: String { path.map { Posix.parentFolder($0) } ?? "." }

    init(path: String? = nil, keep: Int = 1000, limits: Limits = Limits(), now: Int64 = Posix.now) {
        self.path = path
        self.keep = max(1, keep)
        self.limits = limits
        guard let path else { return }
        var s = Status()
        s.sections = Self.sections(in: Posix.parentFolder(path))
        let active = Self.lines(path)
        s.activeLines = active.count
        s.activeBytes = Posix.info(path).map { Int64($0.size) } ?? 0
        var newest = active.compactMap(Self.item)
        s.activeSince = newest.first.flatMap { TimeFormat.fromISO($0.time) }
        s.activeTo = newest.last.flatMap { TimeFormat.fromISO($0.time) } ?? 0
        // Fill memory with the newest: if the active segment is not enough, the closed ones from the back
        for a in s.sections.reversed() where newest.count < self.keep {
            newest = Self.lines(Posix.parentFolder(path) + "/" + a.name).compactMap(Self.item) + newest
        }
        s.items = Array(newest.suffix(self.keep))
        s.written = s.sections.reduce(0) { $0 + $1.lines } + s.activeLines
        snapshot.withLockedValue { $0 = s }
        cleanup(now: now)
    }

    private static func lines(_ path: String) -> [Substring] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n")
    }

    private static func item(_ line: Substring) -> AuditItem? {
        guard var a = try? JSONDecoder().decode(AuditItem.self, from: LegacyV1.storedData(Data(line.utf8))) else { return nil }
        a.from = LegacyV1.auditSource(a.from)
        return a
    }

    /// `audit-20261111T093000Z-412.jsonl` -> time of the last item and lines.
    static func section(_ name: String, bytes: Int64) -> Segment? {
        guard name.hasPrefix("audit-"), name.hasSuffix(".jsonl") else { return nil }
        let parts = name.dropFirst(6).dropLast(6).split(separator: "-")
        guard parts.count == 2, let lines = Int(parts[1]), lines >= 0, parts[0].utf8.count == 16 else { return nil }
        let z = parts[0]   // YYYYMMDDTHHMMSSZ
        let iso = "\(z.prefix(4))-\(z.dropFirst(4).prefix(2))-\(z.dropFirst(6).prefix(2))T\(z.dropFirst(9).prefix(2)):\(z.dropFirst(11).prefix(2)):\(z.dropFirst(13).prefix(2))Z"
        guard let to = TimeFormat.fromISO(iso) else { return nil }
        return Segment(name: name, to: to, lines: lines, bytes: bytes)
    }

    static func sectionName(to: Int64, lines: Int) -> String {
        let iso = TimeFormat.iso(to)   // 2026-11-11T09:30:00Z
        return "audit-" + iso.filter { $0 != "-" && $0 != ":" } + "-\(lines).jsonl"
    }

    /// Closed segments in the folder, oldest first (the name orders them).
    static func sections(in folder: String) -> [Segment] {
        Posix.items(folder).sorted().compactMap { n in section(n, bytes: Posix.info(folder + "/" + n).map { Int64($0.size) } ?? 0) }
    }

    func writeFile(_ kind: String, from: String, target: String? = nil, _ text: String, now: Int64 = Posix.now) {
        let e = AuditItem(time: TimeFormat.iso(now), kind: kind, from: from, target: target, text: text)
        snapshot.withLockedValue { s in
            s.items.append(e)
            s.written += 1
            if s.items.count > keep { s.items.removeFirst(s.items.count - keep) }
            guard let path else { s.down = s.written - s.items.count; return }
            let line = Data((String(decoding: JSON.encode(e), as: UTF8.self) + "\n").utf8)
            if !FileManager.default.fileExists(atPath: path) {
                _ = FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            if let h = FileHandle(forWritingAtPath: path) {
                h.seekToEndOfFile(); h.write(line); try? h.close()
                s.activeLines += 1
                s.activeBytes += Int64(line.count)
                s.activeSince = s.activeSince ?? now
                s.activeTo = max(s.activeTo, now)
                WriteCounter.shared.count(.audit, bytes: line.count)
            }
            Self.rotate(&s, path: path, limits: limits, now: now)
        }
    }

    /// Apply retention period and limit, even without a new item (at startup and hourly).
    func cleanup(now: Int64 = Posix.now) {
        guard let path else { return }
        snapshot.withLockedValue { Self.rotate(&$0, path: path, limits: limits, now: now) }
    }

    /// Close the active segment if it is large or old enough; then remove the oldest segments.
    private static func rotate(_ s: inout Status, path: String, limits g: Limits, now: Int64) {
        let folder = Posix.parentFolder(path)
        if s.activeLines > 0, s.activeBytes >= g.sectionBytes || (s.activeSince.map { now - $0 >= g.sectionSeconds } ?? false) {
            // two segments with the same last second: the name must still be new and sort later
            var to = max(s.activeTo, (s.sections.last?.to ?? 0) + 1)
            var name = sectionName(to: to, lines: s.activeLines)
            while Posix.info(folder + "/" + name) != nil { to += 1; name = sectionName(to: to, lines: s.activeLines) }
            if rename(path, folder + "/" + name) == 0 {
                s.sections.append(Segment(name: name, to: to, lines: s.activeLines, bytes: s.activeBytes))
                s.activeLines = 0; s.activeBytes = 0; s.activeSince = nil; s.activeTo = 0
            }
        }
        // A clock before 2020 is not set (Pi without network after power-on): then remove nothing by age
        let deadline = g.days > 0 && now > 1_577_836_800 ? now - Int64(g.days) * 86400 : Int64.min
        func used() -> Int64 { s.sections.reduce(s.activeBytes) { $0 + $1.bytes } }
        while let a = s.sections.first, a.to < deadline || (g.bytes > 0 && used() > g.bytes) {
            guard unlink(folder + "/" + a.name) == 0 || errno == ENOENT else { break }
            s.sections.removeFirst()
            s.down += a.lines
        }
    }

    /// Items and bytes on disk, time of the oldest segment (for `GET /metrics`).
    var allocation: (items: Int, bytes: Int64, sections: Int) {
        snapshot.withLockedValue { s in
            (path == nil ? s.items.count : s.written - s.down, s.sections.reduce(s.activeBytes) { $0 + $1.bytes }, s.sections.count + (s.activeLines > 0 ? 1 : 0))
        }
    }

    /// Newest first.
    func items(limit: Int) -> [AuditItem] { page(limit: limit, before: nil).items }

    /// Newest first, `limit` items older than the sequence number `before` (nil: from the newest).
    /// `next` is the number of the oldest one returned; nil if nothing older is left.
    /// The number counts all items on disk, so new ones do not shift the pages. Whatever is no longer in
    /// memory comes from the segments.
    func page(limit: Int, before: Int?) -> (items: [AuditItem], next: Int?) {
        let (part, from, down, readFile): ([AuditItem], Int, Int, [(file: String, fromPoint: Int, count: Int)]) = snapshot.withLockedValue { s in
            let first = s.written - s.items.count          // number of items[0]
            let down = path == nil ? first : s.down
            let end = max(min(before ?? s.written, s.written), down)     // exclusive
            let from = max(end - max(0, limit), down)
            let inMemory = Array(s.items[max(from - first, 0)..<max(end - first, 0)].reversed())
            guard from < first, let path else { return (inMemory, from, down, []) }
            // Rest [from, min(end, first)) from the files: per file the range of its lines
            var readFile: [(String, Int, Int)] = []
            var beginning = s.down
            let to = min(end, first)
            let folder = Posix.parentFolder(path)
            for (file, lines) in s.sections.map({ (folder + "/" + $0.name, $0.lines) }) + [(path, s.activeLines)] {
                let a = max(from, beginning), b = min(to, beginning + lines)
                if a < b { readFile.append((file, a - beginning, b - a)) }
                beginning += lines
            }
            return (inMemory, from, down, readFile)
        }
        // read outside the lock (up to a few megabytes per segment); oldest file first
        var older: [AuditItem] = []
        for l in readFile {
            older += Self.lines(l.file).dropFirst(l.fromPoint).prefix(l.count).compactMap(Self.item)
        }
        return (part + older.reversed(), from > down ? from : nil)
    }
}

/// Failed attempts and requests per source address for `/pairing`: whoever guesses wrong too often or starts too many
/// pairings is rejected with 429 for `lock` seconds.
final class AttemptLimit: Sendable {
    let window: Int64
    let atMostError: Int
    let atMostRequests: Int
    let lock: Int64
    private struct Source { var failure: [Int64] = []; var requests: [Int64] = []; var lockedTo: Int64 = 0 }
    private let snapshot = NIOLockedValueBox<[String: Source]>([:])

    init(window: Int64 = 900, atMostError: Int = 10, atMostRequests: Int = 20, lock: Int64 = 900) {
        self.window = window
        self.atMostError = atMostError
        self.atMostRequests = atMostRequests
        self.lock = lock
    }

    /// Remaining lock time in seconds, nil = not locked.
    func locked(_ q: String, now: Int64) -> Int64? {
        snapshot.withLockedValue { s in
            guard let x = s[q], x.lockedTo > now else { return nil }
            return x.lockedTo - now
        }
    }

    /// Counts a failed attempt (wrong code, unknown pairing). true = locked now.
    func failure(_ q: String, now: Int64) -> Bool { count(q, now: now, failure: true) }

    /// Counts a new pairing request. true = locked now.
    func request(_ q: String, now: Int64) -> Bool { count(q, now: now, failure: false) }

    private func count(_ q: String, now: Int64, failure: Bool) -> Bool {
        snapshot.withLockedValue { s in
            // forget old sources so that the table does not grow
            if s.count > 4096 { s = s.filter { $0.value.lockedTo > now || ($0.value.failure + $0.value.requests).contains { $0 > now - window } } }
            var x = s[q] ?? Source()
            x.failure.removeAll { $0 <= now - window }
            x.requests.removeAll { $0 <= now - window }
            if failure { x.failure.append(now) } else { x.requests.append(now) }
            let shouldLock = x.failure.count >= atMostError || x.requests.count > atMostRequests
            if shouldLock { x.lockedTo = now + lock; x.failure = []; x.requests = [] }
            s[q] = x
            return shouldLock
        }
    }
}
