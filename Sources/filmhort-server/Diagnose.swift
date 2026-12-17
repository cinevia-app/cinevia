import FilmhortProtokoll
import NIOConcurrencyHelpers

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Diagnose fuer jeden, der Cinevia betreibt (Auftrag 77, Punkt 3): System, Dienst, Ordner und Rechte, Netz, Bonjour,
/// Speicher, letzte Warnungen. Je Punkt ein Stand (`ok`, `hinweis`, `problem`) und, wo etwas zu tun ist, der naechste
/// Schritt. Ohne Geheimnisse: keine Tokens, Schluessel, Kopplungscodes, TMDB-Schluessel. Zwei Wege mit demselben Kern:
/// das MCP-Werkzeug `diagnose` im laufenden Server und der Befehl `cinevia-server diagnose` am Rechner (dann auch, wenn
/// der Dienst nicht laeuft; mit Blick auf systemd und das Journal).
///
/// `bericht_erstellen` / `diagnose --bericht`: dieselben Punkte als fertiger Text fuer ein GitHub-Issue, durch
/// `Diagnose.schwaerzen`: Tokens, Codes, Nutzernamen in Pfaden, Rechnername und Adressen gekuerzt.
enum Diagnose {
    enum Stand: String, Codable, Sendable { case ok, hinweis, problem }

    struct Punkt: Codable, Sendable, Equatable {
        var bereich: String
        var name: String
        var stand: Stand
        var text: String
        var naechsterSchritt: String?
        enum CodingKeys: String, CodingKey { case bereich, name, stand, text, naechsterSchritt = "naechster_schritt" }
    }

    struct Ergebnis: Codable, Sendable {
        var version: String
        var system: String
        var zeit: String
        var probleme: Int
        var hinweise: Int
        var punkte: [Punkt]
        var warnungen: [String]
    }

    /// Was die Diagnose braucht; im Server aus dem laufenden Zustand, im Befehl aus konfiguration.json.
    struct Lage: Sendable {
        var datenverzeichnis: String
        var konfiguration: Konfiguration
        var konfigurationsdatei: String
        /// Quellen mit Pfad (aus quellen.json und konfiguration.json); im Server die des Katalogs.
        var quellen: [String]
        var sicherungOrdner: String?
        /// Im Server: seit wann er laeuft, wie viele Titel er kennt. Im Befehl nil.
        var laeuftSeit: Int64? = nil
        var titel: Int? = nil
        var eingerichtet: Bool? = nil
        /// Im Befehl: Zustand des Dienstes und Warnungen aus dem Journal (`systemctl`, `journalctl`).
        var dienst: String? = nil
        var journal: [String] = []
        /// Im Befehl ohne root: Datenverzeichnis und Konfiguration des Dienstes sind nicht lesbar. Was davon abhaengt,
        /// heisst dann "nicht pruefbar" statt falsch "fehlt" oder "nicht beschreibbar" (Linux-Befund Server-Sitzung 78).
        var ohneRecht = false
        /// Wartende Kopplungen (Geraet und Restzeit in Sekunden, ohne Code); nil = nicht gefragt (Server laeuft nicht).
        var kopplungen: [WartendeKopplung]? = nil
    }

    struct WartendeKopplung: Sendable, Equatable {
        var geraet: String
        var rest: Int64
    }

    // MARK: Warnungen im Arbeitsspeicher

    /// Die letzten Warnungen und Fehler des Logs (beide Log-Handler legen sie hier ab). Im Dienst darf der Server das
    /// Journal nicht lesen; so sieht `diagnose` trotzdem, was zuletzt schiefging.
    static let warnspeicher = NIOLockedValueBox<[String]>([])
    static let warnspeicherGroesse = 40

    static func merken(_ stufe: String, _ text: String) {
        let zeile = "\(Zeitformat.iso(Posix.jetzt)) \(stufe) \(text.prefix(400))"
        warnspeicher.withLockedValue { l in
            l.append(zeile)
            if l.count > warnspeicherGroesse { l.removeFirst(l.count - warnspeicherGroesse) }
        }
    }

