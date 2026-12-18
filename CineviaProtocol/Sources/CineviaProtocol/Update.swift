// Self-update (tag `server`, server session 32): `GET /update`, `POST /update/check`,
// `POST /update/install`, event `update.changed`; since server session 42 with consideration for
// viewers: step `wait` (`waiting_until`), `despite_stream`, event `server.restart_announced` (`restart_at`).

/// Status of the self-update.
public struct Update: Codable, Sendable, Equatable {
    /// Running version of the server.
    public var version: String
    /// Address of the release list; nil: channel off.
    public var channel: String?
    public var lastChecked: Timestamp?
    /// Newest version in the channel, if newer than `version` and with an archive for this computer.
    public var available: Approval?
    public var state: UpdateState
    /// While `running`: `load`, `check`, `wait` (a stream is running, at most until `waitingUntil`), `announcement`
    /// (restart announced, `restartAt`), `install`, `restart`.
    public var step: String?
    public var percent: Int?
    public var reason: UpdateReason?
    public var detail: String?
    /// Code for `detail` (protocol/messages.md), e.g. `channel_certificate_unknown`; the text names the next step.
    public var detailCode: String?
    public var detailValues: [String: JSONValue]?
    public var method: UpdateMethod
    public var restartNeeded: Bool?
    public var hint: String?
    /// Step `wait`: the server waits at most this long for the running streams to end.
    public var waitingUntil: Timestamp?
    /// Step `announcement`: from then on the server installs and restarts (`server.restart_announced`).
    public var restartAt: Timestamp?
    /// Whom the server trusts when fetching from the channel (server session 53); missing when the channel is off.
    public var channelTrust: ChannelTrust?

    public init(version: String, channel: String? = nil, lastChecked: Timestamp? = nil, available: Approval? = nil,
                state: UpdateState = .none, step: String? = nil, percent: Int? = nil,
                reason: UpdateReason? = nil, detail: String? = nil, method: UpdateMethod = .manual,
                restartNeeded: Bool? = nil, hint: String? = nil, waitingUntil: Timestamp? = nil, restartAt: Timestamp? = nil) {
        self.version = version
        self.channel = channel
        self.lastChecked = lastChecked
        self.available = available
        self.state = state
        self.step = step
        self.percent = percent
        self.reason = reason
        self.detail = detail
        self.method = method
        self.restartNeeded = restartNeeded
        self.hint = hint
        self.waitingUntil = waitingUntil
        self.restartAt = restartAt
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, channel, lastChecked = "last_checked", available, state, step, percent, reason, detail, method = "mode"
        case restartNeeded = "restart_needed", hint, waitingUntil = "waiting_until", restartAt = "restart_at"
        case detailCode = "detail_code", detailValues = "detail_values", channelTrust = "channel_trust"
    }
}

/// A version from the release list.
public struct Approval: Codable, Sendable, Equatable {
    public var version: String
    public var date: String?
    public var hint: String?

    public init(version: String, date: String? = nil, hint: String? = nil) {
        self.version = version
        self.date = date
        self.hint = hint
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case version, date, hint }
}

/// Trust in the channel's certificate (server session 53): applies only to the host and port of the channel, never to
/// clients of the server. `system`: the system's roots (default); `fingerprint`: exactly this key (SPKI
/// SHA-256, Base64); `ca_file`: a CA file just for the channel (configuration `updateChannelCA`).
public struct ChannelTrust: Codable, Sendable, Equatable {
    public var kind: ChannelTrustKind
    public var fingerprint: String?
    public var caFile: String?
    /// `configuration` (file, can only be changed there) or `web` (`PUT /update/channel/trust`)
    public var source: ChannelTrustSource
    public var setAt: Timestamp?

    public init(kind: ChannelTrustKind, fingerprint: String? = nil, caFile: String? = nil, source: ChannelTrustSource, setAt: Timestamp? = nil) {
        self.kind = kind
        self.fingerprint = fingerprint
        self.caFile = caFile
        self.source = source
        self.setAt = setAt
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, fingerprint, caFile = "ca_file", source, setAt = "set_at"
    }
}

public struct ChannelTrustKind: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let system: Self = "system"
    public static let fingerprint: Self = "fingerprint"
    public static let caFile: Self = "ca_file"
    public static let known: [Self] = [.system, .fingerprint, .caFile]
}

public struct ChannelTrustSource: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let configuration: Self = "configuration"
    public static let web: Self = "web"
    /// Pinned in the server for its default channel (server session 59).
    public static let preset: Self = "default"
    public static let known: [Self] = [.configuration, .web, .preset]
}

