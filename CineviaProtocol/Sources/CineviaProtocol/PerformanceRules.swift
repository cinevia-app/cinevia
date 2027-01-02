/// Fixed rules from measurement to verdict, shared by app and server so that both always say the same.
/// The rules prefer "unknown" over a guess: advice that sends someone to buy a cable must rest on a measurement.
public struct PerformanceResult: Codable, Sendable, Equatable {
    public struct Grade: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let good: Self = "good"
        public static let tight: Self = "tight"
        public static let poor: Self = "poor"
        public static let unknown: Self = "unknown"

        public static let known: [Self] = [.good, .tight, .poor, .unknown]
    }
    public struct Playable: Codable, Sendable, Equatable {
        public var kind: Demand.Class
        public var grade: Grade
        public init(kind: Demand.Class, grade: Grade) { self.kind = kind; self.grade = grade }

        enum CodingKeys: String, CodingKey, CaseIterable { case kind, grade }
    }
    /// What limits playback most; nil = nothing found that would.
    public var bottleneck: PerformanceFinding?
    /// Everything else worth knowing, most important first.
    public var findings: [PerformanceFinding]
    public var playable: [Playable]
    /// A main measurement is missing: "no bottleneck" would claim too much.
    public var incomplete: Bool

    public init(bottleneck: PerformanceFinding?, findings: [PerformanceFinding], playable: [Playable], incomplete: Bool) {
        self.bottleneck = bottleneck
        self.findings = findings
        self.playable = playable
        self.incomplete = incomplete
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case bottleneck, findings, playable, incomplete }
}

public struct PerformanceFinding: Codable, Sendable, Equatable {
    public struct Area: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let disk: Self = "disk"
        public static let server: Self = "server"
        public static let network: Self = "network"
        public static let player: Self = "player"
        public static let screen: Self = "screen"

        public static let known: [Self] = [.disk, .server, .network, .player, .screen]
    }
    public struct Weight: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let problem: Self = "problem"
        public static let hint: Self = "hint"

        public static let known: [Self] = [.problem, .hint]
    }
    /// Texts and advice hang on the code (app: string catalog, server: `PerformanceTexts`).
    public struct Code: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let diskSlow: Self = "disk_slow"
        public static let diskSeeksSlow: Self = "disk_seeks_slow"
        public static let diskSleeps: Self = "disk_sleeps"
        public static let diskUnreachable: Self = "disk_unreachable"
        public static let usbSlow: Self = "usb_slow"
        public static let networkDriveSlow: Self = "network_drive_slow"
        public static let raidDegraded: Self = "raid_degraded"
        public static let raidSyncing: Self = "raid_syncing"
        public static let serverLinkSlow: Self = "server_link_slow"
        public static let serverLinkErrors: Self = "server_link_errors"
        public static let serverOnWifi: Self = "server_on_wifi"
        public static let serverBusyForeign: Self = "server_busy_foreign"
        public static let serverBusyOwn: Self = "server_busy_own"
        public static let serverSlow: Self = "server_slow"
        public static let serverDisksBusyForeign: Self = "server_disks_busy_foreign"
        public static let serverHot: Self = "server_hot"
        public static let serverVoltage: Self = "server_voltage"
        public static let serverSwapping: Self = "server_swapping"
        public static let wifiSlow: Self = "wifi_slow"
        public static let wifiUnsteady: Self = "wifi_unsteady"
        public static let networkSlow: Self = "network_slow"
        public static let networkUnsteady: Self = "network_unsteady"
        public static let networkDelay: Self = "network_delay"
        public static let awaySlow: Self = "away_slow"
        public static let playerHot: Self = "player_hot"
        public static let playerNo4K: Self = "player_no_4k"
        public static let frameRateNotMatched: Self = "frame_rate_not_matched"

        public static let known: [Self] = [.diskSlow, .diskSeeksSlow, .diskSleeps, .diskUnreachable, .usbSlow,
            .networkDriveSlow, .raidDegraded, .raidSyncing, .serverLinkSlow, .serverLinkErrors, .serverOnWifi,
            .serverBusyForeign, .serverBusyOwn, .serverSlow, .serverDisksBusyForeign, .serverHot, .serverVoltage,
            .serverSwapping, .wifiSlow, .wifiUnsteady, .networkSlow, .networkUnsteady, .networkDelay, .awaySlow,
            .playerHot, .playerNo4K, .frameRateNotMatched]
    }
    public var code: Code
    public var area: Area
    public var weight: Weight
    /// Measured value and what it was compared with, for the text ("61" of "128" Mbit/s).
    public var value: Double?
    public var target: Double?
    /// Name of the source concerned.
    public var source: String?

    public init(_ code: Code, _ area: Area, _ weight: Weight, value: Double? = nil, target: Double? = nil, source: String? = nil) {
        self.code = code
        self.area = area
        self.weight = weight
        self.value = value
        self.target = target
        self.source = source
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case code, area, weight, value, target, source }
}

