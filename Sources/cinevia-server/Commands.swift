import CineviaProtocol
import ArgumentParser
import CineviaCore
import Dispatch
import Foundation
import Logging
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix

@main
struct MainCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "\(Product.identifier)-server",
        abstract: "\(Product.name): open media library server (catalog, API, delivery via HTTP Range).",
        version: Product.version,
        subcommands: [Start.self, TokenCommand.self, ExportCommand.self, ImportCommand.self, FollowUpCommand.self, SaveCommand.self, RestoreCommand.self,
                      DiscImageCommand.self, Measure.self, HLSMeasure.self, HealthCommand.self, UpdateCommand.self, SubtitleCommand.self, DiagnosisCommand.self,
                      PairingCommand.self, WebLinkCommand.self, KidsCommand.self],
        defaultSubcommand: Start.self
    )

    /// Entry point: old command lines (before 2.0.0) are rewritten by `LegacyV1` first.
    static func main() async {
        do {
            var command = try parseAsRoot(LegacyV1.arguments(Array(CommandLine.arguments.dropFirst())))
            if var c = command as? AsyncParsableCommand { try await c.run() } else { try command.run() }
        } catch {
            exit(withError: error)
        }
    }
}

struct Start: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "start", abstract: "Start the server (default).")

    @Option(name: .customLong("source"), help: "Folder with movies; can be given more than once. Replaces the sources from the file.")
    var sources: [String] = []
    @Option(help: "Address the server binds to (default :: = all).") var address: String?
    @Option(help: "TCP port (default 8443).") var port: Int?
    @Option(help: "Data directory (catalog, certificate, configuration.json).") var data: String?
    @Option(help: "Configuration file (default <data>/configuration.json).") var configuration: String?
    @Flag(help: "Without TLS (only for testing on your own network).") var withoutTls = false
    @Flag(help: "Do not announce via Bonjour.") var withoutBonjour = false
    @Option(help: "Own certificate (PEM) instead of the self-signed one.") var certificate: String?
    @Option(help: "Key for the own certificate (PEM).") var key: String?
    @Option(help: "Read-ahead per stream in MiB.") var readAheadMib: Int?
    @Option(help: "Log level: trace, debug, info, notice, warning, error.") var logLevel: String?
    @Option(help: "Display name in /server (default: host name).") var name: String?

    func run() async throws {
        // Write line by line, also to a file or to journald (otherwise the fingerprint sticks in the buffer).
        StandardOutput.lineByLine()
        let dataDirectory = Posix.absolute(data ?? Configuration.standardDataDirectory())
        // Before creating: the old state (/var/lib/<LegacyV1.productId>, ~/.<LegacyV1.productId>) moves to the new default folder (Move.swift)
        // One server per data directory; `restore` checks the same lock. The descriptor stays
        // open until the process ends. Taken before anything is moved or renamed: a running server keeps its files.
        try Certificate.createDirectoryOn(dataDirectory)
        guard Backup.lock(dataDirectory) != nil else {
            throw Backup.Problem.no("Another server is already running with \(dataDirectory) (lock \(Backup.lockFile))")
        }
        let move = Move.beforeStart(dataDirectory)
        let filePath = Configuration.withOldPlace(configuration.map(Posix.absolute) ?? dataDirectory + "/" + Configuration.filename)
        var k = try Configuration.readFile(filePath) ?? Configuration()
        if !sources.isEmpty { k.sources = sources }
        k.sources = k.sources.map(Posix.absolute)
        if let address { k.address = address }
        if let port { k.port = port }
        if withoutTls { k.tls = false }
        if withoutBonjour { k.bonjour = false }
        if let certificate { k.certificate = Posix.absolute(certificate) }
        if let key { k.key = Posix.absolute(key) }
        if let readAheadMib { k.readAheadMiB = readAheadMib }
        if let logLevel { k.logLevel = logLevel }
        if let name { k.name = name }
        try k.check()

        let level = Logger.Level(rawValue: k.logLevel) ?? .info
        let journal = JournalLogHandler.active
        LoggingSystem.bootstrap { name in
            if journal { return JournalLogHandler(label: name, logLevel: level) }
            var h = StreamLogHandler.standardError(label: name)
            h.logLevel = level
            return CountingLogHandler(h, label: name)   // only counts the bytes (cinevia_write_bytes_total{target="log"})
        }
        let logger = Logger(label: Product.identifier)
        logger.info("\(Product.name) \(Product.version), data in \(dataDirectory)")
        if let move { logger.notice("\(move)") }
        if Probe.active { logger.warning("Approval probe build: keys, platform and version can come from the environment; never ship") }
        // Sources from the configuration and from `POST /sources` (sources.json in the data directory)
        let sourceManagement = SourceManagement(configured: k.sources, dataDirectory: dataDirectory)
        let catalog = try Catalog(path: dataDirectory + "/catalog.sqlite")
        catalog.logger = logger
        if let s = catalog.newerSchema {
            logger.error("The catalog comes from a newer version (schema \(s), this one knows \(Catalog.schemaVersion)); left as it is, install that version again")
        }
        if sourceManagement.damaged {
            let recovered = sourceManagement.recover(try catalog.knownSources())
            logger.error("\(sourceManagement.file) is damaged. Sources taken from the catalog: \(recovered.isEmpty ? "none" : recovered.joined(separator: ", ")). Please check them under Sources; the damaged file is kept as sources.json.damaged at the next change")
        }
        if sourceManagement.paths.isEmpty {
            logger.notice("No source yet: set one up in the browser at /web/ (or --source <folder>)")
        }
        catalog.sidecarsOn = k.sidecars
        catalog.secondLookSeconds = 2
        catalog.doubleRepairOn = k.doubleRepair
        catalog.doubleRepairProbe = k.doubleRepairProbe
        catalog.integrityOn = k.integrityCheck
        // Repair already ran with the old state: remove foreign technical data (only the catalog; the sidecars next to the
        // missing files stay until their titles change, otherwise the runtimes of the old ones would be lost)
        do { try catalog.foreignTechFollowUp() } catch { logger.warning("Follow-up repair of false duplicates: \(error)") }
        catalog.linksAfterOutside = k.linksAfterOutside
        catalog.linkLocked = sourceManagement.locked
        catalog.conversionNightWindow = k.conversionNightWindow.flatMap(NightWindow.init)
        catalog.subtitleLanguages = k.subtitleLanguages.compactMap(LanguageCode.normalize)
        catalog.conversionOrder = k.conversionOrder
        if let b = PartialConfiguration.inventoryList(k) {
            do {
                catalog.existing = try Match.Inventory.readFile(text: try Certificate.readText(b))
                logger.info("Inventory list \(b): \(catalog.existing?.items.count ?? 0) items")
            } catch { logger.warning("Inventory list \(b) not read: \(error)") }
        }
        let events = Events()
        catalog.events = events
        let sources = sourceManagement.sources
        // First ingest: with an empty catalog before listening (otherwise clients would see an empty
        // server), otherwise afterwards in the background. Finding on the Pi (server session 17): under load and with
        // re-reading of technical data, the ingest before listening took 60 s, and the server was gone that long.
        catalog.sourcesSet(sources)
        // Count background reads from the first ingest on; throttle only once there are streams (below). Reads run
        // on low-priority threads (server session 43, Background.swift)
        let backdrop = Background.shared
        logger.info("Background: \(backdrop.description)")
        catalog.readThrottle = ReadThrottle(backdrop: backdrop)
        // Scans from an earlier run ended with it
        try catalog.openScansStop(now: Posix.now)
        // Converter results that were renamed but not recorded before an outage (before the ingest)
        await catalog.resultsCatchUp(now: Posix.now)
        let laterIngest = try catalog.filesCount() > 0
        // Self-protection: space in the data folder and for the backups (docs/server.md "Self-protection")
        let backupFolder = k.backupFolder.map(Posix.absolute) ?? dataDirectory + "/backups"
        let spaceWatch = SpaceWatch(folder: [.init(path: dataDirectory, reason: .spaceLow), .init(path: backupFolder, reason: .backupSpaceLow)],
                                    atLeast: Int64(k.spaceAtLeastMb) << 20)
        for w in spaceWatch.check() { logger.error("\(spaceWatch.message(w))") }
        catalog.spaceLow = { spaceWatch.shortage(.spaceLow) }
        let firstIngest: @Sendable () async -> Void = {
            guard !spaceWatch.isTight(.spaceLow) else { logger.error("Ingest skipped: space low in the data folder"); return }
            let start = RequestLimit.clock()
            do {
                let e = try await catalog.ingest(sourceManagement.sources)
                logger.info("Catalog: \(e.total) files (\(e.new) new, \(e.changed) changed, \(e.removed) removed, technical data read for \(e.techRead)), \(e.titleNew) new titles, \(e.titleRemoved) removed, of which \(e.merged) merged into duplicates, \(Int(RequestLimit.clock() - start)) s")
            } catch { logger.error("Ingest: \(error)") }
            do { try await catalog.matchFollowUp() } catch { logger.error("Match: \(error)") }
        }
        if !laterIngest { await firstIngest() }

        let access = try AccessGrant(path: dataDirectory + "/access.sqlite")
        // Lists belong to profiles; remove items of profiles that no longer exist
        let accounts = Set(try catalog.profiles().map(\.account))
        if let n = try? catalog.listKeep(accounts: accounts), n > 0 { logger.info("Lists: removed \(n) items of removed profiles") }
        let open = try !access.setUp(now: Posix.now)

        var tls: NIOSSLContextBox?
        var fingerprint: String?, keyFingerprint: String?
        if k.tls {
            let m = try Certificate.load(directory: dataDirectory + "/tls", certificate: k.certificate,
                                         key: k.key, hostname: Posix.hostname)
            if m.newGenerated { logger.notice("Generated a new self-signed certificate") }
            // To stdout, so it is visible during pairing even without the log.
            print("TLS fingerprint (SHA-256): \(m.fingerprint)")
            print("Key ID (SPKI SHA-256): \(m.keyId)")
            fingerprint = m.fingerprint
            keyFingerprint = m.keyId
            tls = NIOSSLContextBox(context: try Server.tlsContext(m))
            let own = k.certificate != nil && k.key != nil
            logger.info("TLS certificate valid until \(TimeFormat.iso(m.validUntil))\(own ? " (own)" : "")")
            if let h = Certificate.flowHint(m, own: own) { h.failure ? logger.error("\(h.text)") : logger.warning("\(h.text)") }
        }

        let group = MultiThreadedEventLoopGroup.singleton
        let pool = NIOThreadPool(numberOfThreads: max(4, NIOCore.System.coreCount * 2))
        pool.start()
        let pairings = Pairings()
        var services = Services(catalog: catalog, access: access, pairings: pairings, pool: pool, logger: logger,
                              blockSize: k.blockKiB * 1024, readAhead: k.readAheadMiB * 1024 * 1024,
                              name: k.name ?? Posix.hostname, fingerprint: fingerprint,
                              keyFingerprint: keyFingerprint, pairingOpen: k.pairingOpen,
                              events: events)
        services.cors = Cors(origins: k.corsOrigins)
        // For `pairing` and `web-link` on the command line (PlaceKey.swift), new on every start
        do {
            services.placeKey = try PlaceKey.create(dataDirectory, address: PlaceKey.address(tls: k.tls, computer: k.address, port: k.port))
        } catch {
            logger.warning("Key for the command line not written (\(error)); pairing and web-link will not work")
        }
        // Bitmap subtitles from disc images and transport streams (one pass, then from disk)
        services.subtitles = Subtitle.Store(folder: dataDirectory + "/subtitles")
        let measuredValues = services.measuredValues
        if !laterIngest { measuredValues.catalogIsReady() }
        // After the arguments: settings.json (PATCH /settings) takes precedence over configuration.json
        let settings = SettingsStore(configuration: k, fromFile: Configuration.key(filePath),
                                               path: dataDirectory + "/settings.json", catalog: catalog,
                                               data: dataDirectory)
        services.settings = settings
        if let o = settings.backupTarget.folder { spaceWatch.redirect(.backupSpaceLow, after: o) }
        if let w = Backup.remark(data: dataDirectory) {
            settings.backupRestored.withLockedValue { $0 = w }
            logger.info("Restored on \(w.at) from the backup of \(w.snapshot) (\(w.version))")
        }
        if let g = Backup.checkedRead(data: dataDirectory) {
            settings.backupChecked.withLockedValue { $0 = g }
            if g.result != BackupChecked.ok { logger.warning("Last backup check (\(g.at), snapshot \(g.snapshot)): \(g.finding ?? g.result)") }
        }
        services.sourceManagement = sourceManagement
        services.setupSearchPlaces = k.setupSearchPlaces
        let eCurrent = settings.readFile()
        if eCurrent.origin.values.contains("api") {
            let text = RequestHandler.settingsText(eCurrent, eCurrent.origin.filter { $0.value == "api" }.keys.sorted())
            logger.info("Settings from settings.json (take precedence over configuration.json): \(text)")
        }
        let streams = services
        catalog.readThrottle?.streamRunning { streams.streamRunning() }
        catalog.readThrottle?.playbackRunning { streams.playbackRunning() }
        // While an HLS stream is warming up, background reading pauses completely (HLS/HLS+Warmup.swift)
        let warmup = services.warmup
        catalog.readThrottle?.warmupActive { warmup.active() }
        // High load from other programs: throttle the background harder, let the backup wait
        services.loadPressure = LoadPressure.linux(cores: NIOCore.System.coreCount) { s in
            let like = LoadPressure.text(s, cores: NIOCore.System.coreCount)
            if s.high { logger.notice("High load from other programs (\(like)): background reading throttled (16 MiB/s without a stream, 2 MiB/s with one), backup waits") }
            else { logger.notice("Load back to normal (\(like)) after \(Int(s.secondsHigh)) s of high load since the start") }
        }
        if let pressure = services.loadPressure { catalog.readThrottle?.lastHigh { pressure.high() } }
        let pressureBackup = services.loadPressure
        let lastHighBackup: (@Sendable () -> Bool)? = if let pressureBackup { { pressureBackup.high() } } else { nil }
        WriteCounter.shared.dataDirectory(dataDirectory)
        services.audit = Audit(path: dataDirectory + "/audit.jsonl",
                              limits: Audit.Limits(days: k.auditDays, bytes: Int64(k.auditMegabyte) << 20))
        catalog.audit = services.audit
        services.spaceWatch = spaceWatch
        // If the marker was still there, the previous run ended without a clean shutdown (crash, watchdog, power)
        if let old = CrashMarker.set(dataDirectory, now: Posix.now) {
            logger.warning("The previous run (\(old)) ended without a clean shutdown; restart")
            services.audit.writeFile("restart_after_crash", from: "server", "previous run \(old) without a clean shutdown")
            services.crashBefore = true
        }
        services.tokenRuntime = k.tokenRuntimeDays.map { Int64($0) * 86400 }
        if k.requestsPerSecond > 0 {
            services.requestLimit = RequestLimit(perSecond: k.requestsPerSecond, peak: k.requestsPeak)
        }
        services.connections = Connections(perClient: k.connectionsPerClient, total: k.connectionsTotal,
                                            idle: k.idleSeconds > 0 ? .seconds(Int64(k.idleSeconds)) : nil)
        services.webFolder = Web.folder(configured: k.webFolder, dataDirectory: dataDirectory,
                                       program: CommandLine.arguments.first ?? "")
        if let w = services.webFolder { logger.info("Web client at /web/ from \(w)") }
        else if let w = k.webFolder { logger.warning("webFolder \(w) is not a folder, /web/ off") }
        var lookup: Lookup?
        if k.lookup {
            do {
                let store = try Store(directory: dataDirectory)
                if let contact = k.lookupContact?.withoutBorder(" "), !contact.isEmpty { Fetch.contact = contact }
                let a = Lookup(store: store, tmdbKey: settings.tmdbKey)
                lookup = a
                services.store = store
                services.lookup = a
                logger.info("Lookup with Wikidata\(a.tmdbKey == nil ? "" : " and TMDB") on, User-Agent \(Fetch.identifier)")
                // TMDB on or off via PATCH /settings (server session 65): applies from the next lookup on
                settings.onTmdb.withLockedValue {
                    $0 = { s in
                        let before = a.tmdbKey != nil
                        a.tmdbSet(s)
                        if before != (s != nil) { logger.notice("TMDB in lookup \(s == nil ? "off" : "on"); applies from the next ingest on") }
                    }
                }
            } catch { logger.warning("Lookup off: \(error)") }
        }
        // Self-update: approval list in the night window, install on request (docs/operations.md)
        let auditUpdate = services.audit
        var environmentUpdate = Updater.Environment(
            channel: k.updateChannel, folder: dataDirectory + "/update",
            program: Posix.absolute(Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""), webFolder: services.webFolder)
        environmentUpdate.channelFingerprint = k.updateChannelFingerprint
        environmentUpdate.channelCA = k.updateChannelCA
        // Viewers first: install waits for the streams to end and announces the restart to everyone
        environmentUpdate.streamRunning = { streams.streamRunning() }
        environmentUpdate.announce = { a in events.announce(a) }
        environmentUpdate.callOff = { events.callOff() }
        // Planned restart after the swap (method self under systemd, exit with 75): as with SIGTERM, first save the
        // pending playback positions and remove the crash marker, otherwise the new version reports
        // "restarted after crash" (seen in the approval probe, server session 42)
        let catalogBeforeRestart = catalog
        environmentUpdate.restart = {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                _ = try? catalogBeforeRestart.progressSave()
                CrashMarker.removeItem(dataDirectory)
                Posix.end(75)
            }
        }
        let updater = Updater(
            environmentUpdate,
            logger: logger,
            report: { s in if case let .object(o)? = try? JSONValue.off(s) { _ = events.sendMessage(.updateChanged, o) } },
            proto: { kind, from, text in auditUpdate.writeFile(kind, from: from, text) })
        services.updater = updater
        if k.updateChannel.isEmpty { logger.info("Update channel off") }
        else { logger.info("Update channel \(k.updateChannel), method \(updater.method.rawValue), state \(updater.snapshot.state.rawValue)") }
        group.next().scheduleRepeatedTask(initialDelay: .seconds(90), delay: .seconds(60)) { _ in
            Task { await updater.tick() }
        }
        // diagnose / create_report (task 77): situation at the time of the call
        let started = Posix.now, diagnosisK = k, diagnosisConf = filePath, diagnosisData = dataDirectory
        let diagnosisBackup = backupFolder
        let diagnosisSituation: @Sendable () async -> Diagnosis.Situation = {
            Diagnosis.Situation(dataDirectory: diagnosisData, configuration: diagnosisK, configurationFile: diagnosisConf,
                          sources: sourceManagement.sources.map(\.path),
                          backupFolder: settings.backupFolder.withLockedValue { $0 } ?? diagnosisBackup,
                          runningSince: started, setUp: (try? access.setUp(now: Posix.now)) ?? nil,
                          pairings: pairings.waiting(now: Posix.now).map {
                              Diagnosis.WaitingPairing(device: "\"\($0.deviceName)\" (\($0.deviceKind))", rest: max(0, $0.validUntil - Posix.now))
                          })
        }
        services.mcp = MCPIntegration.transport(catalog: catalog, access: access, pool: pool, events: events, logger: logger,
                                             settings: settings, audit: services.audit, updater: updater,
                                             diagnosisSituation: diagnosisSituation, pairings: k.mcpPairing ? pairings : nil,
                                             fingerprint: fingerprint, control: services.control,
                                             machine: { [services] in services.machineStatus(address: nil) })
        Backup.dailyStart(data: dataDirectory, folder: backupFolder, configuration: filePath, keep: k.backupKeep, settings: settings,
                                  catalog: catalog, audit: services.audit, logger: logger, space: spaceWatch,
                                  streamRunning: { streams.streamRunning() }, lastHigh: lastHighBackup,
                                  backdrop: backdrop, streamWho: { streams.streamWho() })
        let auditSpace = services.audit
        // Recognize subtitles automatically at night (server session 59): every 5 minutes, in the window and with a converter
        let planCatalog = catalog
        group.next().scheduleRepeatedTask(initialDelay: .seconds(120), delay: .seconds(300)) { _ in
            pool.submit { _ in
                do {
                    let (new, failure) = try planCatalog.subtitlePlan(now: Posix.now)
                    if !new.isEmpty {
                        logger.info("Subtitles at night: created \(new.count) jobs (\(new.map { "\($0.id) \($0.fileId ?? "?") track \($0.parameter?["track"]?.whole ?? 0) \($0.parameter?["language"]?.text ?? "")" }.joined(separator: ", ")))")
                        auditSpace.writeFile("subtitle_automatic", from: "server", "\(new.count) created: \(new.map(\.id).joined(separator: ", "))")
                    }
                    for f in failure { logger.warning("Subtitles at night: \(f)") }
                } catch { logger.warning("Subtitles at night: \(error)") }
            }
        }
        // Companion audio queue (server task 70): every minute, only one job at a time, not during playback
        catalog.playbackRunning = { streams.streamRunning() }
        // The check for damaged files only makes way for people: a converter fetches movies for hours
        catalog.someoneWatching = { streams.playbackRunning() }
        let companionAudioReason = NIOLockedValueBox<String?>(nil)
        group.next().scheduleRepeatedTask(initialDelay: .seconds(100), delay: .seconds(60)) { _ in
            Task {
                let (new, reason) = await planCatalog.companionAudioPlan(now: Posix.now, playback: streams.streamRunning())
                if let new {
                    logger.info("Companion audio: created \(new.id) for \(new.fileId ?? "?") (tracks \(new.parameter?["tracks"]?.list?.compactMap(\.whole).map(String.init).joined(separator: ", ") ?? "?"))")
                    auditSpace.writeFile("companion_audio_automatic", from: "server", "\(new.id) \(new.fileId ?? "?")")
                }
                // log each reason only once, not every minute
                if companionAudioReason.withLockedValue({ old in defer { old = reason }; return old != reason }), let reason {
                    logger.notice("Companion audio queue stalled: \(reason)")
                }
            }
        }
        // Places the disc could not be read: one run at a time, starts again a minute after the last one ended or paused
        if k.integrityCheck {
            group.next().scheduleRepeatedTask(initialDelay: .seconds(180), delay: .seconds(60)) { _ in
                Task.detached(priority: .background) { await planCatalog.integrityRunAll() }
            }
        } else { logger.info("Check for damaged files off") }
        // Stills as backdrops (server session 73): in the same window, each step after the subtitles
        let backgroundWithout = NIOLockedValueBox<Set<Int64>>([])
        group.next().scheduleRepeatedTask(initialDelay: .seconds(150), delay: .seconds(300)) { _ in
            Task {
                do {
                    let (new, failure) = try await planCatalog.backgroundPlan(now: Posix.now, without: backgroundWithout.withLockedValue { $0 })
                    if !new.isEmpty {
                        logger.info("Stills at night: created \(new.count) jobs (\(new.map { "\($0.id) \($0.titleId ?? "?") \($0.fileId ?? "?")" }.joined(separator: ", ")))")
                        auditSpace.writeFile("background_automatic", from: "server", "\(new.count) created: \(new.map(\.id).joined(separator: ", "))")
                    }
                    backgroundWithout.withLockedValue { o in for f in failure { o.insert(f.title) } }
                    for f in failure { logger.notice("Still for \(Catalog.titleId(f.title)) not possible: \(f.reason)") }
                } catch { logger.warning("Stills at night: \(error)") }
            }
        }
        logger.info("Subtitles at night: \(catalog.db.withLock { catalog.subtitleAutomatic } ? "on" : "off"), languages \(catalog.subtitleLanguages.joined(separator: ", ")), window \(catalog.conversionNightWindow?.text ?? Catalog.subtitleWindowStandard)")
        // Sparing the SD card (server session 42): write playback positions in batches, keep the audit log within limits
        catalog.progressSaveSeconds = Double(k.progressSaveSeconds)
        let saveCatalog = catalog
        group.next().scheduleRepeatedTask(initialDelay: .seconds(15), delay: .seconds(15)) { _ in
            pool.submit { _ in
                do { try saveCatalog.progressSave(ifDue: true) } catch { logger.warning("Saving playback positions: \(error)") }
            }
        }
        group.next().scheduleRepeatedTask(initialDelay: .hours(1), delay: .hours(1)) { _ in pool.submit { _ in auditSpace.cleanup() } }
        // Tokens revoked by another process (`token revoke`): end their running connections too
        let openChannels = services.openChannels
        group.next().scheduleRepeatedTask(initialDelay: .seconds(10), delay: .seconds(10)) { _ in
            pool.submit { _ in
                do { try openChannels.closeRevoked { try access.existing($0) } } catch { logger.warning("Checking open connections: \(error)") }
            }
        }
        // Adopt the WAL of the three databases hourly (Database.walAdopt): keeps it small even if a
        // writer misses the automatic checkpoint
        let walDatabases = [catalog.db, access.db] + (services.store.map { [$0.db] } ?? [])
        group.next().scheduleRepeatedTask(initialDelay: .minutes(10), delay: .hours(1)) { _ in
            pool.submit { _ in for d in walDatabases { d.walAdopt() } }
        }
        logger.info("Audit log at most \(k.auditDays) days and \(k.auditMegabyte) MB; playback positions batched every \(k.progressSaveSeconds) s")
        group.next().scheduleRepeatedTask(initialDelay: .seconds(60), delay: .seconds(60)) { _ in
            for w in spaceWatch.check() {
                if w.tight { logger.error("\(spaceWatch.message(w))") } else { logger.notice("\(spaceWatch.message(w))") }
                auditSpace.writeFile(w.tight ? "space_low" : "space_available", from: "server", spaceWatch.message(w))
            }
        }
        if let z = eCurrent.backupDaily {
            logger.info("Backup daily at \(z) to \(eCurrent.backupFolder ?? backupFolder), \(eCurrent.backupKeep ?? k.backupKeep) snapshots")
        }
        let tlsCurrent = tls.map { TLSContext($0.context) }
        // Clear caches after 5 min without access (docs/server.md "Memory")
        let memoryServices = services
        group.next().scheduleRepeatedTask(initialDelay: .seconds(Memory.checkTick), delay: .seconds(Memory.checkTick)) { _ in
            Task {
                let freeSpace = await memoryServices.idleApprove()
                if freeSpace > 0 { logger.info("Memory: caches cleared after idle, \(freeSpace / 1024) KiB") }
            }
        }
        let channel = try await Server.start(address: k.address, port: k.port, services: services, tls: tls?.context, group: group,
                                             tlsCurrent: tlsCurrent)
        // Access from the internet: own port, own connection limits; a failure here does not stop the server at home
        var away = services
        away.connections = .awayDefault()
        if k.awayMbits > 0 { away.uploadLimit = UploadLimit(mbits: k.awayMbits) }
        let awayServices = away, awayAddress = k.address
        var awayOpen: AwayAccess.Open?
        if let context = tls?.context {
            awayOpen = { port, door in
                try await Server.start(address: awayAddress, port: port, services: awayServices, tls: context, group: group,
                                       tlsCurrent: tlsCurrent, entrance: .away, door: door)
            }
        }
        await services.away.start(configuration: k, path: dataDirectory + "/away.json", logger: logger, open: awayOpen)
        // Certificate in operation: check twice a day, renew the self-signed one with the same key
        // (30 days before expiry), only warn for own certificates
        if let tlsCurrent {
            let tlsDirectory = dataDirectory + "/tls", zPath = k.certificate, sPath = k.key
            group.next().scheduleRepeatedTask(initialDelay: .hours(12), delay: .hours(12)) { _ in
                do {
                    let m = try Certificate.load(directory: tlsDirectory, certificate: zPath, key: sPath, hostname: Posix.hostname)
                    if m.newGenerated {
                        tlsCurrent.swap(try Server.tlsContext(m))
                        logger.notice("TLS certificate renewed, valid until \(TimeFormat.iso(m.validUntil)); key ID unchanged \(m.keyId)")
                    }
                    if let h = Certificate.flowHint(m, own: zPath != nil && sPath != nil) { h.failure ? logger.error("\(h.text)") : logger.warning("\(h.text)") }
                } catch {
                    logger.error("Checking TLS certificate: \(error)")
                }
            }
        }
        let schema = k.tls ? "https" : "http"
        print("\(Product.name) running: \(schema)://\(Posix.hostname):\(channel.localAddress?.port ?? k.port)/api/\(Product.apiVersion)/server")
        if open {
            logger.notice("Not set up yet: open \(schema)://\(Posix.hostname).local:\(channel.localAddress?.port ?? k.port)/web/ in the browser (from your own network). Or on the machine: sudo \(Product.identifier)-server web-link (one-time link for the browser); codes of waiting devices: sudo \(Product.identifier)-server pairing")
        }

        var bonjour: MDNSResponder?
        if k.bonjour {
            let txt = Announcement.txt(name: services.name, tls: k.tls, fingerprint: keyFingerprint,
                                       serverId: services.access.serverId)
            let r = MDNSResponder(announcement: Announcement(name: services.name, computer: Posix.hostname,
                                                             port: UInt16(channel.localAddress?.port ?? k.port), txt: txt), logger: logger)
            do { try await r.start(group: group); bonjour = r } catch {
                logger.warning("Bonjour not started (\(error)); the server is reachable via its address")
            }
        }
        // SIGTERM (systemd, launchd) and SIGINT: send the Bonjour goodbye, then exit. The database
        // needs no cleanup (SQLite in WAL mode).
        let signals = Posix.onEndSignal { [bonjour] s in
            logger.notice("Signal \(s), exiting")
            Systemd.report("STOPPING=1")
            // pending playback positions go into the database before exit
            if let n = try? saveCatalog.progressSave(), n > 0 { logger.info("Saved \(n) playback positions") }
            CrashMarker.removeItem(dataDirectory)
            let done = DispatchSemaphore(value: 0)
            Task { await bonjour?.stop(); done.signal() }
            _ = done.wait(timeout: .now() + 2)
        }
        defer { signals.forEach { $0.cancel() } }

        // systemd (Type=notify): ready, then periodic watchdog as long as event loops and database respond
        Systemd.report("READY=1\n" + Systemd.ready)
        if let w = Systemd.watchdogSeconds() {
            let tick = max(1, w / 3)
            let loops: [@Sendable (@escaping @Sendable () -> Void) -> Void] = group.makeIterator().map { el in { f in el.execute(f) } }
            logger.info("Watchdog: a keep-alive to systemd every \(Int(tick)) s (WatchdogSec \(Int(w)) s)")
            Task.detached {
                var reported = false
                while true {
                    try? await Task.sleep(nanoseconds: UInt64(tick * 1e9))
                    let l = await Liveness.check(loops: loops, database: { _ = catalog.sourcesPaths() }, timeLimit: tick)
                    if l.ok { Systemd.report("WATCHDOG=1"); reported = false }
                    else if !reported { logger.critical("Watchdog: \(l.attached.joined(separator: ", ")) not responding; no keep-alive, systemd will restart"); reported = true }
                }
            }
        }

        // Ingest on schedule and on changes in the sources (observer), then the lookup,
        // all in sequence in one task
        var distance = k.ingestAllSeconds
        let trigger = Trigger()
        // New or removed source (POST/DELETE /sources): catalog immediately, ingest via the trigger
        // (new source: only it; removed: all, so its files disappear)
        sourceManagement.onChange { all, path in
            catalog.sourcesSet(all)
            Task { await trigger.report(Set(path.map { [$0] } ?? [])) }
        }
        var observer: Observer?
        if k.ingestAfterIdleSeconds > 0 {
            if let b = Observer(idle: Int64(k.ingestAfterIdleSeconds), logger: logger) {
                b.followed = { catalog.followedFolder }
                b.notObservable = { l in catalog.db.withLock { catalog.notObservable = l } }
                b.equalize(sources)
                b.start(report: { q in catalog.triggered(q); Task { await trigger.report(q) } }, growing: { paths in
                    do { try catalog.growingReported(paths) } catch { logger.warning("Copy in progress: \(error)") }
                })
                logger.info("Observer: \(b.count) folders, ingest after \(k.ingestAfterIdleSeconds) s of quiet")
                catalog.pending = { [weak b] q, d in b?.pending(source: q, file: d) }
                observer = b
            } else { logger.warning("Observer not available (\(errno)), ingest only on schedule") }
        }
        // Without a schedule a network drive would never be re-read: then the default interval applies there
        let network = observer?.network ?? sources.compactMap { q in Drive.Checker().network(q.path).map { (path: q.path, type: $0) } }
        if distance <= 0, !network.isEmpty {
            distance = Configuration().ingestAllSeconds
            logger.warning("ingestAllSeconds is 0, but \(network.map(\.path).joined(separator: ", ")) is on a network drive: ingest every \(distance) s")
        }
        _ = Task.detached { [lookup, observer] in
            if laterIngest {
                logger.info("Ingesting the sources in the background; until then the catalog from the last run applies")
                await firstIngest()
                measuredValues.catalogIsReady()
            }
            if let lookup { await catalog.lookUp(lookup); await catalog.logosCatchUp(lookup) }
            // Without schedule and observer the loop only waits for new sources (POST /sources)
            while true {
                let changed = await trigger.waitFor(seconds: distance)
                // Disk full: do not ingest (the catalog writes) until there is space again; the schedule keeps trying
                if spaceWatch.isTight(.spaceLow) { logger.warning("Ingest skipped: space low in the data folder"); continue }
                let sources = sourceManagement.sources
                let only = changed.map { g in sources.filter { g.contains($0.path) } } ?? []
                do {
                    var e = Catalog.Ingest()
                    if only.isEmpty { e = try await catalog.ingest(sources) }
                    else {
                        logger.info("Change in \(only.map(\.name).joined(separator: ", ")), ingesting")
                        for q in only { e = e + (try await catalog.ingest(sources, only: q)) }
                    }
                    if e.new + e.changed + e.removed > 0 {
                        let location = only.isEmpty ? "" : " (" + only.map(\.name).joined(separator: ", ") + ")"
                        logger.info("Catalog\(location): \(e.total) files (\(e.new) new, \(e.changed) changed, \(e.removed) removed, technical data read for \(e.techRead)), \(e.titleNew) new titles, \(e.titleRemoved) removed")
                    }
                } catch { logger.error("Ingest: \(error)") }
                observer?.equalize(sources)
                if let lookup { await catalog.lookUp(lookup); await catalog.logosCatchUp(lookup) }
            }
        }
        try await channel.closeFuture.get()
        await bonjour?.stop()
    }
}

