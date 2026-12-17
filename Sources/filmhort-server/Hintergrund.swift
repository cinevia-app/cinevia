#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CSQLite
import Dispatch
import Foundation
import NIOConcurrencyHelpers
import NIOPosix

/// Threads fuer die Arbeit im Hintergrund mit niedriger Prioritaet (Server-Sitzung 43, Auftrag 37 Punkt 2,
/// docs/server.md "Vorrang des Streams").
///
/// Technik lesen, Kopfsummen, Pruefsummen und die taegliche Sicherung lesen und rechnen hier, nicht auf den Threads
/// der Swift-Nebenlaeufigkeit: dort laufen auch HLS-Segmente und andere Anfragen, und deren Prioritaet darf nicht
/// sinken. Jeder Thread senkt seine eigene Prioritaet einmal beim Start:
/// - Linux: `setpriority` auf nice 10 und `ioprio_set` auf "best effort", Stufe 7 (die niedrigste dieser Klasse),
///   beides nur fuer diesen Thread. Nicht die Klasse "idle": unter dauernder fremder Last (am Pi: GitLab) kaeme
///   das Einlesen sonst nie voran. Die E/A-Prioritaet wirkt nur mit einem Scheduler, der sie kennt (BFQ; mq-deadline
///   uebergeht sie), nice wirkt immer.
/// - macOS: QoS `utility` (der Kern drosselt dann auch die E/A des Threads).
/// Gelingt das nicht (Container ohne Rechte), laeuft die Arbeit trotzdem, mit normaler Prioritaet; Log und
/// `filmhort_hintergrund_prioritaet_gesenkt` sagen es.
final class Hintergrund: Sendable {
    struct Prioritaet: Sendable, Equatable {
        /// Rechenzeit gesenkt (nice bzw. QoS) auf allen Threads.
        var cpu: Bool
        /// E/A-Prioritaet gesenkt auf allen Threads.
        var io: Bool
    }

    static let nice: Int32 = 10
    /// ioprio-Klasse "best effort" (2) und ihre niedrigste Stufe (7).
    static let ioKlasse: Int32 = 2
    static let ioStufe: Int32 = 7

    let threads: Int
    let prioritaet: Prioritaet
    private let pool: NIOThreadPool

    /// Fuer den Server; erst beim ersten Gebrauch gestartet.
    static let gemeinsam = Hintergrund()

    init(threads: Int = 2, senken: Bool = true) {
        let n = max(1, threads)
        let pool = NIOThreadPool(numberOfThreads: n)
        pool.start()
        var p = Prioritaet(cpu: senken, io: senken)
        if senken {
            // Jeder Thread senkt seine eigene Prioritaet: n Aufgaben, die erst enden, wenn alle begonnen haben,
            // landen auf n verschiedenen Threads
            let begonnen = DispatchGroup(), weiter = DispatchSemaphore(value: 0)
            let ergebnisse = NIOLockedValueBox<[Prioritaet]>([])
            for _ in 0..<n {
                begonnen.enter()
                pool.submit { _ in
                    let e = Self.senkeDiesenThread()
                    ergebnisse.withLockedValue { $0.append(e) }
                    begonnen.leave()
                    weiter.wait()
                }
            }
            let fertig = begonnen.wait(timeout: .now() + 5) == .success
            for _ in 0..<n { weiter.signal() }
            let alle = ergebnisse.withLockedValue { $0 }
            p = Prioritaet(cpu: fertig && alle.count == n && alle.allSatisfy(\.cpu),
                           io: fertig && alle.count == n && alle.allSatisfy(\.io))
        }
        self.threads = n
        self.prioritaet = p
        self.pool = pool
    }

    /// Fuehrt blockierende Arbeit auf einem der Hintergrund-Threads aus.
    func ausfuehren<T: Sendable>(_ arbeit: @escaping @Sendable () throws -> T) async throws -> T {
        try await pool.runIfActive(arbeit)
    }

