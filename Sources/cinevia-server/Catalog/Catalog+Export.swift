#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// Catalog state that a fresh scan does not restore: matches and confirmations (identity),
/// separated pairs, profiles, progress, offset and watchlist per profile, check reports, variants
/// from the converter and jobs; optionally devices and tokens (`AccessGrant`). For backup and moving
/// (`cinevia-server export` / `import`, `GET /export`). Tech, files and metadata are rebuilt by the
/// scan and the lookup and are not included.
///
/// On import a title is recognized by the places of its original variants: path relative to the
/// source and playlist, otherwise file name, size and playlist (sources mounted elsewhere, folders
/// renamed).
struct CatalogExport: Codable, Sendable, Equatable {
    /// Kept from the old product name: existing export files carry it (see `Product`).
    static let formatName = "cinevia-export"
    /// Accepted `format` values: the current one and the one of servers before 2.0.1.
    static let formats = [formatName, LegacyV1.exportFormatName]
    /// 2: profiles; progress, offset and lists per profile. Version 1 lands in the default profile.
    /// 3: variants from the converter (`derivations` per title) and jobs (`jobs`).
    /// 4: source per place, tech and header checksum per variant (`variants`), lookup and metadata per title,
    /// series lookup; partial export of one source (`source`). For moving a source to a second server
    /// (server session 21): everything arrives there without asking Wikidata or TMDB again.
    static let currentVersion = 4

    struct Place: Codable, Sendable, Hashable {
        /// Relative to the source
        var path: String
        /// Empty without a playlist (single file)
        var playlist: String
        var size: Int64
        /// From version 4: ID of the source (`qu-<name>`) that `path` is relative to
        var source: String? = nil

        /// Without source (recognition as before version 4)
        var withoutSource: Place { Place(path: path, playlist: playlist, size: size) }
    }

    /// From version 4: a variant with its tech, so the new server does not have to read the header again
    /// (disc images on a network drive); `header` like `file.header` (move detection).
    struct VariantItem: Codable, Sendable, Equatable {
        var place: Place
        var role: String
        var kind: String
        var tech: Tech
        var header: String?
        /// SHA-256 of the whole file from a scan with `checksums` (server session 27), like `file.sha256`.
        var sha256: String? = nil
    }

    /// From version 4: lookup state per title (candidates, images); with the same `snapshot` the new
    /// server does not ask Wikidata and TMDB again.
    struct LookupItem: Codable, Sendable, Equatable {
        var snapshot: String
        var candidates: JSONValue
        var poster: String?
        var checked: Int64
        var backdrop: String?
    }

    /// From version 4: metadata per title (genres, description, cast ...), as fetched.
    struct MetadataItem: Codable, Sendable, Equatable {
        var snapshot: String
        var data: JSONValue
        var fetched: Int64
    }

    /// From version 4: lookup per series (key as in `series_lookup.series`).
    struct SeriesLookupItem: Codable, Sendable, Equatable {
        var series: String
        var snapshot: String
        var candidate: JSONValue?
        var poster: String?
        var checked: Int64
        var backdrop: String?
    }

    struct PlaybackProgress: Codable, Sendable, Equatable {
        var place: Place?
        var position: Double
        var duration: Double?
        var watched: Bool
        var changed: Int64
        var device: Int64?
        /// Profile number in the old catalog; missing in version 1
        var profile: Int64?
    }

    struct Offset: Codable, Sendable, Equatable {
        var place: Place
        var audioMs: Int64
        var subtitleMs: Int64
        var changed: Int64
        var device: Int64?
        var profile: Int64?
        enum CodingKeys: String, CodingKey { case place, audioMs = "audio_ms", subtitleMs = "subtitle_ms", changed, device, profile }
    }

    struct CheckReport: Codable, Sendable, Equatable {
        var key: String
        var checked: String
        /// Checked variant
        var place: Place?
        var report: JSONValue
    }

    struct Title: Codable, Sendable, Equatable {
        /// Number in the old catalog (for `separated`)
        var nr: Int64
        var kind: String
        var places: [Place]
        var identity: Identity
        /// Version 1: the single progress (per title)
        var progress: PlaybackProgress?
        /// From version 2: per profile
        var progressUpdates: [PlaybackProgress]?
        var offset: [Offset]
        var checkReports: [CheckReport]
        /// Lists per account (watchlist); missing in files from before the watchlist.
        var list: [ListItem]?
        /// From version 3: variants that are not originals (converter results). A fresh scan
        /// adds them as separate titles without a link to the original.
        var derivations: [Derivation]?
        /// From version 4: all variants with tech (originals and derivations)
        var variants: [VariantItem]? = nil
        var lookup: LookupItem? = nil
        var metadata: MetadataItem? = nil
    }

    struct Derivation: Codable, Sendable, Equatable {
        /// The derived file
        var place: Place
        /// The original it was made from
        var from: Place?
        var role: String
        var label: String?
    }