/// Manage tokens on the machine (without a running server; writes directly to access.sqlite).
/// This creates the first token with `manage`: pairing only grants read, play, control.
struct TokenCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "token", abstract: "Create, list, revoke tokens.",
        subcommands: [Create.self, Listing.self, Revoke.self], defaultSubcommand: Listing.self)

    struct Place: ParsableArguments {
        @Option(help: "Data directory of the server.") var data: String?
        func access() throws -> AccessGrant {
            let v = Posix.absolute(data ?? Configuration.standardDataDirectory())
            try Move.report(v)
            try Certificate.createDirectoryOn(v)
            return try AccessGrant(path: v + "/access.sqlite")
        }
    }

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a token; the secret appears only here.")
        @OptionGroup var place: Place
        @Option(help: "Name, e.g. \"Claude Code\".") var name: String
        @Option(help: "Permissions, comma-separated: \(Permission.allCases.map(\.rawValue).joined(separator: ",")).") var permissions: String
        @Option(help: "Valid until (RFC 3339), otherwise unlimited.") var validUntil: String?
        @Flag(help: "Also valid on the away port (from the internet), there with read and play at most.") var away = false

        func run() async throws {
            guard let r = Permission.list(permissions), !r.isEmpty else { throw ValidationError("Unknown permission in \"\(permissions)\"") }
            var to: Int64?
            if let validUntil {
                guard let z = TimeFormat.fromISO(validUntil), z > Posix.now else { throw ValidationError("--valid-until: a point in time in the future per RFC 3339") }
                to = z
            }
            let (t, secret) = try place.access().create(name: name, permissions: r, validUntil: to, away: away, now: Posix.now)
            print("\(t.id) \(t.name): \(t.permissions.map(\.rawValue).joined(separator: ","))\(away ? ", also away" : "")")
            print(secret)
        }
    }

    struct Listing: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List tokens without the secret.")
        @OptionGroup var place: Place

        func run() async throws {
            for t in try place.access().tokens() {
                let rest = [t.device.map { "ger-\($0)" }, t.lastUsed.map { "last " + TimeFormat.iso($0) },
                            t.validUntil.map { "until " + TimeFormat.iso($0) }, t.away ? "also away" : nil].compactMap { $0 }
                print("\(t.id)\t\(t.name)\t\(t.permissions.map(\.rawValue).joined(separator: ","))\t\(rest.joined(separator: ", "))")
            }
        }
    }

    struct Revoke: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "revoke", abstract: "Revoke a token.")
        @OptionGroup var place: Place
        @Argument(help: "Token ID, e.g. tok-3.") var id: String

        func run() async throws {
            guard let n = AccessGrant.number(id, prefix: "tok-"), try place.access().revoke(number: n) else {
                throw ValidationError("Token \(id) does not exist")
            }
            print("\(id) revoked; a running server ends its connections within 10 seconds")
        }
    }
}