/// `GET /update/channel/certificate`: what the channel currently presents, for comparing and confirming.
public struct ChannelCertificate: Codable, Sendable, Equatable {
    public var computer: String
    public var port: Int
    /// SPKI SHA-256, Base64: what `PUT /update/channel/trust` confirms.
    public var fingerprint: String
    /// SHA-256 of the whole certificate (DER), hex with colons, as browsers show it.
    public var certificateSha256: String
    public var subject: String?
    public var issuer: String?
    public var validUntil: Timestamp?
    public var selfSigned: Bool
    /// Validates against the system's roots (then no trust of its own is needed).
    public var systemTrusted: Bool
    /// Validates with the configured trust (`channel_trust`).
    public var trusted: Bool

    public init(computer: String, port: Int, fingerprint: String, certificateSha256: String, subject: String? = nil, issuer: String? = nil,
                validUntil: Timestamp? = nil, selfSigned: Bool, systemTrusted: Bool, trusted: Bool) {
        self.computer = computer
        self.port = port
        self.fingerprint = fingerprint
        self.certificateSha256 = certificateSha256
        self.subject = subject
        self.issuer = issuer
        self.validUntil = validUntil
        self.selfSigned = selfSigned
        self.systemTrusted = systemTrusted
        self.trusted = trusted
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case computer, port, fingerprint, certificateSha256 = "certificate_sha256", subject, issuer, validUntil = "valid_until"
        case selfSigned = "self_signed", systemTrusted = "system_trusted", trusted
    }
}

/// `PUT /update/channel/trust`: the fingerprint the human has seen and compared.
public struct ChannelTrustSet: Codable, Sendable, Equatable {
    public var fingerprint: String
    public init(fingerprint: String) { self.fingerprint = fingerprint }
    enum CodingKeys: String, CodingKey, CaseIterable { case fingerprint }
}

/// `POST /update/install`.
public struct UpdateInstall: Codable, Sendable, Equatable {
    public var version: String?
    /// Do not wait for running streams to end: install with an announcement (`server.restart_announced`).
    public var despiteStream: Bool?
    public init(version: String? = nil, despiteStream: Bool? = nil) { self.version = version; self.despiteStream = despiteStream }
    enum CodingKeys: String, CodingKey, CaseIterable { case version, despiteStream = "despite_stream" }
}

/// `data` of the event `server.restart_announced` (to all streams, regardless of permission): the server
/// restarts in `seconds` (at the earliest; the install itself takes a few more seconds). Clients show
/// "Server restarts in n s" and reconnect afterwards.
public struct RestartAnnouncement: Codable, Sendable, Equatable {
    /// Seconds from `Event.time` until the restart.
    public var seconds: Int
    /// The same point in time as an absolute value (for clients that read the event late).
    public var scheduled_at: Timestamp
    /// Cause; so far only `update`.
    public var reason: String
    /// For `update`: the version that runs afterwards.
    public var version: String?

    public init(seconds: Int, scheduled_at: Timestamp, reason: String = "update", version: String? = nil) {
        self.seconds = seconds
        self.scheduled_at = scheduled_at
        self.reason = reason
        self.version = version
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case seconds, scheduled_at, reason, version }
}

public struct UpdateState: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let none: Self = "none"
    public static let available: Self = "available"
    public static let running: Self = "running"
    public static let done: Self = "done"
    public static let failed: Self = "failed"

    public static let known: [Self] = [.none, .available, .running, .done, .failed]
}

public struct UpdateMethod: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// System service with helper (`cinevia-update.path`): swap, restart, fallback.
    public static let automatic: Self = "automatic"
    /// Without a system service, binary writable: swap with fallback, manual restart.
    public static let itself: Self = "self"
    /// Only load and check; `hint` names the command.
    public static let manual: Self = "manual"

    public static let known: [Self] = [.automatic, .itself, .manual]
}

public struct UpdateReason: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let channelUnreachable: Self = "channel_unreachable"
    public static let approvalInvalid: Self = "approval_invalid"
    public static let loadCanceled: Self = "load_canceled"
    public static let checksumWrong: Self = "checksum_wrong"
    public static let signatureWrong: Self = "signature_wrong"
    public static let installNotPossible: Self = "install_not_possible"
    public static let installFailed: Self = "install_failed"
    public static let newVersionFailsToStart: Self = "new_version_fails_to_start"
    public static let spaceLow: Self = "space_low"
    /// Not installed: a stream was still running after the waiting time (server session 42); retry with `despite_stream`.
    public static let streamRunning: Self = "stream_running"

    public static let known: [Self] = [.channelUnreachable, .approvalInvalid, .loadCanceled, .checksumWrong, .signatureWrong,
                                         .installNotPossible, .installFailed, .newVersionFailsToStart, .spaceLow, .streamRunning]
}
