#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// Server settings. Precedence: defaults < file < arguments.
/// The file is `configuration.json` in the data directory
/// (`/var/lib/<identifier>` for the system service, otherwise `~/.<identifier>`).
struct Configuration: Codable, Equatable, Sendable {
    var sources: [String] = []
    var address: String = "::"
    var port: Int = 8443
    /// Second port for access from the internet, with a short list of routes (HTTP/AwayEntrance.swift); nil = off.
    /// `PATCH /away` (web interface) switches it at runtime and takes precedence (AwayAccess.swift).
    /// Only this port may be forwarded in the router, never `port`.
    var awayPort: Int?
    /// Names or addresses of this line on the internet for invitations, e.g. the router's DynDNS name; with `:port` if the
    /// router forwards a different port than `awayPort`.
    var awayAddresses: [String] = []
    /// Web page in invitation links (`https://...`); empty: the link opens the app directly.
    var awayPage: String = ""
    /// Service that checks from outside whether the router lets `awayPort` through (`https://.../v1/check`,
    /// services/reach-check); asked only on request, empty: no check. The default is run by the makers of Cinevia.
    var awayCheck: String = "https://reach.juergenkoller.software/v1/check"
    /// At most this many Mbit/s for everybody on the away port together; 0 = no limit.
    var awayMbits: Int = 0
    var tls: Bool = true
    var certificate: String?
    var key: String?
    /// Read blocks for delivery in KiB.
    var blockKiB: Int = 512
    /// The most the server holds per stream (read or on its way to the network), in MiB.
    /// 4 MiB in 512 KiB blocks deliver the same throughput on the Mac as 8 MiB in 1 MiB
    /// (docs/spike-6-pi.md, memory).
    var readAheadMiB: Int = 4
    /// Interval between two ingest runs of the sources in seconds, 0 = only at startup.
    var ingestAllSeconds: Int = 600
    var logLevel: String = "info"
    /// Display name in `/server` and Bonjour; if unset, the host name.
    var name: String?
    /// New devices may register without a token (`POST /pairing`); the code is in the log.
    var pairingOpen: Bool = true
    /// MCP tool `pending_pairings` (option A, server session 86): shows pairing codes to an MCP client with
    /// `manage`. Off unless wanted: whoever has the code can pair a device.
    var mcpPairing: Bool = false
    /// Announcement via Bonjour (`_cinevia._tcp`, own mDNS responder, IPv4 only).
    var bonjour: Bool = true
    /// `existing.csv` (short name;title;format;...) for suggestions. If unset: `existing.csv` in
    /// a source or its parent folder, if present.
    var inventoryList: String?
    /// Look up titles with Wikidata (and TMDB if `tmdbKey` is set).
    var lookup: Bool = true
    /// API key (v3) or read token (v4) from TMDB; without it, Wikidata only.
    var tmdbKey: String?
    /// Contact in the `User-Agent` of fetches from Wikidata and TMDB (Wikimedia policy: email or
    /// address of the operator). If unset, the project address.
    var lookupContact: String?
    /// Write `<file>.cinevia.json` next to the files.
    var sidecars: Bool = true
    /// One-time repair of false duplicates during ingest (Catalog+Double, server session 57). Off by default: the
    /// operator decides whether it runs.
    var doubleRepair: Bool = false
    /// Dry run of the repair (server session 58): on the first full ingest after startup, log what it
    /// would do without changing anything. Only takes effect while `doubleRepair` is off or has already run.
    var doubleRepairProbe: Bool = false
    /// Read every file once in the background and report places the disc could not be read (Catalog+Integrity.swift).
    var integrityCheck: Bool = true
    /// Follow links in the sources even when their target is outside all sources (LinkRule.swift; never into the
    /// data directory or a system folder, only links owned by root, the server or the source's owner).
    /// `false`: only links whose target is in a source.
    var linksAfterOutside: Bool = true
    /// Folder with the browser client for `GET /web/`. If unset: `web` in the data directory,
    /// next to the program or `clients/reference-web` in the working directory, whichever exists first.
    var webFolder: String?
    /// Further origins (`https://host:port`) allowed to access via CORS. The server's own
    /// address (Origin equal to the request's scheme and host) always applies; `"*"` allows all.
    var corsOrigins: [String] = []
    /// A connection without reads or writes stays open this many seconds, then closes; 0 = no limit.
    var idleSeconds: Int = 300
    /// At most this many open connections per client address and in total.
    var connectionsPerClient: Int = 32
    var connectionsTotal: Int = 512
    /// Ingest on changes in the sources (inotify on Linux, kqueue on macOS), after this many
    /// seconds of quiet; 0 = only on schedule (`ingestAllSeconds`). 60 instead of 30 since server session 17
    /// (finding on the Pi: backup runs on the same RAID triggered rescan after rescan).
    var ingestAfterIdleSeconds: Int = 60
    /// Request limit per token and per connection for catalog routes (media, images, events and
    /// converter excluded): this many requests per second, peaks up to `requestsPeak`; 0 = off.
    var requestsPerSecond: Int = 20
    var requestsPeak: Int = 60
    /// Lifetime of new tokens from pairing and `POST /me/renew` in days; nil = no expiry.
    var tokenRuntimeDays: Int? = nil
    /// Hand out `convert_video` jobs only in this window, server local time, e.g. "01:00-06:30"
    /// (across midnight: "23:00-06:00"); nil = any time. Other kinds are not affected.
    var conversionNightWindow: String? = nil
    /// Order of waiting `convert_video` jobs: "continue_watching" (started titles first, then by
    /// year, newer first) or "created" (like the other kinds: oldest first).
    var conversionOrder: String = "continue_watching"
    /// At most this many `convert_video` at the same time (across all converters); nil = no limit.
    var conversionConcurrent: Int? = nil
    /// At most this many `convert_video` start per day (with a night window, per night); nil = no limit.
    var conversionsPerDay: Int? = nil
    /// Recognize subtitles automatically at night (server session 59): hand image tracks (PGS, VobSub) to the
    /// converter in the night window (on by default), at most this many per night, only in these languages (ISO 639-2/B). On/off and the
    /// limit also via `PATCH /settings` (`subtitle_automatic`, `subtitle_per_day`; there `null` = no limit).
    var subtitleAutomatic: Bool = true
    var subtitlePerDay: Int = Catalog.subtitlePerDayStandard
    var subtitleLanguages: [String] = Catalog.subtitleLanguagesStandard
    /// Back up the data directory daily at this time (local time, "03:30"); nil = off (default).
    /// Can also be set via `PATCH /settings` (`backup_daily`).
    var backupDaily: String? = nil
    /// Folder of the daily backup (default `<data>/backups`); only here, not via the API
    /// (a token with `manage` should not decide where the server writes files).
    var backupFolder: String? = nil
    /// This many daily snapshots are kept.
    var backupKeep: Int = Backup.retainStandard
    /// Audit log (`audit*.jsonl`): items older than this many days are dropped (0 = no limit) ...
    var auditDays: Int = 90
    /// ... and at most this many megabytes stay on disk (0 = no limit); server session 42.
    var auditMegabyte: Int = 50
    /// The server collects playback positions (`PUT /progress`) for this many seconds and then writes them in one
    /// go (to spare the SD card); 0 = each immediately. Reads always see the latest state.
    var progressSaveSeconds: Int = 60
    /// Further folders that `GET /setup/drives` searches like drives (besides the
    /// mounted disks); none by default.
    var setupSearchPlaces: [String] = []
    /// Below this much free space (MB) in the data folder or at the backups the server does not ingest,
    /// does not back up and accepts no results (SpaceWatch, server session 31).
    var spaceAtLeastMb: Int = 1024
    /// Approval list for self-update (docs/operations.md, section "Update without manual work"); `""` turns off
    /// checking and installing.
    var updateChannel: String = Product.updateChannel
    /// Trust only for the channel (server session 53, ChannelTrust): fingerprint of its key (SPKI SHA-256,
    /// Base64) or a CA file (PEM). Empty: the system's roots, or what the web client confirmed.
    var updateChannelFingerprint: String = ""
    var updateChannelCA: String = ""

