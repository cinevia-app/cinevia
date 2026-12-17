import FilmhortProtokoll

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch

/// Duenne POSIX-Schicht: Dateiinfos, Verzeichnislauf, Rechnername, Heimatverzeichnis.
/// Bewusst ohne Foundation, damit das statische Binary klein bleibt.
enum Posix {
    /// Prozess beenden (in einem `ParsableCommand` meint `exit` die Methode von ArgumentParser).
    static func ende(_ status: Int32) -> Never { exit(status) }

    /// SIGTERM und SIGINT abfangen: `aufraeumen` laeuft (blockierend), danach `exit(0)`.
    static func beiEndeSignal(_ aufraeumen: @escaping @Sendable (Int32) -> Void) -> [DispatchSourceSignal] {
        [SIGTERM, SIGINT].map { s in
            signal(s, SIG_IGN)
            let q = DispatchSource.makeSignalSource(signal: s, queue: .global())
            q.setEventHandler {
                aufraeumen(s)
                exit(0)
            }
            q.resume()
            return q
        }
    }

    struct Dateiinfo: Sendable, Equatable {
        var groesse: UInt64
        /// Unix-Sekunden der letzten Aenderung.
        var geaendert: Int64
        var istVerzeichnis: Bool
        var istDatei: Bool
        /// Geraet und Inode (`dev:ino`): gleich bei Hardlinks und bei Symlinks auf dieselbe Datei.
        var knoten: String = ""
    }

    /// Freie Bytes fuer Nutzer ohne root auf dem Dateisystem von `pfad` (statvfs); nil bei Fehler.
    @Sendable static func frei(_ pfad: String) -> Int64? {
        var s = statvfs()
        guard statvfs(pfad, &s) == 0 else { return nil }
        return Int64(s.f_bavail) * Int64(s.f_frsize)
    }

    static func info(_ pfad: String, folgeLinks: Bool = true) -> Dateiinfo? {
        var st = stat()
        let r = folgeLinks ? stat(pfad, &st) : lstat(pfad, &st)
        guard r == 0 else { return nil }
        return info(st)
    }

    static func info(_ st: stat) -> Dateiinfo {
        #if canImport(Darwin)
        let mtime = Int64(st.st_mtimespec.tv_sec)
        #else
        let mtime = Int64(st.st_mtim.tv_sec)
        #endif
        let art = st.st_mode & S_IFMT
        return Dateiinfo(groesse: UInt64(st.st_size), geaendert: mtime,
                         istVerzeichnis: art == S_IFDIR, istDatei: art == S_IFREG, knoten: "\(st.st_dev):\(st.st_ino)")
    }

    /// Unix-Sekunden der letzten Statusaenderung (`ctime`): wann die Datei an ihren Platz kam (Installation; `dpkg`
    /// behaelt die `mtime` aus dem Paket, die `ctime` nicht).
    static func statusGeaendert(_ pfad: String) -> Int64? {
        var st = stat()
        guard stat(pfad, &st) == 0 else { return nil }
        #if canImport(Darwin)
        return Int64(st.st_ctimespec.tv_sec)
        #else
        return Int64(st.st_ctim.tv_sec)
        #endif
    }

    /// `stat` (Links folgen); nil bei Fehler.
    static func dateistatus(_ pfad: String) -> stat? {
        var st = stat()
        return stat(pfad, &st) == 0 ? st : nil
    }

    static func istLink(_ pfad: String) -> Bool {
        var st = stat()
        return lstat(pfad, &st) == 0 && st.st_mode & S_IFMT == S_IFLNK
    }

