import CineviaMCP
import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Error with a protocol code for the REST layer; MCP only sees `message` (ToolError).
func failure(_ status: Int, _ code: ErrorCode, _ message: String, current: JSONValue? = nil) -> ToolError {
    var d: [String: JSONValue] = ["status": .whole(status), "code": .text(code.rawValue)]
    if let current { d["current"] = current }
    return ToolError(message, data: .object(d))
}

/// The same with a message code as on the server (`detail_code`, `detail_values`; server session 48): clients translate
/// the same codes on the example server as on the reference server.
func failure(_ status: Int, _ code: ErrorCode, _ m: Message, current: JSONValue? = nil) -> ToolError {
    var d: [String: JSONValue] = ["status": .whole(status), "code": .text(code.rawValue), "detail_code": .text(m.code)]
    if let w = m.valuesOrNil { d["detail_values"] = .object(w) }
    if let current { d["current"] = current }
    return ToolError(m.text, data: .object(d))
}

/// `400 invalid_request` with `field_invalid` as on the server (`invalid(context, k, field, reason)`).
func invalid(_ field: String, _ reason: Message) -> ToolError {
    failure(400, .invalidRequest, Message("field_invalid", ["field": .text(field)]).withPart("message", reason))
}

// MARK: - Events

extension Catalog {
    /// How long missed events are redelivered (openapi.yaml /events: 10 minutes).
    static let eventRetention = 600.0
    static let eventAtMost = 2000

    @discardableResult
    func report(_ type: EventType, _ data: [String: JSONValue]) -> Event {
        eventNumber += 1
        let e = Event(id: String(eventNumber), type: type, time: now(), data: data)
        eventLog.append(e)
        if eventLog.count > Self.eventAtMost { eventLog.removeFirst(eventLog.count - Self.eventAtMost) }
        for a in subscribers.values { a(e) }
        return e
    }

    /// Subscribe; returns the number for unsubscribing.
    public func subscribe(_ f: @escaping @Sendable (Event) -> Void) -> Int {
        subscriberNumber += 1
        subscribers[subscriberNumber] = f
        return subscriberNumber
    }

    public func unsubscribe(_ number: Int) { subscribers[number] = nil }

    /// Events after `id`. nil: gap (too old or unknown); the client has to reload.
    public func events(after id: String) -> [Event]? {
        guard let n = Int(id) else { return nil }
        if n >= eventNumber { return [] }
        let limit = Date().addingTimeInterval(-Self.eventRetention)
        let fresh = eventLog.filter { (try? Date($0.time, strategy: .iso8601)).map { $0 >= limit } ?? true }
        guard let first = fresh.first.flatMap({ Int($0.id) }), n >= first - 1 else { return nil }
        return fresh.filter { (Int($0.id) ?? 0) > n }
    }

    public var lastEventID: String { String(eventNumber) }

    /// For tests and the check plan: trigger an event from outside.
    public func reportFromOutside(_ type: EventType, _ data: [String: JSONValue]) -> Event { report(type, data) }
}

// MARK: - Devices

extension Catalog {
    public func device(_ id: String) -> Device? { devices.first { $0.id == id } }

    /// New device from a pairing.
    public func register(name: String, kind: DeviceKind, platform: String, capabilities: Capabilities?) -> Device {
        let g = Device(id: newID("ger"), name: name, kind: kind, platform: platform, status: .paired, connected: false, lastConnected: nil,
                       controllable: true, capabilities: capabilities, state: nil)
        devices.append(g)
        changed(["cinevia://devices"])
        return g
    }

    /// Revoke the last token of the device: it stays listed as `unpaired` (R6).
    public func unpaired(device id: String) {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[i].status = .unpaired
        devices[i].controllable = false
        changed(["cinevia://devices"])
    }