    static let filename = "configuration.json"

    static var systemDirectory: String { "/var/lib/" + Product.identifier }
    static var homeDirectory: String { Posix.homeland + "/." + Product.identifier }

    /// `/etc/cinevia/configuration.json` is missing, the old one under `/etc/<LegacyV1.productId>/` exists (package from before the rename,
    /// /etc not yet migrated; the service may not write there): then read the old one (server session 77).
    static func withOldPlace(_ path: String) -> String {
        let new = "/etc/\(Product.identifier)/", old = "/etc/\(LegacyV1.productId)/"
        guard path.hasPrefix(new), Posix.info(path) == nil else { return path }
        let different = LegacyV1.readPath(old + path.dropFirst(new.count))
        return Posix.info(different) != nil ? different : path
    }

    /// Data directory and configuration file for commands next to the running service (`diagnose`, `pairing`, `web-link`).
    /// Without root and without `--data` the default would be ~/.cinevia, although the service uses /var/lib/cinevia: then
    /// take the service's directory and report `withoutPermission` (Linux finding, server session 78).
    static func placeForCommand(data: String?, configuration: String?) -> (data: String, file: String, withoutPermission: Bool) {
        let withoutPermission = data == nil && !Posix.isRoot && Posix.info(systemDirectory) != nil && !Posix.writable(systemDirectory)
        let v = Posix.absolute(data ?? (withoutPermission ? systemDirectory : standardDataDirectory()))
        let etc = "/etc/\(Product.identifier)/\(filename)"
        let file = withOldPlace(configuration.map(Posix.absolute)
            ?? (Posix.info(etc) != nil || v == systemDirectory ? etc : v + "/" + filename))
        return (v, file, withoutPermission)
    }