    /// From version 3. A running job comes back as waiting (the converter at the old server does not
    /// know the new one).
    struct JobItem: Codable, Sendable, Equatable {
        var nr: Int64
        var kind: String
        var status: String
        /// Title number in the old catalog
        var title: Int64?
        /// Variant that is converted
        var place: Place?
        /// `JobCreation` as stored (title_id and file_id of the old catalog)
        var creation: JSONValue
        var progress: Double?
        var message: String?
        var created: Int64
        var started: Int64?
        var finished: Int64?
        var editor: String?
        /// Result variant
        var result: Place?
    }

    struct ListItem: Codable, Sendable, Equatable {
        var list: String
        /// `pro-<n>` (profile in the old catalog); in version 1 `ger-<n>` or `tok-<n>`
        var account: String
        var added: Int64
    }

    struct Profile: Codable, Sendable, Equatable {
        var nr: Int64
        var name: String
        var color: String?
        var symbol: String?
        var fsk: Int?
        var showWithoutFsk: Bool
        /// Salted hash of the PIN (`salt:hash`), never the PIN
        var pin: String?
        var standard: Bool
        var created: Int64
        var changed: Int64?
        /// Kids area (Catalog+Kids.swift); nil: an ordinary profile
        var child: Child?

        struct Child: Codable, Sendable, Equatable {
            var age: Int?
            var onlyReleased: Bool
            /// Old title number or series ID; true: released, false: hidden
            var titles: [Int64: Bool]
            var series: [String: Bool]
            var times: ChildTimes? = nil
            enum CodingKeys: String, CodingKey { case age, onlyReleased = "only_released", titles, series, times }
        }
        enum CodingKeys: String, CodingKey { case child, nr, name, color, symbol, fsk, showWithoutFsk = "show_without_fsk", pin, standard, created, changed }
    }

    struct Credentials: Codable, Sendable, Equatable {
        struct Device: Codable, Sendable, Equatable {
            var id: Int64, name: String, kind: String, platform: String, client: String, created: Int64
            var capabilities: String?, last: Int64?
            /// Selected profile (number in the old catalog)
            var profile: Int64?
            /// May fetch an access for outside; missing: no
            var awayAllowed: Bool?
        }
        struct Token: Codable, Sendable, Equatable {
            var id: Int64, name: String, device: Int64?, permissions: String
            /// SHA-256 of the secret; the server does not know the secret itself
            var hash: String
            var created: Int64, last: Int64?, to: Int64?
            var profile: Int64?
            /// Came with an invitation or was made for outside; missing: no
            var away: Bool?
        }
        /// Server ID (`GET /server`), so the clients recognize the server after the move
        var serverId: String?
        var devices: [Device]
        var tokens: [Token]
    }

    var format = formatName
    var version = currentVersion
    var created: String
    var program: String
    var title: [Title]
    /// Pairs of old title numbers that are different movies
    var separated: [[Int64]]
    /// Missing in version 1
    var profiles: [Profile]?
    var access: Credentials?
    /// Missing before version 3
    var jobs: [JobItem]?
    /// From version 4: partial export of this source only (`qu-<name>`), otherwise nil
    var source: String? = nil
    var seriesLookup: [SeriesLookupItem]? = nil
    /// Salted hash of the parent PIN; nil: kids area off
    var kidsPin: String? = nil
}

/// What an import did (or, with `probe`, would have done).
struct ImportReport: Codable, Sendable, Equatable {
    var title = 0
    var recognized = 0
    /// By file name and size instead of path
    var overName = 0
    var notFound: [String] = []
    var identities = 0
    var progressUpdates = 0
    var offsets = 0
    var checkReports = 0
    var list = 0
    var profiles = 0
    var separated = 0
    /// Variants from the converter back at their title
    var derivations = 0
    var jobs = 0
    /// Version 4: lookup and metadata per title, lookup per series (new here)
    var lookups = 0
    var metadata = 0
    var series = 0
    /// Progress, lists and profiles taken over (for a partial export only with `--with-progress`)
    var withProgress = true
    /// Old titles whose variants now lie in several titles
    var consolidated = 0
    var probe = false
    /// Old profile number -> new one (for `AccessGrant.importCatalog`)
    var profileNumbers: [Int64: Int64] = [:]

    enum CodingKeys: String, CodingKey {
        case title, recognized, overName, notFound, identities, progressUpdates = "progress_updates", offsets, checkReports = "check_reports", list, profiles, separated, derivations, jobs, consolidated, probe
        case lookups, metadata, series, withProgress
    }

    var lines: [String] {
        var r = ["\(title) titles in the file, \(recognized) recognized (\(overName) by file name and size)",
                 "\(identities) identities, \(progressUpdates) progress entries, \(offsets) offsets, \(checkReports) check reports, \(list) list entries, \(profiles) profiles, \(separated) separated pairs, \(consolidated) consolidated",
                 "\(derivations) variants from the converter, \(jobs) jobs",
                 "\(lookups) lookups, \(metadata) metadata, \(series) series (without new requests to Wikidata and TMDB)"]
        if !withProgress { r.append("without progress, lists and profiles (partial export; take them over with --with-progress)") }
        if !notFound.isEmpty { r.append("not found (\(notFound.count)): " + notFound.prefix(20).joined(separator: "; ")) }
        if probe { r.append("Dry run: nothing written") }
        return r
    }
}

