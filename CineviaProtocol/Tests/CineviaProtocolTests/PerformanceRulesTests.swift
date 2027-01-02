import Foundation
import Testing

@testable import CineviaProtocol

/// Every planted bottleneck must be named, and nothing else may be named in its place.
struct PerformanceRulesTests {
    static let library = [Demand(kind: .dvd, averageMbit: 6, peakMbit: 10, films: 40), Demand(kind: .bluray, averageMbit: 28, peakMbit: 48, films: 200),
                          Demand(kind: .uhd, averageMbit: 65, peakMbit: 128, films: 20)]

    static func transfer(_ average: Double, worst: Double? = nil, idle: Double = 4) -> TransferProbe {
        TransferProbe(averageMbit: average, worstSecondMbit: worst ?? average * 0.9, seconds: 10, bytes: Int64(average * 1_250_000), idleMs: idle)
    }

    /// Everything fast enough for 4K.
    static func healthy() -> PerformanceMeasurement {
        PerformanceMeasurement(
            machine: MachineStatus(cores: 4, temperatureCelsius: 46, undervoltage: false, ownCPUPercent: 3, foreignCPUPercent: 12, foreignIowaitPercent: 4,
                                   network: ServerLink(name: "eth0", speedMbit: 1000, fullDuplex: true, received: 200_000_000, sent: 100_000_000, errors: 0),
                                   disks: [SourceDisk(sourceId: "q-1", name: "Films", usbMbit: 5000, raid: "raid1", raidDegraded: false, raidSyncing: false)]),
            disks: [DiskProbe(sourceId: "q-1", name: "Films", sequentialMbit: 1500, slowestMbit: 1200, seekMs: 14, seekMsMax: 30, firstAccessMs: 20)],
            network: transfer(850), film: transfer(800),
            player: PlayerStatus(link: .wired, thermal: "nominal", decodes4K: true, matchesFrameRate: true), demands: library)
    }

    private func codes(_ r: PerformanceResult) -> [PerformanceFinding.Code] { r.findings.map(\.code) }
    private func playable(_ r: PerformanceResult, _ k: Demand.Class) -> PerformanceResult.Grade? { r.playable.first { $0.kind == k }?.grade }

    @Test func healthyNamesNothing() {
        let r = PerformanceRules.evaluate(Self.healthy())
        #expect(r.bottleneck == nil)
        #expect(r.findings.isEmpty)
        #expect(!r.incomplete)
        #expect(r.playable.allSatisfy { $0.grade == .good })
    }

    @Test func slowWifi() {
        var m = Self.healthy()
        m.player.link = .wifi
        m.network = Self.transfer(60, worst: 30); m.film = Self.transfer(58, worst: 28)
        let r = PerformanceRules.evaluate(m)
        #expect(r.bottleneck?.code == .wifiSlow)
        #expect(r.bottleneck?.weight == .problem)
        #expect(playable(r, .uhd) == .poor)
        #expect(playable(r, .bluray) == .tight)
        #expect(playable(r, .dvd) == .good)
    }

