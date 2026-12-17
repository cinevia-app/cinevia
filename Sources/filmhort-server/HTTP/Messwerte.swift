#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers

/// Betriebsdaten fuer `GET /metrics` (Prometheus) und `GET /gesundheit` (Server-Sitzung 24).
/// Zaehler laufen seit dem Start; alles andere liest `GET /metrics` beim Abruf.
final class Messwerte: Sendable {
    struct Schluessel: Hashable, Sendable, Comparable {
        var route: String
        var methode: String
        var status: UInt

        static func < (a: Self, b: Self) -> Bool { (a.route, a.methode, a.status) < (b.route, b.methode, b.status) }
    }

    struct Stand: Sendable {
        var anfragen: [Schluessel: UInt64] = [:]
        var bytes: UInt64 = 0
        var streams = 0
        var abgewiesen: UInt64 = 0
        var katalogBereit = false
    }

    private let stand = NIOLockedValueBox(Stand())
    /// Start (monotone Uhr) fuer die Laufzeit.
    let start: Double

    init(start: Double = Anfragegrenze.uhr()) { self.start = start }

    /// Eine Antwort (Kopf geschrieben). `route` ist die Pfadvorlage aus `Ziel.vorlage`.
    func anfrage(route: String, methode: String, status: UInt) {
        stand.withLockedValue { $0.anfragen[Schluessel(route: route, methode: methode, status: status), default: 0] += 1 }
    }

    /// Bytes eines Antwortkoerpers bzw. eines ausgelieferten Blocks.
    func gesendet(_ n: Int) { if n > 0 { stand.withLockedValue { $0.bytes &+= UInt64(n) } } }

    /// Auslieferung einer Datei (Stream, Titelstrom, Inhalt) beginnt bzw. endet (auch abgebrochen).
    func streamBeginnt() { stand.withLockedValue { $0.streams += 1 } }
    func streamEndet() { stand.withLockedValue { $0.streams = max(0, $0.streams - 1) } }

    /// Anfragegrenze hat abgewiesen (429).
    func abgewiesen() { stand.withLockedValue { $0.abgewiesen &+= 1 } }

    /// Erstes Einlesen seit dem Start fertig.
    func katalogIstBereit() { stand.withLockedValue { $0.katalogBereit = true } }

    var katalogBereit: Bool { stand.withLockedValue { $0.katalogBereit } }

    func laufzeit(jetzt: Double = Anfragegrenze.uhr()) -> Int { max(0, Int(jetzt - start)) }

    func momentaufnahme() -> Stand { stand.withLockedValue { $0 } }

    // MARK: Prometheus-Textformat 0.0.4

    static let inhaltstyp = "text/plain; version=0.0.4; charset=utf-8"

    /// Was `GET /metrics` beim Abruf sonst noch liest.
    struct Abruf: Sendable {
        var version: String
        var laufzeit: Int
        var kennzahlen: Kennzahlen?
        var loadavg: [Double]?
        var iowait: Double?
        var katalogMs: Int?
        var rss: UInt64?
        /// Zwischenspeicher im Arbeitsspeicher (Speicher.swift).
        var speicher: [Speicherstand] = []
        var prozess = Speicher.Prozess()
        /// Ablage der Untertitel aus dem Strom auf der Platte und ihre Grenze.
        var untertitelAblage: (bytes: UInt64, grenze: UInt64)?
        /// Laeufe des Einlesens und Lesen im Hintergrund (Server-Sitzung 36, docs/server.md "Einlesen schonen").
        var einlesen: Katalog.Einlesestand?
        var hintergrund: Lesebremse.Stand?
        /// Anlauf der HLS-Streams (HLS/HLS+Anlauf.swift).
        var anlauf: Anlauf.Stand?
        /// Hohe Last des Rechners und Threads mit niedriger Prioritaet (Server-Sitzung 43, Hintergrund.swift).
        var lastdruck: Lastdruck.Stand?
        var hintergrundThreads: (threads: Int, prioritaet: Hintergrund.Prioritaet)?
        /// Was der Server dauerhaft schreibt, je Ziel (Schreibzaehler und SQLite), dazu die Summe des Kernels (Linux).
        var schreiben: [Schreibzaehler.Ziel: Schreibzaehler.Eintrag] = [:]
        var schreibenProzess: UInt64?
        /// Audit-Log auf der Platte und seine Grenzen.
        var audit: (eintraege: Int, bytes: Int64, abschnitte: Int, grenzeBytes: Int64, grenzeTage: Int)?
        /// Wiedergabestaende: ausstehend, gemeldet, Schreiblaeufe.
        var fortschritt: (ausstehend: Int, gemeldet: UInt64, laeufe: UInt64)?
        /// Sofort wieder `wartet` gestellte Auftraege je Grund (Server-Sitzung 52).
        var neuVergeben: [Empfangsbestaetigung.Grund: UInt64]?
        var jetzt: Double = Anfragegrenze.uhr()
    }

