/// Permission matrix: every operation of the description with the login it requires, and from that
/// the expected response per permission (401 without a token, 403 without the permission). Source for
/// `protocol/permissions.md` (`markdown()`), the server test `PermissionMatrixTests` and check point S50.
public enum PermissionMatrix {
    public enum Login: Sendable, Equatable {
        /// without a token (server info, pairing)
        case none
        /// any valid token
        case token
        case permission(Permission)
        /// one of the two is enough
        case either(Permission, Permission)
        /// Permission, and the object belongs to the token (own device, own token) or it has `manage`.
        /// The example paths name someone else's object.
        case ownOrManage(Permission?)
        /// only the device itself (someone else's object: 403 for every token)
        case onlyOwn
        /// in the description, not yet implemented in the server: 404 `path_unknown` for everyone
        case notImplemented
    }

    public enum ExpectedAccess: Sendable, Equatable {
        /// neither 401 nor 403 (status otherwise irrelevant, e.g. 404 for an unknown example object)
        case through
        case status(Int)

        public func matches(_ s: Int) -> Bool {
            switch self {
            case .through: s != 401 && s != 403
            case let .status(x): s == x
            }
        }

        public var text: String {
            switch self { case .through: "through"; case let .status(x): String(x) }
        }
    }

    public struct Row: Sendable, Equatable {
        public var method: String
        /// Path as in openapi.yaml (under `/api/v2`)
        public var path: String
        public var registration: Login
        public var hint: String?

        public init(_ method: String, _ path: String, _ registration: Login, _ hint: String? = nil) {
            self.method = method; self.path = path; self.registration = registration; self.hint = hint
        }

        /// Example path: placeholders replaced by values; `device` and `token` name someone else's objects.
        public func example(device: String = "ger-foreign", token: String = "tok-foreign") -> String {
            var p = path
            for (k, w) in PermissionMatrix.exampleValues { p = p.replacing("{\(k)}", with: w) }
            return p.replacing("{device_id}", with: device).replacing("{token_id}", with: token)
        }

        /// Value of `x-permission` on the operation in openapi.yaml; nil where the server does not implement it.
        public var xPermission: String? {
            switch registration {
            case .none: "none"
            case .token: "token"
            case let .permission(r): r.rawValue
            case let .either(a, b): "\(a.rawValue) or \(b.rawValue)"
            case let .ownOrManage(r): (r?.rawValue ?? "token") + ", own or manage"
            case .onlyOwn: "token, only the device itself"
            case .notImplemented: nil
            }
        }

        /// Expected response; `permissions` nil means without a token.
        public func expected(_ permissions: Set<Permission>?) -> ExpectedAccess {
            switch registration {
            case .none: return .through
            case .notImplemented: return .status(404)
            case .token: return permissions == nil ? .status(401) : .through
            case let .permission(r):
                guard let permissions else { return .status(401) }
                return permissions.contains(r) ? .through : .status(403)
            case let .either(a, b):
                guard let permissions else { return .status(401) }
                return permissions.contains(a) || permissions.contains(b) ? .through : .status(403)
            case let .ownOrManage(r):
                guard let permissions else { return .status(401) }
                if let r, !permissions.contains(r) { return .status(403) }
                return permissions.contains(.manage) ? .through : .status(403)
            case .onlyOwn:
                return permissions == nil ? .status(401) : .status(403)
            }
        }
    }

    static let exampleValues: [(String, String)] = [
        ("pairing_id", "pair-check"), ("invitation_id", "inv-check"), ("profile_id", "pro-check"), ("title_id", "tit-1"), ("series_id", "ser-check"), ("image_kind", "poster"), ("candidate", "Q1"),
        ("file_id", "dat-1"), ("inner_path", "BDMV/index.bdmv"), ("hls_path", "master.m3u8"), ("track", "3"),
        ("number", "1"), ("source_id", "q-1"), ("list", "watchlist"), ("job_id", "job-1"), ("run_id", "pr-check"),
    ]

    public static let allPermissions: [Permission] = [.read, .play, .control, .maintain, .convert, .manage, .measure, .invite]