    /// Senkt die Prioritaet des aufrufenden Threads (siehe oben).
    static func senkeDiesenThread() -> Prioritaet {
        #if os(Linux)
        let ok = filmhort_thread_prioritaet_senken(nice, ioKlasse, ioStufe)
        return Prioritaet(cpu: ok & 1 != 0, io: ok & 2 != 0)
        #elseif canImport(Darwin)
        let ok = pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0) == 0
        return Prioritaet(cpu: ok, io: ok)
        #else
        return Prioritaet(cpu: false, io: false)
        #endif
    }

    /// Prioritaet des aufrufenden Threads, lesbar (Tests): Linux "nice 10, ioprio 2/7", macOS "qos utility".
    static func dieserThread() -> String {
        #if os(Linux)
        let io = filmhort_thread_ioprio()
        return "nice \(filmhort_thread_nice()), ioprio " + (io < 0 ? "-" : "\(io >> 13)/\(io & 0x1fff)")
        #elseif canImport(Darwin)
        let q = qos_class_self()
        let name = q == QOS_CLASS_UTILITY ? "utility" : q == QOS_CLASS_BACKGROUND ? "background"
            : q == QOS_CLASS_USER_INITIATED ? "user_initiated" : q == QOS_CLASS_USER_INTERACTIVE ? "user_interactive"
            : q == QOS_CLASS_DEFAULT ? "default" : "unspecified"
        return "qos \(name)"
        #else
        return "-"
        #endif
    }

    /// Zeile fuers Log beim Start.
    var beschreibung: String {
        #if os(Linux)
        let ziel = "nice \(Self.nice), E/A best effort \(Self.ioStufe)"
        #else
        let ziel = "QoS utility"
        #endif
        switch (prioritaet.cpu, prioritaet.io) {
        case (true, true): return "\(threads) Threads mit niedriger Prioritaet (\(ziel))"
        case (true, false): return "\(threads) Threads, nur die Rechenzeit gesenkt (E/A-Prioritaet nicht setzbar; Ziel \(ziel))"
        case (false, true): return "\(threads) Threads, nur die E/A-Prioritaet gesenkt (nice nicht setzbar; Ziel \(ziel))"
        case (false, false): return "\(threads) Threads mit normaler Prioritaet (Senken nicht moeglich; Ziel \(ziel))"
        }
    }
}