import NIOSSL
struct NIOSSLContextBox: Sendable { let context: NIOSSLContext }

/// Inspect a disc image (spike 2): file system, directory tree, sections.
struct DiscImageCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "disc-image", abstract: "Inspect a disc image (.iso/.img).")

    @Argument(help: "Path to the disc image.") var file: String
    @Option(help: "Only show this path in the disc image, e.g. /BDMV/PLAYLIST.") var path: String = "/"
    @Flag(help: "Show the sections (extents) of each file.") var sections = false
    @Flag(help: "Check strictly (tag locations, partition bounds).") var strict = false

    func run() async throws {
        let start = Timekeeper.now
        let fs = try await DiscImage.openFile(LocalFile(path: file), strict: strict)
        if let u = fs as? UDF { print(u.description) } else { print(fs.kind.rawValue) }
        print("Label: \(fs.label)")
        let root = try await fs.item(path: path)
        let all = root.isDirectory ? try await fs.all(fromPoint: root, path: path == "/" ? "" : path) : [(path, root)]
        for (p, e) in all {
            let size = e.isDirectory ? "" : " \(e.size)"
            let parts = e.extents > 1 || e.sections.count > 1 ? " [\(e.extents) extents, \(e.sections.count) sections]" : ""
            print("\(e.isDirectory ? "d" : "-") \(p)\(size)\(parts)")
            if sections && !e.isDirectory {
                for a in e.sections { print("    \(a.position.map(String.init) ?? "gap") +\(a.length)") }
            }
        }
        let files = all.filter { !$0.1.isDirectory }
        print("\(files.count) files, \(all.count - files.count) directories, \(files.reduce(UInt64(0)) { $0 + $1.1.size }) Bytes; \(Timekeeper.ms(since: start)) ms")
        try await bluray(fs)
        try await dvd(fs)
    }

    /// For DVDs: titles from the IFO files, main movie (longest title).
    func dvd(_ fs: any Filesystem) async throws {
        let start = Timekeeper.now
        let disc: DVDDisc
        do { disc = try await DVDDisc.open(try await DiscImageFiles.openFile(fs)) } catch DVDError.noVideoTS { return }
        print("DVD: \(disc.title.count) titles")
        for t in disc.title {
            let v = t.video
            let audio = t.audio.map { "\($0.format.rawValue)/\($0.channels)ch:\($0.language ?? "?")@0x\(String($0.identifier, radix: 16))" }.joined(separator: " ")
            let ut = t.subtitles.map { "\($0.language ?? "?")@0x\(String($0.identifier, radix: 16))" }.joined(separator: " ")
            print("  \(t.name) VTS \(t.titleRecord).\(t.numberInTitleRecord) \(Self.duration(Nanoseconds(t.duration * 1_000_000_000))) \(t.chapters) chapters, \(t.angle) angles, \(t.bytes) bytes; MPEG-\(v.mpeg) \(v.width)x\(v.height) \(v.norm.rawValue) \(v.aspectRatio); audio \(audio); subtitles \(ut)")
        }
        if let h = disc.mainTitle {
            print("Main movie: \(h.name), \(Self.duration(Nanoseconds(h.duration * 1_000_000_000))), \(h.chapters) chapters")
            print("Chapters: " + h.chapterStarts.map { Self.duration(Nanoseconds($0 * 1_000_000_000)) }.joined(separator: " "))
        }
        print("Titles in \(Timekeeper.ms(since: start)) ms")
    }

    /// For Blu-rays: evaluate the playlists and name the main movie (longest playlist).
    func bluray(_ fs: any Filesystem) async throws {
        let start = Timekeeper.now
        let disc: BlurayDisc
        do { disc = try await BlurayDisc.open(try await DiscImageFiles.openFile(fs)) } catch BlurayError.noBDMV { return }
        print("Blu-ray: \(disc.playlists.count) Playlists")
        for p in disc.playlists {
            let clips = p.items.map(\.clip).joined(separator: "+")
            let unique = p.uniqueDuration == p.duration ? "" : " (without repeats \(Self.duration(p.uniqueDuration)))"
            print("  \(p.name) \(Self.duration(p.duration))\(unique) \(p.chapters.count) chapters, \(p.items.count) PlayItems (\(clips))")
        }
        guard let h = disc.mainPlaylist else { return print("Main movie: no playable playlist") }
        print("Main movie: \(h.name), \(Self.duration(h.duration)), \(h.chapters.count) chapters")
        for i in h.items {
            let size = (try? disc.streamSource(i.clip).size).map { " \($0) bytes" } ?? " (stream missing)"
            let tracks = i.streams.map { s in s.kind.rawValue + (s.language.map { ":" + $0 } ?? "") }.joined(separator: " ")
            print("  Clip \(i.clip).m2ts\(size), \(Self.duration(i.duration)), angles \(i.angles); \(tracks)")
        }
        print("Chapters: " + h.chapters.map { Self.duration($0.start) }.joined(separator: " "))
        print("Playlists in \(Timekeeper.ms(since: start)) ms")
    }

    /// h:mm:ss.mmm
    static func duration(_ n: Nanoseconds) -> String {
        let ms = n / 1_000_000
        let s = ms / 1000
        return "\(s / 3600):\(TimeFormat.z(Int(s / 60 % 60), 2)):\(TimeFormat.z(Int(s % 60), 2)).\(TimeFormat.z(Int(ms % 1000), 3))"
    }
}