    public static let lines: [Row] = [
        Row("GET", "/server", .none),
        Row("GET", "/health", .none, "for health checks; request limit applies"),
        Row("GET", "/metrics", .permission(.measure), "Prometheus text format"),
        Row("POST", "/setup", .none, "only while no token with manage exists, only from the local network (otherwise 409 or 403)"),
        Row("GET", "/setup/drives", .permission(.manage), "mounted drives with suggestions for sources"),
        Row("GET", "/update", .permission(.manage), "channel, available version, last run"),
        Row("POST", "/update/check", .permission(.manage), "read the release list now"),
        Row("POST", "/update/install", .permission(.manage), "load, check (SHA-256, Ed25519), install; 409 without a matching version"),
        Row("GET", "/update/channel/certificate", .permission(.manage), "certificate of the channel for comparing; 409 without a channel, 502 unreachable"),
        Row("PUT", "/update/channel/trust", .permission(.manage), "trust the channel's key; 409 different key or configuration"),
        Row("DELETE", "/update/channel/trust", .permission(.manage), "remove trust set by the web client"),
        Row("GET", "/pairing", .permission(.manage), "waiting pairings with code, for the web interface"),
        Row("POST", "/pairing", .none, "request pairing; attempt limit per origin"),
        Row("GET", "/pairing/{pairing_id}", .none),
        Row("POST", "/pairing/{pairing_id}/confirm", .none, "code instead of token"),
        Row("POST", "/pairing/{pairing_id}/approve", .permission(.manage), "approval on the server, the device confirms by itself"),
        Row("GET", "/invitations", .either(.invite, .manage), "without link and code; with `invite` only the own ones"),
        Row("POST", "/invitations", .either(.invite, .manage), "link and code appear only in this response"),
        Row("DELETE", "/invitations/{invitation_id}", .either(.invite, .manage), "withdraw; with `invite` only the own ones"),
        Row("POST", "/invitations/{invitation_id}/approve", .permission(.manage), "lets a waiting device in"),
        Row("POST", "/invitations/challenge", .none, "first step of redeeming"),
        Row("POST", "/invitations/redeem", .none, "proof instead of token; attempt limit per network"),
        Row("GET", "/away", .permission(.manage), "access from the internet as configured"),
        Row("PATCH", "/away", .permission(.manage), "opens or closes the away port, only at home"),
        Row("POST", "/away/check", .permission(.manage), "asks the check service, only on request"),
        Row("GET", "/performance/machine", .permission(.read), "state of the server's machine, only at home"),
        Row("POST", "/performance/runs", .permission(.play), "start a performance check; 409 while another one or a film is running"),
        Row("GET", "/performance/runs/{run_id}", .permission(.play), "small answer for measuring the response time; only the device that started it"),
        Row("DELETE", "/performance/runs/{run_id}", .permission(.play), "check finished"),
        Row("POST", "/performance/runs/{run_id}/disks", .permission(.play), "reads from every source, writes nothing"),
        Row("GET", "/performance/runs/{run_id}/memory", .permission(.play), "random bytes from memory: network alone"),
        Row("GET", "/performance/runs/{run_id}/film", .permission(.play), "a piece of a random film: disk, server and network"),
        Row("GET", "/performance/reports", .permission(.read), "own device; with `manage` all devices"),
        Row("POST", "/performance/reports", .permission(.play), "result of a check or summary of a playback"),
        Row("DELETE", "/performance/reports", .permission(.play), "own device; with `manage` all devices"),
        Row("GET", "/me", .token),
        Row("POST", "/me/renew", .token),
        Row("POST", "/me/away", .permission(.play), "second access for outside; only a paired device released for it, only at home"),
        Row("PATCH", "/me", .permission(.control), "select the active profile"),
        Row("GET", "/profiles", .permission(.read)),
        Row("POST", "/profiles", .permission(.maintain)),
        Row("GET", "/profiles/{profile_id}", .permission(.read)),
        Row("PATCH", "/profiles/{profile_id}", .permission(.maintain)),
        Row("DELETE", "/profiles/{profile_id}", .permission(.maintain)),
        Row("GET", "/kids", .permission(.read)),
        Row("PATCH", "/kids", .permission(.control), "first parent PIN free, later unlock or `manage`"),
        Row("POST", "/kids/unlock", .permission(.control)),
        Row("DELETE", "/kids/unlock", .permission(.control)),
        Row("GET", "/kids/unrated", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("POST", "/kids/profiles", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("PATCH", "/kids/profiles/{profile_id}", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("DELETE", "/kids/profiles/{profile_id}", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("GET", "/kids/today", .permission(.read)),
        Row("GET", "/kids/profiles/{profile_id}/today", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("PATCH", "/kids/profiles/{profile_id}/today", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("GET", "/kids/profiles/{profile_id}/releases", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("GET", "/kids/releases/titles/{title_id}", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("PUT", "/kids/releases/titles/{title_id}", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("GET", "/kids/releases/series/{series_id}", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("PUT", "/kids/releases/series/{series_id}", .permission(.control), "also needs the unlock with the parent PIN"),
        Row("GET", "/audit", .permission(.manage)),
        Row("GET", "/tokens", .permission(.manage)),
        Row("POST", "/tokens", .permission(.manage)),
        Row("DELETE", "/tokens/{token_id}", .ownOrManage(nil), "own one always, others with `manage`"),
        Row("GET", "/titles", .permission(.read)),
        Row("GET", "/export", .permission(.manage)),
        Row("GET", "/settings", .permission(.manage)),
        Row("PATCH", "/settings", .permission(.manage), "night window, order, limits of the converter"),
        Row("GET", "/genres", .permission(.read)),
        Row("GET", "/series", .permission(.read)),
        Row("GET", "/series/{series_id}/episodes", .permission(.read)),
        Row("GET", "/series/{series_id}/images/{image_kind}", .permission(.read)),
        Row("GET", "/titles/{title_id}", .permission(.read)),
        Row("GET", "/titles/{title_id}/identity", .permission(.read)),
        Row("PUT", "/titles/{title_id}/identity", .permission(.maintain)),
        Row("GET", "/titles/{title_id}/check-reports", .permission(.read)),
        Row("PUT", "/titles/{title_id}/check-reports", .permission(.maintain)),
        Row("GET", "/titles/{title_id}/variants", .permission(.read)),
        Row("GET", "/titles/{title_id}/images/{image_kind}", .permission(.read)),
        Row("GET", "/titles/{title_id}/candidates/{candidate}/image", .permission(.read), "poster of a candidate of the review list"),
        Row("GET", "/review", .permission(.read)),
        Row("POST", "/review/duplicates", .permission(.maintain)),
        Row("GET", "/files/{file_id}", .permission(.read)),
        Row("GET", "/files/{file_id}/stream", .permission(.play), "also with an access URL (`?access=`)"),
        Row("HEAD", "/files/{file_id}/stream", .permission(.play)),
        Row("GET", "/files/{file_id}/content/{inner_path}", .permission(.play)),
        Row("GET", "/files/{file_id}/title-stream", .permission(.play)),
        Row("GET", "/files/{file_id}/hls/{hls_path}", .permission(.play)),
        Row("GET", "/files/{file_id}/subtitles", .permission(.play)),
        Row("GET", "/files/{file_id}/subtitles/{track}", .permission(.play)),
        Row("GET", "/files/{file_id}/subtitles/{track}/images/{number}", .permission(.play), "PGS and VobSub from MKV"),
        Row("GET", "/files/{file_id}/chapters", .permission(.play)),
        Row("GET", "/files/{file_id}/offset", .permission(.read)),
        Row("PUT", "/files/{file_id}/offset", .permission(.play)),
        Row("GET", "/sources", .permission(.read), "sources come from the configuration; root only with maintain or manage"),
        Row("POST", "/sources", .permission(.manage), "add a folder as a source, without a restart"),
        Row("GET", "/sources/{source_id}", .permission(.read)),
        Row("DELETE", "/sources/{source_id}", .permission(.manage), "only those added with POST /sources (removable), otherwise 409"),
        Row("GET", "/sources/{source_id}/content", .permission(.manage), "files as on the storage medium, with sidecar state"),
        Row("GET", "/sources/{source_id}/findings", .permission(.manage), "orphaned sidecars with candidate and suggestion, read-only"),
        Row("GET", "/stills", .permission(.manage), "stills from the library's own files, by default only unchecked ones"),
        Row("GET", "/stills/{title_id}/image", .permission(.manage), "still image also before approval"),
        Row("POST", "/stills/{title_id}/approve", .permission(.manage), "show the still as backdrop"),
        Row("POST", "/stills/{title_id}/discard", .permission(.manage), "delete the still, new job at another position"),
        Row("POST", "/sources/{source_id}/scan", .permission(.maintain), "ingest now, 202 with a job of kind scan, 409 if one is already running"),
        Row("POST", "/sources/{source_id}/cleanup", .permission(.maintain), "orphaned sidecars to .orphaned/, ?probe=1 only counts"),
        Row("POST", "/playback/negotiate", .permission(.play)),
        Row("GET", "/devices", .permission(.read)),
        Row("GET", "/devices/{device_id}", .permission(.read)),
        Row("PATCH", "/devices/{device_id}", .ownOrManage(.read)),
        Row("DELETE", "/devices/{device_id}", .ownOrManage(.read)),
        Row("POST", "/devices/{device_id}/playback", .permission(.control)),
        Row("POST", "/devices/{device_id}/commands", .permission(.control)),
        Row("PUT", "/devices/{device_id}/state", .onlyOwn, "reported by the device itself"),
        Row("GET", "/progress", .permission(.read)),
        Row("GET", "/progress/{title_id}", .permission(.read)),
        Row("PUT", "/progress/{title_id}", .permission(.play)),
        Row("DELETE", "/progress/{title_id}", .permission(.play)),
        Row("GET", "/lists/{list}", .permission(.read)),
        Row("GET", "/lists/{list}/{title_id}", .permission(.read)),
        Row("PUT", "/lists/{list}/{title_id}", .permission(.play)),
        Row("DELETE", "/lists/{list}/{title_id}", .permission(.play)),
        Row("GET", "/events", .permission(.read)),
        Row("GET", "/jobs", .permission(.read)),
        Row("POST", "/jobs", .permission(.maintain)),
        Row("GET", "/jobs/{job_id}", .permission(.read)),
        Row("DELETE", "/jobs/{job_id}", .permission(.maintain)),
        Row("POST", "/jobs/{job_id}/retry", .permission(.maintain), "create again after error or canceled"),
        Row("POST", "/jobs/claim", .permission(.convert)),
        Row("POST", "/jobs/batch", .permission(.maintain), "one job per title or episode of a season"),
        Row("POST", "/jobs/enqueue", .permission(.maintain), "convert_video for all DVD titles, ?probe=1 only counts"),
        Row("GET", "/jobs/overview", .permission(.read), "status, remaining time and queue position"),
        Row("PUT", "/jobs/{job_id}/progress", .permission(.convert)),
        Row("PUT", "/jobs/{job_id}/result", .permission(.convert)),
    ]

    static func registrationText(_ a: Login) -> String {
        switch a {
        case .none: "without token"
        case .token: "Token"
        case let .permission(r): "`\(r.rawValue)`"
        case let .either(a, b): "`\(a.rawValue)` or `\(b.rawValue)`"
        case let .ownOrManage(r): (r.map { "`\($0.rawValue)`, " } ?? "") + "own or `manage`"
        case .onlyOwn: "only the device itself"
        case .notImplemented: "not implemented"
        }
    }

    /// Content of `protocol/permissions.md`.
    public static func markdown() -> String {
        var z = [
            "# Permission matrix", "",
            "Every operation from `openapi.yaml` with the login it requires and the expected response",
            "without a token and with a token that has exactly one permission. \"through\" means: neither 401 nor 403 (the",
            "status then depends on the example, e.g. 404 for an unknown object). For devices and tokens the example",
            "paths name someone else's object. Permissions do not include each other: even `manage`",
            "may only do what it names explicitly. openapi.yaml states the same per operation as `x-permission`.", "",
            "Checks: `PermissionMatrixTests` (server, all rows with every permission, plus comparison with openapi.yaml)",
            "and check point S50 (check CLI; sends only requests that must be rejected).",
            "`PermissionMatrix.markdown()` (CineviaProtocol) writes this page; `CINEVIA_GOLDEN=write swift test",
            "--filter PermissionMatrix` in CineviaProtocol renews it.", "",
            "| Method | Path | Login | without token | " + allPermissions.map(\.rawValue).joined(separator: " | ") + " | Hint |",
            "|---|---|---|---|" + String(repeating: "---|", count: allPermissions.count) + "---|",
        ]
        for r in lines {
            let columns = [r.expected(nil).text] + allPermissions.map { r.expected([$0]).text }
            z.append("| \(r.method) | `\(r.path)` | \(registrationText(r.registration)) | " + columns.joined(separator: " | ") + " | \(r.hint ?? "") |")
        }
        return z.joined(separator: "\n") + "\n"
    }
}
