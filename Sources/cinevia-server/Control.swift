import CineviaProtocol
import NIOConcurrencyHelpers

/// What the server keeps in memory about controlled devices: the last reported
/// playback state (`PUT /devices/{id}/state`) and the numbers of the commands. A restart
/// discards both; the devices report their state again at the next change.
final class Control: Sendable {
    private struct Status {
        var states: [Int64: PlaybackState] = [:]
        /// Number of reports per device since the start: tells a new report from the one before a command.
        var reports: [Int64: UInt64] = [:]
        var nextCommand: UInt64
    }

    private let snapshot: NIOLockedValueBox<Status>

    /// Command IDs start at the start time in milliseconds, so that they stay unique across restarts.
    init(start: Int64 = Posix.now) {
        snapshot = NIOLockedValueBox(Status(nextCommand: UInt64(max(0, start)) * 1000))
    }

    func state(_ device: Int64) -> PlaybackState? { snapshot.withLockedValue { $0.states[device] } }

    func reports(_ device: Int64) -> UInt64 { snapshot.withLockedValue { $0.reports[device] ?? 0 } }

    func report(_ device: Int64, _ z: PlaybackState) {
        snapshot.withLockedValue {
            $0.states[device] = z
            $0.reports[device, default: 0] += 1
        }
    }

    func forget(_ device: Int64) { snapshot.withLockedValue { _ = $0.states.removeValue(forKey: device) } }

    func newCommandId() -> String {
        snapshot.withLockedValue { s in
            s.nextCommand += 1
            return "bef-\(s.nextCommand)"
        }
    }
}
