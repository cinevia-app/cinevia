#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortProtokoll

/// `GET /einrichtung/laufwerke` (Server-Sitzung 31): eingehaengte Laufwerke ohne die des Systems, je
/// Laufwerk die Ordner mit den meisten Videos und Abbildern. Damit schlaegt der Web-Client bei der
/// Einrichtung Quellen vor, ohne dass der Nutzer Pfade kennen muss.
enum Laufwerkssuche {
    /// Dateisysteme, auf denen Filme liegen koennen (Linux-Namen aus mountinfo, macOS aus `f_fstypename`).
    static let echteTypen: Set<String> = Set([
        "ext2", "ext3", "ext4", "xfs", "btrfs", "f2fs", "jfs", "reiserfs", "zfs", "exfat", "vfat", "msdos", "fat",
        "ntfs", "ntfs3", "fuseblk", "fuse.exfat", "fuse.ntfs-3g", "hfsplus", "hfs", "apfs", "udf",
    ]).union(Laufwerk.netzTypen)
    /// Einhaengepunkte des Systems (und alles darunter, ausser `/run/media` und `/media`).
    static let system = ["/", "/boot", "/efi", "/usr", "/var", "/etc", "/opt", "/tmp", "/proc", "/sys", "/dev", "/run",
                         "/snap", "/srv/docker", "/var/lib", "/home", "/root", "/System", "/private"]
    static let erlaubtUnterSystem = ["/run/media/", "/media/", "/mnt/", "/srv/", "/Volumes/"]
    static let tiefe = 3
    static let hoechstensEintraege = 20_000
    static let hoechstensVorschlaege = 8
    static let endungen = Medienart.video.union(Medienart.abbild)
    /// Ordner ohne Filme (Papierkorb, Systemordner von Windows und macOS).
    static let auslassen: Set<String> = ["lost+found", "$RECYCLE.BIN", "System Volume Information", "RECYCLER", "@eaDir"]

    /// Ein Einhaengepunkt kommt in Frage: echtes Dateisystem, nicht das System selbst.
    static func kommtInFrage(_ punkt: String, typ: String) -> Bool {
        guard echteTypen.contains(typ) || typ.hasPrefix("fuse.") && typ != "fuse.portal" && typ != "fuse.gvfsd-fuse" else { return false }
        if erlaubtUnterSystem.contains(where: { punkt.hasPrefix($0) }) { return true }
        if ["/media", "/mnt", "/srv"].contains(punkt) { return true }
        return !system.contains { punkt == $0 || ($0 != "/" && punkt.hasPrefix($0 + "/")) }
    }