enum ImportError: Error, CustomStringConvertible {
    case format(String), accessNotEmpty(Int)
    var description: String {
        switch self {
        case let .format(f): "not a Cinevia export file (\(f))"
        case let .accessNotEmpty(n): "tokens can only be imported into a server without tokens (here \(n)); import without --with-tokens"
        }
    }
}

extension Catalog {
    /// Places of the variants (all roles), per variant.
    private func exportPlaces() throws -> [Int64: (title: Int64, place: CatalogExport.Place, role: String, sourcePath: String)] {
        let names = try sourcesNames()
        let s = try db.instruction("SELECT f.id, f.title, d.path, f.playlist, d.size, f.role, d.source FROM variant f JOIN file d ON d.id = f.place")
        var r: [Int64: (Int64, CatalogExport.Place, String, String)] = [:]
        while try s.line() {
            r[s.number(0)] = (s.number(1), .init(path: s.text(2), playlist: s.text(3), size: s.number(4), source: names[s.text(6)].map { "qu-" + $0 }),
                            s.text(5), s.text(6))
        }
        return r
    }

    /// Without lock: name per source path. The configured sources; without them (CLI `export` next to the server)
    /// from the paths in the catalog as at startup (last path component).
    func sourcesNames() throws -> [String: String] {
        if !sources.isEmpty { return Dictionary(sources.map { ($0.path, $0.name) }, uniquingKeysWith: { a, _ in a }) }
        var paths: [String] = []
        let s = try db.instruction("SELECT DISTINCT source FROM file ORDER BY source")
        while try s.line() { paths.append(s.text(0)) }
        return Dictionary(Self.sources(off: paths).map { ($0.path, $0.name) }, uniquingKeysWith: { a, _ in a })
    }