/// Last des Rechners durch andere Programme (Server-Sitzung 43, feiner in Server-Sitzung 44, Auftrag 38 Punkt 2): ist
/// sie hoch, bremst die Lesebremse das Lesen im Hintergrund staerker und die Sicherung wartet.
///
/// Anlass: im 39. Lauf am Pi hob ein fremdes `shasum -c` die Last, im 40. lief GitLab mit Loadavg 4 bis 16 und iowait
/// um 45 %. Die erste Fassung (Sitzung 43) nahm die Loadavg je Kern (an ab 0,75, aus unter 0,5) und das iowait des
/// ganzen Rechners. Im 41. Lauf galt die Last damit von 13:18 bis zum Ende als hoch (ein Wechsel in vier Stunden),
/// obwohl iowait bei 2 bis 5 % lag: die Loadavg zaehlt Prozesse im Warten auf E/A mit (GitLab, `md`-Threads) und die
/// eigenen Threads des Servers, und sie haengt eine Minute nach. So bremste der Server sich wegen seiner eigenen
/// Arbeit und wegen E/A, die iowait schon zaehlt.
///
/// Jetzt zaehlt nur, was **andere** Programme tun, gemessen ueber die Zeit seit der vorigen Messung:
/// - `fremdCPU`: belegte Prozessorzeit aller Kerne (`/proc/stat` ohne idle und iowait) minus die des Servers
///   (`/proc/self/stat` utime + stime), in Prozent der ganzen Rechenzeit. Der Umwandler zaehlt als fremd: er ist ein
///   eigener Prozess und rechnet mit niedriger Prioritaet.
/// - `fremdIowait`: iowait in Prozent, mal dem Anteil der Platten-E/A, der nicht vom Server kommt
///   (`/proc/self/io` read_bytes + write_bytes gegen `/proc/vmstat` pgpgin + pgpgout; beide zaehlen beim Abschicken an
///   die Platte, ohne Treffer im Seitencache und ohne die Kopien eines RAID doppelt).
/// Beide Werte werden geglaettet (exponentiell, Zeitkonstante `glaettung` Sekunden, auch bei unregelmaessigen
/// Messungen richtig gewichtet), damit ein einzelner Schub nichts umschaltet.
///
/// "Hoch" mit Hysterese: an ab `fremdIowaitAn` % fremdem iowait oder `fremdCPUAn` % fremder CPU, aus erst, wenn
/// beides unter `fremdIowaitAus` bzw. `fremdCPUAus` liegt, und fruehestens `haltezeit` Sekunden nach dem letzten
/// Wechsel. Gemessen wird hoechstens alle `abstand` Sekunden, beim Fragen (Lesebremse, Sicherung, `GET /metrics`);
/// kein eigener Takt. Die Loadavg bleibt nur als Auskunft (Log, Metrik). Nur Linux.
final class Lastdruck: Sendable {
    /// Schwellen, begruendet in docs/server.md "Lastdruck: eigene und fremde Last".
    struct Schwellen: Sendable, Equatable {
        /// iowait anderer Programme: Lauf 40 (GitLab) 34 bis 48 %, Lauf 41 (ruhig) 0,3 bis 5 %. Ab 25 % wartet ein
        /// Viertel der Rechenzeit auf die Platte, die der Stream mit ihnen teilt.
        var fremdIowaitAn = 25.0, fremdIowaitAus = 10.0
        /// Rechenzeit anderer Programme in Prozent aller Kerne. HLS braucht am Pi wenig (3 % im Mittel in Lauf 40);
        /// eng wird es erst, wenn fast alle Kerne belegt sind.
        var fremdCPUAn = 75.0, fremdCPUAus = 50.0
        var abstand = 2.0
        var glaettung = 20.0
        var haltezeit = 60.0
    }

    struct Messung: Sendable {
        var loadavg1: Double?
        /// Zaehler aus `/proc/stat` (Ticks, alle Kerne): alle zusammen, idle, iowait.
        var cpu: (gesamt: UInt64, idle: UInt64, iowait: UInt64)?
        /// Rechenzeit des Servers (Ticks, alle Threads).
        var eigenCPU: UInt64?
        /// Bytes, die der Server von der Platte gelesen und auf sie geschrieben hat.
        var eigenIO: UInt64?
        /// Bytes, die alle Programme von der Platte gelesen und auf sie geschrieben haben.
        var systemIO: UInt64?
    }

    struct Stand: Sendable, Equatable {
        var hoch = false
        /// Wie oft "hoch" an- oder ausging.
        var wechsel: UInt64 = 0
        /// Sekunden mit hoher Last seit dem Start (bis zur letzten Messung).
        var sekundenHoch: Double = 0
        var loadavg1: Double?
        /// iowait des ganzen Rechners seit der vorigen Messung (ungeglaettet).
        var iowait: Double?
        /// Geglaettet: Rechenzeit anderer Programme und des Servers, iowait anderer Programme (Prozent).
        var fremdCPU: Double?
        var eigenCPU: Double?
        var fremdIowait: Double?
        /// Anteil des Servers an der Platten-E/A seit der vorigen Messung (Prozent).
        var eigenIOAnteil: Double?
    }

    let kerne: Int
    let schwellen: Schwellen
    private let messen: @Sendable () -> Messung
    private let uhr: @Sendable () -> Double
    private let melden: @Sendable (Stand) -> Void
    private struct Zustand {
        var stand = Stand()
        var gemessen = -1e18
        var vorher: Messung?
        var seit = 0.0
        var gewechselt = -1e18
    }
    private let zustand = NIOLockedValueBox(Zustand())

    init(kerne: Int, schwellen: Schwellen = Schwellen(), messen: @escaping @Sendable () -> Messung,
         uhr: @escaping @Sendable () -> Double = { Anfragegrenze.uhr() }, melden: @escaping @Sendable (Stand) -> Void = { _ in }) {
        self.kerne = max(1, kerne)
        self.schwellen = schwellen
        self.messen = messen
        self.uhr = uhr
        self.melden = melden
    }

