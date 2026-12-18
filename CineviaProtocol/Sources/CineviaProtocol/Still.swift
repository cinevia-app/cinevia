/// Approval of stills (server session 73, task 68 item 2; owner decision 2026-12-11: show stills only after they were
/// looked at). A still from the converter (job `backdrop_image`) is `unchecked` until someone with `manage` approves
/// it; until then `/titles/{id}/images/backdrop` returns the previous fallback. Discarding deletes it and creates
/// a new job that avoids the discarded positions.
public struct Still: Codable, Sendable, Equatable {
    public var titleId: String
    public var title: String
    public var year: Int?
    /// Path to the image (`/api/v2/stills/{title_id}/image`, permission `manage`), also before approval.
    public var image: String
    public var width: Int?
    public var height: Int?
    /// Position in the runtime that the converter took.
    public var second: Double?
    /// `unchecked` or `approved` (`Still.approvals`).
    public var approval: String
    public var createdAt: String
    public var checkedAt: String?
    public var jobId: String?
    /// This many stills of the title were already discarded.
    public var discarded: Int

    public static let approvals = ["unchecked", "approved"]

    public init(titleId: String, title: String, year: Int? = nil, image: String, width: Int? = nil, height: Int? = nil,
                second: Double? = nil, approval: String, createdAt: String, checkedAt: String? = nil, jobId: String? = nil,
                discarded: Int = 0) {
        self.titleId = titleId
        self.title = title
        self.year = year
        self.image = image
        self.width = width
        self.height = height
        self.second = second
        self.approval = approval
        self.createdAt = createdAt
        self.checkedAt = checkedAt
        self.jobId = jobId
        self.discarded = discarded
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case titleId = "title_id", title, year, image, width, height, second, approval
        case createdAt = "created_at", checkedAt = "checked_at", jobId = "job_id", discarded
    }
}

/// `GET /stills` and MCP `open_stills`.
public struct StillList: Codable, Sendable, Equatable {
    public var items: [Still]
    /// Setting `still_approval`: without it the server shows stills right away.
    public var approvalNeeded: Bool

    public init(items: [Still], approvalNeeded: Bool) {
        self.items = items
        self.approvalNeeded = approvalNeeded
    }

    public enum CodingKeys: String, CodingKey, CaseIterable { case items, approvalNeeded = "approval_needed" }
}

/// `POST /stills/{title_id}/discard` and MCP `discard_still`.
public struct StillDiscarded: Codable, Sendable, Equatable {
    public var titleId: String
    /// All discarded positions of the title (seconds); the new job avoids them.
    public var discardedSeconds: [Double]
    /// The new `backdrop_image` job; missing when no other position is left (then `reason`).
    public var job: Job?
    public var reason: String?

    public init(titleId: String, discardedSeconds: [Double], job: Job? = nil, reason: String? = nil) {
        self.titleId = titleId
        self.discardedSeconds = discardedSeconds
        self.job = job
        self.reason = reason
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case titleId = "title_id", discardedSeconds = "discarded_seconds", job, reason
    }
}

/// Input of MCP `open_stills`.
public struct StillsOpenInput: Codable, Sendable, Equatable {
    /// Show approved ones too (default: only unchecked ones).
    public var all: Bool?
    public init(all: Bool? = nil) { self.all = all }
    enum CodingKeys: String, CodingKey, CaseIterable { case all }
}

/// Input of MCP `approve_still` and `discard_still`.
public struct StillInput: Codable, Sendable, Equatable {
    public var titleId: String
    public init(titleId: String) { self.titleId = titleId }
    enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id" }
}
