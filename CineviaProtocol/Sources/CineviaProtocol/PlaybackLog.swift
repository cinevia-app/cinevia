/// One second (or one reading) before a stall, from the player's own counters and the last state of the server.
public struct PlaybackSample: Codable, Sendable, Equatable {
    /// Position in the film, seconds.
    public var position: Double
    public var receivedMbit: Double?
    /// Data already here and not yet decoded.
    public var networkBufferMB: Double?
    /// Seconds of picture ready to show.
    public var pictureLead: Double?
    public var cpuPercent: Double?

    public init(position: Double, receivedMbit: Double? = nil, networkBufferMB: Double? = nil, pictureLead: Double? = nil, cpuPercent: Double? = nil) {
        self.position = position
        self.receivedMbit = receivedMbit
        self.networkBufferMB = networkBufferMB
        self.pictureLead = pictureLead
        self.cpuPercent = cpuPercent
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case position, receivedMbit = "received_mbit", networkBufferMB = "network_buffer_mb", pictureLead = "picture_lead", cpuPercent = "cpu_percent"
    }
}

public struct PlaybackStall: Codable, Sendable, Equatable {
    public struct Cause: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let wifi: Self = "wifi"
        public static let network: Self = "network"
        public static let away: Self = "away"
        public static let disk: Self = "disk"
        public static let diskForeign: Self = "disk_foreign"
        public static let serverForeign: Self = "server_foreign"
        public static let serverOwn: Self = "server_own"
        public static let serverUnreachable: Self = "server_unreachable"
        public static let player: Self = "player"
        public static let playerHot: Self = "player_hot"
        public static let unknown: Self = "unknown"

        public static let known: [Self] = [.wifi, .network, .away, .disk, .diskForeign, .serverForeign, .serverOwn,
            .serverUnreachable, .player, .playerHot, .unknown]
    }
    public var at: String
    public var position: Double
    public var seconds: Double
    public var cause: Cause
    /// Background work of the server at that moment (`ingest`, `checksums`, `conversion`).
    public var background: [String]
    public var samples: [PlaybackSample]

    public init(at: String, position: Double, seconds: Double, cause: Cause, background: [String] = [], samples: [PlaybackSample] = []) {
        self.at = at
        self.position = position
        self.seconds = seconds
        self.cause = cause
        self.background = background
        self.samples = samples
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case at, position, seconds, cause, background, samples }
}

/// Summary of one playback; written by the app at its end.
public struct PlaybackLog: Codable, Sendable, Equatable {
    public var titleId: String?
    public var fileId: String?
    public var startedAt: String
    /// Seconds actually played.
    public var seconds: Double
    public var startMs: Double?
    public var demand: Demand?
    public var averageMbit: Double?
    public var droppedFrames: Int?
    public var player: PlayerStatus
    public var stalls: [PlaybackStall]
    /// Stalls beyond the kept ones.
    public var moreStalls: Int

    public static let stallsKept = 20, samplesKept = 30

    public init(titleId: String? = nil, fileId: String? = nil, startedAt: String, seconds: Double, startMs: Double? = nil, demand: Demand? = nil,
                averageMbit: Double? = nil, droppedFrames: Int? = nil, player: PlayerStatus = PlayerStatus(), stalls: [PlaybackStall] = [], moreStalls: Int = 0) {
        self.titleId = titleId
        self.fileId = fileId
        self.startedAt = startedAt
        self.seconds = seconds
        self.startMs = startMs
        self.demand = demand
        self.averageMbit = averageMbit
        self.droppedFrames = droppedFrames
        self.player = player
        self.stalls = stalls
        self.moreStalls = moreStalls
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titleId = "title_id", fileId = "file_id", startedAt = "started_at", seconds, startMs = "start_ms", demand
        case averageMbit = "average_mbit", droppedFrames = "dropped_frames", player, stalls, moreStalls = "more_stalls"
    }
}

