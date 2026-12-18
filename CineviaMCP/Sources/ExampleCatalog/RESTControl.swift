import CineviaMCP
import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Stages B and C of the REST layer: devices, commands, state, event stream with replay,
/// identity with ETag, review list, token revocation.
extension ExampleRest {
    /// Keep-alive in the event stream (openapi.yaml /events: every 20 s).
    static let liveness = 20
    static let eventHeader: [(String, String)] = [("Content-Type", "text/event-stream"), ("Cache-Control", "no-store")]

    /// ToolError from the catalog as Problem Details; without a code, 400.
    static func response(_ f: Error) -> HTTPResponse {
        guard let w = f as? ToolError else { return problem(500, .internalValue, "\(f)") }
        let status = w.data?["status"]?.whole ?? 400
        let code = w.data?["code"]?.text.map { ErrorCode(rawValue: $0) } ?? .invalidRequest
        var values: [String: JSONValue]?
        if case let .object(o)? = w.data?["detail_values"] { values = o }
        return problem(status, code, w.message, current: w.data?["current"], detailCode: w.data?["detail_code"]?.text, detailValues: values)
    }

    // MARK: Tokens

    func revoke(_ tokenId: String, _ z: AccessGrant) async -> HTTPResponse {
        guard let (value, target) = tokens.first(where: { $0.value.tokenId == tokenId }) else {
            return Self.problem(404, .notFound, Message("token_unknown", ["token_id": .text(tokenId)]))
        }
        guard target.tokenId == z.tokenId || z.permissions.contains(.manage) else {
            return Self.problem(403, .permissionMissing, "Revoking other tokens requires the 'manage' permission.")
        }
        tokens[value] = nil
        proto("Token \(tokenId) (\(target.name)) revoked")
        if let g = target.deviceId, !tokens.values.contains(where: { $0.deviceId == g }) {
            await catalog.unpaired(device: g)
            proto("Device \(g) without token: unpaired")
        }
        return HTTPResponse(status: 204, header: [], content: .data(Data()))
    }

    // MARK: Devices