/// Measure read throughput and SHA-256 of a file (spike 6, on the Pi).
/// Queries `GET /api/v2/health` of the running server (Docker health check, systemd, scripts):
/// exit 0 on `200` with `status: ok`, otherwise 1. It does not check the certificate (self-signed, own
/// machine); the only question is whether the server responds.
struct HealthCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "health", abstract: "Ask the running server whether it responds (exit 0 or 1).")

    @Option(help: "Address of the server.") var address = "127.0.0.1"
    @Option(help: "TCP port.") var port = 8443
    @Flag(help: "Server runs without TLS.") var withoutTls = false
    @Option(help: "Wait at most this many seconds.") var seconds = 5

    func run() async throws {
        // IPv6 without brackets: `Fetch.parse` splits off the port at the last colon
        let url = "\(withoutTls ? "http" : "https")://\(address):\(port)/api/\(Product.apiVersion)/health"
        do {
            let a = try await Fetch.fetch(url, atMost: 4096, timeout: .seconds(Int64(max(1, seconds))), withoutCheck: true)
            let text = String(decoding: a.body, as: UTF8.self)
            guard a.status == 200, let g = try? JSON.decode(Health.self, a.body), g.status == "ok" else {
                print("\(url): \(a.status) \(text.prefix(200))")
                throw ExitCode(1)
            }
            print("ok: \(g.version), \(g.runtimeSeconds) s, catalog \(g.catalogReady ? "ready" : "being ingested")")
        } catch let e as ExitCode {
            throw e
        } catch {
            print("\(url): \(error)")
            throw ExitCode(1)
        }
    }
}

