import CineviaProtocol
import NIOConcurrencyHelpers

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Diagnosis for anyone who runs Cinevia (task 77, item 3): system, service, folders and permissions, network, Bonjour,
/// memory, recent warnings. Per item a status (`ok`, `hint`, `problem`) and, where something needs to be done, the next
/// step. No secrets: no tokens, keys, pairing codes, TMDB keys. Two paths with the same core:
/// the MCP tool `diagnose` in the running server and the command `cinevia-server diagnose` on the machine (which also
/// works when the service is not running; with a look at systemd and the journal).
///
/// `create_report` / `diagnose --report`: the same items as ready-made text for a GitHub issue, passed through
/// `Diagnosis.blackOut`: tokens, codes, user names in paths, host name and addresses redacted.
enum Diagnosis {
    enum Status: String, Codable, Sendable { case ok, hint, problem }

    struct Point: Codable, Sendable, Equatable {
        var area: String
        var name: String
        var state: Status
        var text: String
        var nextStep: String?
        enum CodingKeys: String, CodingKey { case area, name, state, text, nextStep = "next_step" }
    }

    struct Outcome: Codable, Sendable {
        var version: String
        var system: String
        var time: String
        var problems: Int
        var hints: Int
        var points: [Point]
        var warnings: [String]
    }

    /// What the diagnosis needs; in the server from the running state, in the command from configuration.json.
    struct Situation: Sendable {
        var dataDirectory: String
        var configuration: Configuration
        var configurationFile: String
        /// Sources with path (from sources.json and configuration.json); in the server those of the catalog.
        var sources: [String]
        var backupFolder: String?
        /// In the server: since when it has been running, how many titles it knows. In the command nil.
        var runningSince: Int64? = nil
        var title: Int? = nil
        var setUp: Bool? = nil
        /// In the command: state of the service and warnings from the journal (`systemctl`, `journalctl`).
        var service: String? = nil
        var journal: [String] = []
        /// In the command without root: the data directory and configuration of the service are not readable. Whatever
        /// depends on them is then reported as "not checkable" instead of wrongly "missing" or "not writable" (Linux
        /// finding, server session 78).
        var withoutPermission = false
        /// Pending pairings (device and remaining time in seconds, without code); nil = not asked (server not running).
        var pairings: [WaitingPairing]? = nil
    }

    struct WaitingPairing: Sendable, Equatable {
        var device: String
        var rest: Int64
    }

    // MARK: Warnings in memory

    /// The most recent warnings and errors of the log (both log handlers store them here). As a service the server may
    /// not read the journal; this way `diagnose` still sees what went wrong recently.
    static let warningBuffer = NIOLockedValueBox<[String]>([])
    static let warningBufferSize = 40

    static func remember(_ level: String, _ text: String) {
        let line = "\(TimeFormat.iso(Posix.now)) \(level) \(text.prefix(400))"
        warningBuffer.withLockedValue { l in
            l.append(line)
            if l.count > warningBufferSize { l.removeFirst(l.count - warningBufferSize) }
        }
    }

    // MARK: Collect

