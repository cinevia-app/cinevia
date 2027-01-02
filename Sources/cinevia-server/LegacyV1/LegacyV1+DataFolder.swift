#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// Data folders and stored files of servers before 2.0.0: German file names are renamed at startup (before
/// anything opens them); German keys in stored JSON are translated when a file is read. Nothing is lost:
/// a file is only renamed when the new name does not exist yet.
extension LegacyV1 {
    /// Old path -> new path, relative to the data folder. Folders first, then the files in them.
    static let dataFiles: [(String, String)] = [
        ("aktualisierung", "update"),   // wire-compat for app build 18, remove after 2.0.0
        ("update/kanal-vertrauen.json", "update/channel-trust.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("update/stand.json", "update/snapshot.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("update/laufend.json", "update/running.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("update/auftrag.json", "update/job.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("update/ergebnis.json", "update/result.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("untertitel", "subtitles"),   // wire-compat for app build 18, remove after 2.0.0
        ("bilder", "images"),   // wire-compat for app build 18, remove after 2.0.0
        ("sicherungen", "backups"),   // wire-compat for app build 18, remove after 2.0.0
        ("katalog.sqlite", "catalog.sqlite"),   // wire-compat for app build 18, remove after 2.0.0
        ("katalog.sqlite-wal", "catalog.sqlite-wal"),   // wire-compat for app build 18, remove after 2.0.0
        ("katalog.sqlite-shm", "catalog.sqlite-shm"),   // wire-compat for app build 18, remove after 2.0.0
        ("zugang.sqlite", "access.sqlite"),   // wire-compat for app build 18, remove after 2.0.0
        ("zugang.sqlite-wal", "access.sqlite-wal"),   // wire-compat for app build 18, remove after 2.0.0
        ("zugang.sqlite-shm", "access.sqlite-shm"),   // wire-compat for app build 18, remove after 2.0.0
        ("abgleich.sqlite", "lookup.sqlite"),   // wire-compat for app build 18, remove after 2.0.0
        ("abgleich.sqlite-wal", "lookup.sqlite-wal"),   // wire-compat for app build 18, remove after 2.0.0
        ("abgleich.sqlite-shm", "lookup.sqlite-shm"),   // wire-compat for app build 18, remove after 2.0.0
        ("einstellungen.json", "settings.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("konfiguration.json", "configuration.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("quellen.json", "sources.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("wiederhergestellt.json", "restored.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("sicherung-geprueft.json", "backup-checked.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("tls/schluessel.pem", "tls/key.pem"),   // wire-compat for app build 18, remove after 2.0.0
        ("tls/zertifikat.pem", "tls/certificate.pem"),   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// File names inside a backup folder.
    static let backupFiles: [String: String] = Dictionary(uniqueKeysWithValues: dataFiles.filter { !$0.0.hasPrefix("update/") } + [
        ("stand.json", "snapshot.json"),   // wire-compat for app build 18, remove after 2.0.0
        ("aktualisierung/kanal-vertrauen.json", "update/channel-trust.json"),   // wire-compat for app build 18, remove after 2.0.0
    ])

    /// Lock file of a running server before 2.0.0 (current servers: `Backup.lockFile`).
    static let lockFile = "server.sperre"   // wire-compat for app build 18, remove after 2.0.0

    /// Does a server before 2.0.0 run with this data folder? Opening the existing lock file does not change it.
    static func oldServerRuns(_ folder: String) -> Bool {
        let fd = open(folder + "/" + lockFile, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    /// Renames old entries in `folder`; returns one line per renamed entry (for the log). Nothing while the old server
    /// still runs: its open databases would be renamed under it.
    static func migrateDataFolder(_ folder: String) -> [String] {
        var lines: [String] = []
        guard !oldServerRuns(folder) else {
            return ["Data folder: a server before 2.0 is still running with \(folder) (lock \(lockFile)); nothing renamed"]
        }
        for (old, new) in dataFiles {
            let o = folder + "/" + old, n = folder + "/" + new
            guard Posix.info(o, episodeLinks: false) != nil, Posix.info(n, episodeLinks: false) == nil else { continue }
            do {
                try Posix.renameItem(o, n)
                lines.append("Data folder: \(old) renamed to \(new)")
            } catch {
                lines.append("Data folder: \(old) could not be renamed to \(new) (\(error)); the old name is still read")
            }
        }
        return lines
    }

    /// Path to read: `path`, or its old name when only that exists.
    static func readPath(_ path: String) -> String {
        guard Posix.info(path) == nil else { return path }
        let folder = Posix.parentFolder(path), name = String(path.dropFirst(folder.count + 1))
        guard let old = dataFiles.first(where: { $0.1 == name })?.0 ?? backupFiles.first(where: { $0.value == name })?.key
        else { return path }
        let o = folder + "/" + old
        return Posix.info(o) != nil ? o : path
    }

    /// Keys of configuration.json before 2.0.0 (camelCase).
    static let configurationKeys: [String: String] = [
        "ab": "fromPoint",   // wire-compat for app build 18, remove after 2.0.0
        "abgleich": "lookup",   // wire-compat for app build 18, remove after 2.0.0
        "abgleichKontakt": "lookupContact",   // wire-compat for app build 18, remove after 2.0.0
        "adresse": "address",   // wire-compat for app build 18, remove after 2.0.0
        "aktualisierungKanal": "updateChannel",   // wire-compat for app build 18, remove after 2.0.0
        "aktualisierungKanalCA": "updateChannelCA",   // wire-compat for app build 18, remove after 2.0.0
        "aktualisierungKanalFingerabdruck": "updateChannelFingerprint",   // wire-compat for app build 18, remove after 2.0.0
        "alt": "old",   // wire-compat for app build 18, remove after 2.0.0
        "anfragenJeSekunde": "requestsPerSecond",   // wire-compat for app build 18, remove after 2.0.0
        "anfragenSpitze": "requestsPeak",   // wire-compat for app build 18, remove after 2.0.0
        "auditTage": "auditDays",   // wire-compat for app build 18, remove after 2.0.0
        "beiseite": "aside",   // wire-compat for app build 18, remove after 2.0.0
        "bestandsliste": "inventoryList",   // wire-compat for app build 18, remove after 2.0.0
        "caDatei": "caFile",   // wire-compat for app build 18, remove after 2.0.0
        "corsUrspruenge": "corsOrigins",   // wire-compat for app build 18, remove after 2.0.0
        "dateien": "files",   // wire-compat for app build 18, remove after 2.0.0
        "doppelReparatur": "doubleRepair",   // wire-compat for app build 18, remove after 2.0.0
        "doppelReparaturProbe": "doubleRepairProbe",   // wire-compat for app build 18, remove after 2.0.0
        "einlesenAlleSekunden": "ingestAllSeconds",   // wire-compat for app build 18, remove after 2.0.0
        "einlesenNachRuheSekunden": "ingestAfterIdleSeconds",   // wire-compat for app build 18, remove after 2.0.0
        "einrichtungSuchorte": "setupSearchPlaces",   // wire-compat for app build 18, remove after 2.0.0
        "eintraege": "items",   // wire-compat for app build 18, remove after 2.0.0
        "fingerabdruck": "fingerprint",   // wire-compat for app build 18, remove after 2.0.0
        "fortschrittSichernSekunden": "progressSaveSeconds",   // wire-compat for app build 18, remove after 2.0.0
        "gesetztAm": "setAt",   // wire-compat for app build 18, remove after 2.0.0
        "inhalt": "content",   // wire-compat for app build 18, remove after 2.0.0
        "kanal": "channel",   // wire-compat for app build 18, remove after 2.0.0
        "leerlaufSekunden": "idleSeconds",   // wire-compat for app build 18, remove after 2.0.0
        "linksNachAussen": "linksAfterOutside",   // wire-compat for app build 18, remove after 2.0.0
        "logStufe": "logLevel",   // wire-compat for app build 18, remove after 2.0.0
        "mcpKopplung": "mcpPairing",   // wire-compat for app build 18, remove after 2.0.0
        "meldung": "message",   // wire-compat for app build 18, remove after 2.0.0
        "nilWennLeer": "nilIfEmpty",   // wire-compat for app build 18, remove after 2.0.0
        "pairingOffen": "pairingOpen",   // wire-compat for app build 18, remove after 2.0.0
        "platzMindestensMb": "spaceAtLeastMb",   // wire-compat for app build 18, remove after 2.0.0
        "puffer": "buffer",   // wire-compat for app build 18, remove after 2.0.0
        "quelle": "source",   // wire-compat for app build 18, remove after 2.0.0
        "quellen": "sources",   // wire-compat for app build 18, remove after 2.0.0
        "rechner": "computer",   // wire-compat for app build 18, remove after 2.0.0
        "schluessel": "key",   // wire-compat for app build 18, remove after 2.0.0
        "sicherungBehalten": "backupKeep",   // wire-compat for app build 18, remove after 2.0.0
        "sicherungOrdner": "backupFolder",   // wire-compat for app build 18, remove after 2.0.0
        "sicherungTaeglich": "backupDaily",   // wire-compat for app build 18, remove after 2.0.0
        "stand": "snapshot",   // wire-compat for app build 18, remove after 2.0.0
        "titel": "title",   // wire-compat for app build 18, remove after 2.0.0
        "tmdbSchluessel": "tmdbKey",   // wire-compat for app build 18, remove after 2.0.0
        "tokenLaufzeitTage": "tokenRuntimeDays",   // wire-compat for app build 18, remove after 2.0.0
        "umwandlungGleichzeitig": "conversionConcurrent",   // wire-compat for app build 18, remove after 2.0.0
        "umwandlungJeTag": "conversionPerDay",   // wire-compat for app build 18, remove after 2.0.0
        "umwandlungNachtfenster": "conversionNightWindow",   // wire-compat for app build 18, remove after 2.0.0
        "umwandlungReihenfolge": "conversionOrder",   // wire-compat for app build 18, remove after 2.0.0
        "umwandlungenJeTag": "conversionsPerDay",   // wire-compat for app build 18, remove after 2.0.0
        "untertitelAutomatisch": "subtitleAutomatic",   // wire-compat for app build 18, remove after 2.0.0
        "untertitelJeTag": "subtitlePerDay",   // wire-compat for app build 18, remove after 2.0.0
        "untertitelSprachen": "subtitleLanguages",   // wire-compat for app build 18, remove after 2.0.0
        "verbindungenGesamt": "connectionsTotal",   // wire-compat for app build 18, remove after 2.0.0
        "verbindungenJeClient": "connectionsPerClient",   // wire-compat for app build 18, remove after 2.0.0
        "von": "from",   // wire-compat for app build 18, remove after 2.0.0
        "vorauslesenMiB": "readAheadMiB",   // wire-compat for app build 18, remove after 2.0.0
        "wartetAuf": "waitingOn",   // wire-compat for app build 18, remove after 2.0.0
        "wartetSeit": "waitingSince",   // wire-compat for app build 18, remove after 2.0.0
        "webOrdner": "webFolder",   // wire-compat for app build 18, remove after 2.0.0
        "zeit": "time",   // wire-compat for app build 18, remove after 2.0.0
        "zertifikat": "certificate",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// configuration.json with old keys (and old enum values) translated; unchanged when it has none.
    static func configurationData(_ data: Data) -> Data {
        guard let v = try? JSONValue.readInto(data), case let .object(o) = v,
              o.keys.contains(where: { configurationKeys[$0] != nil }) else { return data }
        var r: [String: JSONValue] = [:]
        for (k, x) in o { r[configurationKeys[k] ?? k] = storedJSON(x, key: configurationKeys[k] ?? k) }
        return (try? Data(JSONValue.object(r).jsonText(pretty: false).utf8)) ?? data
    }

    /// Stored JSON (settings, sidecars, exports, backups) with old keys and values translated.
    static func storedData(_ data: Data) -> Data {
        guard let v = try? JSONValue.readInto(data) else { return data }
        let n = storedJSON(v)
        guard n != v, let t = try? n.jsonText(pretty: false) else { return data }
        return Data(t.utf8)
    }

    /// Keys of the update state (`stand.json`) that were neither on the wire nor in configuration.json.  // language-check: german-data
    static let updateKeys: [String: String] = [
        "archiv": "archive",   // wire-compat for app build 18, remove after 2.0.0
        "seit": "since",   // wire-compat for app build 18, remove after 2.0.0
        "signatur": "signature",   // wire-compat for app build 18, remove after 2.0.0
    ]

    /// Stored JSON of the server itself (channel trust, sources, update state) translated: camelCase keys, the
    /// snake_case keys of protocol 1 and its values (`zustand: laeuft`).  // language-check: german-data
    static func camelData(_ data: Data) -> Data {
        func walk(_ v: JSONValue, _ parent: String?) -> JSONValue {
            switch v {
            case .object(let o):
                var r: [String: JSONValue] = [:]
                for (k, x) in o {
                    let n = configurationKeys[k] ?? storedKeys[k] ?? updateKeys[k] ?? key(k, keys)
                    r[n] = walk(x, n)
                }
                return .object(r)
            case .list(let l): return .list(l.map { walk($0, parent) })
            case .text(let s):
                // `reason` holds a code here, in the database it is free text
                if let p = parent, p != "reason", freeText.contains(p) { return v }
                return .text(values[s] ?? s)
            default: return v
            }
        }
        guard let v = try? JSONValue.readInto(data) else { return data }
        let n = walk(v, nil)
        guard n != v, let t = try? n.jsonText(pretty: false) else { return data }
        return Data(t.utf8)
    }
}

extension LegacyV1 {
    /// Audit entries written before 2.0 name a client address as `adresse:<ip>`; read as `address:<ip>`.
    static func auditSource(_ from: String) -> String {
        from.hasPrefix("adresse:") ? "address:" + from.dropFirst(8) : from   // wire-compat for app build 18, remove after 2.0.0
    }
}

extension LegacyV1 {
    /// Snapshot folders of servers before 2.0 (`sicherung-2026-11-10T033000Z`): still listed, restored and cleaned up.
    static let backupPrefix = "sicherung-"   // wire-compat for app build 18, remove after 2.0.0
}
