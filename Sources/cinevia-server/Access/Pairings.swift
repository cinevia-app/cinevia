import CineviaProtocol
import NIOConcurrencyHelpers

/// Ongoing pairings (`/pairing`). Memory only: a request lives 5 minutes, a restart
/// discards it. The code appears in the server log; whoever types it in on the device gets a token.
final class Pairings: Sendable {
    enum Status: String, Sendable { case waiting, paired, expired, discarded }

    struct Flow: Sendable, Equatable {
        var id: String
        var code: String
        var deviceName: String
        var deviceKind: String
        var platform: String
        var client: String
        /// `PairingRequest.capabilities` as JSON.
        var capabilities: String? = nil
        var validUntil: Int64
        var failedAttempts = 0
        var status = Status.waiting
        /// Address the request came from (attempt limit), nil = unknown.
        var source: String? = nil
        /// Approved on the server (command line, web UI): the device gets the code with `GET /pairing/{id}`
        /// and sends it itself (server session 86).
        var approved = false

        /// The last four characters of the ID, uppercase: the device knows its ID and shows it, the server shows it next to
        /// the code. Whoever approves on the server compares them (otherwise a foreign device with the same name
        /// could get the approval).
        var identifier: String { Self.identifier(id) }
        static func identifier(_ id: String) -> String { String(id.suffix(4)).uppercased() }
    }

    enum Approval: Equatable {
        case unknown
        case finished(Status)
        case approved(Flow)
    }

    enum Acknowledgement: Equatable {
        case unknown
        /// Expired, discarded or already paired: the flow is over.
        case finished(Status)
        case wrong(remaining: Int)
        case correct(Flow)
    }

    let validity: Int64
    let atMostWaiting: Int
    let atMostAttempts: Int
    /// Waiting flows per address (server session 51): more push out the oldest of the same address. Without this limit
    /// a single foreign device on the Wi-Fi took all slots with 8 requests and blocked pairing for everyone
    /// else for 5 minutes; this way a device that restarts pairing replaces only its own old request.
    let atMostPerSource: Int
    private let snapshot = NIOLockedValueBox<[String: Flow]>([:])

    init(validity: Int64 = 300, atMostWaiting: Int = 8, atMostAttempts: Int = 5, atMostPerSource: Int = 3) {
        self.validity = validity
        self.atMostWaiting = atMostWaiting
        self.atMostAttempts = atMostAttempts
        self.atMostPerSource = atMostPerSource
    }

    /// New flow with a fresh code; nil if too many are already waiting. If `source` already has
    /// `atMostPerSource` waiting, its oldest is discarded (status `discarded`) before the overall limit counts.
    func requests(deviceName: String, deviceKind: String, platform: String, client: String, capabilities: String? = nil,
                  source: String? = nil, now: Int64) throws -> Flow? {
        let id = "pair-" + hex(try P256.randomBytes(8)).lowercased()
        let code = try Self.randomCode()
        return snapshot.withLockedValue { all in
            Self.cleanup(&all, now: now, validity: validity)
            if let source {
                let own = all.values.filter { $0.status == .waiting && $0.source == source }
                    .sorted { $0.validUntil != $1.validUntil ? $0.validUntil < $1.validUntil : $0.id < $1.id }
                for old in own.prefix(max(0, own.count - atMostPerSource + 1)) { all[old.id]?.status = .discarded }
            }
            guard all.values.filter({ $0.status == .waiting }).count < atMostWaiting else { return nil }
            let v = Flow(id: id, code: code, deviceName: deviceName, deviceKind: deviceKind, platform: platform,
                            client: client, capabilities: capabilities, validUntil: now + validity, source: source)
            all[id] = v
            return v
        }
    }

    func flow(_ id: String, now: Int64) -> Flow? {
        snapshot.withLockedValue { all in
            Self.cleanup(&all, now: now, validity: validity)
            return all[id]
        }
    }

    /// Waiting pairings, newest first (`GET /pairing`, server session 31).
    func waiting(now: Int64) -> [Flow] {
        snapshot.withLockedValue { all in
            Self.cleanup(&all, now: now, validity: validity)
            return all.values.filter { $0.status == .waiting }.sorted { $0.validUntil != $1.validUntil ? $0.validUntil > $1.validUntil : $0.id < $1.id }
        }
    }

    /// Approves a waiting pairing on the server (permission `manage` or command line on the server). Afterwards only
    /// whoever knows the ID gets the code, i.e. the device that asked; it sends it to `/confirm` as usual.
    func approve(_ id: String, now: Int64) -> Approval {
        snapshot.withLockedValue { all in
            Self.cleanup(&all, now: now, validity: validity)
            guard var v = all[id] else { return .unknown }
            guard v.status == .waiting else { return .finished(v.status) }
            v.approved = true
            all[id] = v
            return .approved(v)
        }
    }

    /// Checks the code. Only one call can get `correct`; after that the flow is `paired`.
    func confirm(_ id: String, code: String, now: Int64) -> Acknowledgement {
        snapshot.withLockedValue { all in
            Self.cleanup(&all, now: now, validity: validity)
            guard var v = all[id] else { return .unknown }
            guard v.status == .waiting else { return .finished(v.status) }
            if Self.equal(v.code, code) {
                v.status = .paired
                all[id] = v
                return .correct(v)
            }
            v.failedAttempts += 1
            if v.failedAttempts >= atMostAttempts { v.status = .discarded }
            all[id] = v
            return v.status == .discarded ? .finished(.discarded) : .wrong(remaining: atMostAttempts - v.failedAttempts)
        }
    }

    /// Mark waiting flows as `expired` once they time out; forget finished ones an hour later.
    private static func cleanup(_ all: inout [String: Flow], now: Int64, validity: Int64) {
        for (id, var v) in all {
            if v.status == .waiting, v.validUntil <= now { v.status = .expired; all[id] = v }
            if v.validUntil + 3600 <= now { all[id] = nil }
        }
    }

    /// Six digits, uniformly distributed (rejection instead of modulo bias).
    static func randomCode() throws -> String {
        while true {
            let b = try P256.randomBytes(4)
            let z = b.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            if z < 4_294_000_000 { return TimeFormat.z(Int(z % 1_000_000), 6) }
        }
    }

    /// Comparison without early exit.
    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
