#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import NIOConcurrencyHelpers

/// Anfragegrenze je Token und je Verbindung fuer Katalogrouten (Befund am Pi 09.11.2026: ein Client
/// in einer Endlosschleife schickte zwei Stunden lang `GET /titel?limit=200`).
///
/// Eimer mit `spitze` Marken, der sich mit `jeSekunde` Marken je Sekunde fuellt. Eine Anfrage kostet
/// ihr Gewicht (Listen mit grossem `limit` mehr, `gewicht(limit:)`); reicht der Eimer nicht, antwortet
/// der Server `429` mit `Retry-After`. Medien (Stream, HLS, Titelstrom, Inhalt, Kapitel, Untertitel,
/// Bilder), der Ereignisstrom und die Wege des Umwandlers zaehlen nicht (`Ziel.ohneAnfragegrenze`).
final class Anfragegrenze: Sendable {
    let jeSekunde: Double
    let spitze: Double
    /// Nach so vielen Sekunden ohne Abweisung gilt eine neue Ueberschreitung als neu (Audit, Log).
    let meldeAbstand: Double
    /// Uhr in Sekunden; Tests setzen eine, die nur auf Ansage weiterlaeuft (unter Last brauchen sechs
    /// curl-Aufrufe sonst laenger, als der Eimer zum Nachfuellen braucht).
    let uhr: @Sendable () -> Double

    private struct Eimer { var marken: Double; var stand: Double; var gemeldetBis: Double = 0; var abgewiesen = 0 }
    private let eimer = NIOLockedValueBox<[String: Eimer]>([:])

    init(jeSekunde: Int, spitze: Int, meldeAbstand: Double = 60, uhr: @escaping @Sendable () -> Double = Anfragegrenze.uhr) {
        self.uhr = uhr
        self.jeSekunde = Double(max(1, jeSekunde))
        self.spitze = Double(max(1, spitze, jeSekunde))
        self.meldeAbstand = meldeAbstand
    }

    enum Ergebnis: Equatable {
        case frei
        /// `warten` Sekunden bis zur naechsten Anfrage (mindestens 1); `melden` bei der ersten
        /// Abweisung einer Ueberschreitung, mit der Zahl der Abweisungen der vorigen.
        case abgewiesen(warten: Int, melden: Bool, zuvor: Int)
    }

    /// Kosten einer Liste: `limit` bis 50 eine Marke, je weitere 50 eine mehr (`limit=200`: 4).
    static func gewicht(limit: Int?) -> Double {
        guard let limit, limit > 50 else { return 1 }
        return Double((limit + 49) / 50)
    }

    func pruefen(_ schluessel: String, gewicht: Double = 1, jetzt: Double? = nil) -> Ergebnis {
        let jetzt = jetzt ?? uhr()
        return eimer.withLockedValue { alle in
            // alte Schluessel vergessen (geschlossene Verbindungen, voll aufgefuellte Eimer)
            if alle.count > 4096 {
                alle = alle.filter { jetzt - $0.value.stand < (spitze / jeSekunde) || $0.value.gemeldetBis > jetzt }
            }
            var e = alle[schluessel] ?? Eimer(marken: spitze, stand: jetzt)
            e.marken = min(spitze, e.marken + max(0, jetzt - e.stand) * jeSekunde)
            e.stand = jetzt
            let g = min(gewicht, spitze)
            if e.marken >= g {
                e.marken -= g
                alle[schluessel] = e
                return .frei
            }
            let warten = max(1, Int(((g - e.marken) / jeSekunde).rounded(.up)))
            let melden = jetzt >= e.gemeldetBis
            let zuvor = melden ? e.abgewiesen : 0
            if melden { e.abgewiesen = 0 }
            e.abgewiesen += 1
            e.gemeldetBis = jetzt + meldeAbstand
            alle[schluessel] = e
            return .abgewiesen(warten: warten, melden: melden, zuvor: zuvor)
        }
    }