    // MARK: Erheben

    static func erheben(_ lage: Lage) -> Ergebnis {
        var p: [Punkt] = []
        func dazu(_ bereich: String, _ name: String, _ stand: Stand, _ text: String, _ schritt: String? = nil) {
            p.append(Punkt(bereich: bereich, name: name, stand: stand, text: text, naechsterSchritt: schritt))
        }
        let sys = systemText()

        // System
        dazu("system", "system", .ok, sys)
        #if arch(arm)
        dazu("system", "architektur", .problem, "32-Bit-System", "Raspberry Pi OS 64-Bit aufspielen")
        #endif
        if let (gesamt, frei) = arbeitsspeicher() {
            let s: Stand = frei < 100 << 20 ? .hinweis : .ok
            dazu("system", "arbeitsspeicher", s, "\(mb(gesamt)) gesamt, \(mb(frei)) verfuegbar",
                 s == .ok ? nil : "andere Programme pruefen (top); der Server braucht etwa 50 MB, je HLS-Wiedergabe 100 MB mehr")
        }

        // Dienst
        if let seit = lage.laeuftSeit {
            dazu("dienst", "server", .ok, "laeuft seit \(Zeitformat.iso(seit)) (\(Posix.jetzt - seit) s), Version \(Produkt.version)"
                 + (systemd ? ", als systemd-Dienst" : ", von Hand gestartet") + ", Nutzer \(nutzername)")
        } else if let d = lage.dienst {
            let aktiv = d.hasPrefix("active")
            dazu("dienst", "server", aktiv ? .ok : .problem, "\(Produkt.kennung)-server.service: \(d)",
                 aktiv ? nil : "journalctl -u \(Produkt.kennung)-server -n 50 lesen; Start: sudo systemctl restart \(Produkt.kennung)-server")
        }
        if let k = lage.kopplungen, !k.isEmpty {
            // Ohne Code (Diagnose und Bericht enthalten keine Geheimnisse); den zeigt `kopplung`
            let liste = k.map { "\($0.geraet) (noch \(KopplungBefehl.restzeit($0.rest)))" }.joined(separator: ", ")
            dazu("dienst", "kopplung", .hinweis, (k.count == 1 ? "ein Geraet wartet auf die Kopplung: " : "\(k.count) Geraete warten auf die Kopplung: ") + liste,
                 "Code zeigen: sudo \(Produkt.kennung)-server kopplung (oder im Browser /web/#/kopplung)")
        }
        if let e = lage.eingerichtet {
            dazu("dienst", "einrichtung", e ? .ok : .hinweis, e ? "eingerichtet" : "noch nicht eingerichtet",
                 e ? nil : "im Browser https://<rechner>.local:\(lage.konfiguration.port)/web/ oeffnen und Zugang anlegen")
        }
        if Posix.info("/var/lib/\(Produkt.alteKennung)", folgeLinks: false)?.istVerzeichnis == true, Umzug.hatStand("/var/lib/\(Produkt.alteKennung)") {
            dazu("dienst", "alter_name", .hinweis, "unter /var/lib/\(Produkt.alteKennung) liegt noch ein Stand von vor der Umbenennung",
                 "einmal sudo ./install.sh aus dem neuen Archiv (zieht Nutzer, Daten und Konfiguration um)")
        }

        // Ordner und Rechte
        let d = lage.datenverzeichnis
        // Ohne root: Konfiguration nicht lesbar -> Quellen und Sicherung unbekannt
        let konfigUnbekannt = lage.ohneRecht && access(lage.konfigurationsdatei, R_OK) != 0
        let nichtPruefbar = "ohne root nicht pruefbar", mitSudo = "sudo \(Produkt.kennung)-server diagnose"
        if lage.ohneRecht, Posix.info(d)?.istVerzeichnis == true, !Posix.beschreibbar(d) {
            dazu("ordner", "daten", .hinweis, "\(d) vorhanden, \(nichtPruefbar)", mitSudo)
        } else if Posix.info(d)?.istVerzeichnis != true {
            dazu("ordner", "daten", .problem, "Datenverzeichnis fehlt", "Dienst einmal starten oder install.sh erneut ausfuehren")
        } else if !Posix.beschreibbar(d) {
            dazu("ordner", "daten", .problem, "Datenverzeichnis nicht beschreibbar fuer \(nutzername)",
                 "sudo chown -R \(Produkt.kennung):\(Produkt.kennung) \(d)")
        } else {
            dazu("ordner", "daten", .ok, "\(d), \(platz(d))")
        }
        if konfigUnbekannt {
            dazu("ordner", "konfiguration", .hinweis, "\(lage.konfigurationsdatei) \(nichtPruefbar)", mitSudo)
            dazu("ordner", "quellen", .hinweis, "Quellen \(nichtPruefbar)", mitSudo)
        } else {
            dazu("ordner", "konfiguration", Posix.info(lage.konfigurationsdatei) != nil ? .ok : .hinweis,
                 Posix.info(lage.konfigurationsdatei) != nil ? lage.konfigurationsdatei : "\(lage.konfigurationsdatei) fehlt (Vorgaben gelten)")
        }
        if !konfigUnbekannt, lage.quellen.isEmpty {
            dazu("ordner", "quellen", .hinweis, "keine Quelle eingerichtet", "im Browser unter Quellen den Ordner mit den Filmen waehlen")
        }
        for (i, q) in lage.quellen.enumerated() {
            let name = "quelle_\(i + 1)"
            guard let info = Posix.info(q), info.istVerzeichnis else {
                dazu("ordner", name, .problem, "\(q) fehlt oder ist kein Ordner", "Platte eingehaengt? mount, /etc/fstab; sonst Quelle im Browser entfernen")
                continue
            }
            if access(q, R_OK | X_OK) != 0 {
                dazu("ordner", name, .problem, "\(q) nicht lesbar fuer \(nutzername)",
                     "Platte unter /srv einhaengen oder Leserecht geben (sudo setfacl -R -m u:\(Produkt.kennung):rX \(q)); docs/betrieb.md, Platten")
                continue
            }
            let videos = zaehleVideos(q, hoechstens: 2000)
            let schreiben = Posix.beschreibbar(q)
            var text = "\(q), lesbar, \(videos >= 2000 ? "2000+" : String(videos)) Videodateien (oberste 3 Ebenen), \(platz(q))"
            if !schreiben && lage.konfiguration.sidecars { text += ", nicht beschreibbar (keine <datei>.mediathek.json)" }
            dazu("ordner", name, videos == 0 ? .hinweis : .ok, text,
                 videos == 0 ? "richtiger Ordner? Unterordner mit .mkv/.mp4/.iso erwartet" : nil)
            // Ergebnisse von Umwandlern (Server-Sitzung 85: am Pi 500 beim Abliefern nach 20 min Rechnen)
            let (stand, ztext, schritt) = Self.umwandlungsziele(q)
            dazu("ordner", name + "_ergebnisse", stand, ztext, schritt)
        }
        if konfigUnbekannt {
            dazu("ordner", "sicherung", .hinweis, "Sicherung \(nichtPruefbar)", mitSudo)
        } else if let s = lage.sicherungOrdner, !s.isEmpty {
            let da = Posix.info(s)?.istVerzeichnis == true
            dazu("ordner", "sicherung", da && Posix.beschreibbar(s) ? .ok : .problem,
                 da ? "\(s)\(Posix.beschreibbar(s) ? "" : " nicht beschreibbar"), \(platz(s))" : "\(s) fehlt",
                 da && Posix.beschreibbar(s) ? nil : "Platte eingehaengt? Ordner anlegen und \(Produkt.kennung) gehoeren lassen")
        } else {
            dazu("ordner", "sicherung", .hinweis, "keine taegliche Sicherung eingestellt",
                 "im Browser unter Einstellungen einen Ordner auf einer anderen Platte als der Systemkarte waehlen")
        }

        // Netz und Bonjour
        let k = lage.konfiguration
        dazu("netz", "port", .ok, "Port \(k.port), \(k.tls ? "HTTPS (selbst signiert oder eigenes Zertifikat)" : "HTTP ohne TLS")")
        let schnittstellen = MDNSResponder.schnittstellen()
        if schnittstellen.isEmpty {
            dazu("netz", "schnittstellen", .problem, "keine Netzschnittstelle mit IPv4 und Multicast", "Netzwerkkabel/WLAN pruefen (ip addr)")
        } else {
            dazu("netz", "schnittstellen", .ok, schnittstellen.map { "\($0.name) \($0.adresse.map(String.init).joined(separator: "."))" }.joined(separator: ", "))
        }
        let dienste = ([Produkt.bonjourDienst] + Produkt.bonjourDiensteAlt).joined(separator: " und ")
        dazu("bonjour", "ankuendigung", k.bonjour ? .ok : .hinweis,
             k.bonjour ? "an: \(dienste) als \(Posix.rechnername)" : "aus (bonjour: false oder --ohne-bonjour)",
             k.bonjour ? nil : "Geraete finden den Server nur ueber die Adresse; im Container network_mode: host")

        // Speicher (Prozess)
        if let rss = eigenerSpeicher() {
            dazu("speicher", "server", rss > 1 << 30 ? .hinweis : .ok, "Arbeitsspeicher des Servers \(mb(rss))")
        }
        if let t = lage.titel { dazu("speicher", "katalog", .ok, "\(t) Titel im Katalog") }

        // Warnungen
        let warn = lage.laeuftSeit != nil ? warnspeicher.withLockedValue { $0 } : lage.journal
        let w = Array(warn.suffix(15))
        dazu("log", "warnungen", w.isEmpty ? .ok : .hinweis, w.isEmpty ? (lage.laeuftSeit != nil ? "keine Warnungen seit dem Start" : "keine Warnungen im Journal (oder nicht lesbar: als root aufrufen)") : "\(warn.count) Warnungen/Fehler, die letzten unten",
             w.isEmpty ? nil : "die Zeilen unten lesen; bei Fragen bericht_erstellen und ein Issue anlegen")

        return Ergebnis(version: Produkt.version, system: sys, zeit: Zeitformat.iso(Posix.jetzt),
                        probleme: p.filter { $0.stand == .problem }.count, hinweise: p.filter { $0.stand == .hinweis }.count,
                        punkte: p, warnungen: w.map { schwaerzen($0) })
    }

