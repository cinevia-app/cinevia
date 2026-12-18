import CineviaProtocol
import Foundation

public enum Outcome: String, Codable, Sendable {
    case passed, deviation, skipped
}

public enum Required: String, Codable, Sendable {
    case must = "MUST", expected = "SHOULD"
}

/// Levels from conformance.md 1: what a client of the level needs from the server.
public enum Tier: String, Codable, Sendable, Comparable, CaseIterable {
    case a = "A", b = "B", c = "C"

    public static func < (l: Tier, r: Tier) -> Bool {
        allCases.firstIndex(of: l)! < allCases.firstIndex(of: r)!
    }
}

/// A check point from protocol/conformance.md 3.4.
public struct Checkpoint: Codable, Sendable {
    public var id: String
    public var title: String
    public var required: Required
    /// Location in openapi.yaml or conformance.md.
    public var reference: String
    public var level: Tier
}

public struct Finding: Codable, Sendable {
    public var point: Checkpoint
    public var result: Outcome
    public var messages: [String]
    public var requests: [Exchange]
    public var ms: Int
}

public struct ServerSettings: Sendable {
    public var url: URL
    public var token: String?
    /// File the server writes its log to; the check reads the pairing code from it.
    public var pairingLog: String?
    /// Fixed code (test server with a fixed code).
    public var pairingCode: String?
    /// Accept self-signed certificates (`--insecure`).
    public var insecure: Bool
    public var pin: String?
    public var sseSeconds: Double
    /// File ID for the range check when the server has no titles.
    public var file: String?
    /// Only these points (IDs), regardless of the level; nil = all up to `level`.
    public var only: Set<String>?
    /// Up to which level to check. B and C need a device token from pairing,
    /// C also a token with `maintain` (S36 changes a title and restores it).
    public var level: Tier
    /// Folder with the test media and their expected values (check/test-media.sh) for S40.
    public var testMedia: String?
    /// S61 really ingests a source (`POST /sources/{id}/scan`); without it, only error cases without effect.
    public var scan: Bool
    /// S68: file for the saved snapshot; if it is missing, S68 writes it, otherwise it compares (after the restore).
    public var snapshot: String?
    /// S70: file for the snapshot taken on a server of an older version; if it is missing, S70 writes it, otherwise it
    /// compares (after starting the current server on the same data directory).
    public var oldStatus: String?
    /// S73: folder in a source in which the check may create, rename and delete its own subfolder
    /// (local only; nil = S73 skipped).
    public var move: String?
    /// S74 really installs the offered version (waiting for streams, announcement, restart): only against a
    /// throwaway server with a short deadline (scripts/approval-probe.sh), never against a real one.
    public var restartProbe = false
    /// S76 creates a `recognize_subtitles` job and cancels it again (local only, never against a real
    /// server: a converter with tesseract could claim it in that short time).
    public var detect = false
    /// S78 creates a token with `convert` and a `smooth` job, claims the job without confirming receipt,
    /// and removes both again (local only, without a running converter).
    public var assignment = false

    public init(url: URL, token: String? = nil, pairingLog: String? = nil, pairingCode: String? = nil, insecure: Bool = false,
                pin: String? = nil, sseSeconds: Double = 25, file: String? = nil, only: Set<String>? = nil, level: Tier = .a,
                testMedia: String? = nil, scan: Bool = false, snapshot: String? = nil, oldStatus: String? = nil, move: String? = nil) {
        self.url = url
        self.token = token
        self.pairingLog = pairingLog
        self.pairingCode = pairingCode
        self.insecure = insecure
        self.pin = pin
        self.sseSeconds = sseSeconds
        self.file = file
        self.only = only
        self.level = level
        self.testMedia = testMedia
        self.scan = scan
        self.snapshot = snapshot
        self.oldStatus = oldStatus
        self.move = move
    }
}

/// Point cannot be checked (a precondition is missing): `skipped` with a reason.
struct Skip: Error { var reason: String }
/// No point in checking further (e.g. unreadable response): `deviation`.
struct Cancel: Error { var reason: String }

/// State that the points build up one after another.
final class Context: @unchecked Sendable {
    var token: String?
    var tokenSource = ""
    var info: ServerDetails?
    var pairing: PairingProcess?
    var pairingResult: PairingResult?
    var title: [TitleSummary] = []
    /// Sample for S15, S17, S45, S47 (`PlanSample.swift`).
    var sample: [TitleSummary]?
    var titleFull: Title?
    var offers: [Offer] = []
    var fileId: String?
    var fileSource = ""
    var size: Int64?
    var etag: String?
    var start: Data?
    var hints: [String] = []
    /// Disc image variants from S41 (title, file), for S45.
    var discImages: [(title: String, file: File)] = []
    /// What an observer stream saw in S28 to S30 (for Last-Event-ID and filters).
    var observed: [SSEEvent] = []
    var reviewList: ReviewList?
    /// Titles for which S15 got an offer (S17 checks the rule on them).
    var offerTitle: [String] = []
    /// S42 revoked the token from pairing or removed the device.
    var pairingRevoke = false
    var pairingRemoved = false
}

/// Runs the check plan (level A, optionally B and C) against a server.
public final class Check: @unchecked Sendable {
    public let settings: ServerSettings
    public let client: Client
    let k = Context()
    var messages: [String] = []

    public init(_ e: ServerSettings) {
        settings = e
        client = Client(url: e.url, insecure: e.insecure, pin: e.pin)
        k.token = e.token
        if e.token != nil { k.tokenSource = "--token" }
    }

    // MARK: Helpers for the points

    /// Checks a condition; if false, records a deviation.
    @discardableResult
    func check(_ condition: Bool, _ message: @autoclosure () -> String) -> Bool {
        if !condition { messages.append(message()) }
        return condition
    }

    func decode<T: Decodable>(_ type: T.Type, _ a: Response, _ was: String) throws -> T {
        do {
            return try WireProtocol.decoder.decode(type, from: a.data)
        } catch {
            throw Cancel(reason: "\(was): response does not match schema \(type) (\(Self.short(error)))")
        }
    }

    static func short(_ f: Error) -> String {
        switch f as? DecodingError {
        case .keyNotFound(let k, let c)?: return "field \((c.codingPath + [k]).map(\.stringValue).joined(separator: ".")) missing"
        case .typeMismatch(_, let c)?, .valueNotFound(_, let c)?: return "field \(c.codingPath.map(\.stringValue).joined(separator: ".")): wrong type"
        case .dataCorrupted(let c)?: return c.codingPath.isEmpty ? "not JSON" : "field \(c.codingPath.map(\.stringValue).joined(separator: ".")): invalid"
        default: return "\(f)"
        }
    }