public enum PlaybackRules {
    /// Cause of a stall. `samples`: the seconds before it; `machine`: the server right after it, nil if it did not answer.
    public static func cause(samples: [PlaybackSample], machine: MachineStatus?, answered: Bool, player: PlayerStatus, demand: Demand?) -> PlaybackStall.Cause {
        let last = samples.suffix(5)
        // Data was there and still no picture: the device did not keep up, whatever the server did meanwhile
        let buffers = last.compactMap(\.networkBufferMB)
        if !buffers.isEmpty, (buffers.min() ?? 0) >= 4 {
            return player.thermal == "serious" || player.thermal == "critical" ? .playerHot : .player
        }
        guard answered else { return .serverUnreachable }
        // Without a reading of the buffer nobody can tell which side was late
        guard !buffers.isEmpty else { return .unknown }
        if let m = machine {
            if (m.foreignIowaitPercent ?? 0) >= 25 { return .diskForeign }
            if (m.foreignCPUPercent ?? 0) >= 75 { return .serverForeign }
            if (m.ownCPUPercent ?? 0) >= 75 { return .serverOwn }
            if m.disks.contains(where: { ($0.busyPercent ?? 0) >= 90 }) { return .disk }
        }
        // Server calm, nothing arrived: only now the line may be blamed, and only if it delivered too little
        let received = last.compactMap(\.receivedMbit)
        // Away the server does not say how it is; there the line is the far more likely cause
        guard machine != nil || player.away, !received.isEmpty else { return .unknown }
        let mean = received.reduce(0, +) / Double(received.count)
        guard mean < (demand?.averageMbit ?? 0) * 1.2 else { return .unknown }
        return player.away ? .away : player.link == .wifi ? .wifi : .network
    }
}

/// Kept on the server, `GET /performance/reports`: a check or the summary of a playback.
public struct PerformanceReport: Codable, Sendable, Equatable {
    public struct Kind: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let check: Self = "check"
        public static let playback: Self = "playback"

        public static let known: [Self] = [.check, .playback]
    }
    /// Set by the server.
    public var id: String?
    public var createdAt: String?
    public var deviceName: String?
    public var kind: Kind
    public var check: PerformanceMeasurement?
    /// Computed by the server from `check` with `PerformanceRules`.
    public var result: PerformanceResult?
    public var playback: PlaybackLog?

    public init(id: String? = nil, createdAt: String? = nil, deviceName: String? = nil, kind: Kind, check: PerformanceMeasurement? = nil,
                result: PerformanceResult? = nil, playback: PlaybackLog? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.deviceName = deviceName
        self.kind = kind
        self.check = check
        self.result = result
        self.playback = playback
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, createdAt = "created_at", deviceName = "device_name", kind, check, result, playback
    }
}

public struct PerformanceReportList: Codable, Sendable, Equatable {
    public var items: [PerformanceReport]
    public init(items: [PerformanceReport]) { self.items = items }

    enum CodingKeys: String, CodingKey, CaseIterable { case items }
}

/// `POST /performance/runs`: the one place for a check; `DELETE` gives it back, otherwise it ends by itself.
public struct PerformanceRun: Codable, Sendable, Equatable {
    public var runId: String
    /// Seconds after the last request of the run until the place is free again.
    public var expiresSeconds: Int
    /// What the library's films need, for the evaluation.
    public var demands: [Demand]

    public init(runId: String, expiresSeconds: Int, demands: [Demand]) {
        self.runId = runId
        self.expiresSeconds = expiresSeconds
        self.demands = demands
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case runId = "run_id", expiresSeconds = "expires_seconds", demands }
}

public struct DiskProbeList: Codable, Sendable, Equatable {
    public var items: [DiskProbe]
    public init(items: [DiskProbe]) { self.items = items }

    enum CodingKeys: String, CodingKey, CaseIterable { case items }
}
