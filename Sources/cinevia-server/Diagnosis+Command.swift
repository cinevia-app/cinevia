import ArgumentParser
import CineviaProtocol

/// `cinevia-server diagnose`: the same diagnosis as the MCP tool, on the machine and also without a running service
/// (task 77). Only reads: configuration, folders, `systemctl is-active` and the warnings in the journal (as root
/// or in the group systemd-journal). With `--report` the ready-made, redacted text for a GitHub issue.
struct DiagnosisCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "diagnose",
        abstract: "Check system, service, folders, network, Bonjour and log (read-only); --report for a GitHub issue.")

    @Option(help: "Data directory (default like the service: /var/lib/\(Product.identifier), otherwise ~/.\(Product.identifier)).") var data: String?
    @Option(help: "Configuration file (default /etc/\(Product.identifier)/configuration.json, otherwise <data>/configuration.json).") var configuration: String?
    @Flag(help: "Ready-made bug report (Markdown, without tokens, user names, host name, addresses).") var report = false
    @Option(help: "With --report: what happened, in your own words.") var description: String?
    @Flag(help: "As JSON (like the MCP tool).") var json = false

    func run() async throws {
        // Without root and without --data the default would be ~/.cinevia, although the service uses /var/lib/cinevia: then
        // take the service's directory and say that it becomes complete with sudo (Linux finding, server session 78).
        let (v, file, withoutPermission) = Configuration.placeForCommand(data: data, configuration: configuration)
        var situation = Diagnosis.Situation(dataDirectory: v, configuration: Configuration(), configurationFile: file, sources: [], backupFolder: nil)
        situation.withoutPermission = withoutPermission
        var upfront: [Diagnosis.Point] = []
        if withoutPermission {
            upfront.append(.init(area: "system", name: "permissions", state: .hint,
                               text: "without root: \(v) and the journal are only partly readable, some items may be wrong",
                               nextStep: "run with sudo: sudo \(Product.identifier)-server diagnose"))
        }
        do {
            situation.configuration = try Configuration.readFile(file) ?? Configuration()
        } catch where withoutPermission {
            // not readable without root: raise reports "not checkable"
        } catch {
            upfront.append(.init(area: "folder", name: "configuration", state: .problem, text: "\(file): \(error)",
                               nextStep: "fix the file (JSON, known fields; docs/operations.md)"))
        }
        situation.sources = SourceManagement(configured: situation.configuration.sources.map(Posix.absolute), dataDirectory: v).sources.map(\.path)
        situation.backupFolder = situation.configuration.backupFolder.map(Posix.absolute)
        let service = "\(Product.identifier)-server"
        if let sc = ["/usr/bin/systemctl", "/bin/systemctl"].first(where: { Posix.info($0) != nil }) {
            let r = try? Updater.run(sc, ["is-active", service], timeout: 10)
            situation.service = r.map { $0.output.split(separator: "\n").first.map(String.init) ?? "unknown" } ?? "unknown"
            if let jc = ["/usr/bin/journalctl", "/bin/journalctl"].first(where: { Posix.info($0) != nil }),
               let j = try? Updater.run(jc, Diagnosis.journalArguments(service: service, since: Self.installedSince()),
                                                     timeout: 20), j.status == 0 {
                situation.journal = j.output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            }
        }
        // Only the running server knows pending pairings (in memory); ask it with the command-line key
        if let g = PlaceKey.readFile(v), let address = g.address,
           let a = try? await Fetch.fetch(address + "/api/\(Product.apiVersion)/pairing", header: [("Authorization", "Bearer " + g.key)],
                                          atMost: 1 << 20, timeout: .seconds(5), withoutCheck: true),
           a.status == 200, let l = try? JSON.decode(Listing<PairingWaiting>.self, a.body) {
            situation.pairings = l.items.map { Diagnosis.WaitingPairing(device: PairingCommand.device($0),
                                                                          rest: max(0, (TimeFormat.fromISO($0.validUntil) ?? Posix.now) - Posix.now)) }
        }
        var e = Diagnosis.raise(situation)
        e.points.insert(contentsOf: upfront, at: 0)
        e.problems += upfront.filter { $0.state == .problem }.count
        e.hints += upfront.filter { $0.state == .hint }.count
        if json {
            print(String(decoding: try JSON.encode(e), as: UTF8.self))
        } else if report {
            print(Diagnosis.report(e, description: description))
        } else {
            print(Diagnosis.text(e))
        }
        if e.problems > 0 && !report && !json { throw ExitCode(2) }
    }

    /// When the running program was installed (`ctime` of the program file, links resolved).
    static func installedSince() -> Int64? {
        let path = Posix.realPath("/proc/self/exe") ?? Posix.realPath(Posix.absolute(CommandLine.arguments.first ?? ""))
        return path.flatMap(Posix.statusChanged)
    }
}

extension Diagnosis {
    /// Warnings from the journal only from this boot of the machine and since the installation of the running program
    /// (cross-check 4, server session 81: lines from earlier installations and boots were counted too).
    static func journalArguments(service: String, since: Int64?) -> [String] {
        var a = ["-u", service, "-u", "\(LegacyV1.productId)-server", "-p", "warning", "-b"]
        if let since { a += ["--since", "@\(since)"] }
        return a + ["-n", "30", "-o", "short-iso", "--no-pager", "-q"]
    }
}
