import CineviaProtocol

// MARK: Converter results across a restart (server session 41, job 35 item 4)
//
// A result arrives as `<target>.part` in the source (uploaded or written by the converter itself). The
// server reads its tech, renames it to `<target>` and registers it as a variant, then it writes the
// sidecars. If it fails (power outage on the Pi) between renaming and registering, `<target>` would lie in the
// source without a variant, and the next read would make a new film of it (second title, sidecar without the
// variant). Therefore the server notes the target in the job before renaming (`result_target`) and on
// start, before the first read, catches up on what was left behind. If it fails after registering, before the sidecars,
// the start writes the sidecars of the titles with a running job and a result once more.

extension Catalog {
    private struct Remark: Codable { var source: String; var path: String }

    /// Before renaming `.part`: where the result goes.
    func resultTargetRemark(_ z: ResultTarget) throws {
        let text = try Self.json(Remark(source: z.sourcePath, path: z.path))
        try db.withLock {
            let u = try db.instruction("UPDATE job SET result_target = ? WHERE id = ?")
            u.bindTo(1, text); u.bindTo(2, z.job)
            try u.done()
        }
    }

    /// On start before the first read. Returns the number of results caught up.
    @discardableResult
    func resultsCatchUp(now: Int64) async -> Int {
        let open: [(Int64, String)] = (try? db.withLock { () throws -> [(Int64, String)] in
            let s = try db.instruction("SELECT id, result_target FROM job WHERE result_target IS NOT NULL AND result IS NULL")
            var r: [(Int64, String)] = []
            while try s.line() { r.append((s.number(0), s.text(1))) }
            return r
        }) ?? []
        var backfilled = 0
        for (n, text) in open {
            let identifier = Self.jobId(n)
            guard let v = try? Self.fromJSON(Remark.self, text),
                  let (a, title, variant, _, _) = try? db.withLock({ try jobRaw(n) }) else { continue }
            let z = ResultTarget(job: n, title: title, original: variant, sourcePath: v.source, path: v.path,
                                 label: Self.fileNamePart(Self.label(a)), creation: a.creation)
            guard let info = Posix.info(z.full) else {
                // not renamed: the converter delivers again (`.part` stays there for it)
                logger.info("Result \(identifier): \(z.path) not there, the converter delivers it again")
                resultTargetDelete(n)
                continue
            }
            do {
                let e = try await TechnicalReader.readInto(path: z.full, size: info.size, kind: TechnicalReader.fileKind(z.full))
                if let reason = Self.resultCheck(e.tech, z.creation) {
                    logger.warning("Result \(identifier): \(z.path) does not match the job (\(reason.text)), left in place")
                    resultTargetDelete(n)
                    continue
                }
                let d = try resultAccept(z, e, info: info, now: now)
                backfilled += 1
                logger.notice("Result \(identifier): \(z.path) registered as \(d.id) after the restart (renamed before the outage, not registered)")
            } catch {
                logger.warning("Result \(identifier): \(z.path) not caught up: \(error)")
            }
        }
        // Registered, but maybe without a sidecar: rewrite the titles of running jobs with a result
        let title = (try? db.withLock { () throws -> [Int64] in
            let s = try db.instruction("SELECT DISTINCT title FROM job WHERE status = 'running' AND result IS NOT NULL")
            var r: [Int64] = []
            while try s.line() { r.append(s.number(0)) }
            return r
        }) ?? []
        for t in title { sidecarsWrite(title: t, now: now) }
        return backfilled
    }

    private func resultTargetDelete(_ n: Int64) {
        try? db.withLock {
            let u = try db.instruction("UPDATE job SET result_target = NULL WHERE id = ?")
            u.bindTo(1, n)
            try u.done()
        }
    }
}
