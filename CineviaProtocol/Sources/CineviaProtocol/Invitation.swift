/// Invitations: a link or a short code sets up a device for access from the internet (tag `invitations`).
///
/// Neither the link's nor the code's secret is ever sent. Both sides derive a key from the secret and the server key they
/// see in TLS, and prove to each other that they have it. Someone in the middle has a different server key, so the
/// proof does not fit there.

/// The code to type, 5 bits per character: IPv4 address (32), one-time secret (40 or 60), port (3), check character (5).
///
/// 16 characters for reading out, valid for minutes. 20 characters travel in the link and are valid as long as it is: someone in
/// the middle who records an attempt can try secrets at home, and 40 bits do not withstand that for days.
public struct InvitationCode: Sendable, Equatable {
    /// Public ports a code can name (3 bits); other ports only work with the link.
    public static let ports = [48443, 48444, 443, 8443, 50443, 52443, 54443, 58443]
    /// Without I, L, O, U: easy to read out and to type.
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    public static let length = 16
    public static let secretLength = 5
    public static let longLength = 20
    /// 60 bits: the lower half of the last byte is 0.
    public static let longSecretLength = 8

    /// Four bytes.
    public var address: [UInt8]
    /// Random bytes, `secretLength` or `longSecretLength`.
    public var secret: [UInt8]
    public var port: Int

    public var isLong: Bool { secret.count == Self.longSecretLength }

    public var host: String { address.map(String.init).joined(separator: ".") }

    /// nil if the port is not in the list or the lengths do not fit.
    public init?(address: [UInt8], secret: [UInt8], port: Int) {
        guard address.count == 4, [Self.secretLength, Self.longSecretLength].contains(secret.count), Self.ports.contains(port) else { return nil }
        self.address = address; self.secret = secret; self.port = port
        if isLong { self.secret[Self.longSecretLength - 1] &= 0xF0 }
    }

    /// Accepts lowercase, spaces and hyphens, `O` for `0`, `I` and `L` for `1`. nil if a character is wrong or missing.
    public init?(_ text: String) {
        var v: [UInt8] = []
        for z in text.uppercased() where z != "-" && z != " " {
            let c: Character = z == "O" ? "0" : z == "I" || z == "L" ? "1" : z
            guard let i = Self.alphabet.firstIndex(of: c) else { return nil }
            v.append(UInt8(i))
        }
        guard v.count == Self.length || v.count == Self.longLength, Self.check(v.dropLast()) == v[v.count - 1] else { return nil }
        var bits = v.dropLast().flatMap { x in (0..<5).reversed().map { x >> $0 & 1 } }
        func take(_ n: Int) -> UInt8 {
            defer { bits.removeFirst(n) }
            return bits.prefix(n).reduce(0) { $0 << 1 | $1 }
        }
        address = (0..<4).map { _ in take(8) }
        secret = v.count == Self.length ? (0..<Self.secretLength).map { _ in take(8) }
            : (0..<Self.longSecretLength - 1).map { _ in take(8) } + [take(4) << 4]
        port = Self.ports[Int(take(3))]
    }