    /// Pfad ohne Links (`realpath`); nil, wenn es ihn nicht gibt.
    static func echterPfad(_ pfad: String) -> String? {
        guard let r = realpath(pfad, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    /// Liegt `echt` (ohne Links) in einem der `wurzeln` (ebenfalls ohne Links)?
    static func liegtInnerhalb(_ echt: String, _ wurzeln: [String]) -> Bool {
        wurzeln.contains { w in w == "/" || echt == w || echt.hasPrefix(w + "/") }
    }

    /// Wo die offene Datei wirklich liegt (Linux: `/proc/self/fd`, macOS: `F_GETPATH`); nil, wenn unbekannt.
    /// Prueft nach dem `open`, ohne Fenster zwischen Pruefung und Oeffnen (Link nach dem Einlesen getauscht).
    static func pfad(fd: CInt) -> String? {
        #if canImport(Darwin)
        var puffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &puffer) != -1 else { return nil }
        return String(cString: puffer)
        #else
        var puffer = [CChar](repeating: 0, count: 4097)
        let n = readlink("/proc/self/fd/\(fd)", &puffer, 4096)
        guard n > 0 else { return nil }
        puffer[n] = 0
        return String(cString: puffer)
        #endif
    }

    /// Medien-Datei oeffnen (nur lesen) und pruefen, dass sie wirklich in einer der `wurzeln` liegt: ein Link in
    /// einer Quelle, der nach dem Einlesen auf eine fremde Datei (Datenverzeichnis, Schluessel) zeigt, wird
    /// nicht ausgeliefert (`EACCES`). `wurzeln` ohne Links (`echterPfad`); leer: keine Pruefung.
    static func oeffneInnerhalb(_ pfad: String, _ wurzeln: [String]) -> (fd: CInt, fehler: CInt) {
        let fd = open(pfad, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return (-1, errno) }
        guard !wurzeln.isEmpty else { return (fd, 0) }
        guard let echt = Posix.pfad(fd: fd), liegtInnerhalb(echt, wurzeln) else {
            close(fd)
            return (-1, EACCES)
        }
        return (fd, 0)
    }

    /// Namen in einem Verzeichnis, ohne "." und "..".
    static func eintraege(_ pfad: String) -> [String] {
        guard let d = opendir(pfad) else { return [] }
        defer { closedir(d) }
        var namen: [String] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if name != "." && name != ".." { namen.append(name) }
        }
        return namen.sorted()
    }

    /// Alle regulaeren Dateien unter `wurzel`, Pfade relativ. Versteckte Eintraege (".") und
    /// Verzeichnis-Links werden uebersprungen (keine Schleifen), Datei-Links verfolgt.
    static func dateien(unter wurzel: String) -> [(pfad: String, info: Dateiinfo)] { dateienUndVerwaiste(unter: wurzel).dateien }

    /// Wie `dateien(unter:)`, dazu die Pfade (relativ, ohne Endung der Sidecar), deren Sidecar im Ordner
    /// liegt, die Datei selbst aber nicht (verschoben oder geloescht; Server-Sitzung 19).
    static func dateienUndVerwaiste(unter wurzel: String) -> (dateien: [(pfad: String, info: Dateiinfo)], verwaist: [String]) {
        let r = durchlauf(unter: wurzel, regel: nil, quelle: wurzel)
        return (r.dateien, r.verwaist)
    }

