import CineviaProtocol

// MARK: Files in motion (server session 41, job 35 item 3)
//
// If a file is moved, renamed or deleted while someone is playing it, the catalog learns
// that only on the read after the observer's quiet period (move: same size and header checksum, the row
// moves to the new path with identifier, progress and watchlist; otherwise `missing` or gone). Until then
// every request would run into `ENOENT`. A `404 file_missing` sounds final, and a player gives up although the
// file is playable again under the same identifier in a minute. Therefore, in this window,
// `503 file_moving` with `Retry-After` (seconds until the read). What is already open continues:
// range stream and HLS segment read to the end via the opened descriptor (on Linux and macOS a
// renamed or deleted file stays readable until it is closed); if it gets shorter, the response ends
// by dropping the connection (`DeliveryError.shorter`), the client does not hang.
//
// Without an observer (network drive, observer off) no read comes in the foreseeable future: then 404 as before.

extension Catalog {
    /// The observer has reported changes in these sources (paths); their read has been triggered.
    func triggered(_ sources: Set<String>) {
        let t = RequestLimit.clock()
        triggeredStatus.withLockedValue { for q in sources { $0[q] = t } }
    }

    /// A read from `start` is done: what was triggered before (for `only` or all) is handled.
    func triggeredHandled(_ sources: [Source], only: Source?, start: Double) {
        let paths = only.map { [$0.path] } ?? sources.map(\.path)
        triggeredStatus.withLockedValue { a in
            for p in paths where (a[p] ?? .infinity) <= start { a[p] = nil }
        }
    }

    /// The file `o` is missing at its path, its source is there. If the read can soon clarify whether it was only
    /// moved, the seconds until then (for `Retry-After`); nil if the catalog already knows it
    /// (row `missing`) or no read is in sight.
    func moving(_ o: Place) -> Int? {
        let known = (try? db.withLock { () throws -> Bool in
            let s = try db.instruction("SELECT missing IS NOT NULL FROM file WHERE id = ?")
            s.bindTo(1, o.id)
            return try s.line() ? s.number(0) != 0 : true
        }) ?? true
        if known { return nil }
        if triggeredStatus.withLockedValue({ $0[o.sourcePath] != nil }) || ingestState.withLockedValue({ $0.runningSince != nil }) {
            return 10
        }
        return pending?(o.sourcePath, o.fullPath).map { Int($0) + 2 }
    }

    /// Error for a file that is missing at its path: `moving` or `fileMissing`.
    func missingError(_ o: Place) -> DeliveryError {
        moving(o).map { .moving(seconds: $0) } ?? .fileMissing
    }
}
