import NIOConcurrencyHelpers

/// Receipt confirmation on fetch (server session 52, job 46 item 2, docs/server.md "Vergabe").
///
/// A converter that sends `confirm_receipt: true` when fetching confirms an assigned job with
/// its first report to `PUT /jobs/{id}/progress` within `deadline` seconds (5), counted from the
/// moment the response was written. If it does not arrive (the converter died in the same milliseconds in which the
/// response went out, or it never arrived), the server immediately sets the job back to `waiting` instead of keeping it
/// `running` until the end of the deadline (300 to 600 s). If the old converter reports afterwards after all, it gets
/// `409 job_reassigned` and stops: no duplicate work. Without `confirm_receipt` (older converters)
/// everything stays as before.
///
/// In memory only: after a server restart the deadline applies again to the open confirmations. The list
/// of revoked jobs (only for the exact error code) holds at most `revokedAtMost` items; if
/// one drops out, the old converter gets `409 job_not_assigned`, which stops it just the same.
final class ReceiptConfirmation: Sendable {
    static let revokedAtMost = 256

    /// Reasons why a just-assigned job is immediately `waiting` again (`cinevia_jobs_reassigned_total`).
    enum Reason: String, CaseIterable, Sendable {
        /// Receipt not confirmed.
        case notConfirmed = "not_confirmed"
        /// Connection already closed before the response was written (server session 51).
        case connectionClosed = "connection_closed"
    }

    private struct Inner {
        /// Job -> token and time (seconds since 1970) by which the confirmation must arrive.
        var open: [Int64: (token: Int64, to: Double)] = [:]
        /// Job -> token from which it was revoked for lack of confirmation, in the order of revocation.
        var revoked: [Int64: Int64] = [:]
        var row: [Int64] = []
        var reassigned: [Reason: UInt64] = [:]
        var deadline: Double
    }

    private let inner: NIOLockedValueBox<Inner>

    init(deadline: Double = 5) { inner = NIOLockedValueBox(Inner(deadline: deadline)) }

    /// Seconds for the confirmation (specification: 5). Tests set shorter ones.
    var deadline: Double {
        get { inner.withLockedValue { $0.deadline } }
        set { inner.withLockedValue { $0.deadline = newValue } }
    }

    /// After writing the response: expect confirmation by `now + deadline`.
    func expect(_ job: Int64, token: Int64, now: Double) {
        inner.withLockedValue { $0.open[job] = (token, now + $0.deadline) }
    }

    /// A converter report for a job: confirms it if it comes from the token that fetched the job.
    func confirm(_ job: Int64, token: Int64) {
        inner.withLockedValue { i in
            if i.open[job]?.token == token { i.open[job] = nil }
        }
    }

    /// Whether the confirmation for this job and this token is still pending; removes it from the list if it should
    /// have arrived by `now` (then the caller decides whether to return the job).
    func due(_ job: Int64, token: Int64, now: Double) -> Bool {
        inner.withLockedValue { i in
            guard let o = i.open[job], o.token == token, o.to <= now else { return false }
            i.open[job] = nil
            return true
        }
    }

    /// All whose time is up (sweep on fetch and listing, in case a timer did not run).
    func allDue(now: Double) -> [(job: Int64, token: Int64)] {
        inner.withLockedValue { i in
            let f = i.open.filter { $0.value.to <= now }
            for k in f.keys { i.open[k] = nil }
            return f.map { ($0.key, $0.value.token) }.sorted { $0.job < $1.job }
        }
    }

    /// The job was revoked from this token for lack of confirmation.
    func revoked(_ job: Int64, token: Int64) {
        inner.withLockedValue { i in
            if i.revoked.updateValue(token, forKey: job) == nil { i.row.append(job) }
            while i.row.count > Self.revokedAtMost { i.revoked[i.row.removeFirst()] = nil }
        }
    }

    /// The same token fetched the job again: the "revoked" mark no longer applies.
    func againAssign(_ job: Int64, token: Int64) {
        inner.withLockedValue { i in
            guard i.revoked[job] == token else { return }
            i.revoked[job] = nil
            i.row.removeAll { $0 == job }
        }
    }

    /// Was the job revoked from this token (for `409 job_reassigned` instead of `job_not_assigned`)?
    func wasRevoked(_ job: Int64, token: Int64) -> Bool {
        inner.withLockedValue { $0.revoked[job] == token }
    }

    /// A job went straight back to `waiting`.
    func reassigned(_ reason: Reason) {
        inner.withLockedValue { $0.reassigned[reason, default: 0] &+= 1 }
    }

    var reassignedStatus: [Reason: UInt64] { inner.withLockedValue { $0.reassigned } }

    /// For tests: how many confirmations are pending.
    var pending: Int { inner.withLockedValue { $0.open.count } }
}