    /// The system directory if it is writable or the server runs as root, otherwise in the home directory.
    static func standardDataDirectory() -> String {
        if Posix.writable(systemDirectory) || Posix.isRoot { return systemDirectory }
        return homeDirectory
    }

    /// Reads the file if present. Unknown fields are an error (so typos get noticed).
    static func readFile(_ path: String) throws -> Configuration? {
        let path = LegacyV1.readPath(path)
        guard Posix.info(path) != nil else { return nil }
        let text = try Certificate.readText(path)
        let data = LegacyV1.configurationData(Data(text.utf8))
        let fields: [String: AnyKey]
        do { fields = try JSONDecoder().decode([String: AnyKey].self, from: data) } catch {
            throw ConfigurationError.invalid(path, "not a JSON object (\(error))")
        }
        // `conversionPerDay` is the new name of `conversionsPerDay` (like the API since 1.0.0-rc.1)
        let known = Set(CodingKeys.allCases.map(\.rawValue)).union(["conversionPerDay"])
        if let foreign = fields.keys.sorted().first(where: { !known.contains($0) }) {
            throw ConfigurationError.invalid(path, "unknown field \"\(foreign)\"")
        }
        var k = Configuration()
        let part = try JSONDecoder().decode(PartialConfiguration.self, from: data)
        part.apply(on: &k)
        return k
    }

    /// Keys present in the file (for `origin` in `GET /settings`).
    static func key(_ path: String) -> Set<String> {
        guard Posix.info(path) != nil, let text = try? Certificate.readText(path),
              let fields = try? JSONDecoder().decode([String: AnyKey].self, from: Data(text.utf8)) else { return [] }
        return Set(fields.keys)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case sources, address, port, awayPort, awayAddresses, awayPage, awayCheck, awayMbits, tls, certificate, key, blockKiB, readAheadMiB, ingestAllSeconds, logLevel
        case name, pairingOpen, mcpPairing, bonjour, inventoryList, lookup, tmdbKey, lookupContact, sidecars, doubleRepair, doubleRepairProbe, integrityCheck, linksAfterOutside, webFolder, corsOrigins
        case idleSeconds, connectionsPerClient, connectionsTotal, ingestAfterIdleSeconds
        case tokenRuntimeDays, conversionNightWindow, conversionOrder, requestsPerSecond, requestsPeak
        case conversionConcurrent, conversionsPerDay, backupDaily, backupFolder, backupKeep
        case setupSearchPlaces, spaceAtLeastMb, updateChannel, updateChannelFingerprint, updateChannelCA
        case auditDays, auditMegabyte, progressSaveSeconds
        case subtitleAutomatic, subtitlePerDay, subtitleLanguages
    }