    /// Error response per RFC 9457 with the expected status and code.
    func problem(_ a: Response, _ status: Int, _ code: String, _ was: String) {
        guard check(a.status == status, "\(was): status \(a.status) instead of \(status)") else {
            if a.status == 404, status != 404 { messages.append("\(was): endpoint missing or path unknown (404)") }
            return
        }
        check(a.contentType == "application/problem+json", "\(was): Content-Type \(a.contentType) instead of application/problem+json")
        guard let f = try? WireProtocol.decoder.decode(Problem.self, from: a.data) else {
            messages.append("\(was): body is not an error per schema (type, title, status, code)")
            return
        }
        check(f.code.rawValue == code, "\(was): code \(f.code.rawValue) instead of \(code)")
        check(f.status == a.status, "\(was): status in body \(f.status), in header \(a.status)")
        check(f.code.isKnown, "\(was): code \(f.code.rawValue) is not in the list of error codes")
    }

    func json(_ a: Response, _ was: String) {
        check(a.contentType == "application/json", "\(was): Content-Type \(a.contentType) instead of application/json")
    }

    func token() throws -> String {
        guard let t = k.token else { throw Skip(reason: "no token (--token or pairing with a code)") }
        return t
    }

    static func encode<T: Encodable>(_ w: T) -> Data { (try? WireProtocol.encoder.encode(w)) ?? Data() }

    // MARK: Run

    public func runFrom(progress: (Finding) -> Void = { _ in }) async -> Report {
        let beginning = Date()
        var findings: [Finding] = []
        for (point, work) in plan {
            if let only = settings.only {
                if !only.contains(point.id) { continue }
            } else if point.level > settings.level { continue }
            messages = []
            let before = client.recorded.count
            let start = Date()
            var result = Outcome.passed
            do {
                try await work()
                if !messages.isEmpty { result = .deviation }
            } catch let u as Skip {
                result = messages.isEmpty ? .skipped : .deviation
                messages.append("skipped: \(u.reason)")
            } catch let a as Cancel {
                result = .deviation
                messages.append(a.reason)
            } catch {
                result = .deviation
                messages.append("\(error)")
            }
            let b = Finding(point: point, result: result, messages: messages,
                           requests: Array(client.recorded.dropFirst(before)), ms: Int(Date().timeIntervalSince(start) * 1000))
            findings.append(b)
            progress(b)
        }
        await cleanup()
        return Report(url: client.base.absoluteString, level: settings.level, beginning: beginning.formatted(.iso8601),
                       durationMs: Int(Date().timeIntervalSince(beginning) * 1000),
                       server: k.info, token: k.tokenSource, findings: findings, hints: k.hints)
    }

    /// Removes the device and token from this check's pairing again: first unpair
    /// (`DELETE /devices/{id}`, which also revokes the tokens), otherwise only revoke the token.
    func cleanup() async {
        guard let e = k.pairingResult, !k.pairingRemoved else { return }
        if k.pairingRevoke { return }   // S42 already added the hint
        if let a = try? await client.request("DELETE", "/devices/\(e.deviceId)", token: e.token), a.status == 204 || a.status == 200 {
            k.hints.append("Device \(e.deviceId) from this check's pairing unpaired again (token \(e.tokenId) revoked with it).")
            return
        }
        if let a = try? await client.request("DELETE", "/tokens/\(e.tokenId)", token: e.token) {
            k.hints.append(a.status == 204 || a.status == 200
                ? "Token \(e.tokenId) from this check's pairing revoked again."
                : "Token \(e.tokenId) from this check's pairing could not be revoked (status \(a.status)); please revoke it on the server.")
        }
    }

    // MARK: Plan

    static func point(_ id: String, _ title: String, _ required: Required = .must, _ reference: String, level: Tier = .a) -> Checkpoint {
        Checkpoint(id: id, title: title, required: required, reference: reference, level: level)
    }

