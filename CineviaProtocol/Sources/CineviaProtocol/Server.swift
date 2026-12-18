// Server info, pairing and tokens (tags `server` and `pairing`).

/// `GET /server`, can be fetched without a token.
public struct ServerDetails: Codable, Sendable, Equatable {
    public var name: String
    public var serverId: String
    public var protocolVersion: String
    public var protocolVersions: [String]
    public var software: Program?
    /// SHA-256 of the TLS certificate, hex with colons (for humans).
    public var fingerprint: String?
    /// SHA-256 of the SubjectPublicKeyInfo, Base64. Clients pin this value.
    public var keyFingerprint: String?
    public var extensions: [Extension]
    public var mcpPath: String?
    public var pairingOpen: Bool?
    /// Load of the computer (server session 17); clients use it to show an overload.
    public var last: Last?
    /// `open`: no token with `manage` yet, `POST /setup` creates it (server session 31).
    public var setup: Setup?
    /// Newer version in the update channel (server session 32).
    public var updateAvailable: String?
    /// Dry run of restoring the newest backup (server session 44).
    public var backupChecked: BackupChecked?

    public init(name: String, serverId: String, protocolVersion: String = WireProtocol.version,
                protocolVersions: [String] = [WireProtocol.version], software: Program? = nil, fingerprint: String? = nil,
                keyFingerprint: String? = nil, extensions: [Extension] = [], mcpPath: String? = nil,
                pairingOpen: Bool? = nil, last: Last? = nil, setup: Setup? = nil, updateAvailable: String? = nil,
                backupChecked: BackupChecked? = nil) {
        self.name = name
        self.serverId = serverId
        self.protocolVersion = protocolVersion
        self.protocolVersions = protocolVersions
        self.software = software
        self.fingerprint = fingerprint
        self.keyFingerprint = keyFingerprint
        self.extensions = extensions
        self.mcpPath = mcpPath
        self.pairingOpen = pairingOpen
        self.last = last
        self.setup = setup
        self.updateAvailable = updateAvailable
        self.backupChecked = backupChecked
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case last = "load", setup, updateAvailable = "update_available", backupChecked = "backup_checked"
        case name, serverId = "server_id", protocolVersion = "protocol_version"
        case protocolVersions = "protocol_versions", software, fingerprint
        case keyFingerprint = "key_fingerprint", extensions
        case mcpPath = "mcp_path", pairingOpen = "pairing_open"
    }
}

/// `ServerInfo.load`: load of the computer at the time of the request. All fields optional (iowait
/// exists only on Linux).
public struct Last: Codable, Sendable, Equatable {
    /// Average load over 1, 5 and 15 minutes (`getloadavg`).
    public var loadavg: [Double]?
    /// Processor cores, to put `loadavg` into context.
    public var cores: Int?
    /// Share of processor time spent waiting for input and output, in percent since the previous query.
    public var iowaitPercent: Double?
    /// Duration of the last catalog query (`GET /titles`, `/series`, episodes, lists) in milliseconds.
    public var catalogMs: Int?
    /// At least one stream is running right now (ingest is throttled then).
    public var streamRunning: Bool?

    public init(loadavg: [Double]? = nil, cores: Int? = nil, iowaitPercent: Double? = nil, catalogMs: Int? = nil, streamRunning: Bool? = nil) {
        self.loadavg = loadavg
        self.cores = cores
        self.iowaitPercent = iowaitPercent
        self.catalogMs = catalogMs
        self.streamRunning = streamRunning
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case loadavg, cores, iowaitPercent = "iowait_percent", catalogMs = "catalog_ms", streamRunning = "stream_running"
    }
}

/// `GET /health`: without a token, for systemd, Docker health checks and uptime monitors. Reveals nothing
/// about the catalog, devices or computer except the version.
public struct Health: Codable, Sendable, Equatable {
    /// Always `ok` as long as the server responds (open for later values).
    public var status: String
    /// Version of the server software.
    public var version: String
    /// Seconds since the server started.
    public var runtimeSeconds: Int
    /// The first ingest of the sources since the start is done. Until then the server responds with the
    /// catalog from the last run.
    public var catalogReady: Bool
    /// Like `ServerInfo.setup` (server session 31).
    public var setup: Setup?
    /// Why `status` is `limited`; missing with `ok` (server session 31).
    public var reasons: [HealthReason]?
    /// Like `ServerInfo.updateAvailable` (server session 32).
    public var updateAvailable: String?
    /// Like `ServerInfo.backupChecked` (server session 44); with `error`, also the reason `backup_not_restorable`.
    public var backupChecked: BackupChecked?