    func check() throws {
        guard (1...65535).contains(port) else { throw ConfigurationError.value("port", "\(port)") }
        if let a = awayPort {
            guard (1...65535).contains(a), a != port else { throw ConfigurationError.value("awayPort", "\(a)") }
            guard tls else { throw ConfigurationError.value("awayPort", "\(a) without tls") }
        }
        // Checked even without awayPort: the web interface can switch the access on later
        do {
            if let x = awayAddresses.first(where: { AwayPlace.parse($0, standard: 1) == nil }) { throw ConfigurationError.value("awayAddresses", x) }
            guard awayPage.isEmpty || (awayPage.hasPrefix("https://") && !awayPage.contains("#")) else { throw ConfigurationError.value("awayPage", awayPage) }
            guard awayCheck.isEmpty || (awayCheck.hasPrefix("https://") && Fetch.parse(awayCheck) != nil) else { throw ConfigurationError.value("awayCheck", awayCheck) }
            guard (0...10_000).contains(awayMbits) else { throw ConfigurationError.value("awayMbits", "\(awayMbits)") }
        }
        guard (16...65536).contains(blockKiB) else { throw ConfigurationError.value("blockKiB", "\(blockKiB)") }
        guard (1...1024).contains(readAheadMiB) else { throw ConfigurationError.value("readAheadMiB", "\(readAheadMiB)") }
        if (certificate == nil) != (key == nil) {
            throw ConfigurationError.value("certificate/key", "only both together")
        }
        guard idleSeconds >= 0 else { throw ConfigurationError.value("idleSeconds", "\(idleSeconds)") }
        guard connectionsPerClient >= 1 else { throw ConfigurationError.value("connectionsPerClient", "\(connectionsPerClient)") }
        guard connectionsTotal >= connectionsPerClient else { throw ConfigurationError.value("connectionsTotal", "\(connectionsTotal)") }
        if let t = tokenRuntimeDays, t < 1 || t > 3650 { throw ConfigurationError.value("tokenRuntimeDays", "\(t)") }
        if let f = conversionNightWindow, NightWindow(f) == nil { throw ConfigurationError.value("conversionNightWindow", f) }
        guard ServerSettings.orders.contains(conversionOrder) else {
            throw ConfigurationError.value("conversionOrder", conversionOrder)
        }
        if let g = conversionConcurrent, !(1...ServerSettings.concurrentAtMost).contains(g) {
            throw ConfigurationError.value("conversionConcurrent", "\(g)")
        }
        if let t = conversionsPerDay, !(1...ServerSettings.perDayAtMost).contains(t) { throw ConfigurationError.value("conversionsPerDay", "\(t)") }
        if let z = backupDaily, ServerSettings.timeMinute(z) == nil { throw ConfigurationError.value("backupDaily", z) }
        guard (1...ServerSettings.perDayAtMost).contains(subtitlePerDay) else { throw ConfigurationError.value("subtitlePerDay", "\(subtitlePerDay)") }
        if let s = subtitleLanguages.first(where: { LanguageCode.normalize($0) == nil }) { throw ConfigurationError.value("subtitleLanguages", "\"\(s)\"") }
        guard (0...1_000_000).contains(spaceAtLeastMb) else { throw ConfigurationError.value("spaceAtLeastMb", "\(spaceAtLeastMb)") }
        if !updateChannel.isEmpty, Fetch.parse(updateChannel) == nil {
            throw ConfigurationError.value("updateChannel", updateChannel)
        }
        if !updateChannelFingerprint.isEmpty, !ChannelTrustPolicy.validFingerprint(updateChannelFingerprint) {
            throw ConfigurationError.value("updateChannelFingerprint", updateChannelFingerprint)
        }
        if !updateChannelCA.isEmpty, !updateChannelCA.hasPrefix("/") {
            throw ConfigurationError.value("updateChannelCA", updateChannelCA)
        }
        guard (0...3650).contains(auditDays) else { throw ConfigurationError.value("auditDays", "\(auditDays)") }
        guard (0...10_000).contains(auditMegabyte) else { throw ConfigurationError.value("auditMegabyte", "\(auditMegabyte)") }
        guard (0...3600).contains(progressSaveSeconds) else { throw ConfigurationError.value("progressSaveSeconds", "\(progressSaveSeconds)") }
        guard (1...365).contains(backupKeep) else { throw ConfigurationError.value("backupKeep", "\(backupKeep)") }
        guard requestsPerSecond >= 0 else { throw ConfigurationError.value("requestsPerSecond", "\(requestsPerSecond)") }
        guard requestsPeak >= 1 else { throw ConfigurationError.value("requestsPeak", "\(requestsPeak)") }
        guard ingestAfterIdleSeconds >= 0 else { throw ConfigurationError.value("ingestAfterIdleSeconds", "\(ingestAfterIdleSeconds)") }
        if let name, name.isEmpty || name.utf8.count > 64 { throw ConfigurationError.value("name", name) }
        if let inventoryList, Posix.info(inventoryList) == nil { throw ConfigurationError.value("inventoryList", "\(inventoryList) missing") }
        for q in sources where Posix.info(q)?.isDirectory != true {
            throw ConfigurationError.value("sources", "\(q) is not a directory")
        }
    }
}

