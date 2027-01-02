import CineviaProtocol

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: Checksums while scanning (server session 27, job 21 item 3)
//
// `POST /sources/{id}/scan` with `checksums: true` computes SHA-256 after ingesting over every video and
// disc image file of the scan that has none yet (new, changed or never computed). The sum is stored in
// `file.sha256`, is dropped as soon as size or modification time change (like the header sum), and goes into
// `File.sha256`, `Location.sha256`, `SourceItem.sha256`, the sidecar and the export.
//
// Throttled like the converter: outside `conversion_night_window` the scan waits; during a stream
// it reads through the read throttle (ReadThrottle.swift, like the technical data when ingesting). Cancel via
// `DELETE /jobs/{id}`; sums already computed stay. Ingesting other sources does not wait
// for it: the sums run outside the ingest queue.

extension Catalog {
    /// Bytes read per `pread`.
    static let checkPiece = 1 << 20

    /// Result of `checksumsCompute`.
    struct ChecksumRun: Sendable, Equatable {
        var computed = 0
        /// Changed, gone or unreadable while reading.
        var skipped = 0
        var canceled = false
    }

    /// Files of a scan without SHA-256 (no doubles, no missing ones, no `.part`), by path.
    func checksumsOpen(_ q: Source, subfolder: String?) throws -> [Place] {
        try db.withLock { () throws -> [Place] in
            let s = try db.instruction("""
                SELECT id, path, size, changed FROM file
                WHERE source = ? AND sha256 IS NULL AND double_from IS NULL AND missing IS NULL ORDER BY path
                """)
            s.bindTo(1, q.path)
            var r: [Place] = []
            while try s.line() {
                let p = s.text(1)
                guard ["video", "disc_image"].contains(MediaKind.kind(p)), !p.hasSuffix(".part"),
                      subfolder.map({ Self.liesUnder(p, $0) }) ?? true else { continue }
                r.append(Place(id: s.number(0), source: q.name, path: p, size: UInt64(clamping: s.number(2)), changed: s.number(3),
                             fullPath: q.path + "/" + p, sourcePath: q.path))
            }
            return r
        }
    }

