import Testing

@testable import CineviaProtocol

struct PlaybackRulesTests {
    private let demand = Demand(kind: .bluray, averageMbit: 28, peakMbit: 48)
    private let calm = MachineStatus(ownCPUPercent: 3, foreignCPUPercent: 10, foreignIowaitPercent: 4)
    private func samples(buffer: Double?, mbit: Double?) -> [PlaybackSample] {
        (0..<10).map { PlaybackSample(position: Double($0), receivedMbit: mbit, networkBufferMB: buffer, pictureLead: 0.1) }
    }
    private func cause(_ buffer: Double?, _ mbit: Double?, _ m: MachineStatus?, answered: Bool = true, _ p: PlayerStatus = PlayerStatus(link: .wifi)) -> PlaybackStall.Cause {
        PlaybackRules.cause(samples: samples(buffer: buffer, mbit: mbit), machine: m, answered: answered, player: p, demand: demand)
    }

    @Test func line() {
        #expect(cause(0, 8, calm) == .wifi)
        #expect(cause(0, 8, calm, PlayerStatus(link: .wired)) == .network)
        #expect(cause(0, 8, calm, PlayerStatus(link: .wifi, away: true)) == .away)
        // The away port does not tell the state of the machine
        #expect(cause(0, 8, nil, PlayerStatus(link: .cellular, away: true)) == .away)
    }

    @Test func server() {
        #expect(cause(0, 8, MachineStatus(foreignIowaitPercent: 45)) == .diskForeign)
        #expect(cause(0, 8, MachineStatus(foreignCPUPercent: 90)) == .serverForeign)
        #expect(cause(0, 8, MachineStatus(ownCPUPercent: 90)) == .serverOwn)
        #expect(cause(0, 8, MachineStatus(disks: [SourceDisk(sourceId: "q", name: "q", busyPercent: 97)])) == .disk)
        #expect(cause(0, 0, nil, answered: false) == .serverUnreachable)
    }

    /// Full buffer: the device, even if the server is busy at the same time.
    @Test func device() {
        #expect(cause(20, 40, MachineStatus(foreignIowaitPercent: 60)) == .player)
        #expect(cause(20, 40, calm, PlayerStatus(thermal: "serious")) == .playerHot)
    }

    @Test func notGuessed() {
        #expect(cause(nil, 8, calm) == .unknown)
        // Enough arrived and the server was calm: neither is to blame
        #expect(cause(0, 80, calm) == .unknown)
        // An older server that does not report its state
        #expect(cause(0, 8, nil) == .unknown)
    }
}