    /// With `source` a partial export (server session 21): only titles with an original variant in this source,
    /// per title only the places and variants there, jobs and separated pairs of these titles. Files that are
    /// missing (`file.missing`, moved elsewhere while the sidecar is still there) are included.
    func export(access: CatalogExport.Credentials? = nil, source: Source? = nil, now: Int64 = Posix.now) throws -> CatalogExport {
        try db.withLock {
            var places = try exportPlaces()
            if let source { places = places.filter { $0.value.sourcePath == source.path } }
            var title: [Int64: CatalogExport.Title] = [:]
            let t = try db.instruction("SELECT id, kind, identity FROM title ORDER BY id")
            while try t.line() {
                title[t.number(0)] = .init(nr: t.number(0), kind: t.text(1), places: [], identity: try Self.fromJSON(Identity.self, t.text(2)),
                                         progress: nil, progressUpdates: nil, offset: [], checkReports: [])
            }
            for (_, o) in places.sorted(by: { $0.key < $1.key }) where o.role == FileRole.original.rawValue {
                title[o.title]?.places.append(o.place)
            }
            if source != nil { title = title.filter { !$0.value.places.isEmpty } }
            let fa = try db.instruction("SELECT f.id, f.kind, f.tech, d.header, d.sha256 FROM variant f JOIN file d ON d.id = f.place ORDER BY f.id")
            while try fa.line() {
                guard let o = places[fa.number(0)], title[o.title] != nil else { continue }
                let x = CatalogExport.VariantItem(place: o.place, role: o.role, kind: fa.text(1), tech: try Self.fromJSON(Tech.self, fa.text(2)),
                                                      header: fa.textOrNil(3), sha256: fa.textOrNil(4))
                title[o.title]!.variants = (title[o.title]!.variants ?? []) + [x]
            }
            let fromPoint = try db.instruction("SELECT title, snapshot, candidates, poster, checked, backdrop FROM lookup")
            while try fromPoint.line() {
                guard title[fromPoint.number(0)] != nil else { continue }
                title[fromPoint.number(0)]!.lookup = .init(snapshot: fromPoint.text(1), candidates: try Self.fromJSON(JSONValue.self, fromPoint.text(2)), poster: fromPoint.textOrNil(3),
                                                    checked: fromPoint.number(4), backdrop: fromPoint.textOrNil(5))
            }
            let me = try db.instruction("SELECT title, snapshot, data, fetched FROM metadata")
            while try me.line() {
                guard title[me.number(0)] != nil else { continue }
                title[me.number(0)]!.metadata = .init(snapshot: me.text(1), data: try Self.fromJSON(JSONValue.self, me.text(2)), fetched: me.number(3))
            }
            var series: [CatalogExport.SeriesLookupItem] = []
            let se = try db.instruction("SELECT series, snapshot, candidate, poster, checked, backdrop FROM series_lookup ORDER BY series")
            while try se.line() {
                series.append(.init(series: se.text(0), snapshot: se.text(1), candidate: try se.textOrNil(2).map { try Self.fromJSON(JSONValue.self, $0) },
                                    poster: se.textOrNil(3), checked: se.number(4), backdrop: se.textOrNil(5)))
            }
            let f = try db.instruction("SELECT title, variant, position, duration, watched, changed, device, profile FROM progress ORDER BY title, profile")
            while try f.line() {
                guard title[f.number(0)] != nil else { continue }
                let x = CatalogExport.PlaybackProgress(place: f.numberOrNil(1).flatMap { places[$0]?.place }, position: f.decimalOrNil(2) ?? 0,
                                                  duration: f.decimalOrNil(3), watched: f.number(4) != 0, changed: f.number(5), device: f.numberOrNil(6),
                                                  profile: f.number(7))
                title[f.number(0)]!.progressUpdates = (title[f.number(0)]!.progressUpdates ?? []) + [x]
            }
            let l = try db.instruction("SELECT title, list, account, added FROM list_item ORDER BY title, list, account")
            while try l.line() {
                let x = CatalogExport.ListItem(list: l.text(1), account: l.text(2), added: l.number(3))
                if title[l.number(0)] != nil { title[l.number(0)]!.list = (title[l.number(0)]!.list ?? []) + [x] }
            }
            let v = try db.instruction("SELECT variant, audio_ms, subtitle_ms, changed, device, profile FROM offset ORDER BY variant, profile")
            while try v.line() {
                guard let o = places[v.number(0)] else { continue }
                title[o.title]?.offset.append(.init(place: o.place, audioMs: v.number(1), subtitleMs: v.number(2), changed: v.number(3), device: v.numberOrNil(4),
                                                     profile: v.number(5)))
            }
            let profiles = try profileRaw().map {
                CatalogExport.Profile(nr: $0.number, name: $0.name, color: $0.color, symbol: $0.symbol, fsk: $0.fsk, showWithoutFsk: $0.showWithoutFsk,
                                     pin: $0.pin, standard: $0.standard, created: $0.created, changed: $0.changed,
                                     child: $0.child ? .init(age: $0.age, onlyReleased: $0.onlyReleased, titles: $0.rules.title, series: $0.rules.series, times: $0.times) : nil)
            }
            let p = try db.instruction("SELECT title, key, checked_at, report FROM check_report ORDER BY id")
            while try p.line() {
                let b = try Self.fromJSON(JSONValue.self, p.text(3))
                let variant = b["file_id"]?.text.flatMap { AccessGrant.number($0, prefix: "dat-") }
                title[p.number(0)]?.checkReports.append(.init(key: p.text(1), checked: p.text(2), place: variant.flatMap { places[$0]?.place }, report: b))
            }
            let a = try db.instruction("SELECT id, title, role, label, derived_from FROM variant WHERE role <> ? ORDER BY id")
            a.bindTo(1, FileRole.original.rawValue)
            while try a.line() {
                guard title[a.number(1)] != nil, let o = places[a.number(0)] else { continue }
                let x = CatalogExport.Derivation(place: o.place, from: a.numberOrNil(4).flatMap { places[$0]?.place }, role: a.text(2), label: a.textOrNil(3))
                title[a.number(1)]!.derivations = (title[a.number(1)]!.derivations ?? []) + [x]
            }
            var jobs: [CatalogExport.JobItem] = []
            let au = try db.instruction("""
                SELECT id, kind, status, title, variant, creation, progress, message, created, started, finished, editor, result
                FROM job ORDER BY id
                """)
            while try au.line() {
                if source != nil, au.numberOrNil(3).map({ title[$0] == nil }) ?? true { continue }
                jobs.append(.init(nr: au.number(0), kind: au.text(1), status: au.text(2), title: au.numberOrNil(3),
                                       place: au.numberOrNil(4).flatMap { places[$0]?.place }, creation: try Self.fromJSON(JSONValue.self, au.text(5)),
                                       progress: au.decimalOrNil(6), message: au.textOrNil(7), created: au.number(8),
                                       started: au.numberOrNil(9), finished: au.numberOrNil(10), editor: au.textOrNil(11),
                                       result: au.numberOrNil(12).flatMap { places[$0]?.place }))
            }
            return CatalogExport(created: TimeFormat.iso(now), program: "\(Product.name) \(Product.version)",
                                 title: title.values.sorted { $0.nr < $1.nr },
                                 separated: try separatePairs().filter { title[$0.a] != nil && title[$0.b] != nil }.map { [$0.a, $0.b] }
                                    .sorted { $0.lexicographicallyPrecedes($1) },
                                 profiles: profiles, access: access, jobs: jobs, source: source?.id,
                                 seriesLookup: series.isEmpty ? nil : series, kidsPin: try kidsPinRaw())
        }
    }

    struct ImportProbe: Error {}