    /// Order as in conformance.md 3.4; later points use the context of earlier ones.
    var plan: [(Checkpoint, () async throws -> Void)] {
        [
            (Self.point("S01", "Server info without a token", .must, "GET /server"), s01),
            (Self.point("S02", "HEAD on /server", .expected, "GET /server, RFC 9110 9.3.2"), s02),
            (Self.point("S03", "Key fingerprint (SPKI) matches the certificate", .must, "ServerInfo.key_fingerprint, K3"), s03),
            (Self.point("S04", "Without a token: 401 with WWW-Authenticate", .must, "Introduction, authentication, G4"), s04),
            (Self.point("S05", "Wrong token: 401", .must, "Introduction, authentication, G4"), s05),
            (Self.point("S06", "Unknown path: 404 not_found", .must, "Errors, G3"), s06),
            (Self.point("S07", "Wrong method: 405 with Allow", .must, "Introduction, RFC 9110 15.5.6"), s07),
            (Self.point("S08", "Request pairing and read its status", .must, "POST /pairing, GET /pairing/{id}, K2"), s08),
            (Self.point("S09", "Pairing with an invalid request: 400", .must, "POST /pairing"), s09),
            (Self.point("S10", "Pairing with a wrong code: 400 code_wrong", .must, "POST /pairing/{id}/confirm, T04"), s10),
            (Self.point("S11", "Pairing with the correct code: token, then 410", .must, "POST /pairing/{id}/confirm, T04"), s11),
            (Self.point("S12", "Search tolerates typos", .must, "GET /titles?search, S1, T07"), s12),
            (Self.point("S13", "Pages with limit and next", .must, "Limit/After, G5, T09"), s13),
            (Self.point("S14", "Read a title, unknown title 404", .must, "GET /titles/{id}"), s14),
            (Self.point("S15", "Negotiate: offers match the capabilities", .must, "POST /playback/negotiate, section 4"), s15),
            (Self.point("S16", "Negotiate without matching capabilities: no offers, reasons", .must, "POST /playback/negotiate (nothing_matches)"), s16),
            (Self.point("S17", "Negotiate evaluates capabilities.rules", .must, "CapabilityRule, Reason.rule, section 4"), s17),
            (Self.point("S18", "Stream: HEAD with size, ETag, Accept-Ranges", .must, "HEAD /files/{id}/stream, W4"), s18),
            (Self.point("S19", "Stream: Range bytes=0-1023 returns 206", .must, "GET /files/{id}/stream, RFC 9110 14"), s19),
            (Self.point("S20", "Stream: overlapping, open and suffix ranges", .must, "GET /files/{id}/stream"), s20),
            (Self.point("S21", "Stream: range past the end returns 416", .must, "GET /files/{id}/stream 416"), s21),
            (Self.point("S22", "Stream: If-Range with matching and different ETag", .must, "If-Range, RFC 9110 13.1.5"), s22),
            (Self.point("S23", "Stream without a token: 401", .must, "GET /files/{id}/stream"), s23),
            (Self.point("S24", "Event stream: text/event-stream with keep-alives", .must, "GET /events, B1"), s24),
            (Self.point("S38", "Language codes: output ISO 639-2/B, input in any form", .must, "Conventions: language codes, W8"), s38),
            (Self.point("S41", "Disc image: folder list, inner M2TS and title stream in negotiate", .expected, "GET /files/{id}/content, /title-stream, DiscImageFolder, Offer disc_image_content"), s41),
            (Self.point("S45", "Disc image as HLS: remux of a Blu-ray variant", .expected, "GET /files/{id}/hls/, Offer remux"), s45),
            (Self.point("S79", "Companion audio: tracks from 20001 with file_id and source track, audio file with role companion_audio (never a variant), stream, negotiate with audio_limited, overview", .expected, "AudioTrack.file_id/derived_from, File.role companion_audio, Capabilities.audio_limited, JobOverview.companion_audio"), s79),
            (Self.point("S46", "Offset per variant: set, read, limit, restore", .expected, "GET/PUT /files/{id}/offset, Offset"), s46),
            (Self.point("S47", "Metadata per title in de and en (language, Accept-Language)", .expected, "GET /titles/{id}, Metadata, TextLanguage"), s47),
            (Self.point("S48", "Filters, sorting and genres with counts", .expected, "GET /titles?genre&year_from&year_to&fsk&sort, GET /genres"), s48),
            (Self.point("S43", "Series: seasons, episodes, first and next episode", .expected, "GET /series, GET /series/{id}/episodes, Series"), s43),
            (Self.point("S49", "Watchlist per account: add, watchlisted, remove", .expected, "GET/PUT/DELETE /list/watchlist/{title_id}, GET /list/watchlist, TitleSummary.watchlisted"), s49),
            (Self.point("S50", "Permission matrix: 401 without a token, 403 without the permission", .must, "protocol/permissions.md, x-permission in openapi.yaml"), s50),
            (Self.point("S51", "Images: poster and backdrop with matching type, backdrop in landscape", .expected, "GET /titles/{id}/images/{kind}, GET /series/{id}/images/{kind}, Title.images"), s51),
            (Self.point("S52", "Profiles: read, switch with PIN, age rating, delete", .expected, "GET/POST/DELETE /profiles, PATCH /me, Profile, age_rating"), s52),
            (Self.point("S54", "Title list: continuation after, sources, conversion filter", .expected, "Parameter after, GET /sources, GET /titles?conversion, TitleSummary.conversion"), s54),
            (Self.point("S59", "Filter the title list by availability, reason for unavailable ones", .expected, "GET /titles?available, TitleSummary.available_reason"), s59),
            (Self.point("S55", "Rate limit: 429 with Retry-After, media exempt, load in /server", .expected, "Conventions (rate limit), ServerInfo.load"), s55),
            (Self.point("S60", "Health without a token, metrics only with measure", .expected, "GET /health, GET /metrics, permission measure"), s60),
            (Self.point("S62", "Bitmap subtitles (PGS, VobSub) as a timeline and PNG", .expected, "GET /files/{id}/subtitles/{track}?format=images, .../images/{number}, subtitle_images"), s62),
            (Self.point("S63", "Search tolerant and ordered: full title, prefix, typos, year, umlauts, cast", .expected, "GET /titles?search, TitleSummary.match_reason"), s63),
            (Self.point("S64", "Setup: state in /server and /health, a set-up server no longer hands out a token", .expected, "POST /setup, GET /setup/drives, GET /pairing, POST /sources"), s64),
            (Self.point("S65", "Self-update: read the state, available in /server and /health, trigger nothing", .expected, "GET /update, POST /update/install, update_available"), s65),
            (Self.point("S66", "Search with words written together; converter without a tool in overview and health", .expected, "GET /titles?search, JobOverview.converter, HealthReason converter_without_tool"), s66),
            (Self.point("S69", "Extensions keep what they announce; unknown route 404 path_unknown", .expected, "ServerInfo.extensions, version rule"), s69),
            (Self.point("S71", "Text subtitles in HLS: SUBTITLES group, WebVTT playlists with the video's boundaries, segments with X-TIMESTAMP-MAP", .expected, "GET /files/{id}/hls/master.m3u8, R4, subtitle files"), s71),
            (Self.point("S72", "Subtitle files as tracks from 10001: list, WebVTT and original, negotiate, same as s<n> in HLS", .expected, "GET /files/{id}/subtitles, GET /files/{id}/subtitles/{track}, Offer.subtitles"), s72),
            (Self.point("S74", "Update with consideration for viewers: despite_stream, stream types=server.; with --restart-probe waiting, stream_running, announcement and restart", .expected, "POST /update/install, UpdateInstall.despite_stream, RestartAnnouncement, event server.restart_announced"), s74),
            (Self.point("S75", "Backup checked: dry run of the restore equal in /server, /health and /settings, reason on error", .expected, "ServerInfo.backup_checked, Health.backup_checked, HealthReason backup_not_restorable"), s75),
            (Self.point("S77", "Ingest state in /settings: times, numbers not negative, details of the current and last run consistent, read-only", .expected, "GET /settings ingest, IngestStatus"), s77),
            (Self.point("S40", "Test media: technical data, chapters and bytes as in the expected values", .expected, "check/test-media, docs/test-bench.md level c"), s40),
            // Level B: controllable
            (Self.point("S25", "List and read devices", .must, "GET /devices, GET /devices/{id}", level: .b), s25),
            (Self.point("S26", "Device reports capabilities with PATCH", .must, "PATCH /devices/{id}, B4", level: .b), s26),
            (Self.point("S27", "Device not connected: 409 immediately", .must, "POST /devices/{id}/playback, section 4", level: .b), s27),
            (Self.point("S28", "Connected while the device token's stream is open", .must, "GET /events, B1", level: .b), s28),
            (Self.point("S29", "Commands reach only the target device", .must, "device.command, POST /devices/{id}/commands, B2, T24", level: .b), s29),
            (Self.point("S30", "Only the device itself reports its state", .must, "PUT /devices/{id}/state, B3", level: .b), s30),
            (Self.point("S31", "Replay with Last-Event-ID", .must, "GET /events, B1, T22", level: .b), s31),
            (Self.point("S32", "Unknown Last-Event-ID: stream.gap first", .must, "GET /events, B1, T23", level: .b), s32),
            (Self.point("S33", "Filter events by types", .expected, "GET /events?types", level: .b), s33),
            // Level C: maintenance
            (Self.point("S34", "Review list: open before suggestion, filters and pages", .must, "GET /review, P1", level: .c), s34),
            (Self.point("S35", "Read identity with a strong ETag", .must, "GET /titles/{id}/identity", level: .c), s35),
            (Self.point("S36", "Change identity with If-Match, stale ETag returns 412", .must, "PUT /titles/{id}/identity, P2, T27", level: .c), s36),
            (Self.point("S37", "Locked title: 409 without locked false", .must, "PUT /titles/{id}/identity, P2, T28", level: .c), s37),
            (Self.point("S39", "Read check reports, reject a contradictory report", .must, "GET/PUT /titles/{id}/check-reports", level: .c), s39),
            (Self.point("S44", "Duplicate films: groups in the review list, review the decision", .expected, "ReviewList.duplicates, POST /review/duplicates", level: .c), s44),
            (Self.point("S53", "Job convert_video: DVD parameters, queue, rejection, cancellation", .expected, "POST /jobs, GET /jobs, Job.space, JobKind convert_video", level: .c), s53),
            (Self.point("S56", "Enqueue all DVDs: preview counts, creates nothing", .expected, "POST /jobs/enqueue?probe=1, EnqueueResult", level: .c), s56),
            (Self.point("S57", "Queue overview and converter settings", .expected, "GET /jobs/overview, GET/PATCH /settings", level: .c), s57),
            (Self.point("S58", "Orphaned sidecars: the source names them, cleanup as a preview changes nothing", .expected, "GET /sources/{id} orphaned_sidecars, POST /sources/{id}/cleanup?probe=1", level: .c), s58),
            (Self.point("S61", "Source content with sidecar state; scan as a job (only with --scan)", .expected, "GET /sources/{id}/content, POST /sources/{id}/scan, Job kind scan", level: .c), s61),
            (Self.point("S67", "Findings of a source: orphaned sidecars with candidate and suggestion, read-only", .expected, "GET /sources/{id}/findings, SourceFinding", level: .c), s67),
            (Self.point("S68", "Restore from backup: state as before, pairings still valid, backup_restored (only with --snapshot)", .expected, "GET /settings backup_restored, cinevia-server restore", level: .c), s68),
            (Self.point("S70", "Data directory of an older version: state as before, setup done, tokens and pairings still valid, defaults for new settings (only with --old-snapshot)", .expected, "GET /server setup, GET /settings, version rule", level: .c), s70),
            (Self.point("S76", "Recognize subtitles: job for a bitmap track with format and tesseract_language, rejection of a text track, an unknown track and a disc image, image with rendering=ocr twice the size (larger with margin), result only from the worker (only with --detect)", .expected, "POST /jobs recognize_subtitles, GET /files/{id}/subtitles/{track}/images/{number}?rendering=ocr, PUT /jobs/{id}/result text/vtt", level: .c), s76),
            (Self.point("S78", "Assignment with receipt confirmation: without confirmation back to waiting after about 5 s, then 409 job_reassigned; confirmed or without confirm_receipt it stays running (only with --assignment)", .expected, "POST /jobs/claim confirm_receipt, PUT /jobs/{id}/progress, error code job_reassigned", level: .c), s78),
            (Self.point("S73", "Files in motion: renamed 503 file_moving with Retry-After, after ingest the same ID with progress and watchlist, deleted 404 (only with --move)", .expected, "Response SourceUnreachable, error code file_moving, file moves", level: .c), s73),
            // last: takes the token away from the device from pairing
            (Self.point("S42", "Revoke the last token: device remains unpaired, DELETE removes it", .expected, "Device.status, DELETE /tokens/{id}, DELETE /devices/{id}, R6", level: .b), s42),
        ]
    }