    /// Remove (`DELETE /devices/{id}`).
    public func removeItem(device id: String) -> Bool {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return false }
        devices.remove(at: i)
        connections[id] = nil
        changed(["cinevia://devices"])
        return true
    }

    /// Event connection of a device opened or closed.
    public func connectTo(_ id: String) {
        connections[id, default: 0] += 1
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return }
        let before = devices[i].connected
        devices[i].connected = true
        devices[i].lastConnected = now()
        if !before { report(.deviceConnected, ["device_id": .text(id)]) }
    }

    public func split(_ id: String) {
        guard connections[id] != nil else { return }   // unpaired in the meantime
        connections[id, default: 1] -= 1
        guard connections[id] == 0, let i = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[i].connected = false
        devices[i].lastConnected = now()
        report(.deviceDisconnected, ["device_id": .text(id)])
    }

    public func change(device id: String, _ a: DeviceChange) throws -> Device {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { throw failure(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
        if let n = a.name {
            guard !n.isEmpty, n.count <= 64 else { throw invalid("name", Message("length", ["from": .whole(1), "to": .whole(64)])) }
            devices[i].name = n
        }
        if let f = a.capabilities { devices[i].capabilities = f }
        changed(["cinevia://devices"])
        return devices[i]
    }

    /// Deliver a command over the event connection of the device (`device.command`).
    public func sendCommand(on id: String, _ command: JSONValue) throws -> CommandAck {
        guard let g = device(id) else { throw failure(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
        guard g.connected else {
            throw failure(409, .deviceUnreachable, "\(g.name) is not connected (last connected: \(g.lastConnected ?? "never")).")
        }
        let bid = newID("bef")
        let e = report(.deviceCommand, ["command_id": .text(bid), "device_id": .text(id), "command": command])
        return CommandAck(commandId: bid, deviceId: id, deliveredAt: e.time)
    }

    /// `PUT /devices/{id}/state`.
    public func reportState(_ id: String, _ z: PlaybackState) throws {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { throw failure(404, .notFound, Message("device_unknown", ["device_id": .text(id)])) }
        devices[i].state = z
        changed(["cinevia://devices"])
        report(.playbackState, ["device_id": .text(id), "state": (try? JSONValue.off(z)) ?? .null])
    }
}

// MARK: - Identity with ETag

extension Catalog {
    public func etag(_ titleID: String) -> String { "\"\(titleID)-\(versions[titleID, default: 1])\"" }

    func newVersion(_ titleID: String) {
        versions[titleID, default: 1] += 1
        report(.matchingChanged, ["title_id": .text(titleID), "status": .text(existing[titleID]?.identity.status.rawValue ?? "")])
    }

    public func identity(_ titleID: String) throws -> (Identity, String) {
        guard let t = existing[titleID] else { throw failure(404, .notFound, Message("title_unknown", ["title_id": .text(titleID)])) }
        return (t.identity, etag(titleID))
    }

    /// `PUT /titles/{id}/identity` per openapi.yaml: If-Match, lock, confirm. Like the real server
    /// (Catalog+Title `identityChange`, server session 54): check fields up front (`field_invalid` with reason),
    /// `kind` sets the kind (movie, episode, extra), `series: null` clears the series match, `status: confirmed`
    /// also confirms an open title (only the MCP tool refuses that), `412 etag_stale` and
    /// `409 title_locked*` with message code, event `match.changed` with `title_id` and `status`.
    public func changeIdentity(_ titleID: String, _ a: IdentityChange, ifEqual: String?, from: String) throws -> (Identity, String) {
        guard let t = existing[titleID] else { throw failure(404, .notFound, Message("title_unknown", ["title_id": .text(titleID)])) }
        if let w = ifEqual, w != "*", !w.split(separator: ",").contains(where: { $0.trimmedEmpty == etag(titleID) }) {
            throw failure(412, .etagStale, Message("etag_stale", ["title_id": .text(titleID), "etag": .text(etag(titleID))]),
                         current: try? JSONValue.off(t.identity))
        }
        let i = t.identity
        if i.locked && a.locked != false {
            var w: [String: JSONValue] = [:]
            if let at = i.lockedAt { w["at"] = .text(String(at.prefix(10))) }
            if let v = i.lockedBy { w["from"] = .text(v) }
            let code = w.isEmpty ? "title_locked" : w["from"] == nil ? "title_locked_at" : w["at"] == nil ? "title_locked_by" : "title_locked_at_by"
            throw failure(409, .titleLocked, Message(code, w))
        }
        func value<T>(_ x: Changeable<T>) -> T? { if case .set(let v) = x { return v }; return nil }
        func empty<T>(_ x: Changeable<T>) -> Bool { if case .delete = x { return true }; return false }
        // check fields like the server before anything changes
        let newTitle = a.title?.trimmedEmpty
        if let n = newTitle, n.isEmpty || n.count > 300 { throw invalid("title", Message("length", ["from": .whole(1), "to": .whole(300)])) }
        if let j = value(a.year), !(1870...2100).contains(j) { throw invalid("year", Message("range_between", ["from": .whole(1870), "to": .whole(2100)])) }
        if let n = value(a.tmdbId), n <= 0 { throw invalid("tmdb_id", Message("positive_number")) }
        if let q = value(a.wikidataId), !(q.count >= 2 && q.first == "Q" && q.dropFirst().allSatisfy(\.isNumber)) {
            throw invalid("wikidata_id", Message("wikidata_id"))
        }
        if let kind = a.kind, !kind.isKnown {
            throw invalid("kind", Message("one_of", ["values": .list([.text("movie"), .text("episode"), .text("extra")])]))
        }
        if let s = a.status, !s.isKnown {
            throw invalid("status", Message("one_of", ["values": .list([.text("confirmed"), .text("suggestion"), .text("open")])]))
        }
        let sets = value(a.tmdbId) != nil || value(a.wikidataId) != nil || newTitle != nil || value(a.year) != nil
            || value(a.series) != nil || value(a.originalTitle) != nil
        // null clears the field (openapi.yaml: tmdb_id, wikidata_id, original_title, year, series are nullable)
        let deletes = empty(a.tmdbId) || empty(a.wikidataId) || empty(a.originalTitle) || empty(a.year) || empty(a.series)
        if !sets && !deletes && a.kind == nil && a.status == nil && a.locked == nil && a.note == nil {
            throw failure(400, .invalidRequest, "Nothing to change")
        }
        do {
            if sets {
                _ = try setMatch(W.MatchSetInput(
                    titleId: titleID, tmdbId: value(a.tmdbId), wikidataId: value(a.wikidataId), title: newTitle,
                    originalTitle: value(a.originalTitle), year: value(a.year), series: value(a.series), unlock: true, note: a.note),
                    from: from, event: false)
            } else {
                if a.locked == false {
                    existing[titleID]?.identity.locked = false
                    existing[titleID]?.identity.lockedAt = nil
                    existing[titleID]?.identity.lockedBy = nil
                }
                if let n = a.note?.trimmedEmpty, !n.isEmpty {
                    existing[titleID]?.identity.evidence.append(Evidence(field: .note, source: .user, value: .text(String(n.prefix(2000))), matches: nil))
                }
            }
        } catch let f as ToolError where f.data == nil {
            throw failure(400, .invalidRequest, f.message)
        }
        if empty(a.tmdbId) { existing[titleID]?.identity.tmdbId = nil }
        if empty(a.wikidataId) { existing[titleID]?.identity.wikidataId = nil }
        if empty(a.originalTitle) { existing[titleID]?.identity.originalTitle = nil }
        if empty(a.year) { existing[titleID]?.identity.year = nil }
        if empty(a.series) { existing[titleID]?.identity.series = nil }
        // `kind` after the match: the explicit kind wins even over the one a TMDB ID suggests
        if let kind = a.kind { existing[titleID]?.kind = kind }
        if let s = a.status { existing[titleID]?.identity.status = s }
        if a.status == .confirmed, a.locked != false {
            existing[titleID]?.identity.locked = true
            existing[titleID]?.identity.lockedAt = now()
            existing[titleID]?.identity.lockedBy = from
        } else if a.locked == true {
            existing[titleID]?.identity.locked = true
            existing[titleID]?.identity.lockedAt = now()
            existing[titleID]?.identity.lockedBy = from
        }
        existing[titleID]?.identity.origin = .user
        changed(uris(titleID))
        newVersion(titleID)
        return (existing[titleID]!.identity, etag(titleID))
    }
}

// MARK: - Jobs and converters

extension Catalog {
    public func job(_ id: String) -> Job? { jobs.first { $0.id == id } }

    /// With `space` (1 = claimed next) for waiting jobs, as on the server; the oldest
    /// is claimed first.
    public func withSpace(_ a: Job) -> Job {
        guard a.status == .waiting else { return a }
        var r = a
        r.space = jobs.reversed().filter { $0.status == .waiting }.firstIndex { $0.id == a.id }.map { $0 + 1 }
        return r
    }

    func updateJob(_ id: String, _ f: (inout Job) -> Void) -> Job? {
        let a = update(id, f)
        if let a {
            changed(["cinevia://jobs"])
            var d: [String: JSONValue] = ["job_id": .text(a.id), "status": .text(a.status.rawValue)]
            if let fx = a.progress { d["progress"] = .number(fx) }
            report(.jobChanged, d)
        }
        return a
    }

    /// Checks for `smooth` (openapi.yaml POST /jobs).
    func checkSmooth(_ file: File, _ target: ConversionTarget?, renew: Bool) throws {
        guard let rate = target?.frameRate, rate > 0 else { throw invalid("target.frame_rate", Message("range_between", ["from": .whole(24), "to": .whole(120)])) }
        guard Self.smoothable(file) else {
            throw file.tech.video == nil ? invalid("file_id", Message("no_video"))
                : failure(400, .invalidRequest, "\(file.id) (\(file.kind), \(file.tech.video?.codec.rawValue ?? "no video")) cannot be smoothed: only MKV or MP4 with HEVC or H.264.")
        }
        guard let source = file.tech.video?.frameRate, source < rate - 0.01 else {
            throw invalid("target.frame_rate", Message("frame_rate_already", ["frame_rate": .number(file.tech.video?.frameRate ?? 0)]))
        }
        if !renew, let present = files.values.first(where: { $0.derivedFrom == file.id && $0.origin == .converter && ($0.tech.video?.frameRate ?? 0) >= rate - 0.01 }) {
            throw failure(409, .variantPresent, "\(present.id) is already smoothed to \(Self.number(present.tech.video?.frameRate ?? 0)) frames/s. Recompute with parameter.renew.",
                         current: ["file_id": .text(present.id)])
        }
    }

    func checkAudio(_ file: File, _ target: ConversionTarget?) throws {
        guard let audio = target?.audio else { throw invalid("target.audio", Message("target_codec_missing")) }
        guard audio == .eac3 || audio == .aac else { throw invalid("target.audio", Message("no_target", ["codec": .text(audio.rawValue)])) }
        for s in target?.tracks ?? [] where !file.tech.audio.contains(where: { $0.track == s }) {
            throw invalid("target.tracks", Message("track_unknown", ["track": .whole(s)]))
        }
    }

    /// `convert_video` (docs/server.md, jobs): only DVD images with MPEG-2. The real server reads
    /// the IFO; here the parameters come from the tech data (sections every 300 s, spread evenly over
    /// the size, streams in track order, gray color table).
    func videoParameter(_ d: File, _ input: [String: JSONValue]?) throws -> [String: JSONValue] {
        let t = d.tech
        guard [.iso, .img].contains(t.container), t.playlist?.name.lowercased().hasSuffix(".mpls") != true else {
            throw invalid("file_id", Message("convert_video_only_dvd"))
        }
        guard let v = t.video, v.codec == .mpeg2 else {
            throw t.video == nil ? invalid("file_id", Message("no_video")) : invalid("file_id", Message("video_already", ["codec": .text(t.video!.codec.rawValue)]))
        }
        var p = input ?? [:]
        let crf = p["crf"]?.whole ?? 18
        guard (10...30).contains(crf) else { throw invalid("parameter.crf", Message("range_between", ["from": .whole(10), "to": .whole(30)])) }
        if let n = p["only_seconds"], (n.number ?? 0) < 10 { throw invalid("parameter.only_seconds", Message("range_between", ["from": .whole(10), "to": .whole(86400)])) }
        let duration = t.duration ?? 0, size = Int(d.size ?? 0)
        let n = max(1, Int(duration / 300))
        let limits = (0...n).map { i in i == n ? size : size * i / n / 2048 * 2048 }
        p["crf"] = .whole(crf)
        p["dvd_title"] = .whole(t.playlist?.number ?? 1)
        p["duration"] = .number(duration)
        p["size"] = .whole(size)
        p["norm"] = .text(v.height == 480 ? "ntsc" : "pal")
        p["aspect_ratio"] = .text(v.width * 3 >= v.height * 5 ? "16:9" : "4:3")
        p["image"] = .text(v.movieFrameRate != nil ? "soft_pulldown" : v.interlaced == true ? "interlaced" : "progressive")
        p["frame_rate"] = .number(v.frameRate ?? 25)
        var next: [Int: Int] = [:]
        p["audio"] = .list(t.audio.map { a in
            let base = switch a.codec { case .dts: 0x88; case .pcm: 0xA0; case .mp2: 0xC0; default: 0x80 }
            defer { next[base, default: 0] += 1 }
            var o: [String: JSONValue] = ["stream": .whole(base + next[base, default: 0]), "codec": .text(a.codec.rawValue), "channels": .whole(a.channels ?? 2)]
            if let s = a.language { o["language"] = .text(s) }
            return .object(o)
        })
        p["subtitles"] = .list((t.subtitles ?? []).enumerated().map { i, u in
            var o: [String: JSONValue] = ["stream": .whole(0x20 + i), "forced": .bool(u.forced ?? false)]
            if let s = u.language { o["language"] = .text(s) }
            return .object(o)
        })
        p["color_table"] = .list((0..<16).map { i in .text(String(repeating: String(format: "%02x", i * 17), count: 3)) })
        let chapters = max(1, t.chapterCount ?? 1)
        p["chapters"] = .list((0..<chapters).map { .number((duration * Double($0) / Double(chapters)).rounded()) })
        p["sections"] = .list((0..<n).map { i in .object(["from": .whole(limits[i]), "to": .whole(limits[i + 1]), "start": .number(Double(i) * 300)]) })
        return p
    }

    /// `POST /jobs/claim`: next matching job, exclusive for `deadline` seconds.
    public func fetchJob(_ a: JobClaim, editor: String) -> Job? {
        let nowTime = Date()
        for (id, v) in assignments where v.deadline < nowTime {
            assignments[id] = nil
            _ = updateJob(id) { $0.status = .waiting; $0.editor = nil; $0.message = "Deadline expired, waiting again" }
        }
        for id in confirmTo.keys.sorted() { receiptCheck(id, nowTime) }
        let kinds = a.supports.kinds ?? JobClaim.Can.standardKinds
        let convertible: Set<JobKind> = [.conversion, .smooth, .convertAudio, .convertVideo]
        guard let x = jobs.reversed().first(where: { x in
            guard x.status == .waiting, convertible.contains(x.kind), kinds.contains(x.kind) else { return false }
            if let v = x.target?.video, let supports = a.supports.video, !supports.contains(v) { return false }
            if let au = x.target?.audio, let supports = a.supports.audio, !supports.contains(au) { return false }
            if let r = x.target?.frameRate, let max = a.supports.frameRateMax, r > max + 0.01 { return false }
            if let max = a.supports.resolutionMax, let v = x.fileId.flatMap({ files[$0]?.tech.video }), v.width > max.width || v.height > max.height { return false }
            return true
        }) else { return nil }
        let deadline = Double(a.deadline ?? 300)
        assignments[x.id] = (editor, nowTime.addingTimeInterval(deadline))
        if revoked[x.id] == editor { revoked[x.id] = nil }
        if a.confirmReceipt == true { confirmTo[x.id] = nowTime.addingTimeInterval(receiptDeadline) }
        let name = a.converter.map { [$0.name, $0.version].compactMap { $0 }.joined(separator: " ") } ?? editor
        return updateJob(x.id) {
            $0.status = .running
            $0.editor = name
            $0.startedAt = now()
            $0.message = "Assigned to \(name)"
        }
    }

    /// `PUT /jobs/{id}/progress`.
    public func reportJob(_ id: String, _ m: JobMessage, editor: String) throws -> Job {
        let a = try assigned(id, editor)
        if m.status == .done {
            let result: String
            if let path = m.resultPath {
                result = try adopt(a, path: path)
            } else if let x = m.resultFileId {
                guard results[id] == x else {
                    throw invalid("result_file_id", Message("result_is", ["result": .text(results[id] ?? "none")]))
                }
                result = x
            } else {
                throw invalid("status", Message("result_missing", ["job_id": .text(id)]))
            }
            assignments[id] = nil
            results[id] = nil
            let done = updateJob(id) {
                $0.status = .done
                $0.progress = 1
                $0.endedAt = now()
                $0.resultFileId = result
                if let t = m.message { $0.message = t }
            }!
            var d: [String: JSONValue] = ["job_id": .text(id), "kind": .text(a.kind.rawValue), "result_file_id": .text(result)]
            if let t = a.titleId { d["title_id"] = .text(t) }
            if let x = a.fileId { d["file_id"] = .text(x) }
            report(.jobDone, d)
            return done
        }
        if m.status == .failure || m.status == .canceled { assignments[id] = nil } else {
            assignments[id] = (editor, Date().addingTimeInterval(300))
        }
        return updateJob(id) {
            $0.status = m.status
            if let f = m.progress { $0.progress = f }
            if let t = m.message { $0.message = t }
            if m.status == .failure || m.status == .canceled { $0.endedAt = now() }
        }!
    }

    /// Job that is still running and assigned to `editor`; otherwise `409`. A report or a result in time
    /// confirms receipt; after that it is too late (`409 job_reassigned`).
    func assigned(_ id: String, _ editor: String) throws -> Job {
        receiptCheck(id, Date())
        guard let a = job(id) else { throw failure(404, .notFound, Message("job_unknown", ["job_id": .text(id)])) }
        if [.done, .failure, .canceled].contains(a.status) {
            throw failure(409, .jobFinished, Message("job_already_finished", ["job_id": .text(id), "status": .text(a.status.rawValue)]))
        }
        guard let v = assignments[id], v.editor == editor else {
            if revoked[id] == editor {
                throw failure(409, .jobReassigned, Message("job_reassigned", ["job_id": .text(id), "status": .text(a.status.rawValue)]))
            }
            throw failure(409, .jobNotAssigned, Message("job_not_assigned", ["job_id": .text(id), "status": .text(a.status.rawValue)]))
        }
        confirmTo[id] = nil
        return a
    }

    /// Check all due confirmations (when a job is read, so that a client sees the fallback).
    public func receiptRecheck() {
        let nowTime = Date()
        for id in confirmTo.keys.sorted() { receiptCheck(id, nowTime) }
    }

    /// Receipt not confirmed in time (server session 52): back to `waiting`, taken from the editor. The real
    /// server checks with a timer after 5 s; the example server on the next access (claim, report, result);
    /// to the client it looks the same.
    func receiptCheck(_ id: String, _ nowTime: Date) {
        guard let to = confirmTo[id], to <= nowTime else { return }
        confirmTo[id] = nil
        guard let v = assignments[id], job(id)?.status == .running, results[id] == nil else { return }
        assignments[id] = nil
        revoked[id] = v.editor
        _ = updateJob(id) {
            $0.status = .waiting; $0.editor = nil; $0.progress = 0
            $0.message = "Converter did not confirm receipt, waiting again"
        }
    }

    /// `PUT /jobs/{id}/result`: the uploaded file (here only its size) as a new variant.
    /// The server picks the location: `.umwandlungen/` next to the original. A second upload replaces   // language-check: german-data
    /// the first result; the job stays `running` until the converter reports `done`.
    public func takeResult(_ id: String, size: Int, editor: String) throws -> File {
        let a = try assigned(id, editor)
        guard size > 0 else { throw failure(400, .invalidRequest, "Result is empty.") }
        guard let o = a.fileId.flatMap({ files[$0] }), let place = o.locations.first else {
            throw invalid("file_id", Message("original_gone"))
        }
        if let old = results[id] {
            files[old] = nil
            existing[o.titleId]?.variants.removeAll { $0 == old }
        }
        let folder = place.path.split(separator: "/").dropLast().joined(separator: "/")
        let name = place.path.split(separator: "/").last.map(String.init) ?? o.id
        let stem = name.split(separator: ".").dropLast().joined(separator: ".")
        let addition = a.kind == .convertAudio ? "Audio \(Self.codecName(a.target?.audio?.rawValue ?? "eac3"))" : "\(Int((a.target?.frameRate ?? 60).rounded())) fps"
        let suffix = a.kind == .convertAudio ? "mka" : "mp4"
        let did = try adopt(a, path: (folder.isEmpty ? "" : folder + "/") + ".umwandlungen/\(stem) [\(addition)].\(suffix)")   // language-check: german-data
        results[id] = did
        assignments[id] = (editor, Date().addingTimeInterval(300))
        return files[did]!
    }

    /// Read in the result like the scanner (docs/converter.md 4.3): new file of the title.
    func adopt(_ a: Job, path: String) throws -> String {
        guard let oid = a.fileId, let o = files[oid], let place = o.locations.first else {
            throw invalid("file_id", Message("original_gone"))
        }
        guard !path.hasSuffix(".part"), !path.contains("..") else { throw invalid("result_path", Message("part_not_in_source", ["path": .text(path)])) }
        let id = "dat-\(Self.digits(counter + 1, 4))"
        counter += 1
        let file: File
        switch a.kind {
        case .convertAudio:
            let codec = a.target?.audio ?? .eac3
            let tracks = o.tech.audio.filter { a.target?.tracks?.contains($0.track) ?? true }
            let audio = tracks.enumerated().map { n, s in AudioTrack(track: n + 1, codec: codec, channels: min(s.channels ?? 6, 8), language: s.language, standard: n == 0) }
            let size = Int64((o.tech.duration ?? 0) * 96_000) * Int64(max(audio.count, 1))
            file = File(id: id, titleId: o.titleId, kind: .mka, role: .conversion, derivedFrom: o.id, origin: .converter,
                          label: "Audio \(audio.compactMap(\.language).joined(separator: "/")) \(Self.codecName(codec.rawValue))", size: size,
                          locations: [Location(id: "so-\(id.dropFirst(4))", sourceId: place.sourceId, path: path, size: size, lastSeen: now(), reachable: true)],
                          tech: Tech(duration: o.tech.duration, bitrate: 768_000, container: "mka", video: nil, audio: audio, subtitles: []))
        default:
            let rate = a.target?.frameRate ?? o.tech.video?.frameRate ?? 0
            var v = o.tech.video!
            v.frameRate = rate
            v.codec = a.target?.video ?? .hevc
            v.hdr = v.hdr.contains(.sdr) ? [.sdr] : [.hdr10]   // DV and HDR10+ are lost
            let cap = v.height >= 2160 ? 40_000_000 : v.height >= 1080 ? 16_000_000 : 8_000_000
            let bitrate = min(Int(Double(o.tech.bitrate ?? cap) * 1.6), cap)
            let copyable: Set<AudioCodec> = [.ac3, .eac3, .aac]
            let audio = o.tech.audio.filter { copyable.contains($0.codec) }.enumerated().map { n, s in
                AudioTrack(track: n + 1, codec: s.codec, channels: s.channels, language: s.language, standard: n == 0)
            }
            let size = Int64(Double(bitrate) * (o.tech.duration ?? 0) / 8)
            file = File(id: id, titleId: o.titleId, kind: .mp4, role: .conversion, derivedFrom: o.id, origin: .converter,
                          label: "\(Int(rate.rounded()))p smoothed", size: size,
                          locations: [Location(id: "so-\(id.dropFirst(4))", sourceId: place.sourceId, path: path, size: size, lastSeen: now(), reachable: true)],
                          tech: Tech(duration: o.tech.duration, bitrate: bitrate, container: "mp4", video: v, audio: audio, subtitles: []))
        }
        files[id] = file
        existing[o.titleId]?.variants.append(id)
        if let i = sources.firstIndex(where: { $0.id == place.sourceId }) { sources[i].files = (sources[i].files ?? 0) + 1 }
        changed(uris(o.titleId) + ["cinevia://files/\(id)/sidecar"])
        report(.titleChanged, ["title_id": .text(o.titleId)])
        return id
    }

    /// `DELETE /jobs/{id}`.
    public func breakFrom(_ id: String) throws -> Job {
        guard let a = job(id) else { throw failure(404, .notFound, Message("job_unknown", ["job_id": .text(id)])) }
        guard a.status == .waiting || a.status == .running else { throw failure(409, .jobFinished, Message("job_already_finished", ["job_id": .text(id), "status": .text(a.status.rawValue)])) }
        assignments[id] = nil
        results[id] = nil
        return updateJob(id) { $0.status = .canceled; $0.endedAt = now() }!
    }

    /// `POST /jobs/{id}/retry`: after `error` or `canceled`, create the job again from the same request; an
    /// identical open job is returned (`new: false`).
    public func retry(_ id: String) throws -> (Job, new: Bool) {
        guard let a = job(id) else { throw failure(404, .notFound, Message("job_unknown", ["job_id": .text(id)])) }
        guard a.status == .failure || a.status == .canceled else {
            throw failure(409, .jobNotRetryable, Message("job_not_retryable", ["job_id": .text(id), "status": .text(a.status.rawValue)]))
        }
        if let open = jobs.first(where: { ($0.status == .waiting || $0.status == .running) && $0.kind == a.kind && $0.fileId == a.fileId && $0.target == a.target && $0.parameter == a.parameter }) {
            return (open, false)
        }
        let e = W.JobCreateInput(kind: a.kind, titleId: a.titleId, fileId: a.fileId, target: a.target, parameter: a.parameter)
        return (try createJobOn(e), true)
    }
}