    static func raise(_ situation: Situation) -> Outcome {
        var p: [Point] = []
        func extra(_ range: String, _ name: String, _ snapshot: Status, _ text: String, _ step: String? = nil) {
            p.append(Point(area: range, name: name, state: snapshot, text: text, nextStep: step))
        }
        let sys = systemText()

        // System
        extra("system", "system", .ok, sys)
        #if arch(arm)
        extra("system", "architektur",   // language-check: german-data (wire key, no English mapping)
             .problem, "32-bit system", "install Raspberry Pi OS 64-bit")
        #endif
        if let (total, freeSpace) = memory() {
            let s: Status = freeSpace < 100 << 20 ? .hint : .ok
            extra("system", "memory", s, "\(mb(total)) total, \(mb(freeSpace)) available",
                 s == .ok ? nil : "check other programs (top); the server needs about 50 MB, plus 100 MB per HLS playback")
        }

        // Service
        if let since = situation.runningSince {
            extra("service", "server", .ok, "running since \(TimeFormat.iso(since)) (\(Posix.now - since) s), version \(Product.version)"
                 + (systemd ? ", as systemd service" : ", started by hand") + ", user \(username)")
        } else if let d = situation.service {
            let active = d.hasPrefix("active")
            extra("service", "server", active ? .ok : .problem, "\(Product.identifier)-server.service: \(d)",
                 active ? nil : "read journalctl -u \(Product.identifier)-server -n 50; start: sudo systemctl restart \(Product.identifier)-server")
        }
        if let k = situation.pairings, !k.isEmpty {
            // Without code (diagnosis and report contain no secrets); `pairing` shows it
            let list = k.map { "\($0.device) (\(PairingCommand.remainingTime($0.rest)) left)" }.joined(separator: ", ")
            extra("service", "pairing", .hint, (k.count == 1 ? "one device is waiting to pair: " : "\(k.count) devices are waiting to pair: ") + list,
                 "show the code: sudo \(Product.identifier)-server pairing (or in the browser /web/#/kopplung)")   // language-check: german-data (web client route)
        }
        if let e = situation.setUp {
            extra("service", "setup", e ? .ok : .hint, e ? "set_up" : "not set up yet",
                 e ? nil : "open https://<host>.local:\(situation.configuration.port)/web/ in the browser and create an access")
        }
        if Posix.info("/var/lib/\(LegacyV1.productId)", episodeLinks: false)?.isDirectory == true, Move.hasStatus("/var/lib/\(LegacyV1.productId)") {
            extra("service", "alter_name", .hint, "/var/lib/\(LegacyV1.productId) still holds a state from before the rename",
                 "run sudo ./install.sh from the new archive once (moves user, data and configuration)")
        }

        // Folders and permissions
        let d = situation.dataDirectory
        // Without root: configuration not readable -> sources and backup unknown
        let configUnknown = situation.withoutPermission && access(situation.configurationFile, R_OK) != 0
        let notCheckable = "not checkable without root", withSudo = "sudo \(Product.identifier)-server diagnose"
        if situation.withoutPermission, Posix.info(d)?.isDirectory == true, !Posix.writable(d) {
            extra("folder", "data", .hint, "\(d) present, \(notCheckable)", withSudo)
        } else if Posix.info(d)?.isDirectory != true {
            extra("folder", "data", .problem, "data directory missing", "start the service once or run install.sh again")
        } else if !Posix.writable(d) {
            extra("folder", "data", .problem, "data directory not writable for \(username)",
                 "sudo chown -R \(Product.identifier):\(Product.identifier) \(d)")
        } else {
            extra("folder", "data", .ok, "\(d), \(space(d))")
        }
        if configUnknown {
            extra("folder", "configuration", .hint, "\(situation.configurationFile) \(notCheckable)", withSudo)
            extra("folder", "sources", .hint, "sources \(notCheckable)", withSudo)
        } else {
            extra("folder", "configuration", Posix.info(situation.configurationFile) != nil ? .ok : .hint,
                 Posix.info(situation.configurationFile) != nil ? situation.configurationFile : "\(situation.configurationFile) missing (defaults apply)")
        }
        if !configUnknown, situation.sources.isEmpty {
            extra("folder", "sources", .hint, "no source set up", "in the browser under Sources, choose the folder with the movies")
        }
        for (i, q) in situation.sources.enumerated() {
            let name = "source_\(i + 1)"
            guard let info = Posix.info(q), info.isDirectory else {
                extra("folder", name, .problem, "\(q) missing or not a folder", "disk mounted? mount, /etc/fstab; otherwise remove the source in the browser")
                continue
            }
            if access(q, R_OK | X_OK) != 0 {
                extra("folder", name, .problem, "\(q) not readable for \(username)",
                     "mount the disk under /srv or grant read permission (sudo setfacl -R -m u:\(Product.identifier):rX \(q); \(aclMissing)); docs/operations.md, disks")
                continue
            }
            let videos = countVideos(q, atMost: 2000)
            let writeFile = Posix.writable(q)
            var text = "\(q), readable, \(videos >= 2000 ? "2000+" : String(videos)) video files (top 3 levels), \(space(q))"
            if !writeFile && situation.configuration.sidecars { text += ", not writable (no <file>.cinevia.json)" }
            extra("folder", name, videos == 0 ? .hint : .ok, text,
                 videos == 0 ? "right folder? subfolders with .mkv/.mp4/.iso expected" : nil)
            // Results of converters (server session 85: on the Pi 500 at delivery after 20 min of computing)
            let (snapshot, ztext, step) = Self.conversionTargets(q)
            extra("folder", name + "_ergebnisse", snapshot, ztext, step)   // language-check: german-data (wire key, no English mapping)
        }
        if configUnknown {
            extra("folder", "backup", .hint, "backup \(notCheckable)", withSudo)
        } else if let s = situation.backupFolder, !s.isEmpty {
            let present = Posix.info(s)?.isDirectory == true
            extra("folder", "backup", present && Posix.writable(s) ? .ok : .problem,
                 present ? "\(s)\(Posix.writable(s) ? "" : " not writable"), \(space(s))" : "\(s) missing",
                 present && Posix.writable(s) ? nil : "disk mounted? create the folder and make it owned by \(Product.identifier)")
        } else {
            extra("folder", "backup", .hint, "no daily backup configured",
                 "in the browser under Settings, choose a folder on a disk other than the system card")
        }

        // Network and Bonjour
        let k = situation.configuration
        extra("network", "port", .ok, "Port \(k.port), \(k.tls ? "HTTPS (self-signed or own certificate)" : "HTTP without TLS")")
        let interfaces = MDNSResponder.interfaces()
        if interfaces.isEmpty {
            extra("network", "interfaces", .problem, "no network interface with IPv4 and multicast", "check network cable/Wi-Fi (ip addr)")
        } else {
            extra("network", "interfaces", .ok, interfaces.map { "\($0.name) \($0.address.map(String.init).joined(separator: "."))" }.joined(separator: ", "))
        }
        let services = ([Product.bonjourService] + LegacyV1.bonjourServices).joined(separator: " and ")
        extra("bonjour", "announcement", k.bonjour ? .ok : .hint,
             k.bonjour ? "on: \(services) as \(Posix.hostname)" : "off (bonjour: false or --without-bonjour)",
             k.bonjour ? nil : "devices find the server only by its address; in a container network_mode: host")

        // Memory (process)
        if let rss = ownMemory() {
            extra("memory", "server", rss > 1 << 30 ? .hint : .ok, "memory of the server \(mb(rss))")
        }
        if let t = situation.title { extra("memory", "catalog", .ok, "\(t) titles in the catalog") }

        // Warnings
        let warn = situation.runningSince != nil ? warningBuffer.withLockedValue { $0 } : situation.journal
        let w = Array(warn.suffix(15))
        extra("log", "warnings", w.isEmpty ? .ok : .hint, w.isEmpty ? (situation.runningSince != nil ? "no warnings since the start" : "no warnings in the journal (or not readable: run as root)") : "\(warn.count) warnings/errors, the latest below",
             w.isEmpty ? nil : "read the lines below; if in doubt, run create_report and open an issue")

        return Outcome(version: Product.version, system: sys, time: TimeFormat.iso(Posix.now),
                        problems: p.filter { $0.state == .problem }.count, hints: p.filter { $0.state == .hint }.count,
                        points: p, warnings: w.map { blackOut($0) })
    }