/// `subtitles follow-up` (server session 71): apply the forced-subtitle rule to already recognized files
/// (`Catalog.subtitleFollowUp`; docs/operations.md "Forced subtitles").
struct SubtitleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "subtitles", abstract: "Maintain recognized subtitles.", subcommands: [FollowUp.self])

    struct FollowUp: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "follow-up",
            abstract: "Rename recognized subtitles with fewer than 4 cues per two minutes as forced (….forced.ocr.vtt). Without --run only the list (runs alongside the server); stop the server to run.")
        @OptionGroup var place: TokenCommand.Place
        @Flag(help: "Rename and update the jobs (otherwise only look).") var run = false
        @Flag(help: "Also list the unchanged files.") var all = false

        func run() async throws {
            let v = Posix.absolute(place.data ?? Configuration.standardDataDirectory())
            try Move.report(v)
            guard Posix.info(v + "/catalog.sqlite") != nil else { throw ValidationError("No catalog in \(v)") }
            // Write only without a running server (it keeps the tracks in its cache); the lock stays until the process ends
            if run, Backup.lock(v) == nil {
                throw ValidationError("The server is running with \(v) (lock \(Backup.lockFile)): stop it first, or only look without --run")
            }
            let catalog = try Catalog(path: v + "/catalog.sqlite")
            let r = try catalog.subtitleFollowUp(run: run)
            for z in r where all || z.kind != .unchanged { print(z.line) }
            let n = Dictionary(grouping: r, by: \.kind).mapValues(\.count)
            let umb = n[.renameItem] ?? 0
            print("\(run ? "renamed" : "rename"): \(umb), unchanged: \(n[.unchanged] ?? 0), file missing: \(n[.missing] ?? 0), not readable: \(n[.invalid] ?? 0) (jobs without result: \(r.count))")
            if !run && umb > 0 { print("To run: stop the server, then the same command with --run.") }
        }
    }
}