    public init(status: String = "ok", version: String, runtimeSeconds: Int, catalogReady: Bool, setup: Setup? = nil,
                reasons: [HealthReason]? = nil, updateAvailable: String? = nil, backupChecked: BackupChecked? = nil) {
        self.status = status
        self.version = version
        self.runtimeSeconds = runtimeSeconds
        self.catalogReady = catalogReady
        self.setup = setup
        self.reasons = reasons
        self.updateAvailable = updateAvailable
        self.backupChecked = backupChecked
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case status, version, runtimeSeconds = "runtime_seconds", catalogReady = "catalog_ready", setup, reasons
        case updateAvailable = "update_available", backupChecked = "backup_checked"
    }
}

/// `POST /setup`: name of the first admin access.
public struct SetupRequest: Codable, Sendable, Equatable {
    public var name: String

    public init(name: String) { self.name = name }

    enum CodingKeys: String, CodingKey, CaseIterable { case name }
}

/// Response of `POST /setup`: the first token with `manage`, in plain text only this one time.
public struct SetupResult: Codable, Sendable, Equatable {
    public var token: String
    public var tokenId: String
    public var name: String
    public var permissions: [Permission]
    public var fingerprint: String?
    public var keyFingerprint: String?

    public init(token: String, tokenId: String, name: String, permissions: [Permission], fingerprint: String? = nil,
                keyFingerprint: String? = nil) {
        self.token = token
        self.tokenId = tokenId
        self.name = name
        self.permissions = permissions
        self.fingerprint = fingerprint
        self.keyFingerprint = keyFingerprint
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case token, tokenId = "token_id", name, permissions, fingerprint, keyFingerprint = "key_fingerprint"
    }
}

/// `GET /setup/drives`.
public struct Drives: Codable, Sendable, Equatable {
    public var items: [Drive]

    public init(items: [Drive]) { self.items = items }

    enum CodingKeys: String, CodingKey, CaseIterable { case items }
}

/// A mounted drive with folders that contain movies.
public struct Drive: Codable, Sendable, Equatable {
    public struct Suggestion: Codable, Sendable, Equatable {
        public var path: String
        /// Videos and disc images in it (up to three levels deep).
        public var videos: Int
        public var isSource: Bool

        public init(path: String, videos: Int, isSource: Bool) {
            self.path = path
            self.videos = videos
            self.isSource = isSource
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case path, videos, isSource = "is_source" }
    }

    public var path: String
    public var filesystem: String?
    public var size: Int64?
    public var freeSpace: Int64?
    public var isSource: Bool
    public var suggestions: [Suggestion]

    public init(path: String, filesystem: String? = nil, size: Int64? = nil, freeSpace: Int64? = nil, isSource: Bool,
                suggestions: [Suggestion] = []) {
        self.path = path
        self.filesystem = filesystem
        self.size = size
        self.freeSpace = freeSpace
        self.isSource = isSource
        self.suggestions = suggestions
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case path, filesystem, size, freeSpace = "free", isSource = "is_source", suggestions
    }
}

/// `POST /sources`: a folder of the server.
public struct SourceCreation: Codable, Sendable, Equatable {
    public var path: String

    public init(path: String) { self.path = path }

    enum CodingKeys: String, CodingKey, CaseIterable { case path }
}

/// `POST /pairing`.
public struct PairingRequest: Codable, Sendable, Equatable {
    public var deviceName: String
    public var deviceKind: DeviceKind
    /// e.g. tvos, ios, macos, android, androidtv, xbox, web, linux, script
    public var platform: String
    public var client: Program?
    public var capabilities: Capabilities?

    public init(deviceName: String, deviceKind: DeviceKind, platform: String, client: Program? = nil,
                capabilities: Capabilities? = nil) {
        self.deviceName = deviceName
        self.deviceKind = deviceKind
        self.platform = platform
        self.client = client
        self.capabilities = capabilities
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case deviceName = "device_name", deviceKind = "device_kind", platform, client, capabilities
    }
}

public struct PairingProcess: Codable, Sendable, Equatable {
    public var id: String
    public var status: PairingStatus
    public var codeLength: Int?
    public var validUntil: Timestamp
    public var fingerprint: String?
    public var keyFingerprint: String?
    public var deviceName: String?
    /// Four characters the device shows, and the server next to the waiting pairing (server session 86): so whoever
    /// approves on the server sees that it is the intended device.
    public var identifier: String?
    /// Approved on the server (`POST /pairing/{id}/approve`): then `code` is here too, and the device sends it to
    /// `/confirm` by itself, without anyone typing it. Missing otherwise.
    public var approved: Bool?
    public var code: String?

    public init(id: String, status: PairingStatus, codeLength: Int? = 6, validUntil: Timestamp,
                fingerprint: String? = nil, keyFingerprint: String? = nil, deviceName: String? = nil,
                identifier: String? = nil, approved: Bool? = nil, code: String? = nil) {
        self.id = id
        self.status = status
        self.codeLength = codeLength
        self.validUntil = validUntil
        self.fingerprint = fingerprint
        self.keyFingerprint = keyFingerprint
        self.deviceName = deviceName
        self.identifier = identifier
        self.approved = approved
        self.code = code
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, status, codeLength = "code_length", validUntil = "valid_until", fingerprint
        case keyFingerprint = "key_fingerprint", deviceName = "device_name", identifier, approved, code
    }
}