    /// Ein Satz fuer das Modell bzw. die Konsole.
    static func kurz(_ e: Ergebnis) -> String {
        if e.probleme == 0 && e.hinweise == 0 { return "Alles in Ordnung (\(e.punkte.count) Punkte geprueft)." }
        let erste = e.punkte.filter { $0.stand == .problem } + e.punkte.filter { $0.stand == .hinweis }
        return "\(e.probleme) Probleme, \(e.hinweise) Hinweise. Zuerst: " + erste.prefix(3).map { "\($0.name): \($0.text)" + ($0.naechsterSchritt.map { " -> \($0)" } ?? "") }.joined(separator: "; ")
    }

    static func text(_ e: Ergebnis) -> String {
        var z = ["\(Produkt.name) \(e.version), \(e.system), \(e.zeit)", kurz(e), ""]
        for p in e.punkte {
            let zeichen = p.stand == .ok ? "ok  " : p.stand == .hinweis ? "HINW" : "PROB"
            z.append("\(zeichen) \(p.bereich)/\(p.name): \(p.text)")
            if let s = p.naechsterSchritt { z.append("       -> \(s)") }
        }
        if !e.warnungen.isEmpty { z.append(""); z.append("Letzte Warnungen:"); z += e.warnungen.map { "  " + $0 } }
        return z.joined(separator: "\n")
    }