    /// Einhaengepunkte mit Typ: Linux aus `/proc/self/mountinfo`, macOS die Eintraege in `/Volumes`
    /// ohne das Startvolume.
    static func einhaengepunkte() -> [(punkt: String, typ: String)] {
        #if canImport(Darwin)
        var start = stat()
        guard stat("/", &start) == 0 else { return [] }
        return Posix.eintraege("/Volumes").compactMap { name in
            let p = "/Volumes/" + name
            var st = stat(), s = statfs()
            guard !Posix.istLink(p), stat(p, &st) == 0, st.st_dev != start.st_dev, statfs(p, &s) == 0 else { return nil }
            let typ = withUnsafeBytes(of: s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return (p, typ)
        }
        #else
        let text = Posix.lesen("/proc/self/mountinfo", hoechstens: 4 << 20).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return Laufwerk.mountinfo(text)
        #endif
    }

    /// Vorschlaege fuer alle Laufwerke und `suchorte` (Konfiguration `einrichtungSuchorte`).
    static func laufwerke(einhaengungen: [(punkt: String, typ: String)] = einhaengepunkte(), suchorte: [String] = [],
                          istQuelle: (String) -> Bool) -> [FilmhortProtokoll.Laufwerk] {
        var gesehen = Set<String>()
        var ziele: [(String, String?)] = []
        for (p, t) in einhaengungen where kommtInFrage(p, typ: t) && !gesehen.contains(p) {
            // Unter einem anderen Kandidaten eingehaengt (Bind-Mount, Unterlaufwerk): eigener Eintrag
            gesehen.insert(p)
            ziele.append((p, t))
        }
        for s in suchorte.map(Posix.absolut) where !gesehen.contains(s) && Posix.info(s)?.istVerzeichnis == true {
            gesehen.insert(s)
            ziele.append((s, nil))
        }
        return ziele.map { pfad, typ in
            var v = statvfs()
            let ok = statvfs(pfad, &v) == 0
            let funde = durchsuchen(pfad)
            let vorschlaege = vorschlagen(pfad, funde).map {
                FilmhortProtokoll.Laufwerk.Vorschlag(pfad: $0.pfad, videos: $0.videos, istQuelle: istQuelle($0.pfad))
            }
            return FilmhortProtokoll.Laufwerk(pfad: pfad, dateisystem: typ ?? "ordner",
                                              groesse: ok ? Int64(v.f_blocks) * Int64(v.f_frsize) : nil,
                                              frei: ok ? Int64(v.f_bavail) * Int64(v.f_frsize) : nil,
                                              istQuelle: istQuelle(pfad), vorschlaege: vorschlaege)
        }
    }

    /// Videos je Ordner (mit allen Unterordnern bis `tiefe`), Pfade absolut. Versteckte Eintraege,
    /// Links auf Ordner und `auslassen` bleiben aussen vor; hoechstens `hoechstens` Eintraege.
    static func durchsuchen(_ wurzel: String, tiefe: Int = tiefe, hoechstens: Int = hoechstensEintraege) -> [String: Int] {
        var zahl: [String: Int] = [:]
        var offen: [(String, Int)] = [(wurzel, 0)]
        var gelesen = 0
        while !offen.isEmpty, gelesen < hoechstens {
            let (ordner, t) = offen.removeFirst()
            for name in Posix.eintraege(ordner) where !name.hasPrefix(".") && !auslassen.contains(name) {
                gelesen += 1
                if gelesen > hoechstens { break }
                let p = ordner == "/" ? "/" + name : ordner + "/" + name
                guard let i = Posix.info(p, folgeLinks: false) else { continue }
                if i.istVerzeichnis {
                    // Ordner einer Disc (VIDEO_TS, BDMV) zaehlen als ein Video; ihr Inhalt nicht noch einmal
                    if name == "VIDEO_TS" || name == "BDMV" { anrechnen(ordner, wurzel, &zahl); continue }
                    if t + 1 < tiefe { offen.append((p, t + 1)) }
                } else if i.istDatei, let punkt = name.lastIndex(of: "."), endungen.contains(name[name.index(after: punkt)...].lowercased()) {
                    anrechnen(ordner, wurzel, &zahl)
                }
            }
        }
        return zahl
    }

    /// Zaehlt einen Fund im Ordner und in allen Ordnern darueber bis zur Wurzel.
    private static func anrechnen(_ ordner: String, _ wurzel: String, _ zahl: inout [String: Int]) {
        var o = ordner
        while true {
            zahl[o, default: 0] += 1
            guard o != wurzel, o.count > wurzel.count, let s = o.lastIndex(of: "/") else { break }
            o = s == o.startIndex ? "/" : String(o[..<s])
        }
    }

    /// Das Laufwerk selbst (wenn es Videos hat), dann die Ordner mit den meisten. Ein Unterordner faellt
    /// weg, wenn ein Ordner darueber (unterhalb des Laufwerks) dieselben Videos hat: der hoehere nimmt
    /// auch spaeter hinzugekommene Filme daneben mit.
    static func vorschlagen(_ wurzel: String, _ zahl: [String: Int]) -> [(pfad: String, videos: Int)] {
        guard let alle = zahl[wurzel], alle > 0 else { return [] }
        let ordner = zahl.filter { $0.key != wurzel && $0.value > 0 }
        let schmal = ordner.filter { k, v in
            !ordner.contains { k.hasPrefix($0.key + "/") && $0.value == v }
        }
        let sortiert = schmal.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return [(wurzel, alle)] + sortiert.prefix(hoechstensVorschlaege - 1).map { ($0.key, $0.value) }
    }
}