    // MARK: Server

    func s01() async throws {
        let a = try await client.request("GET", "/server")
        guard check(a.status == 200, "status \(a.status) instead of 200") else { throw Cancel(reason: "without /server no further statement possible") }
        json(a, "GET /server")
        let s = try decode(ServerDetails.self, a, "GET /server")
        k.info = s
        check(s.protocolVersions.contains { $0.hasPrefix("2.") }, "protocol_versions \(s.protocolVersions) without major version 2 (G1)")
        check(s.protocolVersions.contains(s.protocolVersion), "protocol_version \(s.protocolVersion) missing from protocol_versions")
        check(!s.serverId.isEmpty && !s.name.isEmpty, "name or server_id empty")
        if a.text.contains("\"items\"") { messages.append("/server contains catalog data") }
    }

    func s02() async throws {
        let g = try await client.request("GET", "/server")
        let h = try await client.request("HEAD", "/server")
        check(h.status == 200, "HEAD /server: status \(h.status) instead of 200")
        check(h.data.isEmpty, "HEAD /server with a body (\(h.data.count) bytes)")
        if let gl = g.headerLine("content-length"), let hl = h.headerLine("content-length") {
            check(gl == hl, "Content-Length for HEAD \(hl), for GET \(gl)")
        }
    }

    func s03() async throws {
        guard client.isTLS else { throw Skip(reason: "server without TLS (http); pinning cannot be checked") }
        guard let s = k.info else { throw Skip(reason: "no server info (S01)") }
        guard let value = s.keyFingerprint else {
            messages.append("key_fingerprint missing from /server")
            return
        }
        let raw = Data(base64Encoded: value)
        check(raw?.count == 32, "key_fingerprint is not Base64 of 32 bytes: \(value)")
        guard Client.seesCertificate else { throw Skip(reason: "Base64 checked; the check sees the certificate only on macOS (FoundationNetworking does not expose it)") }
        guard let watched = client.spkiFingerprint else { throw Skip(reason: "SPKI of the certificate cannot be determined (only P-256/P-384 on macOS)") }
        check(watched == value, "key_fingerprint \(value), certificate shows \(watched)")
    }