/// Accepts any JSON value, only to see the keys of an object.
struct AnyKey: Decodable { init(from decoder: Decoder) throws {} }

/// All fields optional, so that the file sets only what it contains.
struct PartialConfiguration: Codable {
    var sources: [String]?
    var address: String?
    var port: Int?
    var awayPort: Int?
    var awayAddresses: [String]?
    var awayPage: String?
    var awayCheck: String?
    var awayMbits: Int?
    var tls: Bool?
    var certificate: String?
    var key: String?
    var blockKiB: Int?
    var readAheadMiB: Int?
    var ingestAllSeconds: Int?
    var logLevel: String?
    var name: String?
    var pairingOpen: Bool?
    var mcpPairing: Bool?
    var bonjour: Bool?
    var inventoryList: String?
    var lookup: Bool?
    var tmdbKey: String?
    var lookupContact: String?
    var sidecars: Bool?
    var doubleRepair: Bool?
    var doubleRepairProbe: Bool?
    var integrityCheck: Bool?
    var linksAfterOutside: Bool?
    var webFolder: String?
    var corsOrigins: [String]?
    var idleSeconds: Int?
    var connectionsPerClient: Int?
    var connectionsTotal: Int?
    var ingestAfterIdleSeconds: Int?
    var tokenRuntimeDays: Int?
    var conversionNightWindow: String?
    var conversionOrder: String?
    var conversionConcurrent: Int?
    /// New name (like `conversion_per_day` in the API); `conversionsPerDay` stays valid.
    var conversionPerDay: Int?
    var conversionsPerDay: Int?
    var backupDaily: String?
    var backupFolder: String?
    var backupKeep: Int?
    var requestsPerSecond: Int?
    var requestsPeak: Int?
    var setupSearchPlaces: [String]?
    var spaceAtLeastMb: Int?
    var updateChannel: String?
    var updateChannelFingerprint: String?
    var updateChannelCA: String?
    var auditDays: Int?
    var auditMegabyte: Int?
    var progressSaveSeconds: Int?
    var subtitleAutomatic: Bool?
    var subtitlePerDay: Int?
    var subtitleLanguages: [String]?