    /// Takes an export over into the (freshly scanned) catalog. `probe`: everything in one transaction
    /// that is rolled back at the end. Access (tokens) is handled by `AccessGrant.importCatalog`.
    /// `match`: source of the export -> folder here (`--source-from`). `withProgress` (default: yes; for the
    /// partial export of a source only with `--with-progress`): progress, lists and profiles.
    func importCatalog(_ e: CatalogExport, probe: Bool = false, withDevices: Bool = false, match: [String: String] = [:],
                     withProgress: Bool? = nil, now: Int64 = Posix.now) throws -> ImportReport {
        let withProgress = withProgress ?? (e.source == nil)
        guard CatalogExport.formats.contains(e.format), e.version <= CatalogExport.currentVersion else {
            throw ImportError.format("\(e.format) \(e.version)")
        }
        var r = ImportReport(title: e.title.count, probe: probe)
        r.withProgress = withProgress
        // Target places before the lock (targetPlace reads the sources under the lock)
        var targets: [CatalogExport.Place: (source: String, path: String)] = [:]
        for t in e.title {
            let all = t.places + (t.variants ?? []).map(\.place) + (t.derivations ?? []).flatMap { [$0.place] + ($0.from.map { [$0] } ?? []) }
                + t.offset.map(\.place) + t.checkReports.compactMap(\.place) + (t.progressUpdates ?? []).compactMap(\.place)
            for o in all where targets[o] == nil { if let z = targetPlace(o, match: match) { targets[o] = z } }
        }
        for a in e.jobs ?? [] {
            for o in [a.place, a.result].compactMap({ $0 }) where targets[o] == nil { if let z = targetPlace(o, match: match) { targets[o] = z } }
        }
        var multiple: [[Int64]] = []
        var changed: [Int64] = []
        do {
            try db.withLock {
                try db.transaction {
                    let places = try exportPlaces()
                    let profiles = withProgress ? try profileImport(e.profiles ?? [], now: now)
                        : (numbers: [Int64: Int64](), standard: try standardNumberRaw() ?? 1)
                    r.profiles = withProgress ? e.profiles?.count ?? 0 : 0
                    r.profileNumbers = profiles.numbers
                    /// New profile number; unknown or version 1: the default profile
                    func profile(_ old: Int64?) -> Int64 { old.flatMap { profiles.numbers[$0] } ?? profiles.standard }
                    func account(_ old: String) -> String { "pro-\(profile(AccessGrant.number(old, prefix: "pro-")))" }
                    var afterPath: [CatalogExport.Place: Int64] = [:]
                    var afterName: [String: [Int64]] = [:]
                    var afterFull: [String: Int64] = [:]
                    func name(_ o: CatalogExport.Place) -> String { "\(o.path.split(separator: "/").last ?? "")|\(o.playlist)|\(o.size)" }
                    func full(_ source: String, _ path: String, _ o: CatalogExport.Place) -> String { "\(source)\u{0}\(path)\u{0}\(o.playlist)\u{0}\(o.size)" }
                    for (variant, o) in places {
                        afterPath[o.place.withoutSource] = variant
                        afterName[name(o.place), default: []].append(variant)
                        afterFull[full(o.sourcePath, o.place.path, o.place)] = variant
                    }
                    func find(_ o: CatalogExport.Place) -> (Int64, overName: Bool)? {
                        // Version 4: source (or its mapping) and path within it
                        if let z = targets[o], let f = afterFull[full(z.source, z.path, o)] { return (f, false) }
                        if let f = afterPath[o.withoutSource] { return (f, false) }
                        // same relative path, different size: not the same file
                        if let l = afterName[name(o)], l.count == 1 { return (l[0], true) }
                        return nil
                    }
                    var newNumber: [Int64: Int64] = [:]
                    /// Titles that gave up a derivation (created as a separate title by the scan)
                    var submitted: Set<Int64> = []
                    let derivation = try db.instruction("UPDATE variant SET title = ?, role = ?, derived_from = ?, label = ? WHERE id = ?")
                    let identity = try db.instruction("UPDATE title SET identity = ?, kind = ?, version = version + 1, changed = ? WHERE id = ?")
                    for t in e.title {
                        let hit = t.places.compactMap(find)
                        let new = Array(Set(hit.compactMap { places[$0.0]?.title })).sorted()
                        guard let target = new.first else {
                            r.notFound.append(t.identity.title + (t.places.first.map { " (\($0.path))" } ?? ""))
                            continue
                        }
                        r.recognized += 1
                        if hit.contains(where: \.overName) { r.overName += 1 }
                        newNumber[t.nr] = target
                        if new.count > 1 { multiple.append(new) }
                        for n in new {
                            guard let (old, oldKind, _) = try titleRaw(n), old != t.identity || oldKind.rawValue != t.kind else { continue }
                            identity.reset()
                            identity.bindTo(1, try Self.json(t.identity)); identity.bindTo(2, t.kind); identity.bindTo(3, now); identity.bindTo(4, n)
                            try identity.done()
                            r.identities += 1
                            changed.append(n)
                        }
                        for f in withProgress ? t.progressUpdates ?? t.progress.map { [$0] } ?? [] : [] {
                            let s = try db.instruction("""
                                INSERT OR REPLACE INTO progress (title, variant, position, duration, watched, changed, device, profile) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                                """)
                            s.bindTo(1, target); s.bindTo(2, f.place.flatMap(find)?.0); s.bindTo(3, f.position); s.bindTo(4, f.duration)
                            s.bindTo(5, Int64(f.watched ? 1 : 0)); s.bindTo(6, f.changed); s.bindTo(7, withDevices ? f.device : nil); s.bindTo(8, profile(f.profile))
                            try s.done()
                            r.progressUpdates += 1
                        }
                        // Lists belong to the profile; version 1 (device or token) lands in the default profile
                        for x in withProgress ? t.list ?? [] : [] {
                            let s = try db.instruction("INSERT OR IGNORE INTO list_item (list, account, title, added) VALUES (?, ?, ?, ?)")
                            s.bindTo(1, x.list); s.bindTo(2, account(x.account)); s.bindTo(3, target); s.bindTo(4, x.added)
                            try s.done()
                            r.list += 1
                        }
                        for v in t.offset {
                            guard let (variant, _) = find(v.place) else { continue }
                            let s = try db.instruction("INSERT OR REPLACE INTO offset (variant, audio_ms, subtitle_ms, changed, device, profile) VALUES (?, ?, ?, ?, ?, ?)")
                            s.bindTo(1, variant); s.bindTo(2, v.audioMs); s.bindTo(3, v.subtitleMs); s.bindTo(4, v.changed); s.bindTo(5, withDevices ? v.device : nil)
                            s.bindTo(6, profile(v.profile))
                            try s.done()
                            r.offsets += 1
                        }
                        for a in t.derivations ?? [] {
                            guard let (variant, _) = find(a.place) else {
                                r.notFound.append(t.identity.title + " (\(a.place.path))")
                                continue
                            }
                            if let before = places[variant]?.title, before != target { submitted.insert(before) }
                            derivation.reset()
                            derivation.bindTo(1, target); derivation.bindTo(2, a.role); derivation.bindTo(3, a.from.flatMap(find)?.0)
                            derivation.bindTo(4, a.label); derivation.bindTo(5, variant)
                            try derivation.done()
                            r.derivations += 1
                            changed.append(target)
                        }
                        // Lookup and metadata (version 4): the new server does not ask Wikidata and TMDB again
                        if let a = t.lookup {
                            let s = try db.instruction("INSERT OR REPLACE INTO lookup (title, snapshot, candidates, poster, checked, backdrop) VALUES (?, ?, ?, ?, ?, ?)")
                            s.bindTo(1, target); s.bindTo(2, a.snapshot); s.bindTo(3, a.candidates.jsonText()); s.bindTo(4, a.poster); s.bindTo(5, a.checked)
                            s.bindTo(6, a.backdrop)
                            try s.done()
                            r.lookups += 1
                        }
                        if let m = t.metadata {
                            let s = try db.instruction("INSERT OR REPLACE INTO metadata (title, snapshot, data, fetched) VALUES (?, ?, ?, ?)")
                            s.bindTo(1, target); s.bindTo(2, m.snapshot); s.bindTo(3, m.data.jsonText()); s.bindTo(4, m.fetched)
                            try s.done()
                            r.metadata += 1
                        }
                        for p in t.checkReports {
                            var b = p.report
                            let variant = p.place.flatMap(find)?.0
                            if case .object(var o) = b {
                                o["file_id"] = variant.map { .text(Self.fileId($0)) } ?? o["file_id"]
                                o["title_id"] = nil
                                o["id"] = nil
                                b = .object(o)
                            }
                            let s = try db.instruction("INSERT OR REPLACE INTO check_report (title, key, checked_at, report) VALUES (?, ?, ?, ?)")
                            s.bindTo(1, target); s.bindTo(2, p.key); s.bindTo(3, p.checked); s.bindTo(4, b.jsonText())
                            try s.done()
                            r.checkReports += 1
                        }
                    }
                    // Kids area: decisions of the parents and their PIN (an existing PIN stays)
                    if withProgress {
                        for p in e.profiles ?? [] {
                            guard let c = p.child, let n = profiles.numbers[p.nr], n != profiles.standard else { continue }
                            for (old, released) in c.titles {
                                if let t = newNumber[old] { try releaseStore(.title(t), released, profile: n, now: now) }
                            }
                            for (id, released) in c.series { try releaseStore(.series(id), released, profile: n, now: now) }
                        }
                        if let pin = e.kidsPin, try kidsPinRaw() == nil { try kidsPinStore(pin, now: now) }
                    }
                    // Titles that consisted only of a derivation are dropped (as after the scan)
                    for n in submitted {
                        let rest = try db.instruction("SELECT 1 FROM variant WHERE title = ? LIMIT 1")
                        rest.bindTo(1, n)
                        guard try !rest.line() else { continue }
                        for table in ["progress", "list_item", "lookup", "metadata", "check_report"] {
                            try db.run("DELETE FROM \(table) WHERE title = \(n)")
                        }
                        try db.run("DELETE FROM title WHERE id = \(n)")
                    }
                    // Jobs: titles and variants via the places; a second import creates nothing twice
                    let equal = try db.instruction("SELECT 1 FROM job WHERE kind = ? AND variant = ? AND created = ? LIMIT 1")
                    for a in e.jobs ?? [] {
                        guard let old = a.title, let tz = newNumber[old], let (variant, _) = a.place.flatMap(find) else { continue }
                        equal.reset(); equal.bindTo(1, a.kind); equal.bindTo(2, variant); equal.bindTo(3, a.created)
                        guard try !equal.line() else { continue }
                        var creation = a.creation
                        if case .object(var o) = creation {
                            o["title_id"] = .text(Self.titleId(tz))
                            o["file_id"] = .text(Self.fileId(variant))
                            creation = .object(o)
                        }
                        let running = a.status == JobStatus.running.rawValue
                        let s = try db.instruction("""
                            INSERT INTO job (kind, status, title, variant, creation, progress, message, created, started, finished, editor, result)
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """)
                        s.bindTo(1, a.kind); s.bindTo(2, running ? JobStatus.waiting.rawValue : a.status); s.bindTo(3, tz); s.bindTo(4, variant)
                        s.bindTo(5, creation.jsonText()); s.bindTo(6, running ? 0 : a.progress); s.bindTo(7, running ? Self.waitMessage.text : a.message)
                        s.bindTo(8, a.created); s.bindTo(9, running ? nil : a.started); s.bindTo(10, a.finished)
                        s.bindTo(11, running ? nil : a.editor); s.bindTo(12, a.result.flatMap(find)?.0)
                        try s.done()
                        r.jobs += 1
                    }
                    // Series: what is already looked up here stays
                    let se = try db.instruction("INSERT OR IGNORE INTO series_lookup (series, snapshot, candidate, poster, checked, backdrop) VALUES (?, ?, ?, ?, ?, ?)")
                    for x in e.seriesLookup ?? [] {
                        se.reset()
                        se.bindTo(1, x.series); se.bindTo(2, x.snapshot); se.bindTo(3, x.candidate?.jsonText()); se.bindTo(4, x.poster); se.bindTo(5, x.checked)
                        se.bindTo(6, x.backdrop)
                        try se.done()
                        r.series += db.changedLines
                    }
                    let g = try db.instruction("INSERT OR IGNORE INTO separated (a, b) VALUES (?, ?)")
                    for pair in e.separated where pair.count == 2 {
                        guard let a = newNumber[pair[0]], let b = newNumber[pair[1]], a != b else { continue }
                        g.reset(); g.bindTo(1, min(a, b)); g.bindTo(2, max(a, b))
                        try g.done()
                        r.separated += 1
                    }
                    if probe { throw ImportProbe() }
                }
            }
        } catch is ImportProbe {
            db.withLock { profileMemory = nil; kidsPinMemory = nil }
            return r
        } catch {
            db.withLock { profileMemory = nil; kidsPinMemory = nil }   // do not keep rolled-back profiles in memory
            throw error
        }
        // Variants of one old title now lie in several: like "consolidate duplicate movies"
        for ids in multiple {
            if case .consolidated = try duplicatesDecide(ids, consolidate: true) { r.consolidated += 1 }
        }
        db.withLock { profileMemory = nil; kidsPinMemory = nil }
        forget()
        for n in Set(changed) { sidecarsWrite(title: n) }
        return r
    }
}