    func s04() async throws {
        let a = try await client.request("GET", "/titles?limit=1")
        let b = try await client.request("GET", "/files/dat-1/stream", atMost: 0)
        // At least one of the paths must exist; the other may be 404 if it is missing.
        let checked = [a, b].filter { $0.status != 404 }
        guard !checked.isEmpty else { throw Cancel(reason: "neither /titles nor /files/{id}/stream present (404)") }
        for x in checked {
            problem(x, 401, "not_authenticated", "without token")
            check(x.headerLine("www-authenticate")?.lowercased().hasPrefix("bearer") == true,
                   "without token: WWW-Authenticate missing or not Bearer (\(x.headerLine("www-authenticate") ?? "-"))")
        }
        if a.status == 404 { k.hints.append("GET /titles returns 404: title catalog missing (search, titles, negotiate cannot be checked).") }
    }

    func s05() async throws {
        let a = try await client.request("GET", "/files/dat-1/stream", token: "mh1_doesnotexist0000000000", atMost: 0)
        let b = try await client.request("GET", "/titles?limit=1", token: "mh1_doesnotexist0000000000")
        for x in [a, b] where x.status != 404 { problem(x, 401, "not_authenticated", "wrong token") }
    }

    func s06() async throws {
        let a = try await client.request("GET", "/returns-it-not-\(Int.random(in: 1000...9999))")
        problem(a, 404, "not_found", "unknown path")
    }

    func s07() async throws {
        let a = try await client.request("DELETE", "/server")
        problem(a, 405, "method_not_allowed", "DELETE /server")
        let allow = a.headerLine("allow") ?? ""
        check(allow.contains("GET"), "Allow missing or without GET (\(allow.isEmpty ? "-" : allow))")
    }

    // MARK: Pairing

    static let pairingRequest = PairingRequest(deviceName: "Conformance check", deviceKind: "script", platform: "check",
                                               client: Program(name: "proto-check", version: "0.1"))

    func s08() async throws {
        let a = try await client.request("POST", "/pairing", json: Self.encode(Self.pairingRequest))
        if a.status == 403 { throw Skip(reason: "pairing disabled on the server (403)") }
        guard check(a.status == 201, "POST /pairing: status \(a.status) instead of 201") else { throw Cancel(reason: a.text.prefix(200).description) }
        json(a, "POST /pairing")
        let v = try decode(PairingProcess.self, a, "POST /pairing")
        k.pairing = v
        check(v.status == .waiting, "status \(v.status.rawValue) instead of waiting")
        check(v.codeLength == nil || v.codeLength == 6, "code_length \(v.codeLength ?? 0) instead of 6")
        check((try? Date(v.validUntil, strategy: .iso8601)).map { $0 > Date() } ?? false, "valid_until \(v.validUntil) unreadable or in the past")
        if client.isTLS { check(v.keyFingerprint != nil, "key_fingerprint missing from pairing (K3)") }
        let s = try await client.request("GET", "/pairing/\(v.id)")
        check(s.status == 200, "GET /pairing/\(v.id): status \(s.status) instead of 200")
        if s.status == 200 {
            let w = try decode(PairingProcess.self, s, "GET /pairing/{id}")
            check(w.id == v.id && w.status == .waiting, "GET /pairing/{id}: \(w.id) \(w.status.rawValue) instead of \(v.id) waiting")
        }
        if let place = a.headerLine("location") { check(place.hasSuffix("/pairing/\(v.id)"), "Location \(place) does not point to the pairing request") }
    }

    func s09() async throws {
        let a = try await client.request("POST", "/pairing", json: Data("{\"device_name\": 7}".utf8))
        problem(a, 400, "invalid_request", "POST /pairing with wrong type")
    }

