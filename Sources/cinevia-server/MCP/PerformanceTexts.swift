import CineviaMCP
import CineviaProtocol

/// English sentences for the findings of the performance check, for the MCP tool. The app has its own, translated ones.
enum PerformanceTexts {
    static func number(_ x: Double) -> String { x >= 10 || x == x.rounded() ? String(Int(saturating: x.rounded())) : String((x * 10).rounded() / 10) }

    static func finding(_ f: PerformanceFinding) -> String {
        let v = f.value.map(number) ?? "?", t = f.target.map(number) ?? "?", s = f.source.map { "\"\($0)\"" } ?? "the source"
        return switch f.code {
        case .diskSlow: "The disk of \(s) delivers \(v) Mbit/s, \(t) would be needed. Check its health and connection; a slow or failing disk has to be replaced."
        case .diskSeeksSlow: "The disk of \(s) needs \(v) ms to jump to another place. Starting and skipping take longer."
        case .diskSleeps: "The disk of \(s) was asleep and needed \(v) s to wake up. The first film of the evening starts later; a longer spin-down time avoids that."
        case .diskUnreachable: "The source \(s) cannot be reached. Check cable, power and mount."
        case .usbSlow: "The disk of \(s) is connected at USB 2 speed and delivers \(v) Mbit/s, \(t) would be needed. Use a USB 3 port and a USB 3 cable."
        case .networkDriveSlow: "The network drive of \(s) delivers \(v) Mbit/s, \(t) would be needed. Every film crosses the network twice; a disk at the server itself is faster."
        case .raidDegraded: "The RAID of \(s) is incomplete: a disk has failed. Replace it soon, the next failure loses the films."
        case .raidSyncing: "The RAID of \(s) is being checked or rebuilt. It is slower until that is finished; measure again then."
        case .serverLinkSlow: "The network port of the server runs at \(v) Mbit/s. Use a cable of category 5e or better and a gigabit port at the router or switch."
        case .serverLinkErrors: "\(v) % of the packets at the server's network card were damaged or dropped. Try another cable and another port."
        case .serverOnWifi: "The server is connected by Wi-Fi and delivers \(v) Mbit/s, \(t) would be needed. Connect it to the router by cable."
        case .serverBusyForeign: "Other programs keep the server's processor busy\(f.value.map { " (\(number($0)))" } ?? "")."
        case .serverBusyOwn: "Cinevia's own background work keeps the processor busy. Move it into the night window."
        case .serverSlow: "Disk and network are each fast enough, but together only \(v) Mbit/s arrive, \(t) would be needed. The server's computer is the limit."
        case .serverDisksBusyForeign: "Other programs keep the server's disks busy. Move backups and downloads to a time when nobody is watching."
        case .serverHot: "The server's processor is at \(v) °C and slows down. Give it air or a fan."
        case .serverVoltage: "The server gets too little voltage. Use the power supply made for it; disks may need their own."
        case .serverSwapping: "The server has too little memory and moves \(v) MB/s back from swap. Stop other programs or add memory."
        case .wifiSlow: "The Wi-Fi delivers \(v) Mbit/s to the device, \(t) would be needed. A cable solves it; otherwise 5 GHz and a shorter way to the router."
        case .wifiUnsteady: "The Wi-Fi breaks down to \(v) Mbit/s at times. A cable solves it; otherwise 5 GHz and a shorter way to the router."
        case .networkSlow: "The network delivers \(v) Mbit/s to the device, \(t) would be needed. Check cables, switch and powerline adapters in between."
        case .networkUnsteady: "The network breaks down to \(v) Mbit/s at times. Check cables, switch and powerline adapters in between."
        case .networkDelay: "The server answers after \(v) ms. Menus and skipping feel slow."
        case .awaySlow: "The connection from outside delivers \(v) Mbit/s, \(t) would be needed. Usually the upload of the line at home is the limit."
        case .playerHot: "The device is too hot and slows itself down. Give it air."
        case .playerNo4K: "This device does not decode 4K in hardware."
        case .frameRateNotMatched: "The television does not follow the film's frame rate, so slow camera moves judder. On Apple TV: Settings, Video and Audio, Match Content, Match Frame Rate."
        default: "\(f.code.rawValue)\(f.value.map { " (\(number($0)))" } ?? "")."
        }
    }

