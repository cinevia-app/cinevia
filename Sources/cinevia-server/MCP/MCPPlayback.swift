import CineviaMCP
import CineviaProtocol

/// Devices and playback via MCP: `list_devices`, `start_playback`, `control_playback` and `cinevia://devices`.
/// Same way as REST (Requests+Devices.swift): the command goes as `device.command` to the event stream the paired app
/// keeps open; the app carries it out and reports its state with `PUT /devices/{id}/state`. REST answers 202 right away;
/// here the answer waits a moment for that report, because a model cannot listen to events.
extension MCPTools {
    /// How long to wait for the app's report: a start opens the file first (4K from a sleeping disk takes seconds).
    static let startWait: Duration = .seconds(12)
    static let controlWait: Duration = .seconds(3)

    private func path() throws -> (AccessGrant, Events, Control) {
        guard let access, let events, let control else { throw ToolError("This server has no device control.") }
        return (access, events, control)
    }

    /// As `profile` may see them (default: that of the caller).
    func devices(for profile: ProfileLine? = nil) async throws -> [Device] {
        let (access, events, control) = try path(), k = catalog
        let p = if let profile { profile } else { try await self.profile(MCPCaller.token) }
        return try await inPool { try access.devices().map { try RequestHandler.device($0, catalog: k, events: events, control: control, for: p) } }
    }

    /// `ger-3` or the name, ignoring case and diacritics ("living room", "Wohnzimmer").
    static func find(_ wanted: String, in all: [Device]) throws -> Device {
        if let d = all.first(where: { $0.id == wanted }) { return d }
        func form(_ s: String) -> [String] { TitleSearch.words(s).map(\.text) }
        let w = form(wanted), paired = all.filter { $0.status != .unpaired }
        let hits = w.isEmpty ? [] : paired.filter { form($0.name) == w }
        // Two devices of the same name: the one whose app is open is meant
        let open = hits.filter(\.connected)
        if hits.count == 1 { return hits[0] }
        if open.count == 1 { return open[0] }
        func names(_ l: [Device]) -> String { l.map { "\($0.name) [\($0.id)\($0.connected ? ", connected" : "")]" }.joined(separator: ", ") }
        if hits.count > 1 { throw ToolError("Several devices are called \(wanted): \(names(hits)). Use the ID.") }
        throw ToolError("There is no device \(wanted). " + (paired.isEmpty ? "No device is paired yet (tool help, topic pairing)." : "Paired: \(names(paired))."))
    }

    private static func unreachable(_ d: Device) -> ToolError {
        ToolError("\(d.name) [\(d.id)] is not connected"
            + (d.lastConnected.map { " (last connected \($0))" } ?? "")
            + ". The Cinevia app must be open on the device, in the foreground and paired with this server.")
    }