    /// Code from the server log (line `Pairing <id>: ... Code 123456`, also the older German form), waits at most 5 s.
    func code(for id: String) async -> String? {
        if let c = settings.pairingCode { return c }
        guard let path = settings.pairingLog else { return nil }
        for _ in 0..<50 {
            if let text = try? String(contentsOfFile: path, encoding: .utf8) {
                for line in text.split(separator: "\n").reversed() where line.contains("Pairing \(id):") || line.contains("Kopplung \(id):") { // language-check: german-data
                    if let r = line.range(of: #"Code (\d{6})"#, options: .regularExpression) {
                        return String(line[r].suffix(6))
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    func s10() async throws {
        guard let v = k.pairing else { throw Skip(reason: "no pairing request (S08)") }
        let correct = await code(for: v.id)
        let wrong = correct == "000000" ? "000001" : "000000"
        let a = try await client.request("POST", "/pairing/\(v.id)/confirm", json: Self.encode(PairingConfirmation(code: wrong)))
        problem(a, 400, "code_wrong", "wrong code")
        let unknown = try await client.request("POST", "/pairing/pair-nonexistent/confirm", json: Self.encode(PairingConfirmation(code: "123456")))
        problem(unknown, 404, "not_found", "unknown pairing request")
    }

    func s11() async throws {
        guard let v = k.pairing else { throw Skip(reason: "no pairing request (S08)") }
        guard let code = await code(for: v.id) else {
            throw Skip(reason: "code unknown (--pairing-log <server log file> or --pairing-code)")
        }
        let a = try await client.request("POST", "/pairing/\(v.id)/confirm", json: Self.encode(PairingConfirmation(code: code)))
        guard check(a.status == 200, "correct code: status \(a.status) instead of 200") else { throw Cancel(reason: a.text.prefix(200).description) }
        let e = try decode(PairingResult.self, a, "confirm")
        k.pairingResult = e
        check(!e.token.isEmpty, "token empty")
        check(e.permissions.contains(.read) && e.permissions.contains(.play), "permissions \(e.permissions.map(\.rawValue)) without read/play")
        if client.isTLS, let s = k.info?.keyFingerprint {
            check(e.keyFingerprint == s, "key_fingerprint in the result \(e.keyFingerprint ?? "-") instead of \(s)")
        }
        if k.token == nil {
            k.token = e.token
            k.tokenSource = "Pairing (\(e.tokenId))"
        }
        let s = try await client.request("GET", "/pairing/\(v.id)")
        if s.status == 200, let w = try? WireProtocol.decoder.decode(PairingProcess.self, from: s.data) {
            check(w.status == .paired, "status after confirmation \(w.status.rawValue) instead of paired")
        }
        let again = try await client.request("POST", "/pairing/\(v.id)/confirm", json: Self.encode(PairingConfirmation(code: code)))
        problem(again, 410, "pairing_expired", "second confirmation")
        // The new token must work.
        let probe = try await client.request("GET", "/server", token: e.token)
        check(probe.status == 200, "GET /server with the new token: \(probe.status)")
    }

    // MARK: Titles

    func allTitle() async throws -> [TitleSummary] {
        if !k.title.isEmpty { return k.title }
        let t = try token()
        let a = try await client.request("GET", "/titles?limit=100", token: t)
        if a.status == 404 { throw Cancel(reason: "GET /titles missing (404)") }
        guard a.status == 200 else { throw Cancel(reason: "GET /titles: status \(a.status)") }
        k.title = try decode(SearchResult.self, a, "GET /titles").items
        return k.title
    }

    public static func typoForTest(_ title: String) -> String? { typo(title) }

    /// "The Divide" -> "divde": longest word, one letter in the middle missing.
    static func typo(_ title: String) -> String? {
        guard let word = title.lowercased().split(whereSeparator: { !$0.isLetter }).max(by: { $0.count < $1.count }), word.count >= 5 else { return nil }
        var z = Array(word)
        z.remove(at: z.count / 2)
        return String(z)
    }

    func s12() async throws {
        let t = try token()
        let title = try await allTitle()
        guard let target = title.first(where: { Self.typo($0.title) != nil }), let search = Self.typo(target.title) else {
            throw Skip(reason: "no title with a word of 5 or more letters")
        }
        let q = search.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? search
        let a = try await client.request("GET", "/titles?search=\(q)", token: t)
        guard check(a.status == 200, "status \(a.status)") else { return }
        json(a, "GET /titles?search")
        let e = try decode(SearchResult.self, a, "GET /titles?search")
        check(e.items.contains { $0.id == target.id }, "\"\(search)\" does not find \"\(target.title)\" (\(target.id))")
        if let i = e.items.firstIndex(where: { $0.id == target.id }) { check(i < 3, "\"\(target.title)\" only at position \(i + 1)") }
        if a.data.count > 0, let ms = client.recorded.last?.ms, ms > 200 { k.hints.append("Search took \(ms) ms (target < 50 ms).") }
    }

    func s13() async throws {
        let t = try token()
        var ids: [String] = []
        var after: String?
        var total: Int?
        var limit = 1
        for page in 0..<Self.maxPages {
            let path = "/titles?limit=\(limit)" + (after.map { "&after=\($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0)" } ?? "")
            let a = try await client.request("GET", path, token: t)
            if a.status == 404 { throw Cancel(reason: "GET /titles missing (404)") }
            guard check(a.status == 200, "page \(page + 1): status \(a.status)") else { return }
            let e = try decode(SearchResult.self, a, "GET /titles?limit=\(limit)")
            check(e.items.count <= limit, "limit=\(limit), but \(e.items.count) entries")
            total = total ?? e.total
            ids += e.items.map(\.id)
            guard let w = e.next else { break }
            if page == Self.maxPages - 1 { messages.append("still a next page after \(Self.maxPages) pages") }
            after = w
            limit = Self.pageSize(total)
        }
        check(Set(ids).count == ids.count, "entries duplicated across pages: \(ids)")
        if let total { check(ids.count == total, "\(ids.count) entries across all pages, total says \(total)") }
        let b = try await client.request("GET", "/titles?limit=0", token: t)
        problem(b, 400, "invalid_request", "limit=0")
    }

    /// First page with `limit=1`, then large enough for about 50 pages (a large catalog
    /// would otherwise need one request per title).
    static func pageSize(_ total: Int?) -> Int { max(1, ((total ?? 1) + 49) / 50) }
    static let maxPages = 1000

    func s14() async throws {
        let t = try token()
        guard let earliest = try await allTitle().first else { throw Skip(reason: "catalog empty") }
        let a = try await client.request("GET", "/titles/\(earliest.id)", token: t)
        guard check(a.status == 200, "GET /titles/\(earliest.id): status \(a.status)") else { return }
        json(a, "GET /titles/{id}")
        let v = try decode(Title.self, a, "GET /titles/{id}")
        k.titleFull = v
        check(v.id == earliest.id, "id \(v.id) instead of \(earliest.id)")
        check(a.headerLine("etag") != nil, "ETag missing (needed for If-Match when changing)")
        let b = try await client.request("GET", "/titles/tit-nonexistent", token: t)
        problem(b, 404, "not_found", "unknown title")
    }

    // MARK: Negotiate

    /// Broad profile (roughly an Apple TV without DTS) for S15.
    static let profile = """
    {"container": ["mkv", "mp4", "m2ts", "hls"], "video": ["h264", "hevc"], "hdr": ["sdr", "hdr10", "hlg", "dv8"],
     "audio": ["aac", "ac3", "eac3", "flac", "lpcm"], "subtitles": ["srt", "webvtt", "pgs"], "max_bitrate": 100000000,
     "max_resolution": {"width": 3840, "height": 2160}}
    """

    func handle(_ titleId: String, _ capabilities: String) async throws -> (Response, NegotiateResponse?) {
        let t = try token()
        let body = Data("{\"title_id\": \"\(titleId)\", \"capabilities\": \(capabilities), \"languages\": [\"de\", \"en\"]}".utf8)
        let a = try await client.request("POST", "/playback/negotiate", json: body, token: t)
        if a.status == 404, (try? WireProtocol.decoder.decode(Problem.self, from: a.data))?.detail.map { $0.contains("Pfad") || $0.contains("path") } ?? true { // language-check: german-data
            throw Cancel(reason: "POST /playback/negotiate missing (404)")
        }
        guard check(a.status == 200, "status \(a.status) instead of 200") else { return (a, nil) }
        json(a, "negotiate")
        return (a, try decode(NegotiateResponse.self, a, "negotiate"))
    }

    /// Offers that do not match the capabilities (guarantee in conformance.md 4).
    func checkOffers(_ response: NegotiateResponse, _ f: Capabilities) {
        let audio = Set(f.audio + (f.audioPassThrough ?? []))
        for x in response.offers {
            let location = "offer \(x.rank) (\(x.fileId), \(x.kind.rawValue))"
            if let c = x.container, x.kind == .original { check(f.container.contains(c), "\(location): container \(c.rawValue) not reported") }
            if let v = x.videoCodec { check(f.video.contains(v), "\(location): video \(v.rawValue) not reported") }
            if let h = x.hdrEffective, let hdr = f.hdr { check(hdr.contains(h), "\(location): HDR \(h.rawValue) not reported") }
            for s in x.audio ?? [] { check(audio.contains(s.codec), "\(location): audio \(s.codec.rawValue) (track \(s.track)) not reported") }
            if let b = x.bitrate, let m = f.maxBitrate { check(b <= m, "\(location): bitrate \(b) above max_bitrate \(m)") }
            check(!x.url.isEmpty, "\(location): url empty")
            if x.suitability == .limited { check(!(x.limitations ?? []).isEmpty, "\(location): limited without reasons") }
        }
        let ranks = response.offers.map(\.rank)
        check(ranks == ranks.sorted(), "offers not sorted by rank: \(ranks)")
    }

    static let maxNegotiate = 100

    func s15() async throws {
        let title = try await sample()
        guard !title.isEmpty else { throw Skip(reason: "catalog empty") }
        let f = try WireProtocol.decoder.decode(Capabilities.self, from: Data(Self.profile.utf8))
        // Always the first ten titles of the sample; if none has an offer (e.g. only DVD images), continue
        // until the first offer, at most up to title 100 of the sample.
        var checked = 0
        for t in title.prefix(Self.maxNegotiate) {
            if checked >= 10, !k.offerTitle.isEmpty { break }
            checked += 1
            let (_, response) = try await handle(t.id, Self.profile)
            guard let response else { continue }
            checkOffers(response, f)
            if let first = response.offers.first(where: { $0.kind == .original }), k.fileId == nil {
                k.fileId = first.fileId
                k.fileSource = "offer for \(t.id)"
            }
            if !response.offers.isEmpty { k.offerTitle.append(t.id) }
        }
        if checked > 10, let earliest = k.offerTitle.first {
            k.hints.append("S15: no offer in the first ten titles; first offer at title \(checked) (\(earliest)).")
        }
        check(!k.offerTitle.isEmpty, "not a single offer for a broad profile (H.264/HEVC in MKV/MP4/M2TS) in \(checked) titles of the sample")
    }

    func s16() async throws {
        guard let t = try await allTitle().first else { throw Skip(reason: "catalog empty") }
        let (_, response) = try await handle(t.id, #"{"container": ["doesnotexist"], "video": ["doesnotexist"], "audio": []}"#)
        guard let response else { return }
        check(response.offers.isEmpty, "\(response.offers.count) offers although nothing matches")
        check(!response.rejected.isEmpty, "no rejected variants with reasons")
        for x in response.rejected { check(!x.reasons.isEmpty, "\(x.fileId) rejected without a reason") }
    }

    func s17() async throws {
        let title = try await sample()
        // Rule 0 without a condition: no audio except AAC. Every title with other audio must show that.
        let withRule = Self.profile.dropLast() + #", "rules": [{"when": {}, "only": {"audio": ["aac"]}, "hint": "Check rule"}]}"#
        let f = try WireProtocol.decoder.decode(Capabilities.self, from: Data(withRule.utf8))
        var ruleWatched = false
        // Titles with an offer from S15 first: the rule applies there, not for rejected variants.
        let ids = k.offerTitle + title.prefix(10).map(\.id).filter { !k.offerTitle.contains($0) }
        for id in ids.prefix(10) {
            let (_, response) = try await handle(id, String(withRule))
            guard let response else { continue }
            for x in response.offers {
                for s in x.audio ?? [] { check(s.codec == .aac, "offer \(x.fileId): audio \(s.codec.rawValue) despite the aac-only rule") }
            }
            checkOffers(response, f)
            let reasons = response.offers.flatMap { $0.limitations ?? [] } + response.rejected.flatMap(\.reasons)
            if reasons.contains(where: { $0.rule == 0 }) { ruleWatched = true }
        }
        check(ruleWatched, "no reason names rule 0, although the rule excludes audio")
    }

    // MARK: Stream

    /// File for the range check: from negotiate, `--file` or (outside the protocol) `GET /files`.
    func file() async throws -> String {
        if let d = settings.file { k.fileSource = "--file"; k.fileId = d; return d }
        if let d = k.fileId { return d }
        if let v = k.titleFull, let f = v.variants.first?.id { k.fileId = f; k.fileSource = "title \(v.id)"; return f }
        let t = try token()
        let a = try await client.request("GET", "/files", token: t)
        if a.status == 200, let w = try? JSONValue.readInto(a.data), let list = w["items"]?.list {
            let videos = list.filter { $0["media_kind"]?.text == "video" || $0["kind"]?.text == "video" }
            if let id = (videos.first ?? list.first)?["id"]?.text {
                k.fileId = id
                k.fileSource = "GET /files (outside the protocol)"
                k.hints.append("File for the range check from GET /files (outside the protocol), because there are no titles.")
                return id
            }
        }
        throw Skip(reason: "no file (no offer, no title, --file missing)")
    }

    func stream(_ id: String) -> String { "/files/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)/stream" }

    static func range(_ value: String?) -> (Int64, Int64, Int64)? {
        guard let w = value, w.hasPrefix("bytes ") else { return nil }
        let parts = w.dropFirst(6).split(separator: "/")
        guard parts.count == 2, let n = Int64(parts[1]) else { return nil }
        let fromPoint = parts[0].split(separator: "-")
        guard fromPoint.count == 2, let a = Int64(fromPoint[0]), let b = Int64(fromPoint[1]) else { return nil }
        return (a, b, n)
    }

    func s18() async throws {
        let t = try token(), id = try await file()
        let a = try await client.request("HEAD", stream(id), token: t)
        guard check(a.status == 200, "HEAD \(stream(id)): status \(a.status) instead of 200") else { throw Cancel(reason: "without HEAD no size") }
        check(a.headerLine("accept-ranges") == "bytes", "Accept-Ranges \(a.headerLine("accept-ranges") ?? "-") instead of bytes")
        let n = a.headerLine("content-length").flatMap(Int64.init)
        check((n ?? 0) > 0, "Content-Length missing or 0")
        k.size = n
        k.etag = a.headerLine("etag")
        check(k.etag != nil, "ETag missing")
        if let e = k.etag { check(!e.hasPrefix("W/"), "ETag \(e) is weak; If-Range needs a strong one") }
        check(a.headerLine("last-modified") != nil, "Last-Modified missing")
        check(!(a.headerLine("content-type") ?? "").isEmpty, "Content-Type missing")
        check(a.data.isEmpty, "HEAD with a body")
        k.hints.append("File for S18 to S23: \(id) (\(k.fileSource)), \(n ?? 0) bytes.")
    }

    func size() throws -> Int64 {
        guard let n = k.size else { throw Skip(reason: "size unknown (S18)") }
        return n
    }

    func s19() async throws {
        let t = try token(), id = try await file(), n = try size()
        let end = min(1023, n - 1)
        let a = try await client.request("GET", stream(id), header: ["Range": "bytes=0-1023"], token: t, atMost: 4096)
        guard check(a.status == 206, "status \(a.status) instead of 206") else { return }
        let b = Self.range(a.headerLine("content-range"))
        check(b.map { $0 == (0, end, n) } ?? false, "Content-Range \(a.headerLine("content-range") ?? "-") instead of bytes 0-\(end)/\(n)")
        check(a.headerLine("content-length") == "\(end + 1)", "Content-Length \(a.headerLine("content-length") ?? "-") instead of \(end + 1)")
        check(a.data.count == Int(end + 1), "\(a.data.count) bytes instead of \(end + 1)")
        k.start = a.data
    }

    func s20() async throws {
        let t = try token(), id = try await file(), n = try size()
        guard n >= 2048 else { throw Skip(reason: "file smaller than 2 KiB") }
        let a = try await client.request("GET", stream(id), header: ["Range": "bytes=512-1535"], token: t, atMost: 4096)
        if check(a.status == 206, "512-1535: status \(a.status) instead of 206") {
            check(Self.range(a.headerLine("content-range")).map { $0 == (512, 1535, n) } ?? false, "512-1535: Content-Range \(a.headerLine("content-range") ?? "-")")
            if let start = k.start, start.count >= 1024, a.data.count >= 512 {
                check(start.subdata(in: 512..<1024) == a.data.prefix(512), "bytes 512..1023 differ between two requests")
            }
        }
        let s = try await client.request("GET", stream(id), header: ["Range": "bytes=-100"], token: t, atMost: 4096)
        if check(s.status == 206, "bytes=-100: status \(s.status) instead of 206") {
            check(Self.range(s.headerLine("content-range")).map { $0 == (n - 100, n - 1, n) } ?? false,
                   "bytes=-100: Content-Range \(s.headerLine("content-range") ?? "-") instead of bytes \(n - 100)-\(n - 1)/\(n)")
            check(s.data.count == 100, "bytes=-100: \(s.data.count) bytes")
        }
        let o = try await client.request("GET", stream(id), header: ["Range": "bytes=\(n - 10)-"], token: t, atMost: 4096)
        if check(o.status == 206, "bytes=\(n - 10)-: status \(o.status) instead of 206") {
            check(Self.range(o.headerLine("content-range")).map { $0 == (n - 10, n - 1, n) } ?? false, "open range: Content-Range \(o.headerLine("content-range") ?? "-")")
            check(o.data.count == 10, "open range: \(o.data.count) bytes")
            if s.status == 206, s.data.count == 100 { check(s.data.suffix(10) == o.data, "last 10 bytes differ between bytes=-100 and bytes=\(n - 10)-") }
        }
        let large = try await client.request("GET", stream(id), header: ["Range": "bytes=\(n - 5)-\(n + 1000)"], token: t, atMost: 4096)
        if check(large.status == 206, "end beyond the size: status \(large.status) instead of 206") {
            check(Self.range(large.headerLine("content-range")).map { $0 == (n - 5, n - 1, n) } ?? false, "end beyond the size: Content-Range \(large.headerLine("content-range") ?? "-") (end is truncated)")
        }
    }

    func s21() async throws {
        let t = try token(), id = try await file(), n = try size()
        let a = try await client.request("GET", stream(id), header: ["Range": "bytes=\(n)-"], token: t, atMost: 4096)
        problem(a, 416, "range_unsatisfiable", "bytes=\(n)-")
        check(a.headerLine("content-range") == "bytes */\(n)", "Content-Range \(a.headerLine("content-range") ?? "-") instead of bytes */\(n)")
    }

    func s22() async throws {
        let t = try token(), id = try await file(), n = try size()
        guard let etag = k.etag else { throw Skip(reason: "no ETag (S18)") }
        let a = try await client.request("GET", stream(id), header: ["Range": "bytes=0-99", "If-Range": etag], token: t, atMost: 4096)
        check(a.status == 206, "If-Range with matching ETag: status \(a.status) instead of 206")
        let b = try await client.request("GET", stream(id), header: ["Range": "bytes=0-99", "If-Range": "\"different\""], token: t, atMost: 0)
        check(b.status == 200, "If-Range with a different ETag: status \(b.status) instead of 200 (whole file)")
        if b.status == 200 { check(b.headerLine("content-length") == "\(n)", "If-Range with a different ETag: Content-Length \(b.headerLine("content-length") ?? "-") instead of \(n)") }
    }

    func s23() async throws {
        let id = try await file()
        let a = try await client.request("GET", stream(id), header: ["Range": "bytes=0-99"], atMost: 0)
        problem(a, 401, "not_authenticated", "stream without token")
    }

    // MARK: Events

    func s24() async throws {
        let t = try token()
        let seconds = settings.sseSeconds
        let (status, type, lines) = try await client.events("/events", token: t, seconds: seconds) { z in
            z.contains { $0.hasPrefix(":") || $0.hasPrefix("data:") }
        }
        if status == 404 { throw Cancel(reason: "GET /events missing (404)") }
        guard check(status == 200, "status \(status) instead of 200") else { return }
        check(type.lowercased().hasPrefix("text/event-stream"), "Content-Type \(type) instead of text/event-stream")
        check(lines.contains { $0.hasPrefix(":") || $0.hasPrefix("data:") }, "in \(Int(seconds)) s neither keep-alive nor event")
        for d in lines where d.hasPrefix("data:") {
            let json = d.dropFirst(5).trimmingCharacters(in: .whitespaces)
            check((try? WireProtocol.decoder.decode(Event.self, from: Data(json.utf8))) != nil, "data is not an event: \(json.prefix(120))")
        }
    }
}