    /// Durchlauf einer Quelle (oder eines Unterordners `wurzel` darin). Ohne `regel` wie `dateien(unter:)`: Ordner-Links
    /// uebersprungen, Datei-Links verfolgt. Mit `regel` (Linkregel.swift) folgt er Links auf Ordner und Dateien, wenn
    /// die Regel es erlaubt, und nennt in `links` jeden Ordner-Link sowie die Datei-Links, die aus den Quellen
    /// herausfuehren oder nicht verfolgt wurden (Pfade relativ zu `wurzel`). Schleifen: ein Ordner-Link, dessen Ziel
    /// der Ordner selbst oder einer darueber ist (auf dem Weg, den der Durchlauf gekommen ist), wird nicht verfolgt.
    static func durchlauf(unter wurzel: String, regel: Linkregel?, quelle: String)
        -> (dateien: [(pfad: String, info: Dateiinfo)], verwaist: [String], links: [Verlinkt]) {
        var ergebnis: [(String, Dateiinfo)] = []
        var verwaist: [String] = []
        var links: [Verlinkt] = []
        /// `echtHier`: der Ordner ohne Links; `kette`: die Ordner ohne Links, ueber die der Durchlauf bei jedem
        /// verfolgten Link gekommen ist (mit der Wurzel).
        func lauf(_ rel: String, _ echtHier: String, _ kette: [String]) {
            let voll = rel.isEmpty ? wurzel : wurzel + "/" + rel
            let alle = eintraege(voll)
            let namen = Set(alle)
            for name in alle where name.hasSuffix(Protokoll.sidecarEndung) && !name.hasPrefix(".") {
                let datei = String(name.dropLast(Protokoll.sidecarEndung.count))
                if !datei.isEmpty, !namen.contains(datei) { verwaist.append(rel.isEmpty ? datei : rel + "/" + datei) }
            }
            // Datei-Links ohne Ziel in diesem Ordner: ihre Sidecar gilt als verwaist (die Datei fehlt); eingefuegt hinter
            // den verwaisten dieses Ordners, vor denen der Unterordner
            let stelle = verwaist.count
            var ohneZiel: [String] = []
            defer {
                let dazu = ohneZiel.filter { namen.contains($0 + Protokoll.sidecarEndung) }.map { rel.isEmpty ? $0 : rel + "/" + $0 }
                if !dazu.isEmpty { verwaist.insert(contentsOf: dazu, at: stelle) }
            }
            // Versteckte Eintraege nicht, ausser dem Ordner der Umwandlungen in der Wurzel der Quelle.
            for name in alle where !name.hasPrefix(".") || (rel.isEmpty && name == umwandlungsordner) {
                let r = rel.isEmpty ? name : rel + "/" + name
                let p = wurzel + "/" + r
                let link = istLink(p)
                guard let i = info(p) else {
                    // Link ohne Ziel (Platte nicht eingehaengt): melden, damit die Dateien darunter im Katalog bleiben
                    if link, regel != nil {
                        // Ob Ordner oder Datei, ist ohne Ziel nicht zu sehen: nach der Endung
                        let medium = ["video", "abbild"].contains(Medienart.art(name))
                        links.append(Verlinkt(pfad: r, ziel: linkziel(p) ?? "", ordner: !medium, grund: .zielFehlt))
                        if medium { ohneZiel.append(name) }
                    }
                    continue
                }
                // Sidecars und halb hochgeladene Ergebnisse sind keine Dateien des Katalogs.
                let zaehlt = i.istDatei && !name.hasSuffix(Protokoll.sidecarEndung) && !name.hasSuffix(".teil")
                guard link else {
                    if i.istVerzeichnis { lauf(r, echtHier + "/" + name, kette) } else if zaehlt { ergebnis.append((r, i)) }
                    continue
                }
                guard let regel else {
                    if zaehlt { ergebnis.append((r, i)) }
                    continue
                }
                guard i.istVerzeichnis || zaehlt else { continue }
                guard let echt = echterPfad(p) else {
                    links.append(Verlinkt(pfad: r, ziel: linkziel(p) ?? "", ordner: i.istVerzeichnis, grund: .zielFehlt))
                    continue
                }
                var grund = regel.pruefen(link: p, echt: echt, quelle: quelle)
                if i.istVerzeichnis {
                    if grund == nil, (kette + [echtHier]).contains(where: { $0 == echt || echt == "/" || $0.hasPrefix(echt + "/") }) { grund = .schleife }
                    links.append(Verlinkt(pfad: r, ziel: echt, ordner: true, grund: grund))
                    if grund == nil { lauf(r, echt, kette + [echtHier]) }
                } else {
                    if grund != nil || !liegtInnerhalb(echt, regel.wurzeln) { links.append(Verlinkt(pfad: r, ziel: echt, ordner: false, grund: grund)) }
                    if grund == nil { ergebnis.append((r, i)) }
                }
            }
        }
        let echteWurzel = echterPfad(wurzel) ?? wurzel
        lauf("", echteWurzel, [])
        return (ergebnis, verwaist, links)
    }