    static func cause(_ c: PlaybackStall.Cause) -> String {
        switch c {
        case .wifi: "the Wi-Fi delivered too little"
        case .network: "the network delivered too little"
        case .away: "the connection from outside delivered too little"
        case .disk: "the server's disk was fully busy"
        case .diskForeign: "other programs kept the server's disks busy"
        case .serverForeign: "other programs kept the server's processor busy"
        case .serverOwn: "the server's own work kept its processor busy"
        case .serverUnreachable: "the server did not answer"
        case .player: "the data was there, the device did not keep up"
        case .playerHot: "the device was too hot"
        default: "cause unknown"
        }
    }

    static func kind(_ k: Demand.Class) -> String { switch k { case .dvd: "DVD"; case .bluray: "Blu-ray"; case .uhd: "4K"; default: k.rawValue } }

    static func report(_ r: PerformanceReport) -> String {
        let head = "\(r.createdAt ?? ""), \(r.deviceName ?? "unknown device"): "
        if let p = r.playback {
            let count = p.stalls.count.addingSaturating(p.moreStalls)
            guard count > 0 else { return head + "played \(Int(saturating: p.seconds / 60)) min without a stall." }
            var causes: [PlaybackStall.Cause: Int] = [:]
            for s in p.stalls { causes[s.cause, default: 0] += 1 }
            let text = causes.sorted { ($1.value, $0.key.rawValue) < ($0.value, $1.key.rawValue) }.map { "\($0.value) times \(cause($0.key))" }
            return head + "played \(Int(saturating: p.seconds / 60)) min, \(count) stall(s): " + text.joined(separator: ", ") + "."
        }
        guard let e = r.result else { return head + "no result." }
        var lines = [head + (e.bottleneck.map { "bottleneck: " + finding($0) } ?? (e.incomplete ? "check incomplete, no bottleneck found in what was measured." : "no bottleneck."))]
        lines += e.findings.map { "- " + finding($0) }
        lines.append("Plays: " + e.playable.map { "\(kind($0.kind)) \($0.grade.rawValue)" }.joined(separator: ", ") + ".")
        return lines.joined(separator: "\n")
    }

    static func machine(_ m: MachineStatus) -> String {
        var p: [String] = [m.model ?? "Server"]
        if let t = m.temperatureCelsius { p.append("\(number(t)) °C") }
        if let c = m.foreignCPUPercent, let o = m.ownCPUPercent { p.append("processor \(number(o)) % Cinevia, \(number(c)) % others") }
        if let a = m.memoryAvailable, let t = m.memoryTotal, t > 0 { p.append("\(number(Double(a) / Double(t) * 100)) % of the memory free") }
        if let n = m.network { p.append("network \(n.name)" + (n.speedMbit.map { " \($0) Mbit/s" } ?? (n.wireless ? " (Wi-Fi)" : ""))) }
        if !m.background.isEmpty { p.append("working on: " + m.background.joined(separator: ", ")) }
        if m.playbackRunning { p.append("somebody is watching") }
        return p.joined(separator: ", ") + "."
    }
}

extension MCPTools {
    struct PerformanceInput: Decodable { var kind: String?; var limit: Int? }
    struct PerformanceOutput: Encodable { var machine: MachineStatus; var reports: [PerformanceReport] }

    /// State of the machine now and the stored checks and playbacks; without `manage` only those of the caller's own access.
    func performance(_ e: PerformanceInput, from t: AccessGrant.Token, machine: @escaping @Sendable () -> MachineStatus) async throws -> (PerformanceOutput, String) {
        let kind = try e.kind.map { k in
            let x = PerformanceReport.Kind(rawValue: k)
            guard x.isKnown else { throw ToolError("kind: check or playback.") }
            return x
        }
        let k = catalog, limit = min(max(e.limit ?? 10, 1), 50), own = t.may(.manage) ? nil : t.number
        let r = try await inPool { PerformanceOutput(machine: machine(), reports: try k.performanceReports(token: own, kind: kind, limit: limit)) }
        let none = own == nil ? "No reports yet: start the performance check in the app's settings." : "No reports of this access. Those of other devices need the permission manage."
        return (r, ([PerformanceTexts.machine(r.machine)] + (r.reports.isEmpty ? [none] : r.reports.map(PerformanceTexts.report))).joined(separator: "\n\n"))
    }
}