    /// SHA-256 of the whole file, or nil if it is unreadable or no longer has `size`/`changed`.
    /// `piece` after every piece read (bytes); if it returns false, reading ends with nil.
    /// If the file is moved or renamed while reading (server session 41), the sum still counts:
    /// the same file was read through the open descriptor, size and time are unchanged, and
    /// ingesting moves the row with its sum to the new path (move). If another file now lies at the old path,
    /// the sum does not count.
    /// `readFile` (server session 43): reads a piece (descriptor, offset, length) elsewhere, e.g. on a thread with
    /// low priority (`ReadThrottle.inBackground`); nil or empty means error. Without it: `pread` here.
    static func checksum(_ path: String, size: UInt64, changed: Int64,
                           readFile: (@Sendable (Int32, off_t, Int) async -> [UInt8]?)? = nil,
                           piece: (Int) async -> Bool) async -> String? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var open = stat()
        guard fstat(fd, &open) == 0, UInt64(open.st_size) == size else { return nil }
        func equal() -> Bool {
            var st = stat()
            guard fstat(fd, &st) == 0, UInt64(st.st_size) == size, Posix.info(st).changed == changed else { return false }
            var atPath = stat()
            if stat(path, &atPath) != 0 { return errno == ENOENT }   // moved or deleted: the file that was read counts
            return atPath.st_dev == st.st_dev && atPath.st_ino == st.st_ino
        }
        guard equal() else { return nil }
        var h = SHA256()
        var buffer = [UInt8](repeating: 0, count: checkPiece)
        var fromPoint: off_t = 0
        while UInt64(fromPoint) < size {
            let r: Int
            if let readFile {
                guard let d = await readFile(fd, fromPoint, checkPiece), !d.isEmpty else { return nil }
                h.update(d)
                r = d.count
            } else {
                r = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, checkPiece, fromPoint) }
                guard r > 0 else { return nil }
                buffer.withUnsafeBufferPointer { h.update(UnsafeBufferPointer(rebasing: $0[0..<r])) }
            }
            fromPoint += off_t(r)
            guard await piece(r) else { return nil }
        }
        guard equal() else { return nil }
        return hex(h.finalize()).lowercased()
    }

    /// One piece with `pread` (shorter at the end of the file); empty on error or at the end.
    static func pieceRead(_ fd: Int32, _ fromPoint: off_t, _ n: Int) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: n)
        let r = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, n, fromPoint) }
        guard r > 0 else { return [] }
        if r < n { buffer.removeLast(n - r) }
        return buffer
    }

    /// Computes the open sums for scan `n` and writes progress and message into the job.
    func checksumsCompute(_ n: Int64, _ q: Source, subfolder: String?) async -> ChecksumRun {
        var run = ChecksumRun()
        guard let open = try? checksumsOpen(q, subfolder: subfolder) else { return run }
        let total = open.reduce(UInt64(0)) { $0 + $1.size }
        var doneBytes: UInt64 = 0
        var reported = RequestLimit.clock()
        func gb(_ b: UInt64) -> JSONValue { .number((Double(b) / 1e9 * 10).rounded() / 10) }
        func snapshot(_ i: Int) {
            scanStatus(n, .running, Message("scan_checksums", ["done": .whole(i), "total": .whole(open.count),
                                                               "gb_done": gb(doneBytes), "gb_total": gb(total)]),
                      progress: total == 0 ? 1 : min(0.999, Double(doneBytes) / Double(total)))
        }
        func canceled() -> Bool { (try? db.withLock { try jobRaw(n)?.0.status }) == .canceled }
        /// Wait outside the night window; false if canceled.
        func window(_ i: Int) async -> Bool {
            var reportedWait = false
            while let f = db.withLock({ conversionNightWindow }), !f.contains(NightWindow.minute(Posix.now)) {
                if canceled() { return false }
                if !reportedWait {
                    let text = db.withLock { conversionNightWindow.map { Self.time($0.from) + "-" + Self.time($0.to) } } ?? ""
                    scanStatus(n, .running, Message("scan_checksums_waiting", ["night_window": .text(text), "done": .whole(i),
                                                                              "total": .whole(open.count)]), progress: nil)
                    reportedWait = true
                }
                try? await Task.sleep(for: .seconds(checkWaitTick))
            }
            if reportedWait { snapshot(i) }
            return true
        }
        // Read on a low-priority thread (Background.swift) if the throttle has one
        let throttle = readThrottle
        let readFile: (@Sendable (Int32, off_t, Int) async -> [UInt8]?)?
        if let throttle, throttle.backdrop != nil {
            readFile = { @Sendable (fd: Int32, fromPoint: off_t, n: Int) async -> [UInt8]? in
                try? await throttle.inBackground { () -> [UInt8] in Self.pieceRead(fd, fromPoint, n) }
            }
        } else { readFile = nil }
        snapshot(0)
        for (i, o) in open.enumerated() {
            guard await window(i), !canceled() else { run.canceled = true; break }
            var next = true
            var first = true
            let sum = await Self.checksum(o.fullPath, size: o.size, changed: o.changed, readFile: readFile) { [self] r in
                doneBytes += UInt64(r)
                if RequestLimit.clock() - reported >= 2 {
                    reported = RequestLimit.clock()
                    if canceled() { next = false; return false }
                    snapshot(i)
                    guard await window(i) else { next = false; return false }
                }
                // Read in one go: only the first access to a file costs the head movement (ReadThrottle.swift)
                await readThrottle?.read(r, .checksum, follows: !first)
                first = false
                return true
            }
            guard next else { run.canceled = true; break }
            guard let sum else { run.skipped += 1; continue }
            let written = (try? db.withLock { () throws -> Bool in
                let u = try db.instruction("UPDATE file SET sha256 = ? WHERE id = ? AND size = ? AND changed = ?")
                u.bindTo(1, sum); u.bindTo(2, o.id); u.bindTo(3, Int64(o.size)); u.bindTo(4, o.changed)
                try u.done()
                return db.changedLines == 1
            }) ?? false
            guard written else { run.skipped += 1; continue }
            run.computed += 1
            // Moved while reading: do not write a sidecar next to the old path (it would be orphaned
            // there); ingesting moves the row including the sum and writes the sidecar at the new place.
            guard Posix.info(o.fullPath) != nil else {
                logger.info("SHA-256 \(q.name)/\(o.path): moved while reading, sum counts, sidecar with the move")
                continue
            }
            // Sidecar with `file.sha256`, for every title of this file
            let title = (try? db.withLock { () throws -> [Int64] in
                let s = try db.instruction("SELECT DISTINCT title FROM variant WHERE place = ?")
                s.bindTo(1, o.id)
                var r: [Int64] = []
                while try s.line() { r.append(s.number(0)) }
                return r
            }) ?? []
            for t in title { sidecarsWrite(title: t) }
            if !title.isEmpty { db.withLock { titleMemory = nil } }
        }
        if run.computed > 0 || run.skipped > 0 {
            logger.info("SHA-256 \(q.name)\(subfolder.map { "/" + $0 } ?? ""): \(run.computed) computed, \(run.skipped) skipped\(run.canceled ? ", canceled" : "")")
        }
        return run
    }
}