    /// `K7MP-4XQ2-9RTA-BC3D`, the long one has five groups.
    public var text: String {
        let port = UInt8(Self.ports.firstIndex(of: self.port) ?? 0)
        let bits = (address + secret).flatMap { x in (0..<8).reversed().map { x >> $0 & 1 } }.dropLast(isLong ? 4 : 0) + (0..<3).reversed().map { port >> $0 & 1 }
        var v = stride(from: 0, to: bits.count, by: 5).map { bits[$0..<$0 + 5].reduce(UInt8(0)) { $0 << 1 | $1 } }
        v.append(Self.check(v[...]))
        let z = v.map { Self.alphabet[Int($0)] }
        return stride(from: 0, to: z.count, by: 4).map { String(z[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// Weighted sum over GF(32): finds every single wrong character and every two swapped ones.
    static func check(_ v: ArraySlice<UInt8>) -> UInt8 {
        // Horner with the generator 2 modulo x^5 + x^2 + 1
        func double(_ x: UInt8) -> UInt8 { x & 16 != 0 ? (x << 1 ^ 0b100101) & 31 : x << 1 }
        return v.reduce(0) { double($0 ^ $1) }
    }
}

/// The link: everything after `#` stays on the device, a web page behind the link never receives it.
public struct InvitationLink: Sendable, Equatable {
    /// `host:port`, IPv6 in brackets; the device tries them in this order.
    public var addresses: [String]
    /// `key_fingerprint` of the server (SHA-256 of the SPKI, Base64).
    public var keyFingerprint: String
    public var id: String
    /// 32 random bytes, base64url without padding.
    public var secret: String
    /// Name of the server, only for the question "Connect to ...?".
    public var name: String
    /// Long code for typing on an Apple TV, valid as long as the link; missing without a public IPv4 address.
    public var code: String?

    /// Link without a web page: opens the app directly.
    public static let appPage = "cinevia://connect"

    public init(addresses: [String], keyFingerprint: String, id: String, secret: String, name: String, code: String? = nil) {
        self.addresses = addresses; self.keyFingerprint = keyFingerprint; self.id = id; self.secret = secret; self.name = name; self.code = code
    }

    public func url(page: String = Self.appPage) -> String {
        let fields = [("v", "1"), ("a", addresses.joined(separator: ",")), ("k", keyFingerprint), ("i", id), ("s", secret), ("n", name)]
            + (code.map { [("c", $0.filter { $0 != "-" })] } ?? [])
        return page + "#" + fields.map { $0 + "=" + Self.encode($1) }.joined(separator: "&")
    }

    /// nil if it is not an invitation of this version or something is missing.
    public init?(url: String) {
        guard url.utf8.count <= 4096, let h = url.firstIndex(of: "#") else { return nil }
        var f: [String: String] = [:]
        for part in url[url.index(after: h)...].split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2, let value = Self.decode(kv[1]), f.updateValue(value, forKey: String(kv[0])) == nil else { return nil }
        }
        guard f["v"] == "1", let a = f["a"]?.split(separator: ",").map(String.init), !a.isEmpty, let k = f["k"], !k.isEmpty,
              let i = f["i"], !i.isEmpty, let s = f["s"], s.count == 43 else { return nil }
        self.init(addresses: a, keyFingerprint: k, id: i, secret: s, name: f["n"] ?? "",
                  code: f["c"].flatMap { InvitationCode($0) }.flatMap { $0.isLong ? $0.text : nil })
    }

    private static func encode(_ s: String) -> String {
        s.utf8.map { b in
            let z = Character(UnicodeScalar(b))
            if b < 128, z.isLetter || z.isNumber || "-._~:,[]".contains(z) { return String(z) }
            return "%" + (b < 16 ? "0" : "") + String(b, radix: 16, uppercase: true)
        }.joined()
    }

    private static func decode(_ s: Substring) -> String? {
        var b: [UInt8] = []
        var i = s.utf8.makeIterator()
        while let c = i.next() {
            guard c == UInt8(ascii: "%") else { b.append(c); continue }
            guard let x = i.next(), let y = i.next(), let v = UInt8(String(decoding: [x, y], as: UTF8.self), radix: 16) else { return nil }
            b.append(v)
        }
        let text = String(decoding: b, as: UTF8.self)
        return Array(text.utf8) == b ? text : nil
    }
}

/// What both sides compute; the hash functions come from the platform (server: its own, app: CryptoKit/CommonCrypto).
///
///     code:  key = PBKDF2-HMAC-SHA256(secret, salt: codeSalt(key_fingerprint, code), rounds, 32 bytes)
///     link:  key = HMAC-SHA256(secret, linkContext(key_fingerprint))
///     proof = HMAC-SHA256(key, clientMessage / serverMessage), Base64
///
/// `key_fingerprint` is always the one seen in TLS, never one from a response. With a link it must also equal the one in the link.
public enum InvitationProof {
    /// Fixed, never taken from the server: someone in the middle would ask for one round.
    public static let rounds = 600_000

    /// Address and port of the code are part of it: someone in the middle knows their own `key_fingerprint` beforehand and could
    /// otherwise compute the keys of all codes once and use them against every server.
    public static func codeSalt(_ keyFingerprint: String, _ code: InvitationCode) -> String {
        "cinevia-invitation-code|\(keyFingerprint)|\(code.host):\(code.port)"
    }
    public static func linkContext(_ keyFingerprint: String) -> String { "cinevia-invitation-link|" + keyFingerprint }
    public static func clientMessage(challenge: String, nonce: String, clientNonce: String) -> String {
        "client|\(challenge)|\(nonce)|\(clientNonce)"
    }
    /// Covers the token: the device only keeps a token whose proof fits.
    public static func serverMessage(challenge: String, nonce: String, clientNonce: String, token: String) -> String {
        "server|\(challenge)|\(nonce)|\(clientNonce)|\(token)"
    }
}

public struct InvitationStatus: OpenEnum {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let open: Self = "open"
    public static let redeemed: Self = "redeemed"
    public static let expired: Self = "expired"
    public static let known: [Self] = [.open, .redeemed, .expired]
}

/// Item of `GET /invitations`; never contains the link or the code.
public struct Invitation: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var status: InvitationStatus
    public var createdAt: Timestamp
    public var validUntil: Timestamp
    public var profileId: String?
    /// The device that redeemed it; revoke the access with `DELETE /devices/{id}`.
    public var deviceId: String?
    /// Device (or token without one) that created it with the permission `invite`; missing if somebody with `manage` did.
    public var invitedBy: String?
    /// Redeemed, but the device has to be approved first (`POST /invitations/{id}/approve`).
    public var waiting: Bool?

    public init(id: String, name: String, status: InvitationStatus, createdAt: Timestamp, validUntil: Timestamp,
                profileId: String? = nil, deviceId: String? = nil, invitedBy: String? = nil, waiting: Bool? = nil) {
        self.invitedBy = invitedBy; self.waiting = waiting
        self.id = id; self.name = name; self.status = status; self.createdAt = createdAt; self.validUntil = validUntil
        self.profileId = profileId; self.deviceId = deviceId
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, status, createdAt = "created_at", validUntil = "valid_until", profileId = "profile_id", deviceId = "device_id"
        case invitedBy = "invited_by", waiting
    }
}

/// `POST /invitations`. With the permission `invite` only `name` counts: one day, a new profile with the age rating of the inviting device.
public struct InvitationCreation: Codable, Sendable, Equatable {
    /// Who or what it is for, e.g. "Anna's Apple TV".
    public var name: String
    /// Profile of the new device (age rating); without it, the default profile.
    public var profileId: String?
    /// The link is valid this long (1 to 30 days, default 7).
    public var validDays: Int?

    public init(name: String, profileId: String? = nil, validDays: Int? = nil) {
        self.name = name; self.profileId = profileId; self.validDays = validDays
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, profileId = "profile_id", validDays = "valid_days" }
}

/// Response to `POST /invitations`: link and code appear only here.
public struct NewInvitation: Codable, Sendable, Equatable {
    public var invitation: Invitation
    public var link: String
    /// Missing without a public IPv4 address or with a port a code cannot name.
    public var code: String?
    public var codeValidUntil: Timestamp?
    /// 20 characters, valid as long as the link and part of it.
    public var longCode: String?

    public init(invitation: Invitation, link: String, code: String? = nil, codeValidUntil: Timestamp? = nil,
                longCode: String? = nil) {
        self.longCode = longCode
        self.invitation = invitation; self.link = link; self.code = code; self.codeValidUntil = codeValidUntil
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case invitation, link, code, codeValidUntil = "code_valid_until", longCode = "long_code" }
}

/// Response to `POST /invitations/challenge`; valid for one attempt within 60 seconds.
public struct InvitationChallenge: Codable, Sendable, Equatable {
    public var id: String
    public var nonce: String

    public init(id: String, nonce: String) { self.id = id; self.nonce = nonce }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, nonce }
}

/// `POST /invitations/redeem`.
public struct InvitationRedemption: Codable, Sendable, Equatable {
    public var challengeId: String
    /// At least 16 characters, random.
    public var clientNonce: String
    /// `InvitationProof.clientMessage`, Base64.
    public var proof: String
    /// From the link; missing with a code.
    public var invitationId: String?
    public var deviceName: String
    public var deviceKind: DeviceKind
    public var platform: String
    public var capabilities: Capabilities?