    func vergessen(_ schluessel: String) { _ = eimer.withLockedValue { $0.removeValue(forKey: schluessel) } }

    static func uhr() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_MONOTONIC, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }
}

/// Last des Rechners fuer `GET /server` (`last`): Loadavg, iowait und die Dauer der letzten
/// Katalogabfrage, dazu ob gerade ein Stream laeuft (fuer das Drosseln des Einlesens).
final class Laststand: Sendable {
    private struct Stand {
        var katalogMs: Int?
        var cpu: (gesamt: UInt64, iowait: UInt64)?
        var cpuZeit: Double = 0
        var iowait: Double?
        var medienZuletzt: Double = -1_000_000
        var medienWer: String?
    }
    private let stand = NIOLockedValueBox(Stand())

    /// So lange nach der letzten Medienanfrage oder dem letzten gelieferten Block gilt ein Stream als laufend.
    static let streamNachlauf: Double = 20

    func katalogAbfrage(sekunden: Double) {
        stand.withLockedValue { $0.katalogMs = Int((sekunden * 1000).rounded()) }
    }

    /// Medienanfrage oder ausgelieferter Block.
    /// `wer`: Methode, Pfadvorlage, Datei und Adresse der Anfrage, fuer das Log der Sicherung ("wartet: ein Stream
    /// laeuft"): in der Woche 17. bis 24.11. am Pi war aus dem Journal nicht zu sehen, worauf sie wartete.
    func medien(jetzt: Double = Anfragegrenze.uhr(), wer: String? = nil) {
        stand.withLockedValue { $0.medienZuletzt = jetzt; if let wer { $0.medienWer = wer } }
    }

    /// Die letzte Medienanfrage, falls sie noch als Stream zaehlt.
    func streamWer(jetzt: Double = Anfragegrenze.uhr()) -> String? {
        stand.withLockedValue { jetzt - $0.medienZuletzt < Self.streamNachlauf ? $0.medienWer : nil }
    }

    func streamLaeuft(jetzt: Double = Anfragegrenze.uhr()) -> Bool {
        stand.withLockedValue { jetzt - $0.medienZuletzt < Self.streamNachlauf }
    }

    /// Ein Wert fuer die Auskunft. iowait ist der Anteil seit dem vorigen Aufruf (mindestens 1 s
    /// zurueck, sonst der vorige Wert); beim ersten Aufruf seit dem Start des Rechners. Nur Linux.
    func auskunft(jetzt: Double = Anfragegrenze.uhr()) -> (loadavg: [Double]?, iowait: Double?, katalogMs: Int?) {
        var la = [Double](repeating: 0, count: 3)
        let n = la.withUnsafeMutableBufferPointer { getloadavg($0.baseAddress!, 3) }
        let loadavg = n == 3 ? la.map { ($0 * 100).rounded() / 100 } : nil
        let cpu = Self.cpuZaehler()
        return stand.withLockedValue { s in
            if let cpu, s.cpu == nil || jetzt - s.cpuZeit >= 1 {
                let (g0, w0) = s.cpu ?? (0, 0)
                if cpu.gesamt > g0 {
                    s.iowait = (Double(cpu.iowait &- w0) / Double(cpu.gesamt - g0) * 1000).rounded() / 10
                }
                s.cpu = cpu; s.cpuZeit = jetzt
            }
            return (loadavg, s.iowait, s.katalogMs)
        }
    }

    /// Erste Zeile von `/proc/stat`: user nice system idle iowait irq softirq steal (in Ticks).
    static func cpuZaehler(_ text: String? = Posix.text("/proc/stat")) -> (gesamt: UInt64, iowait: UInt64)? {
        guard let zeile = text?.split(separator: "\n").first, zeile.hasPrefix("cpu ") else { return nil }
        let z = zeile.split(separator: " ").dropFirst().compactMap { UInt64($0) }
        guard z.count >= 5 else { return nil }
        return (z.prefix(8).reduce(0, +), z[4])
    }
}
