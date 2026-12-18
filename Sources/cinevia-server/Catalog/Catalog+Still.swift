import CineviaProtocol

/// Approval of stills (server session 73, job 68 item 2; owner decision 11 Dec 2026: show stills only after
/// review, prompted by a nude scene). A still from the converter is `unchecked`; until then neither
/// `/titles/{id}/images/backdrop` nor `Title.images` nor the title list show it (the previous fallback applies there), until someone
/// with `manage` approves it. Discarding deletes it, remembers the position and creates a new job that avoids all
/// discarded positions of the title. With `still_approval` off the server shows stills immediately.
extension Catalog {
    static let stillUnchecked = "unchecked"
    static let stillApproved = "approved"

    /// Without lock: may a still with this approval be shown?
    func stillVisible(_ approval: String) -> Bool { !stillApproval || approval == Self.stillApproved }

    /// From `SettingsStore.apply`. Changes the title list (backdrops), so discard the memory.
    func stillSet(approval: Bool) {
        db.withLock {
            guard stillApproval != approval else { return }
            stillApproval = approval
            titleMemory = nil
        }
    }

    /// Without lock. Titles with a still that may be shown (title list).
    func visibleStills() throws -> [Int64] {
        if !stillApproval { return try db.instruction("SELECT title FROM backdrop_image").allNumbers() }
        return try db.instruction("SELECT title FROM backdrop_image WHERE approval = 'approved'").allNumbers()
    }

    /// Without lock. Discarded positions of the title (seconds), oldest first.
    func discardedSeconds(_ title: Int64) throws -> [Double] {
        let s = try db.instruction("SELECT second FROM background_discarded WHERE title = ? AND second IS NOT NULL ORDER BY discarded, rowid")
        s.bindTo(1, title)
        var r: [Double] = []
        while try s.line() { if let x = s.decimalOrNil(0) { r.append(x) } }
        return r
    }

    /// `GET /stills`: unchecked ones (with `all` also approved ones), oldest first.
    func stills(all: Bool = false) throws -> StillList {
        try db.withLock {
            let afterId = Dictionary((try lines()).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var discarded: [Int64: Int] = [:]
            let v = try db.instruction("SELECT title, count(*) FROM background_discarded GROUP BY title")
            while try v.line() { discarded[v.number(0)] = Int(v.number(1)) }
            let s = try db.instruction(all
                ? "SELECT title, width, height, second, approval, created, checked, job FROM backdrop_image ORDER BY created, title"
                : "SELECT title, width, height, second, approval, created, checked, job FROM backdrop_image WHERE approval = 'unchecked' ORDER BY created, title")
            var r: [Still] = []
            while try s.line() {
                let t = s.number(0)
                r.append(stillItem(t, line: afterId[t], width: s.numberOrNil(1), height: s.numberOrNil(2),
                                          second: s.decimalOrNil(3), approval: s.text(4), created: s.number(5),
                                          checked: s.numberOrNil(6), job: s.numberOrNil(7), discarded: discarded[t] ?? 0))
            }
            return StillList(items: r, approvalNeeded: stillApproval)
        }
    }

    private func stillItem(_ t: Int64, line: TitleLine?, width: Int64?, height: Int64?, second: Double?, approval: String,
                                  created: Int64, checked: Int64?, job: Int64?, discarded: Int) -> Still {
        Still(titleId: Self.titleId(t), title: line?.identity.title ?? Self.titleId(t), year: line?.year,
                  image: "/api/v2/stills/\(Self.titleId(t))/image", width: width.map(Int.init), height: height.map(Int.init),
                  second: second, approval: approval, createdAt: TimeFormat.iso(created), checkedAt: checked.map(TimeFormat.iso),
                  jobId: job.map(Self.jobId), discarded: discarded)
    }

    /// One entry (after approving); nil without a still.
    func still(_ title: Int64) throws -> Still? {
        try stills(all: true).items.first { $0.titleId == Self.titleId(title) }
    }

    /// `POST /stills/{id}/approve`: nil without a still. Already approved: unchanged (idempotent).
    func stillApprove(_ title: Int64, now: Int64) throws -> (Still, changed: Bool)? {
        let changed = try db.withLock { () throws -> Bool? in
            let s = try db.instruction("SELECT approval FROM backdrop_image WHERE title = ?")
            s.bindTo(1, title)
            guard try s.line() else { return nil }
            guard s.text(0) != Self.stillApproved else { return false }
            let u = try db.instruction("UPDATE backdrop_image SET approval = 'approved', checked = ? WHERE title = ?")
            u.bindTo(1, now); u.bindTo(2, title)
            try u.done()
            try linesRenew([title])
            return true
        }
        guard let changed, let e = try still(title) else { return nil }
        return (e, changed)
    }

    /// `POST /stills/{id}/discard`: delete the image, remember the position, new job `backdrop_image` (manual, so
    /// assigned immediately) that avoids all discarded positions. nil without a still.
    func stillDiscard(_ title: Int64, now: Int64) async throws -> StillDiscarded? {
        let seconds = try db.withLock { () throws -> [Double]? in
            let s = try db.instruction("SELECT second, job FROM backdrop_image WHERE title = ?")
            s.bindTo(1, title)
            guard try s.line() else { return nil }
            let e = try db.instruction("INSERT INTO background_discarded (title, second, job, discarded) VALUES (?, ?, ?, ?)")
            e.bindTo(1, title); e.bindTo(2, s.decimalOrNil(0)); e.bindTo(3, s.numberOrNil(1)); e.bindTo(4, now)
            try e.done()
            let d = try db.instruction("DELETE FROM backdrop_image WHERE title = ?")
            d.bindTo(1, title)
            try d.done()
            try linesRenew([title])
            return try discardedSeconds(title)
        }
        guard let seconds else { return nil }
        var r = StillDiscarded(titleId: Self.titleId(title), discardedSeconds: seconds)
        do {
            let a = try await backgroundPrepare(JobCreation(kind: .backdrop, titleId: Self.titleId(title)))
            r.job = try jobCreate(a, now: now).0
        } catch let JobError.invalid(_, m) {
            r.reason = m.text
        } catch {
            r.reason = "\(error)"
        }
        return r
    }
}