    public init(challengeId: String, clientNonce: String, proof: String, invitationId: String? = nil, deviceName: String,
                deviceKind: DeviceKind, platform: String, capabilities: Capabilities? = nil) {
        self.challengeId = challengeId; self.clientNonce = clientNonce; self.proof = proof; self.invitationId = invitationId
        self.deviceName = deviceName; self.deviceKind = deviceKind; self.platform = platform; self.capabilities = capabilities
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case challengeId = "challenge_id", clientNonce = "client_nonce", proof, invitationId = "invitation_id"
        case deviceName = "device_name", deviceKind = "device_kind", platform, capabilities
    }
}

public struct InvitationResult: Codable, Sendable, Equatable {
    public var deviceId: String
    /// In plain text only this one time.
    public var token: String
    public var tokenId: String
    public var permissions: [Permission]
    /// `InvitationProof.serverMessage`, Base64: check before keeping the token.
    public var serverProof: String
    public var serverId: String
    public var serverName: String
    /// `host:port` under which the server is reachable from outside.
    public var addresses: [String]
    /// The owner has to approve this device first; until then every request gets `403 approval_pending`.
    public var waiting: Bool?

    public init(deviceId: String, token: String, tokenId: String, permissions: [Permission], serverProof: String, serverId: String,
                serverName: String, addresses: [String], waiting: Bool? = nil) {
        self.waiting = waiting
        self.deviceId = deviceId; self.token = token; self.tokenId = tokenId; self.permissions = permissions
        self.serverProof = serverProof; self.serverId = serverId; self.serverName = serverName; self.addresses = addresses
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case deviceId = "device_id", token, tokenId = "token_id", permissions, serverProof = "server_proof"
        case serverId = "server_id", serverName = "server_name", addresses, waiting
    }
}

/// Part of `GET /me` for a paired device that may also have an access for outside.
public struct AwayOffer: Codable, Sendable, Equatable {
    /// `host:port` under which the server is reachable from outside.
    public var addresses: [String]
    /// It has a valid one. false: fetch one with `POST /me/away`.
    public var active: Bool

    public init(addresses: [String], active: Bool) { self.addresses = addresses; self.active = active }

    enum CodingKeys: String, CodingKey, CaseIterable { case addresses, active }
}

/// Response to `POST /me/away`: second access of a device paired at home, for the way there from outside. The same device, only
/// `read` and `play`. A new one replaces the previous one.
public struct AwayPass: Codable, Sendable, Equatable {
    public var deviceId: String
    /// In plain text only this one time.
    public var token: String
    /// `host:port` under which the server is reachable from outside.
    public var addresses: [String]

    public init(deviceId: String, token: String, addresses: [String]) { self.deviceId = deviceId; self.token = token; self.addresses = addresses }

    enum CodingKeys: String, CodingKey, CaseIterable { case deviceId = "device_id", token, addresses }
}