    /// One sentence for the model or the console.
    static func short(_ e: Outcome) -> String {
        if e.problems == 0 && e.hints == 0 { return "All fine (\(e.points.count) items checked)." }
        let first = e.points.filter { $0.state == .problem } + e.points.filter { $0.state == .hint }
        return "\(e.problems) problems, \(e.hints) hints. First: " + first.prefix(3).map { "\($0.name): \($0.text)" + ($0.nextStep.map { " -> \($0)" } ?? "") }.joined(separator: "; ")
    }

    static func text(_ e: Outcome) -> String {
        var z = ["\(Product.name) \(e.version), \(e.system), \(e.time)", short(e), ""]
        for p in e.points {
            let characters = p.state == .ok ? "ok  " : p.state == .hint ? "HINT" : "PROB"
            z.append("\(characters) \(p.area)/\(p.name): \(p.text)")
            if let s = p.nextStep { z.append("       -> \(s)") }
        }
        if !e.warnings.isEmpty { z.append(""); z.append("Recent warnings:"); z += e.warnings.map { "  " + $0 } }
        return z.joined(separator: "\n")
    }

    // MARK: Report

    /// Bug report for a GitHub issue (Markdown), redacted. `description`: what the user experienced.
    static func report(_ e: Outcome, description: String? = nil) -> String {
        var z: [String] = ["## What happened", "", (description?.isEmpty == false ? description! : "<please describe in your own words: what you did, what you expected, what happened instead>"), ""]
        z += ["## Environment", "", "- \(Product.name) \(e.version)", "- \(e.system)", "- Created \(e.time)", ""]
        z += ["## Diagnosis", "", short(e), "", "| Status | Item | Finding | Next step |", "|---|---|---|---|"]
        for p in e.points {
            z.append("| \(p.state.rawValue) | \(p.area)/\(p.name) | \(cell(p.text)) | \(cell(p.nextStep ?? "")) |")
        }
        if !e.warnings.isEmpty {
            z += ["", "## Recent warnings in the log", "", "```"] + e.warnings + ["```"]
        }
        z += ["", "<sub>Created with `create_report` or `\(Product.identifier)-server diagnose --report`. Tokens, codes, user names in paths, host name and addresses are removed; please read it anyway before submitting.</sub>"]
        return blackOut(z.joined(separator: "\n"))
    }

