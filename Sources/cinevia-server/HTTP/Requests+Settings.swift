import NIOCore
import NIOHTTP1
import CineviaProtocol

extension RequestHandler {
    /// `GET /settings` (permission `manage`).
    func settingsRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        guard let e = services.settings else { return failure(context, k, .notFound, "not_found", Message("path_unknown", ["path": .text("/settings")])) }
        json(context, k, .ok, JSON.encode(e.readFile()))
    }

    /// `PATCH /settings` (permission `manage`): missing fields stay, `null` switches off.
    /// First field of the PATCH body that is neither changeable nor a read-only field of `GET /settings`.
    static func settingsForeignField(_ content: [UInt8]) -> String? {
        guard let o = try? JSON.decode([String: JSONValue].self, content) else { return nil }
        let allowed = Set(SettingsChange.CodingKeys.allCases.map(\.rawValue))
            .union(ServerSettings.CodingKeys.allCases.map(\.rawValue))
        return o.keys.sorted().first { !allowed.contains($0) }
    }

    /// `Deprecation` (RFC 9745) when the body uses an old field name instead of the new one (`Stale.fields`).
    static func staleHeader(_ content: [UInt8]) -> HTTPHeaders {
        var h = HTTPHeaders()
        // only when the old name comes instead of the new one (whoever sends back the GET response has both)
        guard let o = try? JSON.decode([String: JSONValue].self, content),
              Stale.oldFields(in: o.keys).contains(where: { o[Stale.fields[$0] ?? ""] == nil }) else { return h }
        h.add(name: "deprecation", value: Stale.header)
        return h
    }

    func settingsChange(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ from: AccessGrant.Token) {
        guard let e = services.settings else { return failure(context, k, .notFound, "not_found", Message("path_unknown", ["path": .text("/settings")])) }
        guard let a = readInto(SettingsChange.self, context, k, content) else { return }
        // Only known fields (a typo would otherwise give 200 without effect); the read-only fields of the
        // GET response may come along and have no effect (security review, server session 24)
        if let foreign = Self.settingsForeignField(content) {
            return invalid(context, k, foreign, Message("value_unknown_known", ["value": .text(foreign),
                "known": .text(SettingsChange.known.joined(separator: ", "))]))
        }
        do {
            let changed = try e.applyChange(a)
            let new = e.readFile()
            if !changed.isEmpty {
                let text = Self.settingsText(new, changed)
                services.logger.notice("Settings: \(text)")
                services.audit.writeFile("settings", from: from.id, text)
            }
            json(context, k, .ok, JSON.encode(new), header: Self.staleHeader(content))
        } catch let SettingsStore.Problem.invalid(field, m) {
            invalid(context, k, field, m)
        } catch {
            services.logger.error("Settings not saved: \(error)")
            failure(context, k, .internalServerError, "internal", Message("internal"))
        }
    }

    /// "conversion_night_window=23:00-06:30, conversions_per_day=off"
    static func settingsText(_ e: ServerSettings, _ fields: [String]) -> String {
        typealias K = ServerSettings.CodingKeys
        return fields.map { f -> String in
            let w: String? = switch f {
            case K.conversionNightWindow.rawValue: e.conversionNightWindow
            case K.conversionOrder.rawValue: e.conversionOrder
            case K.conversionConcurrent.rawValue: e.conversionConcurrent.map(String.init)
            case K.conversionsPerDay.rawValue: e.conversionsPerDay.map(String.init)
            case K.backupDaily.rawValue: e.backupDaily
            case K.stillApproval.rawValue: e.stillApproval.map { $0 ? "on" : "off" }
            case K.subtitleAutomatic.rawValue: e.subtitleAutomatic.map { $0 ? "on" : "off" }
            // Never the key itself in log and audit
            case SettingsChange.CodingKeys.tmdbKey.rawValue: e.tmdbKeySet == true ? "set" : nil
            default: nil
            }
            return "\(f)=\(w ?? "off")"
        }.joined(separator: ", ")
    }

    /// `GET /jobs/overview` (permission `read`).
    func jobOverview(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let catalog = services.catalog, now = Posix.now
        inPool(context, k, { try catalog.jobOverview(now: now) }) { u in
            self.json(context, k, .ok, JSON.encode(u))
        }
    }
}