/// Item of `GET /pairing` (permission `manage`): a waiting pairing with its code, so the
/// web interface can show it.
public struct PairingWaiting: Codable, Sendable, Equatable {
    public var id: String
    public var status: PairingStatus
    public var codeLength: Int?
    public var validUntil: Timestamp
    public var deviceName: String?
    public var deviceKind: DeviceKind?
    public var platform: String?
    public var code: String
    public var fingerprint: String?
    public var keyFingerprint: String?
    /// Like `PairingProcess.identifier` (server session 86).
    public var identifier: String?
    /// Already approved; the device fetches the code by itself shortly.
    public var approved: Bool?

    public init(id: String, status: PairingStatus = .waiting, codeLength: Int? = 6, validUntil: Timestamp, deviceName: String? = nil,
                deviceKind: DeviceKind? = nil, platform: String? = nil, code: String, fingerprint: String? = nil,
                keyFingerprint: String? = nil, identifier: String? = nil, approved: Bool? = nil) {
        self.identifier = identifier
        self.approved = approved
        self.id = id
        self.status = status
        self.codeLength = codeLength
        self.validUntil = validUntil
        self.deviceName = deviceName
        self.deviceKind = deviceKind
        self.platform = platform
        self.code = code
        self.fingerprint = fingerprint
        self.keyFingerprint = keyFingerprint
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, status, codeLength = "code_length", validUntil = "valid_until", deviceName = "device_name"
        case deviceKind = "device_kind", platform, code, fingerprint, keyFingerprint = "key_fingerprint"
        case identifier, approved
    }
}

/// `POST /pairing/{id}/confirm`: the six-digit code from the server's screen.
public struct PairingConfirmation: Codable, Sendable, Equatable {
    public var code: String

    public init(code: String) { self.code = code }

    enum CodingKeys: String, CodingKey, CaseIterable { case code }
}

public struct PairingResult: Codable, Sendable, Equatable {
    public var deviceId: String
    /// In plain text only this one time.
    public var token: String
    public var tokenId: String
    public var permissions: [Permission]
    public var fingerprint: String?

    public var keyFingerprint: String?

    public init(deviceId: String, token: String, tokenId: String, permissions: [Permission], fingerprint: String? = nil,
                keyFingerprint: String? = nil) {
        self.deviceId = deviceId
        self.token = token
        self.tokenId = tokenId
        self.permissions = permissions
        self.fingerprint = fingerprint
        self.keyFingerprint = keyFingerprint
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case deviceId = "device_id", token, tokenId = "token_id", permissions, fingerprint
        case keyFingerprint = "key_fingerprint"
    }
}

/// Token without its secret.
public struct Token: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var deviceId: String?
    public var permissions: [Permission]
    public var createdAt: Timestamp
    public var lastUsed: Timestamp?
    public var validUntil: Timestamp?

    public init(id: String, name: String, deviceId: String? = nil, permissions: [Permission], createdAt: Timestamp,
                lastUsed: Timestamp? = nil, validUntil: Timestamp? = nil) {
        self.id = id
        self.name = name
        self.deviceId = deviceId
        self.permissions = permissions
        self.createdAt = createdAt
        self.lastUsed = lastUsed
        self.validUntil = validUntil
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, deviceId = "device_id", permissions, createdAt = "created_at"
        case lastUsed = "last_used", validUntil = "valid_until"
    }
}

/// `POST /tokens`.
public struct TokenCreation: Codable, Sendable, Equatable {
    public var name: String
    public var permissions: [Permission]
    public var validUntil: Timestamp?

    public init(name: String, permissions: [Permission], validUntil: Timestamp? = nil) {
        self.name = name
        self.permissions = permissions
        self.validUntil = validUntil
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, permissions, validUntil = "valid_until" }
}

/// Response to `POST /tokens`: the token with its secret.
public struct NewToken: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var deviceId: String?
    public var permissions: [Permission]
    public var createdAt: Timestamp
    public var lastUsed: Timestamp?
    public var validUntil: Timestamp?
    public var token: String

    public init(_ t: Token, token: String) {
        id = t.id
        name = t.name
        deviceId = t.deviceId
        permissions = t.permissions
        createdAt = t.createdAt
        lastUsed = t.lastUsed
        validUntil = t.validUntil
        self.token = token
    }

    /// The token without its secret.
    public var withoutSecret: Token {
        Token(id: id, name: name, deviceId: deviceId, permissions: permissions, createdAt: createdAt,
              lastUsed: lastUsed, validUntil: validUntil)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, deviceId = "device_id", permissions, createdAt = "created_at"
        case lastUsed = "last_used", validUntil = "valid_until", token
    }
}