    static func cell(_ s: String) -> String { s.split(separator: "|", omittingEmptySubsequences: false).joined(separator: "\\|") }

    /// Removes what does not belong in a public issue: tokens (`mh1_...`), bearer values, pairing codes,
    /// user names in home paths, the host name, IPv4 addresses (except the first byte) and key values
    /// (`tmdb...=...`, `key=...`, also the old German spelling).
    static func blackOut(_ s: String, computer: String = Posix.hostname) -> String {
        var t = s
        t = replace(t, #"mh1_[A-Za-z0-9_\-]+"#, "mh1_***")
        t = replace(t, #"(?i)(bearer\s+)[A-Za-z0-9._\-]+"#, "$1***")
        t = replace(t, #"(Code\s+)[0-9]{4,8}"#, "$1******")
        t = replace(t, #"(/home/|/Users/)[^/\s"']+"#, "$1<user>")
        t = replace(t, #"(?i)((?:tmdb[_a-z]*|schluessel|token|passwort|password)\s*[=:]\s*)\S+"#, "$1***")   // language-check: german-data
        t = replace(t, #"\b(\d{1,3})\.\d{1,3}\.\d{1,3}\.\d{1,3}\b"#, "$1.x.x.x")
        let short = computer.split(separator: ".").first.map(String.init) ?? computer
        if short.count >= 3 {
            t = t.replacingAll(short, "<host>")
        }
        return t
    }

    private static func replace(_ s: String, _ pattern: String, _ through: String) -> String {
        guard let r = try? Regex(pattern) else { return s }
        return s.replacing(r) { m in
            var off = through
            if off.contains("$1"), m.output.count > 1, let g = m.output[1].substring { off = off.replacingAll("$1", String(g)) }
            return off
        }
    }

    // MARK: Helpers

    static var systemd: Bool { getenv("INVOCATION_ID") != nil || getenv("JOURNAL_STREAM") != nil }

    /// May the service write to the folders that converter results go to: `.conversions/` (or the root in which it
    /// gets created) and, for the companion audio next to the original, the first-level folders (at most 500)?
    static func conversionTargets(_ q: String) -> (Status, String, String?) {
        let u = q + "/" + Posix.conversionFolder
        var targets = [Posix.info(u)?.isDirectory == true ? u : q]
        if !targets.contains(q) { targets.append(q) }
        for n in Posix.items(q).sorted().prefix(500) where !n.hasPrefix(".") && Posix.info(q + "/" + n)?.isDirectory == true {
            targets.append(q + "/" + n)
        }
        let may = serviceMayWrite(targets)
        let no = targets.filter { !may.contains($0) }
        let who = serviceUser?.name ?? username
        guard let earliest = no.first else {
            return (.ok, "converter results: \(who) may write to \(targets.count) folders (root, .conversions, first level)", nil)
        }
        let text = "converter results (companion audio, conversions) cannot be delivered: \(who) may not write to "
            + "\(no.count) of \(targets.count) folders, e.g. \(earliest)"
        // If the folder belongs to a group of the service: group write permission; otherwise an ACL for the service
        let step: String
        if let d = serviceUser, let st = Posix.fileStatus(earliest), d.groups.contains(st.st_gid) {
            step = no.count == 1 ? "sudo chmod g+w \(earliest)" : "sudo chmod -R g+w \(q) (folders only: sudo find \(q) -type d -exec chmod g+w {} +)"
        } else {
            step = "sudo setfacl -R -m u:\(who):rwX \(no.count == 1 ? earliest : q) (\(aclMissing)); or give the folder to group \(who) and g+w"
        }
        return (.hint, text, step)
    }

    /// The user of the service (`cinevia`) with its groups; nil if it does not exist (then the own process applies).
    static var serviceUser: (name: String, uid: uid_t, gid: gid_t, groups: [gid_t])? {
        guard let pw = getpwnam(Product.identifier) else { return nil }
        let uid = pw.pointee.pw_uid, gid = pw.pointee.pw_gid
        var n: Int32 = 64
        #if canImport(Darwin)
        var g = [Int32](repeating: 0, count: Int(n))
        _ = getgrouplist(Product.identifier, Int32(bitPattern: gid), &g, &n)
        let groups = g.prefix(Int(max(0, n))).map { gid_t(bitPattern: $0) }
        #else
        var g = [gid_t](repeating: 0, count: Int(n))
        _ = getgrouplist(Product.identifier, gid, &g, &n)
        let groups = Array(g.prefix(Int(max(0, n))))
        #endif
        return (Product.identifier, uid, gid, groups.isEmpty ? [gid] : groups)
    }

    /// Fresh Debian systems come without `setfacl` and without package lists.
    static let aclMissing = "if setfacl is missing: sudo apt update && sudo apt install -y acl"

    /// The folders in which the service may create entries. As root (diagnose with sudo) the system answers for the
    /// service user, so ACLs, folders above and read-only disks count; without `setpriv` owner, groups and permission
    /// bits have to do. Otherwise the probe of the own process.
    static func serviceMayWrite(_ folders: [String]) -> Set<String> {
        guard geteuid() == 0, let d = serviceUser else { return Set(folders.filter { Posix.writeProbe($0) == nil }) }
        return askedAsService(folders, d.uid, d.gid) ?? Set(folders.filter { bitsAllowWriting($0, uid: d.uid, groups: d.groups) })
    }

    /// One process for all folders; it prints the positions of the writable ones. nil: could not be asked.
    private static func askedAsService(_ folders: [String], _ uid: uid_t, _ gid: gid_t) -> Set<String>? {
        guard let setpriv = ["/usr/bin/setpriv", "/bin/setpriv"].first(where: { Posix.info($0) != nil }) else { return nil }
        let script = #"i=0; for f; do [ -w "$f" ] && [ -x "$f" ] && echo $i; i=$((i+1)); done; echo done"#
        guard let r = try? Updater.run(setpriv, ["--reuid", "\(uid)", "--regid", "\(gid)", "--init-groups", "/bin/sh", "-c", script, "sh"] + folders,
                                       timeout: 20), r.status == 0 else { return nil }
        let lines = r.output.split(separator: "\n")
        guard lines.last == "done" else { return nil }
        return Set(lines.compactMap { Int($0) }.filter(folders.indices.contains).map { folders[$0] })
    }

    private static func bitsAllowWriting(_ folder: String, uid: uid_t, groups: [gid_t]) -> Bool {
        guard let st = Posix.fileStatus(folder) else { return false }
        let m = st.st_mode
        if st.st_uid == uid { return m & S_IWUSR != 0 && m & S_IXUSR != 0 }
        if groups.contains(st.st_gid) { return m & S_IWGRP != 0 && m & S_IXGRP != 0 }
        return m & S_IWOTH != 0 && m & S_IXOTH != 0
    }

    static var username: String {
        if let pw = getpwuid(geteuid()), let n = pw.pointee.pw_name { return String(cString: n) }
        return "uid \(geteuid())"
    }

    static func mb(_ b: Int64) -> String { b >= 10 << 30 ? "\(b >> 30) GB" : "\(b >> 20) MB" }

    static func space(_ path: String) -> String {
        guard let f = Posix.freeSpace(path) else { return "free space unknown" }
        return "\(mb(f)) free"
    }

    static func readInto(_ path: String) -> String? {
        Posix.text(path, atMost: 1 << 16)
    }

    static func systemText() -> String {
        var u = utsname()
        uname(&u)
        func field<T>(_ x: T) -> String { withUnsafeBytes(of: x) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        var parts: [String] = []
        if let os = readInto("/etc/os-release"),
           let z = os.split(separator: "\n").first(where: { $0.hasPrefix("PRETTY_NAME=") }) {
            parts.append(String(z.dropFirst(12)).withoutBorder("\""))
        } else {
            parts.append(field(u.sysname))
        }
        parts.append("Kernel \(field(u.release))")
        parts.append(field(u.machine))
        if let m = readInto("/proc/device-tree/model") { parts.append(m.withoutBorder("\0\n ")) }
        return parts.joined(separator: ", ")
    }

    /// MemTotal and MemAvailable (Linux).
    static func memory() -> (Int64, Int64)? {
        guard let m = readInto("/proc/meminfo") else { return nil }
        func value(_ n: String) -> Int64? {
            m.split(separator: "\n").first { $0.hasPrefix(n + ":") }
                .flatMap { $0.split(separator: " ").dropFirst().first }.flatMap { Int64($0) }.map { $0 * 1024 }
        }
        guard let g = value("MemTotal"), let f = value("MemAvailable") else { return nil }
        return (g, f)
    }

    static func ownMemory() -> Int64? {
        guard let s = readInto("/proc/self/status"),
              let z = s.split(separator: "\n").first(where: { $0.hasPrefix("VmRSS:") }),
              let kb = z.split(separator: " ").dropFirst().first.flatMap({ Int64($0) }) else { return nil }
        return kb * 1024
    }

    static let videoSuffixes: Set<String> = ["mkv", "mp4", "m4v", "mov", "m2ts", "mts", "ts", "iso", "img", "avi", "vob", "ifo", "bdmv"]

    /// Video files in the top three levels (fast, without reading the whole tree).
    static func countVideos(_ folder: String, atMost: Int, depth: Int = 3) -> Int {
        var n = 0
        func run(_ o: String, _ t: Int) {
            guard n < atMost, let d = opendir(o) else { return }
            defer { closedir(d) }
            while n < atMost, let e = readdir(d) {
                let name = withUnsafePointer(to: e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) } }
                if name.hasPrefix(".") { continue }
                let path = o + "/" + name
                if let i = Posix.info(path) {
                    if i.isDirectory { if t > 1 { run(path, t - 1) } }
                    else if let p = name.lastIndex(of: "."), videoSuffixes.contains(name[name.index(after: p)...].lowercased()) { n += 1 }
                }
            }
        }
        run(folder, depth)
        return n
    }
}

private extension String {
    func replacingAll(_ a: String, _ b: String) -> String {
        guard !a.isEmpty else { return self }
        var r = "", rest = Substring(self)
        while !rest.isEmpty {
            if rest.hasPrefix(a) { r += b; rest = rest.dropFirst(a.count) } else { r.append(rest.removeFirst()) }
        }
        return r
    }
}
