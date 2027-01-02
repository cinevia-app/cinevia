import ArgumentParser
import CineviaProtocol

/// `export` / `import`: back up the catalog state and restore it on a new machine
/// (docs/operations.md, section on backup and moving).
struct ExportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Back up matches, confirmations, check reports, progress and offsets as JSON (also runs alongside the server).")
    @OptionGroup var place: TokenCommand.Place
    @Option(help: "Target file; - for standard output (default <product>-export-<date>.json).") var file: String?
    @Flag(help: "Include devices and tokens (as hashes); the file must then be treated like a password.") var withTokens = false
    @Option(help: "Only this source (qu-<name>, as in GET /sources): partial export for a second server.") var source: String?

    func run() async throws {
        let v = Posix.absolute(place.data ?? Configuration.standardDataDirectory())
        try Move.report(v)
        guard Posix.info(v + "/catalog.sqlite") != nil else { throw ValidationError("No catalog in \(v)") }
        let catalog = try Catalog(path: v + "/catalog.sqlite")
        var only: Catalog.Source?
        if let source {
            let all = try catalog.db.withLock { try catalog.sourcesNames() }
            guard let (path, name) = all.first(where: { "qu-" + $0.value == source }) else {
                throw ValidationError("No source \(source) in the catalog (present: \(all.values.map { "qu-" + $0 }.sorted().joined(separator: ", ")))")
            }
            only = Catalog.Source(name: name, path: path)
        }
        let access = withTokens ? try place.access().export() : nil
        let e = try catalog.export(access: access, source: only)
        let text = try e.text()
        let target = file ?? CatalogExport.filename(Posix.now)
        if target == "-" { print(text, terminator: ""); return }
        try Certificate.writeFile(text, after: Posix.absolute(target), permissions: 0o600)
        print("\(e.summary), \(e.title.filter { $0.progress != nil || $0.progressUpdates?.isEmpty == false }.count) with progress, \(e.title.reduce(0) { $0 + $1.checkReports.count }) check reports"
              + (access.map { ", \($0.devices.count) devices, \($0.tokens.count) tokens" } ?? "") + " -> \(target)")
    }
}

struct ImportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Install an export: first ingest the sources, then recognize titles by their files. Stop the server first.")
    @OptionGroup var place: TokenCommand.Place
    @Option(help: "Export file; - for standard input.") var file: String
    @Option(name: .customLong("source"), help: "Folder with movies; can be given more than once. Replaces the sources from the configuration.")
    var sources: [String] = []
    @Option(help: "Configuration file (default <data>/configuration.json).") var configuration: String?
    @Flag(help: "Take over devices and tokens (only into a server without tokens).") var withTokens = false
    @Flag(help: "Only show what would be taken over (ingest runs anyway).") var probe = false
    @Option(name: .customLong("source-from"), help: "qu-old=/path/new: the files of source qu-old on the old server are here under /path/new (a source or a folder in it); can be given more than once.")
    var sourceFrom: [String] = []
    @Flag(help: "For a partial export of one source, also take over progress, watchlists and profiles (a full export always includes them).")
    var withProgress = false

    func run() async throws {
        let v = Posix.absolute(place.data ?? Configuration.standardDataDirectory())
        try Move.report(v)
        try Certificate.createDirectoryOn(v)
        let text = file == "-" ? (readLine(strippingNewline: false).map { first in
            var s = first
            while let z = readLine(strippingNewline: false) { s += z }
            return s
        } ?? "") : try Certificate.readText(Posix.absolute(file))
        let e = try CatalogExport.off(text)
        if withTokens, e.access == nil { throw ValidationError("The file contains no tokens (pass --with-tokens when exporting)") }

        let filePath = configuration.map(Posix.absolute) ?? v + "/" + Configuration.filename
        var k = try Configuration.readFile(filePath) ?? Configuration()
        if !sources.isEmpty { k.sources = sources }
        k.sources = k.sources.map(Posix.absolute)
        guard !k.sources.isEmpty else { throw ValidationError("No source: --source <folder> or sources in \(filePath)") }

        var match: [String: String] = [:]
        for z in sourceFrom {
            guard let equal = z.firstIndex(of: "="), z.hasPrefix("qu-") else { throw ValidationError("--source-from qu-old=/path/new, not \(z)") }
            match[String(z[..<equal])] = Posix.absolute(String(z[z.index(after: equal)...]))
        }
        let catalog = try Catalog(path: v + "/catalog.sqlite")
        catalog.sidecarsOn = k.sidecars
        let sources = Catalog.sources(off: k.sources)
        catalog.sourcesSet(sources)
        for (old, folder) in match.sorted(by: { $0.key < $1.key }) {
            guard sources.contains(where: { folder == $0.path || folder.hasPrefix($0.path + "/") }) else {
                throw ValidationError("\(old)=\(folder): the folder is not in any source (\(sources.map(\.path).joined(separator: ", ")))")
            }
        }
        // Technical data from the export instead of reading the header; not on a dry run (it writes nothing from the export)
        if !probe {
            let n = catalog.defaultsSet(e, match: match)
            if n > 0 { print("Technical data from the export for \(n) files") }
        }
        let ingested = try await catalog.ingest(sources)
        print("Ingested: \(ingested.total) files, \(ingested.titleNew) new titles")
        // Access: only check first (empty?); take over after the catalog, which assigns the profile numbers
        let access = withTokens ? try place.access() : nil
        if let access, let z = e.access { _ = try access.importCatalog(z, probe: true) }
        if let q = e.source { print("Partial export of source \(q)" + (match[q].map { " -> \($0)" } ?? "")) }
        let r = try catalog.importCatalog(e, probe: probe, withDevices: withTokens, match: match,
                                        withProgress: e.source == nil ? true : withProgress)
        if let access, let z = e.access {
            let (g, t) = try access.importCatalog(z, probe: probe, profiles: r.profileNumbers)
            print("Access: \(g) devices, \(t) tokens" + (z.serverId.map { ", server ID \($0)" } ?? ""))
        }
        for z in r.lines { print(z) }
    }
}