    func device(_ id: String, _ a: HTTPRequest, _ z: AccessGrant) async -> HTTPResponse {
        if a.method == "GET" {
            guard var g = await catalog.device(id) else { return Self.problem(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
            g.profileId = profileInventory.active(id).id
            return Self.json(200, g)
        }
        guard z.deviceId == id || z.permissions.contains(.manage) else {
            return Self.problem(403, .permissionMissing, Message("only_device_or_manage"))
        }
        if a.method == "DELETE" {
            guard await catalog.removeItem(device: id) else { return Self.problem(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
            let method = tokens.filter { $0.value.deviceId == id }
            for (value, _) in method { tokens[value] = nil }
            proto("Device \(id) unpaired, \(method.count) tokens revoked")
            return HTTPResponse(status: 204, header: [], content: .data(Data()))
        }
        guard var change = Self.readInto(DeviceChange.self, a), change.name != nil || change.capabilities != nil || change.profileId != nil else {
            return Self.problem(400, .invalidRequest, "Body is not a DeviceChange (name, capabilities or profile_id)")
        }
        if let target = change.profileId {
            guard z.permissions.contains(.control) else { return Self.problem(403, .permissionMissing, "Choosing a profile requires the 'control' permission.") }
            guard await catalog.device(id) != nil else { return Self.problem(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
            if let f = profileChoose(target, pin: change.pin, forValue: id) { return f }
            change.profileId = nil
            change.pin = nil
        }
        do {
            var g: Device
            if change.name != nil || change.capabilities != nil { g = try await catalog.change(device: id, change) } else {
                guard let x = await catalog.device(id) else { return Self.problem(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
                g = x
            }
            g.profileId = profileInventory.active(id).id
            return Self.json(200, g)
        } catch { return Self.response(error) }
    }

    func start(_ id: String, _ a: HTTPRequest) async -> HTTPResponse {
        guard let start = Self.readInto(PlaybackStart.self, a) else { return Self.problem(400, .invalidRequest, "title_id missing") }
        guard await catalog.device(id) != nil else { return Self.problem(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
        guard await catalog.title(start.titleId) != nil else { return Self.problem(404, .notFound, Message("title_unknown", ["title_id": .text(start.titleId)])) }
        if let d = start.fileId, await catalog.file(d) == nil { return Self.problem(404, .notFound, Message("file_unknown", ["file_id": .text(d)])) }
        guard case .object(var command)? = try? JSONValue.off(start) else { return Self.problem(500, .internalValue, "PlaybackStart not encodable") }
        command["command"] = .text("start")
        do { return Self.json(202, try await catalog.sendCommand(on: id, .object(command))) } catch { return Self.response(error) }
    }

    func command(_ id: String, _ a: HTTPRequest) async -> HTTPResponse {
        guard let b = Self.readInto(ControlCommand.self, a) else { return Self.problem(400, .invalidRequest, "Field command missing") }
        guard b.command.isKnown else {
            return Self.problem(400, .invalidRequest, "Command \(b.command.rawValue) unknown (\(DeviceCommand.known.map(\.rawValue).joined(separator: ", ")))")
        }
        if b.command == .jump, b.position == nil { return Self.problem(400, .invalidRequest, "jump requires position") }
        if b.command == .relative, b.seconds == nil { return Self.problem(400, .invalidRequest, "relative requires seconds") }
        if b.command == .volume, !(0...1).contains(b.value ?? -1) { return Self.problem(400, .invalidRequest, "volume requires value 0 to 1") }
        guard await catalog.device(id) != nil else { return Self.problem(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
        do { return Self.json(202, try await catalog.sendCommand(on: id, try JSONValue.off(b))) } catch { return Self.response(error) }
    }

    func state(_ id: String, _ a: HTTPRequest, _ z: AccessGrant) async -> HTTPResponse {
        guard z.deviceId == id else {
            return Self.problem(403, .permissionMissing, Message("only_device_self"))
        }
        guard let state = Self.readInto(PlaybackState.self, a) else { return Self.problem(400, .invalidRequest, "Body is not a PlaybackState") }
        do {
            try await catalog.reportState(id, state)
            return HTTPResponse(status: 204, header: [], content: .data(Data()))
        } catch { return Self.response(error) }
    }

    // MARK: Maintenance

    /// `GET`/`PUT /title/{id}/check_reports`.
    func checkReports(_ id: String, _ a: HTTPRequest, _ query: [String: [String]]) async -> HTTPResponse {
        do {
            if a.method == "GET" {
                let list = try await catalog.checkReports(id, model: query["model"]?.first, fileId: query["file_id"]?.first)
                return Self.json(200, Listing(list))
            }
            guard await catalog.title(id) != nil else { return Self.problem(404, .notFound, Message("title_unknown", ["title_id": .text(id)])) }
            guard let b = Self.readInto(CheckReport.self, a) else {
                return Self.problem(400, .invalidRequest, "Body is not a CheckReport (file_id, checked_at, device, software, levels, result, deviations, menus).")
            }
            let (report, new) = try await catalog.reportCheckReport(id, b)
            return Self.json(new ? 201 : 200, report, header: new ? [("Location", "/api/v2/titles/\(id)/check-reports")] : [])
        } catch { return Self.response(error) }
    }

    func identity(_ id: String, _ a: HTTPRequest, _ z: AccessGrant) async -> HTTPResponse {
        do {
            if a.method == "GET" {
                let (i, etag) = try await catalog.identity(id)
                return Self.json(200, i, header: [("ETag", etag)])
            }
            guard await catalog.title(id) != nil else { return Self.problem(404, .notFound, Message("title_unknown", ["title_id": .text(id)])) }
            guard let change = Self.readInto(IdentityChange.self, a) else {
                return Self.problem(400, .invalidRequest, "Body is not an IdentityChange")
            }
            let (i, etag) = try await catalog.changeIdentity(id, change, ifEqual: (a.header["if-match"]?.trimmedEmpty).map(Self.withoutBookmarked), from: z.name)
            return Self.json(200, i, header: [("ETag", etag)])
        } catch { return Self.response(error) }
    }

    func reviewList(_ q: [String: [String]]) async -> HTTPResponse {
        let limit = q["limit"]?.first.flatMap(Int.init) ?? 50
        guard (1...500).contains(limit) else { return Self.invalidField("limit", Message("range_between", ["from": .whole(1), "to": .whole(500)])) }
        let only = (q["title"] ?? []).flatMap { $0.split(separator: ",").map(String.init) }
        var start = 0
        if let after = q["after"]?.first {
            guard after.hasPrefix("o"), let n = Int(after.dropFirst()), n >= 0 else { return Self.invalidField("after", Message("cursor")) }
            start = n
        }
        let status = q["status"].map { $0.flatMap { $0.split(separator: ",") }.map { MatchStatus(rawValue: String($0)) } }
        let all = await catalog.open(.init(status: status, limit: 10_000))
        let items = only.isEmpty ? all.items : all.items.filter { only.contains($0.title.id) }
        let next = start + limit < items.count ? "o\(start + limit)" : nil
        let same = await catalog.duplicates(title: only)
        return Self.json(200, ReviewList(items: Array(items.dropFirst(start).prefix(limit)), next: next,
                                         total: only.isEmpty ? all.total : items.count, perStatus: all.perStatus,
                                         duplicates: start == 0 ? same : nil))
    }

    // MARK: Events

    /// Does an event match the `types` filter (exactly or as a prefix like `scan.`)?
    static func matches(_ type: EventType, _ types: [String]) -> Bool {
        if type == .streamGap || types.isEmpty { return true }
        return types.contains { t in type.rawValue == t || type.rawValue.hasPrefix(t.hasSuffix(".") ? t : t + ".") }
    }

    static func sse(_ e: Event) -> Data {
        let json = (try? JSONValue.off(e).data()) ?? Data("{}".utf8)
        return Data("id: \(e.id)\nevent: \(e.type.rawValue)\ndata: ".utf8) + json + Data("\n\n".utf8)
    }

    /// `GET /events`: replay from `Last-Event-ID` or `stream.gap`, filter `types`,
    /// `device.command` only to the target device; a device token counts as connected while the stream is open.
    func events(_ a: HTTPRequest, _ z: AccessGrant?, _ q: [String: [String]]) -> HTTPResponse {
        let types = (q["types"] ?? []).flatMap { $0.split(separator: ",").map { String($0).trimmedEmpty } }.filter { !$0.isEmpty }
        let last = a.header["last-event-id"]?.trimmedEmpty
        let device = z?.deviceId
        let catalog = self.catalog
        return HTTPResponse(status: 200, header: Self.eventHeader, content: .stream { writer in
            // nil: tick (every second) for keep-alives and to notice a closed connection
            // Position before subscribing: the stream delivers whatever comes after, nothing is lost
            var highest = Int(await catalog.lastEventID) ?? 0
            let (stream, away) = AsyncStream<Event?>.makeStream()
            let number = await catalog.subscribe { away.yield($0) }
            let tick = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    away.yield(nil)
                }
            }
            func show(_ e: Event) -> Bool {
                if e.type == .deviceCommand, e.data["device_id"]?.text != device { return true }
                guard Self.matches(e.type, types) else { return true }
                return writer.writeFile(Self.sse(e))
            }
            var open = writer.writeFile(Data("retry: 3000\n: alive\n\n".utf8))
            if open, let last, !last.isEmpty {
                if let missed = await catalog.events(after: last) {
                    for e in missed where open { open = show(e) }
                    highest = max(highest, missed.last.flatMap { Int($0.id) } ?? 0)
                } else {
                    let l = Event(id: String(highest), type: .streamGap, time: now(),
                                     data: ["last_id": .text(last), "reason": .text("too old or unknown, please reload")])
                    open = writer.writeFile(Self.sse(l))
                }
            }
            if open, let device { await catalog.connectTo(device) }
            var still = 0
            if open {
                for await x in stream {
                    if let e = x {
                        // already replayed
                        if let n = Int(e.id), n <= highest { continue }
                        guard show(e) else { break }
                    } else {
                        if writer.peerGone { break }
                        still += 1
                        if still >= Self.liveness {
                            still = 0
                            guard writer.writeFile(Data(": alive\n\n".utf8)) else { break }
                        }
                    }
                }
            }
            tick.cancel()
            away.finish()
            await catalog.unsubscribe(number)
            if open, let device { await catalog.split(device) }
        })
    }
}