    /// Fuer den Server unter Linux; nil, wenn `/proc/stat` fehlt (macOS).
    static func linux(kerne: Int, melden: @escaping @Sendable (Stand) -> Void) -> Lastdruck? {
        guard Laststand.cpuZaehler() != nil else { return nil }
        return Lastdruck(kerne: kerne, messen: {
            var la = [Double](repeating: 0, count: 3)
            let n = la.withUnsafeMutableBufferPointer { getloadavg($0.baseAddress!, 3) }
            return Messung(loadavg1: n >= 1 ? la[0] : nil, cpu: cpuZaehler(Self.lies("/proc/stat")),
                           eigenCPU: eigeneTicks(Self.lies("/proc/self/stat")), eigenIO: eigeneBytes(Self.lies("/proc/self/io")),
                           systemIO: systemBytes(Self.lies("/proc/vmstat")))
        }, melden: melden)
    }

    private static func lies(_ pfad: String) -> String? { Posix.text(pfad) }

    /// Erste Zeile von `/proc/stat`: user nice system idle iowait irq softirq steal.
    static func cpuZaehler(_ text: String?) -> (gesamt: UInt64, idle: UInt64, iowait: UInt64)? {
        guard let zeile = text?.split(separator: "\n").first, zeile.hasPrefix("cpu ") else { return nil }
        let z = zeile.split(separator: " ").dropFirst().compactMap { UInt64($0) }
        guard z.count >= 5 else { return nil }
        return (z.prefix(8).reduce(0, +), z[3], z[4])
    }

    /// utime + stime aus `/proc/self/stat` (Felder 14 und 15; der Name in Klammern kann Leerzeichen enthalten).
    static func eigeneTicks(_ text: String?) -> UInt64? {
        guard let text, let zu = text.lastIndex(of: ")") else { return nil }
        let f = text[text.index(after: zu)...].split(separator: " ")
        // nach ")": Feld 3 (state) ist f[0], utime (14) f[11], stime (15) f[12]
        guard f.count > 12, let u = UInt64(f[11]), let s = UInt64(f[12]) else { return nil }
        return u + s
    }

    /// read_bytes + write_bytes aus `/proc/self/io`.
    static func eigeneBytes(_ text: String?) -> UInt64? {
        guard let text else { return nil }
        var summe: UInt64 = 0, gefunden = 0
        for zeile in text.split(separator: "\n") {
            let t = zeile.split(separator: ":", maxSplits: 1)
            guard t.count == 2, t[0] == "read_bytes" || t[0] == "write_bytes" else { continue }
            guard let w = UInt64(t[1].filter { $0 != " " }) else { return nil }
            summe &+= w; gefunden += 1
        }
        return gefunden == 2 ? summe : nil
    }

    /// pgpgin + pgpgout aus `/proc/vmstat` (KiB) in Bytes.
    static func systemBytes(_ text: String?) -> UInt64? {
        guard let text else { return nil }
        var summe: UInt64 = 0, gefunden = 0
        for zeile in text.split(separator: "\n") {
            let t = zeile.split(separator: " ")
            guard t.count == 2, t[0] == "pgpgin" || t[0] == "pgpgout", let w = UInt64(t[1]) else { continue }
            summe &+= w &* 1024; gefunden += 1
        }
        return gefunden == 2 ? summe : nil
    }