extension Catalog {
    /// Without lock, in the import transaction. The default profile of the file takes over the
    /// default profile here (name, color, rating, PIN); another profile with the same name is
    /// reused (second import), otherwise created.
    func profileImport(_ all: [CatalogExport.Profile], now: Int64) throws -> (numbers: [Int64: Int64], standard: Int64) {
        profileMemory = nil
        guard let std = try standardNumberRaw() else { throw CatalogError.sqlite("no default profile") }
        let present = Dictionary(try profileRaw().filter { !$0.standard }.map { ($0.name, $0.number) }, uniquingKeysWith: { a, _ in a })
        var numbers: [Int64: Int64] = [:]
        for p in all {
            func bindTo(_ s: Instruction) {
                s.bindTo(1, p.name); s.bindTo(2, p.color); s.bindTo(3, p.symbol); s.bindTo(4, p.fsk.map(Int64.init))
                s.bindTo(5, Int64(p.showWithoutFsk ? 1 : 0)); s.bindTo(6, p.pin); s.bindTo(7, p.created); s.bindTo(8, p.changed ?? now)
            }
            if p.standard {
                let s = try db.instruction("UPDATE profile SET name = ?, color = ?, symbol = ?, fsk = ?, show_without_fsk = ?, pin = ?, created = ?, changed = ? WHERE id = ?")
                bindTo(s); s.bindTo(9, std)
                try s.done()
                numbers[p.nr] = std
            } else if let n = present[p.name] {
                numbers[p.nr] = n
            } else {
                let s = try db.instruction("INSERT INTO profile (name, color, symbol, fsk, show_without_fsk, pin, created, changed, child, age, only_released, times) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
                bindTo(s)
                s.bindTo(9, Int64(p.child == nil ? 0 : 1)); s.bindTo(10, p.child?.age.map(Int64.init)); s.bindTo(11, Int64(p.child?.onlyReleased == true ? 1 : 0))
                s.bindTo(12, p.child?.times.map(Self.timesText))
                try s.done()
                numbers[p.nr] = db.lastLine
            }
        }
        profileMemory = nil
        return (numbers, std)
    }
}

extension CatalogExport {
    /// Indented and sorted so two backups can be compared with diff.
    func text() throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try e.encode(self), as: UTF8.self) + "\n"
    }

    /// Reads a current file as it is; only a file that does not decode (an export from before 2.0.0 with German
    /// names) goes through `LegacyV1`. Translating a current file would break keys that are also old names
    /// (`profile` was the old plural `profiles`).
    static func off(_ text: String) throws -> CatalogExport {
        let data = Data(text.utf8)
        if let e = try? JSONDecoder().decode(CatalogExport.self, from: data) { return e }
        do { return try JSONDecoder().decode(CatalogExport.self, from: LegacyV1.storedData(data)) } catch {
            throw ImportError.format("\(error)".prefix(200).description)
        }
    }

    /// Variants from the converter (listed per title under `derivations`, not at the top of the file).
    var derivationsCount: Int { title.reduce(0) { $0 + ($1.derivations?.count ?? 0) } }

    /// One line for CLI, log and audit: "512 titles, 2 variants from the converter, 4 jobs".
    /// Checking the file with jq, the variants are under `.title[].derivations`.
    var summary: String {
        "\(title.count) titles, \(derivationsCount) variants from the converter, \(jobs?.count ?? 0) jobs"
    }

    /// File name for `Content-Disposition` and the CLI default.
    static func filename(_ now: Int64) -> String {
        "\(Product.identifier)-export-" + TimeFormat.iso(now).prefix(10) + ".json"
    }
}