    @Test func unsteadyWifiDespiteGoodAverage() {
        var m = Self.healthy()
        m.player.link = .wifi
        m.network = Self.transfer(300, worst: 20); m.film = Self.transfer(290, worst: 20)
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .wifiUnsteady)
    }

    @Test func serverCardWith100Mbit() {
        var m = Self.healthy()
        m.machine?.network?.speedMbit = 100
        m.network = Self.transfer(93); m.film = Self.transfer(92)
        let r = PerformanceRules.evaluate(m)
        #expect(r.bottleneck?.code == .serverLinkSlow)
        #expect(!codes(r).contains(.serverLinkSlow))
    }

    /// The card is slow, but the Wi-Fi is far slower: the Wi-Fi is the bottleneck, the card a hint.
    @Test func slowerLinkWins() {
        var m = Self.healthy()
        m.machine?.network?.speedMbit = 100
        m.player.link = .wifi
        m.network = Self.transfer(30); m.film = Self.transfer(30)
        let r = PerformanceRules.evaluate(m)
        #expect(r.bottleneck?.code == .wifiSlow)
        #expect(codes(r).contains(.serverLinkSlow))
    }

    @Test func slowCableNetwork() {
        var m = Self.healthy()
        m.network = Self.transfer(40); m.film = Self.transfer(40)
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .networkSlow)
    }

    @Test func awayIsNotTheWifi() {
        var m = Self.healthy()
        m.player.link = .wifi; m.player.away = true
        m.network = Self.transfer(35, idle: 45); m.film = Self.transfer(35, idle: 45)
        let r = PerformanceRules.evaluate(m)
        #expect(r.bottleneck?.code == .awaySlow)
        #expect(!codes(r).contains(.networkDelay))
    }

    @Test func slowDisk() {
        var m = Self.healthy()
        m.disks[0].sequentialMbit = 90; m.disks[0].slowestMbit = 60
        m.film = Self.transfer(85)
        let r = PerformanceRules.evaluate(m)
        #expect(r.bottleneck?.code == .diskSlow)
        #expect(r.bottleneck?.source == "Films")
        m.machine?.disks[0].usbMbit = 480
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .usbSlow)
        m.machine?.disks[0].usbMbit = 5000
        m.machine?.foreignIowaitPercent = 45
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .serverDisksBusyForeign)
        m.machine?.disks[0].networkDrive = true
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .networkDriveSlow)
    }

    @Test func filmFasterThanTheSamplesClearsTheDisk() {
        var m = Self.healthy()
        m.disks[0].sequentialMbit = 120; m.disks[0].slowestMbit = 90
        #expect(PerformanceRules.evaluate(m).bottleneck == nil)
        m.film = Self.transfer(118)
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .diskSlow)
    }

    @Test func busyServer() {
        var m = Self.healthy()
        m.film = Self.transfer(50)
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .serverSlow)
        m.machine?.foreignCPUPercent = 92
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .serverBusyForeign)
        m.machine?.foreignCPUPercent = 5; m.machine?.ownCPUPercent = 90
        #expect(PerformanceRules.evaluate(m).bottleneck?.code == .serverBusyOwn)
    }

    /// Fast everywhere and still judder: only the screen setting is named.
    @Test func frameRateSetting() {
        var m = Self.healthy()
        m.player.matchesFrameRate = false
        let r = PerformanceRules.evaluate(m)
        #expect(r.bottleneck == nil)
        #expect(codes(r) == [.frameRateNotMatched])
        m.player.matchesFrameRate = nil
        #expect(PerformanceRules.evaluate(m).findings.isEmpty)
    }

    @Test func stateOfTheMachine() {
        var m = Self.healthy()
        m.machine?.undervoltage = true; m.machine?.temperatureCelsius = 86
        m.machine?.disks[0].raidDegraded = true; m.machine?.network?.errors = 900_000
        m.disks[0].firstAccessMs = 9000
        let r = PerformanceRules.evaluate(m)
        #expect(r.bottleneck == nil)
        #expect(Set(codes(r)) == [.serverVoltage, .serverHot, .raidDegraded, .serverLinkErrors, .diskSleeps])
        // Problems before hints
        let weights = r.findings.map(\.weight)
        #expect(weights == weights.filter { $0 == .problem } + weights.filter { $0 == .hint })
    }

    /// Few errors among hundreds of millions of packets are normal (0.04 % on a real Raspberry Pi).
    @Test func fewErrorsAreNormal() {
        var m = Self.healthy()
        m.machine?.network?.received = 287_000_000; m.machine?.network?.errors = 108_830
        #expect(PerformanceRules.evaluate(m).findings.isEmpty)
    }

    @Test func missingValuesAreNotGuessed() {
        let r = PerformanceRules.evaluate(PerformanceMeasurement())
        #expect(r.bottleneck == nil)
        #expect(r.findings.isEmpty)
        #expect(r.incomplete)
        #expect(r.playable.allSatisfy { $0.grade == .unknown })
        var m = Self.healthy()
        m.film = nil
        #expect(PerformanceRules.evaluate(m).incomplete)
    }

    /// A library without 4K is not judged by 4K.
    @Test func judgedByOwnLibrary() {
        var m = Self.healthy()
        m.demands = [Demand(kind: .dvd, averageMbit: 6, peakMbit: 10, films: 40), Demand(kind: .bluray, averageMbit: 28, peakMbit: 48), Demand(kind: .uhd, averageMbit: 65, peakMbit: 128)]
        m.network = Self.transfer(60); m.film = Self.transfer(58); m.player.decodes4K = false
        let r = PerformanceRules.evaluate(m)
        #expect(r.bottleneck == nil)
        #expect(!codes(r).contains(.playerNo4K))
        #expect(playable(r, .uhd) == .poor)
    }

    @Test func roundTrip() throws {
        let m = Self.healthy()
        let d = try JSONEncoder().encode(m)
        #expect(try JSONDecoder().decode(PerformanceMeasurement.self, from: d) == m)
        #expect(String(decoding: d, as: UTF8.self).contains("\"foreign_iowait_percent\""))
    }
}