public enum PerformanceRules {
    /// Reserve over the film's peak for "good", over its average for "still plays, the buffer bridges peaks".
    static let peakReserve = 1.25, averageReserve = 1.2
    /// A line below this share of its average in the worst second is unsteady.
    static let unsteadyShare = 0.4
    /// A card delivers about 94 % of its nominal speed; from 80 % on it is the limit itself.
    static let linkIsLimit = 0.8

    public static func grade(average: Double, worst: Double, for d: Demand) -> PerformanceResult.Grade {
        if average >= d.peakMbit * peakReserve, worst >= d.averageMbit * averageReserve { return .good }
        if average >= d.averageMbit * averageReserve { return .tight }
        return .poor
    }

    public static func evaluate(_ m: PerformanceMeasurement) -> PerformanceResult {
        let demands = m.demands.isEmpty ? Demand.typical : m.demands
        // Judge by the most demanding class the library holds; without own films by Blu-ray
        let owned = demands.filter { $0.films > 0 }
        let top = (owned.isEmpty ? demands.filter { $0.kind == .bluray } : owned).max { $0.peakMbit < $1.peakMbit } ?? Demand.typical[1]
        var limits: [(finding: PerformanceFinding, ratio: Double)] = []
        var findings: [PerformanceFinding] = []

        network(m, top, &limits, &findings)
        disks(m, top, &limits, &findings)
        machine(m, top, &limits, &findings)
        player(m, owned, &findings)

        // Smallest reserve first: that link breaks first
        limits.sort { $0.ratio < $1.ratio }
        let bottleneck = limits.first?.finding
        let rest = limits.dropFirst().map(\.finding) + findings
        let ordered = rest.filter { $0.weight == .problem } + rest.filter { $0.weight == .hint }
        // The combined measurement counts; the network alone would hide a slow disk
        let whole = m.film ?? (m.disks.isEmpty ? nil : m.network)
        let playable = demands.map { d in
            PerformanceResult.Playable(kind: d.kind, grade: whole.map { t in
                let g = grade(average: t.averageMbit, worst: t.worstSecondMbit, for: d)
                return d.kind == .uhd && m.player.decodes4K == false ? .poor : g
            } ?? .unknown)
        }
        return PerformanceResult(bottleneck: bottleneck, findings: ordered, playable: playable,
                                 incomplete: m.network == nil || m.film == nil || m.machine == nil || m.disks.allSatisfy { $0.sequentialMbit == nil })
    }

    /// Speed of a source. The film is read from the one that measured slowest; if it came faster than the samples, the samples
    /// happened to lie in slow places, and the disk can do at least that much.
    static func speed(_ d: DiskProbe, _ m: PerformanceMeasurement) -> Double? {
        guard let s = d.sequentialMbit else { return nil }
        guard let f = m.film, s == m.disks.compactMap(\.sequentialMbit).min() else { return s }
        return max(s, f.averageMbit)
    }

    private static func network(_ m: PerformanceMeasurement, _ top: Demand, _ limits: inout [(finding: PerformanceFinding, ratio: Double)],
                                _ findings: inout [PerformanceFinding]) {
        guard let n = m.network else { return }
        let g = grade(average: n.averageMbit, worst: n.worstSecondMbit, for: top)
        let link = m.machine?.network
        if g != .good {
            let enoughOnAverage = n.averageMbit >= top.peakMbit * peakReserve
            let code: PerformanceFinding.Code
            if m.player.away {
                code = .awaySlow
            } else if let s = link?.speedMbit, Double(s) < top.peakMbit * peakReserve, n.averageMbit >= Double(s) * linkIsLimit {
                code = .serverLinkSlow
            } else if link?.wireless == true, m.player.link != .wifi {
                code = .serverOnWifi
            } else if m.player.link == .wifi {
                code = enoughOnAverage ? .wifiUnsteady : .wifiSlow
            } else {
                code = enoughOnAverage ? .networkUnsteady : .networkSlow
            }
            let value = enoughOnAverage ? n.worstSecondMbit : n.averageMbit
            let target = enoughOnAverage ? top.averageMbit * averageReserve : top.peakMbit * peakReserve
            limits.append((PerformanceFinding(code, .network, g == .poor ? .problem : .hint, value: value, target: target), value / target))
        } else if n.worstSecondMbit < n.averageMbit * unsteadyShare {
            findings.append(PerformanceFinding(m.player.link == .wifi ? .wifiUnsteady : .networkUnsteady, .network, .hint,
                                               value: n.worstSecondMbit, target: n.averageMbit))
        }
        // A slow card is worth a word even while today's films fit through it
        if let s = link?.speedMbit, s <= 100, !limits.contains(where: { $0.finding.code == .serverLinkSlow }) {
            findings.append(PerformanceFinding(.serverLinkSlow, .network, .hint, value: Double(s), target: 1000))
        }
        // As Double: the counters come from a device, and two large ones do not fit into UInt64 together
        if let l = link, let e = l.errors, let r = l.received, let s = l.sent, case let all = Double(r) + Double(s), all > 1_000_000, Double(e) / all > 0.001 {
            findings.append(PerformanceFinding(.serverLinkErrors, .network, .hint, value: Double(e) / all * 100))
        }
        if let i = n.idleMs, i > (m.player.away ? 150 : 40) {
            findings.append(PerformanceFinding(.networkDelay, .network, .hint, value: i))
        }
    }

