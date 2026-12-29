import CineviaMCP
import CineviaProtocol
import NIOCore
import NIOHTTP1

/// Devices and control (`/devices…`, tag `playback` of the description).
///
/// A device is created on pairing. It counts as `connected` as long as it keeps `/events` open with its
/// device token; commands go out as `device.command` only to these streams. If none is
/// open, `playback` and `commands` answer immediately with `409 device_unreachable`.
extension RequestHandler {
    func deviceNumber(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Int64? {
        guard let n = AccessGrant.number(id, prefix: "ger-") else {
            failure(context, k, .notFound, "not_found", Message("device_unknown", ["device_id": .text(id)]))
            return nil
        }
        return n
    }

    /// Protocol form with connection and last state.
    func device(_ g: AccessGrant.Device) -> Device {
        Self.device(g, catalog: services.catalog, events: services.events, control: services.control)
    }

    /// Also for MCP (`list_devices`, `cinevia://devices`).
    static func device(_ g: AccessGrant.Device, catalog: Catalog, events: Events, control: Control) -> Device {
        let f = g.capabilities.flatMap { try? JSON.decode(Capabilities.self, Array($0.utf8)) }
        return Device(id: g.id, name: g.name, kind: DeviceKind(rawValue: g.kind), platform: g.platform,
                      status: g.paired ? .paired : .unpaired, connected: events.connected(g.number), lastConnected: g.lastConnected.map(TimeFormat.iso),
                      controllable: g.paired, capabilities: f, state: control.state(g.number),
                      profileId: (try? catalog.effectiveProfile(g.profile))?.id,
                      mayInvite: g.mayInvite ? true : nil, awayAllowed: g.awayAllowed ? true : nil, guest: g.guest ? true : nil)
    }

    func devicesList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let access = services.access
        inPool(context, k, { try access.devices() }) { list in
            self.json(context, k, .ok, JSON.encode(Listing(list.map(self.device))))
        }
    }

    func deviceRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = deviceNumber(context, k, id) else { return }
        let access = services.access
        inPool(context, k, { try access.device(number: n) }) { g in
            guard let g else { return self.failure(context, k, .notFound, "not_found", Message("device_unknown", ["device_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(self.device(g)))
        }
    }

    /// Own device or permission `manage`; otherwise the response (403) has been written.
    private func ownOrManage(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ n: Int64, _ t: AccessGrant.Token) -> Bool {
        guard t.device == n || t.may(.manage) else {
            failure(context, k, .forbidden, "permission_missing", Message("only_device_or_manage"))
            return false
        }
        return true
    }

    func deviceChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let n = deviceNumber(context, k, id), ownOrManage(context, k, n, t) else { return }
        guard let a = readInto(DeviceChange.self, context, k, content) else { return }
        if a.mayInvite != nil || a.awayAllowed != nil {
            guard t.may(.manage) else { return failure(context, k, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text("manage")])) }
            return deviceRelease(context, k, id, n, a, t) { self.deviceChange(context, k, id, n, a, t) }
        }
        deviceChange(context, k, id, n, a, t)
    }

    /// What a device may do beyond watching at home, then the rest of the change.
    private func deviceRelease(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ n: Int64, _ a: DeviceChange, _ t: AccessGrant.Token,
                               _ next: @escaping () -> Void) {
        let access = services.access
        inPool(context, k, { try access.deviceRelease(number: n, mayInvite: a.mayInvite, awayAllowed: a.awayAllowed, now: Posix.now) }) { r in
            switch r {
            case .unknown: return self.failure(context, k, .notFound, "not_found", Message("device_unknown", ["device_id": .text(id)]))
            case .guest: return self.failure(context, k, .conflict, "invalid_request", Message("device_not_home"))
            case let .ok(revoked): self.accessEnded(revoked, except: context.channel)
            }
            let text = [a.mayInvite.map { "may invite: \($0)" }, a.awayAllowed.map { "also away: \($0)" }].compactMap { $0 }.joined(separator: ", ")
            self.services.logger.notice("Device \(id): \(text) (by \(t.id))")
            self.services.audit.writeFile("device_released", from: t.id, target: id, text)
            guard a.name == nil, a.capabilities == nil, a.profileId == nil else { return next() }
            self.deviceRead(context, k, id)
        }
    }