    // MARK: Bericht

    /// Fehlerbericht fuer ein GitHub-Issue (Markdown), geschwaerzt. `beschreibung`: was der Nutzer erlebt hat.
    static func bericht(_ e: Ergebnis, beschreibung: String? = nil) -> String {
        var z: [String] = ["## Was passiert ist", "", (beschreibung?.isEmpty == false ? beschreibung! : "<bitte in eigenen Worten beschreiben: was du getan hast, was du erwartet hast, was stattdessen geschah>"), ""]
        z += ["## Umgebung", "", "- \(Produkt.name) \(e.version)", "- \(e.system)", "- Erstellt \(e.zeit)", ""]
        z += ["## Diagnose", "", kurz(e), "", "| Stand | Punkt | Befund | Naechster Schritt |", "|---|---|---|---|"]
        for p in e.punkte {
            z.append("| \(p.stand.rawValue) | \(p.bereich)/\(p.name) | \(zelle(p.text)) | \(zelle(p.naechsterSchritt ?? "")) |")
        }
        if !e.warnungen.isEmpty {
            z += ["", "## Letzte Warnungen im Log", "", "```"] + e.warnungen + ["```"]
        }
        z += ["", "<sub>Erstellt mit `bericht_erstellen` bzw. `\(Produkt.kennung)-server diagnose --bericht`. Tokens, Codes, Nutzernamen in Pfaden, Rechnername und Adressen sind entfernt; bitte trotzdem vor dem Absenden lesen.</sub>"]
        return schwaerzen(z.joined(separator: "\n"))
    }

