import CineviaProtocol
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore

/// Self-update (task 26 item 3; docs/operations.md, section "Update without manual work"): read the approval list
/// daily in the night window, report a newer version, on request load it, check size, SHA-256 and
/// Ed25519 signature, and install it. Three methods (`UpdateMethod`):
///
/// - `automatic`: system service with helper (`cinevia-update.path`, as root). The server puts the
///   archive and `job.json` into `<data>/update`; the helper checks the archive with the
///   installed binary (`cinevia-server update check`), installs it with `update.sh`
///   (swap, web client, restart, fallback) and writes `result.json`.
/// - `self`: binary writable (installation in its own folder): swap here, with `.old` as fallback,
///   probe of the new version (`--version`) before and after the swap. Under systemd the server then exits
///   with status 75 (restart through `Restart=on-failure`), otherwise `restart_needed`.
/// - `manual`: load and check, `hint` names the command.
///
/// Consideration for viewers (server session 42): if the method leads to a restart (`automatic`, `self` under
/// systemd), the run waits after loading and checking as long as a stream is running (step `wait`, at most
/// `waitAtMost`), and then ends with `stream_running` instead of interrupting a movie. With `despiteStream`
/// it does not wait. Before every restart it announces it (`restartAnnounce`, event `server.restart_announced`,
/// step `announcement`): 10 s, with a running stream 30 s. If the restart does not happen after all (the helper
/// reports an error), it calls it off (`callOff`).
final class Updater: Sendable {
    struct Environment: Sendable {
        /// Address of the approval list; empty: off.
        var channel: String
        /// `<data>/update`
        var folder: String
        var version: String = Product.version
        var platform: String = ApprovalList.platform
        var key: [[UInt8]] = ApprovalList.key
        /// The running binary (absolute).
        var program: String
        var webFolder: String?
        var helperUnit = "/etc/systemd/system/\(Product.identifier)-update.path"
        var underSystemd = ProcessInfo.processInfo.environment["INVOCATION_ID"] != nil
        /// After the swap in method `self` under systemd (default: exit with 75 after two seconds).
        var restart: @Sendable () -> Void = {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { exit(75) }
        }
        /// Trust only for the channel, from the configuration (ChannelTrust); empty: system, or confirmed by the web client.
        var channelFingerprint = ""
        var channelCA = ""
        /// Pinned fingerprints per channel address (default channel, server session 59); tests set their own.
        var channelDefaults = ChannelTrustPolicy.defaults
        var fetch: @Sendable (String, ChannelTrustPolicy?) async throws -> [UInt8] = Updater.standardFetch
        var load: @Sendable (String, Fetch.Sink, ChannelTrustPolicy?) async throws -> Void = Updater.standardLoad
        /// Hours (local time) in which the tick checks.
        var nightWindow: ClosedRange<Int> = 3...4
        /// How long a run in method `automatic` waits for `result.json`.
        var helperWait: Int64 = 45 * 60
        /// Is a stream running right now (media request in the last 20 s, `RequestLimit.streamRunning`)?
        var streamRunning: @Sendable () -> Bool = { false }
        /// How long a run waits at most for the streams to end before installing (seconds).
        var waitAtMost: Int64 = Probe.value("CINEVIA_PROBE_WAIT").flatMap(Int64.init) ?? 10 * 60
        /// Interval between checks while waiting (seconds).
        var waitTick: Double = 2
        /// Announcement before the restart in seconds, without and with a running stream.
        var announcementWithoutStream = Probe.value("CINEVIA_PROBE_ANNOUNCEMENT").flatMap(Int.init) ?? 10
        var announcementWithStream = Probe.value("CINEVIA_PROBE_ANNOUNCEMENT").flatMap(Int.init) ?? 30
        /// Announce the restart (event `server.restart_announced` to all streams) and call it off.
        var announce: @Sendable (RestartAnnouncement) -> Void = { _ in }
        var callOff: @Sendable () -> Void = {}
        var sleepFor: @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
        /// Clock for the wait period and the announcement (tests move it forward).
        var clock: @Sendable () -> Int64 = { Posix.now }
    }

