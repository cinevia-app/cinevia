import CineviaProtocol

/// Why a scan is not created (`POST /sources/{id}/scan`, MCP `scan_source`).
enum ScanError: Error {
    /// One is already running for the source (409 with its `job_id`).
    case alreadyRunning(Job)
    /// `path` is not a subfolder of the source (absolute, `.`/`..`, hidden, link).
    case pathInvalid
    /// The folder does not exist (404).
    case folderMissing(String)
    /// Too little space in the data folder (507): the catalog could break off while writing.
    case spaceLow(Message)
}

/// Scans as jobs (server session 26, job 20 item 2). Like the converter's jobs, a scan is stored
/// in the table `job` (`kind = 'scan'`, without title and variant), so that `GET /jobs/{id}`
/// and `/events` show it; the converter never fetches it, and the queue and overview
/// leave it out. It runs in the server itself, in the queue of the other ingests (schedule, observer):
/// `waiting` until the queue is free, then `running`, then `done` or `error`.
extension Catalog {
    /// Check `path` from `ScanRequest` or `GET /sources/{id}/content`: relative to the source, every part
    /// a folder, no link (except one that ingesting followed), not hidden (except the conversion folder directly in the source, which
    /// ingesting reads too). nil: the whole source.
    static func subfolder(_ q: Source, _ path: String?, followed: Set<String> = []) throws -> String? {
        guard let raw = path else { return nil }
        let parts = raw.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }
        guard !raw.hasPrefix("/"), !raw.contains("\0") else { throw ScanError.pathInvalid }
        for (i, t) in parts.enumerated() where t == "." || t == ".." || (t.hasPrefix(".") && !(i == 0 && t == Posix.conversionFolder)) {
            throw ScanError.pathInvalid
        }
        var p = q.path
        for t in parts {
            p += "/" + t
            // A folder link only if ingesting followed it (`followed`, LinkRule.swift)
            if Posix.isLink(p), !followed.contains(p) { throw ScanError.pathInvalid }
            guard Posix.info(p)?.isDirectory == true else { throw ScanError.folderMissing(parts.joined(separator: "/")) }
        }
        return parts.joined(separator: "/")
    }

    /// Creates the scan (`waiting`) or throws `alreadyRunning` or `spaceLow`. Check and create in one transaction,
    /// so that two concurrent requests do not create two scans of the same source.
    func scanCreate(_ q: Source, subfolder: String?, checksums: Bool, now: Int64) throws -> Job {
        if let m = spaceLow?() { throw ScanError.spaceLow(m) }
        var p: [String: JSONValue] = [:]
        if let subfolder { p["path"] = .text(subfolder) }
        if checksums { p["checksums"] = .bool(true) }
        let json = try Self.json(JobCreation(kind: .scan, sourceId: q.id, parameter: p.isEmpty ? nil : p))
        let m = Message("scan_waiting")
        let a = try db.withLock { () throws -> Job in
            try db.transaction {
                let s = try db.instruction("""
                    SELECT \(Self.columns) FROM job
                    WHERE kind = 'scan' AND status IN ('waiting', 'running') AND json_extract(creation, '$.source_id') = ? LIMIT 1
                    """)
                s.bindTo(1, q.id)
                if try s.line() { throw ScanError.alreadyRunning(try jobFrom(s)) }
                let i = try db.instruction("INSERT INTO job (kind, status, creation, progress, message, message_code, created) VALUES ('scan', 'waiting', ?, 0, ?, ?, ?)")
                i.bindTo(1, json); i.bindTo(2, m.text); i.bindTo(3, m.code); i.bindTo(4, now)
                try i.done()
                return try jobRaw(db.lastLine)!.0
            }
        }
        report(a)
        return a
    }

    /// Runs a created scan and returns it finished (`done` or `error`). Events
    /// `scan.started` and `scan.finished` (with `new`, `changed`, `removed`) and `job.changed`.
    @discardableResult
    func scanRun(_ a: Job, _ q: Source) async -> Job {
        guard let n = Catalog.jobNumber(a.id) else { return a }
        let subfolder = a.parameter?["path"]?.text
        let checksums = a.parameter?["checksums"] == .bool(true)
        let base: [String: JSONValue] = ["job_id": .text(a.id), "source_id": .text(q.id)]
        do {
            let e = try await ingest(sources, only: q, subfolder: subfolder, started: { [self] in
                scanStatus(n, .running, Message("scan_reading", ["source_id": .text(q.id), "subfolder": .text(subfolder.map { " (\($0))" } ?? "")]), progress: 0)
                events?.sendMessage(.scanStarted, base)
            })
            var values: [String: JSONValue] = ["total": .whole(e.total), "new": .whole(e.new), "changed": .whole(e.changed),
                                             "removed": .whole(e.removed), "title_new": .whole(e.titleNew), "title_removed": .whole(e.titleRemoved)]
            var code = "scan_done"
            if checksums {
                let p = await checksumsCompute(n, q, subfolder: subfolder)
                if p.canceled {
                    events?.sendMessage(.scanFinished, base)
                    return (try? db.withLock { try jobRaw(n)?.0 }) ?? a
                }
                values["checksums"] = .whole(p.computed); values["skipped"] = .whole(p.skipped)
                code = "scan_done_with_checksums"
            }
            let r = scanStatus(n, .done, Message(code, values), progress: 1)
            events?.sendMessage(.scanFinished, base.merging(["progress": .number(1), "new": .whole(e.new), "changed": .whole(e.changed),
                                                            "removed": .whole(e.removed)]) { a, _ in a })
            return r ?? a
        } catch {
            logger.error("Scan \(a.id) (\(q.name)): \(error)")
            let r = scanStatus(n, .failure, Message("scan_error", ["error": .text("\(error)")]), progress: nil)
            events?.sendMessage(.scanFinished, base)
            return r ?? a
        }
    }

    /// Write and report the state of a scan (`job.changed`).
    @discardableResult
    func scanStatus(_ n: Int64, _ status: JobStatus, _ m: Message, progress: Double?, now: Int64 = Posix.now) -> Job? {
        let values = m.valuesOrNil.flatMap { try? Self.json($0) }
        let a = try? db.withLock { () throws -> Job? in
            let u = try db.instruction("""
                UPDATE job SET status = ?1, progress = coalesce(?2, progress), message = ?3, message_code = ?4, message_values = ?5,
                    started = CASE WHEN ?1 = 'running' THEN ?6 ELSE started END,
                    finished = CASE WHEN ?1 IN ('done', 'error') THEN ?6 ELSE finished END
                WHERE id = ?7 AND kind = 'scan' AND status IN ('waiting', 'running')
                """)
            u.bindTo(1, status.rawValue)
            if let progress { u.bindTo(2, progress) }
            u.bindTo(3, m.text); u.bindTo(4, m.code)
            if let values { u.bindTo(5, values) }
            u.bindTo(6, now); u.bindTo(7, n)
            try u.done()
            return try jobRaw(n)?.0
        }
        if let a { report(a) }
        return a ?? nil
    }

    /// At startup: scans that were still open at the last shutdown are lost (`error`). Only the
    /// running server calls this, not `backup` or `export`, which open the same catalog.
    func openScansStop(now: Int64) throws {
        let m = Message("scan_restart")
        try db.withLock {
            let u = try db.instruction("UPDATE job SET status = 'error', message = ?, message_code = ?, message_values = NULL, finished = ? WHERE kind = 'scan' AND status IN ('waiting', 'running')")
            u.bindTo(1, m.text); u.bindTo(2, m.code); u.bindTo(3, now)
            try u.done()
        }
    }
}