    private func deviceChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ n: Int64, _ a: DeviceChange, _ t: AccessGrant.Token) {
        guard a.name != nil || a.capabilities != nil || a.profileId != nil else { return invalid(context, k, "name", Message("name_or_capabilities")) }
        // Profile choice: permission `control` (like PATCH /me), PIN depends on the profile
        if let choice = a.profileId {
            guard t.may(.control) else { return failure(context, k, .forbidden, "permission_missing", Message("permission_needed", ["permission": .text("control")])) }
            return profileChange(context, k, choice, pin: a.pin, from: t, device: n) {
                guard a.name != nil || a.capabilities != nil else {
                    let access = self.services.access
                    return self.inPool(context, k, { try access.device(number: n) }) { g in
                        guard let g else { return self.failure(context, k, .notFound, "not_found", Message("device_unknown", ["device_id": .text(id)])) }
                        self.json(context, k, .ok, JSON.encode(self.device(g)))
                    }
                }
                self.deviceChangeWithoutProfile(context, k, id, n, a)
            }
        }
        deviceChangeWithoutProfile(context, k, id, n, a)
    }

    private func deviceChangeWithoutProfile(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ n: Int64, _ a: DeviceChange) {
        let name = a.name?.withoutBorder(" ")
        if let name, name.isEmpty || name.count > 64 { return invalid(context, k, "name", Message("length", ["from": .whole(1), "to": .whole(64)])) }
        let f = a.capabilities.map { String(decoding: JSON.encode($0), as: UTF8.self) }
        let access = services.access
        inPool(context, k, { try access.deviceChange(number: n, name: name, capabilities: f) }) { g in
            guard let g else { return self.failure(context, k, .notFound, "not_found", Message("device_unknown", ["device_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(self.device(g)))
        }
    }

    func deviceUnpair(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = deviceNumber(context, k, id), ownOrManage(context, k, n, t) else { return }
        let access = services.access
        inPool(context, k, { try access.deviceRemove(number: n) }) { tokens in
            guard let tokens else { return self.failure(context, k, .notFound, "not_found", Message("device_unknown", ["device_id": .text(id)])) }
            self.services.logger.notice("Device \(id) unpaired (by \(t.id)), tokens revoked: \(tokens.map { "tok-\($0)" }.joined(separator: ", "))")
            self.services.audit.writeFile("device_removed", from: t.id, target: id, "unpaired, revoked: \(tokens.map { "tok-\($0)" }.joined(separator: ", "))")
            self.services.control.forget(n)
            // Response first: if the device unpairs itself, it should still see the 204.
            self.respond(context, k, .noContent, HTTPHeaders(), body: [])
            self.services.events.closeNow(device: n)
            self.services.openChannels.closeNow(device: n, except: context.channel)
        }
    }

    func playbackStart(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8]) {
        guard let n = deviceNumber(context, k, id) else { return }
        guard let start = readInto(PlaybackStart.self, context, k, content) else { return }
        if let p = start.position, p < 0 { return invalid(context, k, "position", Message("not_negative")) }
        guard let title = AccessGrant.number(start.titleId, prefix: "tit-") else {
            return failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(start.titleId)]))
        }
        let file = start.fileId.map { AccessGrant.number($0, prefix: "dat-") ?? -1 }
        let catalog = services.catalog, access = services.access
        inPool(context, k, { () throws -> (Message?, Double?) in
            guard try access.device(number: n) != nil else { return (Message("device_unknown", ["device_id": .text(id)]), nil) }
            guard try catalog.titleRaw(title) != nil else { return (Message("title_unknown", ["title_id": .text(start.titleId)]), nil) }
            if let file {
                guard file > 0, let d = try catalog.file(file, reachable: [:]), d.titleId == start.titleId else {
                    return (Message("file_not_from_title", ["file_id": .text(start.fileId ?? ""), "title_id": .text(start.titleId)]), nil)
                }
            }
            // Profile of the target device: age rating and saved progress (without position)
            let profile = try catalog.effectiveProfile(try access.profileNumber(device: n))
            guard try catalog.sees(profile, title: title) else { return (Message("age_rating", ["profile": .text(profile.name)]), nil) }
            return (nil, start.position == nil ? try catalog.progress(title: title, profile: profile.number)?.position : nil)
        }) { (missing, saved) in
            if let missing {
                if missing.code == "age_rating" { return self.failure(context, k, .forbidden, "age_rating", missing) }
                return self.failure(context, k, .notFound, "not_found", missing)
            }
            var s = start
            if s.position == nil { s.position = saved ?? 0 }
            guard case var .object(command)? = try? JSONValue.off(s) else {
                return self.failure(context, k, .internalServerError, "internal", Message("internal_encoding", ["what": .text("PlaybackStart")]))
            }
            command["command"] = .text("start")
            self.deliver(context, k, n, .object(command))
        }
    }

    /// What is wrong with a command (field and message); nil if it can go out. Also for MCP (`control_playback`).
    static func commandProblem(_ b: ControlCommand) -> (String, Message)? {
        func needs(_ field: String) -> (String, Message) { (field, Message("needs", ["command": .text(b.command.rawValue), "field": .text(field)])) }
        guard b.command.isKnown else {
            return ("command", Message("value_unknown_known", ["value": .text(b.command.rawValue), "known": .list(DeviceCommand.known.map { .text($0.rawValue) })]))
        }
        return switch b.command {
        case .jump where (b.position ?? -1) < 0: needs("position")
        case .relative where b.seconds == nil: needs("seconds")
        case .chapters where (b.chapters ?? 0) < 1: needs("chapters")
        case .audioTrack where b.track == nil: needs("track")
        case .volume where !(0...1).contains(b.value ?? -1): needs("value")
        default: nil
        }
    }

    func commandSend(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8]) {
        guard let n = deviceNumber(context, k, id) else { return }
        guard let b = readInto(ControlCommand.self, context, k, content) else { return }
        if let (field, m) = Self.commandProblem(b) { return invalid(context, k, field, m) }
        guard let command = try? JSONValue.off(b) else { return failure(context, k, .internalServerError, "internal", Message("internal_encoding", ["what": .text("ControlCommand")])) }
        let access = services.access
        inPool(context, k, { try access.device(number: n) != nil }) { present in
            guard present else { return self.failure(context, k, .notFound, "not_found", Message("device_unknown", ["device_id": .text(id)])) }
            self.deliver(context, k, n, command)
        }
    }

    /// `device.command` to the device's streams; without an open stream, 409 immediately.
    private func deliver(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ n: Int64, _ command: JSONValue) {
        let gid = "ger-\(n)"
        guard services.events.connected(n) else {
            return failure(context, k, .conflict, "device_unreachable",
                          "Device \(gid) is not connected (no open event stream with its token).")
        }
        let bid = services.control.newCommandId()
        let time = services.events.sendMessage(.deviceCommand, ["command_id": .text(bid), "device_id": .text(gid), "command": command], onlyFor: n)
        services.logger.info("Command \(bid) to \(gid): \(command["command"]?.text ?? "?")")
        json(context, k, .accepted, JSON.encode(CommandAck(commandId: bid, deviceId: gid, deliveredAt: time)))
    }

    func stateReport(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let n = deviceNumber(context, k, id) else { return }
        guard t.device == n else {
            return failure(context, k, .forbidden, "permission_missing", Message("only_device_self"))
        }
        guard let z = readInto(PlaybackState.self, context, k, content) else { return }
        guard z.status.isKnown else { return invalid(context, k, "status", Message("value_unknown", ["value": .text(z.status.rawValue)])) }
        if let l = z.volume, !(0...1).contains(l) { return invalid(context, k, "volume", Message("range_between", ["from": .whole(0), "to": .whole(1)])) }
        services.control.report(n, z)
        services.events.sendMessage(.playbackState, ["device_id": .text(id), "state": (try? JSONValue.off(z)) ?? .null])
        respond(context, k, .noContent, HTTPHeaders(), body: [])
    }
}