    /// Sends the command and waits for the state the app reports afterwards. `confirmed` false: nothing suitable came in time.
    private func deliver(_ command: JSONValue, to d: Device, from t: AccessGrant.Token, wait: Duration,
                         until: @Sendable (PlaybackState) -> Bool) async throws -> (id: String, state: PlaybackState, confirmed: Bool) {
        let (_, events, control) = try path(), k = catalog, own = try await profile(t)
        guard let n = AccessGrant.number(d.id, prefix: "ger-"), events.connected(n) else { throw Self.unreachable(d) }
        let id = control.newCommandId(), before = control.reports(n)
        _ = events.sendMessage(.deviceCommand, ["command_id": .text(id), "device_id": .text(d.id), "command": command], onlyFor: n)
        logger?.info("Command \(id) to \(d.id): \(command["command"]?.text ?? "?") (MCP, \(t.name))")
        let end = ContinuousClock.now + wait
        while ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            if control.reports(n) > before, let z = control.state(n), until(z) { return (id, try await inPool { try k.shown(z, for: own) }, true) }
        }
        let last = control.state(n) ?? PlaybackState(status: .empty, time: TimeFormat.iso(Posix.now))
        return (id, try await inPool { try k.shown(last, for: own) }, false)
    }

    func playbackStart(_ e: W.PlaybackStartInput, from t: AccessGrant.Token) async throws -> W.PlaybackStartOutput {
        let (access, _, _) = try path(), k = catalog
        if let p = e.position, !(p >= 0) { throw ToolError("position: not negative.") }
        if let p = e.position, !PlaybackSeconds.plausible(p) { throw ToolError("position: \(PlaybackSeconds.message.text)") }
        let title = try Self.titleNumber(e.titleId)
        // The caller's own age rating first: a child does not start a locked film on another device
        try await unlocked(title, for: try await profile(t))
        let d = try Self.find(e.device, in: try await devices())
        guard d.connected else { throw Self.unreachable(d) }
        guard let number = AccessGrant.number(d.id, prefix: "ger-") else { throw Self.unreachable(d) }
        // Profile of the target device, as with REST: age rating and saved progress
        let (name, variants, subtitles, saved) = try await inPool { () throws -> (String, [File], [String: [SubtitleTrack]], Double?) in
            guard let raw = try k.title(title, reachable: k.reachability())?.0 else { throw ToolError("Title \(e.titleId) does not exist (IDs from search_titles).") }
            let profile = try k.effectiveProfile(try access.profileNumber(device: number))
            guard try k.sees(profile, title: title) else {
                throw ToolError("Title \(e.titleId) is locked for the profile \(profile.name) of \(d.name) (age rating). Only the user can change that, on the device.")
            }
            let (f, s) = try k.variantsToNegotiate(title: title)
            let p = try k.progress(title: title, profile: profile.number)
            return (raw.identity.title, f ?? [], s, p?.position)
        }
        let chosen = e.fileId.map { id in variants.filter { $0.id == id } } ?? variants
        if let id = e.fileId, chosen.isEmpty {
            throw ToolError("\(id) is not a variant of \(name). Variants: \(variants.map(\.id).joined(separator: ", ")) (check_title).")
        }
        guard let capabilities = d.capabilities else { throw ToolError("\(d.name) has not reported yet what it can play. Open the app there once and try again.") }
        var inner: [String: DiscImageClip.Inner] = [:]
        for f in chosen where DiscImageClip.asked(f, capabilities) {
            guard let n = AccessGrant.number(f.id, prefix: "dat-"), let place = try k.place(variant: n) else { continue }
            inner[f.id] = await DiscImageClip.inner(place.fullPath, f)
        }
        // Without `access`: tickets for the media addresses do not belong in a conversation
        let found = inner
        let negotiation = Negotiate.response(titleId: e.titleId, variants: chosen, capabilities, languages: [e.audioLanguage].compactMap { $0 },
                                             hls: HLS.possible, hlsWithoutAudio: HLS.possibleWithoutAudio, inner: { found[$0.id] },
                                             subtitleFiles: { subtitles[$0.id] ?? [] })
        guard let offer = negotiation.offers.first else {
            throw ToolError("\(name) is not playable on \(d.name). " + (negotiation.suggestion?.text ?? ""), data: try? JSONValue.off(negotiation))
        }
        let start = PlaybackStart(titleId: e.titleId, fileId: e.fileId, position: e.position ?? saved ?? 0,
                                  audioLanguage: e.audioLanguage, subtitleLanguage: e.subtitleLanguage)
        guard case var .object(command) = try JSONValue.off(start) else { throw ToolError("Command could not be written.") }
        command["command"] = .text("start")
        let r = try await deliver(.object(command), to: d, from: t, wait: Self.startWait) { z in
            z.status == .failure || (z.titleId == e.titleId && (z.status == .playing || z.status == .paused))
        }
        // Not confirmed is an error: a model otherwise tells the user that the film is running
        guard r.confirmed || (r.state.titleId == e.titleId && r.state.status == .loading) else {
            throw ToolError("\(name) is NOT playing on \(d.name): the app got the command but did not start the film within \(Self.startWait.components.seconds) s "
                + "(it reports: \(r.state.status.rawValue)). It may be showing a question or an error on its screen; list_devices shows the state now.")
        }
        if r.state.status == .failure {
            throw ToolError("\(d.name) could not play \(name): \(r.state.message ?? "no reason reported").")
        }
        return W.PlaybackStartOutput(commandId: r.id, deviceId: d.id, title: name, offer: offer, state: r.state)
    }

    func playbackControl(_ e: W.PlaybackControlInput, from t: AccessGrant.Token) async throws -> W.PlaybackControlOutput {
        if let (field, m) = RequestHandler.commandProblem(e.controlCommand) { throw ToolError("\(field): \(m.text)") }
        let d = try Self.find(e.device, in: try await devices())
        guard d.connected else { throw Self.unreachable(d) }
        if let z = d.state, [.empty, .finished].contains(z.status) {
            throw ToolError("Nothing is playing on \(d.name). Use start_playback first.")
        }
        let command = e.command
        let r = try await deliver(try JSONValue.off(e.controlCommand), to: d, from: t, wait: Self.controlWait) { z in
            switch command {
            case .pause: z.status != .playing
            case .next: z.status == .playing
            case .stop: z.status == .empty || z.status == .finished
            default: true
            }
        }
        guard r.confirmed else {
            throw ToolError("\(d.name) got the command \(command.rawValue) but did not carry it out within \(Self.controlWait.components.seconds) s (it reports: \(r.state.status.rawValue)).")
        }
        return W.PlaybackControlOutput(commandId: r.id, deviceId: d.id, state: r.state)
    }

    // MARK: Jobs as a tool

    func jobsList(_ e: W.JobsListInput, profile: ProfileLine) async throws -> Listing<Job> {
        if let s = e.status?.first(where: { !$0.isKnown }) {
            throw ToolError("status: \(JobStatus.known.map(\.rawValue).joined(separator: ", ")), not \(s.rawValue).")
        }
        if let a = e.kind, !a.isKnown { throw ToolError("kind: \(JobKind.known.map(\.rawValue).joined(separator: ", ")), not \(a.rawValue).") }
        var from = 0
        if let after = e.after {
            guard after.hasPrefix("s"), let n = Int(after.dropFirst()), n >= 0 else { throw ToolError("after: use next of the previous page.") }
            from = n
        }
        let k = catalog, limit = min(max(e.limit ?? 20, 1), 100), first = from
        return try await inPool { try k.jobs(status: e.status ?? [], kind: e.kind, limit: limit, fromPoint: first, now: Posix.now, profile: profile) }
    }

    // MARK: Texts

    static func clock(_ s: Double?) -> String {
        let n = Int(saturating: max(0, s ?? 0))
        func two(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        return n >= 3600 ? "\(n / 3600):\(two(n / 60 % 60)):\(two(n % 60))" : "\(n / 60):\(two(n % 60))"
    }

    /// A device as MCP shows it: without the long capabilities, with the name of what is playing (the state only has the ID).
    struct DeviceEntry: Encodable {
        var device: Device
        var playing: String?
        private enum CodingKeys: String, CodingKey { case playing }
        func encode(to encoder: any Encoder) throws {
            try device.encode(to: encoder)
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(playing, forKey: .playing)
        }
    }

    /// The name of a title that is locked for `profile` stays out; the ID is what REST shows as well.
    func deviceEntries(for profile: ProfileLine) async throws -> [DeviceEntry] {
        let all = try await devices(for: profile), k = catalog
        return try await inPool {
            try all.map { d in
                var d = d
                d.capabilities = nil
                guard d.connected, let z = d.state, let t = z.titleId, ![.empty, .finished].contains(z.status),
                      let n = AccessGrant.number(t, prefix: "tit-"), try k.sees(profile, title: n), let e = try k.title(n, reachable: k.reachability())?.0.identity
                else { return DeviceEntry(device: d) }
                let name = e.series.map { s in "\(s.title) S\(s.season)E\(s.episode)" + (s.episodeTitle.map { " \($0)" } ?? "") }
                    ?? e.title + (e.year.map { " (\($0))" } ?? "")
                return DeviceEntry(device: d, playing: name)
            }
        }
    }

    static func text(_ e: DeviceEntry) -> String {
        let d = e.device
        var s = "\(d.name) [\(d.id), \(d.kind.rawValue)]: "
        if d.status == .unpaired { return s + "unpaired" }
        s += d.connected ? "connected" : "not connected" + (d.lastConnected.map { ", last \($0)" } ?? "")
        if d.connected, let z = d.state, let t = z.titleId, ![.empty, .finished].contains(z.status) {
            s += ", \(z.status.rawValue) \(e.playing.map { "\($0) [\(t)]" } ?? t) at \(clock(z.position))" + (z.duration.map { " of \(clock($0))" } ?? "")
        }
        return s
    }
}

/// Output of `help`.
struct HelpOutput: Encodable {
    struct Entry: Encodable { var topic: String; var title: String; var short: String }
    var topic: String?
    var language: String
    var text: String?
    var topics: [Entry]?
}

struct HelpInput: Decodable { var question: String?; var topic: String?; var language: String? }