// MARK: Content of a source

extension Catalog {
    /// `GET /sources/{id}/content` (server session 26): every file under the source (or `subfolder`)
    /// as it lies on the disk, sorted by `path`; hidden items and folder links not followed are left out as
    /// when ingesting, sidecars are included. Plus from the catalog the variants (`file_ids`, for hard links
    /// and links those of the main file), the sidecar state and `available_reason`. `fromPoint` from the cursor `s<n>`.
    func sourceContent(_ q: Source, subfolder: String?, mediaKinds: Set<String>, sidecar: String?, limit: Int, fromPoint: Int) throws -> Listing<SourceItem> {
        let root = subfolder.map { q.path + "/" + $0 } ?? q.path
        var items: [SourceItem] = []
        let followed = followedFolder
        func run(_ rel: String) {
            let full = rel.isEmpty ? root : root + "/" + rel
            let names = Posix.items(full)
            let present = Set(names)
            for name in names where !name.hasPrefix(".") || (rel.isEmpty && subfolder == nil && Posix.conversionFolders.contains(name)) {
                let r = rel.isEmpty ? name : rel + "/" + name
                let p = root + "/" + r
                guard let i = Posix.info(p) else { continue }
                if i.isDirectory {
                    if !Posix.isLink(p) || followed.contains(p) { run(r) }
                    continue
                }
                guard i.isFile else { continue }
                let path = subfolder.map { $0 + "/" + r } ?? r
                var e = SourceItem(path: path, size: Int64(i.size), changedAt: TimeFormat.iso(i.changed),
                                       mediaKind: CineviaProtocol.MediaKind(rawValue: MediaKind.kind(name)))
                if let file = SidecarPerFile.fileName(of: name) {
                    if !present.contains(file) { e.sidecar = "orphaned" }
                } else if ["video", "disc_image"].contains(e.mediaKind.rawValue) {
                    e.sidecar = SidecarPerFile.suffixes.contains { present.contains(name + $0) } ? "present" : "missing"
                }
                items.append(e)
            }
        }
        run("")
        items.sort { $0.path < $1.path }
        // Variants per path from the catalog (for an orphaned sidecar those of the missing file)
        let (variants, copied, missing, sums) = try db.withLock { () throws -> ([String: [Int64]], Set<String>, Set<String>, [String: (UInt64, Int64, String)]) in
            let s = try db.instruction("""
                SELECT d.id, d.path, f.id, d.missing FROM file d JOIN variant f ON f.place = coalesce(d.double_from, d.id)
                WHERE d.source = ? ORDER BY f.id
                """)
            s.bindTo(1, q.path)
            var r: [String: [Int64]] = [:], k = Set<String>(), method = Set<String>()
            while try s.line() {
                let path = s.text(1)
                r[path, default: []].append(s.number(2))
                if beingCopied.contains(s.number(0)) { k.insert(path) }
                if s.numberOrNil(3) != nil { method.insert(path) }
            }
            // SHA-256 from a scan with `checksums` (for doubles that of the main file)
            let h = try db.instruction("""
                SELECT d.path, d.size, d.changed, coalesce(d.sha256, h.sha256) FROM file d LEFT JOIN file h ON h.id = d.double_from
                WHERE d.source = ? AND coalesce(d.sha256, h.sha256) IS NOT NULL
                """)
            h.bindTo(1, q.path)
            var sums: [String: (UInt64, Int64, String)] = [:]
            while try h.line() { sums[h.text(0)] = (UInt64(clamping: h.number(1)), h.number(2), h.text(3)) }
            return (r, k, method, sums)
        }
        for i in items.indices {
            var path = items[i].path
            if items[i].sidecar == "orphaned" { path = SidecarPerFile.fileName(of: path) ?? path }
            if let f = variants[path] { items[i].fileIds = f.map(Self.fileId) }
            if items[i].sidecar == "orphaned" { items[i].availableReason = missing.contains(path) ? "disc_image_missing" : nil }
            else if copied.contains(path) { items[i].availableReason = "being_copied" }
            // Only as long as the file on disk is still as it was when computed
            if items[i].sidecar != "orphaned", let (g, t, h) = sums[path], g == UInt64(items[i].size),
               TimeFormat.iso(t) == items[i].changedAt { items[i].sha256 = h }
        }
        let filtered = items.filter { (mediaKinds.isEmpty || mediaKinds.contains($0.mediaKind.rawValue)) && (sidecar == nil || $0.sidecar == sidecar) }
        let page = Array(filtered.dropFirst(fromPoint).prefix(limit))
        return Listing(page, next: fromPoint + limit < filtered.count ? "s\(fromPoint + limit)" : nil)
    }
}