    static func zelle(_ s: String) -> String { s.split(separator: "|", omittingEmptySubsequences: false).joined(separator: "\\|") }

    /// Entfernt, was nicht in ein oeffentliches Issue gehoert: Tokens (`mh1_...`), Bearer-Werte, Kopplungscodes,
    /// Nutzernamen in Heimatpfaden, den Rechnernamen, IPv4-Adressen (bis auf das erste Byte) und Schluesselwerte
    /// (`tmdb...=...`, `schluessel=...`).
    static func schwaerzen(_ s: String, rechner: String = Posix.rechnername) -> String {
        var t = s
        t = ersetze(t, #"mh1_[A-Za-z0-9_\-]+"#, "mh1_***")
        t = ersetze(t, #"(?i)(bearer\s+)[A-Za-z0-9._\-]+"#, "$1***")
        t = ersetze(t, #"(Code\s+)[0-9]{4,8}"#, "$1******")
        t = ersetze(t, #"(/home/|/Users/)[^/\s"']+"#, "$1<nutzer>")
        t = ersetze(t, #"(?i)((?:tmdb[_a-z]*|schluessel|token|passwort|password)\s*[=:]\s*)\S+"#, "$1***")
        t = ersetze(t, #"\b(\d{1,3})\.\d{1,3}\.\d{1,3}\.\d{1,3}\b"#, "$1.x.x.x")
        let kurz = rechner.split(separator: ".").first.map(String.init) ?? rechner
        if kurz.count >= 3 {
            t = t.replacingAll(kurz, "<rechner>")
        }
        return t
    }

    private static func ersetze(_ s: String, _ muster: String, _ durch: String) -> String {
        guard let r = try? Regex(muster) else { return s }
        return s.replacing(r) { m in
            var aus = durch
            if aus.contains("$1"), m.output.count > 1, let g = m.output[1].substring { aus = aus.replacingAll("$1", String(g)) }
            return aus
        }
    }

    // MARK: Hilfen

    static var systemd: Bool { getenv("INVOCATION_ID") != nil || getenv("JOURNAL_STREAM") != nil }

    /// Darf der Dienst in den Ordnern schreiben, in die Umwandler-Ergebnisse kommen: `.umwandlungen/` (bzw. die Wurzel, in
    /// der er entsteht) und, fuer den Begleitton neben dem Original, die Ordner der ersten Ebene (hoechstens 500)?
    static func umwandlungsziele(_ q: String) -> (Stand, String, String?) {
        let u = q + "/" + Posix.umwandlungsordner
        var ziele = [Posix.info(u)?.istVerzeichnis == true ? u : q]
        if !ziele.contains(q) { ziele.append(q) }
        for n in Posix.eintraege(q).sorted().prefix(500) where !n.hasPrefix(".") && Posix.info(q + "/" + n)?.istVerzeichnis == true {
            ziele.append(q + "/" + n)
        }
        let nein = ziele.filter { !dienstDarfSchreiben($0) }
        let wer = dienstnutzer?.name ?? nutzername
        guard let erster = nein.first else {
            return (.ok, "Ergebnisse von Umwandlern: \(wer) darf in \(ziele.count) Ordnern schreiben (Wurzel, .umwandlungen, erste Ebene)", nil)
        }
        let text = "Ergebnisse von Umwandlern (Begleitton, Umwandlungen) koennen nicht abgeliefert werden: \(wer) darf in "
            + "\(nein.count) von \(ziele.count) Ordnern nicht schreiben, etwa \(erster)"
        // Gehoert der Ordner einer Gruppe des Dienstes: Gruppenschreibrecht; sonst eine ACL fuer den Dienst
        let schritt: String
        if let d = dienstnutzer, let st = Posix.dateistatus(erster), d.gruppen.contains(st.st_gid) {
            schritt = nein.count == 1 ? "sudo chmod g+w \(erster)" : "sudo chmod -R g+w \(q) (nur Ordner: sudo find \(q) -type d -exec chmod g+w {} +)"
        } else {
            schritt = "sudo setfacl -R -m u:\(wer):rwX \(nein.count == 1 ? erster : q) (Paket acl); oder Ordner der Gruppe \(wer) geben und g+w"
        }
        return (.hinweis, text, schritt)
    }

    /// Der Nutzer des Dienstes (`cinevia`) mit seinen Gruppen; nil, wenn es ihn nicht gibt (dann gilt der eigene Prozess).
    static var dienstnutzer: (name: String, uid: uid_t, gruppen: [gid_t])? {
        guard let pw = getpwnam(Produkt.kennung) else { return nil }
        let uid = pw.pointee.pw_uid, gid = pw.pointee.pw_gid
        var n: Int32 = 64
        #if canImport(Darwin)
        var g = [Int32](repeating: 0, count: Int(n))
        _ = getgrouplist(Produkt.kennung, Int32(bitPattern: gid), &g, &n)
        let gruppen = g.prefix(Int(max(0, n))).map { gid_t(bitPattern: $0) }
        #else
        var g = [gid_t](repeating: 0, count: Int(n))
        _ = getgrouplist(Produkt.kennung, gid, &g, &n)
        let gruppen = Array(g.prefix(Int(max(0, n))))
        #endif
        return (Produkt.kennung, uid, gruppen.isEmpty ? [gid] : gruppen)
    }

    /// Darf der Dienst in `ordner` anlegen? Als root (diagnose mit sudo) nach Besitzer, Gruppen und Rechtebits des
    /// Dienstnutzers (ACLs zaehlen dann nicht); sonst die Probe des eigenen Prozesses.
    static func dienstDarfSchreiben(_ ordner: String) -> Bool {
        guard geteuid() == 0, let d = dienstnutzer, let st = Posix.dateistatus(ordner) else { return Posix.schreibprobe(ordner) == nil }
        let m = st.st_mode
        if st.st_uid == d.uid { return m & S_IWUSR != 0 && m & S_IXUSR != 0 }
        if d.gruppen.contains(st.st_gid) { return m & S_IWGRP != 0 && m & S_IXGRP != 0 }
        return m & S_IWOTH != 0 && m & S_IXOTH != 0
    }

    static var nutzername: String {
        if let pw = getpwuid(geteuid()), let n = pw.pointee.pw_name { return String(cString: n) }
        return "uid \(geteuid())"
    }

    static func mb(_ b: Int64) -> String { b >= 10 << 30 ? "\(b >> 30) GB" : "\(b >> 20) MB" }

    static func platz(_ pfad: String) -> String {
        guard let f = Posix.frei(pfad) else { return "freier Platz unbekannt" }
        return "\(mb(f)) frei"
    }

    static func lies(_ pfad: String) -> String? {
        Posix.text(pfad, hoechstens: 1 << 16)
    }

    static func systemText() -> String {
        var u = utsname()
        uname(&u)
        func feld<T>(_ x: T) -> String { withUnsafeBytes(of: x) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        var teile: [String] = []
        if let os = lies("/etc/os-release"),
           let z = os.split(separator: "\n").first(where: { $0.hasPrefix("PRETTY_NAME=") }) {
            teile.append(String(z.dropFirst(12)).ohneRand("\""))
        } else {
            teile.append(feld(u.sysname))
        }
        teile.append("Kernel \(feld(u.release))")
        teile.append(feld(u.machine))
        if let m = lies("/proc/device-tree/model") { teile.append(m.ohneRand("\0\n ")) }
        return teile.joined(separator: ", ")
    }

    /// MemTotal und MemAvailable (Linux).
    static func arbeitsspeicher() -> (Int64, Int64)? {
        guard let m = lies("/proc/meminfo") else { return nil }
        func wert(_ n: String) -> Int64? {
            m.split(separator: "\n").first { $0.hasPrefix(n + ":") }
                .flatMap { $0.split(separator: " ").dropFirst().first }.flatMap { Int64($0) }.map { $0 * 1024 }
        }
        guard let g = wert("MemTotal"), let f = wert("MemAvailable") else { return nil }
        return (g, f)
    }

    static func eigenerSpeicher() -> Int64? {
        guard let s = lies("/proc/self/status"),
              let z = s.split(separator: "\n").first(where: { $0.hasPrefix("VmRSS:") }),
              let kb = z.split(separator: " ").dropFirst().first.flatMap({ Int64($0) }) else { return nil }
        return kb * 1024
    }

    static let videoEndungen: Set<String> = ["mkv", "mp4", "m4v", "mov", "m2ts", "mts", "ts", "iso", "img", "avi", "vob", "ifo", "bdmv"]

    /// Videodateien in den obersten drei Ebenen (schnell, ohne den ganzen Baum zu lesen).
    static func zaehleVideos(_ ordner: String, hoechstens: Int, tiefe: Int = 3) -> Int {
        var n = 0
        func lauf(_ o: String, _ t: Int) {
            guard n < hoechstens, let d = opendir(o) else { return }
            defer { closedir(d) }
            while n < hoechstens, let e = readdir(d) {
                let name = withUnsafePointer(to: e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) } }
                if name.hasPrefix(".") { continue }
                let pfad = o + "/" + name
                if let i = Posix.info(pfad) {
                    if i.istVerzeichnis { if t > 1 { lauf(pfad, t - 1) } }
                    else if let p = name.lastIndex(of: "."), videoEndungen.contains(name[name.index(after: p)...].lowercased()) { n += 1 }
                }
            }
        }
        lauf(ordner, tiefe)
        return n
    }
}

private extension String {
    func replacingAll(_ a: String, _ b: String) -> String {
        guard !a.isEmpty else { return self }
        var r = "", rest = Substring(self)
        while !rest.isEmpty {
            if rest.hasPrefix(a) { r += b; rest = rest.dropFirst(a.count) } else { r.append(rest.removeFirst()) }
        }
        return r
    }
}