    func apply(on k: inout Configuration) {
        if let subtitleAutomatic { k.subtitleAutomatic = subtitleAutomatic }
        if let subtitlePerDay { k.subtitlePerDay = subtitlePerDay }
        if let subtitleLanguages { k.subtitleLanguages = subtitleLanguages }
        if let auditDays { k.auditDays = auditDays }
        if let auditMegabyte { k.auditMegabyte = auditMegabyte }
        if let progressSaveSeconds { k.progressSaveSeconds = progressSaveSeconds }
        if let setupSearchPlaces { k.setupSearchPlaces = setupSearchPlaces }
        if let spaceAtLeastMb { k.spaceAtLeastMb = spaceAtLeastMb }
        if let updateChannel { k.updateChannel = updateChannel.withoutBorder(" ") }
        if let updateChannelFingerprint { k.updateChannelFingerprint = updateChannelFingerprint.withoutBorder(" ") }
        if let updateChannelCA { k.updateChannelCA = updateChannelCA.withoutBorder(" ") }
        if let sources { k.sources = sources }
        if let address { k.address = address }
        if let port { k.port = port }
        if let awayPort { k.awayPort = awayPort }
        if let awayAddresses { k.awayAddresses = awayAddresses }
        if let awayPage { k.awayPage = awayPage.withoutBorder(" ") }
        if let awayCheck { k.awayCheck = awayCheck.withoutBorder(" ") }
        if let awayMbits { k.awayMbits = awayMbits }
        if let tls { k.tls = tls }
        if let certificate { k.certificate = certificate }
        if let key { k.key = key }
        if let blockKiB { k.blockKiB = blockKiB }
        if let readAheadMiB { k.readAheadMiB = readAheadMiB }
        if let ingestAllSeconds { k.ingestAllSeconds = ingestAllSeconds }
        if let logLevel { k.logLevel = logLevel }
        if let name { k.name = name }
        if let pairingOpen { k.pairingOpen = pairingOpen }
        if let mcpPairing { k.mcpPairing = mcpPairing }
        if let bonjour { k.bonjour = bonjour }
        if let inventoryList { k.inventoryList = inventoryList }
        if let lookup { k.lookup = lookup }
        if let tmdbKey { k.tmdbKey = tmdbKey }
        if let lookupContact { k.lookupContact = lookupContact }
        if let sidecars { k.sidecars = sidecars }
        if let doubleRepair { k.doubleRepair = doubleRepair }
        if let doubleRepairProbe { k.doubleRepairProbe = doubleRepairProbe }
        if let integrityCheck { k.integrityCheck = integrityCheck }
        if let linksAfterOutside { k.linksAfterOutside = linksAfterOutside }
        if let webFolder { k.webFolder = webFolder }
        if let corsOrigins { k.corsOrigins = corsOrigins }
        if let idleSeconds { k.idleSeconds = idleSeconds }
        if let connectionsPerClient { k.connectionsPerClient = connectionsPerClient }
        if let connectionsTotal { k.connectionsTotal = connectionsTotal }
        if let ingestAfterIdleSeconds { k.ingestAfterIdleSeconds = ingestAfterIdleSeconds }
        if let tokenRuntimeDays { k.tokenRuntimeDays = tokenRuntimeDays }
        if let conversionNightWindow { k.conversionNightWindow = conversionNightWindow }
        if let conversionOrder { k.conversionOrder = conversionOrder }
        if let conversionConcurrent { k.conversionConcurrent = conversionConcurrent }
        if let t = conversionPerDay ?? conversionsPerDay { k.conversionsPerDay = t }
        if let backupDaily { k.backupDaily = backupDaily }
        if let backupFolder { k.backupFolder = backupFolder }
        if let backupKeep { k.backupKeep = backupKeep }
        if let requestsPerSecond { k.requestsPerSecond = requestsPerSecond }
        if let requestsPeak { k.requestsPeak = requestsPeak }
    }

    /// Explicitly set, otherwise the first `existing.csv` in a source or its parent folder.
    static func inventoryList(_ k: Configuration) -> String? {
        if let b = k.inventoryList { return b }
        for q in k.sources {
            let parent = q.split(separator: "/").dropLast().joined(separator: "/")
            for p in [q, "/" + parent].flatMap({ f in ["existing.csv", LegacyV1.inventoryFile].map { f + "/" + $0 } }) where Posix.info(p)?.isDirectory == false { return p }
        }
        return nil
    }
}

enum ConfigurationError: Error, CustomStringConvertible {
    case invalid(String, String)
    case value(String, String)
    var description: String {
        switch self {
        case let .invalid(p, g): "configuration \(p): \(g)"
        case let .value(f, w): "configuration: \(f) = \(w) is invalid"
        }
    }
}