struct Measure: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "measure", abstract: "Measure read throughput and SHA-256 duration of a file.")

    @Argument(help: "File.") var file: String
    @Option(help: "Block size in KiB.") var blockKib: Int = 1024
    @Option(help: "Read at most this many MiB (0 = all).") var atMostMib: Int = 0
    @Flag(help: "Without SHA-256 (read only).") var withoutHash = false

    func run() async throws {
        let d = try LocalFile(path: file)
        let total = atMostMib > 0 ? min(d.size, UInt64(atMostMib) << 20) : d.size
        let block = UInt64(blockKib * 1024)
        var hash = SHA256()
        var pos: UInt64 = 0
        let start = Timekeeper.now
        while pos < total {
            let b = try d.readSynchronous(pos..<min(total, pos + block))
            if !withoutHash { hash.update(b) }
            pos += UInt64(b.count)
        }
        let ms = max(1, Timekeeper.ms(since: start))
        let mbs = Double(total) / 1_048_576 / (Double(ms) / 1000)
        print("\(total) bytes in \(ms) ms: \(Int(mbs)) MiB/s\(withoutHash ? " (read only)" : " (read + SHA-256)")")
        if !withoutHash { print("SHA-256: \(hex(hash.finalize()).lowercased())") }
    }
}

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

enum Timekeeper {
    static var now: UInt64 {
        var t = timespec()
        clock_gettime(CLOCK_MONOTONIC, &t)
        return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
    }
    static func ms(since start: UInt64) -> UInt64 { (now - start) / 1_000_000 }
}