// MARK: One source to a second server (server session 21, task 15 step 2)
//
// `import --source-from qu-old=/path/new`: places of the source `qu-old` now lie under `/path/new`
// (a source of this server or a folder in it). Before the scan the catalog remembers per file the
// variants from the export (`defaults`); if the scan finds a file of the same size there without
// variants, it creates titles and variants with the tech from the export instead of reading the header
// (disc images on a network drive), and takes over the header checksum.

extension Catalog {
    /// Variants of one file from the export.
    struct Default: Sendable {
        var nr: Int64
        var kind: TitleKind
        var identity: Identity
        var playlist: String
        var role: FileRole
        var fileKind: FileKind
        var tech: Tech
        var size: Int64
        var header: String?
        var sha256: String? = nil
    }

    /// Where a place from the export lies here: source path and path relative to it. With a mapping (`qu-old` ->
    /// folder) the source that contains the folder (longest match); otherwise the source with the same name.
    /// Without either, nil (recognition only by the relative path as before version 4).
    func targetPlace(_ o: CatalogExport.Place, match: [String: String]) -> (source: String, path: String)? {
        guard let q = o.source else { return nil }
        let all = db.withLock { sources }
        if let raw = match[q] {
            let folder = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
            guard let s = all.filter({ folder == $0.path || folder.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count })
            else { return nil }
            let under = folder == s.path ? "" : String(folder.dropFirst(s.path.count + 1)) + "/"
            // Converter results lie in `.conversions` of the root, below it relative to the original
            if let u = Posix.conversionFolders.map({ $0 + "/" }).first(where: { o.path.hasPrefix($0) }) {
                return (s.path, u + under + o.path.dropFirst(u.count))
            }
            return (s.path, under + o.path)
        }
        guard let s = all.first(where: { $0.id == q }) else { return nil }
        return (s.path, o.path)
    }