    static func text(_ s: Stand, _ a: Abruf) -> String {
        var t = ""
        func metrik(_ name: String, _ typ: String, _ hilfe: String, _ werte: [(labels: [(String, String)], wert: String)]) {
            t += "# HELP \(name) \(hilfe)\n# TYPE \(name) \(typ)\n"
            for w in werte {
                let l = w.labels.isEmpty ? "" : "{" + w.labels.map { "\($0.0)=\"\(label($0.1))\"" }.joined(separator: ",") + "}"
                t += "\(name)\(l) \(w.wert)\n"
            }
        }
        func eins(_ name: String, _ typ: String, _ hilfe: String, _ wert: String) { metrik(name, typ, hilfe, [([], wert)]) }

        metrik("filmhort_info", "gauge", "Version der Server-Software.", [([("version", a.version)], "1")])
        eins("filmhort_laufzeit_sekunden", "gauge", "Sekunden seit dem Start.", String(a.laufzeit))
        eins("filmhort_katalog_bereit", "gauge", "1, wenn das erste Einlesen seit dem Start fertig ist.", s.katalogBereit ? "1" : "0")
        metrik("filmhort_anfragen_total", "counter", "Beantwortete Anfragen je Route (Pfadvorlage), Methode und Status.",
               s.anfragen.sorted { $0.key < $1.key }.map { ([("route", $0.key.route), ("methode", $0.key.methode), ("status", String($0.key.status))], String($0.value)) })
        eins("filmhort_gesendet_bytes_total", "counter", "Gesendete Bytes in Antwortkoerpern (ohne Kopfzeilen und TLS).", String(s.bytes))
        eins("filmhort_streams_laufend", "gauge", "Gerade ausgelieferte Dateien (Stream, Titelstrom, Inhalt).", String(s.streams))
        eins("filmhort_anfragegrenze_abgewiesen_total", "counter", "Von der Anfragegrenze abgewiesene Anfragen (429).", String(s.abgewiesen))
        if let e = a.einlesen {
            eins("filmhort_einlesen_laeufe_total", "counter", "Fertige Laeufe des Einlesens (Start, Beobachter, Zeitplan, Scan).", String(e.laeufe))
            eins("filmhort_einlesen_sekunden_total", "counter", "Dauer aller fertigen Laeufe des Einlesens.", zahl(e.sekundenGesamt))
            eins("filmhort_einlesen_technik_dateien_total", "counter", "Dateien, deren Technik das Einlesen gelesen hat.", String(e.technikGesamt))
            if let d = e.letzteSekunden {
                eins("filmhort_einlesen_letzter_lauf_sekunden", "gauge", "Dauer des letzten fertigen Laufs des Einlesens.", zahl(d))
                eins("filmhort_einlesen_letzter_lauf_technik_dateien", "gauge", "Dateien mit gelesener Technik im letzten Lauf.", String(e.letzteTechnik))
                eins("filmhort_einlesen_letzter_lauf_gebremst_dateien", "gauge", "Davon gebremst, weil ein Stream lief.", String(e.letzteGebremst))
            }
            eins("filmhort_einlesen_laeuft_sekunden", "gauge", "So lange laeuft das Einlesen gerade schon; 0, wenn keines laeuft.",
                 zahl(e.laeuftSeit.map { max(0, a.jetzt - $0) } ?? 0))
        }
        if let h = a.hintergrund {
            metrik("filmhort_hintergrund_gelesen_bytes_total", "counter", "Im Hintergrund gelesene Bytes je Art (Technik, Kopfsumme, Pruefsumme).",
                   Lesebremse.Art.allCases.map { ([("art", $0.rawValue)], String(h.bytes[$0] ?? 0)) })
            metrik("filmhort_hintergrund_zugriffe_total", "counter", "Lesezugriffe im Hintergrund je Art.",
                   Lesebremse.Art.allCases.map { ([("art", $0.rawValue)], String(h.zugriffe[$0] ?? 0)) })
            eins("filmhort_hintergrund_gewartet_sekunden_total", "counter", "So lange hat das Lesen im Hintergrund einem Stream oder hoher Last den Vortritt gelassen.",
                 zahl(h.gewartet))
            eins("filmhort_hintergrund_gewartet_last_sekunden_total", "counter", "Davon bei hoher Last des Rechners (mit oder ohne Stream).",
                 zahl(h.gewartetLast))
            eins("filmhort_hintergrund_zugriffe_last_total", "counter", "Lesezugriffe im Hintergrund bei hoher Last des Rechners.", String(h.zugriffeLast))
            eins("filmhort_hintergrund_gewartet_anlauf_sekunden_total", "counter", "Davon ganz geruht, weil ein HLS-Stream anlief.", zahl(h.gewartetAnlauf))
        }
        if let n = a.anlauf {
            eins("filmhort_hls_anlauf_total", "counter", "Begonnene Anlaeufe von HLS-Streams (erste Anfrage nach einer Pause oder ein Sprung).", String(n.anlaeufe))
            eins("filmhort_hls_anlauf_gemessen_total", "counter", "Anlaeufe bis zum ersten gelieferten Video- und Tonsegment.", String(n.gemessen))
            eins("filmhort_hls_anlauf_ms_summe", "counter", "Summe dieser Zeiten in Millisekunden (mit `_gemessen_total` der Mittelwert).", String(n.summeMs))
            if let l = n.letzterMs { eins("filmhort_hls_anlauf_ms", "gauge", "Letzter Anlauf: Millisekunden bis zum ersten Video- und Tonsegment.", String(l)) }
            eins("filmhort_hls_anlauf_ms_hoechstens", "gauge", "Laengster Anlauf seit dem Start in Millisekunden.", String(n.hoechstMs))
            eins("filmhort_hls_anlauf_langsam_total", "counter", "Anlaeufe ueber 2 s (je einer steht im Log).", String(n.langsam))
            eins("filmhort_hls_anlauf_laufend", "gauge", "Gerade anlaufende HLS-Streams.", String(n.aktiv))
            eins("filmhort_hls_vorrang_gewartet_sekunden_total", "counter", "So lange haben Segmente laufender Streams einem anlaufenden den Vortritt gelassen.",
                 zahl(n.vorrangGewartet))
        }
        if let t = a.hintergrundThreads {
            eins("filmhort_hintergrund_threads", "gauge", "Threads fuer die Arbeit im Hintergrund (Technik, Summen, Sicherung).", String(t.threads))
            metrik("filmhort_hintergrund_prioritaet_gesenkt", "gauge",
                   "1, wenn diese Threads mit niedriger Prioritaet laufen: cpu = nice bzw. QoS, io = E/A-Prioritaet.",
                   [([("art", "cpu")], t.prioritaet.cpu ? "1" : "0"), ([("art", "io")], t.prioritaet.io ? "1" : "0")])
        }
        if let l = a.lastdruck {
            eins("filmhort_last_hoch", "gauge", "1, wenn andere Programme den Rechner stark belasten (iowait oder Rechenzeit ohne den Server, mit Hysterese).",
                 l.hoch ? "1" : "0")
            if let w = l.fremdCPU { eins("filmhort_last_fremd_cpu_prozent", "gauge", "Rechenzeit anderer Programme in Prozent aller Kerne, geglaettet.", zahl(w)) }
            if let w = l.eigenCPU { eins("filmhort_last_eigen_cpu_prozent", "gauge", "Rechenzeit des Servers in Prozent aller Kerne, geglaettet.", zahl(w)) }
            if let w = l.fremdIowait { eins("filmhort_last_fremd_iowait_prozent", "gauge", "iowait ohne den Anteil des Servers an der Platten-E/A, geglaettet.", zahl(w)) }
            if let w = l.eigenIOAnteil { eins("filmhort_last_eigen_io_anteil_prozent", "gauge", "Anteil des Servers an der Platten-E/A seit der vorigen Messung.", zahl(w)) }
            eins("filmhort_last_hoch_sekunden_total", "counter", "Sekunden mit hoher Last seit dem Start.", zahl(l.sekundenHoch))
            eins("filmhort_last_hoch_wechsel_total", "counter", "Wie oft die hohe Last an- oder ausging.", String(l.wechsel))
        }
        if let k = a.kennzahlen {
            var auftraege: [([(String, String)], String)] = []
            let arten = AuftragArt.bekannt.map(\.rawValue) + k.auftraege.keys.filter { !AuftragArt(rawValue: $0).istBekannt }.sorted()
            for art in arten {
                let je = k.auftraege[art] ?? [:]
                let stati = AuftragStatus.bekannt.map(\.rawValue) + je.keys.filter { !AuftragStatus(rawValue: $0).istBekannt }.sorted()
                for st in stati { auftraege.append(([("art", art), ("status", st)], String(je[st] ?? 0))) }
            }
            metrik("filmhort_auftraege", "gauge", "Auftraege je Art und Status.", auftraege)
            if let n = a.neuVergeben {
                metrik("filmhort_auftraege_neu_vergeben_total", "counter",
                       "Eben vergebene Auftraege, die sofort wieder warten: Empfang nicht bestaetigt oder Verbindung schon zu.",
                       Empfangsbestaetigung.Grund.allCases.map { ([("grund", $0.rawValue)], String(n[$0] ?? 0)) })
            }
            eins("filmhort_katalog_titel", "gauge", "Titel im Katalog.", String(k.titel))
            metrik("filmhort_katalog_dateien", "gauge", "Dateien im Katalog; fehlt = nur die Sidecar ist noch da.",
                   [([("zustand", "da")], String(k.dateienDa)), ([("zustand", "fehlt")], String(k.dateienFehlt))])
            metrik("filmhort_katalog_titel_nicht_verfuegbar", "gauge", "Nicht verfuegbare Titel je Grund.",
                   k.nichtVerfuegbar.sorted { $0.key < $1.key }.map { ([("grund", $0.key)], String($0.value)) })
        }
        if let l = a.loadavg, l.count == 3 {
            metrik("filmhort_last_loadavg", "gauge", "Mittlere Last des Rechners ueber 1, 5 und 15 Minuten.",
                   zip(["1", "5", "15"], l).map { ([("minuten", $0.0)], zahl($0.1)) })
        }
        if let w = a.iowait { eins("filmhort_last_iowait_prozent", "gauge", "Anteil der Prozessorzeit, die auf Ein- und Ausgabe wartet (Linux).", zahl(w)) }
        if let m = a.katalogMs { eins("filmhort_katalog_abfrage_sekunden", "gauge", "Dauer der letzten Katalogabfrage.", zahl(Double(m) / 1000)) }
        if let r = a.rss { eins("filmhort_speicher_rss_bytes", "gauge", "Belegter Arbeitsspeicher des Servers (RSS).", String(r)) }
        let p = a.prozess
        if let v = p.anonym { eins("filmhort_speicher_anonym_bytes", "gauge", "Anonyme Seiten des Servers (Heap, Stapel; Linux, smaps_rollup).", String(v)) }
        if let v = p.lazyFree {
            eins("filmhort_speicher_lazyfree_bytes", "gauge", "Freigegeben, aber noch in RSS; der Kernel holt es bei Bedarf (Linux, smaps_rollup).", String(v))
        }
        if let v = p.rssSpitze { eins("filmhort_speicher_rss_spitze_bytes", "gauge", "Hoechste RSS seit dem Start (Linux, VmHWM).", String(v)) }
        if let v = p.heap { eins("filmhort_speicher_heap_bytes", "gauge", "Lebende Bytes im Allokator (macOS).", String(v)) }
        if let v = p.sqlite { eins("filmhort_speicher_sqlite_bytes", "gauge", "Arbeitsspeicher von SQLite (Seitencache, Anweisungen).", String(v)) }
        if !a.speicher.isEmpty {
            func je(_ wert: (Speicherstand) -> Int?) -> [([(String, String)], String)] {
                a.speicher.compactMap { s in wert(s).map { ([("speicher", s.name)], String($0)) } }
            }
            metrik("filmhort_speicher_zwischenspeicher_eintraege", "gauge", "Eintraege je Zwischenspeicher im Arbeitsspeicher.", je { $0.eintraege })
            metrik("filmhort_speicher_zwischenspeicher_bytes", "gauge", "Geschaetzte Bytes je Zwischenspeicher (ohne Dateisysteme der Abbilder).", je(\.bytes))
            metrik("filmhort_speicher_zwischenspeicher_grenze_eintraege", "gauge", "Hoechstens so viele Eintraege je Zwischenspeicher.", je(\.grenzeEintraege))
            metrik("filmhort_speicher_zwischenspeicher_grenze_bytes", "gauge", "Hoechstens so viele Bytes je Zwischenspeicher.", je(\.grenzeBytes))
            metrik("filmhort_speicher_zwischenspeicher_leerlauf_sekunden", "gauge",
                   "Sekunden seit dem letzten Abruf; nach \(Int(Speicher.leerlaufSekunden)) s leert der Server ihn.",
                   je { $0.leerlauf.map { Int($0) } })
        }
        if !a.schreiben.isEmpty {
            let ziele = Schreibzaehler.Ziel.allCases
            metrik("filmhort_schreib_bytes_total", "counter",
                   "Vom Server dauerhaft geschriebene Bytes je Ziel seit dem Start (katalog, zugang, abgleich: Seiten ins WAL; quelle: Platte der Filme, nicht die Karte).",
                   ziele.map { ([("ziel", $0.rawValue)], String(a.schreiben[$0]?.bytes ?? 0)) })
            metrik("filmhort_schreib_vorgaenge_total", "counter", "Schreibvorgaenge je Ziel seit dem Start (Dateien, Zeilen, Seiten).",
                   ziele.map { ([("ziel", $0.rawValue)], String(a.schreiben[$0]?.vorgaenge ?? 0)) })
        }
        if let v = a.schreibenProzess {
            eins("filmhort_schreib_prozess_bytes_total", "counter",
                 "Vom Kernel fuer den Server an Blockgeraete uebergebene Bytes (Linux, /proc/self/io write_bytes minus cancelled_write_bytes; alle Dateisysteme).", String(v))
        }
        if let f = a.fortschritt {
            eins("filmhort_schreib_fortschritt_gemeldet_total", "counter", "Gemeldete Wiedergabestaende (PUT /fortschritt) seit dem Start.", String(f.gemeldet))
            eins("filmhort_schreib_fortschritt_laeufe_total", "counter", "Schreiblaeufe, in denen die Wiedergabestaende gebuendelt in die Datenbank kamen.", String(f.laeufe))
            eins("filmhort_schreib_fortschritt_ausstehend", "gauge", "Wiedergabestaende, die noch nicht in der Datenbank stehen.", String(f.ausstehend))
        }
        if let au = a.audit {
            eins("filmhort_audit_eintraege", "gauge", "Eintraege des Audit-Logs auf der Platte.", String(au.eintraege))
            eins("filmhort_audit_bytes", "gauge", "Bytes des Audit-Logs auf der Platte (alle Abschnitte).", String(au.bytes))
            eins("filmhort_audit_abschnitte", "gauge", "Dateien des Audit-Logs (audit.jsonl und abgeschlossene Abschnitte).", String(au.abschnitte))
            eins("filmhort_audit_grenze_bytes", "gauge", "Hoechstens so viele Bytes Audit-Log bleiben (auditMegabyte; 0 = keine Grenze).", String(au.grenzeBytes))
            eins("filmhort_audit_grenze_tage", "gauge", "Aeltere Eintraege des Audit-Logs fallen weg (auditTage; 0 = keine Frist).", String(au.grenzeTage))
        }
        if let u = a.untertitelAblage {
            metrik("filmhort_speicher_ablage_bytes", "gauge", "Belegt auf der Platte je Ablage (Untertitel aus dem Strom).", [([("ablage", "untertitel")], String(u.bytes))])
            metrik("filmhort_speicher_ablage_grenze_bytes", "gauge", "Hoechstens so viel je Ablage auf der Platte.", [([("ablage", "untertitel")], String(u.grenze))])
        }
        return t
    }

    /// Label-Wert: Backslash, Anfuehrungszeichen und Zeilenumbruch maskiert.
    static func label(_ s: String) -> String {
        var r = ""
        for c in s {
            switch c {
            case "\\": r += "\\\\"
            case "\"": r += "\\\""
            case "\n": r += "\\n"
            default: r.append(c)
            }
        }
        return r
    }

    static func zahl(_ d: Double) -> String {
        d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
    }

    /// Resident Set Size des eigenen Prozesses in Bytes; nil, wo nicht lesbar.
    static func rss() -> UInt64? {
        #if canImport(Darwin)
        var info = rusage_info_v0()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V0, $0) }
        }
        return r == 0 ? info.ri_resident_size : nil
        #else
        return rss(statm: Posix.text("/proc/self/statm"), seite: UInt64(sysconf(Int32(_SC_PAGESIZE))))
        #endif
    }

    /// Zweites Feld von `/proc/self/statm` (residente Seiten) mal Seitengroesse.
    static func rss(statm: String?, seite: UInt64) -> UInt64? {
        guard let f = statm?.split(separator: " "), f.count >= 2, let n = UInt64(f[1]) else { return nil }
        return n * seite
    }
}