/// `follow-up`: one-time transfer of progress, watchlist, offset and confirmations of vanished IDs from an older
/// export of the same server to today's titles of the same files (Catalog+FollowUp; docs/operations.md,
/// "Disk full", section on the follow-up). Does not ingest the sources and asks no one on the network.
struct FollowUpCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "follow-up",
        abstract: "One-time: transfer what was attached to vanished IDs (progress, watchlist, offset, confirmation) from an older export to today's titles of the same files. Look first with --probe; stop the server to write.")
    @OptionGroup var place: TokenCommand.Place
    @Option(help: "Older export of this server (export, or export.json from a backup of that time); - for standard input.") var file: String
    @Option(help: "Configuration file (default <data>/configuration.json); only for the sidecars switch.") var configuration: String?
    @Flag(help: "Dry run: only show what would be transferred; writes nothing and also runs alongside the server.") var probe = false

    func run() async throws {
        let v = Posix.absolute(place.data ?? Configuration.standardDataDirectory())
        try Move.report(v)
        guard Posix.info(v + "/catalog.sqlite") != nil else { throw ValidationError("No catalog in \(v)") }
        let text = file == "-" ? (readLine(strippingNewline: false).map { first in
            var s = first
            while let z = readLine(strippingNewline: false) { s += z }
            return s
        } ?? "") : try Certificate.readText(Posix.absolute(file))
        let e = try CatalogExport.off(text)
        // Write only without a running server (it keeps titles in memory); the lock stays until the process ends
        if !probe, Backup.lock(v) == nil {
            throw ValidationError("The server is running with \(v) (lock \(Backup.lockFile)): stop it first, or only look with --probe")
        }
        let catalog = try Catalog(path: v + "/catalog.sqlite")
        let k = try Configuration.readFile(configuration.map(Posix.absolute) ?? v + "/" + Configuration.filename) ?? Configuration()
        catalog.sidecarsOn = k.sidecars
        print("Export from \(e.created) (\(e.program)), \(e.title.count) titles")
        for z in try catalog.idsFollowUp(e, probe: probe).lines { print(z) }
    }
}

/// `backup` / `restore`: the whole data directory (docs/operations.md, backup of the
/// data directory). Backup runs alongside the server, restore only with the server stopped.
struct SaveCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup",
        abstract: "Back up the data directory: databases consistent, settings, configuration, certificate, export as a supplement (also runs alongside the server).")
    @OptionGroup var place: TokenCommand.Place
    @Option(help: "Folder for the snapshots; each run creates \(Backup.prefix)<UTC time>/ in it.") var after: String
    @Option(help: "Afterwards keep only this many of the newest snapshots (default: all).") var keep: Int?
    @Option(help: "Configuration file, if not <data>/configuration.json (systemd: /etc/cinevia/configuration.json).") var configuration: String?

    func run() async throws {
        let v = Posix.absolute(place.data ?? Configuration.standardDataDirectory())
        try Move.report(v)
        if let keep, keep < 1 { throw ValidationError("--keep at least 1") }
        let (target, snapshot) = try Backup.save(data: v, after: Posix.absolute(after), configuration: configuration.map(Posix.absolute))
        let bytes = snapshot.files.reduce(Int64(0)) { $0 + $1.bytes }
        print("\(snapshot.files.count) files, \(bytes / 1024) KiB, \(snapshot.title ?? 0) titles -> \(target)")
        for e in snapshot.files { print("  \(e.name)  \(e.bytes)  \(e.sha256.prefix(16))") }
        // Dry run as after the daily backup (server session 44); the finding applies to the next start
        let (g, content) = Backup.dryRun(target)
        print("Checked: \(g.result), \(g.finding ?? "")\(content.map { " (\($0.text))" } ?? "")")
        try? Backup.checkedWrite(g, data: v)
        if let keep {
            for n in try Backup.cleanup(Posix.absolute(after), keep: keep, restorable: g.result == BackupChecked.ok) { print("removed: \(n)") }
        }
        if g.result != BackupChecked.ok { throw ExitCode(1) }
    }
}

struct RestoreCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restore",
        abstract: "Restore a backup; the previous state moves to <data>/before-restore-<time>/. Stop the server first.")
    @OptionGroup var place: TokenCommand.Place
    @Option(name: [.customLong("from"), .customLong("backup")],
            help: "Folder of one snapshot (\(Backup.prefix)...) or the folder with the snapshots (then the newest); --backup is the same switch.")
    var from: String
    @Flag(help: "Do not restore configuration.json (different machine, different paths).") var withoutConfiguration = false
    @Flag(help: "Only check (checksums) and show what would be restored.") var probe = false

    func run() async throws {
        let v = Posix.absolute(place.data ?? Configuration.standardDataDirectory())
        try Move.report(v)
        var source = Posix.absolute(from)
        if Posix.info(source + "/" + Backup.statusFile) == nil, let new = Backup.statuses(source).last { source += "/" + new }
        let w = try Backup.restore(from: source, data: v, withoutConfiguration: withoutConfiguration, probe: probe)
        print("Snapshot \(w.snapshot.time) (\(w.snapshot.version), schema \(w.snapshot.schema), \(w.snapshot.title ?? 0) titles), checksums OK")
        print((probe ? "would restore: " : "restored: ") + w.files.joined(separator: ", "))
        if let b = w.aside { print("previous state: \(b)") }
    }
}
