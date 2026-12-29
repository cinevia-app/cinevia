/// Access from the internet: what is set up, and the check whether the router lets it through (tag `pairing`).

/// `GET /away`.
public struct AwayInfo: Codable, Sendable, Equatable {
    /// Port of this server for access from outside; missing: switched off.
    public var port: Int?
    /// `host:port` under which the server is reachable from outside, as configured.
    public var addresses: [String]
    /// Host name of the service that does the check; missing: no check. Show it before the first check.
    public var checkService: String?

    /// Port `PATCH /away` uses when it names none; missing: this server cannot switch the access (no TLS).
    public var suggestedPort: Int?
    /// This server in the home network, for the forward in the router; missing if it is not clear.
    public var localAddress: String?
    /// The server runs in a container: the port must also be published there.
    public var container: Bool?
    /// A device that redeems an invitation has to be approved before it can do anything.
    public var approval: Bool?

    public init(port: Int? = nil, addresses: [String] = [], checkService: String? = nil, suggestedPort: Int? = nil,
                localAddress: String? = nil, container: Bool? = nil, approval: Bool? = nil) {
        self.approval = approval
        self.port = port; self.addresses = addresses; self.checkService = checkService
        self.suggestedPort = suggestedPort; self.localAddress = localAddress; self.container = container
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case port, addresses, container, approval
        case checkService = "check_service", suggestedPort = "suggested_port", localAddress = "local_address"
    }
}

/// `PATCH /away`: missing fields stay as they are.
public struct AwayChange: Codable, Sendable, Equatable {
    public var enabled: Bool?
    /// 1024 to 65535, not the normal port.
    public var port: Int?
    /// Names or addresses of this line on the internet, `:port` only if the router uses another one outside.
    public var addresses: [String]?
    /// Devices that redeem an invitation wait for approval; also possible while switched off.
    public var approval: Bool?

    public init(enabled: Bool? = nil, port: Int? = nil, addresses: [String]? = nil, approval: Bool? = nil) {
        self.enabled = enabled; self.port = port; self.addresses = addresses; self.approval = approval
    }

    public enum CodingKeys: String, CodingKey, CaseIterable { case enabled, port, addresses, approval }
}

public struct AwayCheckStatus: OpenEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// This server answers under one of its configured addresses.
    public static let reachable: Self = "reachable"
    /// This server answers, but none of `awayAddresses` leads to `address`.
    public static let otherAddress: Self = "other_address"
    /// The port is open, but something else answers there.
    public static let otherDevice: Self = "other_device"
    /// Nothing gets through.
    public static let closed: Self = "closed"
    /// Too many checks from this line.
    public static let tooMany: Self = "too_many"
    /// The check service did not answer; says nothing about the access.
    public static let unavailable: Self = "unavailable"

    public static let known: [Self] = [.reachable, .otherAddress, .otherDevice, .closed, .tooMany, .unavailable]
}

/// `POST /away/check`.
public struct AwayCheck: Codable, Sendable, Equatable {
    public var status: AwayCheckStatus
    /// Address of this line as seen from outside; missing if the service did not say.
    public var address: String?
    /// The port in the router that was tried.
    public var port: Int

    public init(status: AwayCheckStatus, address: String? = nil, port: Int) { self.status = status; self.address = address; self.port = port }

    enum CodingKeys: String, CodingKey, CaseIterable { case status, address, port }
}