    /// Ergebnisse von Umwandlern liegen hier, relativ zur Wurzel der Quelle des Originals.
    static let umwandlungsordner = ".umwandlungen"

    /// Ganze Datei, hoechstens `hoechstens` Bytes; nil, wenn nicht lesbar oder zu gross.
    /// Datei als Text, mit open/read bis EOF (fuer /proc und /sys: dort meldet `stat` die Groesse 0, und Foundation
    /// unter Linux liest sie falsch: `String(contentsOfFile:)` wirft, `FileManager.contents(atPath:)` lieferte Pufferreste;
    /// Abschlussprobe Server-Sitzung 83).
    static func text(_ pfad: String, hoechstens: Int = 4 << 20) -> String? {
        lesen(pfad, hoechstens: hoechstens).map { String(decoding: $0, as: UTF8.self) }
    }

    static func lesen(_ pfad: String, hoechstens: Int) -> [UInt8]? {
        let fd = open(pfad, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var r: [UInt8] = []
        var puffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = puffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, 65536) }
            if n < 0 { return nil }
            if n == 0 { return r }
            r += puffer[0..<n]
            if r.count > hoechstens { return nil }
        }
    }

    /// Schreibt `<pfad>.neu` und benennt um; Rechte 0644.
    /// Mit `wie` (die Mediendatei daneben) Gruppe und Leserechte wie dort (`rechteWie`).
    static func schreibeAtomar(_ pfad: String, _ b: [UInt8], wie: String? = nil) throws {
        let tmp = pfad + ".neu"
        // Nie einem Link folgen: neben Mediendateien (Sidecars) kann ein Fremder `<datei>.neu` als Link auf eine
        // Datei des Servers anlegen; O_TRUNC wuerde sie leeren. Darum erst entfernen, dann exklusiv anlegen.
        unlink(tmp)
        var fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        if fd < 0, errno == EEXIST {
            unlink(tmp)
            fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        }
        guard fd >= 0 else { throw PosixFehler.datei(tmp, errno) }
        rechteWie(fd, wie)
        let n = b.withUnsafeBytes { write(fd, $0.baseAddress, b.count) }
        let e = errno
        close(fd)
        guard n == b.count else { unlink(tmp); throw PosixFehler.datei(tmp, e) }
        guard rename(tmp, pfad) == 0 else { let e = errno; unlink(tmp); throw PosixFehler.datei(pfad, e) }
        Schreibzaehler.gemeinsam.datei(pfad, bytes: b.count)
    }

    /// Legt `pfad` neu an und schreibt `b`, nie ueber eine vorhandene Datei oder einem Link nach: erst `<pfad>.neu`, dann
    /// `link` (scheitert, wenn es den Namen schon gibt); kann das Dateisystem keine harten Links (exFAT, FAT), `rename`
    /// nach einer Pruefung. Fuer Dateien, die der Server in eine Quelle legt (`untertitel_erkennen`).
    static func schreibeNeu(_ pfad: String, _ b: [UInt8], wie: String? = nil) throws {
        guard info(pfad, folgeLinks: false) == nil else { throw PosixFehler.datei(pfad, EEXIST) }
        let tmp = pfad + ".neu"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw PosixFehler.datei(tmp, errno) }
        rechteWie(fd, wie)
        let n = b.withUnsafeBytes { write(fd, $0.baseAddress, b.count) }
        let e = errno
        close(fd)
        guard n == b.count else { unlink(tmp); throw PosixFehler.datei(tmp, e) }
        defer { unlink(tmp) }
        if link(tmp, pfad) != 0 {
            let e = errno
            guard e != EEXIST, info(pfad, folgeLinks: false) == nil, rename(tmp, pfad) == 0 else { throw PosixFehler.datei(pfad, e) }
        }
        Schreibzaehler.gemeinsam.datei(pfad, bytes: b.count)
    }

    /// Gruppe und Leserechte wie `wie` (Mediendatei neben einer Sidecar oder erkannten Untertiteln): unter systemd
    /// (`UMask=0027`) entstanden sie sonst als `filmhort:filmhort 0640`, die der Eigner der Filme nicht lesen kann (Lauf
    /// 60 am Pi). Schreiben darf nur der Dienst; die Gruppe nur, wenn er in ihr ist. Fehler zaehlen nicht.
    static func rechteWie(_ fd: Int32, _ wie: String?) {
        guard let wie else { return }
        var st = stat()
        guard stat(wie, &st) == 0 else { return }
        _ = fchown(fd, uid_t.max, st.st_gid)
        _ = fchmod(fd, (st.st_mode & 0o044) | 0o600)
    }

    static func ordnerAnlegen(_ pfad: String, rechte: mode_t = 0o755) throws {
        if info(pfad)?.istVerzeichnis == true { return }
        guard mkdir(pfad, rechte) == 0 || errno == EEXIST else { throw PosixFehler.datei(pfad, errno) }
    }

    /// Darf dieser Prozess in `ordner` eine Datei anlegen? nil = ja, sonst errno (EROFS unter ProtectSystem,
    /// EACCES nach Dateirechten). Die Probedatei verschwindet gleich wieder.
    static func schreibprobe(_ ordner: String) -> Int32? {
        let probe = ordner + "/.filmhort-schreibprobe-\(getpid())"
        let fd = open(probe, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return errno }
        close(fd)
        unlink(probe)
        return nil
    }

    static func umbenennen(_ von: String, _ nach: String) throws {
        guard rename(von, nach) == 0 else { throw PosixFehler.datei(nach, errno) }
    }

    static func loeschen(_ pfad: String) { unlink(pfad) }

    /// Letzter Teil eines Pfads (ohne NSString, Linux: FoundationEssentials).
    static func dateiname(_ pfad: String) -> String {
        pfad.split(separator: "/").last.map(String.init) ?? pfad
    }

    /// Ordner eines Pfads: `/a/b` -> `/a`, `/a` -> `/`, `a` -> `.`.
    static func elternordner(_ pfad: String) -> String {
        var p = Substring(pfad)
        while p.count > 1, p.hasSuffix("/") { p = p.dropLast() }
        guard let i = p.lastIndex(of: "/") else { return "." }
        return i == p.startIndex ? "/" : String(p[..<i])
    }

    /// Wie `loeschen`, aber mit Fehler (eine fehlende Datei ist keiner).
    static func loeschenPruefen(_ pfad: String) throws {
        guard unlink(pfad) == 0 || errno == ENOENT else { throw PosixFehler.datei(pfad, errno) }
    }

    static var heimat: String {
        if let h = getenv("HOME") { return String(cString: h) }
        if let pw = getpwuid(getuid()), let d = pw.pointee.pw_dir { return String(cString: d) }
        return "/tmp"
    }

    static var rechnername: String {
        var b = [CChar](repeating: 0, count: 256)
        guard gethostname(&b, b.count) == 0 else { return "server" }
        let n = zeichenkette(b)
        return n.split(separator: ".").first.map(String.init) ?? n
    }

    /// C-Zeichenkette aus einem Puffer bis zur ersten Null.
    static func zeichenkette(_ b: [CChar]) -> String {
        String(decoding: b.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static var istRoot: Bool { getuid() == 0 }

    static func beschreibbar(_ pfad: String) -> Bool { access(pfad, W_OK) == 0 }

    static var jetzt: Int64 { Int64(time(nil)) }

    /// Absoluter Pfad ohne Schraegstrich am Ende.
    static func absolut(_ pfad: String) -> String {
        var p = pfad
        if p.hasPrefix("~/") { p = heimat + p.dropFirst(1) }
        if !p.hasPrefix("/") {
            var b = [CChar](repeating: 0, count: Int(PATH_MAX))
            if getcwd(&b, b.count) != nil { p = zeichenkette(b) + "/" + p }
        }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

/// Zeitangaben fuer HTTP und JSON ohne Foundation.
enum Zeitformat {
    /// RFC 3339, z. B. 2026-11-08T15:00:00Z
    static func iso(_ sekunden: Int64) -> String {
        let (j, mo, t, h, mi, s) = DER.kalender(sekunden)
        return "\(z(j, 4))-\(z(mo, 2))-\(z(t, 2))T\(z(h, 2)):\(z(mi, 2)):\(z(s, 2))Z"
    }

    /// IMF-fixdate (RFC 9110 5.6.7), z. B. Sun, 08 Nov 2026 15:00:00 GMT
    static func http(_ sekunden: Int64) -> String {
        let (j, mo, t, h, mi, s) = DER.kalender(sekunden)
        let tage = ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"]
        let monate = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let tag = Int(((sekunden / 86400) % 7 + 7) % 7)
        return "\(tage[tag]), \(z(t, 2)) \(monate[mo - 1]) \(j) \(z(h, 2)):\(z(mi, 2)):\(z(s, 2)) GMT"
    }

    /// RFC 3339 lesen: `2026-11-08T15:00:00Z`, mit Bruchteil und Versatz (`+01:00`); sonst nil.
    static func ausISO(_ text: String) -> Int64? {
        let b = Array(text.utf8)
        func ziffern(_ von: Int, _ n: Int) -> Int? {
            guard von + n <= b.count else { return nil }
            var v = 0
            for c in b[von..<von + n] { guard c >= 0x30, c <= 0x39 else { return nil }; v = v * 10 + Int(c - 0x30) }
            return v
        }
        guard b.count >= 20, b[4] == 0x2D, b[7] == 0x2D, b[10] == 0x54 || b[10] == 0x74, b[13] == 0x3A, b[16] == 0x3A,
              let j = ziffern(0, 4), let mo = ziffern(5, 2), let t = ziffern(8, 2),
              let h = ziffern(11, 2), let mi = ziffern(14, 2), let s = ziffern(17, 2),
              (1...12).contains(mo), (1...31).contains(t), h < 24, mi < 60, s < 61 else { return nil }
        var i = 19
        if b[i] == 0x2E {   // Bruchteil, wird abgeschnitten
            i += 1
            let anfang = i
            while i < b.count, b[i] >= 0x30, b[i] <= 0x39 { i += 1 }
            guard i > anfang else { return nil }
        }
        guard i < b.count else { return nil }
        var versatz = 0
        if b[i] == 0x5A || b[i] == 0x7A { i += 1 } else {
            guard b[i] == 0x2B || b[i] == 0x2D, b.count == i + 6, b[i + 3] == 0x3A,
                  let vh = ziffern(i + 1, 2), let vm = ziffern(i + 4, 2), vh < 24, vm < 60 else { return nil }
            versatz = (vh * 3600 + vm * 60) * (b[i] == 0x2B ? 1 : -1)
            i += 6
        }
        guard i == b.count else { return nil }
        // days_from_civil (H. Hinnant)
        let y = mo <= 2 ? j - 1 : j
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (mo > 2 ? mo - 3 : mo + 9) + 2) / 5 + t - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let tage = era * 146097 + doe - 719468
        return Int64(tage) * 86400 + Int64(h * 3600 + mi * 60 + min(s, 59)) - Int64(versatz)
    }

    static func z(_ v: Int, _ n: Int) -> String {
        let s = String(v)
        return String(repeating: "0", count: max(0, n - s.count)) + s
    }
}

enum PosixFehler: Error, CustomStringConvertible {
    case datei(String, Int32)
    var description: String {
        switch self { case let .datei(p, e): "\(p): \(String(cString: strerror(e))) (errno \(e))" }
    }
}