    /// What persists between two starts (`snapshot.json`).
    struct Saved: Codable {
        var snapshot: Update
        var archive: ApprovalList.Archive?
        /// Version of the current or last run.
        var target: String?
        var since: Int64?
    }

    /// The helper's `result.json` (dist/update.sh `--job`).
    struct HelperResult: Codable {
        var version: String
        var ok: Bool
        var reason: String?
        var detail: String?
    }

    /// `job.json` for the helper.
    struct Job: Codable {
        var version: String
        var platform: String
        var archive: String
        var sha256: String
        var size: Int
        var signature: String
    }

    /// The channel answered, but not with 200. A separate type so that `check` can tell a 404 (no approval yet)
    /// from network and TLS errors; the text is the previous one (`detail` stays the same).
    struct ChannelStatus: Error, CustomStringConvertible, Equatable {
        var url: String
        var status: Int
        var description: String { "\(Fetch.Problem.address("\(url): HTTP \(status)"))" }
    }

    enum Rejection: Error, Equatable {
        case none, running, channelFrom
        /// Already waited in vain for the streams to end, and one is still running (without `despiteStream`).
        case streamRunning
    }

    let environment: Environment
    let method: UpdateMethod
    private let inner: NIOLockedValueBox<Saved>
    private let lastAttempt = NIOLockedValueBox<Int64>(0)
    /// A restart is announced and has not happened yet (for calling it off if the run fails after all).
    private let announced = NIOLockedValueBox(false)
    /// "no approval published yet" is already in the log since the start (`check`).
    private let stillNoApprovalReported = NIOLockedValueBox(false)
    private let report: @Sendable (Update) -> Void
    private let proto: @Sendable (String, String, String) -> Void
    private let logger: Logger

    var statusPath: String { environment.folder + "/snapshot.json" }
    var jobPath: String { environment.folder + "/job.json" }
    var resultPath: String { environment.folder + "/result.json" }