    private static func disks(_ m: PerformanceMeasurement, _ top: Demand, _ limits: inout [(finding: PerformanceFinding, ratio: Double)],
                              _ findings: inout [PerformanceFinding]) {
        for d in m.disks {
            let info = m.machine?.disks.first { $0.sourceId == d.sourceId }
            if d.failure == "unreachable" || info?.reachable == false {
                findings.append(PerformanceFinding(.diskUnreachable, .disk, .problem, source: d.name))
                continue
            }
            if let s = speed(d, m) {
                let g = grade(average: s, worst: d.slowestMbit ?? s, for: top)
                if g != .good {
                    let target = top.peakMbit * peakReserve
                    let code: PerformanceFinding.Code = info?.networkDrive == true ? .networkDriveSlow
                        : info?.usbMbit.map { $0 <= 480 } == true ? .usbSlow
                        : (m.machine?.foreignIowaitPercent ?? 0) >= 25 ? .serverDisksBusyForeign : .diskSlow
                    limits.append((PerformanceFinding(code, .disk, g == .poor ? .problem : .hint, value: s, target: target, source: d.name), s / target))
                }
            }
            if let ms = d.seekMs, ms > 60 { findings.append(PerformanceFinding(.diskSeeksSlow, .disk, .hint, value: ms, source: d.name)) }
            if let f = d.firstAccessMs, f > 2000, f > (d.seekMsMax ?? d.seekMs ?? 0) * 3 {
                findings.append(PerformanceFinding(.diskSleeps, .disk, .hint, value: f / 1000, source: d.name))
            }
        }
        for d in m.machine?.disks ?? [] {
            if d.raidDegraded == true { findings.append(PerformanceFinding(.raidDegraded, .disk, .problem, source: d.name)) }
            if d.raidSyncing == true { findings.append(PerformanceFinding(.raidSyncing, .disk, .hint, source: d.name)) }
        }
    }

    private static func machine(_ m: PerformanceMeasurement, _ top: Demand, _ limits: inout [(finding: PerformanceFinding, ratio: Double)],
                                _ findings: inout [PerformanceFinding]) {
        let s = m.machine
        let foreignCPU = (s?.foreignCPUPercent ?? 0) >= 75, ownCPU = (s?.ownCPUPercent ?? 0) >= 75
        let foreignDisk = (s?.foreignIowaitPercent ?? 0) >= 25
        // Disk and network each fast enough, together not: what is left is the server between them
        if let f = m.film, let n = m.network {
            let disk = m.disks.compactMap { speed($0, m) }.min()
            let g = grade(average: f.averageMbit, worst: f.worstSecondMbit, for: top)
            if g != .good, limits.isEmpty, let disk, f.averageMbit < min(n.averageMbit, disk) * 0.7 {
                let code: PerformanceFinding.Code = foreignCPU ? .serverBusyForeign : ownCPU ? .serverBusyOwn : foreignDisk ? .serverDisksBusyForeign : .serverSlow
                let target = top.peakMbit * peakReserve
                limits.append((PerformanceFinding(code, .server, g == .poor ? .problem : .hint, value: f.averageMbit, target: target), f.averageMbit / target))
            }
        }
        guard let s else { return }
        func missing(_ c: PerformanceFinding.Code) -> Bool { !limits.contains { $0.finding.code == c } }
        if foreignCPU, missing(.serverBusyForeign) { findings.append(PerformanceFinding(.serverBusyForeign, .server, .hint, value: s.foreignCPUPercent)) }
        if foreignDisk, missing(.serverDisksBusyForeign) {
            findings.append(PerformanceFinding(.serverDisksBusyForeign, .server, .hint, value: s.foreignIowaitPercent))
        }
        if s.undervoltage == true { findings.append(PerformanceFinding(.serverVoltage, .server, .problem)) }
        if let t = s.temperatureCelsius, t >= 80 { findings.append(PerformanceFinding(.serverHot, .server, t >= 85 ? .problem : .hint, value: t)) }
        if let w = s.swapInPerSecond, w > 5 * 1_048_576 { findings.append(PerformanceFinding(.serverSwapping, .server, .hint, value: w / 1_048_576)) }
    }

    private static func player(_ m: PerformanceMeasurement, _ owned: [Demand], _ findings: inout [PerformanceFinding]) {
        if m.player.thermal == "serious" || m.player.thermal == "critical" {
            findings.append(PerformanceFinding(.playerHot, .player, m.player.thermal == "critical" ? .problem : .hint))
        }
        if m.player.decodes4K == false, owned.contains(where: { $0.kind == .uhd }) { findings.append(PerformanceFinding(.playerNo4K, .player, .hint)) }
        if m.player.matchesFrameRate == false { findings.append(PerformanceFinding(.frameRateNotMatched, .screen, .hint)) }
    }
}