    /// Before the import scan: defaults per file (full path) from the variants of the export.
    /// Returns the number of files.
    @discardableResult
    func defaultsSet(_ e: CatalogExport, match: [String: String]) -> Int {
        var v: [String: [Default]] = [:]
        for t in e.title {
            for f in t.variants ?? [] {
                guard let z = targetPlace(f.place, match: match) else { continue }
                v[z.source + "/" + z.path, default: []].append(Default(
                    nr: t.nr, kind: TitleKind(rawValue: t.kind), identity: t.identity, playlist: f.place.playlist,
                    role: FileRole(rawValue: f.role), fileKind: FileKind(rawValue: f.kind), tech: f.tech,
                    size: f.place.size, header: f.header, sha256: f.sha256))
            }
        }
        db.withLock { defaults = v; defaultTitle = [:] }
        return v.count
    }

    /// In `followUp`: a file without variants with a default of the same size gets titles and variants
    /// from the export (a title of the export is created here once, even if its variants lie in
    /// several files). nil without a matching default; otherwise the new titles.
    func fromDefault(_ o: Place) throws -> [Int64]? {
        try db.withLock { () throws -> [Int64]? in
            guard let v = defaults[o.fullPath], v.allSatisfy({ $0.size == Int64(o.size) }) else { return nil }
            let empty = try db.instruction("SELECT 1 FROM variant WHERE place = ? LIMIT 1")
            empty.bindTo(1, o.id)
            guard try !empty.line() else { return nil }
            defaults[o.fullPath] = nil
            let now = Posix.now
            let newOnes = try db.transaction { () throws -> [Int64] in
                var newOnes: [Int64] = []
                for x in v {
                    let tid: Int64
                    if let t = defaultTitle[x.nr] { tid = t } else {
                        tid = try titleCreate(kind: x.kind, x.identity, now: now)
                        defaultTitle[x.nr] = tid
                        newOnes.append(tid)
                    }
                    try variantCreate(title: tid, place: o.id, playlist: x.playlist, role: x.role, kind: x.fileKind, tech: x.tech)
                }
                let s = try db.instruction("UPDATE file SET tech_status = (size || '-' || changed), header = coalesce(?, header), sha256 = coalesce(?, sha256) WHERE id = ?")
                s.bindTo(1, v.compactMap(\.header).first); s.bindTo(3, o.id)
                if let h = v.compactMap(\.sha256).first { s.bindTo(2, h) }
                try s.done()
                return newOnes
            }
            forgetWithoutLock(title: newOnes)
            logger.info("\(o.path): tech and \(v.count) variants from the export, header not read")
            return newOnes
        }
    }
}
