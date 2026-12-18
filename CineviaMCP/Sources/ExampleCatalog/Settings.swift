import CineviaProtocol

/// `GET/PATCH /settings` and `GET /jobs/overview` as on the server (server session 19), only in
/// memory. The example server has no converter: the values are kept and shown, but not
/// applied; the overview only counts (without measurement, remaining time and space).
extension Catalog {
    static let settingsStandard: [String: String] = Dictionary(uniqueKeysWithValues: ServerSettings.changeable.map { ($0, "standard") })

    public func settings() -> ServerSettings {
        var e = settingsValues
        e.ingest = IngestStatus(last: started, lastSeconds: 0, lastTech: 0)
        return e
    }

    /// Like `PATCH /settings`: returns the new values and the changed fields.
    public func settingsChange(_ a: SettingsChange) throws -> (ServerSettings, [String]) {
        if let (field, m) = ServerSettings.failure(a) { throw invalid(field, m) }
        typealias K = ServerSettings.CodingKeys
        let old = settingsValues
        var e = a.reset == true ? ServerSettings(origin: Self.settingsStandard) : old
        switch a.conversionNightWindow {
        case .remains: break
        case .delete: e.conversionNightWindow = nil; e.origin[K.conversionNightWindow.rawValue] = "api"
        case let .set(f): e.conversionNightWindow = f; e.origin[K.conversionNightWindow.rawValue] = "api"
        }
        if let r = a.conversionOrder { e.conversionOrder = r; e.origin[K.conversionOrder.rawValue] = "api" }
        if a.conversionConcurrent != .remains {
            e.conversionConcurrent = a.conversionConcurrent.value; e.origin[K.conversionConcurrent.rawValue] = "api"
        }
        if a.conversionsPerDay != .remains { e.conversionsPerDay = a.conversionsPerDay.value; e.origin[K.conversionsPerDay.rawValue] = "api" }
        if a.backupDaily != .remains { e.backupDaily = a.backupDaily.value; e.origin[K.backupDaily.rawValue] = "api" }
        // The example server does not keep the key (it does no lookups); it only remembers that one is set
        if a.reset == true { e.tmdbKeySet = false }
        if a.tmdbKey != .remains {
            e.tmdbKeySet = a.tmdbKey.value != nil; e.origin[SettingsChange.CodingKeys.tmdbKey.rawValue] = "api"
        }
        e.nightWindowOpen = e.conversionNightWindow == nil ? nil : false
        settingsValues = e
        var changed: [String] = []
        if old.conversionNightWindow != e.conversionNightWindow { changed.append(K.conversionNightWindow.rawValue) }
        if old.conversionOrder != e.conversionOrder { changed.append(K.conversionOrder.rawValue) }
        if old.conversionConcurrent != e.conversionConcurrent { changed.append(K.conversionConcurrent.rawValue) }
        if old.conversionsPerDay != e.conversionsPerDay { changed.append(K.conversionsPerDay.rawValue) }
        if old.backupDaily != e.backupDaily { changed.append(K.backupDaily.rawValue) }
        if old.tmdbKeySet != e.tmdbKeySet { changed.append(SettingsChange.CodingKeys.tmdbKey.rawValue) }
        return (settings(), changed)
    }

    public func jobOverview() -> JobOverview {
        var u = JobOverview()
        var perKind: [String: [String: Int]] = [:]
        for a in jobs where a.kind != .scan {
            u.count[a.status.rawValue, default: 0] += 1
            perKind[a.kind.rawValue, default: [:]][a.status.rawValue, default: 0] += 1
            if a.kind == .convertVideo { u.video[a.status.rawValue, default: 0] += 1 }
        }
        let e = settingsValues
        u.nightWindow = e.conversionNightWindow
        u.nightWindowOpen = e.nightWindowOpen
        u.concurrent = e.conversionConcurrent
        u.perDay = e.conversionsPerDay
        u.movieSeconds = jobs.filter { $0.kind == .convertVideo && [.waiting, .running].contains($0.status) }
            .compactMap { $0.parameter?["duration"]?.number }.reduce(0, +)
        let m = JobOverview.summary(waiting: u.video["waiting"] ?? 0, running: u.video["running"] ?? 0, done: u.video["done"] ?? 0,
                                                   movieSeconds: u.movieSeconds, speed: nil, remainingTime: nil, other: perKind)
        u.message = m.text; u.messageCode = m.code; u.messageValues = m.values
        u.converter = converterStatuses()
        return u
    }
}
