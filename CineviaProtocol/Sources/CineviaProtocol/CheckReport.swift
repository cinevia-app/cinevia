// Check reports of the test bench (`GET`/`PUT /titles/{id}/check-reports`, see docs/test-bench.md).

/// How the check was done.
public struct CheckLevel: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Measurement via the app control.
    public static let inner: Self = "inner"
    /// Comparison against ffmpeg.
    public static let referenceComparison: Self = "reference_comparison"
    /// Synthetic reference discs.
    public static let referenceDisc: Self = "reference_disc"
    /// HDMI capture.
    public static let outer: Self = "outer"

    public static let known: [Self] = [.inner, .referenceComparison, .referenceDisc, .outer]
}

/// Overall verdict of a report.
public struct CheckResult: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let passed: Self = "passed"
    public static let deviations: Self = "deviations"
    public static let notChecked: Self = "not_checked"

    public static let known: [Self] = [.passed, .deviations, .notChecked]
}

/// Classification of a deviation.
public struct DeviationSeverity: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let must: Self = "must"
    public static let expected: Self = "should"

    public static let known: [Self] = [.must, .expected]
}

/// Result of a test bench run: one variant, one device model, one app version.
public struct CheckReport: Codable, Sendable, Equatable {
    public struct Device: Codable, Sendable, Equatable {
        public var deviceId: String?
        public var model: String
        public var kind: DeviceKind?
        public var output: String?

        public init(deviceId: String? = nil, model: String, kind: DeviceKind? = nil, output: String? = nil) {
            self.deviceId = deviceId
            self.model = model
            self.kind = kind
            self.output = output
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case deviceId = "device_id", model, kind, output }
    }

    public struct Software: Codable, Sendable, Equatable {
        public var name: String
        public var version: String
        public var system: String?
        public var engine: String?

        public init(name: String, version: String, system: String? = nil, engine: String? = nil) {
            self.name = name
            self.version = version
            self.system = system
            self.engine = engine
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case name, version, system, engine }
    }

    public struct Deviation: Codable, Sendable, Equatable {
        /// Open list, e.g. `duration`, `chapters`, `frame_rate`, `subtitle_time`.
        public var feature: String
        public var expected: JSONValue
        public var actual: JSONValue
        public var severity: DeviationSeverity?
        public var playlist: String?
        /// Seconds in the file or playlist.
        public var time: Double?
        public var track: Int?
        public var message: String?

        public init(feature: String, expected: JSONValue, actual: JSONValue, severity: DeviationSeverity? = nil,
                    playlist: String? = nil, time: Double? = nil, track: Int? = nil, message: String? = nil) {
            self.feature = feature
            self.expected = expected
            self.actual = actual
            self.severity = severity
            self.playlist = playlist
            self.time = time
            self.track = track
            self.message = message
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case feature, expected = "nominal", actual, severity, playlist, time, track, message
        }
    }

    public struct NotChecked: Codable, Sendable, Equatable {
        public var feature: String
        public var reason: String

        public init(feature: String, reason: String) {
            self.feature = feature
            self.reason = reason
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case feature, reason }
    }

    /// Assigned by the server.
    public var id: String?
    /// Assigned by the server.
    public var titleId: String?
    public var fileId: String
    public var playlists: [String]?
    public var checkedAt: Timestamp
    public var checkPlan: String?
    public var device: Device
    public var software: Software
    public var levels: [CheckLevel]
    public var result: CheckResult
    /// Empty if and only if `result` is `passed`.
    public var deviations: [Deviation]
    public var notChecked: [NotChecked]?
    /// Always `not_checked`: the server does not play disc menus.
    public var menus: CheckResult

    public init(id: String? = nil, titleId: String? = nil, fileId: String, playlists: [String]? = nil,
                checkedAt: Timestamp, checkPlan: String? = nil, device: Device, software: Software,
                levels: [CheckLevel], result: CheckResult, deviations: [Deviation] = [],
                notChecked: [NotChecked]? = nil, menus: CheckResult = .notChecked) {
        self.id = id
        self.titleId = titleId
        self.fileId = fileId
        self.playlists = playlists
        self.checkedAt = checkedAt
        self.checkPlan = checkPlan
        self.device = device
        self.software = software
        self.levels = levels
        self.result = result
        self.deviations = deviations
        self.notChecked = notChecked
        self.menus = menus
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, titleId = "title_id", fileId = "file_id", playlists, checkedAt = "checked_at", checkPlan = "check_plan"
        case device, software, levels, result, deviations, notChecked = "not_checked", menus
    }

    /// Key under which the server replaces: variant, model, software and version.
    public var key: String {
        [fileId, device.model, software.name, software.version].joined(separator: "\u{1F}")
    }

    /// Error per the rules of `PUT /titles/{id}/check-reports`, or `nil` if the report is consistent.
    public var conflict: String? { conflictMessage?.text }

    /// `conflict` as a message (protocol/messages.md).
    public var conflictMessage: Message? {
        if menus != .notChecked { return Message("check_report_menus") }
        if result == .passed && !deviations.isEmpty {
            return Message("check_report_passed_with_deviations", ["count": .whole(deviations.count)])
        }
        if result == .deviations && deviations.isEmpty { return Message("check_report_without_deviation") }
        return nil
    }

    /// Short form for `Title.last_check`.
    public var short: CheckSummary? {
        id.map { CheckSummary(reportId: $0, fileId: fileId, checkedAt: checkedAt, model: device.model, result: result) }
    }
}

/// Newest check report of a title (field `last_check`).
public struct CheckSummary: Codable, Sendable, Equatable {
    public var reportId: String
    public var fileId: String?
    public var checkedAt: Timestamp
    public var model: String
    public var result: CheckResult

    public init(reportId: String, fileId: String? = nil, checkedAt: Timestamp, model: String, result: CheckResult) {
        self.reportId = reportId
        self.fileId = fileId
        self.checkedAt = checkedAt
        self.model = model
        self.result = result
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case reportId = "report_id", fileId = "file_id", checkedAt = "checked_at", model, result
    }
}