    /// Ist die Last durch andere Programme gerade hoch? Misst, wenn die letzte Messung `abstand` Sekunden her ist.
    func hoch() -> Bool {
        let jetzt = uhr()
        let (h, gewechselt) = zustand.withLockedValue { z -> (Bool, Stand?) in
            guard jetzt - z.gemessen >= schwellen.abstand else { return (z.stand.hoch, nil) }
            let dt = z.gemessen < -1e17 ? nil : jetzt - z.gemessen
            z.gemessen = jetzt
            let m = messen()
            defer { z.vorher = m }
            z.stand.loadavg1 = m.loadavg1
            if z.stand.hoch { z.stand.sekundenHoch += jetzt - z.seit; z.seit = jetzt }
            guard let dt, let c = m.cpu, let v = z.vorher?.cpu, c.gesamt > v.gesamt else { return (z.stand.hoch, nil) }
            let g = Double(c.gesamt - v.gesamt)
            let iowait = Double(c.iowait &- v.iowait) / g * 100
            let belegt = Double((c.gesamt - v.gesamt) &- (c.idle &- v.idle) &- (c.iowait &- v.iowait)) / g * 100
            var eigen = 0.0
            if let e = m.eigenCPU, let ev = z.vorher?.eigenCPU, e >= ev { eigen = min(belegt, Double(e - ev) / g * 100) }
            var anteil = 0.0
            if let e = m.eigenIO, let ev = z.vorher?.eigenIO, let s = m.systemIO, let sv = z.vorher?.systemIO, e >= ev, s > sv {
                anteil = min(1, Double(e - ev) / Double(s - sv))
            }
            // Glaetten: Gewicht der neuen Messung nach der vergangenen Zeit (erste Messung zaehlt ganz)
            let a = 1 - exp(-dt / max(0.001, schwellen.glaettung))
            func glatt(_ alt: Double?, _ neu: Double) -> Double { alt.map { $0 + a * (neu - $0) } ?? neu }
            z.stand.iowait = Self.runden(iowait)
            z.stand.eigenIOAnteil = Self.runden(anteil * 100)
            z.stand.fremdIowait = glatt(z.stand.fremdIowait, iowait * (1 - anteil))
            z.stand.fremdCPU = glatt(z.stand.fremdCPU, max(0, belegt - eigen))
            z.stand.eigenCPU = glatt(z.stand.eigenCPU, eigen)
            let fio = z.stand.fremdIowait ?? 0, fcpu = z.stand.fremdCPU ?? 0
            let vorher = z.stand.hoch
            if !vorher, fio >= schwellen.fremdIowaitAn || fcpu >= schwellen.fremdCPUAn {
                z.stand.hoch = true
                z.seit = jetzt
            } else if vorher, fio < schwellen.fremdIowaitAus, fcpu < schwellen.fremdCPUAus, jetzt - z.gewechselt >= schwellen.haltezeit {
                z.stand.hoch = false
            }
            guard z.stand.hoch != vorher else { return (z.stand.hoch, nil) }
            z.gewechselt = jetzt
            z.stand.wechsel &+= 1
            return (z.stand.hoch, z.stand)
        }
        if let gewechselt { melden(gewechselt) }
        return h
    }

    private static func runden(_ w: Double) -> Double { (w * 10).rounded() / 10 }

    /// Zahl fuers Log mit einer Nachkommastelle, "-" ohne Wert.
    static func text(_ w: Double?) -> String {
        guard let w else { return "-" }
        let z = Int((w * 10).rounded())
        return "\(z / 10),\(abs(z % 10))"
    }

    /// Werte fuers Log: "CPU fremd 12,3 %, eigen 1,0 %, iowait fremd 30,1 % (eigen 5,0 % der E/A), Loadavg 4,2 bei 4 Kernen".
    static func text(_ s: Stand, kerne: Int) -> String {
        "CPU fremd \(text(s.fremdCPU)) %, eigen \(text(s.eigenCPU)) %, iowait fremd \(text(s.fremdIowait)) % (eigen \(text(s.eigenIOAnteil)) % der E/A), Loadavg \(text(s.loadavg1)) bei \(kerne) Kernen"
    }

    /// Stand fuer `GET /metrics`: misst, wenn faellig (sonst bliebe "hoch" stehen, solange niemand fragt).
    func momentaufnahme() -> Stand {
        _ = hoch()
        let jetzt = uhr()
        return zustand.withLockedValue { z in
            var s = z.stand
            if s.hoch { s.sekundenHoch += jetzt - z.seit }
            return s
        }
    }
}