    /// `report`: after every change (event); `proto(kind, from, text)`: audit.
    init(_ u: Environment, logger: Logger, report: @escaping @Sendable (Update) -> Void = { _ in },
         proto: @escaping @Sendable (String, String, String) -> Void = { _, _, _ in }) {
        environment = u
        method = Self.detectGone(u)
        self.report = report
        self.proto = proto
        self.logger = logger
        try? FileManager.default.createDirectory(atPath: u.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var g = Saved(snapshot: Update(version: u.version, channel: u.channel.isEmpty ? nil : u.channel, method: method))
        var canceled = false
        if let b = Posix.readFile(LegacyV1.readPath(u.folder + "/snapshot.json"), atMost: 1 << 20), let old = try? JSONDecoder().decode(Saved.self, from: LegacyV1.camelData(Data(b))) {
            g.snapshot.lastChecked = old.snapshot.lastChecked
            if let v = old.snapshot.available, Version.new(v.version, asValue: u.version) {
                g.snapshot.available = v
                g.archive = old.archive
                g.snapshot.state = .available
            }
            g.target = old.target
            g.since = old.since
            switch old.snapshot.state {
            case .running where old.target == u.version, .done where old.target == u.version:
                // restarted with the target version (helper or restart after `self`)
                g.snapshot.state = .done
                if old.snapshot.state == .running || old.snapshot.restartNeeded == true {
                    proto("update_done", "server", "\(u.version) running")
                }
            case .running where old.snapshot.step == "wait" || old.snapshot.step == "announcement":
                // ended while waiting for streams or during the announcement: nothing is installed, the run is over
                canceled = true
            case .running:
                g.snapshot.state = .running
                g.snapshot.step = old.snapshot.step
            case .done where old.snapshot.restartNeeded == true:
                // installed, but the old version is still in memory
                g.snapshot.state = .done
                g.snapshot.restartNeeded = true
                g.snapshot.hint = old.snapshot.hint
            case .failed where g.snapshot.available != nil:
                g.snapshot.state = .failed
                g.snapshot.reason = old.snapshot.reason
                g.snapshot.detail = old.snapshot.detail
                g.snapshot.hint = old.snapshot.hint
            default: break
            }
        }
        inner = NIOLockedValueBox(g)
        save(g)
        if canceled { archiveDelete() }
        helperResultCheck(now: Posix.now)
    }

    var snapshot: Update { withTrust(inner.withLockedValue { $0.snapshot }) }

    /// Trust for the channel (configuration before web client before default); nil: the system's roots.
    var channelTrust: ChannelTrustPolicy? {
        ChannelTrustPolicy.forValue(channel: environment.channel, fingerprint: environment.channelFingerprint, caFile: environment.channelCA, folder: environment.folder,
                            defaults: environment.channelDefaults)
    }

    private func withTrust(_ a: Update) -> Update {
        var a = a
        a.channelTrust = environment.channel.isEmpty ? nil : (channelTrust?.snapshot ?? ChannelTrustPolicy.systemStatus)
        return a
    }

    /// For `/server` and `/health`.
    var available: String? {
        inner.withLockedValue { g in g.snapshot.state == .available || g.snapshot.state == .failed ? g.snapshot.available?.version : nil }
    }

    // MARK: Check

    /// Reads the approval list. Unchanged without a channel or during a run.
    @discardableResult
    func check(now: Int64 = Posix.now) async -> Update {
        let u = environment
        guard !u.channel.isEmpty, snapshot.state != .running else { return snapshot }
        lastAttempt.withLockedValue { $0 = now }
        let found: Result<(ApprovalList.Entry, ApprovalList.Archive)?, Error>
        let trust = channelTrust
        var message: Message?
        do {
            let data = try await u.fetch(u.channel, trust)
            found = .success(try ApprovalList.newest(data, current: u.version, platform: u.platform))
        } catch {
            found = .failure(error)
            // Certificate: what does the channel show, and what is to be done? (instead of just handshakeFailed, server session 53)
            if ChannelTrustPolicy.isTLSError(error) {
                let z = try? await ChannelTrustPolicy.readFile(u.channel, trust: trust)
                message = ChannelTrustPolicy.message(forValue: error, certificate: z, trust: trust)
            }
        }
        return withTrust(applyChange { g in
            guard g.snapshot.state != .running else { return }
            switch found {
            case let .failure(f):
                g.snapshot.reason = f is ApprovalList.Problem ? .approvalInvalid : .channelUnreachable
                g.snapshot.detail = message?.text ?? Self.withoutPaths("\(f)")
                g.snapshot.detailCode = message?.code
                g.snapshot.detailValues = message?.valuesOrNil
                // Never read a list yet and the channel answers 404: there is no approval yet. That is not a
                // malfunction and the same every night (week of 17 to 24 Nov: the only warning on the Pi), so once per
                // start as a notice, then quiet. Everything else (network, TLS, 5xx, signature) and a 404 after there
                // already was a list stays a warning. The state (`reason`, `detail`) is the same in both cases.
                if (f as? ChannelStatus)?.status == 404, g.snapshot.lastChecked == nil, g.snapshot.state == .none {
                    if !stillNoApprovalReported.withLockedValue({ let was = $0; $0 = true; return was }) {
                        logger.notice("Update: no approval published yet (approval list \(u.channel): HTTP 404); no further message until the first approval")
                    }
                    return
                }
                // without the build's source paths (run 35); with code, so that the log names the way forward
                logger.warning("Update: approval list \(u.channel): \(message.map { "\($0.code): " } ?? "")\(g.snapshot.detail ?? "")")
            case let .success(new):
                g.snapshot.lastChecked = TimeFormat.iso(now)
                let before = g.snapshot.available?.version
                g.snapshot.available = new.map { Approval(version: $0.0.version, date: $0.0.date, hint: $0.0.hint) }
                g.archive = new?.1
                if new == nil {
                    if g.snapshot.state != .done { g.snapshot.state = .none; g.snapshot.reason = nil; g.snapshot.detail = nil }
                } else if new?.0.version != before || g.snapshot.state == .none || g.snapshot.state == .done && g.snapshot.restartNeeded != true {
                    g.snapshot.state = .available
                    g.snapshot.reason = nil
                    g.snapshot.detail = nil
                    g.snapshot.hint = nil
                } else if g.snapshot.reason == .channelUnreachable || g.snapshot.reason == .approvalInvalid {
                    g.snapshot.reason = nil
                    g.snapshot.detail = nil
                }
                if let n = new, n.0.version != before { logger.notice("Update: \(n.0.version) available (running \(u.version))") }
                if g.snapshot.detail == nil { g.snapshot.detailCode = nil; g.snapshot.detailValues = nil }
            }
        })
    }

    /// Every minute: check once a day in the night window; collect the helper's result.
    func tick(now: Int64 = Posix.now, hour: Int = Updater.localHour()) async {
        helperResultCheck(now: now)
        guard !environment.channel.isEmpty, environment.nightWindow.contains(hour) else { return }
        let last = max(lastAttempt.withLockedValue { $0 }, snapshot.lastChecked.flatMap(TimeFormat.fromISO) ?? 0)
        guard now - last >= 20 * 3600 else { return }
        await check(now: now)
    }

    static func localHour(_ t: Int64 = Posix.now) -> Int {
        var z = time_t(t)
        var tm = tm()
        localtime_r(&z, &tm)
        return Int(tm.tm_hour)
    }

    // MARK: Install

    /// Starts a run; the state reports the result. `from`: for the audit (`token:...`, `mcp:...`).
    /// `despiteStream`: do not wait for running streams to end (the restart is still announced). Without it:
    /// the run waits at most `waitAtMost`; if that was already in vain and a stream is still running, the
    /// next attempt is rejected right away (`streamRunning`) instead of waiting that long again.
    func install(version: String?, from: String, despiteStream: Bool = false) throws(Rejection) -> (Update, Task<Void, Never>) {
        guard !environment.channel.isEmpty else { throw .channelFrom }
        let stream = restartFollows && !despiteStream && environment.streamRunning()
        let r: Result<(Update, ApprovalList.Archive, String), Rejection> = inner.withLockedValue { g in
            if g.snapshot.state == .running { return .failure(.running) }
            guard let v = g.snapshot.available, let a = g.archive, version == nil || version == v.version else { return .failure(.none) }
            if stream, g.snapshot.state == .failed, g.snapshot.reason == .streamRunning { return .failure(.streamRunning) }
            g.snapshot.state = .running
            g.snapshot.step = "load"
            g.snapshot.percent = 0
            g.snapshot.reason = nil
            g.snapshot.detail = nil
            g.snapshot.hint = nil
            g.snapshot.restartNeeded = nil
            g.snapshot.waitingUntil = nil
            g.snapshot.restartAt = nil
            g.target = v.version
            g.since = Posix.now
            return .success((g.snapshot, a, v.version))
        }
        let (s, archive, target) = try r.get()
        save(inner.withLockedValue { $0 })
        report(s)
        proto("update", from, "\(environment.version) -> \(target) (\(method.rawValue)\(despiteStream ? ", despite stream" : ""))")
        logger.notice("Update: installing \(target) (\(method.rawValue)\(despiteStream ? ", despite stream" : "")), requested by \(from)")
        let t = Task { await self.run(target, archive, despiteStream: despiteStream) }
        return (s, t)
    }

    /// Does this method end with a server restart? (`self` without systemd: `restart_needed`, `manual`: command.)
    var restartFollows: Bool { method == .automatic || method == .itself && environment.underSystemd }

    /// Step `wait`: as long as a stream is running, at most `waitAtMost`. false: one was still running afterwards.
    private func onStreamsWait(_ target: String) async -> Bool {
        let u = environment
        guard u.streamRunning() else { return true }
        let to = u.clock() + u.waitAtMost
        applyChange { $0.snapshot.step = "wait"; $0.snapshot.percent = nil; $0.snapshot.waitingUntil = TimeFormat.iso(to) }
        logger.notice("Update: \(target) waiting, a stream is running (at most \(u.waitAtMost / 60) min)")
        while u.streamRunning() {
            guard u.clock() < to else { return false }
            await u.sleepFor(u.waitTick)
        }
        applyChange { $0.snapshot.waitingUntil = nil }
        return true
    }

    /// Step `announcement`: event to all clients, then wait that long. Longer with a running stream.
    private func restartAnnounce(_ target: String) async {
        let u = environment
        let seconds = u.streamRunning() ? u.announcementWithStream : u.announcementWithoutStream
        guard seconds > 0 else { return }
        let scheduled_at = TimeFormat.iso(u.clock() + Int64(seconds))
        announced.withLockedValue { $0 = true }
        applyChange { $0.snapshot.step = "announcement"; $0.snapshot.percent = nil; $0.snapshot.restartAt = scheduled_at }
        u.announce(RestartAnnouncement(seconds: seconds, scheduled_at: scheduled_at, reason: "update", version: target))
        logger.notice("Update: restart announced in \(seconds) s (\(target))")
        await u.sleepFor(Double(seconds))
    }

    private func run(_ target: String, _ a: ApprovalList.Archive, despiteStream: Bool) async {
        let u = environment
        let archivePath = u.folder + "/\(Product.identifier)-\(target)-\(a.platform).tar.gz"
        // Signature first: an unsigned approval is not even loaded
        guard ApprovalList.signatureValid(a, version: target, key: u.key) else {
            return fail(.signatureWrong, "archive signature matches no key of this server")
        }
        if let freeSpace = Posix.freeSpace(u.folder), freeSpace < Int64(a.size) * 4 + (64 << 20) {
            return fail(.spaceLow, "\(freeSpace >> 20) MB free in \(u.folder), needed \((Int64(a.size) * 4 + (64 << 20)) >> 20) MB")
        }
        let sink = Fetch.Sink(path: archivePath)
        let size = a.size
        sink.atMost = size
        sink.progress = { [weak self] n in
            self?.applyChange { $0.snapshot.percent = min(99, Int(Int64(n) * 100 / Int64(max(1, size)))) }
        }
        do {
            try await u.load(a.url, sink, channelTrust)
        } catch {
            _ = sink.complete()
            Posix.delete(archivePath)
            return fail(.loadCanceled, "\(error)")
        }
        let sum = hex(sink.complete()).lowercased()
        applyChange { $0.snapshot.step = "check"; $0.snapshot.percent = 100 }
        guard sink.size == a.size, sum == a.sha256.lowercased() else {
            Posix.delete(archivePath)
            return fail(.checksumWrong, Message("checksum_wrong", ["expected": .text("\(a.sha256.lowercased()) (\(a.size) bytes)"),
                                                                               "received": .text("\(sum) (\(sink.size) bytes)")]).text)
        }
        // Viewers first: before anything that leads to a restart, wait for the streams to end
        if restartFollows, !despiteStream, !(await onStreamsWait(target)) {
            Posix.delete(archivePath)
            return fail(.streamRunning, Message("update_stream_running", ["minutes": .whole(Int(max(1, u.waitAtMost / 60)))]).text)
        }
        // Helper: it swaps and restarts as soon as the job is in place; so announce beforehand
        if method == .automatic { await restartAnnounce(target) }
        applyChange { $0.snapshot.step = "install"; $0.snapshot.percent = nil; $0.snapshot.waitingUntil = nil }
        switch method {
        case .automatic:
            let job = Job(version: target, platform: a.platform, archive: archivePath, sha256: a.sha256.lowercased(),
                                  size: a.size, signature: a.signature)
            do {
                Posix.delete(resultPath)
                try Posix.writeAtomic(jobPath, Array(try JSONEncoder().encode(job)))
                logger.notice("Update: job for the helper written, \(jobPath)")
            } catch { return fail(.installFailed, "job.json: \(error)") }
        case .itself:
            do {
                try await Self.inBackground { try SelfSwap(environment: u, target: target, platform: a.platform, archive: archivePath).run() }
            } catch let f as SelfSwap.Problem {
                Posix.delete(archivePath)
                return fail(f.reason, f.text)
            } catch {
                Posix.delete(archivePath)
                return fail(.installFailed, "\(error)")
            }
            Posix.delete(archivePath)
            if u.underSystemd {
                // already swapped (bothers nobody); the restart comes after the announcement
                await restartAnnounce(target)
                applyChange { $0.snapshot.step = "restart" }
                logger.notice("Update: \(target) installed, restart through systemd")
                u.restart()
            } else {
                applyChange { g in
                    g.snapshot.state = .done
                    g.snapshot.step = nil
                    g.snapshot.restartNeeded = true
                    g.snapshot.hint = Message("update_restart_needed", ["version": .text(target)]).text
                }
                proto("update_done", "server", "\(target) installed, restart needed")
                logger.notice("Update: \(target) installed; runs after the next restart")
            }
        default:
            let folder = "/tmp/\(Product.identifier)-\(target)-\(a.platform)"
            let command = "sudo tar -xzf \(archivePath) -C /tmp && sudo \(folder)/update.sh --from \(folder)"
            fail(.installNotPossible, "this server may not replace its program (no helper, binary not writable)",
                      hint: Message("update_manual", ["path": .text(archivePath), "command": .text(command)]).text)
        }
    }

    /// Error text for `detail` without source paths: NIO's TLS errors name the file in which they arose
    /// (" at /Users/.../.build/checkouts/swift-nio-ssl/...handshake.cc:320"); the text goes to clients, the path only
    /// to the log (server session 37).
    static func withoutPaths(_ text: String) -> String {
        text.replacing(#/ at /[^ \]\)]+/#, with: "")
    }

    private func fail(_ reason: UpdateReason, _ detail: String, hint: String? = nil) {
        let target = inner.withLockedValue { $0.target } ?? "?"
        applyChange { g in
            g.snapshot.state = .failed
            g.snapshot.step = nil
            g.snapshot.percent = nil
            g.snapshot.reason = reason
            g.snapshot.detail = detail
            g.snapshot.hint = hint
            g.snapshot.detailCode = nil
            g.snapshot.detailValues = nil
            g.snapshot.waitingUntil = nil
            g.snapshot.restartAt = nil
        }
        // announced, but the restart does not come (the helper reports an error): clients remove the notice
        if announced.withLockedValue({ let w = $0; $0 = false; return w }) { environment.callOff() }
        proto("update_failed", "server", "\(target): \(reason.rawValue): \(detail)")
        // Consideration for a viewer is not a server error
        if reason == .streamRunning { logger.notice("Update \(target) not installed: \(detail)") }
        else { logger.error("Update \(target) failed: \(reason.rawValue): \(detail)") }
    }

    /// In method `automatic`: collect the helper's `result.json`, otherwise give up after `helperWait`.
    func helperResultCheck(now: Int64) {
        let (running, target, since) = inner.withLockedValue { ($0.snapshot.state == .running, $0.target, $0.since) }
        guard running else {
            // after the restart by the helper the new version already reports `done` at startup
            if Posix.info(resultPath) != nil { Posix.delete(resultPath); archiveDelete() }
            return
        }
        if let b = Posix.readFile(resultPath, atMost: 64 << 10), let e = try? JSONDecoder().decode(HelperResult.self, from: Data(b)) {
            Posix.delete(resultPath)
            archiveDelete()
            if e.ok, e.version == environment.version {
                applyChange { g in g.snapshot.state = .done; g.snapshot.step = nil; g.snapshot.available = nil; g.archive = nil }
                proto("update_done", "server", "\(e.version) running")
            } else {
                fail(e.reason.map(UpdateReason.init(rawValue:)) ?? .installFailed,
                          e.detail ?? "helper reports an error (\(e.version))")
            }
            return
        }
        if method == .automatic || target != environment.version, let since, now - since > environment.helperWait {
            Posix.delete(jobPath)
            archiveDelete()
            fail(.installFailed, "no result after \(environment.helperWait / 60) minutes")
        }
    }

    /// Loaded archives (after the helper's run; in method `manual` they stay for the command).
    private func archiveDelete() {
        for n in Posix.items(environment.folder) where n.hasSuffix(".tar.gz") { Posix.delete(environment.folder + "/" + n) }
    }

    // MARK: State

    @discardableResult
    private func applyChange(_ f: (inout Saved) -> Void) -> Update {
        let (before, after, g) = inner.withLockedValue { g in
            let v = g.snapshot
            f(&g)
            return (v, g.snapshot, g)
        }
        if before != after {
            save(g)
            // report loading progress only in steps of ten
            if before.percent.map({ $0 / 10 }) != after.percent.map({ $0 / 10 }) || before.state != after.state
                || before.step != after.step || before.available != after.available || before.reason != after.reason
                || before.waitingUntil != after.waitingUntil {
                report(after)
            }
        }
        return after
    }

    private func save(_ g: Saved) {
        guard let b = try? JSONEncoder().encode(g) else { return }
        do { try Posix.writeAtomic(statusPath, Array(b)) } catch { logger.warning("Update: \(statusPath): \(error)") }
    }

    // MARK: Environment

    static func detectGone(_ u: Environment) -> UpdateMethod {
        if u.underSystemd, let b = Posix.readFile(u.helperUnit, atMost: 64 << 10),
           String(decoding: b, as: UTF8.self).contains(u.folder + "/job.json") {
            return .automatic
        }
        let folder = Posix.parentFolder(u.program)
        if !u.program.isEmpty, Posix.writable(u.program), Posix.writable(folder) { return .itself }
        return .manual
    }

    @Sendable static func standardFetch(_ url: String, _ trust: ChannelTrustPolicy?) async throws -> [UInt8] {
        let a = try await Fetch.fetch(url, header: [("Accept", "application/json")], atMost: ApprovalList.listAtMost, timeout: .seconds(60),
                                      trust: trust)
        guard a.status == 200 else { throw ChannelStatus(url: url, status: a.status) }
        return a.body
    }

    @Sendable static func standardLoad(_ url: String, _ sink: Fetch.Sink, _ trust: ChannelTrustPolicy?) async throws {
        let a = try await Fetch.fetch(url, atMost: ApprovalList.archiveAtMost, timeout: .minutes(30), sink: sink, trust: trust)
        guard a.status == 200 else { throw Fetch.Problem.address("\(url): HTTP \(a.status)") }
    }

    /// Blocking work (processes, files) outside the cooperative pool.
    static func inBackground<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { k in
            DispatchQueue.global().async { k.resume(with: Result { try f() }) }
        }
    }

    /// Runs a program and returns status and output (stdout and stderr); terminated after `timeout`.
    static func run(_ program: String, _ arguments: [String], timeout: Double = 60) throws -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = arguments
        let off = Pipe()
        p.standardOutput = off
        p.standardError = off
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let clock = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: clock)
        let data = off.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        clock.cancel()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
